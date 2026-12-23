import Foundation
import PhotoLibrarianCore

/// Loads grid thumbnails a few at a time and keeps recent ones in memory — and, for
/// Locations, on disk (`ThumbnailCache`), so a folder on the NAS shows at once the second
/// time it's opened.
///
/// Reading a thumbnail from the cache never waits behind a slow share. Making one reads the
/// original, so it waits its turn on that original's drive: a card or a disk is one device,
/// and dozens of reads at once would make every thumbnail slower; a network share gets
/// fewer still. The newest request goes first — that's the tile that just scrolled into view.
actor ThumbnailLoader {
    static let shared = ThumbnailLoader()

    /// Keyed by the file's path, size and date: a file that changed is a new thumbnail.
    /// NSCache is safe from any thread, so `cached` reads it without waiting for the actor.
    nonisolated(unsafe) private let memory = NSCache<NSString, Box>()
    private var lanes: [String: Lane] = [:]
    /// Whether each drive is a network share, asked once.
    private var isNetwork: [String: Bool] = [:]
    private var disk: DiskState = .unopened
    private var pendingWrites = 0

    private final class Box: Sendable {
        let thumbnail: Thumbnail
        init(_ thumbnail: Thumbnail) { self.thumbnail = thumbnail }
    }

    private struct Lane {
        let limit: Int
        var running = 0
        var waiting: [CheckedContinuation<Void, Never>] = []
    }

    private enum DiskState {
        case unopened
        case open(ThumbnailCache)
        case off
    }

    init() {
        memory.totalCostLimit = 384 << 20
    }

    /// A thumbnail for `file`. With `keepsOnDisk`, it's read from the disk cache when it's
    /// there, and written to it when it's made.
    func thumbnail(for file: CardFile, maxPixelSize: Int, keepsOnDisk: Bool = false) async -> Thumbnail? {
        let key = ThumbnailKey(file, maxPixelSize: maxPixelSize)
        let memoryKey = Self.memoryKey(file, key, maxPixelSize)
        if let cached = memory.object(forKey: memoryKey) { return cached.thumbnail }
        let cache = keepsOnDisk ? openDisk() : nil

        if let cache, let key {
            switch await readCached(key, from: cache) {
            case .hit(let thumbnail):
                Log.thumbnails.debug("From the cache: \(file.url.path(percentEncoded: false), privacy: .public)")
                memory.setObject(Box(thumbnail), forKey: memoryKey, cost: thumbnail.byteCost)
                return thumbnail
            case .failed:
                return nil
            case .miss:
                break
            }
        }

        let drive = await lane(for: file.url)
        await acquire(drive.id, limit: drive.limit)
        defer { release(drive.id) }
        if Task.isCancelled { return nil }
        if let cached = memory.object(forKey: memoryKey) { return cached.thumbnail }
        guard let thumbnail = await Thumbnailer.thumbnail(for: file.url, kind: file.kind, maxPixelSize: maxPixelSize)
        else {
            if let cache, let key, !Task.isCancelled, await ThumbnailCache.isUnchangedAndReadable(file) {
                Log.thumbnails.debug("Not a picture: \(file.url.path(percentEncoded: false), privacy: .public)")
                await cache.markFailed(key)
            }
            return nil
        }
        memory.setObject(Box(thumbnail), forKey: memoryKey, cost: thumbnail.byteCost)
        if let cache, let key {
            Log.thumbnails.debug("Made: \(file.url.path(percentEncoded: false), privacy: .public)")
            store(thumbnail, as: key, in: cache)
        }
        return thumbnail
    }

    /// The thumbnail for `file` if it's in memory, right away. A tile that's made again — scrolled
    /// back into view, or moved to another row — shows its picture in its first frame rather
    /// than a placeholder until `thumbnail(for:)` has had its turn on the actor.
    nonisolated func cached(for file: CardFile, maxPixelSize: Int) -> Thumbnail? {
        let key = ThumbnailKey(file, maxPixelSize: maxPixelSize)
        return memory.object(forKey: Self.memoryKey(file, key, maxPixelSize))?.thumbnail
    }

    private nonisolated static func memoryKey(_ file: CardFile, _ key: ThumbnailKey?, _ maxPixelSize: Int) -> NSString {
        (key?.hex ?? "\(file.url.path(percentEncoded: false))|\(file.size)|\(maxPixelSize)") as NSString
    }

    private func readCached(_ key: ThumbnailKey, from cache: ThumbnailCache) async -> ThumbnailCache.Lookup {
        await acquire("cache", limit: 8)
        defer { release("cache") }
        if Task.isCancelled { return .miss }
        return await cache.read(key)
    }

    /// Written in the background, two at a time, once the tile has its picture. Past 64
    /// waiting — each holds a decoded image — a thumbnail is just made again next time.
    private func store(_ thumbnail: Thumbnail, as key: ThumbnailKey, in cache: ThumbnailCache) {
        guard pendingWrites < 64 else { return }
        pendingWrites += 1
        Task(priority: .utility) {
            await acquire("write", limit: 2)
            await cache.write(thumbnail, for: key)
            release("write")
            pendingWrites -= 1
        }
    }

    // MARK: Drives

    /// One lane per drive: four reads at once from a disk or a card, two from a network share.
    private func lane(for url: URL) async -> (id: String, limit: Int) {
        let drive = Self.drive(of: url)
        let network: Bool
        if let known = isNetwork[drive] {
            network = known
        } else {
            network = await Self.isNetworkDrive(drive)
            isNetwork[drive] = network
        }
        return (drive, network ? 2 : 4)
    }

    /// `/Volumes/<name>` for anything on a mounted drive, `/` for the Mac's own disk.
    nonisolated static func drive(of url: URL) -> String {
        let components = url.standardizedFileURL.pathComponents
        if components.count > 2, components[1] == "Volumes" { return "/Volumes/\(components[2])" }
        return "/"
    }

    /// Off the actor: an asleep NAS can take seconds to answer.
    @concurrent
    nonisolated static func isNetworkDrive(_ drive: String) async -> Bool {
        let values = try? URL(filePath: drive, directoryHint: .isDirectory).resourceValues(forKeys: [.volumeIsLocalKey])
        return values?.volumeIsLocal == false
    }

    private func acquire(_ id: String, limit: Int) async {
        var lane = lanes[id] ?? Lane(limit: limit)
        if lane.running < lane.limit {
            lane.running += 1
            lanes[id] = lane
            return
        }
        await withCheckedContinuation { lanes[id, default: Lane(limit: limit)].waiting.append($0) }
    }

    private func release(_ id: String) {
        guard var lane = lanes[id] else { return }
        if lane.waiting.isEmpty {
            lane.running -= 1
        } else {
            lane.waiting.removeLast().resume()
        }
        lanes[id] = lane
    }

    // MARK: The disk cache

    /// How much the disk cache may hold: 4 GB, or the hidden `thumbnailCacheLimitGB` default.
    nonisolated static var budget: Int64 {
        let gigabytes = UserDefaults.standard.integer(forKey: "thumbnailCacheLimitGB")
        return Int64(gigabytes > 0 ? gigabytes : 4) << 30
    }

    /// `~/Library/Caches/com.ardennl.PhotoLibrarian/Thumbnails`, or `-thumbnailCachePath
    /// <dir>` for one launch. A development build keeps thumbnails on disk only when given
    /// one: a test instance must neither write into the user's cache nor show pictures
    /// from it.
    nonisolated static var cacheRoot: URL? {
        if let path = UserDefaults.standard.string(forKey: "thumbnailCachePath") {
            return URL(filePath: path, directoryHint: .isDirectory)
        }
        #if DEBUG
        return nil
        #else
        return URL.cachesDirectory.appending(path: "\(Log.subsystem)/Thumbnails", directoryHint: .isDirectory)
        #endif
    }

    /// The thumbnails kept on disk, for the analysis pass to read (`AnalysisPass`).
    func diskCache() -> ThumbnailCache? { openDisk() }

    private func openDisk() -> ThumbnailCache? {
        switch disk {
        case .open(let cache): return cache
        case .off: return nil
        case .unopened: break
        }
        guard let root = Self.cacheRoot else {
            Log.thumbnails.notice("No thumbnail cache on disk: a development build needs -thumbnailCachePath")
            disk = .off
            return nil
        }
        do {
            let cache = try ThumbnailCache(root: root)
            disk = .open(cache)
            return cache
        } catch {
            Log.thumbnails.error("No thumbnail cache on disk: \(error.localizedDescription, privacy: .public)")
            disk = .off
            return nil
        }
    }

    /// Keeps the disk cache within its budget: a couple of minutes after launch, then every
    /// six hours, for as long as the app runs.
    func keepWithinBudget() async {
        try? await Task.sleep(for: .seconds(120))
        while !Task.isCancelled {
            if let cache = openDisk() {
                let report = await cache.evict(budget: Self.budget)
                Log.thumbnails.notice("""
                    Thumbnail cache: \(report.keptFiles) files, \(report.keptBytes) bytes; \
                    removed \(report.removedFiles), \(report.removedBytes) bytes
                    """)
            }
            try? await Task.sleep(for: .seconds(6 * 3600))
        }
    }
}
