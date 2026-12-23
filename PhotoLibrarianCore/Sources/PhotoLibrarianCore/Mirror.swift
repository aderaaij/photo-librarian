import Foundation

/// A folder kept copied into another, one way, never deleting: how the archive gets its
/// second copy of everything, not just what the app imported. What `sync-photo-archive.sh`
/// did with rsync.
///
/// The one rule holds: nothing is ever deleted, and a file at the destination is never
/// replaced — except by a mirror set to `.replaceWithNewer`, which exists for files that
/// are meant to change, like a Lightroom catalog, and never for photos. Even then the new
/// copy is written aside, verified, and only then renamed over the old one.
public struct Mirror: Codable, Sendable, Hashable, Identifiable {
    public enum Changed: String, Codable, Sendable, CaseIterable, Identifiable {
        /// A file already at the destination stays as it is. One that differs from the
        /// source is reported, never replaced. For photos: they don't change after import.
        case keep
        /// A file newer at the source replaces the destination's copy, once the new copy is
        /// verified. For what's meant to change — a Lightroom catalog.
        case replaceWithNewer

        public var id: Self { self }
    }

    public var id: UUID
    public var name: String
    /// The folder copied from. It has to exist: an unplugged drive skips the mirror.
    public var source: String
    /// The folder copied into. It has to exist too; nothing ever creates it.
    public var destination: String
    /// Which of the source's own entries are copied, as patterns like `20*`. Empty means
    /// all of them.
    public var include: [String]
    /// Names left out at any depth, as patterns like `*Previews.lrdata`.
    public var exclude: [String]
    public var changed: Changed
    /// Bundle identifiers of apps that, while running, keep the mirror from running because
    /// they're writing its files: Lightroom and its live catalog.
    public var pausedWhileRunning: [String]
    /// Files in the source's own folder that mean it's in use, as patterns: while one is
    /// there and not empty, the mirror waits. Lightroom's lock, and a catalog's write-ahead
    /// log — a catalog copied without the log it still needs isn't the catalog.
    public var waitWhilePresent: [String]
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        source: String,
        destination: String,
        include: [String] = [],
        exclude: [String] = Mirror.defaultExcludes,
        changed: Changed = .keep,
        pausedWhileRunning: [String] = [],
        waitWhilePresent: [String] = [],
        isEnabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.source = source
        self.destination = destination
        self.include = include
        self.exclude = exclude
        self.changed = changed
        self.pausedWhileRunning = pausedWhileRunning
        self.waitWhilePresent = waitWhilePresent
        self.isEnabled = isEnabled
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, source, destination, include, exclude, changed, pausedWhileRunning, waitWhilePresent, isEnabled
    }

    /// Anything but where from and where to can be missing — saved by an older version, or
    /// written by hand for a test run — and takes its default.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        source = try values.decode(String.self, forKey: .source)
        destination = try values.decode(String.self, forKey: .destination)
        name = try values.decodeIfPresent(String.self, forKey: .name) ?? URL(filePath: source).lastPathComponent
        include = try values.decodeIfPresent([String].self, forKey: .include) ?? []
        exclude = try values.decodeIfPresent([String].self, forKey: .exclude) ?? Self.defaultExcludes
        changed = try values.decodeIfPresent(Changed.self, forKey: .changed) ?? .keep
        pausedWhileRunning = try values.decodeIfPresent([String].self, forKey: .pausedWhileRunning) ?? []
        waitWhilePresent = try values.decodeIfPresent([String].self, forKey: .waitWhilePresent) ?? []
        isEnabled = try values.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
    }

    /// Hidden files are always left out. These are the rest of what macOS, Windows and
    /// Synology leave on volumes, and what Lightroom keeps in sync folders.
    public static let defaultExcludes = [
        "Icon\r", "System Volume Information", "$RECYCLE.BIN", "@eaDir", "#recycle",
        "SynologyDrive", "downloaded-smart-previews",
    ]

    /// Lightroom Classic.
    public static let lightroomBundleID = "com.adobe.LightroomClassicCC7"

    /// What a Lightroom catalog folder's backup leaves out: previews and helper caches,
    /// which Lightroom rebuilds and which dwarf the catalog itself, and the files SQLite
    /// keeps beside a catalog that's open. A backup never deletes, so a write-ahead log
    /// copied once would sit beside every newer catalog after it — and be replayed into
    /// whichever one is restored.
    public static let lightroomCacheExcludes = [
        "*Previews.lrdata", "*Helper.lrdata", "*Sync.lrdata",
        "*.lrcat-wal", "*.lrcat-shm", "*.lrcat-journal", "*.lrcat.lock",
    ]

    /// Lightroom has its catalog open, or didn't close it cleanly.
    public static let lightroomInUse = ["*.lrcat.lock", "*.lrcat-wal"]

    // MARK: Presets

    /// The import folder's backup: every photo, never replaced.
    public static func photoArchive(source: String, destination: String) -> Mirror {
        Mirror(name: "Photos", source: source, destination: destination)
    }

    /// The year folders under a folder like `~/Pictures`, into the same layout: `2026/…` lands
    /// in `<destination>/2026/…`.
    public static func yearFolders(source: String, destination: String) -> Mirror {
        Mirror(name: "Year Folders", source: source, destination: destination, include: ["20*"])
    }

    /// A Lightroom catalog's folder. The catalog changes with every edit, so its backup is
    /// replaced by a newer verified copy — only while Lightroom is closed, since copying a
    /// live SQLite database gives a torn one that looks fine. Previews are left out.
    public static func lightroomCatalog(source: String, destination: String) -> Mirror {
        Mirror(
            name: "Lightroom Catalog", source: source, destination: destination,
            exclude: defaultExcludes + lightroomCacheExcludes,
            changed: .replaceWithNewer,
            pausedWhileRunning: [lightroomBundleID],
            waitWhilePresent: lightroomInUse
        )
    }

    /// Whether a folder has a Lightroom catalog of its own in it: what `.replaceWithNewer` is
    /// for. Nil when the folder can't be read — its drive isn't connected, say.
    @concurrent
    public static func hasLightroomCatalog(_ folder: String) async -> Bool? {
        let url = URL(filePath: folder, directoryHint: .isDirectory)
        guard !folder.isEmpty, url.isAvailableFolder,
              let names = try? FileManager.default.contentsOfDirectory(atPath: url.path(percentEncoded: false))
        else { return nil }
        return names.contains { !$0.hasPrefix(".") && $0.lowercased().hasSuffix(".lrcat") }
    }

    public var sourceURL: URL { URL(filePath: source, directoryHint: .isDirectory) }
    public var destinationURL: URL { URL(filePath: destination, directoryHint: .isDirectory) }
}

/// A file as a mirror sees it: where it is under the mirror's root, and what rsync-style
/// comparing looks at.
public struct MirrorFile: Sendable, Hashable {
    /// Under the mirror's source, e.g. `2026/09/28/IMG_2285.DNG`.
    public let relativePath: String
    public let size: Int64
    public let modified: Date

    public init(relativePath: String, size: Int64, modified: Date) {
        self.relativePath = relativePath
        self.size = size
        self.modified = modified
    }
}

/// A file at both ends that isn't the same at both.
public struct MirrorDifference: Sendable, Hashable {
    public let source: MirrorFile
    public let destinationSize: Int64
    public let destinationModified: Date
    /// The destination's file is spelled another way (`DSCF6307.jpg` for `DSCF6307.JPG`): how.
    /// Nil when the names are the same.
    public let otherSpelling: String?

    public init(source: MirrorFile, destinationSize: Int64, destinationModified: Date, otherSpelling: String? = nil) {
        self.source = source
        self.destinationSize = destinationSize
        self.destinationModified = destinationModified
        self.otherSpelling = otherSpelling
    }

    /// What the destination has, when it isn't simply a different file of the same name.
    public var explanation: String? { otherSpelling.map(Self.caseClash) }

    static func caseClash(_ spelling: String) -> String {
        "A different file whose name differs only in case: \(spelling)"
    }
}

/// What a mirror would do: the source and destination compared, nothing copied. This is
/// also the health check — what's only on one drive.
public struct MirrorPlan: Sendable {
    public let mirror: Mirror
    public let checkedAt: Date
    public var sourceFileCount = 0
    public var sourceBytes: Int64 = 0
    /// At both ends, the same size and date.
    public var inSync = 0
    /// Only at the source: copied when the mirror runs.
    public var missing: [MirrorFile] = []
    /// Newer at the source: replaced when the mirror is `.replaceWithNewer`, reported
    /// otherwise.
    public var changed: [MirrorDifference] = []
    /// At both ends but different, and not newer at the source — or different in size under
    /// `.keep`: left alone, and reported. So is a different file whose name differs only in
    /// case, where the destination takes the two names for one (`MirrorDifference.otherSpelling`).
    public var conflicts: [MirrorDifference] = []
    /// Source folders that couldn't be read, relative to the source.
    public var unreadable: [String] = []

    public init(mirror: Mirror, checkedAt: Date = .now) {
        self.mirror = mirror
        self.checkedAt = checkedAt
    }

    /// What a run would copy: everything missing, and what changed when that's replaced.
    public var toCopy: [MirrorFile] {
        mirror.changed == .replaceWithNewer ? missing + changed.map(\.source) : missing
    }

    public var bytesToCopy: Int64 { toCopy.reduce(0) { $0 + $1.size } }

    /// Nothing to copy, and nothing to worry about.
    public var isInSync: Bool { toCopy.isEmpty && conflicts.isEmpty && unreadable.isEmpty }
}

/// How a mirror's compare is going: folders are listed one at a time.
public struct MirrorProgress: Sendable, Equatable {
    public var foldersDone: Int
    public var folderCount: Int
    public var currentFolder: String?

    public init(foldersDone: Int, folderCount: Int, currentFolder: String?) {
        self.foldersDone = foldersDone
        self.folderCount = folderCount
        self.currentFolder = currentFolder
    }

    public var fraction: Double { folderCount > 0 ? min(1, Double(foldersDone) / Double(folderCount)) : 0 }
}

/// What a mirror run did.
public struct MirrorReport: Sendable {
    /// New copies, verified.
    public var copied = 0
    /// Older copies replaced by verified newer ones (`.replaceWithNewer` only).
    public var replaced = 0
    public var bytesCopied: Int64 = 0
    public var failures: [FileFailure] = []
    public var cancelled = false
    /// Stopped because `shouldPause` said so, or a `waitWhilePresent` file appeared:
    /// Lightroom opened mid-run, say.
    public var paused = false
    /// The file that appeared, when that's why it paused.
    public var pausedFor: String?
    /// Files left for the next run: written to in the last minute, or changed since the
    /// compare. Copying a file while it's still being written gives a torn copy that looks
    /// complete — and under `.keep` it would never be fixed.
    public var deferred = 0

    public init() {}
}

public enum MirrorError: Error, LocalizedError, Equatable {
    /// The drive or folder isn't there.
    case sourceUnavailable(String)
    case destinationUnavailable(String)
    /// The source and destination overlap: one inside the other would copy into itself.
    case overlapping
    /// A `waitWhilePresent` file is there: whatever writes the source is at it.
    case inUse(String)

    public var errorDescription: String? {
        switch self {
        case .sourceUnavailable(let path): "\(URL(filePath: path).driveName) isn't connected, or \(path) isn't there."
        case .destinationUnavailable(let path): "\(URL(filePath: path).driveName) isn't connected, or \(path) isn't there."
        case .overlapping: "The folder copied from and the folder copied into can't be inside one another."
        case .inUse(let name): "\(name) says it's in use. The backup waits until it's closed."
        }
    }
}
