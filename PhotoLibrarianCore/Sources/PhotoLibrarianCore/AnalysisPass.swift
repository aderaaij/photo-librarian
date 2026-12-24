import Foundation

/// Looks at every photo in the index that hasn't been looked at, one at a time, newest first.
///
/// It reads the cached thumbnails (`ThumbnailCache`) and never an original: a photo whose
/// thumbnail isn't cached waits until `ThumbnailPass` has made it, or a grid has shown it. Each result is kept as it's
/// made, so a pass that stops — cancelled, or the app quit — goes on where it was. One that
/// was made by another version of the analysis, or another model, is made again.
///
/// There are two: Vision's (`PhotoAnalyzer`), and a `PhotoEncoder`'s for finding photos by a
/// description. Each knows by itself what it has left to do.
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
        /// Couldn't be looked at. They're tried again next time.
        public var failed = 0
        /// Without a cached thumbnail, so not looked at yet.
        public var waiting = 0
        public var cancelled = false
        /// Given up on: one photo after another failed, which is Vision's or the model's trouble and not theirs.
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
    /// The stills under some roots, and which have been looked at.
    let candidates: @Sendable ([String]) throws -> [AnalysisCandidate]
    /// Looks at a photo and keeps the result.
    let look: @Sendable (Thumbnail, String) async throws -> Void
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
        self.rest = rest
        candidates = { try index.analysisCandidates(under: $0, version: version) }
        look = { thumbnail, fingerprint in
            let result = try await analyse(thumbnail, fingerprint)
            try index.save(result.analysis, print: result.print)
        }
    }

    /// Makes the vectors photos are found by (`PhotoSearch`).
    public init(index: LibraryIndex, cache: ThumbnailCache, encoder: any PhotoEncoder, rest: Double = 1) {
        self.index = index
        self.cache = cache
        self.rest = rest
        let model = encoder.model.id
        candidates = { try index.vectorCandidates(under: $0, model: model) }
        look = { thumbnail, fingerprint in
            guard let vector = PhotoVector(
                fingerprint: fingerprint, model: model, vector: try await encoder.vector(of: thumbnail)
            ) else { throw PhotoSearch.Problem.unusableVector }
            try index.save(vector)
        }
    }

    /// `hold` is asked before each photo, and returns when it may go on: nothing's importing,
    /// say, and the Mac isn't hot. `skipping` are left out, and `failed` is told of each photo that
    /// couldn't be looked at: a pass that's run again and again tries it once.
    @concurrent
    public func run(
        under roots: [String], skipping: Set<String> = [], hold: @Sendable () async -> Void = {},
        progress: @Sendable (Progress) -> Void = { _ in }, failed: @Sendable (String) -> Void = { _ in }
    ) async throws -> Report {
        var report = Report()
        let work = try plan(under: roots)
        let ready = work.ready.filter { !skipping.contains($0.fingerprint) }
        report.waiting = work.coverage.waiting
        var shown = Progress(total: ready.count)
        progress(shown)
        var failures = 0
        let clock = ContinuousClock()
        let started = clock.now
        for (fingerprint, key) in ready {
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
                try await look(thumbnail, fingerprint)
                report.analysed += 1
                failures = 0
            } catch {
                if Task.isCancelled { break }
                Log.library.error("Couldn't analyse \(fingerprint, privacy: .public): \(error.localizedDescription, privacy: .public)")
                report.failed += 1
                failed(fingerprint)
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

    /// The photos that wait for a thumbnail, newest first: every file of each, of a pair both
    /// files' copies.
    func missing(under roots: [String]) throws -> [[IndexedFile]] {
        try plan(under: roots).missing
    }

    private struct Plan {
        var ready: [(fingerprint: String, key: ThumbnailKey)] = []
        var missing: [[IndexedFile]] = []
        var coverage = Coverage()
    }

    /// What there is to do. A file that has no thumbnail, in a pair whose other file has one or
    /// has been analysed, needs nothing: a grid that stacks pairs only ever makes one of the two.
    private func plan(under roots: [String]) throws -> Plan {
        var plan = Plan()
        var stoodFor = Set<String>()
        var without: [AnalysisCandidate] = []
        for candidate in try candidates(roots) {
            if candidate.isDone {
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
        var places: [String: Int] = [:]
        for candidate in without where !candidate.files.contains(where: { stoodFor.contains($0.shotKey) }) {
            if let place = candidate.files.lazy.compactMap({ places[$0.shotKey] }).first {
                plan.missing[place] += candidate.files
            } else {
                for file in candidate.files { places[file.shotKey] = plan.missing.count }
                plan.missing.append(candidate.files)
            }
        }
        plan.coverage.waiting = plan.missing.count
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
    /// result: Find Similar on a photo Vision's pass hasn't come to. Nil without a thumbnail.
    @concurrent
    public func analyseNow(_ item: LibraryItem) async throws -> FeaturePrint? {
        for part in item.parts where part.kind != .video {
            guard let key = cachedThumbnail(of: part.copies), let thumbnail = cache.peek(key) else { continue }
            try await look(thumbnail, part.content.fingerprint)
            return try index.featurePrint(part.content.fingerprint)
        }
        return nil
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