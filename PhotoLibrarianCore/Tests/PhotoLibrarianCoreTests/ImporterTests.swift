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
