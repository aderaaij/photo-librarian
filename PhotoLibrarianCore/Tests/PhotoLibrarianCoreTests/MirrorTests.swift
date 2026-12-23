import Foundation
import Synchronization
import Testing
@testable import PhotoLibrarianCore

/// A mirror copies one way and never deletes. A file at the destination is never replaced,
/// except by a verified newer copy under `.replaceWithNewer`, and a drive that isn't there
/// is never created.
struct MirrorTests {
    /// Small chunks, so every copy crosses several chunk boundaries.
    var copier: VerifiedCopier {
        var copier = VerifiedCopier()
        copier.chunkSize = 64 * 1024
        return copier
    }

    let monday = try! Fixture.date("2026-09-28T10:00:00Z")
    let tuesday = try! Fixture.date("2026-09-29T10:00:00Z")

    func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) }

    // MARK: Copying what's missing

    @Test func copiesWhatsMissingWithItsDates() async throws {
        let scratch = try Scratch()
        let ssd = try scratch.folder("ssd/pictures")
        let nas = try scratch.folder("nas/lightroom")
        try Fixture.bytes(300_000, at: ssd.appending(path: "2026/09/28/DSCF0001.RAF"), modified: monday)
        try Fixture.bytes(40_000, at: ssd.appending(path: "2026/09/28/DSCF0001.JPG"), modified: monday)
        try Fixture.bytes(50_000, at: ssd.appending(path: "2026/09/29/DSCF0002.JPG"), modified: tuesday)
        let mirror = Mirror.photoArchive(source: ssd.path(percentEncoded: false), destination: nas.path(percentEncoded: false))

        let plan = try await MirrorRunner.plan(mirror)

        #expect(plan.sourceFileCount == 3)
        #expect(plan.sourceBytes == 390_000)
        #expect(Set(plan.missing.map(\.relativePath)) == [
            "2026/09/28/DSCF0001.RAF", "2026/09/28/DSCF0001.JPG", "2026/09/29/DSCF0002.JPG",
        ])
        #expect(plan.bytesToCopy == 390_000)
        #expect(!plan.isInSync)

        let report = await MirrorRunner.run(plan, settle: 0, copier: copier)

        #expect(report.copied == 3)
        #expect(report.bytesCopied == 390_000)
        #expect(report.failures.isEmpty)
        let raw = nas.appending(path: "2026/09/28/DSCF0001.RAF")
        #expect(try VerifiedCopier.sha256(of: raw) == VerifiedCopier.sha256(of: ssd.appending(path: "2026/09/28/DSCF0001.RAF")))
        #expect(try Fixture.modificationDate(of: raw) == monday)
        #expect(try Fixture.modificationDate(of: nas.appending(path: "2026/09/29/DSCF0002.JPG")) == tuesday)
        #expect(try Fixture.names(in: nas.appending(path: "2026/09/28")) == ["DSCF0001.RAF", "DSCF0001.JPG"])

        // Compared again, it's all there.
        let again = try await MirrorRunner.plan(mirror)
        #expect(again.inSync == 3)
        #expect(again.isInSync)
    }

    @Test func leavesFilesInSyncAlone() async throws {
        let scratch = try Scratch()
        let ssd = try scratch.folder("ssd")
        let nas = try scratch.folder("nas")
        try Fixture.bytes(20_000, at: ssd.appending(path: "2026/DSCF0001.RAF"), modified: tuesday)
        // Same bytes, but another tool copied it without keeping its date.
        let copy = try Fixture.bytes(20_000, at: nas.appending(path: "2026/DSCF0001.RAF"), modified: monday)
        let mirror = Mirror.photoArchive(source: ssd.path(percentEncoded: false), destination: nas.path(percentEncoded: false))

        let plan = try await MirrorRunner.plan(mirror)
        let report = await MirrorRunner.run(plan, settle: 0, copier: copier)

        #expect(plan.inSync == 1)
        #expect(plan.isInSync)
        #expect(report.copied == 0)
        #expect(report.failures.isEmpty)
        #expect(try Fixture.modificationDate(of: copy) == monday)
    }

    @Test func aDifferentFileUnderKeepIsLeftAloneAndReported() async throws {
        let scratch = try Scratch()
        let ssd = try scratch.folder("ssd")
        let nas = try scratch.folder("nas")
        try Fixture.bytes(20_000, at: ssd.appending(path: "2024/DSCF3726.JPG"), seed: 1, modified: tuesday)
        let other = try Fixture.bytes(18_000, at: nas.appending(path: "2024/DSCF3726.JPG"), seed: 2, modified: monday)
        let before = try VerifiedCopier.sha256(of: other)
        let mirror = Mirror.photoArchive(source: ssd.path(percentEncoded: false), destination: nas.path(percentEncoded: false))

        let plan = try await MirrorRunner.plan(mirror)
        let report = await MirrorRunner.run(plan, settle: 0, copier: copier)

        #expect(plan.conflicts.map(\.source.relativePath) == ["2024/DSCF3726.JPG"])
        #expect(plan.conflicts.first?.destinationSize == 18_000)
        #expect(plan.changed.isEmpty)
        #expect(plan.toCopy.isEmpty)
        #expect(!plan.isInSync)
        #expect(report.copied == 0)
        #expect(report.replaced == 0)
        #expect(try VerifiedCopier.sha256(of: other) == before)
        #expect(try Fixture.modificationDate(of: other) == monday)
        #expect(try Fixture.names(in: nas.appending(path: "2024")) == ["DSCF3726.JPG"])
    }

    // MARK: Names that differ only in case

    /// The test's own drive takes `DSCF6307.jpg` and `DSCF6307.JPG` for one name, as the Mac
    /// does with a NAS that has both. Nil where it doesn't: a case-sensitive volume.
    func caseFoldingScratch() throws -> Scratch? {
        let scratch = try Scratch()
        return Destination(root: scratch.url).isCaseSensitive ? nil : scratch
    }

    @Test(arguments: [Mirror.Changed.keep, .replaceWithNewer])
    func aDifferentFileInAnotherCaseIsAConflict(changed: Mirror.Changed) async throws {
        guard let scratch = try caseFoldingScratch() else { return }
        let ssd = try scratch.folder("ssd")
        let nas = try scratch.folder("nas")
        try Fixture.bytes(20_000, at: ssd.appending(path: "2026/DSCF6307.JPG"), seed: 1, modified: tuesday)
        // The same size, too: a name in another case isn't enough to call it the same.
        try Fixture.bytes(20_000, at: ssd.appending(path: "2026/DSCF6308.JPG"), seed: 1, modified: tuesday)
        let export = try Fixture.bytes(3_000, at: nas.appending(path: "2026/DSCF6307.jpg"), seed: 2, modified: monday)
        try Fixture.bytes(20_000, at: nas.appending(path: "2026/DSCF6308.jpg"), seed: 2, modified: monday)
        let before = try VerifiedCopier.sha256(of: export)
        let mirror = Mirror(
            name: "Photos", source: ssd.path(percentEncoded: false), destination: nas.path(percentEncoded: false), changed: changed
        )

        let plan = try await MirrorRunner.plan(mirror)
        let report = await MirrorRunner.run(plan, settle: 0, copier: copier)

        #expect(plan.missing.isEmpty)
        #expect(plan.changed.isEmpty)
        #expect(plan.conflicts.map(\.source.relativePath) == ["2026/DSCF6307.JPG", "2026/DSCF6308.JPG"])
        #expect(plan.conflicts.map(\.otherSpelling) == ["DSCF6307.jpg", "DSCF6308.jpg"])
        #expect(plan.conflicts.first?.destinationSize == 3_000)
        #expect(plan.conflicts.first?.explanation == "A different file whose name differs only in case: DSCF6307.jpg")
        #expect(MirrorPlanInfo(plan).otherSpellings?["2026/DSCF6307.JPG"] == "DSCF6307.jpg")
        #expect(report.failures.isEmpty)
        #expect(report.copied == 0)
        #expect(try VerifiedCopier.sha256(of: export) == before)
        #expect(try Fixture.names(in: nas.appending(path: "2026")) == ["DSCF6307.jpg", "DSCF6308.jpg"])
    }

    @Test func theSameFileInAnotherCaseIsInSync() async throws {
        guard let scratch = try caseFoldingScratch() else { return }
        let ssd = try scratch.folder("ssd")
        let nas = try scratch.folder("nas")
        try Fixture.bytes(200_000, at: ssd.appending(path: "2026/IMG_0001.HEIC"), modified: tuesday)
        try Fixture.bytes(200_000, at: nas.appending(path: "2026/IMG_0001.heic"), modified: tuesday)
        // Copied by something that didn't keep its date: read to be sure.
        try Fixture.bytes(200_000, at: ssd.appending(path: "2026/IMG_0002.HEIC"), modified: tuesday)
        try Fixture.bytes(200_000, at: nas.appending(path: "2026/IMG_0002.heic"), modified: monday)

        let plan = try await MirrorRunner.plan(
            .photoArchive(source: ssd.path(percentEncoded: false), destination: nas.path(percentEncoded: false))
        )

        #expect(plan.inSync == 2)
        #expect(plan.isInSync)
    }

    /// A case-sensitive source can hold both spellings. A destination that can't gets the
    /// first; the second is a conflict from the start, not a copy that fails.
    @Test func twoSpellingsInTheSourceNeedADestinationThatTellsThemApart() throws {
        let scratch = try Scratch()
        let ssd = try scratch.folder("ssd")
        let nas = try scratch.folder("nas")
        let mirror = Mirror.photoArchive(source: ssd.path(percentEncoded: false), destination: nas.path(percentEncoded: false))
        let listing = MirrorRunner.SourceListing(files: [
            MirrorFile(relativePath: "2026/DSCF6307.JPG", size: 20_000, modified: monday),
            MirrorFile(relativePath: "2026/DSCF6307.jpg", size: 3_000, modified: tuesday),
        ])

        let folding = try MirrorRunner.compare(listing, of: mirror, foldsCase: true)
        let sensitive = try MirrorRunner.compare(listing, of: mirror, foldsCase: false)

        #expect(folding.missing.count == 1)
        #expect(folding.conflicts.count == 1)
        #expect(folding.conflicts.first?.otherSpelling == folding.missing.first.map { String($0.relativePath.dropFirst(5)) })
        #expect(sensitive.missing.count == 2)
        #expect(sensitive.conflicts.isEmpty)
    }

    // MARK: Replacing with newer

    @Test func replaceWithNewerReplacesAnOlderCopyWithAVerifiedOne() async throws {
        let scratch = try Scratch()
        let lightroom = try scratch.folder("ssd/Lightroom")
        let catalogs = try scratch.folder("nas/lightroom_catalogue")
        // Same size, different bytes: a SQLite catalog changes without growing.
        let catalog = try Fixture.bytes(200_000, at: lightroom.appending(path: "Catalog.lrcat"), seed: 2, modified: tuesday)
        let old = try Fixture.bytes(200_000, at: catalogs.appending(path: "Catalog.lrcat"), seed: 1, modified: monday)
        let mirror = Mirror.lightroomCatalog(
            source: lightroom.path(percentEncoded: false), destination: catalogs.path(percentEncoded: false)
        )

        let plan = try await MirrorRunner.plan(mirror)
        #expect(plan.changed.map(\.source.relativePath) == ["Catalog.lrcat"])
        #expect(plan.conflicts.isEmpty)
        #expect(plan.toCopy.count == 1)

        let report = await MirrorRunner.run(plan, settle: 0, copier: copier)

        #expect(report.replaced == 1)
        #expect(report.copied == 0)
        #expect(report.failures.isEmpty)
        #expect(try VerifiedCopier.sha256(of: old) == VerifiedCopier.sha256(of: catalog))
        #expect(try Fixture.modificationDate(of: old) == tuesday)
        // No temporary file left next to it, and the source untouched.
        #expect(try Fixture.names(in: catalogs) == ["Catalog.lrcat"])
        #expect(try Fixture.modificationDate(of: catalog) == tuesday)
        #expect(try await MirrorRunner.plan(mirror).isInSync)
    }

    @Test func replaceWithNewerNeverReplacesANewerCopy() async throws {
        let scratch = try Scratch()
        let lightroom = try scratch.folder("ssd/Lightroom")
        let catalogs = try scratch.folder("nas/lightroom_catalogue")
        try Fixture.bytes(200_000, at: lightroom.appending(path: "Catalog.lrcat"), seed: 1, modified: monday)
        let newer = try Fixture.bytes(210_000, at: catalogs.appending(path: "Catalog.lrcat"), seed: 2, modified: tuesday)
        // The same date, but different: not newer, so not replaced either.
        try Fixture.bytes(1_000, at: lightroom.appending(path: "Settings.agprefs"), seed: 1, modified: monday)
        let sameDate = try Fixture.bytes(2_000, at: catalogs.appending(path: "Settings.agprefs"), seed: 2, modified: monday)
        let before = [try VerifiedCopier.sha256(of: newer), try VerifiedCopier.sha256(of: sameDate)]
        let mirror = Mirror.lightroomCatalog(
            source: lightroom.path(percentEncoded: false), destination: catalogs.path(percentEncoded: false)
        )

        let plan = try await MirrorRunner.plan(mirror)
        let report = await MirrorRunner.run(plan, settle: 0, copier: copier)

        #expect(plan.changed.isEmpty)
        #expect(Set(plan.conflicts.map(\.source.relativePath)) == ["Catalog.lrcat", "Settings.agprefs"])
        #expect(report.replaced == 0)
        #expect([try VerifiedCopier.sha256(of: newer), try VerifiedCopier.sha256(of: sameDate)] == before)
        #expect(try Fixture.modificationDate(of: newer) == tuesday)
    }

    /// Lightroom's lock and a catalog's write-ahead log are there while it's open: the
    /// backup waits. Left empty after it closes, they're not copied, and don't hold it up.
    @Test func aCatalogInUseWaitsAndItsSideFilesStayBehind() async throws {
        let scratch = try Scratch()
        let lightroom = try scratch.folder("ssd/Lightroom")
        let catalogs = try scratch.folder("nas/lightroom_catalogue")
        try Fixture.bytes(200_000, at: lightroom.appending(path: "Catalog.lrcat"), modified: tuesday)
        let wal = try Fixture.bytes(4_000, at: lightroom.appending(path: "Catalog.lrcat-wal"), modified: tuesday)
        try Fixture.bytes(72, at: lightroom.appending(path: "Catalog.lrcat.lock"), modified: tuesday)
        let mirror = Mirror.lightroomCatalog(
            source: lightroom.path(percentEncoded: false), destination: catalogs.path(percentEncoded: false)
        )

        await #expect(throws: MirrorError.self) { try await MirrorRunner.plan(mirror) }

        // Closed: the lock gone, the log checkpointed and left empty.
        try FileManager.default.removeItem(at: lightroom.appending(path: "Catalog.lrcat.lock"))
        try Data().write(to: wal)
        try Fixture.bytes(0, at: lightroom.appending(path: "Catalog.lrcat-shm"))
        let plan = try await MirrorRunner.plan(mirror)
        let report = await MirrorRunner.run(plan, settle: 0, copier: copier)

        #expect(plan.missing.map(\.relativePath) == ["Catalog.lrcat"])
        #expect(report.copied == 1)
        #expect(try Fixture.names(in: catalogs) == ["Catalog.lrcat"])
    }

    /// A file written to in the last minute may still be being written: it waits.
    @Test func aFileStillBeingWrittenWaitsForTheNextRun() async throws {
        let scratch = try Scratch()
        let pictures = try scratch.folder("ssd/pictures")
        let nas = try scratch.folder("nas/lightroom")
        try Fixture.bytes(20_000, at: pictures.appending(path: "2026/09/30/export.jpg"))
        try Fixture.bytes(20_000, at: pictures.appending(path: "2026/09/29/DSCF0001.RAF"), modified: monday)
        let mirror = Mirror.photoArchive(source: pictures.path(percentEncoded: false), destination: nas.path(percentEncoded: false))

        let report = await MirrorRunner.run(try await MirrorRunner.plan(mirror), copier: copier)

        #expect(report.copied == 1)
        #expect(report.deferred == 1)
        #expect(report.failures.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: nas.appending(path: "2026/09/30").path(percentEncoded: false)))
    }

    /// `~/Pictures` linked to another drive is walked where it leads. Unfollowed, it looks
    /// empty — and an empty source looks backed up.
    @Test func aLinkedSourceIsWalkedWhereItLeads() async throws {
        let scratch = try Scratch()
        let real = try scratch.folder("elsewhere/Pictures")
        try Fixture.bytes(10_000, at: real.appending(path: "2026/09/20/IMG_0001.HEIC"), modified: monday)
        let link = scratch.path("Pictures")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let nas = try scratch.folder("nas/lightroom")
        let mirror = Mirror.yearFolders(source: link.path(percentEncoded: false), destination: nas.path(percentEncoded: false))

        let plan = try await MirrorRunner.plan(mirror)

        #expect(plan.missing.map(\.relativePath) == ["2026/09/20/IMG_0001.HEIC"])
    }

    @Test func aCopyThatChangedSinceTheCompareIsntReplaced() async throws {
        let scratch = try Scratch()
        let lightroom = try scratch.folder("ssd/Lightroom")
        let catalogs = try scratch.folder("nas/lightroom_catalogue")
        try Fixture.bytes(20_000, at: lightroom.appending(path: "Catalog.lrcat"), seed: 1, modified: tuesday)
        try Fixture.bytes(20_000, at: catalogs.appending(path: "Catalog.lrcat"), seed: 2, modified: monday)
        let mirror = Mirror.lightroomCatalog(
            source: lightroom.path(percentEncoded: false), destination: catalogs.path(percentEncoded: false)
        )
        let plan = try await MirrorRunner.plan(mirror)
        #expect(plan.changed.count == 1)

        // Between the compare and the run, something writes a newer copy at the destination.
        let later = try Fixture.date("2026-09-30T10:00:00Z")
        let newer = try Fixture.bytes(20_000, at: catalogs.appending(path: "Catalog.lrcat"), seed: 3, modified: later)
        let before = try VerifiedCopier.sha256(of: newer)
        let report = await MirrorRunner.run(plan, settle: 0, copier: copier)

        #expect(report.replaced == 0)
        #expect(report.failures.count == 1)
        #expect(try VerifiedCopier.sha256(of: newer) == before)
        #expect(try Fixture.names(in: catalogs) == ["Catalog.lrcat"])
    }

    /// Replacing is for a catalog's folder, and the editor warns about any other.
    @Test func knowsAFolderWithALightroomCatalog() async throws {
        let scratch = try Scratch()
        let lightroom = try scratch.folder("ssd/Lightroom")
        let pictures = try scratch.folder("ssd/pictures")
        try Fixture.bytes(100, at: lightroom.appending(path: "Catalog.lrcat"))
        try Fixture.bytes(100, at: pictures.appending(path: "2026/DSCF0001.RAF"))
        // Left beside a catalog that's gone, and a hidden leftover: neither is a catalog.
        try Fixture.bytes(100, at: pictures.appending(path: "Old.lrcat-data/data.db"))
        try Fixture.bytes(100, at: pictures.appending(path: "._Catalog.lrcat"))

        #expect(await Mirror.hasLightroomCatalog(lightroom.path(percentEncoded: false)) == true)
        #expect(await Mirror.hasLightroomCatalog(pictures.path(percentEncoded: false)) == false)
        #expect(await Mirror.hasLightroomCatalog(scratch.path("unplugged").path(percentEncoded: false)) == nil)
        #expect(await Mirror.hasLightroomCatalog("") == nil)
    }

    // MARK: What's included

    @Test func includeOnlyPicksAmongTheTopLevel() async throws {
        let scratch = try Scratch()
        let pictures = try scratch.folder("Pictures")
        let nas = try scratch.folder("nas/lightroom")
        try Fixture.bytes(100, at: pictures.appending(path: "2026/09/28/IMG_0001.HEIC"))
        // Inside a year folder, names don't have to match `20*`.
        try Fixture.bytes(100, at: pictures.appending(path: "2025/Screenshots/IMG_0002.PNG"))
        try Fixture.bytes(100, at: pictures.appending(path: "Photos Library.photoslibrary/database/Photos.sqlite"))
        try Fixture.bytes(100, at: pictures.appending(path: "Wallpapers/2026.jpg"))
        try Fixture.bytes(100, at: pictures.appending(path: "notes.txt"))
        let mirror = Mirror.yearFolders(source: pictures.path(percentEncoded: false), destination: nas.path(percentEncoded: false))

        let plan = try await MirrorRunner.plan(mirror)

        #expect(Set(plan.missing.map(\.relativePath)) == ["2026/09/28/IMG_0001.HEIC", "2025/Screenshots/IMG_0002.PNG"])
        #expect(plan.sourceFileCount == 2)
    }

    @Test func excludesNamesAtAnyDepthAndLooksInsidePackages() async throws {
        let scratch = try Scratch()
        let lightroom = try scratch.folder("ssd/Lightroom")
        let catalogs = try scratch.folder("nas/lightroom_catalogue")
        try Fixture.bytes(100, at: lightroom.appending(path: "Catalog.lrcat"))
        try Fixture.bytes(100, at: lightroom.appending(path: "Catalog Previews.lrdata/0/01/abc.lrprev"))
        try Fixture.bytes(100, at: lightroom.appending(path: "Catalog Helper.lrdata/helper.db"))
        try Fixture.bytes(100, at: lightroom.appending(path: "Catalog Sync.lrdata/sync.db"))
        try Fixture.bytes(100, at: lightroom.appending(path: "Icon\r"))
        try Fixture.bytes(100, at: lightroom.appending(path: "Backups/2026-09-28 1000/Catalog.zip"))
        try Fixture.bytes(100, at: lightroom.appending(path: "Backups/Icon\r"))
        try Fixture.bytes(100, at: lightroom.appending(path: "Backups/@eaDir/thumb.jpg"))
        // A package that isn't excluded is a folder like any other.
        try Fixture.bytes(100, at: lightroom.appending(path: "Catalog.lrcat-data/data.db"))
        let mirror = Mirror.lightroomCatalog(
            source: lightroom.path(percentEncoded: false), destination: catalogs.path(percentEncoded: false)
        )

        let plan = try await MirrorRunner.plan(mirror)

        #expect(Set(plan.missing.map(\.relativePath)) == [
            "Catalog.lrcat", "Backups/2026-09-28 1000/Catalog.zip", "Catalog.lrcat-data/data.db",
        ])
    }

    @Test func skipsHiddenFilesAndSymlinks() async throws {
        let scratch = try Scratch()
        let ssd = try scratch.folder("ssd")
        let nas = try scratch.folder("nas")
        let elsewhere = try Fixture.bytes(100, at: scratch.path("elsewhere/DSCF9999.RAF"))
        try Fixture.bytes(100, at: ssd.appending(path: "2026/DSCF0001.RAF"))
        try Fixture.bytes(100, at: ssd.appending(path: ".DS_Store"))
        try Fixture.bytes(100, at: ssd.appending(path: "2026/._DSCF0001.RAF"))
        try Fixture.bytes(100, at: ssd.appending(path: ".Spotlight-V100/Store-V2/store.db"))
        let fm = FileManager.default
        try fm.createSymbolicLink(at: ssd.appending(path: "2026/DSCF9999.RAF"), withDestinationURL: elsewhere)
        try fm.createSymbolicLink(at: ssd.appending(path: "Elsewhere"), withDestinationURL: elsewhere.deletingLastPathComponent())
        // A link back into the source would go round forever if it were followed.
        try fm.createSymbolicLink(at: ssd.appending(path: "2026/Loop"), withDestinationURL: ssd)
        let mirror = Mirror.photoArchive(source: ssd.path(percentEncoded: false), destination: nas.path(percentEncoded: false))

        let plan = try await MirrorRunner.plan(mirror)
        let report = await MirrorRunner.run(plan, settle: 0, copier: copier)

        #expect(plan.missing.map(\.relativePath) == ["2026/DSCF0001.RAF"])
        #expect(report.copied == 1)
        #expect(try Fixture.names(in: nas) == ["2026"])
        #expect(try Fixture.names(in: nas.appending(path: "2026")) == ["DSCF0001.RAF"])
    }

    @Test func goesOnPastAFolderItCantRead() async throws {
        let scratch = try Scratch()
        let ssd = try scratch.folder("ssd")
        let nas = try scratch.folder("nas")
        try Fixture.bytes(100, at: ssd.appending(path: "2026/DSCF0001.RAF"))
        try Fixture.bytes(100, at: ssd.appending(path: "2026/locked/DSCF0002.RAF"))
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o000], ofItemAtPath: ssd.appending(path: "2026/locked").path(percentEncoded: false)
        )
        let mirror = Mirror.photoArchive(source: ssd.path(percentEncoded: false), destination: nas.path(percentEncoded: false))

        let plan = try await MirrorRunner.plan(mirror)

        #expect(plan.missing.map(\.relativePath) == ["2026/DSCF0001.RAF"])
        #expect(plan.unreadable == ["2026/locked"])
        #expect(!plan.isInSync)
    }

    // MARK: Drives

    @Test func refusesAnUnpluggedDriveAndCreatesNothing() async throws {
        let scratch = try Scratch()
        let ssd = try scratch.folder("ssd")
        try Fixture.bytes(100, at: ssd.appending(path: "2026/DSCF0001.RAF"))
        let nas = scratch.path("nas/lightroom")   // unplugged

        await #expect(throws: MirrorError.destinationUnavailable(nas.path(percentEncoded: false))) {
            try await MirrorRunner.plan(.photoArchive(source: ssd.path(percentEncoded: false), destination: nas.path(percentEncoded: false)))
        }
        let away = scratch.path("card")   // unplugged
        await #expect(throws: MirrorError.sourceUnavailable(away.path(percentEncoded: false))) {
            try await MirrorRunner.plan(.photoArchive(source: away.path(percentEncoded: false), destination: ssd.path(percentEncoded: false)))
        }
        #expect(!exists(scratch.path("nas")))
        #expect(!exists(away))
    }

    @Test func aDriveThatGoesAfterTheCompareGetsNothingWritten() async throws {
        let scratch = try Scratch()
        let ssd = try scratch.folder("ssd")
        let nas = try scratch.folder("nas/lightroom")
        try Fixture.bytes(100, at: ssd.appending(path: "2026/09/28/DSCF0001.RAF"))
        try Fixture.bytes(100, at: ssd.appending(path: "2026/09/28/DSCF0002.RAF"))
        let mirror = Mirror.photoArchive(source: ssd.path(percentEncoded: false), destination: nas.path(percentEncoded: false))
        let plan = try await MirrorRunner.plan(mirror)

        // Unplugged: the folder is gone, and must not come back.
        try FileManager.default.moveItem(at: nas, to: scratch.path("nas/unplugged"))
        let report = await MirrorRunner.run(plan, settle: 0, copier: copier)

        #expect(report.copied == 0)
        #expect(report.failures.count == 2)
        #expect(!exists(nas))
    }

    @Test func aDriveThatGoesMidRunGetsNothingMoreWritten() async throws {
        let scratch = try Scratch()
        let ssd = try scratch.folder("ssd")
        let nas = try scratch.folder("nas/lightroom")
        for index in 1...3 {
            try Fixture.bytes(10_000, at: ssd.appending(path: "2026/09/28/DSCF000\(index).RAF"), seed: UInt8(index))
        }
        let mirror = Mirror.photoArchive(source: ssd.path(percentEncoded: false), destination: nas.path(percentEncoded: false))
        let plan = try await MirrorRunner.plan(mirror)
        let asked = Calls()
        let unplugged = scratch.path("nas/unplugged")

        // Unplugged after the first file.
        let report = await MirrorRunner.run(plan, settle: 0, copier: copier, shouldPause: {
            if asked.next() == 2 { try? FileManager.default.moveItem(at: nas, to: unplugged) }
            return false
        })

        #expect(report.copied == 1)
        #expect(report.failures.count == 2)
        #expect(report.failures.allSatisfy { $0.message == MirrorError.destinationUnavailable(mirror.destination).localizedDescription })
        #expect(!exists(nas))
        #expect(try Fixture.names(in: unplugged.appending(path: "2026/09/28")).count == 1)
    }

    @Test func refusesFoldersInsideOneAnother() async throws {
        let scratch = try Scratch()
        let ssd = try scratch.folder("ssd")
        let inside = try scratch.folder("ssd/backup")
        try Fixture.bytes(100, at: ssd.appending(path: "2026/DSCF0001.RAF"))
        let ssdPath = ssd.path(percentEncoded: false)
        let insidePath = inside.path(percentEncoded: false)

        for (source, destination) in [(ssdPath, insidePath), (insidePath, ssdPath), (ssdPath, ssdPath)] {
            await #expect(throws: MirrorError.overlapping) {
                try await MirrorRunner.plan(.photoArchive(source: source, destination: destination))
            }
        }
        // `/var/…` and `/private/var/…` are one place.
        if ssdPath.hasPrefix("/var/") {
            await #expect(throws: MirrorError.overlapping) {
                try await MirrorRunner.plan(.photoArchive(source: ssdPath, destination: "/private" + insidePath))
            }
        }
        #expect(try Fixture.names(in: inside).isEmpty)
        // Next to each other is fine.
        let beside = try scratch.folder("ssd-backup")
        _ = try await MirrorRunner.plan(.photoArchive(source: ssdPath, destination: beside.path(percentEncoded: false)))
    }

    // MARK: Stopping

    @Test func stopsWhenAskedToPause() async throws {
        let scratch = try Scratch()
        let ssd = try scratch.folder("ssd")
        let nas = try scratch.folder("nas")
        for index in 1...3 {
            try Fixture.bytes(10_000, at: ssd.appending(path: "2026/DSCF000\(index).RAF"), seed: UInt8(index))
        }
        let plan = try await MirrorRunner.plan(
            .photoArchive(source: ssd.path(percentEncoded: false), destination: nas.path(percentEncoded: false))
        )
        let asked = Calls()

        // Lightroom opens after the first file.
        let report = await MirrorRunner.run(plan, settle: 0, copier: copier, shouldPause: { asked.next() > 1 })

        #expect(report.paused)
        #expect(!report.cancelled)
        #expect(report.copied == 1)
        #expect(report.failures.isEmpty)
        #expect(try Fixture.names(in: nas.appending(path: "2026")).count == 1)
    }

    @Test func stopsWhenCancelledAndLeavesNothingHalfDone() async throws {
        let scratch = try Scratch()
        let ssd = try scratch.folder("ssd")
        let nas = try scratch.folder("nas")
        for index in 1...3 {
            try Fixture.bytes(300_000, at: ssd.appending(path: "2026/DSCF000\(index).RAF"), seed: UInt8(index))
        }
        let plan = try await MirrorRunner.plan(
            .photoArchive(source: ssd.path(percentEncoded: false), destination: nas.path(percentEncoded: false))
        )
        let asked = Calls()
        let copier = copier

        // Cancelled as the second file starts: its copy stops, and nothing after it runs.
        let report = await Task {
            await MirrorRunner.run(plan, settle: 0, copier: copier, shouldPause: {
                if asked.next() == 2 { withUnsafeCurrentTask { $0?.cancel() } }
                return false
            })
        }.value

        #expect(report.cancelled)
        #expect(report.copied == 1)
        #expect(report.failures.isEmpty)
        #expect(try Fixture.names(in: nas.appending(path: "2026")).count == 1)
    }

    @Test func aCancelledCompareThrows() async throws {
        let scratch = try Scratch()
        let ssd = try scratch.folder("ssd")
        let nas = try scratch.folder("nas")
        try Fixture.bytes(100, at: ssd.appending(path: "2026/DSCF0001.RAF"))
        let mirror = Mirror.photoArchive(source: ssd.path(percentEncoded: false), destination: nas.path(percentEncoded: false))

        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await MirrorRunner.plan(mirror)
        }

        await #expect(throws: CancellationError.self) { try await task.value }
    }
}

/// Every compare and run is remembered: what the Backup view shows, and what the health
/// check reads.
struct MirrorHistoryTests {
    func date(_ iso: String) throws -> Date { try Fixture.date(iso) }

    @Test func aRunIsSavedThenUpdated() throws {
        let store = try LibraryStore()
        var run = MirrorRun(mirrorId: "photos", mirrorName: "Photos", startedAt: try date("2026-09-30T10:00:00Z"), outcome: .running)

        run = try store.save(run)
        let id = try #require(run.id)
        run.outcome = .ok
        run.finishedAt = try date("2026-09-30T10:04:00Z")
        run.copied = 12
        try store.save(run)

        let runs = try store.mirrorRuns()
        #expect(runs.count == 1)
        #expect(runs.first?.id == id)
        #expect(runs.first?.outcome == .ok)
        #expect(runs.first?.copied == 12)
    }

    @Test func historiesHaveTheLatestRunAndTheLastSuccess() throws {
        let store = try LibraryStore()
        try store.save(MirrorRun(
            mirrorId: "photos", mirrorName: "Photos", startedAt: try date("2026-09-29T10:00:00Z"),
            finishedAt: try date("2026-09-29T10:04:00Z"), outcome: .ok, copied: 40
        ))
        try store.save(MirrorRun(
            mirrorId: "photos", mirrorName: "Photos", startedAt: try date("2026-09-30T10:00:00Z"),
            finishedAt: try date("2026-09-30T10:01:00Z"), outcome: .failed, failures: 3
        ))
        // A check copies nothing, so it isn't a success.
        try store.save(MirrorRun(
            mirrorId: "catalog", mirrorName: "Lightroom Catalog", startedAt: try date("2026-09-30T11:00:00Z"),
            finishedAt: try date("2026-09-30T11:00:30Z"), outcome: .checked
        ))

        let succeeded = try date("2026-09-29T10:04:00Z")

        let histories = try store.mirrorHistories()

        #expect(histories["photos"]?.latest?.outcome == .failed)
        #expect(histories["photos"]?.lastSuccess == succeeded)
        #expect(histories["catalog"]?.latest?.outcome == .checked)
        #expect(histories["catalog"]?.lastSuccess == nil)
        #expect(histories["year-folders"] == nil)
    }

    @Test func runsTheAppStoppedInAreClosed() throws {
        let store = try LibraryStore()
        try store.save(MirrorRun(mirrorId: "photos", mirrorName: "Photos", startedAt: try date("2026-09-30T10:00:00Z"), outcome: .running))
        try store.save(MirrorRun(
            mirrorId: "catalog", mirrorName: "Lightroom Catalog", startedAt: try date("2026-09-30T09:00:00Z"),
            finishedAt: try date("2026-09-30T09:01:00Z"), outcome: .ok
        ))
        let now = try date("2026-09-30T12:00:00Z")

        try store.closeUnfinishedMirrorRuns(at: now)

        let runs = try store.mirrorRuns()
        #expect(runs.first { $0.mirrorId == "photos" }?.outcome == .cancelled)
        #expect(runs.first { $0.mirrorId == "photos" }?.finishedAt == now)
        #expect(runs.first { $0.mirrorId == "catalog" }?.outcome == .ok)
        #expect(!runs.contains { $0.outcome == .running })
    }
}

/// Counts calls from a `@Sendable` closure.
final class Calls: Sendable {
    private let count = Mutex(0)

    /// Counts this call, and says how many there have been, this one included.
    func next() -> Int {
        count.withLock { count in
            count += 1
            return count
        }
    }
}
