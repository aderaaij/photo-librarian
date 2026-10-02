import Foundation
import Testing
@testable import PhotoLibrarianCore

struct ExportSourceTests {
    @Test func readsTheFileAnExportWasMadeFrom() throws {
        let scratch = try Scratch()
        let export = try Fixture.export(at: scratch.path("Desktop/DSCF0001.jpg"), of: "DSCF0001.RAF", documentID: "AA35E7E9")

        let source = try #require(ExportSource.read(export))
        #expect(source.fileName == "DSCF0001.RAF")
        #expect(source.capture?.description == "2026-09-25 14:03:22")
        #expect(source.cameraModel == "X-T4")
        #expect(source.documentID == "AA35E7E9")
        #expect(source.software?.hasPrefix("Adobe Photoshop Lightroom Classic") == true)

        // The headers are at the start: the first part of the file is enough.
        let head = try Data(contentsOf: export).prefix(4_096)
        #expect(ExportSource.read(head, type: .jpeg)?.fileName == "DSCF0001.RAF")
    }

    /// An export edited again in Lightroom mobile and saved to the camera roll: Lightroom's
    /// XMP packet, then iOS's own after it. ImageIO reads only the last one.
    @Test func readsTheSourceFromAnEarlierXMPPacket() throws {
        let scratch = try Scratch()
        let photo = try Fixture.export(at: scratch.path("phone/IMG_2298.JPG"), of: "DSCF0001.RAF", documentID: "AA35E7E9")
        try Fixture.appendXMPPacket("""
            <x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="XMP Core 6.0.0"><rdf:RDF \
            xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about="" \
            xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:CreatorTool="Adobe Lightroom 11.5.30 (iOS)"/>\
            </rdf:RDF></x:xmpmeta>
            """, to: photo)

        let source = try #require(ExportSource.read(photo))
        #expect(source.fileName == "DSCF0001.RAF")
        #expect(source.documentID == "AA35E7E9")
        #expect(source.capture?.description == "2026-09-25 14:03:22")
        #expect(ExportSource.read(try Data(contentsOf: photo), type: .jpeg)?.fileName == "DSCF0001.RAF")
    }

    @Test func aPhotoNamesNoSource() throws {
        let scratch = try Scratch()
        let photo = try Fixture.jpeg(at: scratch.path("phone/IMG_0001.JPG"))
        #expect(ExportSource.read(photo) == nil)
    }

    @Test func findsTheSourceInTheFolderItsDayFilesTo() throws {
        let scratch = try Scratch()
        let primary = Destination(root: try scratch.folder("ssd/pictures"))
        let backup = Destination(root: try scratch.folder("nas/lightroom"))
        // A RAF ImageIO can't read: the name, in the folder of the right day, is what there is.
        let raw = try Fixture.bytes(30_000, at: primary.root.appending(path: "2026/09/25/DSCF0001.RAF"))
        let backedUp = try Fixture.bytes(30_000, at: backup.root.appending(path: "2026/09/25/DSCF0001.RAF"))
        let export = try Fixture.export(at: scratch.path("Desktop/DSCF0001.jpg"), of: "DSCF0001.RAF")
        let source = try #require(ExportSource.read(export))

        let match = try #require(ExportMatcher.locate(source, exportSize: 1_234, in: [primary, backup], store: nil))
        #expect(match.paths == [raw.path(percentEncoded: false), backedUp.path(percentEncoded: false)])
    }

    @Test func aFileOfThatNameTakenAtAnotherTimeIsNotTheSource() throws {
        let scratch = try Scratch()
        let primary = Destination(root: try scratch.folder("ssd"))
        // The counter wrapped: same name, same day, another shot.
        let other = try Fixture.jpeg(at: primary.root.appending(path: "2026/09/25/DSCF0001.JPG"), taken: "2026:09:25 09:00:00")
        let export = try Fixture.export(at: scratch.path("Desktop/DSCF0001.jpg"), of: "DSCF0001.JPG", taken: "2026:09:25 14:03:22")
        let source = try #require(ExportSource.read(export))

        #expect(ExportMatcher.locate(source, exportSize: nil, in: [primary], store: nil) == nil)

        try Fixture.jpeg(at: other, taken: "2026:09:25 14:03:22")
        #expect(ExportMatcher.locate(source, exportSize: nil, in: [primary], store: nil)?.paths == [other.path(percentEncoded: false)])
    }

    /// An export with the camera file's own name, sent back to where it came from, is the
    /// same file: a copy, not an export.
    @Test func aFileTheExportsOwnSizeIsTheExportItself() throws {
        let scratch = try Scratch()
        let primary = Destination(root: try scratch.folder("ssd"))
        let camera = try Fixture.export(at: primary.root.appending(path: "2026/09/25/DSCF0001.JPG"), of: "DSCF0001.JPG")
        let source = try #require(ExportSource.read(camera))
        let size = try #require(try camera.resourceValues(forKeys: [.fileSizeKey]).fileSize)

        #expect(ExportMatcher.locate(source, exportSize: Int64(size), in: [primary], store: nil) == nil)
    }

    /// A film scan is filed by roll, not by day: the import history knows where it went, and
    /// Adobe's id for its content says it's the one.
    @Test func findsAFilmScanThroughTheImportHistory() throws {
        let scratch = try Scratch()
        let primary = Destination(root: try scratch.folder("ssd"))
        let scan = try Fixture.jpeg(at: primary.root.appending(path: "film/2026/Roll8264/19_08_2026_0023.jpg"), taken: "2026:08:19 12:00:00")
        try Fixture.addXMP(["xmpMM:OriginalDocumentID": "1F55E980"], to: scan)
        let store = try LibraryStore()
        try store.save(ImportSession(
            id: "S", startedAt: .now, finishedAt: .now, sourceName: "Roll8264", profile: .film,
            primaryRoot: primary.root.path(percentEncoded: false), backupRoot: nil, fileCount: 1, byteCount: 1, origin: .folder
        ))
        try store.insert(ImportedFile(
            id: nil, sessionId: "S", fileName: "19_08_2026_0023.jpg", size: 1, sha256: "x", captureTime: nil, cameraModel: nil,
            primaryPath: scan.path(percentEncoded: false), primaryVerifiedAt: .now, backupPath: nil, backupVerifiedAt: nil
        ))
        // Typed into Lightroom after the import: a different time than the scan carries.
        let export = try Fixture.export(
            at: scratch.path("Desktop/19_08_2026_0023.jpg"), of: "19_08_2026_0023.jpg", taken: "2026:08:19 12:22:00",
            documentID: "1F55E980"
        )
        let source = try #require(ExportSource.read(export))

        #expect(ExportMatcher.locate(source, exportSize: nil, in: [primary], store: store)?.paths == [scan.path(percentEncoded: false)])

        // A file of that name elsewhere with nothing to compare isn't enough.
        try Fixture.bytes(2_000, at: scan)
        #expect(ExportMatcher.locate(source, exportSize: nil, in: [primary], store: store) == nil)
    }

    @Test func nothingWhenTheSourceIsntInTheArchive() throws {
        let scratch = try Scratch()
        let primary = Destination(root: try scratch.folder("ssd"))
        let export = try Fixture.export(at: scratch.path("Desktop/DSCF0001.jpg"), of: "DSCF0001.RAF")
        let source = try #require(ExportSource.read(export))

        #expect(ExportMatcher.locate(source, exportSize: nil, in: [primary], store: try LibraryStore()) == nil)
    }

    /// The Classic export, then the Lightroom mobile edit of it saved to the camera roll:
    /// both have the RAF as their original, and the second was made from the first.
    @Test func anExportEditedAgainBelongsToTheExportItWasMadeFrom() throws {
        let raw = "/Volumes/Extreme SSD/pictures/2026/09/27/DSCF7242.RAF"
        func record(_ id: String, name: String, own: String, from: String) -> PhotosExportRecord {
            let source = ExportSource(
                fileName: "DSCF7242.RAF", documentID: "AA35E7E9", exportDocumentID: own, derivedFromDocumentID: from
            )
            return PhotosExportRecord(assetID: id, cloudID: nil, fileName: name, match: ExportMatch(source: source, paths: [raw]))
        }
        let family = ExportFamily([
            "mobile": record("mobile", name: "IMG_2298.JPG", own: "xmp.did:4e8f", from: "xmp.did:69d9"),
            "classic": record("classic", name: "DSCF7242.jpg", own: "xmp.did:69d9", from: "AA35E7E9"),
        ])

        #expect(family.parents == ["mobile": "classic"])
        #expect(family.children == ["classic": ["mobile"]])
        #expect(family.exports(ofFile: URL(filePath: raw)) == ["classic", "mobile"])
        #expect(family.exports(ofFile: URL(filePath: raw.lowercased())) == ["classic", "mobile"])
        #expect(family.exports(ofFile: URL(filePath: "/Volumes/Extreme SSD/pictures/2026/09/27/DSCF7243.RAF")).isEmpty)
    }

    @Test func readsAnExportsOwnIdAndWhatItWasDerivedFrom() throws {
        let scratch = try Scratch()
        let photo = try Fixture.export(at: scratch.path("phone/IMG_2298.JPG"), of: "DSCF0001.RAF")
        try Fixture.addXMP(["xmpMM:DocumentID": "xmp.did:4e8f"], to: photo)
        try Fixture.addDerivedFrom("xmp.did:69d9", to: photo)

        let source = try #require(ExportSource.read(photo))
        #expect(source.exportDocumentID == "xmp.did:4e8f")
        #expect(source.derivedFromDocumentID == "xmp.did:69d9")
    }

    /// An export of a panorama names its first frame, with the panorama's own capture time
    /// and id. The frame disagrees; the merge beside it is the source.
    @Test func anExportOfAPanoramaIsLinkedToThePanorama() throws {
        let scratch = try Scratch()
        let primary = Destination(root: try scratch.folder("ssd"))
        let day = primary.root.appending(path: "2022/12/09")
        try Fixture.jpeg(at: day.appending(path: "DSCF1956.JPG"), taken: "2022:12:09 09:45:55")
        let pano = try Fixture.jpeg(at: day.appending(path: "DSCF1956-Pano.tif"), taken: "2022:12:09 09:46:02", type: .tiff)
        try Fixture.addXMP(["xmpMM:OriginalDocumentID": "9F81D8AD"], to: pano)
        try Fixture.jpeg(at: day.appending(path: "DSCF1957-Pano.tif"), taken: "2022:12:09 09:46:02", type: .tiff)
        let export = try Fixture.export(
            at: scratch.path("phone/IMG_9230.JPG"), of: "DSCF1956.JPG", taken: "2022:12:09 09:46:02", documentID: "9F81D8AD"
        )
        let source = try #require(ExportSource.read(export))

        let match = try #require(ExportMatcher.locate(source, exportSize: nil, in: [primary], store: nil))
        #expect(match.paths == [pano.path(percentEncoded: false)])
        #expect(match.fileName == "DSCF1956-Pano.tif")
    }

    /// Film scans are filed by roll: the old flat `film/<roll>` and `film/{yyyy}/{roll}`.
    /// An export names its scan, or — saved from Lightroom on the phone — the lab's name for
    /// it, without the suffix Lightroom gave the scan. Only Adobe's id says which it is.
    @Test func findsAFilmScanInItsRollFolder() throws {
        let scratch = try Scratch()
        let primary = Destination(root: try scratch.folder("ssd"))
        let film = Destination(root: primary.root, template: .filmRoll)
        let flat = try Fixture.jpeg(at: primary.root.appending(path: "film/Roll8264 G200/31_08_2026_0032-6.jpg"), taken: "2026:08:31 12:00:00")
        try Fixture.addXMP(["xmpMM:OriginalDocumentID": "30CCC9B9"], to: flat)
        let filed = try Fixture.jpeg(at: primary.root.appending(path: "film/2026/Roll8265 G200/31_08_2026_0065-4.jpg"), taken: "2026:08:31 12:00:00")
        try Fixture.addXMP(["xmpMM:OriginalDocumentID": "F6373839"], to: filed)
        // A camera's day folder isn't a roll, and isn't listed for one: this would win.
        let decoy = try Fixture.jpeg(at: primary.root.appending(path: "2026/08/31/31_08_2026_0065.JPG"))
        try Fixture.addXMP(["xmpMM:OriginalDocumentID": "F6373839"], to: decoy)
        let rolls = RollFolders([primary, film])

        func locate(_ name: String, documentID: String) throws -> ExportMatch? {
            let export = try Fixture.export(
                at: scratch.path("phone/\(UUID().uuidString).jpg"), of: name, taken: "2026:09:11 11:06:37", documentID: documentID
            )
            return ExportMatcher.locate(try #require(ExportSource.read(export)), exportSize: nil, in: [primary], rolls: rolls, store: nil)
        }

        let byName = try #require(try locate("31_08_2026_0032-6.jpg", documentID: "30CCC9B9"))
        #expect(byName.fileName == "31_08_2026_0032-6.jpg")
        let byLabName = try #require(try locate("31_08_2026_0065.JPG", documentID: "F6373839"))
        #expect(byLabName.paths.map { URL(filePath: $0).lastPathComponent } == ["31_08_2026_0065-4.jpg"])
        #expect(try locate("31_08_2026_0065.JPG", documentID: "SOMETHING ELSE") == nil)
    }
}
