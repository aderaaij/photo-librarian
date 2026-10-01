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
        try Fixture.bytes(10, at: folder.appending(path: ".IMG_0001.HEIC.3f2a9c1e.photolibrarian-partial"))
        try Fixture.bytes(10, at: folder.appending(path: "DSCF0001.RAF"))
        try Fixture.bytes(10, at: folder.appending(path: ".DS_Store"))

        VerifiedCopier.removeStalePartials(in: folder, untouchedFor: 0)

        #expect(try Fixture.names(in: folder) == ["DSCF0001.RAF", ".DS_Store"])
    }

    /// Another copy may be writing into the same folder right now: its temporary file is
    /// fresh, and stays — even a finished one whose old modification date has just been
    /// put back. One nothing has touched for a while is a leftover.
    @Test func leavesACopyInProgressAlone() async throws {
        let scratch = try Scratch()
        let folder = try scratch.folder("nas")
        let old = folder.appending(path: VerifiedCopier.temporaryName(for: "IMG_0002.HEIC", tag: VerifiedCopier.newTag()))
        try Fixture.bytes(10, at: old)
        try await Task.sleep(for: .milliseconds(1500))
        let fresh = folder.appending(path: VerifiedCopier.temporaryName(for: "IMG_0001.HEIC", tag: VerifiedCopier.newTag()))
        try Fixture.bytes(10, at: fresh, modified: Date.now.addingTimeInterval(-2 * 3600))

        VerifiedCopier.removeStalePartials(in: folder, untouchedFor: 1)

        #expect(try Fixture.names(in: folder) == [fresh.lastPathComponent])
    }

    @Test func everyTemporaryNameItWritesIsALeftoverItCanRemove() throws {
        let scratch = try Scratch()
        let folder = try scratch.folder("nas")
        try Fixture.bytes(10, at: folder.appending(path: VerifiedCopier.temporaryName(for: "DSCF0001.RAF", tag: VerifiedCopier.newTag())))
        try Fixture.bytes(10, at: folder.appending(path: VerifiedCopier.temporaryName(for: "Catalog.lrcat", tag: VerifiedCopier.newTag())))
        try Fixture.bytes(10, at: folder.appending(path: "Catalog.lrcat"))

        VerifiedCopier.removeStalePartials(in: folder, untouchedFor: 0)

        #expect(try Fixture.names(in: folder) == ["Catalog.lrcat"])
    }

    @Test func copiesOfOneFileIntoOneFolderAtOnceDontTruncateEachOther() async throws {
        let scratch = try Scratch()
        // Big enough, in small chunks, that the copies overlap.
        let source = try Fixture.bytes(4_000_000, at: scratch.path("ssd/2026/09/28/DSCF0001.RAF"))
        let target = scratch.path("nas/2026/09/28/DSCF0001.RAF")
        let copier = copier

        // An import's backup and a mirror, say.
        let outcomes = await withTaskGroup(of: CopyOutcome?.self) { group in
            for _ in 0..<4 {
                group.addTask { try? await copier.copy(source, to: [target]).outcomes[target] }
            }
            var outcomes: [CopyOutcome?] = []
            for await outcome in group { outcomes.append(outcome) }
            return outcomes
        }

        #expect(outcomes.count { $0 == .copied } == 1)
        #expect(outcomes.count { $0 == .alreadyPresent } == 3)
        #expect(try VerifiedCopier.sha256(of: target) == VerifiedCopier.sha256(of: source))
        #expect(try Fixture.names(in: target.deletingLastPathComponent()) == ["DSCF0001.RAF"])
    }

    // MARK: Replacing, for `.replaceWithNewer` mirrors only

    @Test func replacesAnOlderCopyWithAVerifiedOne() async throws {
        let scratch = try Scratch()
        let edited = try Fixture.date("2026-09-30T09:00:00Z")
        let source = try Fixture.bytes(300_000, at: scratch.path("ssd/Catalog.lrcat"), seed: 2, modified: edited)
        let before = try VerifiedCopier.sha256(of: source)
        let old = try Fixture.bytes(250_000, at: scratch.path("nas/Catalog.lrcat"), seed: 1)

        let result = try await copier.replace(source, at: old)

        #expect(result.outcomes[old] == .copied)
        #expect(result.size == 300_000)
        #expect(result.digest == before)
        #expect(try VerifiedCopier.sha256(of: old) == before)
        #expect(try Fixture.modificationDate(of: old) == edited)
        #expect(try Fixture.names(in: scratch.path("nas")) == ["Catalog.lrcat"])
        // The source is untouched.
        #expect(try VerifiedCopier.sha256(of: source) == before)
        #expect(try Fixture.modificationDate(of: source) == edited)
    }

    @Test func replacingNothingIsACopy() async throws {
        let scratch = try Scratch()
        let source = try Fixture.bytes(100_000, at: scratch.path("ssd/Catalog.lrcat"))
        let target = scratch.path("nas/lightroom_catalogue/Catalog.lrcat")

        let result = try await copier.replace(source, at: target)

        #expect(result.outcomes[target] == .copied)
        #expect(try VerifiedCopier.sha256(of: target) == result.digest)
        #expect(try Fixture.names(in: target.deletingLastPathComponent()) == ["Catalog.lrcat"])
    }

    @Test func aReplaceThatFailsLeavesTheOldCopy() async throws {
        let scratch = try Scratch()
        let source = try Fixture.bytes(100_000, at: scratch.path("ssd/Catalog.lrcat"), seed: 2)
        let old = try Fixture.bytes(100_000, at: scratch.path("nas/Catalog.lrcat"), seed: 1)
        let before = try VerifiedCopier.sha256(of: old)
        let folder = old.deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path(percentEncoded: false))

        await #expect(throws: (any Error).self) {
            try await copier.replace(source, at: old)
        }

        #expect(try VerifiedCopier.sha256(of: old) == before)
        #expect(try Fixture.names(in: folder) == ["Catalog.lrcat"])
    }

    @Test func aSourceThatChangesWhileItsReadIsntPutInPlace() async throws {
        let scratch = try Scratch()
        let source = try Fixture.bytes(300_000, at: scratch.path("ssd/Catalog.lrcat"), seed: 2)
        let old = try Fixture.bytes(300_000, at: scratch.path("nas/Catalog.lrcat"), seed: 1)
        let before = try VerifiedCopier.sha256(of: old)
        let edited = try Fixture.date("2026-09-30T09:00:00Z")

        // Lightroom writes the catalog while it's being copied.
        await #expect(throws: CopyError.self) {
            try await copier.replace(source, at: old) { _ in
                try? FileManager.default.setAttributes([.modificationDate: edited], ofItemAtPath: source.path(percentEncoded: false))
            }
        }

        #expect(try VerifiedCopier.sha256(of: old) == before)
        #expect(try Fixture.names(in: scratch.path("nas")) == ["Catalog.lrcat"])
    }

    // MARK: Streamed copies, as from the Photos library

    /// Feeds `data` to a copy in pieces, the way PhotoKit hands them over.
    func stream(_ data: Data, into incoming: VerifiedCopier.Incoming) throws {
        var offset = 0
        while offset < data.count {
            let end = min(offset + 10_000, data.count)
            try incoming.write(data[offset..<end])
            offset = end
        }
    }

    @Test func aStreamedCopyOnlyAppearsOnceItsVerifiedAndInPlace() throws {
        let scratch = try Scratch()
        let root = try scratch.folder("ssd")
        let data = try Data(contentsOf: Fixture.bytes(95_000, at: scratch.path("source/IMG_0001.HEIC")))
        let taken = try Fixture.date("2025-08-04T20:30:00Z")
        let final = root.appending(path: "2025/08/04/IMG_0001.HEIC")

        let incoming = try VerifiedCopier.Incoming(name: "IMG_0001.HEIC", staging: root, chunkSize: 16_384)
        defer { incoming.discard() }
        try stream(data, into: incoming)
        // Until it's placed there's only a hidden temporary file, never one that looks done.
        #expect(try Fixture.names(in: root).allSatisfy { VerifiedCopier.isTemporary($0) })
        let (digest, size) = try incoming.finish()
        let outcome = try incoming.place(at: final, dates: [.modificationDate: taken])

        #expect(outcome == .copied)
        #expect(size == 95_000)
        #expect(try VerifiedCopier.sha256(of: final) == digest)
        #expect(try Fixture.modificationDate(of: final) == taken)
        #expect(try Fixture.names(in: root) == ["2025"])
    }

    @Test func aStreamThatStopsLeavesNothingBehind() throws {
        let scratch = try Scratch()
        let root = try scratch.folder("ssd")
        let incoming = try VerifiedCopier.Incoming(name: "IMG_0001.HEIC", staging: root)
        try incoming.write(Data(repeating: 7, count: 5_000))

        incoming.discard()

        #expect(try Fixture.names(in: root).isEmpty)
    }

    @Test func aStreamedCopyNeverOverwritesADifferentFile() throws {
        let scratch = try Scratch()
        let root = try scratch.folder("ssd")
        let existing = try Fixture.bytes(20_000, at: root.appending(path: "2025/08/04/IMG_0001.HEIC"), seed: 2)
        let before = try VerifiedCopier.sha256(of: existing)

        let incoming = try VerifiedCopier.Incoming(name: "IMG_0001.HEIC", staging: root)
        try incoming.write(Data(repeating: 1, count: 20_000))
        #expect(throws: CopyError.self) { try incoming.place(at: existing) }
        incoming.discard()

        #expect(try VerifiedCopier.sha256(of: existing) == before)
        #expect(try Fixture.names(in: root) == ["2025"])
        #expect(try Fixture.names(in: existing.deletingLastPathComponent()) == ["IMG_0001.HEIC"])
    }

    @Test func aStreamedCopyAcceptsAnIdenticalFileWithoutTouchingIt() throws {
        let scratch = try Scratch()
        let root = try scratch.folder("ssd")
        let existing = try Fixture.bytes(20_000, at: root.appending(path: "2025/08/04/IMG_0001.HEIC"))
        let old = try Fixture.date("2020-01-01T00:00:00Z")
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: existing.path(percentEncoded: false))

        let incoming = try VerifiedCopier.Incoming(name: "IMG_0001.HEIC", staging: root)
        try stream(try Data(contentsOf: existing), into: incoming)
        let outcome = try incoming.place(at: existing, dates: [.modificationDate: Date.now])
        incoming.discard()

        #expect(outcome == .alreadyPresent)
        #expect(try Fixture.modificationDate(of: existing) == old)
        #expect(try Fixture.names(in: root) == ["2025"])
    }
}
