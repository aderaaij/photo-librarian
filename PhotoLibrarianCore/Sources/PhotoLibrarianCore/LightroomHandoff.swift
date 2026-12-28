import Foundation

/// Handing what's imported to Lightroom Classic.
///
/// The app never writes a Lightroom catalog. A plug-in inside Lightroom does
/// (`LightroomPlugIn`): it asks `photolib lightroom pending` what's new, adds each file
/// where it is with the SDK's `catalog:addPhoto`, and says how that went. So Lightroom
/// changes its own catalog, as Synchronize Folder would, and only ever by adding.
///
/// What's handed over is what an import placed while "Add imports to Lightroom Classic" was
/// on (`ImportedFile.lightroomQueuedAt`): files new in the import folder, never one found
/// already there, and never anything else that turns up in a folder. A file stays in line
/// until the plug-in says it's in the catalog, so Lightroom being closed, or quitting halfway,
/// loses nothing: it's offered again, and one that's in the catalog by then is found there.
public enum LightroomHandoff {
    public struct Offer: Sendable {
        /// To add now, a RAW before the picture beside it.
        public var files: [ImportedFile] = []
        /// Everything still to hand over, those included.
        public var waiting = 0
        /// Of those, files whose drive isn't connected. They wait for it: Lightroom can't add
        /// what it can't read, and a refusal would park them.
        public var held = 0

        public init() {}
    }

    /// What Lightroom is to be given now: at most `limit` files (0: all) that are where their
    /// import put them.
    ///
    /// A file that has gone since — deleted or moved, as surely as `Importer.isGone` can
    /// tell — is taken out of line (`LibraryStore.markGoneFromPrimary`): there's nothing to add.
    @concurrent
    public static func offer(from store: LibraryStore, limit: Int) async throws -> Offer {
        let all = try store.lightroomWaiting()
            .map { (key: sortKey($0.file), entry: $0) }
            .sorted { $0.key < $1.key }
            .map(\.entry)
        let limit = limit > 0 ? limit : Int.max
        var offer = Offer()
        var gone: [Int64] = []
        var reachable: [String: Bool] = [:]
        for entry in all {
            let root = URL(filePath: entry.primaryRoot, directoryHint: .isDirectory)
            let isThere = reachable[entry.primaryRoot] ?? Destination(root: root).isAvailable
            reachable[entry.primaryRoot] = isThere
            guard isThere else {
                offer.held += 1
                continue
            }
            guard offer.files.count < limit else { continue }
            if let id = entry.file.id, Importer.isGone(entry.file.primaryPath, under: root) {
                gone.append(id)
                continue
            }
            offer.files.append(entry.file)
        }
        if !gone.isEmpty {
            try store.markGoneFromPrimary(gone)
            Log.store.notice("\(gone.count) files for Lightroom have gone from the import folder: taken out of line")
        }
        offer.waiting = all.count - gone.count
        return offer
    }

    /// By folder, then name, a RAW before the picture rendered from it: Lightroom meets the
    /// RAW first, whichever way it's set to treat the JPEG beside one.
    static func sortKey(_ file: ImportedFile) -> (String, String, Int, String) {
        let url = URL(filePath: file.primaryPath)
        let rendered: Set<String> = ["jpg", "jpeg", "heic", "hif"]
        return (
            url.deletingLastPathComponent().path(percentEncoded: false),
            url.deletingPathExtension().lastPathComponent.lowercased(),
            rendered.contains(url.pathExtension.lowercased()) ? 1 : 0,
            url.lastPathComponent
        )
    }
}
