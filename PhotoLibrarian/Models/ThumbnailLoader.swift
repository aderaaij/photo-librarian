import Foundation
import PhotoLibrarianCore

/// Loads grid thumbnails a few at a time and keeps recent ones in memory.
///
/// A card is one device: dozens of simultaneous reads while scrolling would make every
/// thumbnail slower, so at most four decode at once. The newest request goes first —
/// that's the tile that just scrolled into view.
actor ThumbnailLoader {
    static let shared = ThumbnailLoader()

    private let cache = NSCache<NSURL, Box>()
    private var running = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private let limit = 4

    private final class Box {
        let thumbnail: Thumbnail
        init(_ thumbnail: Thumbnail) { self.thumbnail = thumbnail }
    }

    init() {
        cache.totalCostLimit = 384 << 20
    }

    func thumbnail(for file: CardFile, maxPixelSize: Int) async -> Thumbnail? {
        let key = file.url as NSURL
        if let cached = cache.object(forKey: key) { return cached.thumbnail }
        await acquire()
        defer { release() }
        if Task.isCancelled { return nil }
        if let cached = cache.object(forKey: key) { return cached.thumbnail }
        guard let thumbnail = await Thumbnailer.thumbnail(for: file.url, kind: file.kind, maxPixelSize: maxPixelSize)
        else { return nil }
        cache.setObject(Box(thumbnail), forKey: key, cost: thumbnail.byteCost)
        return thumbnail
    }

    private func acquire() async {
        if running < limit {
            running += 1
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    private func release() {
        if waiting.isEmpty {
            running -= 1
        } else {
            waiting.removeLast().resume()
        }
    }
}
