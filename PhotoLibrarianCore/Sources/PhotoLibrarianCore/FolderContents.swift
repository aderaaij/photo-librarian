import Foundation

/// A photo or video in a folder, stacked with its RAW+JPEG partner if it has one.
public struct FolderItem: Shot, Sendable, Hashable, Identifiable {
    /// The path without the extension, lowercased: what a pair's files have in common.
    public let id: String
    /// The shared base name, e.g. `DSCF1234`.
    public let name: String
    public let files: [CardFile]

    public init(id: String, name: String, files: [CardFile]) {
        self.id = id
        self.name = name
        self.files = files
    }

    /// Each of this shot's files as a tile of its own, for when pairs aren't stacked.
    public var unstacked: [FolderItem] {
        guard files.count > 1 else { return [self] }
        return files.map { FolderItem(id: $0.url.path(percentEncoded: false), name: name, files: [$0]) }
    }
}

/// What one folder holds: the folders in it, and its photos and videos.
///
/// One level only, never a walk. Listing a folder is one request even on a network share;
/// walking everything beneath one isn't — over SMB, that's a few hundred files a second.
/// It skips what the card scanner skips: hidden files, exFAT's `._` files, and the
/// folders macOS, Windows and Synology keep for themselves (`@eaDir`, `#recycle`).
public struct FolderContents: Sendable, Hashable {
    public let folder: URL
    /// By name, the way the Finder sorts: `2` before `10`.
    public let subfolders: [URL]
    /// By name, the same way.
    public let items: [FolderItem]
    /// Files that aren't photos or videos — sidecars, catalogs, notes. Counted, not shown.
    public let otherFileCount: Int

    public var isEmpty: Bool { subfolders.isEmpty && items.isEmpty }

    /// Lists `folder`. It throws when the folder isn't there or can't be read.
    @concurrent
    public static func read(_ folder: URL) async throws -> FolderContents {
        try list(folder)
    }

    static func list(_ folder: URL) throws -> FolderContents {
        let keys: [URLResourceKey] = [
            .isRegularFileKey, .isDirectoryKey, .isPackageKey, .fileSizeKey, .contentModificationDateKey,
        ]
        let urls = try FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]
        )
        var subfolders: [URL] = []
        var files: [CardFile] = []
        var others = 0
        for url in urls {
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isDirectory == true {
                // A package — a Photos library, Lightroom's previews — is one file to the
                // Finder, and its insides aren't for browsing.
                if values?.isPackage != true, !CardScanner.isIgnoredFolder(url) { subfolders.append(url) }
            } else if let file = CardScanner.mediaFile(url, values) {
                files.append(file)
            } else if values?.isRegularFile == true {
                others += 1
            }
        }
        let items = CardScanner.group(files).map { files in
            let base = files[0].url.deletingPathExtension()
            return FolderItem(id: base.path(percentEncoded: false).lowercased(), name: base.lastPathComponent, files: files)
        }
        return FolderContents(
            folder: folder,
            subfolders: subfolders.sorted { byName($0.lastPathComponent, $1.lastPathComponent) },
            items: items.sorted { $0.name == $1.name ? $0.id < $1.id : byName($0.name, $1.name) },
            otherFileCount: others
        )
    }

    private static func byName(_ a: String, _ b: String) -> Bool {
        a.localizedStandardCompare(b) == .orderedAscending
    }
}

extension URL {
    /// One spelling per folder, whichever way the URL was made: standardized, and without a
    /// trailing slash.
    public var folderKey: String {
        let path = standardizedFileURL.path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    /// Whether a folder is here right now. It asks the file system, which for an asleep NAS
    /// can take seconds, so ask off the main actor.
    public var isExistingFolder: Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path(percentEncoded: false), isDirectory: &isDirectory)
            && isDirectory.boolValue
    }

    /// A folder to copy into or from right now: there — and, under `/Volumes`, on a drive
    /// of its own. A folder left at a drive's mount point once the drive has gone is on
    /// the boot disk: copying into it would fill the boot disk with the backup, and
    /// comparing against it would find everything missing.
    public var isAvailableFolder: Bool {
        guard isExistingFolder else { return false }
        guard standardizedFileURL.path(percentEncoded: false).hasPrefix("/Volumes/") else { return true }
        let values = try? resourceValues(forKeys: [.volumeIsRootFileSystemKey])
        return values?.volumeIsRootFileSystem != true
    }

    /// `Photo SSD` for anything under `/Volumes/Photo SSD`, `This Mac` otherwise. Worked out
    /// from the path, so it's known while the drive is unplugged and can't be asked its name.
    public var driveName: String {
        let components = pathComponents
        if components.count > 2, components[1] == "Volumes" { return components[2] }
        return "This Mac"
    }
}
