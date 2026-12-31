import Foundation

/// The folders that are the archive — the import folder, its backup, each mirror's two ends,
/// the locations, whatever's open to import from — where nothing but an import, a mirror or
/// the straightener writes. A stray copy in one would be backed up for good, as if it were a
/// photo.
public struct ArchiveRoots: Sendable, Hashable {
    private let roots: [String]

    /// Empty paths, from settings that aren't set, are left out.
    public init(_ paths: [String]) {
        roots = paths.filter { !$0.isEmpty }
    }

    /// The root a new file at `url` would be in, if any. It follows links, which asks the disk:
    /// off the main actor, where a drive can be asleep.
    public func root(containing url: URL) -> String? {
        let target = Self.comparable(url.deletingLastPathComponent())
        return roots.first { target.starts(with: Self.comparable(URL(filePath: $0, directoryHint: .isDirectory))) }
    }

    /// A folder's path, one spelling per place: links followed, the Data volume's firmlinks
    /// and case set aside.
    static func comparable(_ url: URL) -> [String] {
        var path = url.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
        let data = "/System/Volumes/Data"
        if path.hasPrefix(data + "/") { path.removeFirst(data.count) }
        return path.split(separator: "/").map { $0.lowercased() }
    }
}
