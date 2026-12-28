import Foundation
import Testing
@testable import PhotoLibrarianCore

struct ImporterTests {
    /// A card with a RAW+JPEG pair on the 25th and a JPEG on the 24th.
    func makeCard(in scratch: Scratch) throws -> URL {
        let fuji = scratch.path("card/DCIM/100_FUJI")
        try Fixture.bytes(20_000, at: fuji.appending(path: "DSCF0001.RAF"))
        try Fixture.jpeg(at: fuji.appending(path: "DSCF0001.JPG"), taken: "2026:09:25 10:00:00")
        try Fixture.jpeg(at: fuji.appending(path: "DSCF0002.JPG"), taken: "2026:09:24 18:00:00", shade: 0.9)
        return scratch.path("card")
    }

    @Test func importsToThePrimaryAndTheBackupAndRemembersIt() async throws {
        let scratch = try Scratch()
        let card = try makeCard(in: scratch)
        let primary = Destination(root: try scratch.folder("ssd/pictures"))
        let backup = Destination(root: try scratch.folder("nas/lightroom"))
        let store = try LibraryStore()

        let plan = await ImportPlanner.plan(try await CardScanner.scan(card), primary: primary, backup: backup)
        let report = await Importer(store: store).run(plan, primary: primary, backup: backup, sourceName: "FUJI") { _ in }

        #expect(report.copied == 3)
        #expect(report.backedUp == 3)
        #expect(report.failures.isEmpty)
        for path in ["2026/09/25/DSCF0001.RAF", "2026/09/25/DSCF0001.JPG", "2026/09/24/DSCF0002.JPG"] {
            #expect(FileManager.default.fileExists(atPath: primary.root.appending(path: path).path(percentEncoded: false)))
            #expect(FileManager.default.fileExists(atPath: backup.root.appending(path: path).path(percentEncoded: false)))
        }
        let sessions = try store.sessions()
        #expect(sessions.count == 1)
        #expect(sessions.first?.fileCount == 3)
        #expect(sessions.first?.pendingBackups == 0)

        // Planned again, everything is there, and the card can be formatted.
        let again = await ImportPlanner.plan(try await CardScanner.scan(card), primary: primary, backup: backup)
        #expect(again.allSatisfy { $0.status == .imported })
        #expect(CardSafety.evaluate(again, report: nil, backupConfigured: true) == .safeToFormat)
    }

    @Test func aBackupWaitsForItsDriveThenRuns() async throws {
        let scratch = try Scratch()
        let card = try makeCard(in: scratch)
        let primary = Destination(root: try scratch.folder("ssd"))
        let backup = Destination(root: scratch.path("nas"))   // unplugged
        let store = try LibraryStore()
        let importer = Importer(store: store)

        let plan = await ImportPlanner.plan(try await CardScanner.scan(card), primary: primary, backup: backup)
        let report = await importer.run(plan, primary: primary, backup: backup, sourceName: "FUJI") { _ in }

        #expect(report.copied == 3)
        #expect(report.backupPending == 3)
        #expect(CardSafety.evaluate(plan, report: report, backupConfigured: true) == .waitingForBackup(3))
        #expect(try store.pendingBackupCount() == 3)
        // Nothing may appear where the unplugged drive would be.
        #expect(!FileManager.default.fileExists(atPath: backup.root.path(percentEncoded: false)))

        _ = try scratch.folder("nas")   // plugged back in
        let resumed = await importer.resumePendingBackups { _ in }

        #expect(resumed.backedUp == 3)
        #expect(resumed.failures.isEmpty)
        #expect(try store.pendingBackupCount() == 0)
        #expect(FileManager.default.fileExists(atPath: backup.root.appending(path: "2026/09/24/DSCF0002.JPG").path(percentEncoded: false)))
    }

    static let cardPaths = ["2026/09/25/DSCF0001.RAF", "2026/09/25/DSCF0001.JPG", "2026/09/24/DSCF0002.JPG"]

    /// An import made while its backup drive, at `planned`, wasn't connected: three backups owed.
    func importOwingBackups(
        in scratch: Scratch, to planned: Destination
    ) async throws -> (importer: Importer, store: LibraryStore, primary: Destination, session: String) {
        let card = try makeCard(in: scratch)
        let primary = Destination(root: try scratch.folder("ssd"))
        let store = try LibraryStore()
        let importer = Importer(store: store)
        let plan = await ImportPlanner.plan(try await CardScanner.scan(card), primary: primary, backup: planned)
        let report = await importer.run(plan, primary: primary, backup: planned, sourceName: "FUJI") { _ in }
        #expect(report.backupPending == 3)
        return (importer, store, primary, try #require(report.sessionID))
    }

    /// A share an automounter moved out of `/Volumes`: the root the import recorded never
    /// comes back, and the backups it's owed would wait for good.
    @Test func aBackupOwedToARootThatsGoneGoesToTheBackupFolder() async throws {
        let scratch = try Scratch()
        let planned = Destination(root: scratch.path("volumes/nas/photos"))   // unplugged
        let (importer, store, _, session) = try await importOwingBackups(in: scratch, to: planned)

        let mounted = Destination(root: try scratch.folder("mounts/nas/photos"))
        let resumed = await importer.resumePendingBackups(into: mounted) { _ in }

        #expect(resumed.backedUp == 3)
        #expect(resumed.backupPending == 0)
        #expect(resumed.failures.isEmpty)
        #expect(try store.pendingBackupCount() == 0)
        for path in Self.cardPaths {
            #expect(FileManager.default.fileExists(atPath: mounted.root.appending(path: path).path(percentEncoded: false)))
        }
        // Nothing appears where the drive used to be mounted.
        #expect(!FileManager.default.fileExists(atPath: scratch.path("volumes").path(percentEncoded: false)))
        // The history says where each copy is.
        let files = try store.files(inSession: session, limit: 10).files
        #expect(files.count == 3)
        for file in files {
            #expect(file.backupVerifiedAt != nil)
            let path = try #require(file.backupPath)
            #expect(path.hasPrefix(mounted.root.path(percentEncoded: false)))
            #expect(FileManager.default.fileExists(atPath: path))
        }
    }

    @Test func aCopyAlreadyAtTheBackupFolderIsVerifiedNotCopiedAgain() async throws {
        let scratch = try Scratch()
        let planned = Destination(root: scratch.path("volumes/nas/photos"))   // unplugged
        let (importer, store, primary, _) = try await importOwingBackups(in: scratch, to: planned)
        // A mirror got there first.
        let mounted = Destination(root: try scratch.folder("mounts/nas/photos"))
        for path in Self.cardPaths {
            let copy = mounted.root.appending(path: path)
            try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: primary.root.appending(path: path), to: copy)
        }

        let resumed = await importer.resumePendingBackups(into: mounted) { _ in }

        #expect(resumed.alreadyBackedUp == 3)
        #expect(resumed.backedUp == 0)
        #expect(resumed.failures.isEmpty)
        #expect(try store.pendingBackupCount() == 0)
    }

    @Test func aDifferentFileUnderTheNameAtTheBackupFolderIsLeftAlone() async throws {
        let scratch = try Scratch()
        let planned = Destination(root: scratch.path("volumes/nas/photos"))   // unplugged
        let (importer, store, _, _) = try await importOwingBackups(in: scratch, to: planned)
        let mounted = Destination(root: try scratch.folder("mounts/nas/photos"))
        let other = try Fixture.bytes(512, at: mounted.root.appending(path: "2026/09/24/DSCF0002.JPG"))
        let before = try Data(contentsOf: other)

        let resumed = await importer.resumePendingBackups(into: mounted) { _ in }

        #expect(resumed.backedUp == 2)
        #expect(resumed.failures.count == 1)
        #expect(try Data(contentsOf: other) == before)
        // Still owed, and still recorded as it was planned.
        let owed = try store.pendingBackups()
        #expect(owed.count == 1)
        #expect(owed.first?.file.backupPath == planned.root.appending(path: "2026/09/24/DSCF0002.JPG").path(percentEncoded: false))
    }

    @Test func aBackupGoesWhereItWasPlannedWhileThatRootIsThere() async throws {
        let scratch = try Scratch()
        let planned = Destination(root: scratch.path("volumes/nas/photos"))   // unplugged
        let (importer, store, _, _) = try await importOwingBackups(in: scratch, to: planned)
        _ = try scratch.folder("volumes/nas/photos")   // plugged back in
        // The backup folder was changed since: what was planned for the old one still goes there.
        let changed = Destination(root: try scratch.folder("other"))

        let resumed = await importer.resumePendingBackups(into: changed) { _ in }

        #expect(resumed.backedUp == 3)
        #expect(try store.pendingBackupCount() == 0)
        for path in Self.cardPaths {
            #expect(FileManager.default.fileExists(atPath: planned.root.appending(path: path).path(percentEncoded: false)))
        }
        #expect(try Fixture.names(in: changed.root).isEmpty)
    }

    @Test func aBackupWaitsWhileTheBackupFolderIsntThereEither() async throws {
        let scratch = try Scratch()
        let planned = Destination(root: scratch.path("volumes/nas/photos"))   // unplugged
        let (importer, store, _, _) = try await importOwingBackups(in: scratch, to: planned)

        for folder in [planned, Destination(root: scratch.path("mounts/nas/photos")), nil] {
            let resumed = await importer.resumePendingBackups(into: folder) { _ in }
            #expect(resumed.backupPending == 3)
            #expect(resumed.backedUp == 0)
        }
        #expect(try store.pendingBackupCount() == 3)
        #expect(try Fixture.names(in: scratch.url) == ["card", "ssd"])
    }

    /// Culled before the backup drive came back: the import folder no longer has the file,
    /// so there's nothing to copy, and the backup would otherwise fail at every launch.
    @Test func aBackupIsOwedNoLongerForAFileDeletedSince() async throws {
        let scratch = try Scratch()
        let planned = Destination(root: scratch.path("volumes/nas/photos"))   // unplugged
        let (importer, store, primary, session) = try await importOwingBackups(in: scratch, to: planned)
        let deleted = Self.cardPaths[0]
        try FileManager.default.removeItem(at: primary.root.appending(path: deleted))

        let mounted = Destination(root: try scratch.folder("mounts/nas/photos"))
        let resumed = await importer.resumePendingBackups(into: mounted) { _ in }

        #expect(resumed.backedUp == 2)
        #expect(resumed.goneBeforeBackup == 1)
        #expect(resumed.backupPending == 0)
        #expect(resumed.failures.isEmpty)
        #expect(try store.pendingBackupCount() == 0)
        #expect(try store.pendingBackupCount(inSession: session) == 0)
        #expect(try store.goneBeforeBackupCount(inSession: session) == 1)
        // Nothing was made up at the backup for it, and nothing says it was backed up.
        #expect(!FileManager.default.fileExists(atPath: mounted.root.appending(path: deleted).path(percentEncoded: false)))
        let files = try store.files(inSession: session, limit: 10).files
        let gone = try #require(files.first { $0.primaryPath.hasSuffix(deleted) })
        #expect(gone.primaryMissingAt != nil)
        #expect(gone.backupVerifiedAt == nil)
        #expect(files.filter { $0.primaryMissingAt == nil }.allSatisfy { $0.backupVerifiedAt != nil })
        let summary = try #require(try store.sessions().first)
        #expect(summary.pendingBackups == 0)
        #expect(summary.goneBeforeBackup == 1)

        // Asked again, there's nothing left to do or to say.
        let again = await importer.resumePendingBackups(into: mounted) { _ in }
        #expect(again.backedUp + again.alreadyBackedUp + again.goneBeforeBackup + again.backupPending == 0)
    }

    /// An unplugged drive's files read as missing too. Nothing is given up on while the
    /// import folder isn't there: the backups wait for it, and run when it's back.
    @Test func aBackupWaitsWhileTheImportFolderIsntThere() async throws {
        let scratch = try Scratch()
        let planned = Destination(root: scratch.path("volumes/nas/photos"))   // unplugged
        let (importer, store, primary, _) = try await importOwingBackups(in: scratch, to: planned)
        let mounted = Destination(root: try scratch.folder("mounts/nas/photos"))
        let away = scratch.path("ssd-away")
        try FileManager.default.moveItem(at: primary.root, to: away)

        let resumed = await importer.resumePendingBackups(into: mounted) { _ in }
        #expect(resumed.backupPending == 3)
        #expect(resumed.goneBeforeBackup == 0)
        #expect(resumed.backedUp == 0)
        #expect(resumed.failures.isEmpty)
        #expect(try store.pendingBackupCount() == 3)
        #expect(try Fixture.names(in: mounted.root).isEmpty)

        try FileManager.default.moveItem(at: away, to: primary.root)
        let back = await importer.resumePendingBackups(into: mounted) { _ in }
        #expect(back.backedUp == 3)
        #expect(back.goneBeforeBackup == 0)
        #expect(try store.pendingBackupCount() == 0)
    }

    @Test func aFileIsGoneOnlyWhenItsFolderCanSay() throws {
        let scratch = try Scratch()
        let root = try scratch.folder("ssd")
        let there = root.appending(path: "2026/09/25/DSCF0001.RAF")
        try FileManager.default.createDirectory(at: there.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("raw".utf8).write(to: there)
        func isGone(_ url: URL, under root: URL) -> Bool { Importer.isGone(url.path(percentEncoded: false), under: root) }

        #expect(!isGone(there, under: root))
        #expect(isGone(root.appending(path: "2026/09/25/DSCF0002.RAF"), under: root))
        // Its whole day folder deleted.
        #expect(isGone(root.appending(path: "2026/09/24/DSCF0003.JPG"), under: root))
        // Not under the import folder: no drive to ask about.
        #expect(!isGone(scratch.path("elsewhere/DSCF0001.RAF"), under: root))
        // The import folder itself isn't there: unplugged, as far as anyone can tell.
        #expect(!isGone(scratch.path("unplugged/2026/09/25/DSCF0001.RAF"), under: scratch.path("unplugged")))
    }

    @Test func anImportStoppedHalfwayIsClosedWithWhatItPlaced() throws {
        let store = try LibraryStore()
        let started = Date(timeIntervalSince1970: 1_800_000_000)
        func session(_ id: String, finished: Date?) -> ImportSession {
            ImportSession(
                id: id, startedAt: started, finishedAt: finished, sourceName: "FUJI", profile: .camera,
                primaryRoot: "/ssd/", backupRoot: "/nas/", fileCount: 0, byteCount: 0, origin: .card
            )
        }
        try store.save(session("stopped", finished: nil))
        try store.save(session("empty", finished: nil))
        try store.save(session("done", finished: started.addingTimeInterval(60)))
        for (index, size) in [Int64(100), 250].enumerated() {
            try store.insert(ImportedFile(
                id: nil, sessionId: "stopped", fileName: "DSCF000\(index).JPG", size: size, sha256: "hash\(index)",
                captureTime: nil, cameraModel: nil,
                primaryPath: "/ssd/2026/09/25/DSCF000\(index).JPG",
                primaryVerifiedAt: started.addingTimeInterval(Double(10 * (index + 1))),
                backupPath: "/nas/2026/09/25/DSCF000\(index).JPG", backupVerifiedAt: nil
            ))
        }

        #expect(try store.closeUnfinishedImports() == 2)

        let sessions = Dictionary(uniqueKeysWithValues: try store.sessions().map { ($0.id, $0) })
        let stopped = try #require(sessions["stopped"])
        // Ended when its last file was placed, with what was placed; its backups are still owed.
        #expect(stopped.session.finishedAt == started.addingTimeInterval(20))
        #expect(stopped.session.fileCount == 2)
        #expect(stopped.session.byteCount == 350)
        #expect(stopped.pendingBackups == 2)
        #expect(sessions["empty"]?.session.finishedAt == started)
        #expect(sessions["done"]?.session.finishedAt == started.addingTimeInterval(60))
        #expect(try store.closeUnfinishedImports() == 0)
    }

    @Test func onlyThePickedHalfOfAPairIsImported() async throws {
        let scratch = try Scratch()
        let card = try makeCard(in: scratch)
        let primary = Destination(root: try scratch.folder("ssd"))
        let plan = await ImportPlanner.plan(try await CardScanner.scan(card), primary: primary, backup: nil)
        let raw = try #require(plan.lazy.flatMap(\.files).first { $0.source.kind == .raw }?.source.url)

        let chosen = plan.compactMap { $0.restricted(to: [raw]) }
        let report = await Importer(store: nil).run(chosen, primary: primary, backup: nil, sourceName: "FUJI") { _ in }

        #expect(report.copied == 1)
        #expect(try Fixture.names(in: primary.root.appending(path: "2026/09/25")) == ["DSCF0001.RAF"])
        #expect(!FileManager.default.fileExists(atPath: primary.root.appending(path: "2026/09/24").path(percentEncoded: false)))
    }

    @Test func refusesWhenThePrimaryIsUnplugged() async throws {
        let scratch = try Scratch()
        let card = try makeCard(in: scratch)
        let primary = Destination(root: scratch.path("ssd"))   // unplugged

        let plan = await ImportPlanner.plan(try await CardScanner.scan(card), primary: primary, backup: nil)
        let report = await Importer(store: nil).run(plan, primary: primary, backup: nil, sourceName: "FUJI") { _ in }

        #expect(report.copied == 0)
        #expect(report.failures.count == 3)
        #expect(!FileManager.default.fileExists(atPath: primary.root.path(percentEncoded: false)))
    }

    @Test func skippedShotsKeepTheCardUnsafe() async throws {
        let scratch = try Scratch()
        let card = try makeCard(in: scratch)
        let primary = Destination(root: try scratch.folder("ssd"))
        let backup = Destination(root: try scratch.folder("nas"))

        let plan = await ImportPlanner.plan(try await CardScanner.scan(card), primary: primary, backup: backup)
        let chosen = plan.filter { $0.item.name == "DSCF0002" }
        let report = await Importer(store: nil).run(chosen, primary: primary, backup: backup, sourceName: "FUJI") { _ in }

        #expect(CardSafety.evaluate(plan, report: report, backupConfigured: true) == .notImported(2))
    }
}

/// Runs against real camera files when `PL_SAMPLE_CARD` points at a folder of them — a
/// copy of a card, say. Skipped otherwise, so `swift test` needs no photos.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["PL_SAMPLE_CARD"] != nil))
struct RealSampleTests {
    let card = URL(filePath: ProcessInfo.processInfo.environment["PL_SAMPLE_CARD"] ?? "/nonexistent", directoryHint: .isDirectory)

    @Test func capturesComeFromTheFilesThemselves() async throws {
        let items = try await CardScanner.scan(card)
        #expect(!items.isEmpty)
        for item in items where !item.isVideo {
            #expect(item.capture.source == .exif, "\(item.name) fell back to its file date")
            #expect(item.metadata.cameraModel != nil, "\(item.name) has no camera model")
        }
    }

    @Test func thumbnailsComeFromTheEmbeddedPreview() async throws {
        let items = try await CardScanner.scan(card)
        let clock = ContinuousClock()
        for item in items.prefix(12) {
            for file in item.files where file.kind != .video {
                let start = clock.now
                let thumbnail = try #require(await Thumbnailer.thumbnail(for: file.url, kind: file.kind, maxPixelSize: 512))
                let elapsed = start.duration(to: clock.now)
                #expect(max(thumbnail.width, thumbnail.height) >= 256, "\(file.name): \(thumbnail.width)×\(thumbnail.height)")
                print("\(file.name): \(thumbnail.width)×\(thumbnail.height) in \(elapsed)")
            }
        }
    }
}
