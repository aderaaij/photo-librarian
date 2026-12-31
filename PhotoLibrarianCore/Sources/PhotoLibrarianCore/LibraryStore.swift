import Foundation
import GRDB

/// Where an import read from.
public enum ImportOrigin: String, Codable, Sendable {
    case card
    case folder
    /// The Photos library: iCloud Photos, on this Mac.
    case photos
}

/// One import: a card (or folder) copied to the primary, and maybe the backup.
public struct ImportSession: Codable, Sendable, Hashable, Identifiable, FetchableRecord, PersistableRecord {
    public var id: String
    public var startedAt: Date
    public var finishedAt: Date?
    public var sourceName: String
    public var profile: ImportProfile
    public var primaryRoot: String
    public var backupRoot: String?
    public var fileCount: Int
    public var byteCount: Int64
    /// Nil for imports made before this was recorded.
    public var origin: ImportOrigin?
}

/// A film roll as it was imported: the details typed in at import, and where it went.
public struct FilmRollRecord: Codable, Sendable, Hashable, Identifiable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "filmRoll"

    public var id: Int64?
    public var sessionId: String
    public var name: String
    /// `yyyy-MM-dd`.
    public var developed: String
    public var camera: String?
    public var stock: String?
    public var shotFrom: String?
    public var shotTo: String?
    /// The roll's folder at the primary.
    public var folder: String

    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

/// A film roll's details as they are now, wherever it's filed: typed in at import or later,
/// and changed whenever they're changed. `filmRoll` keeps what an import was given; this is
/// what's known.
///
/// Found by its folder under the root it's filed in, which the import folder and its backup
/// share: `film/2026/Roll8264 G200 2343` is the roll on the SSD and on the NAS
/// (`FilmFolders`). Its frames' names find it again when that folder's renamed. They're names,
/// not fingerprints, because Lightroom writes keywords into scans.
public struct RollDetailsRecord: Codable, Sendable, Hashable, Identifiable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "rollDetails"

    public var id: Int64?
    /// Relative to the root it's in, without a slash at either end.
    public var folder: String
    public var frames: [String]
    /// `yyyy-MM-dd`.
    public var developed: String
    public var camera: String?
    public var stock: String?
    public var push: Int?
    public var labRoll: String?
    public var shotFrom: String?
    public var shotTo: String?
    public var updatedAt: Date

    public init(folder: String, frames: [String], details: FilmDetails, updatedAt: Date = .now) {
        self.folder = folder
        self.frames = frames
        developed = details.developed.description
        self.updatedAt = updatedAt
        self.details = details
    }

    public var details: FilmDetails {
        get {
            FilmDetails(
                developed: DayKey(text: developed) ?? DayKey(updatedAt),
                camera: camera,
                stock: stock,
                push: push,
                labRoll: labRoll,
                shotFrom: shotFrom.flatMap { DayKey(text: $0) },
                shotTo: shotTo.flatMap { DayKey(text: $0) }
            )
        }
        set {
            developed = newValue.developed.description
            camera = newValue.camera
            // As the known stock's named, so "gold 200" and "G200" are one film to narrow by.
            stock = newValue.stock.map { FilmStock.known(named: $0)?.title ?? $0 }
            push = newValue.push
            labRoll = newValue.labRoll
            shotFrom = newValue.shotFrom?.description
            shotTo = newValue.shotTo?.description
        }
    }

    /// The folder's own name.
    public var name: String { (folder as NSString).lastPathComponent }

    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

/// One file an import placed, with the hash it had on the card.
public struct ImportedFile: Codable, Sendable, Hashable, Identifiable, FetchableRecord, MutablePersistableRecord {
    public var id: Int64?
    public var sessionId: String
    public var fileName: String
    public var size: Int64
    /// SHA-256 of the file as read from the card.
    public var sha256: String
    public var captureTime: String?
    public var cameraModel: String?
    public var primaryPath: String
    public var primaryVerifiedAt: Date
    /// Where the backup copy goes. Set with no `backupVerifiedAt` means it is still waiting,
    /// unless the file has gone since (`primaryMissingAt`).
    public var backupPath: String?
    public var backupVerifiedAt: Date?
    /// When the file was looked for where the import put it, its drive there, and wasn't:
    /// deleted or moved since. A backup it still owed then is owed no longer.
    public var primaryMissingAt: Date? = nil
    /// When an import placed it with "Add imports to Lightroom Classic" on: it's to be handed
    /// to Lightroom's plug-in (`LightroomHandoff`). Nil: Lightroom isn't told about it.
    public var lightroomQueuedAt: Date? = nil
    /// When the plug-in said it's in the catalog: added just then, or found already there.
    public var lightroomAddedAt: Date? = nil
    /// Why Lightroom wouldn't take it, in the plug-in's words. It isn't offered again until
    /// asked (`LibraryStore.offerLightroomAgain`).
    public var lightroomError: String? = nil

    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

/// Which Photos asset an imported file came from, and which of its originals it is.
public struct PhotosLink: Sendable, Hashable {
    public var assetID: String
    public var cloudID: String?
    public var creationDate: Date?
    public var kind: PhotosResource.Kind
    /// Every original the asset has.
    public var originals: Set<PhotosResource.Kind>

    public init(
        assetID: String, cloudID: String?, creationDate: Date?, kind: PhotosResource.Kind,
        originals: Set<PhotosResource.Kind>
    ) {
        self.assetID = assetID
        self.cloudID = cloudID
        self.creationDate = creationDate
        self.kind = kind
        self.originals = originals
    }
}

/// One of a Photos asset's originals, as the archive holds it.
public struct PhotosArchivedFile: Sendable, Hashable {
    public var kind: PhotosResource.Kind
    public var file: ImportedFile

    public init(kind: PhotosResource.Kind, file: ImportedFile) {
        self.kind = kind
        self.file = file
    }
}

/// What the archive holds of one Photos asset, as the import history has it.
public struct PhotosArchiveState: Sendable, Hashable {
    /// The originals with a verified copy in the import folder.
    public var kinds: Set<PhotosResource.Kind> = []
    /// Those whose copy is verified at the backup too.
    public var backedUp: Set<PhotosResource.Kind> = []
    /// Those with a backup owed and not made yet.
    public var waiting: Set<PhotosResource.Kind> = []
    /// Those whose copy is a RAW file.
    public var rawKinds: Set<PhotosResource.Kind> = []
    /// Every original the asset had when it was last imported.
    public var originals: Set<PhotosResource.Kind> = []
    /// When it was removed from the Photos library, once it was safely here.
    public var removedAt: Date?

    public init() {}

    /// A RAW and the picture an app rendered from it, like Halide's DNG and HEIC.
    public var isRawPair: Bool { originals.contains(.photo) && originals.contains(.alternatePhoto) }

    /// The photo or video is here — for a RAW pair, the RAW.
    public var hasMain: Bool {
        if isRawPair { return !rawKinds.isEmpty || originals.filter(\.isStill).isSubset(of: kinds) }
        let main = originals.subtracting([.liveMovie])
        return main.isEmpty ? !kinds.subtracting([.liveMovie]).isEmpty : main.isSubset(of: kinds)
    }

    /// For a RAW pair, the rendered picture is here too. Anything else has none to miss.
    public var hasRendered: Bool {
        !isRawPair || !kinds.filter(\.isStill).subtracting(rawKinds).isEmpty
    }

    public var hasLiveMovie: Bool { kinds.contains(.liveMovie) }

    /// Originals copied with no backup made or owed: set up a backup, and importing them
    /// again backs them up.
    public var withoutBackup: Set<PhotosResource.Kind> { kinds.subtracting(backedUp).subtracting(waiting) }

    public var isWaitingForBackup: Bool { !waiting.subtracting(backedUp).isEmpty }

    /// Everything copied is verified on both drives. Whether that's everything the asset
    /// has is `PhotosRemoval`'s question.
    public var isOnBothDrives: Bool { !kinds.isEmpty && kinds.isSubset(of: backedUp) }
}

/// A Photos asset that's an export of a photo in the archive — a Lightroom export sent to the
/// phone — and where its source is. Not imported: the archive has the photo it was made from.
public struct PhotosExportRecord: Codable, Sendable, Hashable, FetchableRecord, PersistableRecord {
    /// Named before these were called exports. A table keeps its name: renaming it would
    /// mean a migration to rename it in every library already made.
    public static let databaseTableName = "photosEdit"

    public var localIdentifier: String
    public var cloudIdentifier: String?
    /// The file it was made from, e.g. `DSCF7242.RAF`.
    public var sourceName: String
    /// When the source was taken, as the export has it: `2026-09-27 20:07:21`.
    public var sourceCapture: String?
    /// Adobe's id for the source's content.
    public var documentID: String?
    /// What made it, e.g. `Adobe Photoshop Lightroom Classic 15.5.1 (Macintosh)`.
    public var software: String?
    /// Where the source was found, the import folder's copy first.
    public var sourcePaths: [String]
    public var foundAt: Date
    /// Its own name in Photos, e.g. `DSCF7242.jpg` or `IMG_2298.JPG`.
    public var fileName: String?
    /// Its own Adobe id, and the id of what it was made from: an export edited again names
    /// the export it was made from (`ExportFamily`).
    public var exportDocumentID: String?
    public var derivedFromDocumentID: String?

    public init(assetID: String, cloudID: String?, fileName: String?, match: ExportMatch, foundAt: Date = .now) {
        localIdentifier = assetID
        cloudIdentifier = cloudID
        sourceName = match.fileName
        sourceCapture = match.source.capture?.description
        documentID = match.source.documentID
        software = match.source.software
        sourcePaths = match.paths
        self.foundAt = foundAt
        self.fileName = fileName
        exportDocumentID = match.source.exportDocumentID
        derivedFromDocumentID = match.source.derivedFromDocumentID
    }
}

/// One compare or run of a mirror: when, what it found, and what it did.
public struct MirrorRun: Codable, Sendable, Hashable, Identifiable, FetchableRecord, MutablePersistableRecord {
    public enum Outcome: String, Codable, Sendable {
        /// Compared and copied; nothing failed.
        case ok
        /// Compared only, nothing copied: a health check.
        case checked
        /// Some files failed, or the compare couldn't run.
        case failed
        /// Didn't run: a drive wasn't there, or Lightroom was open.
        case skipped
        case cancelled
        /// Still going, or the app stopped mid-run.
        case running
    }

    public var id: Int64?
    public var mirrorId: String
    /// The mirror's name at the time, for history after it's renamed or removed.
    public var mirrorName: String
    public var startedAt: Date
    public var finishedAt: Date?
    public var outcome: Outcome
    /// Why it was skipped, or the first thing that failed.
    public var note: String?
    public var sourceFiles: Int
    public var inSync: Int
    public var missing: Int
    public var changed: Int
    public var conflicts: Int
    public var copied: Int
    public var replaced: Int
    public var bytesCopied: Int64
    public var failures: Int

    public init(
        id: Int64? = nil, mirrorId: String, mirrorName: String, startedAt: Date = .now, finishedAt: Date? = nil,
        outcome: Outcome, note: String? = nil, sourceFiles: Int = 0, inSync: Int = 0, missing: Int = 0,
        changed: Int = 0, conflicts: Int = 0, copied: Int = 0, replaced: Int = 0, bytesCopied: Int64 = 0,
        failures: Int = 0
    ) {
        self.id = id
        self.mirrorId = mirrorId
        self.mirrorName = mirrorName
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.outcome = outcome
        self.note = note
        self.sourceFiles = sourceFiles
        self.inSync = inSync
        self.missing = missing
        self.changed = changed
        self.conflicts = conflicts
        self.copied = copied
        self.replaced = replaced
        self.bytesCopied = bytesCopied
        self.failures = failures
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

/// A mirror's latest run, and when it last ran through without a failure.
public struct MirrorHistory: Sendable, Hashable {
    public var latest: MirrorRun?
    /// The last run that copied everything it found, or found nothing to copy.
    public var lastSuccess: Date?

    public init(latest: MirrorRun? = nil, lastSuccess: Date? = nil) {
        self.latest = latest
        self.lastSuccess = lastSuccess
    }
}

public struct SessionSummary: Sendable, Hashable, Identifiable {
    public var session: ImportSession
    public var fileCount: Int
    public var byteCount: Int64
    public var pendingBackups: Int
    /// Files that had gone from the import folder before their backup was made: the import
    /// never backed them up, and no longer owes it.
    public var goneBeforeBackup: Int
    /// For film imports, the rolls, in import order.
    public var rollNames: [String]

    public var id: String { session.id }
}

public struct PendingBackup: Sendable {
    public var file: ImportedFile
    /// The backup root the import used. A backup waits until this is back, or goes to the
    /// backup folder as it's set now (`Importer.resumePendingBackups`).
    public var backupRoot: String?
    /// The import folder the import used: where the copy is made from.
    public var primaryRoot: String
}

/// A file Lightroom is still to be given, with the import folder its import recorded.
public struct LightroomWaitingFile: Sendable {
    public var file: ImportedFile
    public var primaryRoot: String
}

/// How handing imports to Lightroom stands.
public struct LightroomCounts: Sendable, Hashable {
    /// Queued, and neither added nor refused yet.
    public var waiting = 0
    public var added = 0
    /// Lightroom wouldn't take them: kept with its reason until they're offered again.
    public var refused = 0
    public var lastAddedAt: Date?

    public init() {}
}

/// The app's own records: what was imported, where to, and which backups are still owed.
///
/// This is an index of the files, never the files themselves. Deleting it loses history,
/// not photos.
public final class LibraryStore: Sendable {
    private let dbQueue: DatabaseQueue

    /// `~/Library/Application Support/PhotoLibrarian/Library.sqlite`
    public static var defaultPath: String {
        URL.applicationSupportDirectory
            .appending(path: "PhotoLibrarian/Library.sqlite")
            .path(percentEncoded: false)
    }

    public init(path: String) throws {
        let url = URL(filePath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        dbQueue = try DatabaseQueue(path: path)
        try Self.migrator.migrate(dbQueue)
    }

    /// An in-memory store, for tests.
    public init() throws {
        dbQueue = try DatabaseQueue()
        try Self.migrator.migrate(dbQueue)
    }

    private static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1 import history") { db in
            try db.create(table: "importSession") { t in
                t.primaryKey("id", .text)
                t.column("startedAt", .datetime).notNull()
                t.column("finishedAt", .datetime)
                t.column("sourceName", .text).notNull()
                t.column("primaryRoot", .text).notNull()
                t.column("backupRoot", .text)
                t.column("fileCount", .integer).notNull()
                t.column("byteCount", .integer).notNull()
            }
            try db.create(table: "importedFile") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("sessionId", .text).notNull().indexed()
                    .references("importSession", onDelete: .cascade)
                t.column("fileName", .text).notNull()
                t.column("size", .integer).notNull()
                t.column("sha256", .text).notNull().indexed()
                t.column("captureTime", .text)
                t.column("cameraModel", .text)
                t.column("primaryPath", .text).notNull()
                t.column("primaryVerifiedAt", .datetime).notNull()
                t.column("backupPath", .text)
                t.column("backupVerifiedAt", .datetime)
            }
        }
        migrator.registerMigration("v2 import profiles and film rolls") { db in
            try db.alter(table: "importSession") { t in
                t.add(column: "profile", .text).notNull().defaults(to: ImportProfile.camera.rawValue)
            }
            try db.create(table: "filmRoll") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("sessionId", .text).notNull().indexed()
                    .references("importSession", onDelete: .cascade)
                t.column("name", .text).notNull()
                t.column("developed", .text).notNull()
                t.column("camera", .text)
                t.column("stock", .text)
                t.column("shotFrom", .text)
                t.column("shotTo", .text)
                t.column("folder", .text).notNull()
            }
        }
        migrator.registerMigration("v3 iCloud Photos") { db in
            try db.alter(table: "importSession") { t in
                t.add(column: "origin", .text)
            }
            // An asset of the Photos library that's been imported. `localIdentifier` is this
            // Mac's name for it; the cloud identifier is the same on every device, and is
            // kept so a rebuilt library can be matched up again.
            try db.create(table: "photosAsset") { t in
                t.primaryKey("localIdentifier", .text)
                t.column("cloudIdentifier", .text).indexed()
                t.column("creationDate", .datetime)
                // Every original it had, e.g. `photo,alternatePhoto,liveMovie`.
                t.column("originals", .text)
                t.column("removedAt", .datetime)
            }
            // One of an asset's originals — the still, its RAW, its Live Photo movie — and
            // the imported file that holds it.
            try db.create(table: "photosResource") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("localIdentifier", .text).notNull().indexed()
                    .references("photosAsset", onDelete: .cascade)
                t.column("kind", .text).notNull()
                t.column("importedFileId", .integer).notNull().indexed()
                    .references("importedFile", onDelete: .cascade)
            }
        }
        migrator.registerMigration("v4 mirrors") { db in
            try db.create(table: "mirrorRun") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("mirrorId", .text).notNull().indexed()
                t.column("mirrorName", .text).notNull()
                t.column("startedAt", .datetime).notNull()
                t.column("finishedAt", .datetime)
                t.column("outcome", .text).notNull()
                t.column("note", .text)
                t.column("sourceFiles", .integer).notNull()
                t.column("inSync", .integer).notNull()
                t.column("missing", .integer).notNull()
                t.column("changed", .integer).notNull()
                t.column("conflicts", .integer).notNull()
                t.column("copied", .integer).notNull()
                t.column("replaced", .integer).notNull()
                t.column("bytesCopied", .integer).notNull()
                t.column("failures", .integer).notNull()
            }
        }
        migrator.registerMigration("v5 edits of archived photos") { db in
            // An asset of the Photos library that's an export of a file in the archive. Not in
            // `photosAsset`: nothing of it is imported. (Exports were called edits at first;
            // the table and this migration keep that name.)
            try db.create(table: "photosEdit") { t in
                t.primaryKey("localIdentifier", .text)
                t.column("cloudIdentifier", .text).indexed()
                t.column("sourceName", .text).notNull()
                t.column("sourceCapture", .text)
                t.column("documentID", .text)
                t.column("software", .text)
                // JSON: every copy of the source found.
                t.column("sourcePaths", .text).notNull()
                t.column("foundAt", .datetime).notNull()
            }
            // An export names its source by file name.
            try db.create(index: "importedFile_fileName", on: "importedFile", expressions: [Column("fileName").collating(.nocase)])
        }
        migrator.registerMigration("v6 exports' own ids") { db in
            // Which export an export edited again was made from. Read again by the next
            // `find-exports`; an export recorded before has neither.
            try db.alter(table: "photosEdit") { t in
                t.add(column: "fileName", .text)
                t.add(column: "exportDocumentID", .text)
                t.add(column: "derivedFromDocumentID", .text)
            }
        }
        migrator.registerMigration("v7 film roll details") { db in
            try db.create(table: "rollDetails") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("folder", .text).notNull().unique()
                // JSON: the frames' names.
                t.column("frames", .text).notNull()
                t.column("developed", .text).notNull()
                t.column("camera", .text)
                t.column("stock", .text)
                t.column("push", .integer)
                t.column("labRoll", .text)
                t.column("shotFrom", .text)
                t.column("shotTo", .text)
                t.column("updatedAt", .datetime).notNull()
            }
            // What imports recorded, the newest for each folder. A camera that's a film scanner
            // was the old guess, and isn't one.
            let rows = try Row.fetchAll(db, sql: """
                SELECT filmRoll.*, importSession.primaryRoot, importSession.startedAt
                FROM filmRoll JOIN importSession ON importSession.id = filmRoll.sessionId
                ORDER BY filmRoll.id
                """)
            var byFolder: [String: RollDetailsRecord] = [:]
            for row in rows {
                let root = (row["primaryRoot"] as String).trimmingSlashes
                let path = (row["folder"] as String).trimmingSlashes
                guard path.hasPrefix(root + "/") else { continue }
                let folder = String(path.dropFirst(root.count + 1))
                let frames = try String.fetchAll(db, sql: """
                    SELECT fileName FROM importedFile WHERE sessionId = ? AND primaryPath LIKE ? ESCAPE '\\'
                    """, arguments: [row["sessionId"], "/" + path.likeEscaped + "/%"])
                let camera: String? = row["camera"]
                // What the lab's name said, for what wasn't typed in: `Roll8264 G200 2343`.
                let named = FilmDetails.guess(folderName: row["name"], frames: [], today: DayKey(.now))
                var record = RollDetailsRecord(
                    folder: folder,
                    frames: Array(Set(frames + (byFolder[folder]?.frames ?? []))).sorted(),
                    details: FilmDetails(
                        developed: DayKey(text: row["developed"]) ?? DayKey(row["startedAt"] as Date),
                        camera: ImportProfile.isScanner(make: nil, model: camera) ? nil : camera,
                        stock: row["stock"] ?? named.stock,
                        push: named.push,
                        labRoll: named.labRoll,
                        shotFrom: (row["shotFrom"] as String?).flatMap { DayKey(text: $0) },
                        shotTo: (row["shotTo"] as String?).flatMap { DayKey(text: $0) }
                    ),
                    updatedAt: row["startedAt"]
                )
                record.id = nil
                byFolder[folder] = record
            }
            for var record in byFolder.values { try record.insert(db) }
        }
        migrator.registerMigration("v8 files gone before their backup") { db in
            try db.alter(table: "importedFile") { t in
                t.add(column: "primaryMissingAt", .datetime)
            }
        }
        migrator.registerMigration("v9 imports handed to Lightroom") { db in
            try db.alter(table: "importedFile") { t in
                t.add(column: "lightroomQueuedAt", .datetime)
                t.add(column: "lightroomAddedAt", .datetime)
                t.add(column: "lightroomError", .text)
            }
        }
        return migrator
    }

    public func save(_ session: ImportSession) throws {
        try dbQueue.write { db in try session.save(db) }
    }

    @discardableResult
    public func insert(_ file: ImportedFile) throws -> ImportedFile {
        try dbQueue.write { db in
            var file = file
            try file.insert(db)
            return file
        }
    }

    @discardableResult
    public func insert(_ roll: FilmRollRecord) throws -> FilmRollRecord {
        try dbQueue.write { db in
            var roll = roll
            try roll.insert(db)
            return roll
        }
    }

    /// - Parameter path: where the copy was verified, when that isn't where it was planned:
    ///   a backup that waited goes to the backup folder as it's set by then.
    public func markBackedUp(_ fileID: Int64, path: String? = nil, at date: Date = .now) throws {
        try dbQueue.write { db in
            try db.execute(
                sql: "UPDATE importedFile SET backupVerifiedAt = ?, backupPath = COALESCE(?, backupPath) WHERE id = ?",
                arguments: [date, path, fileID]
            )
        }
    }

    /// Imports the app was stopped in the middle of: ended when the last of their files was
    /// placed, with what was placed, so none looks like it's still going. Only at launch,
    /// before anything imports. What they still owe the backup stays owed. Returns how many.
    @discardableResult
    public func closeUnfinishedImports() throws -> Int {
        try dbQueue.write { db in
            try db.execute(sql: """
                UPDATE importSession SET
                    finishedAt = COALESCE(
                        (SELECT MAX(primaryVerifiedAt) FROM importedFile WHERE sessionId = importSession.id), startedAt),
                    fileCount = (SELECT COUNT(*) FROM importedFile WHERE sessionId = importSession.id),
                    byteCount = (SELECT COALESCE(SUM(size), 0) FROM importedFile WHERE sessionId = importSession.id)
                WHERE finishedAt IS NULL
                """)
            return db.changesCount
        }
    }

    /// Newest first.
    public func sessions() throws -> [SessionSummary] {
        try dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT importSession.*,
                       COUNT(importedFile.id) AS files,
                       COALESCE(SUM(importedFile.size), 0) AS bytes,
                       COALESCE(SUM(importedFile.backupPath IS NOT NULL
                                    AND importedFile.backupVerifiedAt IS NULL
                                    AND importedFile.primaryMissingAt IS NULL), 0) AS pending,
                       COALESCE(SUM(importedFile.backupPath IS NOT NULL
                                    AND importedFile.backupVerifiedAt IS NULL
                                    AND importedFile.primaryMissingAt IS NOT NULL), 0) AS gone
                FROM importSession
                LEFT JOIN importedFile ON importedFile.sessionId = importSession.id
                GROUP BY importSession.id
                ORDER BY importSession.startedAt DESC
                """)
            var rolls: [String: [String]] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT sessionId, name FROM filmRoll ORDER BY id") {
                rolls[row["sessionId"] as String, default: []].append(row["name"])
            }
            return try rows.map { row in
                let session = try ImportSession(row: row)
                return SessionSummary(
                    session: session,
                    fileCount: row["files"],
                    byteCount: row["bytes"],
                    pendingBackups: row["pending"],
                    goneBeforeBackup: row["gone"],
                    rollNames: rolls[session.id] ?? []
                )
            }
        }
    }

    public func pendingBackups() throws -> [PendingBackup] {
        try dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT importedFile.*, importSession.backupRoot AS sessionBackupRoot,
                       importSession.primaryRoot AS sessionPrimaryRoot
                FROM importedFile
                JOIN importSession ON importSession.id = importedFile.sessionId
                WHERE importedFile.backupPath IS NOT NULL AND importedFile.backupVerifiedAt IS NULL
                      AND importedFile.primaryMissingAt IS NULL
                ORDER BY importedFile.id
                """)
            return try rows.map { row in
                PendingBackup(
                    file: try ImportedFile(row: row), backupRoot: row["sessionBackupRoot"], primaryRoot: row["sessionPrimaryRoot"]
                )
            }
        }
    }

    public func pendingBackupCount() throws -> Int {
        try dbQueue.read { db in
            try ImportedFile
                .filter(Column("backupPath") != nil && Column("backupVerifiedAt") == nil && Column("primaryMissingAt") == nil)
                .fetchCount(db)
        }
    }

    public func pendingBackupCount(inSession id: String) throws -> Int {
        try dbQueue.read { db in
            try ImportedFile
                .filter(Column("sessionId") == id && Column("backupPath") != nil && Column("backupVerifiedAt") == nil
                    && Column("primaryMissingAt") == nil)
                .fetchCount(db)
        }
    }

    /// Files looked for where an import put them, their drive there, and not found: deleted
    /// or moved since. A backup they still owed is owed no longer, there being nothing to
    /// copy. Nothing says they were backed up: the record keeps its empty `backupVerifiedAt`.
    public func markGoneFromPrimary(_ fileIDs: [Int64], at date: Date = .now) throws {
        try dbQueue.write { db in
            for id in fileIDs {
                try db.execute(sql: "UPDATE importedFile SET primaryMissingAt = ? WHERE id = ?", arguments: [date, id])
            }
        }
    }

    /// How many of an import's files had gone before their backup was made.
    public func goneBeforeBackupCount(inSession id: String) throws -> Int {
        try dbQueue.read { db in
            try ImportedFile
                .filter(Column("sessionId") == id && Column("backupPath") != nil && Column("backupVerifiedAt") == nil
                    && Column("primaryMissingAt") != nil)
                .fetchCount(db)
        }
    }

    // MARK: Lightroom Classic

    /// Queued for Lightroom, not in it yet, not refused, and not known to have gone.
    private static let waitsForLightroom = """
        lightroomQueuedAt IS NOT NULL AND lightroomAddedAt IS NULL AND lightroomError IS NULL \
        AND primaryMissingAt IS NULL
        """

    /// Files imports placed for Lightroom's plug-in to add, and not added yet, in the order
    /// they were imported.
    public func lightroomWaiting() throws -> [LightroomWaitingFile] {
        try dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT importedFile.*, importSession.primaryRoot AS sessionPrimaryRoot
                FROM importedFile
                JOIN importSession ON importSession.id = importedFile.sessionId
                WHERE \(Self.waitsForLightroom)
                ORDER BY importedFile.id
                """)
            return try rows.map { row in
                LightroomWaitingFile(file: try ImportedFile(row: row), primaryRoot: row["sessionPrimaryRoot"])
            }
        }
    }

    public func lightroomCounts() throws -> LightroomCounts {
        try dbQueue.read { db in
            var counts = LightroomCounts()
            guard let row = try Row.fetchOne(db, sql: """
                SELECT COALESCE(SUM(\(Self.waitsForLightroom)), 0) AS waiting,
                       COALESCE(SUM(lightroomAddedAt IS NOT NULL), 0) AS added,
                       COALESCE(SUM(lightroomError IS NOT NULL AND lightroomAddedAt IS NULL), 0) AS refused,
                       MAX(lightroomAddedAt) AS lastAddedAt
                FROM importedFile
                WHERE lightroomQueuedAt IS NOT NULL
                """) else { return counts }
            counts.waiting = row["waiting"]
            counts.added = row["added"]
            counts.refused = row["refused"]
            counts.lastAddedAt = row["lastAddedAt"]
            return counts
        }
    }

    /// The plug-in's word that files are in the catalog: added just now, or found there.
    /// Only files that were queued and weren't in it yet; returns how many that was.
    @discardableResult
    public func markInLightroom(_ fileIDs: [Int64], at date: Date = .now) throws -> Int {
        try dbQueue.write { db in
            var changed = 0
            for id in fileIDs {
                try db.execute(sql: """
                    UPDATE importedFile SET lightroomAddedAt = ?, lightroomError = NULL
                    WHERE id = ? AND lightroomQueuedAt IS NOT NULL AND lightroomAddedAt IS NULL
                    """, arguments: [date, id])
                changed += db.changesCount
            }
            return changed
        }
    }

    /// Lightroom wouldn't take these: kept with its reason, and not offered again until
    /// `offerLightroomAgain`. Returns how many were waiting.
    @discardableResult
    public func markRefusedByLightroom(_ fileIDs: [Int64], reason: String) throws -> Int {
        try dbQueue.write { db in
            var changed = 0
            for id in fileIDs {
                try db.execute(sql: """
                    UPDATE importedFile SET lightroomError = ?
                    WHERE id = ? AND lightroomQueuedAt IS NOT NULL AND lightroomAddedAt IS NULL
                    """, arguments: [reason, id])
                changed += db.changesCount
            }
            return changed
        }
    }

    /// What Lightroom wouldn't take, newest first.
    public func refusedByLightroom(limit: Int) throws -> [ImportedFile] {
        try dbQueue.read { db in
            try ImportedFile
                .filter(Column("lightroomError") != nil && Column("lightroomAddedAt") == nil)
                .order(Column("id").desc)
                .limit(limit)
                .fetchAll(db)
        }
    }

    /// Puts what Lightroom refused back in line. Returns how many.
    @discardableResult
    public func offerLightroomAgain() throws -> Int {
        try dbQueue.write { db in
            try db.execute(sql: "UPDATE importedFile SET lightroomError = NULL WHERE lightroomError IS NOT NULL AND lightroomAddedAt IS NULL")
            return db.changesCount
        }
    }

    /// Queues an earlier import's files for Lightroom: those it wasn't told about, and that
    /// aren't known to have gone. Returns how many.
    @discardableResult
    public func queueForLightroom(session id: String, at date: Date = .now) throws -> Int {
        try dbQueue.write { db in
            try db.execute(sql: """
                UPDATE importedFile SET lightroomQueuedAt = ?
                WHERE sessionId = ? AND lightroomQueuedAt IS NULL AND primaryMissingAt IS NULL
                """, arguments: [date, id])
            return db.changesCount
        }
    }

    // MARK: Mirrors

    /// Saves a run: inserted the first time, updated after.
    @discardableResult
    public func save(_ run: MirrorRun) throws -> MirrorRun {
        try dbQueue.write { db in
            var run = run
            try run.save(db)
            return run
        }
    }

    /// Newest first.
    public func mirrorRuns(limit: Int = 50) throws -> [MirrorRun] {
        try dbQueue.read { db in
            try MirrorRun.order(Column("startedAt").desc, Column("id").desc).limit(limit).fetchAll(db)
        }
    }

    /// Each mirror's latest run, and its last success, by mirror id.
    public func mirrorHistories() throws -> [String: MirrorHistory] {
        try dbQueue.read { db in
            var histories: [String: MirrorHistory] = [:]
            let latest = try MirrorRun.fetchAll(db, sql: """
                SELECT * FROM mirrorRun AS r
                WHERE r.id = (SELECT id FROM mirrorRun WHERE mirrorId = r.mirrorId ORDER BY startedAt DESC, id DESC LIMIT 1)
                """)
            for run in latest { histories[run.mirrorId, default: MirrorHistory()].latest = run }
            let rows = try Row.fetchAll(db, sql: """
                SELECT mirrorId, MAX(finishedAt) AS lastSuccess FROM mirrorRun
                WHERE outcome = ? GROUP BY mirrorId
                """, arguments: [MirrorRun.Outcome.ok.rawValue])
            for row in rows {
                histories[row["mirrorId"] as String, default: MirrorHistory()].lastSuccess = row["lastSuccess"]
            }
            return histories
        }
    }

    /// Runs the app was stopped in the middle of: marked cancelled, so none looks like it's
    /// still going.
    public func closeUnfinishedMirrorRuns(at date: Date = .now) throws {
        try dbQueue.write { db in
            try db.execute(
                sql: "UPDATE mirrorRun SET outcome = ?, finishedAt = ? WHERE outcome = ?",
                arguments: [MirrorRun.Outcome.cancelled.rawValue, date, MirrorRun.Outcome.running.rawValue]
            )
        }
    }

    // MARK: Photos library

    /// Records a file imported from the Photos library, and which asset it came from, in
    /// one transaction.
    @discardableResult
    public func insert(_ file: ImportedFile, linkedTo link: PhotosLink) throws -> ImportedFile {
        try dbQueue.write { db in
            var file = file
            try file.insert(db)
            try db.execute(
                sql: """
                    INSERT INTO photosAsset (localIdentifier, cloudIdentifier, creationDate, originals)
                    VALUES (?, ?, ?, ?)
                    ON CONFLICT(localIdentifier) DO UPDATE SET
                        cloudIdentifier = COALESCE(excluded.cloudIdentifier, cloudIdentifier),
                        creationDate = COALESCE(excluded.creationDate, creationDate),
                        originals = excluded.originals,
                        removedAt = NULL
                    """,
                arguments: [
                    link.assetID, link.cloudID, link.creationDate,
                    link.originals.map(\.rawValue).sorted().joined(separator: ","),
                ]
            )
            try db.execute(
                sql: "INSERT INTO photosResource (localIdentifier, kind, importedFileId) VALUES (?, ?, ?)",
                arguments: [link.assetID, link.kind.rawValue, file.id]
            )
            return file
        }
    }

    /// Every asset with anything imported, by local identifier. One pass over the table,
    /// cheap enough to run whenever the grid needs it again.
    public func photosArchive() throws -> [String: PhotosArchiveState] {
        try dbQueue.read { db in
            let rows = try Row.fetchCursor(db, sql: """
                SELECT photosResource.localIdentifier AS assetID, photosResource.kind AS kind,
                       importedFile.fileName AS fileName,
                       importedFile.backupPath AS backupPath,
                       importedFile.backupVerifiedAt AS backupVerifiedAt,
                       importedFile.primaryMissingAt AS primaryMissingAt,
                       photosAsset.originals AS originals,
                       photosAsset.removedAt AS removedAt
                FROM photosResource
                JOIN importedFile ON importedFile.id = photosResource.importedFileId
                JOIN photosAsset ON photosAsset.localIdentifier = photosResource.localIdentifier
                """)
            var states: [String: PhotosArchiveState] = [:]
            while let row = try rows.next() {
                guard let kind = PhotosResource.Kind(rawValue: row["kind"] as String) else { continue }
                let id: String = row["assetID"]
                var state = states[id, default: PhotosArchiveState()]
                state.kinds.insert(kind)
                if MediaKind.of(extension: ((row["fileName"] as String) as NSString).pathExtension) == .raw {
                    state.rawKinds.insert(kind)
                }
                if (row["backupVerifiedAt"] as Date?) != nil {
                    state.backedUp.insert(kind)
                } else if (row["backupPath"] as String?) != nil, (row["primaryMissingAt"] as Date?) == nil {
                    state.waiting.insert(kind)
                }
                state.originals = Set(((row["originals"] as String?) ?? "").split(separator: ",").compactMap {
                    PhotosResource.Kind(rawValue: String($0))
                })
                state.removedAt = row["removedAt"]
                states[id] = state
            }
            return states
        }
    }

    /// The names of the files that came from Photos, by asset.
    public func photosFileNames() throws -> [String: [String]] {
        try dbQueue.read { db in
            let rows = try Row.fetchCursor(db, sql: """
                SELECT DISTINCT photosResource.localIdentifier AS assetID, importedFile.fileName AS fileName
                FROM photosResource
                JOIN importedFile ON importedFile.id = photosResource.importedFileId
                """)
            var names: [String: [String]] = [:]
            while let row = try rows.next() { names[row["assetID"], default: []].append(row["fileName"]) }
            return names
        }
    }

    /// Each asset's originals as the archive holds them: one file per kind, the newest copy
    /// verified at the backup if there is one, the newest otherwise.
    public func photosFiles(for assetIDs: [String]) throws -> [String: [PhotosArchivedFile]] {
        try dbQueue.read { db in
            var found: [String: [PhotosArchivedFile]] = [:]
            // SQLite takes only so many arguments at once.
            for start in stride(from: 0, to: assetIDs.count, by: 500) {
                let batch = Array(assetIDs[start..<min(start + 500, assetIDs.count)])
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT photosResource.localIdentifier AS assetID, photosResource.kind AS kind, importedFile.*
                        FROM photosResource
                        JOIN importedFile ON importedFile.id = photosResource.importedFileId
                        WHERE photosResource.localIdentifier IN (\(databaseQuestionMarks(count: batch.count)))
                        ORDER BY importedFile.id
                        """,
                    arguments: StatementArguments(batch)
                )
                for row in rows {
                    guard let kind = PhotosResource.Kind(rawValue: row["kind"] as String) else { continue }
                    found[row["assetID"] as String, default: []].append(
                        PhotosArchivedFile(kind: kind, file: try ImportedFile(row: row))
                    )
                }
            }
            return found.mapValues { files in
                let best = Dictionary(grouping: files, by: \.kind).values.compactMap { copies in
                    copies.max { Self.rank($0.file) < Self.rank($1.file) }
                }
                return best.sorted { $0.kind < $1.kind }
            }
        }
    }

    /// Which of several copies of the same original to go by: one verified at the backup,
    /// then the newest.
    private static func rank(_ file: ImportedFile) -> (Int, Int64) {
        (file.backupVerifiedAt == nil ? 0 : 1, file.id ?? 0)
    }

    public func markRemovedFromPhotos(_ assetIDs: [String], at date: Date = .now) throws {
        try dbQueue.write { db in
            for start in stride(from: 0, to: assetIDs.count, by: 500) {
                let batch = Array(assetIDs[start..<min(start + 500, assetIDs.count)])
                var arguments: StatementArguments = [date]
                arguments += StatementArguments(batch)
                try db.execute(
                    sql: "UPDATE photosAsset SET removedAt = ? WHERE localIdentifier IN (\(databaseQuestionMarks(count: batch.count)))",
                    arguments: arguments
                )
            }
        }
    }

    // MARK: Exports of archived photos

    /// Records an asset as an export of a photo in the archive, or updates where its source is.
    public func save(_ export: PhotosExportRecord) throws {
        try dbQueue.write { db in try export.save(db) }
    }

    /// Every asset known to be an export of an archived photo, by local identifier.
    public func photosExports() throws -> [String: PhotosExportRecord] {
        try dbQueue.read { db in
            Dictionary(try PhotosExportRecord.fetchAll(db).map { ($0.localIdentifier, $0) }) { first, _ in first }
        }
    }

    /// Imported files with this name, whatever its case.
    public func importedFiles(named name: String) throws -> [ImportedFile] {
        try dbQueue.read { db in
            try ImportedFile.fetchAll(
                db, sql: "SELECT * FROM importedFile WHERE fileName = ? COLLATE NOCASE ORDER BY id", arguments: [name]
            )
        }
    }

    /// A session's files, in the order they were imported: at most `limit`, and how many
    /// there are.
    public func files(inSession id: String, limit: Int) throws -> (files: [ImportedFile], count: Int) {
        try dbQueue.read { db in
            let request = ImportedFile.filter(Column("sessionId") == id)
            return (try request.order(Column("id")).limit(limit).fetchAll(db), try request.fetchCount(db))
        }
    }

    // MARK: Film rolls

    /// Every roll's details, by folder.
    public func rollDetails() throws -> [RollDetailsRecord] {
        try dbQueue.read { db in try RollDetailsRecord.order(Column("folder")).fetchAll(db) }
    }

    /// Saves a roll's details under its folder, replacing what that folder had. Frames already
    /// known stay: an import that adds to a roll doesn't make it forget the rest. With
    /// `keepingKnown`, as an import saves, details it doesn't have don't clear those kept.
    @discardableResult
    public func saveRoll(_ record: RollDetailsRecord, keepingKnown: Bool = false) throws -> RollDetailsRecord {
        try dbQueue.write { db in
            var record = record
            if let existing = try RollDetailsRecord.filter(Column("folder") == record.folder).fetchOne(db) {
                record.id = existing.id
                record.frames = Array(Set(existing.frames + record.frames)).sorted()
                if keepingKnown {
                    record.camera = record.camera ?? existing.camera
                    record.stock = record.stock ?? existing.stock
                    record.push = record.push ?? existing.push
                    record.labRoll = record.labRoll ?? existing.labRoll
                    record.shotFrom = record.shotFrom ?? existing.shotFrom
                    record.shotTo = record.shotTo ?? existing.shotTo
                }
            } else if let id = record.id, try RollDetailsRecord.fetchOne(db, key: id) == nil {
                record.id = nil
            }
            try record.save(db)
            return record
        }
    }

    /// A roll found again in a folder of another name: renamed, in Lightroom or in Finder.
    public func moveRoll(_ id: Int64, to folder: String) throws {
        try dbQueue.write { db in
            guard try RollDetailsRecord.filter(Column("folder") == folder).fetchCount(db) == 0 else { return }
            try db.execute(sql: "UPDATE rollDetails SET folder = ? WHERE id = ?", arguments: [folder, id])
        }
    }

    /// Forgets a folder's details. Nothing on disk changes.
    public func forgetRoll(folder: String) throws {
        try dbQueue.write { db in
            _ = try RollDetailsRecord.filter(Column("folder") == folder).deleteAll(db)
        }
    }

    /// The film rolls a session imported, in import order.
    public func filmRolls(inSession id: String) throws -> [FilmRollRecord] {
        try dbQueue.read { db in
            try FilmRollRecord.filter(Column("sessionId") == id).order(Column("id")).fetchAll(db)
        }
    }

    /// The folders a session's files went to at the primary.
    public func folders(inSession id: String) throws -> [URL] {
        let paths = try dbQueue.read { db in
            try String.fetchAll(db, sql: "SELECT primaryPath FROM importedFile WHERE sessionId = ?", arguments: [id])
        }
        let folders = Set(paths.map { URL(filePath: $0).deletingLastPathComponent().path(percentEncoded: false) })
        return folders.sorted().map { URL(filePath: $0, directoryHint: .isDirectory) }
    }
}

extension String {
    /// Without a slash at either end.
    var trimmingSlashes: String { trimmingCharacters(in: CharacterSet(charactersIn: "/")) }

    /// For a `LIKE … ESCAPE '\\'` pattern: `%` and `_` as themselves.
    var likeEscaped: String {
        replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }
}
