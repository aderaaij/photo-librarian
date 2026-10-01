import CryptoKit
import Foundation
import Testing
@testable import PhotoLibrarianCore

/// The fingerprints the library index stores and compares, pinned: the formats, since a
/// value stored today has to mean the same thing in years, and what a quick match may
/// claim. "Different" is certain; "the same" is only probable.
struct ContentHashTests {
    /// The quick digest built from its definition, not from the code under test: SHA-256
    /// of the size as eight bytes, lowest first, then the first and the last
    /// `min(edge, size)` bytes.
    func expectedQuick(_ data: Data, edge: Int) -> String {
        let size = UInt64(data.count)
        var bytes = Data((0..<8).map { UInt8(truncatingIfNeeded: size >> (8 * $0)) })
        bytes.append(data.prefix(edge))
        bytes.append(data.suffix(edge))
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    func file(_ data: Data, at url: URL) throws -> URL {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }

    /// `importedFile.sha256` is the digest the copier gives, from a card or streamed from
    /// Photos. The index has to find those same files by the same hash.
    @Test func theIndexsHashIsTheCopiersHash() async throws {
        let scratch = try Scratch()
        var copier = VerifiedCopier()
        copier.chunkSize = 64 * 1024
        let raw = try Fixture.bytes(300_000, at: scratch.path("card/DSCF0001.RAF"))
        let jpeg = try Fixture.bytes(20_000, at: scratch.path("card/DSCF0001.JPG"), seed: 3)
        let copiedRaw = scratch.path("ssd/2026/09/28/DSCF0001.RAF")
        let copiedJPEG = scratch.path("ssd/2026/09/28/DSCF0001.JPG")

        let rawResult = try await copier.copy(raw, to: [copiedRaw])
        let jpegResult = try await copier.copy(jpeg, to: [copiedJPEG])

        #expect(try ContentHash.sha256(of: copiedRaw) == rawResult.digest)
        #expect(try ContentHash.sha256(of: copiedRaw, chunkSize: 4_096) == rawResult.digest)
        #expect(try VerifiedCopier.sha256(of: copiedRaw) == rawResult.digest)
        // A file small enough to be read whole gets the same hash from a quick read.
        #expect(try ContentHash.quick(of: copiedJPEG).full == jpegResult.digest)

        // Streamed from Photos.
        let heic = try Fixture.bytes(95_000, at: scratch.path("phone/IMG_0001.HEIC"), seed: 5)
        let root = try scratch.folder("ssd")
        let incoming = try VerifiedCopier.Incoming(name: "IMG_0001.HEIC", staging: root, chunkSize: 16_384)
        defer { incoming.discard() }
        try incoming.write(Data(contentsOf: heic))
        let (digest, _) = try incoming.finish()
        let placed = root.appending(path: "2025/08/04/IMG_0001.HEIC")
        _ = try incoming.place(at: placed)
        #expect(try ContentHash.sha256(of: placed) == digest)
    }

    /// Plain SHA-256 in lower-case hex, as `importedFile.sha256` has always held it.
    @Test func theFullHashIsPlainSHA256() throws {
        let scratch = try Scratch()

        #expect(try ContentHash.sha256(of: file(Data("abc".utf8), at: scratch.path("abc.txt")))
            == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(try ContentHash.sha256(of: file(Data(), at: scratch.path("empty.txt")))
            == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    }

    /// Stored quick digests are only worth anything while the format stays put. Each value
    /// is built from the definition and written out as well, so a change to either the
    /// code or the definition fails here.
    @Test func theQuickDigestIsPinned() throws {
        let scratch = try Scratch()
        // Read whole: its ends are the whole file, twice.
        let small = Data("Photo Librarian".utf8)
        // Ends of 16 bytes: 0...15 and 84...99.
        let ends = Data((0..<100).map { UInt8($0) })
        // The default edge, 64 KiB, is part of the format too.
        let large = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })

        let smallRead = try ContentHash.quick(of: file(small, at: scratch.path("small.txt")))
        let endsRead = try ContentHash.quick(of: file(ends, at: scratch.path("ends.bin")), edge: 16)
        let largeRead = try ContentHash.quick(of: file(large, at: scratch.path("large.bin")))

        #expect(smallRead.quick == expectedQuick(small, edge: 64 * 1024))
        #expect(smallRead.quick == "c2c0bb48660e298141f08fa9543a980f44b492a799b7e75395e4613b6a5c580e")
        #expect(smallRead.full == "5a36a3d4e04673f49adcd63922d3d5a098e48dae79709c44e4c7b00de8b029a4")
        #expect(endsRead.quick == expectedQuick(ends, edge: 16))
        #expect(endsRead.quick == "fa59d1135a8b299bee477a5e9ab5a2d1801bf80379165f8e36aa06d6dc257ce4")
        #expect(endsRead.full == nil)
        #expect(largeRead.quick == expectedQuick(large, edge: 64 * 1024))
        #expect(largeRead.quick == "0380b2aa8688f6914fe14c854b25a82175708fd91a37f577b43ab5feb001a321")
        #expect(largeRead.full == nil)
    }

    /// Bit rot, or a copy torn in the middle, keeps the size and both ends. The quick
    /// digest can't see it: only reading the whole file can.
    @Test func aQuickMatchIsOnlyProbablyTheSame() throws {
        let scratch = try Scratch()
        let original = try Fixture.bytes(300_000, at: scratch.path("ssd/DSCF0001.RAF"))
        let rotten = try Fixture.bytes(300_000, at: scratch.path("nas/DSCF0001.RAF"))
        try Fixture.damage(rotten, at: 150_000)

        let a = try ContentHash.quick(of: original)
        let b = try ContentHash.quick(of: rotten)

        #expect(a.quick == b.quick)
        #expect(a.full == nil && b.full == nil)
        #expect(try ContentHash.sha256(of: original) != ContentHash.sha256(of: rotten))
    }

    @Test func aDifferentSizeIsADifferentQuickDigest() throws {
        let scratch = try Scratch()
        // The same ends, byte for byte: only the size tells them apart.
        let a = try file(Data(repeating: 0, count: 300_000), at: scratch.path("a.bin"))
        let b = try file(Data(repeating: 0, count: 300_001), at: scratch.path("b.bin"))

        #expect(try ContentHash.quick(of: a).quick != ContentHash.quick(of: b).quick)
    }

    /// Up to twice the edge, reading the ends means reading the file, so it's read whole
    /// once and gets its full hash as well. The quick digest is defined the same way at
    /// every size: its ends just overlap.
    @Test func aSmallFileIsReadWholeAndGetsItsFullHash() throws {
        let scratch = try Scratch()
        let edge = 1_024
        for size in [0, 1, 700, edge, edge + 1, 2 * edge, 2 * edge + 1, 5 * edge] {
            let url = try Fixture.bytes(size, at: scratch.path("\(size).bin"))
            let read = try ContentHash.quick(of: url, edge: edge)

            #expect(try read.quick == expectedQuick(Data(contentsOf: url), edge: edge), "\(size) bytes")
            if size <= 2 * edge {
                #expect(try read.full == ContentHash.sha256(of: url), "\(size) bytes")
            } else {
                #expect(read.full == nil, "\(size) bytes")
            }
        }

        let empty = try ContentHash.quick(of: file(Data(), at: scratch.path("empty.bin")))
        #expect(empty.quick == "af5570f5a1810b7af78caf4bc70a660f0df51e42baf91d4de5b2328de0e83dfc")
        #expect(empty.full == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    }

    /// An export still being saved, read halfway, would give a fingerprint of a file that
    /// never existed. Dates here are whole seconds, so a date put back is exactly the one
    /// that was there.
    @Test func aFileThatChangesWhileItsReadIsntFingerprinted() throws {
        let scratch = try Scratch()
        let saved = try Fixture.date("2026-09-28T18:00:00Z")
        let edge = 1_024
        func putBack(_ url: URL) throws {
            try FileManager.default.setAttributes([.modificationDate: saved], ofItemAtPath: url.path(percentEncoded: false))
        }

        // Written between the two ends.
        let written = try Fixture.bytes(10_000, at: scratch.path("a/Export.tif"), modified: saved)
        #expect(throws: ContentHashError.changedWhileRead(written)) {
            try ContentHash.quick(of: written, edge: edge) { try Fixture.damage(written, at: 5_000) }
        }

        // Grown, with its date put back: the size alone gives it away.
        let grown = try Fixture.bytes(10_000, at: scratch.path("b/Export.tif"), modified: saved)
        #expect(throws: ContentHashError.changedWhileRead(grown)) {
            try ContentHash.quick(of: grown, edge: edge) {
                let handle = try FileHandle(forWritingTo: grown)
                try handle.seekToEnd()
                try handle.write(contentsOf: Data([1]))
                try handle.close()
                try putBack(grown)
            }
        }

        // Cut short before its last end is read.
        let cut = try Fixture.bytes(10_000, at: scratch.path("c/Export.tif"), modified: saved)
        #expect(throws: ContentHashError.changedWhileRead(cut)) {
            try ContentHash.quick(of: cut, edge: edge) {
                let handle = try FileHandle(forWritingTo: cut)
                try handle.truncate(atOffset: 5_000)
                try handle.close()
                try putBack(cut)
            }
        }

        // Small enough to be read whole, and written just after.
        let small = try Fixture.bytes(1_500, at: scratch.path("d/Export.tif"), modified: saved)
        #expect(throws: ContentHashError.changedWhileRead(small)) {
            try ContentHash.quick(of: small, edge: edge) { try Fixture.damage(small, at: 700) }
        }

        // Left alone, the same read fingerprints it.
        let still = try Fixture.bytes(10_000, at: scratch.path("e/Export.tif"), modified: saved)
        #expect(try ContentHash.quick(of: still, edge: edge).quick == expectedQuick(Data(contentsOf: still), edge: edge))
    }

    @Test func readingLeavesTheFileAlone() throws {
        let scratch = try Scratch()
        let taken = try Fixture.date("2026-09-25T18:04:00Z")
        let large = try Fixture.bytes(300_000, at: scratch.path("card/DSCF7121.RAF"), modified: taken)
        let small = try Fixture.bytes(2_000, at: scratch.path("card/DSCF7121.JPG"), modified: taken)
        let before = try [large, small].map { try Data(contentsOf: $0) }

        for url in [large, small] {
            _ = try ContentHash.quick(of: url)
            _ = try ContentHash.quick(of: url, edge: 1_024)
            _ = try ContentHash.sha256(of: url)
        }

        #expect(try [large, small].map { try Data(contentsOf: $0) } == before)
        for (url, size) in [(large, 300_000), (small, 2_000)] {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))
            #expect((attributes[.size] as? NSNumber)?.intValue == size)
            #expect(attributes[.modificationDate] as? Date == taken)
        }
        #expect(try Fixture.names(in: scratch.path("card")) == ["DSCF7121.RAF", "DSCF7121.JPG"])
    }
}

extension Fixture {
    /// Flips one byte in place, the way bit rot or a torn copy would change a file: same
    /// size, same ends. Writing gives it a new modification date; put the old one back to
    /// leave nothing but the bytes to tell.
    static func damage(_ url: URL, at offset: UInt64) throws {
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: offset)
        let byte = try handle.read(upToCount: 1)?.first ?? 0
        try handle.seek(toOffset: offset)
        try handle.write(contentsOf: Data([~byte]))
    }
}
