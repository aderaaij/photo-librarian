import Foundation
import Testing
@testable import PhotoLibrarianCore

/// Whatever the index remembers, an action on "these files are the same" reads every copy
/// again, whole, first, and goes ahead only on `identical`.
struct ContentCheckTests {
    @Test func identicalCopiesPass() async throws {
        let scratch = try Scratch()
        let taken = try Fixture.date("2026-09-28T18:00:00Z")
        let source = try Fixture.bytes(300_000, at: scratch.path("card/DSCF0001.RAF"), modified: taken)
        let copies = [scratch.path("ssd/2026/09/28/DSCF0001.RAF"), scratch.path("nas/2026/09/28/DSCF0001.RAF")]
        let copied = try await VerifiedCopier().copy(source, to: copies)

        let checks = try await ContentCheck.verify(
            copies + [source], sha256: copied.digest, size: copied.size, chunkSize: 64 * 1024
        )

        #expect(checks.map(\.url) == copies + [source])
        #expect(checks.map(\.verdict) == [.identical, .identical, .identical])
        // However the digest is spelled.
        let upper = try await ContentCheck.verify(copies, sha256: copied.digest.uppercased(), size: copied.size)
        #expect(upper.map(\.verdict) == [.identical, .identical])
    }

    /// The index hashed both copies once. Since then the backup rotted in the middle:
    /// same size, same date, same ends. Nothing short of reading it again can tell.
    @Test func aCheckBeforeAnActionReadsEveryCopyAgain() async throws {
        let scratch = try Scratch()
        let taken = try Fixture.date("2026-09-28T18:00:00Z")
        let ssd = try Fixture.bytes(300_000, at: scratch.path("ssd/DSCF0001.RAF"), modified: taken)
        let nas = try Fixture.bytes(300_000, at: scratch.path("nas/DSCF0001.RAF"), modified: taken)
        let digest = try ContentHash.sha256(of: ssd)
        #expect(try ContentHash.sha256(of: nas) == digest)
        let quick = try ContentHash.quick(of: nas)

        try Fixture.damage(nas, at: 150_000)
        try FileManager.default.setAttributes([.modificationDate: taken], ofItemAtPath: nas.path(percentEncoded: false))
        // What a size-and-date compare, or the quick digest, would still call the same file.
        #expect(try Fixture.modificationDate(of: nas) == taken)
        #expect(try ContentHash.quick(of: nas) == quick)

        let checks = try await ContentCheck.verify([ssd, nas], sha256: digest, size: 300_000, chunkSize: 64 * 1024)

        #expect(checks.map(\.verdict) == [.identical, .differentContent])
    }

    @Test func aMissingCopyFailsTheCheck() async throws {
        let scratch = try Scratch()
        let ssd = try Fixture.bytes(20_000, at: scratch.path("ssd/DSCF0001.RAF"))
        let digest = try ContentHash.sha256(of: ssd)
        let gone = scratch.path("nas/DSCF0001.RAF")
        _ = try scratch.folder("nas")
        // A drive that isn't connected: not even its folder is there.
        let unplugged = scratch.path("passport/2019/DSCF0001.RAF")

        let checks = try await ContentCheck.verify([ssd, gone, unplugged], sha256: digest, size: 20_000)

        #expect(checks.map(\.verdict) == [.identical, .missing, .missing])
    }

    /// A copy that isn't the size is known to differ from its size alone. This one can't be
    /// read at all, so it's the verdict that shows it wasn't.
    @Test func aCopyOfADifferentSizeIsntRead() async throws {
        let scratch = try Scratch()
        let ssd = try Fixture.bytes(20_000, at: scratch.path("ssd/DSCF0001.RAF"))
        let digest = try ContentHash.sha256(of: ssd)
        let torn = try Fixture.bytes(12_000, at: scratch.path("nas/DSCF0001.RAF"))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: torn.path(percentEncoded: false))

        let checks = try await ContentCheck.verify([ssd, torn], sha256: digest, size: 20_000)

        #expect(checks.map(\.verdict) == [.identical, .differentSize(12_000)])
    }

    @Test func anUnreadableCopyFailsTheCheck() async throws {
        let scratch = try Scratch()
        let ssd = try Fixture.bytes(20_000, at: scratch.path("ssd/DSCF0001.RAF"))
        let digest = try ContentHash.sha256(of: ssd)
        let locked = try Fixture.bytes(20_000, at: scratch.path("nas/DSCF0001.RAF"))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path(percentEncoded: false))
        let folder = try scratch.folder("other/DSCF0001.RAF")

        let checks = try await ContentCheck.verify([locked, folder], sha256: digest, size: 20_000)

        guard case .unreadable(let why) = checks.first?.verdict else {
            Issue.record("A copy that can't be read passed as \(String(describing: checks.first?.verdict))")
            return
        }
        #expect(!why.isEmpty)
        #expect(checks.last?.verdict == .unreadable(ContentHashError.notAFile(folder).localizedDescription))
    }

    /// Something writes the copy after part of it was read. What was read still hashes
    /// right, so without looking at the file again, the check would pass a file that's no
    /// longer the one it read.
    @Test func aCopyThatChangesWhileItsReadFailsTheCheck() throws {
        let scratch = try Scratch()
        let taken = try Fixture.date("2026-09-28T18:00:00Z")
        let nas = try Fixture.bytes(300_000, at: scratch.path("nas/DSCF0001.RAF"), modified: taken)
        let digest = try ContentHash.sha256(of: nas)
        var chunks = 0

        let verdict = try ContentCheck.check(nas, sha256: digest, size: 300_000, chunkSize: 64 * 1024) {
            chunks += 1
            if chunks == 2 { try Fixture.damage(nas, at: 1_000) }
        }

        #expect(verdict == .changedWhileRead)
    }

    /// A stopped check has no answer. It throws rather than report anything a caller could
    /// take for one.
    @Test func aCheckThatsStoppedHasNoAnswer() async throws {
        let scratch = try Scratch()
        let ssd = try Fixture.bytes(20_000, at: scratch.path("ssd/DSCF0001.RAF"))
        let digest = try ContentHash.sha256(of: ssd)

        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await ContentCheck.verify([ssd], sha256: digest, size: 20_000)
        }

        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
