import Foundation
import Synchronization
import Testing
@testable import PhotoLibrarianCore

/// A drive that goes while it's being copied to. Its folders mustn't be made again where it
/// was, and nothing there may count as its copy: that's the Mac's own disk.
struct DriveLossTests {
    var copier: VerifiedCopier {
        var copier = VerifiedCopier()
        copier.chunkSize = 64 * 1024
        return copier
    }

    /// Where a share is mounted, outside `/Volumes`, with a folder on it.
    func makeShare(in scratch: Scratch, folder: String) throws -> (mountPoint: URL, folder: URL) {
        (scratch.path("Mounts/share"), try scratch.folder("Mounts/share/\(folder)"))
    }

    /// The share drops out: what was on it goes with it.
    func unmount(_ mountPoint: URL) {
        try? FileManager.default.removeItem(at: mountPoint)
        DriveMounts.remember([mountPoint.folderKey])
    }

    func isUnavailable(_ error: any Error) -> Bool {
        if case CopyError.destinationUnavailable = error { true } else { false }
    }

    func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
    }

    @Test func nothingIsCopiedToWhereADriveWas() async throws {
        let scratch = try Scratch()
        let source = try Fixture.bytes(100_000, at: scratch.path("ssd/2026/09/25/DSCF0001.RAF"))
        let share = try makeShare(in: scratch, folder: "backup")
        let target = share.folder.appending(path: "2026/09/25/DSCF0001.RAF")

        unmount(share.mountPoint)

        await #expect(performing: { try await copier.copy(source, to: [target]) }, throws: isUnavailable)
        #expect(!exists(share.mountPoint))
        // The source is as it was, and so is everything beside it.
        #expect(try Fixture.names(in: source.deletingLastPathComponent()) == ["DSCF0001.RAF"])
    }

    /// The share has gone, and a folder is where it was: one a copy made before this was
    /// checked, say, with that copy still in it.
    @Test func aCopyInAFolderLeftWhereADriveWasIsntTheDrives() async throws {
        let scratch = try Scratch()
        let source = try Fixture.bytes(100_000, at: scratch.path("ssd/2026/09/25/DSCF0001.RAF"))
        let other = try Fixture.bytes(100_000, at: scratch.path("ssd/2026/09/25/DSCF0002.RAF"), seed: 9)
        let share = try makeShare(in: scratch, folder: "backup")
        let left = try Fixture.bytes(100_000, at: share.folder.appending(path: "2026/09/25/DSCF0001.RAF"))
        DriveMounts.remember([share.mountPoint.folderKey])

        // Identical, and still not the backup's copy: it's on this Mac's disk.
        await #expect(performing: { try await copier.copy(source, to: [left]) }, throws: isUnavailable)
        let target = left.deletingLastPathComponent().appending(path: "DSCF0002.RAF")
        await #expect(performing: { try await copier.copy(other, to: [target]) }, throws: isUnavailable)
        await #expect(performing: { try await copier.replace(other, at: left) }, throws: isUnavailable)

        #expect(try Fixture.names(in: left.deletingLastPathComponent()) == ["DSCF0001.RAF"])
        #expect(try VerifiedCopier.sha256(of: left) == VerifiedCopier.sha256(of: source))
    }

    @Test func nothingArrivesWhereADriveWas() throws {
        let scratch = try Scratch()
        let share = try makeShare(in: scratch, folder: "pictures")
        let incoming = try VerifiedCopier.Incoming(name: "IMG_0001.HEIC", staging: share.folder)
        defer { incoming.discard() }
        try incoming.write(Data(repeating: 7, count: 10_000))
        DriveMounts.remember([share.mountPoint.folderKey])

        // Not into a day's folder there, and not a second download to wait there.
        let final = share.folder.appending(path: "2026/09/25/IMG_0001.HEIC")
        #expect(performing: { try incoming.place(at: final) }, throws: isUnavailable)
        #expect(performing: { try VerifiedCopier.Incoming(name: "IMG_0002.HEIC", staging: share.folder) }, throws: isUnavailable)

        #expect(!exists(share.folder.appending(path: "2026")))
        #expect(try Fixture.names(in: share.folder) == [incoming.temporary.lastPathComponent])
    }

    @Test func aBackupShareThatGoesMidImportGetsNothingMore() async throws {
        let scratch = try Scratch()
        let fuji = scratch.path("card/DCIM/100_FUJI")
        for number in 1...3 {
            try Fixture.jpeg(
                at: fuji.appending(path: "DSCF000\(number).JPG"), taken: "2026:09:25 10:00:0\(number)", shade: CGFloat(number) / 4
            )
        }
        let primary = Destination(root: try scratch.folder("ssd"))
        let share = try makeShare(in: scratch, folder: "backup")
        let backup = Destination(root: share.folder)
        let store = try LibraryStore()

        let plan = await ImportPlanner.plan(try await CardScanner.scan(scratch.path("card")), primary: primary, backup: backup)
        let isGone = Mutex(false)
        let report = await Importer(store: store).run(plan, primary: primary, backup: backup, sourceName: "FUJI") { progress in
            // Once the first file is backed up.
            guard progress.stage == .backingUp, progress.filesDone == 1 else { return }
            isGone.withLock { isGone in
                if !isGone { unmount(share.mountPoint) }
                isGone = true
            }
        }

        #expect(report.copied == 3)
        #expect(report.backedUp == 1)
        #expect(!exists(share.mountPoint))
        // What didn't get there is still owed, and the card still holds the only second copy.
        #expect(try store.pendingBackupCount() == 2)
        #expect(CardSafety.evaluate(plan, report: report, backupConfigured: true) == .waitingForBackup(2))
    }

    @Test func aMirrorsReplacementIsntMadeWhereItsDriveWas() async throws {
        let scratch = try Scratch()
        let source = try Fixture.bytes(100_000, at: scratch.path("ssd/Lightroom/Catalog.lrcat"))
        let share = try makeShare(in: scratch, folder: "catalogue")

        unmount(share.mountPoint)

        let target = share.folder.appending(path: "Catalog.lrcat")
        await #expect(performing: { try await copier.replace(source, at: target) }, throws: isUnavailable)
        #expect(!exists(share.mountPoint))
    }

    /// A folder that's no drive's is this Mac's own disk: always there, and copied into as ever.
    @Test func aFolderOnTheMacsOwnDiskIsCopiedInto() async throws {
        let scratch = try Scratch()
        let source = try Fixture.bytes(10_000, at: scratch.path("card/DSCF0001.RAF"))
        let target = scratch.path("Pictures/2026/09/25/DSCF0001.RAF")
        #expect(target.driveMountPoint == nil)

        let result = try await copier.copy(source, to: [target])

        #expect(result.outcomes[target] == .copied)
        #expect(throws: Never.self) { try VerifiedCopier.checkDrive(of: target) }
    }
}
