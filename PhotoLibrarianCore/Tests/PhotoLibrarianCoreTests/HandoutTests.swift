import Foundation
import Testing
@testable import PhotoLibrarianCore

/// A photo dragged or copied out of the app: which file, from which drive, and that it's always
/// a copy, never over anything, and never into the archive.
struct HandoutTests {
    /// An import folder and its backup, with a pair and a lone RAW on both, scanned.
    private struct Archive {
        let scratch: Scratch
        let ssd: URL
        let nas: URL
        let index: LibraryIndex
        let day = "2026/09/25"

        init() async throws {
            scratch = try Scratch()
            ssd = try scratch.folder("ssd/pictures")
            nas = try scratch.folder("nas/lightroom")
            index = try LibraryIndex()
            for root in [ssd, nas] {
                let folder = root.appending(path: day)
                try Fixture.bytes(5000, at: folder.appending(path: "DSCF0001.RAF"), seed: 1, modified: try Fixture.date("2026-09-25T12:00:00Z"))
                try Fixture.bytes(3000, at: folder.appending(path: "DSCF0001.JPG"), seed: 2, modified: try Fixture.date("2026-09-25T12:00:00Z"))
                try Fixture.bytes(4000, at: folder.appending(path: "DSCF0002.RAF"), seed: 3, modified: try Fixture.date("2026-09-25T12:00:01Z"))
            }
            _ = await LibraryScanner(index: index).scan([ssd, nas])
        }

        var both: Set<String> { [ssd.folderKey, nas.folderKey] }

        func item(_ name: String, stacked: Bool = true) throws -> [PhotoLibrarianCore.LibraryItem] {
            let roots = [LibraryRoot(path: ssd.folderKey, name: "SSD"), LibraryRoot(path: nas.folderKey, name: "NAS")]
            let rows = try index.catalogRows(under: roots.map(\.path))
            return LibraryCatalog(rows: rows, roots: roots, stacked: stacked).items.filter { $0.name == name }
        }
    }

    private func path(_ file: CardFile) -> String { file.url.path(percentEncoded: false) }

    // MARK: Which file

    @Test func aPairHandsOverItsJPEGAndALoneRAWItself() async throws {
        let archive = try await Archive()
        let pair = try #require(try archive.item("DSCF0001").first)
        let raw = try #require(try archive.item("DSCF0002").first)
        #expect(pair.types.count == 2)
        #expect(try pair.handout(online: archive.both).name == "DSCF0001.JPG")
        #expect(try raw.handout(online: archive.both).name == "DSCF0002.RAF")
        #expect(try raw.handout(online: archive.both).kind == .raw)
        // Unstacked, each tile is its own file.
        let unstacked = try archive.item("DSCF0001", stacked: false)
        #expect(Set(try unstacked.map { try $0.handout(online: archive.both).name }) == ["DSCF0001.RAF", "DSCF0001.JPG"])
    }

    /// The same for a folder's tiles, in Locations.
    @Test func aFoldersTilesChooseTheSameWay() async throws {
        let archive = try await Archive()
        let contents = try await FolderContents.read(archive.ssd.appending(path: archive.day))
        #expect(contents.items.map { Handout($0).name } == ["DSCF0001.JPG", "DSCF0002.RAF"])
        #expect(Set(contents.items[0].unstacked.map { Handout($0).name }) == ["DSCF0001.RAF", "DSCF0001.JPG"])
    }

    @Test func aDiskComesBeforeAShare() async throws {
        let archive = try await Archive()
        let handout = try #require(try archive.item("DSCF0002").first).handout(online: archive.both)
        func order(networkIs root: URL?) -> [String] {
            handout.nearestFirst { url in root.map { url.folderKey.hasPrefix($0.folderKey) } ?? false }.map(path)
        }
        let ssd = "\(archive.ssd.folderKey)/\(archive.day)/DSCF0002.RAF", nas = "\(archive.nas.folderKey)/\(archive.day)/DSCF0002.RAF"
        #expect(order(networkIs: archive.nas) == [ssd, nas])
        // An import folder on a share, and its backup on a disk here.
        #expect(order(networkIs: archive.ssd) == [nas, ssd])
        // Two disks: as the library has them, the import folder's first.
        #expect(order(networkIs: nil) == [ssd, nas])
    }

    @Test func onlyADriveThatsThereIsReadFrom() async throws {
        let archive = try await Archive()
        let item = try #require(try archive.item("DSCF0002").first)
        let handout = try item.handout(online: [archive.nas.folderKey])
        #expect(handout.copies.map(path).allSatisfy { $0.hasPrefix(archive.nas.folderKey) })
        #expect(throws: HandoutError.away(name: "DSCF0002", drives: ["This Mac"])) { try item.handout(online: []) }
    }

    /// A pair whose JPEG is only on a drive that's away gives the file that's there.
    @Test func aPairWithItsJPEGAwayHandsOverItsRAW() async throws {
        let archive = try await Archive()
        try FileManager.default.removeItem(at: archive.ssd.appending(path: "\(archive.day)/DSCF0001.JPG"))
        _ = await LibraryScanner(index: archive.index).scan([archive.ssd, archive.nas])
        let pair = try #require(try archive.item("DSCF0001").first)
        #expect(try pair.handout(online: [archive.ssd.folderKey]).name == "DSCF0001.RAF")
        #expect(try pair.handout(online: archive.both).name == "DSCF0001.JPG")
    }

    // MARK: The copy

    /// An original in the archive, and a folder outside it to drop into.
    private func original(_ scratch: Scratch, name: String = "DSCF0001.JPG") throws -> (url: URL, handout: Handout, desktop: URL) {
        let url = try Fixture.bytes(
            100_000, at: scratch.path("pictures/2026/09/25/\(name)"), modified: try Fixture.date("2026-09-25T12:00:00Z")
        )
        let file = CardFile(url: url, kind: .image, size: 100_000, modificationDate: try Fixture.date("2026-09-25T12:00:00Z"))
        return (url, Handout(FolderItem(id: name, name: name, files: [file])), try scratch.folder("Desktop"))
    }

    private func attributes(_ url: URL) throws -> [FileAttributeKey: Any] {
        try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))
    }

    @Test func theCopyIsWholeAndTheOriginalUntouched() async throws {
        let scratch = try Scratch()
        let (url, handout, desktop) = try original(scratch)
        let bytes = try Data(contentsOf: url)
        let before = try attributes(url)

        let written = try await handout.write(to: desktop.appending(path: handout.name), refusing: ArchiveRoots([scratch.path("pictures").folderKey]))
        let temporary = handout.temporaryCopy(in: try scratch.folder("tmp"))
        try await temporary.finished()

        for copy in [written, temporary.url] {
            #expect(try Data(contentsOf: copy) == bytes)
            #expect(copy.lastPathComponent == "DSCF0001.JPG")
            #expect(try attributes(copy)[.modificationDate] as? Date == before[.modificationDate] as? Date)
            #expect(try attributes(copy)[.creationDate] as? Date == before[.creationDate] as? Date)
            // A file of its own, not another name for the original.
            #expect(try attributes(copy)[.systemFileNumber] as? Int != before[.systemFileNumber] as? Int)
        }
        let after = try attributes(url)
        #expect(try Data(contentsOf: url) == bytes)
        for key in [FileAttributeKey.modificationDate, .creationDate] { #expect(after[key] as? Date == before[key] as? Date) }
        #expect(after[.systemFileNumber] as? Int == before[.systemFileNumber] as? Int)
        #expect(try Fixture.names(in: url.deletingLastPathComponent()) == ["DSCF0001.JPG"])
        #expect(try Fixture.names(in: desktop) == ["DSCF0001.JPG"])
    }

    @Test func aTakenNameGetsTheNextFreeOne() async throws {
        let scratch = try Scratch()
        let (_, handout, desktop) = try original(scratch)
        let taken = try Fixture.bytes(10, at: desktop.appending(path: "DSCF0001.JPG"), seed: 9)
        // A link that leads nowhere has its name all the same.
        try FileManager.default.createSymbolicLink(at: desktop.appending(path: "DSCF0001 2.JPG"), withDestinationURL: scratch.path("nowhere"))

        let first = try await handout.write(to: taken, refusing: ArchiveRoots([]))
        let second = try await handout.write(to: taken, refusing: ArchiveRoots([]))

        #expect(first.lastPathComponent == "DSCF0001 3.JPG")
        #expect(second.lastPathComponent == "DSCF0001 4.JPG")
        #expect(try Data(contentsOf: taken).count == 10)
        #expect(Handout.freeName(for: desktop.appending(path: "README")).lastPathComponent == "README")
    }

    /// Several drops of one photo at once each get a name of their own.
    @Test func dropsAtTheSameMomentNeverMeet() async throws {
        let scratch = try Scratch()
        let (_, handout, desktop) = try original(scratch)
        let target = desktop.appending(path: handout.name)
        let written = try await withThrowingTaskGroup(of: URL.self) { group in
            for _ in 0..<6 { group.addTask { try await handout.write(to: target, refusing: ArchiveRoots([])) } }
            return try await group.reduce(into: Set<String>()) { $0.insert($1.lastPathComponent) }
        }
        #expect(written.count == 6)
        #expect(try Fixture.names(in: desktop) == written)
    }

    /// The import folder, its backup, a mirror's two ends, a location, an open source: the same
    /// refusal for each, whichever way the path is spelled.
    @Test(arguments: ["import", "backup", "mirror source", "mirror destination", "location", "source"])
    func nothingIsWrittenIntoTheArchive(_ kind: String) async throws {
        let scratch = try Scratch()
        let (_, handout, _) = try original(scratch)
        let names = ["import", "backup", "mirror source", "mirror destination", "location", "source"]
        let roots = ArchiveRoots(try names.map { try scratch.folder($0).folderKey } + [""])
        let folder = try scratch.folder("\(kind)/2026/09/25")
        let link = scratch.path("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        let shouted = URL(filePath: folder.path(percentEncoded: false).replacingOccurrences(of: "/\(kind)/", with: "/\(kind.uppercased())/"))

        for target in [folder, scratch.path(kind), link, shouted] {
            await #expect {
                try await handout.write(to: target.appending(path: handout.name), refusing: roots)
            } throws: { error in
                guard case HandoutError.archive(_, let root) = error else { return false }
                return root.hasSuffix(kind)
            }
        }
        #expect(try Fixture.names(in: folder).isEmpty)
        // A folder beside a root, with a name that starts the same, isn't in it.
        let beside = try scratch.folder("\(kind)2")
        try await handout.write(to: beside.appending(path: handout.name), refusing: roots)
        #expect(try Fixture.names(in: beside) == ["DSCF0001.JPG"])
    }

    @Test func aFolderThatWentIsNotMadeAgain() async throws {
        let scratch = try Scratch()
        let (_, handout, desktop) = try original(scratch)
        await #expect(throws: CocoaError.self) {
            try await handout.write(to: desktop.appending(path: "gone/DSCF0001.JPG"), refusing: ArchiveRoots([]))
        }
        #expect(try Fixture.names(in: desktop).isEmpty)
    }

    @Test func aPhotoThatWasMovedSaysSo() async throws {
        let scratch = try Scratch()
        let (url, handout, desktop) = try original(scratch)
        try FileManager.default.removeItem(at: url)
        await #expect(throws: HandoutError.missing(name: "DSCF0001.JPG")) {
            try await handout.write(to: desktop.appending(path: handout.name), refusing: ArchiveRoots([]))
        }
        let temporary = handout.temporaryCopy(in: try scratch.folder("tmp"))
        await #expect(throws: HandoutError.missing(name: "DSCF0001.JPG")) { try await temporary.finished() }
        #expect(temporary.state == .failed)
        #expect(!handout.canReuse(temporary))
    }

    /// The nearest copy went since the last scan: the next one's read.
    @Test func anotherCopyIsReadWhenTheNearestIsGone() async throws {
        let archive = try await Archive()
        let handout = try #require(try archive.item("DSCF0002").first).handout(online: archive.both)
        try FileManager.default.removeItem(at: archive.ssd.appending(path: "\(archive.day)/DSCF0002.RAF"))
        let written = try await handout.write(to: try archive.scratch.folder("Desktop").appending(path: handout.name), refusing: ArchiveRoots([]))
        #expect(try Data(contentsOf: written).count == 4000)
    }

    /// The app that was given the temporary copy's path saved over it: what's dropped next is the
    /// original's bytes, not that.
    @Test func aTemporaryCopyThatWasEditedIsntHandedOverAgain() async throws {
        let scratch = try Scratch()
        let (url, handout, desktop) = try original(scratch)
        let temporary = handout.temporaryCopy(in: try scratch.folder("tmp"))
        try await temporary.finished()
        #expect(handout.canReuse(temporary))
        let good = try await handout.write(to: desktop.appending(path: handout.name), refusing: ArchiveRoots([]), prepared: temporary)

        try Data(repeating: 1, count: 100_000).write(to: temporary.url)
        #expect(!handout.canReuse(temporary))
        let after = try await handout.write(to: desktop.appending(path: handout.name), refusing: ArchiveRoots([]), prepared: temporary)

        for copy in [good, after] { #expect(try Data(contentsOf: copy) == Data(contentsOf: url)) }
    }
}
