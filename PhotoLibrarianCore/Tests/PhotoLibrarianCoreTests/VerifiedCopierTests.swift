import Foundation
import Testing
@testable import PhotoLibrarianCore

/// The one rule, pinned: originals are never modified, moved, deleted or overwritten, and
/// a copy only exists once it's known to be right.
struct VerifiedCopierTests {
    /// Small chunks, so every test crosses several chunk boundaries.
    var copier: VerifiedCopier {
        var copier = VerifiedCopier()
        copier.chunkSize = 64 * 1024
        return copier
    }

    @Test func copiesVerifiesAndKeepsTheCameraDate() async throws {
        let scratch = try Scratch()
        let taken = try Fixture.date("2024-04-25T09:30:00Z")
        let source = try Fixture.bytes(300_000, at: scratch.path("card/DSCF0001.RAF"), modified: taken)
        let target = scratch.path("ssd/2024/04/25/DSCF0001.RAF")

        let result = try await copier.copy(source, to: [target])

        #expect(result.outcomes[target] == .copied)
        #expect(result.size == 300_000)
        #expect(try VerifiedCopier.sha256(of: source) == result.digest)
        #expect(try VerifiedCopier.sha256(of: target) == result.digest)
        #expect(try Fixture.modificationDate(of: target) == taken)
        // No temporary file left next to it.
        #expect(try Fixture.names(in: target.deletingLastPathComponent()) == ["DSCF0001.RAF"])
    }

    @Test func neverOverwritesADifferentFile() async throws {
        let scratch = try Scratch()
        let source = try Fixture.bytes(10_000, at: scratch.path("card/DSCF0001.RAF"), seed: 1)
        let existing = try Fixture.bytes(10_000, at: scratch.path("ssd/DSCF0001.RAF"), seed: 2)
        let before = try VerifiedCopier.sha256(of: existing)

        await #expect(throws: CopyError.self) {
            try await copier.copy(source, to: [existing])
        }

        #expect(try VerifiedCopier.sha256(of: existing) == before)
        #expect(try Fixture.names(in: scratch.path("ssd")) == ["DSCF0001.RAF"])
    }

    @Test func acceptsAnIdenticalFileWithoutTouchingIt() async throws {
        let scratch = try Scratch()
        let source = try Fixture.bytes(10_000, at: scratch.path("card/DSCF0001.RAF"))
        let existing = try Fixture.bytes(10_000, at: scratch.path("ssd/DSCF0001.RAF"))
        let old = try Fixture.date("2020-01-01T00:00:00Z")
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: existing.path(percentEncoded: false))

        let result = try await copier.copy(source, to: [existing])

        #expect(result.outcomes[existing] == .alreadyPresent)
        #expect(try Fixture.modificationDate(of: existing) == old)
    }

    @Test func leavesTheSourceAlone() async throws {
        let scratch = try Scratch()
        let taken = try Fixture.date("2026-09-25T18:04:00Z")
        let source = try Fixture.bytes(200_000, at: scratch.path("card/DSCF7121.RAF"), modified: taken)
        let before = try VerifiedCopier.sha256(of: source)

        _ = try await copier.copy(source, to: [scratch.path("a/DSCF7121.RAF"), scratch.path("b/DSCF7121.RAF")])

        #expect(try VerifiedCopier.sha256(of: source) == before)
        #expect(try Fixture.modificationDate(of: source) == taken)
        #expect(try Fixture.names(in: scratch.path("card")) == ["DSCF7121.RAF"])
    }

    @Test func refusesASourceThatChanged() async throws {
        let scratch = try Scratch()
        let source = try Fixture.bytes(10_000, at: scratch.path("ssd/DSCF0001.RAF"))
        let target = scratch.path("nas/DSCF0001.RAF")

        await #expect(throws: CopyError.self) {
            try await copier.copy(source, to: [target], expecting: String(repeating: "0", count: 64))
        }

        #expect(!FileManager.default.fileExists(atPath: target.path(percentEncoded: false)))
        #expect(try Fixture.names(in: scratch.path("nas")).isEmpty)
    }

    @Test func cleansUpWhenItCantWrite() async throws {
        let scratch = try Scratch()
        let source = try Fixture.bytes(10_000, at: scratch.path("card/DSCF0001.RAF"))
        let locked = try scratch.folder("locked")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path(percentEncoded: false))

        await #expect(throws: (any Error).self) {
            try await copier.copy(source, to: [locked.appending(path: "DSCF0001.RAF")])
        }

        #expect(try Fixture.names(in: locked).isEmpty)
    }

    @Test func removesOnlyItsOwnLeftovers() throws {
        let scratch = try Scratch()
        let folder = try scratch.folder("ssd")
        try Fixture.bytes(10, at: folder.appending(path: ".DSCF0001.RAF.photolibrarian-partial"))
        try Fixture.bytes(10, at: folder.appending(path: "DSCF0001.RAF"))
        try Fixture.bytes(10, at: folder.appending(path: ".DS_Store"))

        VerifiedCopier.removeStalePartials(in: folder)

        #expect(try Fixture.names(in: folder) == ["DSCF0001.RAF", ".DS_Store"])
    }
}
