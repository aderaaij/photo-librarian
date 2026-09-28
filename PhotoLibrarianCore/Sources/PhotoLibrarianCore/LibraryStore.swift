import Foundation
import GRDB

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
    /// Where the backup copy goes. Set with no `backupVerifiedAt` means it is still waiting.
    public var backupPath: String?
    public var backupVerifiedAt: Date?

    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

public struct SessionSummary: Sendable, Hashable, Identifiable {
    public var session: ImportSession
    public var fileCount: Int
    public var byteCount: Int64
    public var pendingBackups: Int
    /// For film imports, the rolls, in import order.
    public var rollNames: [String]

    public var id: String { session.id }
}

public struct PendingBackup: Sendable {
    public var file: ImportedFile
    /// The backup root the import used. A backup waits until this is back.
    public var backupRoot: String?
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

    public func markBackedUp(_ fileID: Int64, at date: Date = .now) throws {
        try dbQueue.write { db in
            try db.execute(
                sql: "UPDATE importedFile SET backupVerifiedAt = ? WHERE id = ?",
                arguments: [date, fileID]
            )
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
                                    AND importedFile.backupVerifiedAt IS NULL), 0) AS pending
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
                    rollNames: rolls[session.id] ?? []
                )
            }
        }
    }

    public func pendingBackups() throws -> [PendingBackup] {
        try dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT importedFile.*, importSession.backupRoot AS sessionBackupRoot
                FROM importedFile
                JOIN importSession ON importSession.id = importedFile.sessionId
                WHERE importedFile.backupPath IS NOT NULL AND importedFile.backupVerifiedAt IS NULL
                ORDER BY importedFile.id
                """)
            return try rows.map { row in
                PendingBackup(file: try ImportedFile(row: row), backupRoot: row["sessionBackupRoot"])
            }
        }
    }

    public func pendingBackupCount() throws -> Int {
        try dbQueue.read { db in
            try ImportedFile
                .filter(Column("backupPath") != nil && Column("backupVerifiedAt") == nil)
                .fetchCount(db)
        }
    }

    public func pendingBackupCount(inSession id: String) throws -> Int {
        try dbQueue.read { db in
            try ImportedFile
                .filter(Column("sessionId") == id && Column("backupPath") != nil && Column("backupVerifiedAt") == nil)
                .fetchCount(db)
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
