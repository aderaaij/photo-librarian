import Foundation

/// Makes the thumbnails the analysis passes are waiting for (`AnalysisPass`), from the originals,
/// one at a time: without it, a photo's looked at only once a grid has shown it.
///
/// It reads originals and never writes to one, and it reads little: the preview a camera put in
/// the file is a few megabytes of a RAW's fifty. Of a photo's copies it takes the nearest —
/// a disk before a network share — and a photo whose every copy is on a drive that isn't
/// connected waits for it.
///
/// **It makes only what's still to be looked at.** A photo that has been needs no thumbnail until
/// someone opens it, so one that's evicted, or lost with the rest of `~/Library/Caches`, or whose
/// share is mounted somewhere else now, isn't read again. That's also how it goes on where it was.
public struct ThumbnailPass: Sendable {
    public struct Report: Sendable, Hashable, Codable {
        public var made = 0
        /// Couldn't be read, or aren't pictures. They're left alone for a month
        /// (`ThumbnailCache.failureLifetime`).
        public var unreadable = 0
        /// The cache is as full as this may make it.
        public var isFull = false
        public var cancelled = false

        public init() {}
    }

    /// The photos that wait for a thumbnail; a RAW and its JPEG are one.
    public struct Coverage: Sendable, Hashable, Codable {
        /// Can be made now.
        public var missing = 0
        /// Only on drives that aren't connected.
        public var offline = 0
        /// No copy could be read.
        public var unreadable = 0
        /// Too large to open unasked (`largest`): made when they're shown.
        public var large = 0

        public init() {}
    }

    /// A TIFF without a preview has to be decoded whole, at several times its size in memory.
    /// A RAW has its preview, whatever its size.
    static let largest: Int64 = 100_000_000
    /// How much of the cache's budget this may fill. The rest is for what people look at.
    static let share = 0.8
    /// This many failures in a row are the drive's and not the files'.
    static let failuresInARow = 5

    let passes: [AnalysisPass]
    let cache: ThumbnailCache
    let budget: Int64
    let rest: Double
    let isNetwork: @Sendable (URL) -> Bool
    let make: @Sendable (CardFile) async -> Thumbnail?

    /// For what `passes` still have to look at. `budget` is what the whole cache may hold.
    public init(passes: [AnalysisPass], cache: ThumbnailCache, budget: Int64) {
        self.init(passes: passes, cache: cache, budget: budget, rest: 1, isNetwork: Self.isNetwork) {
            await Thumbnailer.thumbnail(for: $0.url, kind: $0.kind, maxPixelSize: AnalysisPass.thumbnailSize)
        }
    }

    init(
        passes: [AnalysisPass], cache: ThumbnailCache, budget: Int64, rest: Double,
        isNetwork: @escaping @Sendable (URL) -> Bool, make: @escaping @Sendable (CardFile) async -> Thumbnail?
    ) {
        self.passes = passes
        self.cache = cache
        self.budget = budget
        self.rest = rest
        self.isNetwork = isNetwork
        self.make = make
    }

    /// Whether a file or folder is on a network share. Asks its drive, so off the main actor.
    static func isNetwork(_ root: URL) -> Bool {
        (try? root.resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal == false
    }

    /// Makes up to `limit`, the ones on disks first and the newest first among those. `hold` is
    /// asked before each, and returns when it may go on, or false to stop there.
    @concurrent
    public func run(
        under roots: [String], limit: Int = .max, hold: @Sendable () async -> Bool = { true },
        progress: @Sendable (Int) -> Void = { _ in }
    ) async throws -> Report {
        var report = Report()
        let plan = try plan(under: roots)
        var room = Int64(Double(budget) * Self.share) - cache.usedBytes()
        // Drives that went away, or answer nothing, since the pass began.
        var gone = Set<String>()
        // Files that couldn't be read, by root, until another file there can: a share that drops
        // out makes good photos look broken.
        var suspects: [String: [CardFile]] = [:]
        let clock = ContinuousClock()
        for photo in plan.work {
            guard report.made < limit else { break }
            guard room > 0 else {
                report.isFull = true
                break
            }
            let mayGoOn = await hold()
            if Task.isCancelled || !mayGoOn { break }
            let began = clock.now
            var wasTried = false
            for copy in photo where !gone.contains(copy.root) {
                guard Self.isUnchanged(copy.file) else {
                    // Moved or edited since the scan, which the next one finds; or the drive's gone.
                    if !URL(filePath: copy.root, directoryHint: .isDirectory).isAvailableFolder { gone.insert(copy.root) }
                    continue
                }
                guard let key = ThumbnailKey(copy.file, maxPixelSize: AnalysisPass.thumbnailSize) else { continue }
                wasTried = true
                if let thumbnail = await make(copy.file) {
                    room -= await cache.writeUnseen(thumbnail, for: key)
                    report.made += 1
                    progress(report.made)
                    for file in suspects.removeValue(forKey: copy.root) ?? [] where Self.isUnchanged(file) {
                        report.unreadable += await mark(file)
                    }
                    break
                }
                if Task.isCancelled { break }
                if await ThumbnailCache.isUnchangedAndReadable(copy.file) {
                    report.unreadable += await mark(copy.file)
                } else {
                    suspects[copy.root, default: []].append(copy.file)
                    if suspects[copy.root]?.count ?? 0 >= Self.failuresInARow { gone.insert(copy.root) }
                }
            }
            if wasTried, rest > 0 { try? await clock.sleep(for: min((clock.now - began) * rest, .seconds(2))) }
        }
        report.cancelled = Task.isCancelled
        Log.library.notice("""
            Made \(report.made) thumbnails of \(plan.work.count) missing; \(report.unreadable) files unreadable, \
            \(plan.coverage.offline) photos on drives that aren't connected\(report.isFull ? "; the cache is full" : "")
            """)
        return report
    }

    @concurrent
    public func coverage(under roots: [String]) async throws -> Coverage {
        try plan(under: roots).coverage
    }

    private func mark(_ file: CardFile) async -> Int {
        guard let key = ThumbnailKey(file, maxPixelSize: AnalysisPass.thumbnailSize) else { return 0 }
        Log.library.error("No thumbnail can be made of \(file.url.path(percentEncoded: false), privacy: .public)")
        await cache.markFailed(key)
        return 1
    }

    private struct Copy {
        let file: CardFile
        let root: String
    }

    private struct Plan {
        /// The copies of each photo to try, best first.
        var work: [[Copy]] = []
        var coverage = Coverage()
    }

    private func plan(under roots: [String]) throws -> Plan {
        struct Root {
            let path: String
            let isThere: Bool
            let isNetwork: Bool
        }
        let roots = roots.map { path in
            let url = URL(filePath: path, directoryHint: .isDirectory)
            let isThere = url.isAvailableFolder
            return Root(path: path, isThere: isThere, isNetwork: isThere && isNetwork(url))
        }
        var plan = Plan()
        var onDisks: [[Copy]] = []
        var onNetwork: [[Copy]] = []
        var seen = Set<String>()
        for photo in try passes.flatMap({ try $0.missing(under: roots.map(\.path)) }) {
            // Both passes miss the same photos, mostly.
            guard !photo.contains(where: { seen.contains($0.path) }) else { continue }
            seen.formUnion(photo.map(\.path))
            var copies: [(copy: Copy, rank: (Int, Int, Int))] = []
            var isElsewhere = false
            var isLarge = false
            for file in photo {
                guard let index = roots.indices.filter({ LibraryItem.isUnder(file.folder, roots[$0].path) })
                    .max(by: { roots[$0].path.count < roots[$1].path.count }) else { continue }
                guard roots[index].isThere else {
                    isElsewhere = true
                    continue
                }
                guard file.kind == .raw || file.size <= Self.largest else {
                    isLarge = true
                    continue
                }
                let card = CardFile(file)
                guard let key = ThumbnailKey(card, maxPixelSize: AnalysisPass.thumbnailSize), !cache.hasFailed(key) else { continue }
                // The RAW of a pair, as in a grid that stacks them, so the two share it.
                copies.append((Copy(file: card, root: roots[index].path), (roots[index].isNetwork ? 1 : 0, file.kind == .raw ? 0 : 1, index)))
            }
            guard let best = copies.min(by: { $0.rank < $1.rank }) else {
                if isElsewhere {
                    plan.coverage.offline += 1
                } else if isLarge {
                    plan.coverage.large += 1
                } else {
                    plan.coverage.unreadable += 1
                }
                continue
            }
            let sorted = copies.sorted { $0.rank < $1.rank }.map(\.copy)
            if best.rank.0 == 0 { onDisks.append(sorted) } else { onNetwork.append(sorted) }
        }
        plan.work = onDisks + onNetwork
        plan.coverage.missing = plan.work.count
        return plan
    }

    /// Whether the file is there as the index has it. Asked of the file system, not the URL,
    /// which keeps the values it was made with.
    private static func isUnchanged(_ file: CardFile) -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.url.path(percentEncoded: false)),
              let modified = attributes[.modificationDate] as? Date
        else { return false }
        return (attributes[.size] as? NSNumber)?.int64Value == file.size
            && abs(modified.timeIntervalSince(file.modificationDate)) < 1
    }
}

/// What a pass in the background gives way to.
public struct PassConditions: Sendable, Hashable {
    /// Why a pass waits.
    public enum Pause: String, Codable, Sendable {
        /// Something imports, copies or scans.
        case busy
        case hot
        case lowPower
        case onBattery
        /// Someone's using the app.
        case inUse
    }

    public var isBusy = false
    public var isHot = false
    public var isInLowPowerMode = false
    public var isOnBattery = false
    public var isInUse = false

    public init() {}

    /// Why it waits; nil when it may go on. A pass that reads originals gives way to more than one
    /// that has the thumbnails.
    public func pause(readingOriginals: Bool) -> Pause? {
        if isBusy { return .busy }
        if isHot { return .hot }
        if isInLowPowerMode { return .lowPower }
        guard readingOriginals else { return nil }
        if isOnBattery { return .onBattery }
        return isInUse ? .inUse : nil
    }
}
