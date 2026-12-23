import Foundation

/// Looks at every photo in the index that hasn't been looked at, one at a time, newest first.
///
/// It reads the cached thumbnails (`ThumbnailCache`) and never an original: a photo whose
/// thumbnail isn't cached waits until it's been shown somewhere. Each result is kept as it's
/// made, so a pass that stops — cancelled, or the app quit — goes on where it was. One that
/// was made by another version of the analysis is made again.
public struct AnalysisPass: Sendable {
    public struct Progress: Sendable, Hashable {
        public var done = 0
        /// The photos this pass has a thumbnail for.
        public var total = 0

        public init(done: Int = 0, total: Int = 0) {
            self.done = done
            self.total = total
        }
    }

    public struct Report: Sendable, Hashable, Codable {
        /// Looked at in this pass.
        public var analysed = 0
        /// Vision couldn't look at them. They're tried again next time.
        public var failed = 0
        /// Without a cached thumbnail, so not looked at yet.
        public var waiting = 0
        public var cancelled = false
        /// Given up on: one photo after another failed, which is Vision's trouble and not theirs.
        public var gaveUp = false

        public init() {}
    }

    /// How much of the library's been looked at.
    public struct Coverage: Sendable, Hashable {
        /// Photos: a RAW and its JPEG are one where one stands for both.
        public var photos = 0
        public var analysed = 0
        /// Has a thumbnail, and will be looked at in the next pass.
        public var ready = 0
        /// Has no thumbnail yet.
        public var waiting = 0
    }

    typealias Analyse = @Sendable (Thumbnail, String) async throws -> PhotoAnalyzer.Result

    let index: LibraryIndex
    let cache: ThumbnailCache
    let version: Int
    let analyse: Analyse
    /// How long it rests after each photo, as a share of the time the photo took.
    let rest: Double

    /// This many failures in a row end the pass.
    static let failuresInARow = 10
    /// The size of the thumbnails the grids keep on disk.
    public static let thumbnailSize = 640

    public init(index: LibraryIndex, cache: ThumbnailCache) {
        self.init(index: index, cache: cache, version: PhotoAnalyzer.version, rest: 1, analyse: PhotoAnalyzer.analyse)
    }

    init(index: LibraryIndex, cache: ThumbnailCache, version: Int, rest: Double, analyse: @escaping Analyse) {
        self.index = index
        self.cache = cache
        self.version = version
        self.rest = rest
        self.analyse = analyse
    }

    /// `hold` is asked before each photo, and returns when it may go on: nothing's importing,
    /// say, and the Mac isn't hot.
    @concurrent
    public func run(
        under roots: [String], hold: @Sendable () async -> Void = {}, progress: @Sendable (Progress) -> Void = { _ in }
    ) async throws -> Report {
        var report = Report()
        let work = try plan(under: roots)
        report.waiting = work.coverage.waiting
        var shown = Progress(total: work.ready.count)
        progress(shown)
        var failures = 0
        let clock = ContinuousClock()
        let started = clock.now
        for (fingerprint, key) in work.ready {
            await hold()
            if Task.isCancelled { break }
            let began = clock.now
            // Evicted since the pass began: it waits, like any other without one.
            guard let thumbnail = cache.peek(key) else {
                report.waiting += 1
                shown.total -= 1
                progress(shown)
                continue
            }
            do {
                let result = try await analyse(thumbnail, fingerprint)
                try index.save(result.analysis, print: result.print)
                report.analysed += 1
                failures = 0
            } catch {
                if Task.isCancelled { break }
                Log.library.error("Couldn't analyse \(fingerprint, privacy: .public): \(error.localizedDescription, privacy: .public)")
                report.failed += 1
                failures += 1
                if failures >= Self.failuresInARow {
                    report.gaveUp = true
                    break
                }
            }
            shown.done += 1
            progress(shown)
            if rest > 0 { try? await clock.sleep(for: min((clock.now - began) * rest, .seconds(2))) }
        }
        report.cancelled = Task.isCancelled
        Log.library.notice("""
            Analysed \(report.analysed) photos in \(clock.now - started, privacy: .public); \(report.failed) failed, \
            \(report.waiting) without a thumbnail\(report.cancelled ? ", cancelled" : "")\(report.gaveUp ? ", gave up" : "")
            """)
        return report
    }

    @concurrent
    public func coverage(under roots: [String]) async throws -> Coverage {
        try plan(under: roots).coverage
    }

    private struct Plan {
        var ready: [(fingerprint: String, key: ThumbnailKey)] = []
        var coverage = Coverage()
    }

    /// What there is to do. A file that has no thumbnail, in a pair whose other file has one or
    /// has been analysed, needs nothing: a grid that stacks pairs only ever makes one of the two.
    private func plan(under roots: [String]) throws -> Plan {
        var plan = Plan()
        var stoodFor = Set<String>()
        var without: [AnalysisCandidate] = []
        for candidate in try index.analysisCandidates(under: roots) {
            if candidate.version == version {
                plan.coverage.analysed += 1
            } else if let key = cachedThumbnail(of: candidate.files) {
                plan.ready.append((candidate.fingerprint, key))
            } else {
                without.append(candidate)
                continue
            }
            stoodFor.formUnion(candidate.files.map(\.shotKey))
        }
        plan.coverage.ready = plan.ready.count
        // The ones left stand for each other too: a pair waits as one photo.
        for candidate in without where !candidate.files.contains(where: { stoodFor.contains($0.shotKey) }) {
            plan.coverage.waiting += 1
            stoodFor.formUnion(candidate.files.map(\.shotKey))
        }
        plan.coverage.photos = plan.coverage.analysed + plan.coverage.ready + plan.coverage.waiting
        return plan
    }

    /// Any copy's thumbnail does: whichever drive it was made from, it's the same photo.
    private func cachedThumbnail(of files: [IndexedFile]) -> ThumbnailKey? {
        files.lazy
            .compactMap { ThumbnailKey(CardFile($0), maxPixelSize: Self.thumbnailSize) }
            .first(where: cache.contains)
    }

    /// Looks at one photo now, if a thumbnail of any of its files is cached, and keeps the
    /// result: Find Similar on a photo the pass hasn't come to. Nil without a thumbnail.
    @concurrent
    public func analyseNow(_ item: LibraryItem) async throws -> FeaturePrint? {
        for part in item.parts where part.kind != .video {
            guard let key = cachedThumbnail(of: part.copies), let thumbnail = cache.peek(key) else { continue }
            let result = try await analyse(thumbnail, part.content.fingerprint)
            try index.save(result.analysis, print: result.print)
            return result.print
        }
        return nil
    }

    /// Waits while the Mac is hot or saving power.
    public static func untilTheMacIsCool() async {
        while !Task.isCancelled {
            let process = ProcessInfo.processInfo
            let isHot = process.thermalState == .serious || process.thermalState == .critical
            guard isHot || process.isLowPowerModeEnabled else { return }
            try? await Task.sleep(for: .seconds(30))
        }
    }
}

extension IndexedFile {
    /// A RAW and its JPEG have this in common: the folder and the name without its extension.
    var shotKey: String { folder + "/" + (name as NSString).deletingPathExtension.lowercased() }
}

extension CardFile {
    /// A file as the index has it: what a grid shows, and so what its thumbnail is kept under.
    init(_ file: IndexedFile) {
        self.init(
            url: URL(filePath: file.path), kind: file.kind, size: file.size,
            modificationDate: Date(timeIntervalSince1970: file.modified)
        )
    }
}
