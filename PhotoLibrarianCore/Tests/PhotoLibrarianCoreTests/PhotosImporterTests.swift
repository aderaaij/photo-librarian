import Foundation
import Testing
@testable import PhotoLibrarianCore

/// Stands in for PhotoKit: serves each original from a file, in pieces.
struct FakeReader: PhotosResourceReader {
    /// By `assetID/kind`.
    var files: [String: URL]
    /// Originals whose download breaks off after the first piece.
    var failing: Set<String> = []
    /// Originals whose download stops after the first piece and says it's done.
    var truncating: Set<String> = []

    func read(
        _ resource: PhotosResource,
        into write: @escaping @Sendable (Data) throws -> Void,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        guard let url = files[resource.failureID] else { throw CocoaError(.fileReadNoSuchFile) }
        let data = try Data(contentsOf: url)
        var offset = 0
        while offset < data.count {
            try Task.checkCancellation()
            let end = min(offset + 16_384, data.count)
            try write(data[offset..<end])
            if failing.contains(resource.failureID) { throw URLError(.networkConnectionLost) }
            if truncating.contains(resource.failureID) { return }
            offset = end
            progress(Double(offset) / Double(data.count))
        }
    }
}

struct PhotosImporterTests {
    /// Noon UTC on the 5th: the 5th on almost every clock, a day after the EXIF date.
    let instant = try! Fixture.date("2025-08-05T12:00:00Z")

    struct Library {
        var reader = FakeReader(files: [:])
        var assets: [String: PhotosAssetPlan] = [:]

        mutating func add(_ id: String, created: Date?, _ originals: [(PhotosResource.Kind, String, URL)]) throws {
            var resources: [PhotosResource] = []
            for (kind, name, url) in originals {
                let size = try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))[.size] as? Int64
                let resource = PhotosResource(assetID: id, kind: kind, filename: name, size: size)
                reader.files[resource.failureID] = url
                resources.append(resource)
            }
            assets[id] = PhotosAssetPlan(id: id, cloudID: "cloud-\(id)", creationDate: created, resources: resources)
        }

        /// The asset with only some of its originals picked.
        func plan(_ id: String, only kinds: Set<PhotosResource.Kind>? = nil) -> PhotosAssetPlan {
            let asset = assets[id]!
            guard let kinds else { return asset }
            return PhotosAssetPlan(
                id: id, cloudID: asset.cloudID, creationDate: asset.creationDate,
                resources: asset.resources.filter { kinds.contains($0.kind) }
            )
        }
    }

    /// A Live Photo taken at 23:30 on 4 August by the phone's clock, and a video.
    func makeLibrary(in scratch: Scratch) throws -> Library {
        var library = Library()
        let still = try Fixture.jpeg(at: scratch.path("phone/IMG_0001.JPG"), taken: "2025:08:04 23:30:00", model: "iPhone 16 Pro")
        let movie = try Fixture.bytes(40_000, at: scratch.path("phone/IMG_0001.MOV"), seed: 3)
        try library.add("A", created: instant, [(.photo, "IMG_0001.JPG", still), (.liveMovie, "IMG_0001.MOV", movie)])
        return library
    }

    func exists(_ root: URL, _ path: String) -> Bool {
        FileManager.default.fileExists(atPath: root.appending(path: path).path(percentEncoded: false))
    }

    @Test func filesByTheDayInsideTheFileNotPhotoKitsInstant() async throws {
        let scratch = try Scratch()
        let library = try makeLibrary(in: scratch)
        let primary = Destination(root: try scratch.folder("ssd/pictures"))
        let backup = Destination(root: try scratch.folder("nas/lightroom"))
        let store = try LibraryStore()

        let report = await PhotosImporter(store: store).run(
            [library.plan("A", only: [.photo])], reader: library.reader, primary: primary, backup: backup
        ) { _ in }

        #expect(report.failures.isEmpty)
        #expect(report.copied == 1)
        #expect(report.backedUp == 1)
        #expect(exists(primary.root, "2025/08/04/IMG_0001.JPG"))
        #expect(exists(backup.root, "2025/08/04/IMG_0001.JPG"))
        // The file's date is when it was taken, and nothing's left at the root.
        #expect(try Fixture.modificationDate(of: primary.root.appending(path: "2025/08/04/IMG_0001.JPG")) == instant)
        #expect(try Fixture.names(in: primary.root) == ["2025"])

        let state = try #require(try store.photosArchive()["A"])
        #expect(state.kinds == [.photo])
        #expect(state.isOnBothDrives)
        let session = try #require(try store.sessions().first)
        #expect(session.session.origin == .photos)
        #expect(session.fileCount == 1)
    }

    @Test func aLiveMovieGoesWhereItsStillWent() async throws {
        let scratch = try Scratch()
        let library = try makeLibrary(in: scratch)
        let primary = Destination(root: try scratch.folder("ssd"))
        let store = try LibraryStore()
        let importer = PhotosImporter(store: store)

        // The still first; later its movie on its own. The movie carries no date, and
        // PhotoKit's instant is the next day, but it joins its still.
        _ = await importer.run([library.plan("A", only: [.photo])], reader: library.reader, primary: primary, backup: nil) { _ in }
        let report = await importer.run([library.plan("A", only: [.liveMovie])], reader: library.reader, primary: primary, backup: nil) { _ in }

        #expect(report.copied == 1)
        #expect(try Fixture.names(in: primary.root.appending(path: "2025/08/04")) == ["IMG_0001.JPG", "IMG_0001.MOV"])
        #expect(try store.photosArchive()["A"]?.kinds == [.photo, .liveMovie])
    }

    @Test func bothHalvesOfALivePhotoLandTogether() async throws {
        let scratch = try Scratch()
        let library = try makeLibrary(in: scratch)
        let primary = Destination(root: try scratch.folder("ssd"))

        let report = await PhotosImporter(store: nil).run([library.plan("A")], reader: library.reader, primary: primary, backup: nil) { _ in }

        #expect(report.copied == 2)
        #expect(try Fixture.names(in: primary.root.appending(path: "2025/08/04")) == ["IMG_0001.JPG", "IMG_0001.MOV"])
    }

    /// A screenshot, say: nothing in the file says when. PhotoKit's instant is all there is,
    /// read on this Mac's clock.
    @Test func withNoDateInsideFallsBackToPhotoKitsInstant() async throws {
        let scratch = try Scratch()
        var library = Library()
        try library.add("S", created: instant, [(.photo, "IMG_0002.PNG", try Fixture.bytes(3_000, at: scratch.path("phone/IMG_0002.PNG")))])
        let primary = Destination(root: try scratch.folder("ssd"))

        _ = await PhotosImporter(store: nil).run([library.plan("S")], reader: library.reader, primary: primary, backup: nil) { _ in }

        let day = CaptureTime(fileDate: instant).dayKey
        #expect(exists(primary.root, String(format: "%04d/%02d/%02d/IMG_0002.PNG", day.year, day.month, day.day)))
    }

    @Test func importingAgainFindsItAlreadyThere() async throws {
        let scratch = try Scratch()
        let library = try makeLibrary(in: scratch)
        let primary = Destination(root: try scratch.folder("ssd"))
        let importer = PhotosImporter(store: try LibraryStore())

        _ = await importer.run([library.plan("A")], reader: library.reader, primary: primary, backup: nil) { _ in }
        let again = await importer.run([library.plan("A")], reader: library.reader, primary: primary, backup: nil) { _ in }

        #expect(again.copied == 0)
        #expect(again.alreadyThere == 2)
        #expect(again.failures.isEmpty)
        #expect(try Fixture.names(in: primary.root.appending(path: "2025/08/04")) == ["IMG_0001.JPG", "IMG_0001.MOV"])
        #expect(try Fixture.names(in: primary.root) == ["2025"])
    }

    @Test func aDownloadThatBreaksOffLeavesNothingBehind() async throws {
        let scratch = try Scratch()
        var library = try makeLibrary(in: scratch)
        library.reader.failing = ["A/photo"]
        let primary = Destination(root: try scratch.folder("ssd"))
        let store = try LibraryStore()

        let report = await PhotosImporter(store: store).run(
            [library.plan("A", only: [.photo])], reader: library.reader, primary: primary, backup: nil
        ) { _ in }

        #expect(report.copied == 0)
        #expect(report.failures.map(\.fileName) == ["IMG_0001.JPG"])
        #expect(try Fixture.names(in: primary.root).isEmpty)
        #expect(try store.photosArchive().isEmpty)
    }

    /// PhotoKit can finish without an error and without all the bytes. Kept, that would be
    /// a verified copy of the wrong thing — and grounds to remove the real one from iCloud.
    @Test func aDownloadThatEndsShortOrEmptyIsntKept() async throws {
        let scratch = try Scratch()
        var library = Library()
        let still = try Fixture.bytes(50_000, at: scratch.path("phone/IMG_0005.JPG"))
        let empty = try Fixture.bytes(0, at: scratch.path("phone/IMG_0006.JPG"))
        try library.add("T", created: instant, [(.photo, "IMG_0005.JPG", still)])
        library.reader.truncating = ["T/photo"]
        library.assets["E"] = PhotosAssetPlan(id: "E", cloudID: nil, creationDate: instant, resources: [
            PhotosResource(assetID: "E", kind: .photo, filename: "IMG_0006.JPG", size: nil),
        ])
        library.reader.files["E/photo"] = empty
        let primary = Destination(root: try scratch.folder("ssd"))
        let store = try LibraryStore()

        let report = await PhotosImporter(store: store).run(
            [library.plan("T"), library.plan("E")], reader: library.reader, primary: primary, backup: nil
        ) { _ in }

        #expect(report.copied == 0)
        #expect(Set(report.failures.map(\.fileName)) == ["IMG_0005.JPG", "IMG_0006.JPG"])
        #expect(try Fixture.names(in: primary.root).isEmpty)
        #expect(try store.photosArchive().isEmpty)
    }

    /// A JPEG whose RAW didn't make it isn't imported yet, and so can be imported again.
    @Test func aPairIsOnlyImportedOnceBothHalvesAre() async throws {
        let scratch = try Scratch()
        var library = Library()
        let jpeg = try Fixture.jpeg(at: scratch.path("phone/IMG_0007.JPG"), taken: "2025:08:04 10:00:00")
        let raw = try Fixture.bytes(30_000, at: scratch.path("phone/IMG_0007.DNG"))
        try library.add("P", created: instant, [(.photo, "IMG_0007.JPG", jpeg), (.alternatePhoto, "IMG_0007.DNG", raw)])
        let primary = Destination(root: try scratch.folder("ssd"))
        let store = try LibraryStore()
        var failing = library.reader
        failing.failing = ["P/alternatePhoto"]

        _ = await PhotosImporter(store: store).run([library.plan("P")], reader: failing, primary: primary, backup: nil) { _ in }
        #expect(try store.photosArchive()["P"]?.hasMain == false)

        _ = await PhotosImporter(store: store).run(
            [library.plan("P", only: [.alternatePhoto])], reader: library.reader, primary: primary, backup: nil
        ) { _ in }
        #expect(try store.photosArchive()["P"]?.hasMain == true)
        #expect(try Fixture.names(in: primary.root.appending(path: "2025/08/04")) == ["IMG_0007.JPG", "IMG_0007.DNG"])
    }

    /// Where the still is, not where its date would put it today: the layout may have
    /// changed since.
    @Test func laterPartsJoinTheFolderTheFirstOnesWentTo() async throws {
        let scratch = try Scratch()
        let library = try makeLibrary(in: scratch)
        let root = try scratch.folder("ssd")
        let backupRoot = try scratch.folder("nas")
        let store = try LibraryStore()
        let importer = PhotosImporter(store: store)

        _ = await importer.run(
            [library.plan("A", only: [.photo])], reader: library.reader,
            primary: Destination(root: root), backup: Destination(root: backupRoot)
        ) { _ in }
        let changed = FolderTemplate("{yyyy}/{MM}")
        _ = await importer.run(
            [library.plan("A", only: [.liveMovie])], reader: library.reader,
            primary: Destination(root: root, template: changed), backup: Destination(root: backupRoot, template: changed)
        ) { _ in }

        #expect(try Fixture.names(in: root.appending(path: "2025/08/04")) == ["IMG_0001.JPG", "IMG_0001.MOV"])
        #expect(try Fixture.names(in: backupRoot.appending(path: "2025/08/04")) == ["IMG_0001.JPG", "IMG_0001.MOV"])
    }

    /// Recovered from Recently Deleted and imported again, it's in the library again.
    @Test func importingAgainForgetsARemoval() async throws {
        let scratch = try Scratch()
        let library = try makeLibrary(in: scratch)
        let primary = Destination(root: try scratch.folder("ssd"))
        let store = try LibraryStore()
        let importer = PhotosImporter(store: store)

        _ = await importer.run([library.plan("A", only: [.photo])], reader: library.reader, primary: primary, backup: nil) { _ in }
        try store.markRemovedFromPhotos(["A"])
        #expect(try store.photosArchive()["A"]?.removedAt != nil)
        _ = await importer.run([library.plan("A", only: [.liveMovie])], reader: library.reader, primary: primary, backup: nil) { _ in }

        #expect(try store.photosArchive()["A"]?.removedAt == nil)
    }

    @Test func neverOverwritesADifferentFileWithTheSameName() async throws {
        let scratch = try Scratch()
        let library = try makeLibrary(in: scratch)
        let primary = Destination(root: try scratch.folder("ssd"))
        let existing = try Fixture.bytes(5_000, at: primary.root.appending(path: "2025/08/04/IMG_0001.JPG"), seed: 9)
        let before = try VerifiedCopier.sha256(of: existing)

        let report = await PhotosImporter(store: nil).run(
            [library.plan("A", only: [.photo])], reader: library.reader, primary: primary, backup: nil
        ) { _ in }

        #expect(report.copied == 0)
        #expect(report.failures.count == 1)
        #expect(try VerifiedCopier.sha256(of: existing) == before)
        #expect(try Fixture.names(in: primary.root) == ["2025"])
    }

    @Test func refusesWhenThePrimaryIsUnplugged() async throws {
        let scratch = try Scratch()
        let library = try makeLibrary(in: scratch)
        let primary = Destination(root: scratch.path("ssd"))   // unplugged

        let report = await PhotosImporter(store: nil).run([library.plan("A")], reader: library.reader, primary: primary, backup: nil) { _ in }

        #expect(report.copied == 0)
        #expect(report.failures.count == 2)
        #expect(!FileManager.default.fileExists(atPath: primary.root.path(percentEncoded: false)))
    }

    @Test func aBackupWaitsForItsDriveThenRuns() async throws {
        let scratch = try Scratch()
        let library = try makeLibrary(in: scratch)
        let primary = Destination(root: try scratch.folder("ssd"))
        let backup = Destination(root: scratch.path("nas"))   // unplugged
        let store = try LibraryStore()

        let report = await PhotosImporter(store: store).run([library.plan("A")], reader: library.reader, primary: primary, backup: backup) { _ in }

        #expect(report.copied == 2)
        #expect(report.backupPending == 2)
        #expect(try store.photosArchive()["A"]?.isWaitingForBackup == true)
        #expect(!FileManager.default.fileExists(atPath: backup.root.path(percentEncoded: false)))

        _ = try scratch.folder("nas")   // plugged back in
        let resumed = await Importer(store: store).resumePendingBackups { _ in }

        #expect(resumed.backedUp == 2)
        #expect(exists(backup.root, "2025/08/04/IMG_0001.MOV"))
        let state = try #require(try store.photosArchive()["A"])
        #expect(!state.isWaitingForBackup)
        #expect(state.isOnBothDrives)
    }

    /// A Lightroom export AirDropped to the phone, named after its RAW: filed by its day it
    /// would land beside its own source, and on a case-insensitive drive clash with the
    /// camera's JPEG. It's linked to the source instead.
    @Test func anExportOfAnArchivedPhotoIsLinkedNotCopied() async throws {
        let scratch = try Scratch()
        let primary = Destination(root: try scratch.folder("ssd/pictures"))
        let backup = Destination(root: try scratch.folder("nas/lightroom"))
        let raw = try Fixture.bytes(30_000, at: primary.root.appending(path: "2026/09/25/DSCF0001.RAF"))
        try Fixture.jpeg(at: primary.root.appending(path: "2026/09/25/DSCF0001.JPG"))
        var library = Library()
        let export = try Fixture.export(at: scratch.path("Desktop/DSCF0001.jpg"), of: "DSCF0001.RAF")
        try library.add("E", created: instant, [(.photo, "DSCF0001.jpg", export)])
        let store = try LibraryStore()

        let report = await PhotosImporter(store: store).run(
            [library.plan("E")], reader: library.reader, primary: primary, backup: backup
        ) { _ in }

        #expect(report.failures.isEmpty)
        #expect(report.exports == 1)
        #expect(report.copied == 0)
        #expect(try Fixture.names(in: primary.root.appending(path: "2026/09/25")) == ["DSCF0001.RAF", "DSCF0001.JPG"])
        #expect(try Fixture.names(in: primary.root) == ["2026"])
        #expect(try Fixture.names(in: backup.root).isEmpty)
        let linked = try #require(try store.photosExports()["E"])
        #expect(linked.sourceName == "DSCF0001.RAF")
        #expect(linked.cloudIdentifier == "cloud-E")
        #expect(linked.sourcePaths == [raw.path(percentEncoded: false)])
        #expect(try store.photosArchive()["E"] == nil)
    }

    /// An export whose source isn't in the archive is the only copy anyone has: it's
    /// imported like any photo.
    @Test func anExportWhoseSourceIsntArchivedIsImported() async throws {
        let scratch = try Scratch()
        let primary = Destination(root: try scratch.folder("ssd"))
        var library = Library()
        let export = try Fixture.export(at: scratch.path("Desktop/DSCF0001.jpg"), of: "DSCF0001.RAF")
        try library.add("E", created: instant, [(.photo, "DSCF0001.jpg", export)])
        let store = try LibraryStore()

        let report = await PhotosImporter(store: store).run([library.plan("E")], reader: library.reader, primary: primary, backup: nil) { _ in }

        #expect(report.exports == 0)
        #expect(report.copied == 1)
        #expect(exists(primary.root, "2026/09/25/DSCF0001.jpg"))
        #expect(try store.photosExports().isEmpty)
    }

    @Test func reportsProgressByFileWhenSizesArentKnown() async throws {
        let scratch = try Scratch()
        var library = Library()
        let still = try Fixture.jpeg(at: scratch.path("phone/IMG_0003.JPG"), taken: "2025:08:04 10:00:00")
        library.assets["U"] = PhotosAssetPlan(id: "U", cloudID: nil, creationDate: instant, resources: [
            PhotosResource(assetID: "U", kind: .photo, filename: "IMG_0003.JPG", size: nil),
        ])
        library.reader.files["U/photo"] = still
        let primary = Destination(root: try scratch.folder("ssd"))
        let seen = Seen()

        _ = await PhotosImporter(store: nil).run([library.plan("U")], reader: library.reader, primary: primary, backup: nil) {
            seen.add($0)
        }

        let last = try #require(seen.all.last)
        #expect(last.byteCount == 0)
        #expect(last.fraction == 1)
    }
}

/// Progress as it was reported, from whatever thread reported it.
final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [ImportProgress] = []

    func add(_ progress: ImportProgress) { lock.withLock { values.append(progress) } }
    var all: [ImportProgress] { lock.withLock { values } }
}
