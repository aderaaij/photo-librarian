import AppKit
import PhotoLibrarianCore

/// The viewer's pictures: each the size it's shown at, read ahead for the photos either side
/// so stepping through them doesn't wait, and the whole picture to look at it at 100%.
///
/// In memory only, and only a few: a screenful is tens of megabytes, a whole X-T4 photo a
/// hundred. A RAW is shown by the preview the camera embedded in it (an X-T4's is 4416
/// pixels, read in a fifth of a second); the RAW itself is decoded only to zoom in, which
/// takes about a second and a half.
@MainActor
final class ViewerImages {
    static let shared = ViewerImages()

    private final class Entry {
        let thumbnail: Thumbnail

        init(_ thumbnail: Thumbnail) {
            self.thumbnail = thumbnail
        }
    }

    private let screen = NSCache<NSString, Entry>()
    private var reading: [NSString: Task<Thumbnail?, Never>] = [:]
    private var ahead: Task<Void, Never>?
    private var whole: (key: NSString, task: Task<Thumbnail?, Never>)?

    /// A RAW's own preview is shown when it's at least this big.
    static let rawPreviewAtLeast = 1280

    init() {
        screen.totalCostLimit = 512 << 20
    }

    /// The long edge to read for `pixels`, rounded up to a step: a window being resized
    /// doesn't read the photo again at every size it passes through.
    nonisolated static func edge(for pixels: Double) -> Int {
        let step = 512
        guard pixels.isFinite, pixels > 0 else { return step }
        return max(step, Int((pixels / Double(step)).rounded(.up)) * step)
    }

    func cached(_ file: CardFile, edge: Int) -> Thumbnail? {
        screen.object(forKey: Self.key(file, edge))?.thumbnail
    }

    /// The picture no bigger than `edge` pixels on its long edge. Asked for twice at once,
    /// it's read once.
    func image(_ file: CardFile, edge: Int) async -> Thumbnail? {
        let key = Self.key(file, edge)
        if let hit = screen.object(forKey: key) { return hit.thumbnail }
        if let task = reading[key] { return await task.value }
        let task = Task {
            let thumbnail = await Thumbnailer.thumbnail(
                for: file.url, kind: file.kind, maxPixelSize: edge,
                embeddedAtLeast: file.kind == .raw ? Self.rawPreviewAtLeast : nil
            )
            if let thumbnail { screen.setObject(Entry(thumbnail), forKey: key, cost: thumbnail.byteCost) }
            reading[key] = nil
            return thumbnail
        }
        reading[key] = task
        return await task.value
    }

    /// Reads these ahead, one at a time in the order given, instead of what it was reading
    /// ahead before. One already being read finishes, and is kept.
    func readAhead(_ files: [CardFile], edge: Int) {
        ahead?.cancel()
        ahead = Task {
            for file in files {
                if Task.isCancelled { return }
                _ = await image(file, edge: edge)
            }
        }
    }

    /// Every pixel of a still. Only the last one asked for is kept.
    func fullSize(_ file: CardFile) async -> Thumbnail? {
        let key = Self.key(file, 0)
        if let whole, whole.key == key { return await whole.task.value }
        let task = Task { await Thumbnailer.fullSize(for: file.url, kind: file.kind) }
        whole = (key, task)
        return await task.value
    }

    /// The viewer's closed: a whole photo is a hundred megabytes.
    func forgetFullSize() {
        whole = nil
        ahead?.cancel()
    }

    private nonisolated static func key(_ file: CardFile, _ edge: Int) -> NSString {
        "\(file.url.path(percentEncoded: false))|\(file.size)|\(file.modificationDate.timeIntervalSince1970)|\(edge)" as NSString
    }
}
