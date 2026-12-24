import Foundation
import GRDB

/// One copy of a photo or video on one drive, as the library last found it.
public struct IndexedFile: Codable, Sendable, Hashable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "file"

    public var path: String
    /// The folder it's in, the way the walk spelled it: no trailing slash.
    public var folder: String
    public var name: String
    public var size: Int64
    /// Its modification date, in seconds since 1970.
    public var modified: Double
    public var kind: MediaKind
    /// What's in it (`IndexedContent`): the same for every copy.
    public var fingerprint: String

    public init(
        path: String, folder: String, name: String, size: Int64, modified: Double, kind: MediaKind, fingerprint: String
    ) {
        self.path = path
        self.folder = folder
        self.name = name
        self.size = size
        self.modified = modified
        self.kind = kind
        self.fingerprint = fingerprint
    }
}

/// What's in a file, whichever drives hold copies of it: its fingerprint
/// (`ContentHash.quick`), and what its headers say.
///
/// Read once for all its copies. Like the fingerprint, it only ever groups and finds
/// photos: it never drives an action.
public struct IndexedContent: Codable, Sendable, Hashable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "content"

    public var fingerprint: String
    /// `2026-09-25 14:03:22`: the camera's wall clock (`CaptureTime`), which sorts as text.
    public var capture: String
    public var captureSource: CaptureTime.Source
    public var cameraMake: String?
    public var cameraModel: String?
    public var lensModel: String?
    public var focalLength: Double?
    public var fNumber: Double?
    public var exposureTime: Double?
    public var iso: Int?
    /// As it's shown: turned by its orientation.
    public var width: Int?
    public var height: Int?
    public var latitude: Double?
    public var longitude: Double?

    public init(fingerprint: String, capture: CaptureTime, metadata: PhotoMetadata) {
        self.fingerprint = fingerprint
        self.capture = capture.description
        captureSource = capture.source
        cameraMake = metadata.cameraMake
        cameraModel = metadata.cameraModel
        lensModel = metadata.lensModel
        focalLength = metadata.focalLength
        fNumber = metadata.fNumber
        exposureTime = metadata.exposureTime
        iso = metadata.iso
        if let w = metadata.pixelWidth, let h = metadata.pixelHeight {
            let turned = (5...8).contains(metadata.orientation ?? 1)
            width = turned ? h : w
            height = turned ? w : h
        }
        latitude = metadata.latitude
        longitude = metadata.longitude
    }

    public var captureTime: CaptureTime? { CaptureTime(stored: capture, source: captureSource) }
}

/// A folder as the library last read it. Its own modification date changes when anything is
/// added to it, removed or renamed, so a folder that still has the date it was read with
/// needn't be read again: what's in it is what's recorded. Over SMB that turns minutes of
/// listing into seconds of asking.
public struct IndexedFolder: Codable, Sendable, Hashable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "folder"

    public var path: String
    /// Its modification date when it was read, in seconds since 1970. Nil when something in
    /// it couldn't be read: it's read again next time.
    public var modified: Double?
    /// The names of the folders in it.
    public var subfolders: [String]
    public var readAt: Date
}

/// One of the folders the library is made of — the import folder, its backup, an added
/// location — and when it was last gone through.
public struct IndexedRoot: Codable, Sendable, Hashable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "root"

    public var path: String
    /// When a scan last went through all of it.
    public var scannedAt: Date
}

/// The Lightroom catalog whose photos are in the index (`LightroomPhoto`): which file, as
/// it was when it was read.
public struct LightroomCatalogRecord: Codable, Sendable, Hashable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "lightroomCatalog"

    public var path: String
    public var size: Int64
    public var modified: Double
    public var readAt: Date
    public var photos: Int

    public init(path: String, size: Int64, modified: Double, readAt: Date = .now, photos: Int) {
        self.path = path
        self.size = size
        self.modified = modified
        self.readAt = readAt
        self.photos = photos
    }
}

/// A file and what's in it: one row of what the library shows.
public struct CatalogRow: Sendable, Hashable, FetchableRecord {
    public var file: IndexedFile
    public var content: IndexedContent

    public init(file: IndexedFile, content: IndexedContent) {
        self.file = file
        self.content = content
    }

    public init(row: Row) throws {
        file = try IndexedFile(row: row)
        content = try IndexedContent(row: row)
    }
}

/// What a folder holds now, to record in one go: `LibraryScanner` reads a folder, then hands
/// it all over at once, so the index never has half a folder.
public struct FolderUpdate: Sendable {
    public var folder: IndexedFolder
    /// New files, and ones that changed.
    public var files: [IndexedFile]
    /// What's in them, where it wasn't known.
    public var contents: [IndexedContent]
    /// Files that are gone from the folder.
    public var removedPaths: [String]
    /// Folders that are gone from it, with everything that was in them.
    public var removedFolders: [String]

    public init(
        folder: IndexedFolder, files: [IndexedFile], contents: [IndexedContent], removedPaths: [String],
        removedFolders: [String]
    ) {
        self.folder = folder
        self.files = files
        self.contents = contents
        self.removedPaths = removedPaths
        self.removedFolders = removedFolders
    }
}

/// The library's index: every photo and video under the folders it's made of, which copies
/// of each there are, and what's in them.
///
/// It's a cache of what's on the drives, kept apart from the import history
/// (`LibraryStore`): deleting it costs the time to read the drives again, nothing else. And
/// it only ever reads: nothing here writes to a drive.
public final class LibraryIndex: Sendable {
    let db: any DatabaseWriter

    /// `~/Library/Application Support/PhotoLibrarian/Index.sqlite`
    public static var defaultPath: String {
        URL.applicationSupportDirectory
            .appending(path: "PhotoLibrarian/Index.sqlite")
            .path(percentEncoded: false)
    }

    /// A pool, so the window can read the library while a scan writes to it.
    public init(path: String) throws {
        let url = URL(filePath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        db = try DatabasePool(path: path)
        try Self.migrator.migrate(db)
    }

    /// An index in memory, for tests and for a development build given no `-indexPath`.
    public init() throws {
        db = try DatabaseQueue()
        try Self.migrator.migrate(db)
    }

    private static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1 library index") { db in
            try db.create(table: "content") { t in
                t.primaryKey("fingerprint", .text)
                t.column("capture", .text).notNull()
                t.column("captureSource", .text).notNull()
                t.column("cameraMake", .text)
                t.column("cameraModel", .text)
                t.column("lensModel", .text)
                t.column("focalLength", .double)
                t.column("fNumber", .double)
                t.column("exposureTime", .double)
                t.column("iso", .integer)
                t.column("width", .integer)
                t.column("height", .integer)
                t.column("latitude", .double)
                t.column("longitude", .double)
            }
            try db.create(table: "file") { t in
                t.primaryKey("path", .text)
                t.column("folder", .text).notNull().indexed()
                t.column("name", .text).notNull()
                t.column("size", .integer).notNull()
                t.column("modified", .double).notNull()
                t.column("kind", .text).notNull()
                t.column("fingerprint", .text).notNull().indexed()
            }
            // A copy is known by name, size and date before it's read: see `fingerprint(ofCopy:)`.
            try db.create(index: "file_name_size", on: "file", columns: ["name", "size"])
            try db.create(table: "folder") { t in
                t.primaryKey("path", .text)
                t.column("modified", .double)
                t.column("subfolders", .text).notNull()
                t.column("readAt", .datetime).notNull()
            }
            try db.create(table: "root") { t in
                t.primaryKey("path", .text)
                t.column("scannedAt", .datetime).notNull()
            }
        }
        migrator.registerMigration("v2 Lightroom") { db in
            // What a Lightroom catalog holds about each photo, by where Lightroom has it.
            try db.create(table: "lightroomPhoto") { t in
                t.primaryKey("path", .text)
                t.column("name", .text).notNull()
                t.column("capture", .text)
                t.column("rating", .integer)
                t.column("pick", .integer).notNull()
                t.column("label", .text)
                t.column("keywords", .text).notNull()
                t.column("collections", .text).notNull()
                t.column("caption", .text)
            }
            try db.create(table: "lightroomCatalog") { t in
                t.primaryKey("path", .text)
                t.column("size", .integer).notNull()
                t.column("modified", .double).notNull()
                t.column("readAt", .datetime).notNull()
                t.column("photos", .integer).notNull()
            }
        }
        migrator.registerMigration("v3 what's in photos") { db in
            try db.create(table: "analysis") { t in
                t.primaryKey("fingerprint", .text)
                t.column("version", .integer).notNull()
                t.column("analysedAt", .datetime).notNull()
                t.column("subjectLines", .text).notNull()
                t.column("text", .text).notNull()
                t.column("isUtility", .boolean).notNull()
                t.column("score", .double).notNull()
            }
            try db.create(table: "featurePrint") { t in
                t.primaryKey("fingerprint", .text)
                t.column("version", .integer).notNull()
                t.column("data", .blob).notNull()
            }
        }
        migrator.registerMigration("v4 photos by description") { db in
            try db.create(table: "photoVector") { t in
                t.primaryKey("fingerprint", .text)
                t.column("model", .text).notNull()
                t.column("data", .blob).notNull()
            }
        }
        return migrator
    }

    // MARK: Scanning

    public func folder(_ path: String) throws -> IndexedFolder? {
        try db.read { db in try IndexedFolder.fetchOne(db, key: path) }
    }

    public func files(inFolder path: String) throws -> [IndexedFile] {
        try db.read { db in
            try IndexedFile.filter(Column("folder") == path).fetchAll(db)
        }
    }

    public func hasContent(_ fingerprint: String) throws -> Bool {
        try db.read { db in try IndexedContent.exists(db, key: fingerprint) }
    }

    /// The fingerprint of a file already read elsewhere that this one is a copy of, by the
    /// rule rsync and the mirrors go by: the same name, the same size, and dates within two
    /// seconds. Copies keep their dates (`VerifiedCopier`, rsync), so the NAS's copy of an
    /// SSD photo is known without reading it over the network.
    ///
    /// Like the fingerprint itself, it says "probably a copy": it groups, never acts.
    public func fingerprint(ofCopy name: String, size: Int64, modified: Double) throws -> String? {
        try db.read { db in
            try String.fetchOne(db, sql: """
                SELECT file.fingerprint FROM file JOIN content USING (fingerprint)
                WHERE file.name = ? AND file.size = ? AND abs(file.modified - ?) <= 2
                LIMIT 1
                """, arguments: [name, size, modified])
        }
    }

    public func apply(_ update: FolderUpdate) throws {
        try db.write { db in
            for content in update.contents { try content.save(db) }
            for file in update.files { try file.save(db) }
            for path in update.removedPaths { _ = try IndexedFile.deleteOne(db, key: path) }
            for folder in update.removedFolders { try Self.removeFolder(folder, db) }
            try update.folder.save(db)
        }
    }

    /// Forgets a folder and everything beneath it. By range rather than `LIKE`, which would
    /// take a `_` or `%` in a folder's name for a pattern: every path beneath `x` sorts
    /// between `x/` and `x0`, `0` being the character after `/`.
    private static func removeFolder(_ path: String, _ db: Database) throws {
        let (low, high) = (path + "/", path + "0")
        try db.execute(sql: "DELETE FROM file WHERE folder = ? OR (folder >= ? AND folder < ?)", arguments: [path, low, high])
        try db.execute(sql: "DELETE FROM folder WHERE path = ? OR (path >= ? AND path < ?)", arguments: [path, low, high])
    }

    public func finishedScanning(root path: String, at date: Date = .now) throws {
        try db.write { db in try IndexedRoot(path: path, scannedAt: date).save(db) }
    }

    /// Forgets folders that are no longer part of the library — a location that was removed —
    /// and contents no file holds any more. A root that's only offline is still one of
    /// `roots`, and keeps everything.
    public func prune(keeping roots: [String]) throws {
        try db.write { db in
            let kept = Set(roots)
            for root in try IndexedRoot.fetchAll(db) where !kept.contains(root.path) {
                _ = try root.delete(db)
                // Nested in a root that's kept, it's part of that one now; with a kept root
                // inside it, what's outside that one is just left out (`catalogRows`).
                let isNested = roots.contains { root.path.hasPrefix($0 + "/") || $0.hasPrefix(root.path + "/") }
                if !isNested { try Self.removeFolder(root.path, db) }
            }
            for table in ["content", "analysis", "featurePrint", "photoVector"] {
                try db.execute(sql: "DELETE FROM \(table) WHERE fingerprint NOT IN (SELECT fingerprint FROM file)")
            }
        }
    }

    // MARK: Reading

    /// Every file under `roots`, with what's in it.
    public func catalogRows(under roots: [String]) throws -> [CatalogRow] {
        let rows = try db.read { db in
            try CatalogRow.fetchAll(db, sql: "SELECT * FROM file JOIN content USING (fingerprint)")
        }
        return rows.filter { row in roots.contains { row.file.folder == $0 || row.file.folder.hasPrefix($0 + "/") } }
    }

    /// The names of the files in each folder under `roots`, and nothing else: where a film
    /// roll's frames are now (`FilmFolders.moved`), without reading a catalog's worth.
    public func fileNames(under roots: [String]) throws -> [String: Set<String>] {
        let rows = try db.read { db in try Row.fetchAll(db, sql: "SELECT folder, name FROM file") }
        var names: [String: Set<String>] = [:]
        for row in rows {
            let folder: String = row["folder"]
            guard roots.contains(where: { folder == $0 || folder.hasPrefix($0 + "/") }) else { continue }
            names[folder, default: []].insert(row["name"])
        }
        return names
    }

    public func roots() throws -> [IndexedRoot] {
        try db.read { db in try IndexedRoot.fetchAll(db) }
    }

    // MARK: Lightroom

    /// The catalog last read, if one was.
    public func lightroomCatalog() throws -> LightroomCatalogRecord? {
        try db.read { db in try LightroomCatalogRecord.fetchOne(db) }
    }

    public func lightroomPhotos() throws -> [LightroomPhoto] {
        try db.read { db in try LightroomPhoto.fetchAll(db) }
    }

    /// What a catalog holds now, in place of whatever was read before.
    public func replaceLightroom(_ catalog: LightroomCatalogRecord, photos: [LightroomPhoto]) throws {
        try db.write { db in
            try LightroomPhoto.deleteAll(db)
            try LightroomCatalogRecord.deleteAll(db)
            for photo in photos { try photo.insert(db) }
            try catalog.insert(db)
        }
    }

    /// Lightroom's no longer used: what was read of it goes.
    public func forgetLightroom() throws {
        try db.write { db in
            try LightroomPhoto.deleteAll(db)
            try LightroomCatalogRecord.deleteAll(db)
        }
    }

    public struct Counts: Sendable, Hashable {
        public var files: Int
        public var contents: Int
        public var folders: Int
    }

    public func counts() throws -> Counts {
        try db.read { db in
            Counts(
                files: try IndexedFile.fetchCount(db),
                contents: try IndexedContent.fetchCount(db),
                folders: try IndexedFolder.fetchCount(db)
            )
        }
    }
}

extension CaptureTime {
    /// From `description`'s `yyyy-MM-dd HH:mm:ss`, as the index keeps it.
    public init?(stored: String, source: Source) {
        let numbers = stored.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        guard numbers.count == 6 else { return nil }
        self.init(
            year: numbers[0], month: numbers[1], day: numbers[2],
            hour: numbers[3], minute: numbers[4], second: numbers[5], source: source
        )
    }
}