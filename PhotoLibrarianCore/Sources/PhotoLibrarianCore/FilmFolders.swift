import Foundation

/// Which film roll a folder is, by the details the library keeps (`RollDetailsRecord`).
///
/// A roll's folder is kept relative to the root it's filed under, so it's matched by the end
/// of a folder's path. `film/2026/Roll8264 G200 2343` is the roll under the import folder,
/// under its backup, and anywhere else with the same layout. That takes no file system: a NAS
/// that's asleep, or unplugged, still has its rolls.
public struct FilmFolders: Sendable {
    public let records: [RollDetailsRecord]

    public init(_ records: [RollDetailsRecord]) {
        self.records = records
    }

    public var isEmpty: Bool { records.isEmpty }

    /// The roll an absolute folder path is, if it's one.
    public func roll(atFolder folder: String) -> RollDetailsRecord? {
        let folder = folder.trimmingSlashes
        // The longest that matches, should one roll's folder end another's.
        return records
            .filter { folder == $0.folder || folder.hasSuffix("/" + $0.folder) }
            .max { $0.folder.count < $1.folder.count }
    }

    /// Rolls whose folder is in none of `folders` any more, while their frames are together in
    /// a folder that is no other roll's: they were renamed, in Lightroom or in Finder. Each
    /// comes with where that folder is relative to the innermost of `roots` it's in.
    ///
    /// It's only taken as the roll when it's plainly the same folder: nine in ten of the roll's
    /// frames are in it, nine in ten of what's in it are the roll's frames, and every folder
    /// that's like that is the same one under its root (the import folder's copy and the
    /// backup's). Another copy somewhere else, an export of it, leaves the roll where it was.
    /// `folders` are absolute paths, each with the names of the files in it, and must be
    /// every folder there is: a folder that hasn't been read yet would look moved.
    public func moved(folders: [String: Set<String>], roots: [String]) -> [(id: Int64, folder: String)] {
        var found = Set<Int64>()
        var taken = Set<String>()
        for folder in folders.keys {
            guard let id = roll(atFolder: folder)?.id else { continue }
            found.insert(id)
            taken.insert(folder)
        }
        var moves: [(id: Int64, folder: String)] = []
        for record in records {
            guard let id = record.id, !found.contains(id), !record.frames.isEmpty else { continue }
            let frames = Set(record.frames)
            let candidates = folders.filter { folder, names in
                guard !taken.contains(folder) else { return false }
                let shared = Double(names.intersection(frames).count)
                return shared >= Double(frames.count) * 0.9 && shared >= Double(names.count) * 0.9
            }
            let relatives = Set(candidates.keys.map { Self.relative($0, roots: roots) })
            guard relatives.count == 1, let relative = relatives.first ?? nil else { continue }
            taken.formUnion(candidates.keys)
            moves.append((id, relative))
        }
        return moves
    }

    /// Where a folder is under the innermost of `roots` it's in: `film/2026/Roll8264 G200 2343`.
    /// Nil when it's in none, or is a root.
    public static func relative(_ folder: String, roots: [String]) -> String? {
        let folder = folder.count > 1 && folder.hasSuffix("/") ? String(folder.dropLast()) : folder
        guard let root = roots.filter({ LibraryItem.isUnder(folder, $0) }).max(by: { $0.count < $1.count }),
              folder.count > root.count
        else { return nil }
        return String(folder.dropFirst(root.count)).trimmingSlashes
    }

    /// Where a folder is filed: under the import folder or its backup, which share a layout
    /// (`film/2026/Roll8264 G200 2343` in both), and otherwise under the innermost location.
    /// So a location that holds the whole drive keys a roll the way the import folder does.
    public static func relative(_ folder: String, archive: [String], locations: [String]) -> String? {
        relative(folder, roots: archive) ?? relative(folder, roots: locations)
    }

    /// Whether a folder is filed as film: under a folder named `film`, below its root.
    public static func isUnderFilm(_ relative: String) -> Bool {
        relative.split(separator: "/").dropLast().contains { $0.lowercased() == "film" }
    }
}
