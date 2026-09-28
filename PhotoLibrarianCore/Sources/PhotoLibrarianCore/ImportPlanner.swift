import Foundation

/// What a destination already holds under a file's name.
public enum Existing: Sendable, Hashable {
    case absent
    /// Same name and size: this file, imported before. The copier still compares bytes
    /// before it counts as a copy.
    case sameSize
    /// Same name, different size: another file. Never overwritten.
    case different
}

/// One file's way to its destinations.
public struct PlannedFile: Sendable, Hashable {
    public let source: CardFile
    public let primary: URL
    public let primaryExisting: Existing
    public let backup: URL?
    public let backupExisting: Existing?
}

public enum ItemStatus: String, Sendable, Hashable {
    /// Not at the primary yet.
    case new
    /// Some of the shot's files are at the primary — the JPEG, say, but not the RAW.
    case partial
    /// Every file is at the primary already.
    case imported
    /// Not at the primary, but every file is at the backup: a year retired off the SSD.
    case archived
    /// A different file already has one of these names at a destination.
    case conflict

    /// Only what isn't there yet starts selected.
    public var selectedByDefault: Bool { self == .new || self == .partial }
}

/// A shot with its destinations worked out.
public struct PlannedItem: Sendable, Hashable, Identifiable {
    public let item: CardItem
    public let files: [PlannedFile]
    /// The folder under the primary root, e.g. `2026/09/25`.
    public let folder: String

    public var id: String { item.id }

    public var status: ItemStatus {
        if files.contains(where: { $0.primaryExisting == .different || $0.backupExisting == .different }) {
            return .conflict
        }
        let atPrimary = files.count { $0.primaryExisting == .sameSize }
        if atPrimary == files.count { return .imported }
        if atPrimary > 0 { return .partial }
        if files.allSatisfy({ $0.backupExisting == .sameSize }) { return .archived }
        return .new
    }
}

extension PlannedItem {
    public var fileURLs: [URL] { files.map(\.source.url) }

    /// One item per file: a RAW+JPEG pair shown as two tiles. Each half keeps the pair's
    /// capture time and folder, and gets a status of its own.
    public var unstacked: [PlannedItem] {
        guard files.count > 1 else { return [self] }
        return files.map { PlannedItem(item: item.narrowed(to: $0.source), files: [$0], folder: folder) }
    }

    /// The files picked when a card is read: only what isn't at the primary yet, and
    /// nothing from a shot with a name clash.
    public var defaultSelection: [URL] {
        guard status.selectedByDefault else { return [] }
        return files.filter { $0.primaryExisting == .absent }.map(\.source.url)
    }

    /// This item with only the files in `urls` — the RAW of a pair, say — or nil when it has
    /// none of them.
    public func restricted(to urls: Set<URL>) -> PlannedItem? {
        let kept = files.filter { urls.contains($0.source.url) }
        if kept.isEmpty { return nil }
        return kept.count == files.count ? self : PlannedItem(item: item, files: kept, folder: folder)
    }
}

public enum ImportPlanner {
    /// Works out where every file goes and what is already there.
    @concurrent
    public static func plan(
        _ items: [CardItem], primary: Destination, backup: Destination?, filing: Filing = .byCaptureDate
    ) async -> [PlannedItem] {
        var listings = FolderListings()
        let primaryCaseSensitive = primary.isCaseSensitive
        let backupCaseSensitive = backup?.isCaseSensitive ?? false
        var planned: [PlannedItem] = []
        planned.reserveCapacity(items.count)
        for item in items {
            let values = filing.values(for: item)
            let primaryFolder = primary.folder(for: values)
            let backupFolder = backup?.folder(for: values)
            var files: [PlannedFile] = []
            for file in item.files {
                var backupExisting: Existing?
                if let backupFolder {
                    backupExisting = listings.existing(file, in: backupFolder, caseSensitive: backupCaseSensitive)
                }
                files.append(PlannedFile(
                    source: file,
                    primary: primaryFolder.appending(path: file.name, directoryHint: .notDirectory),
                    primaryExisting: listings.existing(file, in: primaryFolder, caseSensitive: primaryCaseSensitive),
                    backup: backupFolder?.appending(path: file.name, directoryHint: .notDirectory),
                    backupExisting: backupExisting
                ))
            }
            planned.append(PlannedItem(
                item: item,
                files: files,
                folder: primary.template.relativePath(for: values)
            ))
        }
        return planned
    }
}

/// Lists each destination folder once. Over SMB a listing is one round trip; a stat per
/// file would be hundreds.
struct FolderListings {
    private struct Listing {
        var sizes: [String: Int64] = [:]
        var foldedSizes: [String: Int64] = [:]
    }

    private var cache: [String: Listing] = [:]

    mutating func existing(_ file: CardFile, in folder: URL, caseSensitive: Bool) -> Existing {
        let listing = listing(of: folder)
        // On a case-insensitive disk `dscf0001.jpg` and `DSCF0001.JPG` are the same name.
        let size = listing.sizes[file.name] ?? (caseSensitive ? nil : listing.foldedSizes[file.name.lowercased()])
        guard let size else { return .absent }
        return size == file.size ? .sameSize : .different
    }

    private mutating func listing(of folder: URL) -> Listing {
        let key = folder.path(percentEncoded: false)
        if let cached = cache[key] { return cached }
        var listing = Listing()
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]
        )) ?? []
        for url in urls {
            let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? -1)
            listing.sizes[url.lastPathComponent] = size
            listing.foldedSizes[url.lastPathComponent.lowercased()] = size
        }
        cache[key] = listing
        return listing
    }
}
