import Foundation

/// One file on a card.
public struct CardFile: Sendable, Hashable {
    public let url: URL
    public let kind: MediaKind
    public let size: Int64
    public let modificationDate: Date

    public init(url: URL, kind: MediaKind, size: Int64, modificationDate: Date) {
        self.url = url
        self.kind = kind
        self.size = size
        self.modificationDate = modificationDate
    }

    public var name: String { url.lastPathComponent }
}

/// One tile's worth of files: a photo or a video, or a RAW and its JPEG.
public protocol Shot {
    /// RAW first, then JPEG/HEIF, then video.
    var files: [CardFile] { get }
}

extension Shot {
    public var totalSize: Int64 { files.reduce(0) { $0 + $1.size } }

    public var isVideo: Bool { files.allSatisfy { $0.kind == .video } }

    /// The file to open in Quick Look: the camera's JPEG looks like what the camera showed.
    public var previewFile: CardFile { files.first { $0.kind == .image } ?? files[0] }

    /// The file to make a grid thumbnail from. A RAF's embedded preview is large enough
    /// to scale down (~20 ms); an X-T4 JPEG's EXIF thumbnail is 160 px, so a JPEG has to be
    /// decoded whole (~100 ms).
    public var thumbnailFile: CardFile { files.first { $0.kind == .raw } ?? previewFile }

    /// `RAF + JPG`.
    public var formatLabel: String {
        files.map { $0.url.pathExtension.uppercased() }.joined(separator: " + ")
    }
}

/// What the import grid shows as one tile: a shot, which may be a RAW+JPEG pair.
public struct CardItem: Shot, Sendable, Hashable, Identifiable {
    /// The path from the card's root without the extension, e.g. `DCIM/100_FUJI/DSCF1234`.
    public let id: String
    /// The shared base name, e.g. `DSCF1234`.
    public let name: String
    public let files: [CardFile]
    public let capture: CaptureTime
    public let metadata: PhotoMetadata

    /// The folder the shot's files are in. For film scans, that folder is the roll.
    public var folder: URL { files[0].url.deletingLastPathComponent() }
    public var folderPath: String { folder.path(percentEncoded: false) }

    /// This shot as just one of its files — half of a pair, shown on its own.
    public func narrowed(to file: CardFile) -> CardItem {
        CardItem(
            id: "\(id).\(file.url.pathExtension)",
            name: name,
            files: [file],
            capture: capture,
            metadata: metadata
        )
    }
}

/// Finds what can be imported on a card, or in any folder.
public enum CardScanner {
    /// Folders cameras, Windows, macOS and Synology put on volumes, and Lightroom in its sync
    /// folders. None of them hold photos. The folders in `Mirror.defaultExcludes` are here
    /// too, so Locations shows what a backup copies.
    static let ignoredFolders: Set<String> = [
        ".Spotlight-V100", ".fseventsd", ".Trashes", ".TemporaryItems", ".DocumentRevisions-V100",
        "System Volume Information", "$RECYCLE.BIN", "@eaDir", "#recycle",
        "SynologyDrive", "downloaded-smart-previews",
    ]

    /// A volume is a camera card when it has a `DCIM` folder at its root — the DCF layout
    /// every camera writes.
    public static func isCameraCard(_ volume: URL) -> Bool {
        var isDirectory: ObjCBool = false
        let dcim = volume.appending(path: "DCIM", directoryHint: .isDirectory)
        return FileManager.default.fileExists(atPath: dcim.path(percentEncoded: false), isDirectory: &isDirectory)
            && isDirectory.boolValue
    }

    /// Every importable file under `root`, grouped into shots and ordered by capture time.
    @concurrent
    public static func scan(_ root: URL) async throws -> [CardItem] {
        let files = try listMedia(in: root)
        let items = await readMetadata(group(files), root: root)
        Log.cards.notice(
            "Scanned \(root.path(percentEncoded: false), privacy: .public): \(files.count) files in \(items.count) items"
        )
        return items
    }

    /// Synchronous on purpose: a `DirectoryEnumerator` cannot be iterated from an async
    /// context in Swift 6.
    static func listMedia(in root: URL) throws -> [CardFile] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: root.path(percentEncoded: false)])
        }
        var files: [CardFile] = []
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isDirectory == true {
                if isIgnoredFolder(url) { enumerator.skipDescendants() }
                continue
            }
            if let file = mediaFile(url, values) { files.append(file) }
        }
        return files
    }

    /// Whether a walk leaves a folder out, along with everything in it.
    static func isIgnoredFolder(_ url: URL) -> Bool {
        ignoredFolders.contains(url.lastPathComponent)
    }

    /// The photo or video at `url`, or nil for anything else. Needs `isRegularFileKey`,
    /// `fileSizeKey` and `contentModificationDateKey` in `values`.
    static func mediaFile(_ url: URL, _ values: URLResourceValues?) -> CardFile? {
        // `._name` is exFAT's AppleDouble sidecar for `name`, not a photo.
        guard values?.isRegularFile == true, !url.lastPathComponent.hasPrefix("._"),
              let kind = MediaKind.of(url)
        else { return nil }
        return CardFile(
            url: url,
            kind: kind,
            size: Int64(values?.fileSize ?? 0),
            modificationDate: values?.contentModificationDate ?? .distantPast
        )
    }

    /// A RAW and its JPEG share a folder and a base name: one shot.
    static func group(_ files: [CardFile]) -> [[CardFile]] {
        let groups = Dictionary(grouping: files) {
            $0.url.deletingPathExtension().path(percentEncoded: false).lowercased()
        }
        return groups.values.map { $0.sorted { ($0.kind, $0.name) < ($1.kind, $1.name) } }
    }

    static func readMetadata(_ groups: [[CardFile]], root: URL) async -> [CardItem] {
        await withTaskGroup(of: CardItem.self) { group in
            var pending = groups.makeIterator()
            // A card is one device: a handful of reads in flight beats hundreds.
            for _ in 0..<6 {
                guard let files = pending.next() else { break }
                group.addTask { makeItem(files, root: root) }
            }
            var items: [CardItem] = []
            items.reserveCapacity(groups.count)
            while let item = await group.next() {
                items.append(item)
                if let files = pending.next() {
                    group.addTask { makeItem(files, root: root) }
                }
            }
            return items.sorted { ($0.capture, $0.name) < ($1.capture, $1.name) }
        }
    }

    /// Videos are filed by their file date. QuickTime creation dates are nominally UTC,
    /// and cameras that write local time into them would push late-evening clips into
    /// the next day's folder.
    static func makeItem(_ files: [CardFile], root: URL) -> CardItem {
        let preview = files.first { $0.kind == .image } ?? files[0]
        let metadata = preview.kind == .video ? PhotoMetadata() : MetadataReader.read(preview.url)
        let capture = metadata.capture ?? CaptureTime(fileDate: preview.modificationDate)
        let base = files[0].url.deletingPathExtension()
        return CardItem(
            id: relativePath(of: base, under: root),
            name: base.lastPathComponent,
            files: files,
            capture: capture,
            metadata: metadata
        )
    }

    static func relativePath(of url: URL, under root: URL) -> String {
        let path = withoutPrivatePrefix(url.path(percentEncoded: false))
        var base = withoutPrivatePrefix(root.path(percentEncoded: false))
        if !base.hasSuffix("/") { base += "/" }
        return path.hasPrefix(base) ? String(path.dropFirst(base.count)) : path
    }

    /// `/private/var/x` and `/var/x` are the same place — macOS links `/var`, `/tmp` and
    /// `/etc` into `/private`, and the enumerator hands back whichever spelling it likes.
    static func withoutPrivatePrefix(_ path: String) -> String {
        for linked in ["/private/var/", "/private/tmp/", "/private/etc/"] where path.hasPrefix(linked) {
            return String(path.dropFirst("/private".count))
        }
        return path
    }
}
