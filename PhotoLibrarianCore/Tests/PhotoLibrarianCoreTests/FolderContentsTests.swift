import Foundation
import Testing
@testable import PhotoLibrarianCore

struct FolderContentsTests {
    @Test func listsOneLevelByNameTheWayTheFinderDoes() async throws {
        let scratch = try Scratch()
        _ = try scratch.folder("10")
        _ = try scratch.folder("2")
        _ = try scratch.folder("Film")
        try Fixture.jpeg(at: scratch.path("IMG_10.JPG"))
        try Fixture.jpeg(at: scratch.path("IMG_2.JPG"))
        try Fixture.bytes(2048, at: scratch.path("clip.mov"))
        try Fixture.jpeg(at: scratch.path("2/deeper.JPG"))    // a level down: not listed

        let contents = try await FolderContents.read(scratch.url)

        #expect(contents.subfolders.map(\.lastPathComponent) == ["2", "10", "Film"])
        #expect(contents.items.map(\.name) == ["clip", "IMG_2", "IMG_10"])
        #expect(contents.items.first?.isVideo == true)
        #expect(!contents.isEmpty)
    }

    @Test func skipsWhatTheCardScannerSkipsAndCountsWhatIsntMedia() async throws {
        let scratch = try Scratch()
        try Fixture.jpeg(at: scratch.path("DSCF0001.JPG"))
        try Fixture.bytes(64, at: scratch.path("._DSCF0001.JPG"))          // exFAT AppleDouble
        try Fixture.bytes(64, at: scratch.path(".hidden.JPG"))             // hidden
        try Fixture.jpeg(at: scratch.path("@eaDir/DSCF0001.JPG/SYNOPHOTO_THUMB_M.jpg"))   // Synology
        try Fixture.bytes(64, at: scratch.path("#recycle/old.JPG"))        // Synology's bin
        try Fixture.bytes(64, at: scratch.path("Viewer.app/Contents/x.JPG"))   // a package
        try Fixture.bytes(64, at: scratch.path("DSCF0001.xmp"))            // sidecar
        try Fixture.bytes(64, at: scratch.path("notes.txt"))

        let contents = try await FolderContents.read(scratch.url)

        #expect(contents.subfolders.isEmpty)
        #expect(contents.items.map(\.name) == ["DSCF0001"])
        #expect(contents.otherFileCount == 2)
    }

    /// Locations shows what a backup copies: a folder every mirror leaves out by default
    /// isn't listed either.
    @Test func skipsTheFoldersABackupLeavesOut() async throws {
        let scratch = try Scratch()
        let folders = Mirror.defaultExcludes.filter { $0 != "Icon\r" }
        for name in folders {
            try Fixture.jpeg(at: scratch.path("\(name)/DSCF0001.JPG"))
        }
        _ = try scratch.folder("2026")

        let contents = try await FolderContents.read(scratch.url)

        #expect(folders.contains("SynologyDrive") && folders.contains("downloaded-smart-previews"))
        #expect(contents.subfolders.map(\.lastPathComponent) == ["2026"])
    }

    @Test func stacksARawWithItsJpegAndCanUnstackThem() async throws {
        let scratch = try Scratch()
        try Fixture.jpeg(at: scratch.path("DSCF0001.JPG"))
        try Fixture.bytes(4096, at: scratch.path("DSCF0001.RAF"))
        try Fixture.jpeg(at: scratch.path("DSCF0002.JPG"))

        let contents = try await FolderContents.read(scratch.url)

        let pair = try #require(contents.items.first)
        #expect(contents.items.map(\.name) == ["DSCF0001", "DSCF0002"])
        #expect(pair.files.map(\.name) == ["DSCF0001.RAF", "DSCF0001.JPG"])
        #expect(pair.formatLabel == "RAF + JPG")
        #expect(pair.thumbnailFile.name == "DSCF0001.RAF")
        #expect(pair.previewFile.name == "DSCF0001.JPG")
        #expect(pair.unstacked.map(\.formatLabel) == ["RAF", "JPG"])
        #expect(Set(pair.unstacked.map(\.id)).count == 2)
    }

    @Test func aFolderThatIsntThereThrows() async throws {
        let scratch = try Scratch()
        let missing = scratch.path("Unplugged Drive/pictures")

        await #expect(throws: (any Error).self) { try await FolderContents.read(missing) }
        #expect(!missing.isExistingFolder)
        #expect(scratch.url.isExistingFolder)
        #expect(try !Fixture.jpeg(at: scratch.path("a.JPG")).isExistingFolder)
    }

    @Test func aDriveIsNamedFromItsPath() {
        #expect(URL(filePath: "/Volumes/Photo SSD/pictures").driveName == "Photo SSD")
        #expect(URL(filePath: "/Volumes/NAS").driveName == "NAS")
        #expect(URL(filePath: "/Users/someone/Pictures").driveName == "This Mac")
    }
}
