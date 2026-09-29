import Foundation
import Testing
@testable import PhotoLibrarianCore

struct FolderWalkTests {
    @Test func walksTheTreeTopToBottomInNameOrder() async throws {
        let scratch = try Scratch()
        try Fixture.jpeg(at: scratch.path("a.JPG"))
        try Fixture.jpeg(at: scratch.path("2/b.JPG"))
        try Fixture.jpeg(at: scratch.path("2/x/c.JPG"))
        try Fixture.jpeg(at: scratch.path("10/d.JPG"))
        _ = try scratch.folder("Film")

        let folders = try await contents(of: FolderWalk(scratch.url))

        #expect(folders.map(\.folder.lastPathComponent) == [scratch.url.lastPathComponent, "2", "x", "10", "Film"])
        #expect(folders.map { $0.items.map(\.name) } == [["a"], ["b"], ["c"], ["d"], []])
    }

    @Test func skipsWhatTheCardScannerSkipsAllTheWayDown() async throws {
        let scratch = try Scratch()
        try Fixture.jpeg(at: scratch.path("2026/09/DSCF0001.JPG"))
        try Fixture.bytes(64, at: scratch.path("2026/09/._DSCF0001.JPG"))
        try Fixture.bytes(64, at: scratch.path("2026/09/.hidden.JPG"))
        try Fixture.jpeg(at: scratch.path("2026/09/@eaDir/DSCF0001.JPG/SYNOPHOTO_THUMB_M.jpg"))
        try Fixture.jpeg(at: scratch.path("2026/#recycle/old.JPG"))
        try Fixture.jpeg(at: scratch.path("2026/.hidden/secret.JPG"))
        try Fixture.jpeg(at: scratch.path("2026/Catalog Previews.lrdata/preview.JPG"))
        try Fixture.bytes(64, at: scratch.path("2026/09/DSCF0001.xmp"))

        let folders = try await contents(of: FolderWalk(scratch.url))

        #expect(folders.map(\.folder.lastPathComponent) == [scratch.url.lastPathComponent, "2026", "09"])
        #expect(folders.flatMap(\.items).map(\.name) == ["DSCF0001"])
        #expect(folders.map(\.otherFileCount).reduce(0, +) == 1)
    }

    @Test func pairsARawWithItsJpegOnlyInTheSameFolder() async throws {
        let scratch = try Scratch()
        try Fixture.jpeg(at: scratch.path("A/DSCF0001.JPG"))
        try Fixture.bytes(4096, at: scratch.path("A/DSCF0001.RAF"))
        try Fixture.bytes(4096, at: scratch.path("B/DSCF0001.RAF"))

        let folders = try await contents(of: FolderWalk(scratch.url))

        let items = folders.flatMap(\.items)
        #expect(items.map(\.formatLabel) == ["RAF + JPG", "RAF"])
        #expect(Set(items.map(\.id)).count == 2)
    }

    @Test func listsAFolderOnlyWhenItsAskedFor() async throws {
        let scratch = try Scratch()
        for name in ["a", "b", "c", "d", "e"] { _ = try scratch.folder("\(name)/deeper") }

        var walk = FolderWalk(scratch.url).makeAsyncIterator()
        _ = try await walk.next()

        #expect(walk.listed == 1)
        #expect(walk.pending.map(\.lastPathComponent) == ["e", "d", "c", "b", "a"])
    }

    @Test func stopsOnceItsTaskIsCancelled() async throws {
        let scratch = try Scratch()
        for index in 0..<40 { _ = try scratch.folder("folder \(index)") }
        let walk = FolderWalk(scratch.url)

        let task = Task {
            var seen = 0
            for try await _ in walk {
                seen += 1
                if seen == 2 { withUnsafeCurrentTask { $0?.cancel() } }
            }
            return seen
        }

        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func goesOnPastAFolderItCantRead() async throws {
        let scratch = try Scratch()
        try Fixture.jpeg(at: scratch.path("a/one.JPG"))
        let locked = try scratch.folder("b")
        try Fixture.jpeg(at: scratch.path("b/hidden-from-us.JPG"))
        try Fixture.jpeg(at: scratch.path("c/three.JPG"))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path(percentEncoded: false))

        var read: [String] = []
        var unreadable: [String] = []
        for try await entry in FolderWalk(scratch.url) {
            switch entry {
            case .folder(let contents): read.append(contents.folder.lastPathComponent)
            case .unreadable(let folder): unreadable.append(folder.lastPathComponent)
            }
        }

        #expect(read == [scratch.url.lastPathComponent, "a", "c"])
        #expect(unreadable == ["b"])
    }

    @Test func throwsWhenTheStartingFolderIsntThere() async throws {
        let scratch = try Scratch()
        let walk = FolderWalk(scratch.path("Unplugged Drive/pictures"))

        await #expect(throws: (any Error).self) { _ = try await contents(of: walk) }
    }

    private func contents(of walk: FolderWalk) async throws -> [FolderContents] {
        var folders: [FolderContents] = []
        for try await entry in walk {
            if case .folder(let contents) = entry { folders.append(contents) }
        }
        return folders
    }
}
