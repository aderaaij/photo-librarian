import Foundation
import Testing
@testable import PhotoLibrarianCore

struct CardScannerTests {
    @Test func aCardIsAVolumeWithADCIMFolder() throws {
        let scratch = try Scratch()
        #expect(!CardScanner.isCameraCard(scratch.url))
        _ = try scratch.folder("DCIM")
        #expect(CardScanner.isCameraCard(scratch.url))
    }

    @Test func pairsRawWithJpegAndSkipsWhatIsntAPhoto() async throws {
        let scratch = try Scratch()
        let fuji = scratch.path("DCIM/100_FUJI")
        try Fixture.bytes(4096, at: fuji.appending(path: "DSCF0001.RAF"))
        try Fixture.jpeg(at: fuji.appending(path: "DSCF0001.JPG"), taken: "2026:09:25 10:00:00")
        try Fixture.jpeg(at: fuji.appending(path: "DSCF0002.JPG"), taken: "2026:09:24 18:00:00")
        try Fixture.bytes(64, at: fuji.appending(path: "._DSCF0001.JPG"))            // exFAT AppleDouble
        try Fixture.bytes(64, at: scratch.path(".Trashes/501/DSCF0009.JPG"))         // hidden folder
        try Fixture.bytes(64, at: scratch.path("MISC/notes.txt"))                   // not media

        let items = try await CardScanner.scan(scratch.url)

        // By capture time, not by name.
        #expect(items.map(\.name) == ["DSCF0002", "DSCF0001"])
        let pair = try #require(items.last)
        #expect(pair.id == "DCIM/100_FUJI/DSCF0001")
        #expect(pair.files.map(\.name) == ["DSCF0001.RAF", "DSCF0001.JPG"])
        #expect(pair.formatLabel == "RAF + JPG")
        #expect(pair.previewFile.name == "DSCF0001.JPG")
        // Read from the JPEG: the fake RAF has no EXIF.
        #expect(pair.capture == CaptureTime(exif: "2026:09:25 10:00:00"))
        #expect(pair.metadata.cameraModel == "X-T4")
    }

    @Test func videosAreFiledByTheirFileDate() async throws {
        let scratch = try Scratch()
        let modified = try Fixture.date("2026-09-20T12:00:00Z")
        try Fixture.bytes(2048, at: scratch.path("DCIM/100_FUJI/DSCF0003.MOV"), modified: modified)

        let item = try #require(try await CardScanner.scan(scratch.url).first)

        #expect(item.isVideo)
        #expect(item.capture == CaptureTime(fileDate: modified))
    }
}
