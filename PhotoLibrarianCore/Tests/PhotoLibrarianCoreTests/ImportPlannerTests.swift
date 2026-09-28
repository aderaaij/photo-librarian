import Foundation
import Testing
@testable import PhotoLibrarianCore

struct ImportPlannerTests {
    let capture = CaptureTime(exif: "2026:09:25 14:00:00")!

    /// A shot on a card that is never read: planning only looks at names and sizes.
    func shot(_ files: [(name: String, size: Int64)]) -> CardItem {
        let cardFiles = files.map { file in
            CardFile(
                url: URL(filePath: "/card/DCIM/100_FUJI/\(file.name)"),
                kind: MediaKind.of(extension: (file.name as NSString).pathExtension) ?? .image,
                size: file.size,
                modificationDate: .distantPast
            )
        }
        let base = (files[0].name as NSString).deletingPathExtension
        return CardItem(id: "DCIM/100_FUJI/\(base)", name: base, files: cardFiles, capture: capture, metadata: PhotoMetadata())
    }

    @Test func newShotsGoToTheirDayFolder() async throws {
        let scratch = try Scratch()
        let primary = Destination(root: try scratch.folder("ssd/pictures"))

        let plan = await ImportPlanner.plan([shot([("DSCF0001.RAF", 100)])], primary: primary, backup: nil)

        let item = try #require(plan.first)
        #expect(item.status == .new)
        #expect(item.folder == "2026/09/25")
        #expect(item.files[0].primary == primary.root.appending(path: "2026/09/25/DSCF0001.RAF"))
    }

    @Test func sameNameAndSizeIsAlreadyImported() async throws {
        let scratch = try Scratch()
        let primary = Destination(root: try scratch.folder("ssd"))
        try Fixture.bytes(100, at: primary.root.appending(path: "2026/09/25/DSCF0001.RAF"))

        let plan = await ImportPlanner.plan([shot([("DSCF0001.RAF", 100)])], primary: primary, backup: nil)

        #expect(plan.first?.status == .imported)
        #expect(plan.first?.status.selectedByDefault == false)
    }

    @Test func aDifferentFileWithTheNameIsAConflict() async throws {
        let scratch = try Scratch()
        let primary = Destination(root: try scratch.folder("ssd"))
        try Fixture.bytes(99, at: primary.root.appending(path: "2026/09/25/DSCF0001.RAF"))

        let plan = await ImportPlanner.plan([shot([("DSCF0001.RAF", 100)])], primary: primary, backup: nil)

        #expect(plan.first?.status == .conflict)
        #expect(plan.first?.status.selectedByDefault == false)
    }

    @Test func halfAPairIsPartial() async throws {
        let scratch = try Scratch()
        let primary = Destination(root: try scratch.folder("ssd"))
        try Fixture.bytes(50, at: primary.root.appending(path: "2026/09/25/DSCF0001.JPG"))

        let plan = await ImportPlanner.plan([shot([("DSCF0001.RAF", 100), ("DSCF0001.JPG", 50)])], primary: primary, backup: nil)

        #expect(plan.first?.status == .partial)
        #expect(plan.first?.status.selectedByDefault == true)
    }

    @Test func onlyTheMissingHalfOfAPairIsPickedByDefault() async throws {
        let scratch = try Scratch()
        let primary = Destination(root: try scratch.folder("ssd"))
        try Fixture.bytes(50, at: primary.root.appending(path: "2026/09/25/DSCF0001.JPG"))

        let plan = await ImportPlanner.plan([shot([("DSCF0001.RAF", 100), ("DSCF0001.JPG", 50)])], primary: primary, backup: nil)

        #expect(plan.first?.defaultSelection.map(\.lastPathComponent) == ["DSCF0001.RAF"])
    }

    @Test func aPairUnstacksIntoTilesWithTheirOwnStatus() async throws {
        let scratch = try Scratch()
        let primary = Destination(root: try scratch.folder("ssd"))
        try Fixture.bytes(50, at: primary.root.appending(path: "2026/09/25/DSCF0001.JPG"))

        let plan = await ImportPlanner.plan([shot([("DSCF0001.RAF", 100), ("DSCF0001.JPG", 50)])], primary: primary, backup: nil)
        let tiles = try #require(plan.first).unstacked

        #expect(tiles.map(\.id) == ["DCIM/100_FUJI/DSCF0001.RAF", "DCIM/100_FUJI/DSCF0001.JPG"])
        #expect(tiles.map(\.status) == [.new, .imported])
        #expect(tiles.map(\.item.formatLabel) == ["RAF", "JPG"])
        #expect(tiles.allSatisfy { $0.folder == "2026/09/25" })
    }

    /// A year retired from the import drive still lives on the backup; a card still
    /// holding it isn't new.
    @Test func onlyAtTheBackupIsArchived() async throws {
        let scratch = try Scratch()
        let primary = Destination(root: try scratch.folder("ssd"))
        let backup = Destination(root: try scratch.folder("nas"))
        try Fixture.bytes(100, at: backup.root.appending(path: "2026/09/25/DSCF0001.RAF"))

        let plan = await ImportPlanner.plan([shot([("DSCF0001.RAF", 100)])], primary: primary, backup: backup)

        #expect(plan.first?.status == .archived)
    }

    @Test func caseOnlyDifferencesMatchOnACaseInsensitiveDisk() async throws {
        let scratch = try Scratch()
        let primary = Destination(root: try scratch.folder("ssd"))
        guard !primary.isCaseSensitive else { return }   // the temporary volume decides
        try Fixture.bytes(100, at: primary.root.appending(path: "2026/09/25/dscf0001.raf"))

        let plan = await ImportPlanner.plan([shot([("DSCF0001.RAF", 100)])], primary: primary, backup: nil)

        #expect(plan.first?.status == .imported)
    }
}
