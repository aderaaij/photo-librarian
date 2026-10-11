import Foundation
import Testing
@testable import PhotoLibrarianCore

struct FilmTests {
    /// A lab's delivery: one folder per roll of JPEG scans, dated the day they were scanned.
    func delivery(in scratch: Scratch) throws -> URL {
        let first = scratch.path("Order 2343/Roll8264 G200 2343")
        try Fixture.jpeg(at: first.appending(path: "10_09_2026_0001.jpg"), taken: "2026:09:10 12:00:00", model: "35 RC")
        try Fixture.jpeg(at: first.appending(path: "10_09_2026_0002.jpg"), taken: "2026:09:10 12:00:00", model: "35 RC", shade: 0.8)
        let second = scratch.path("Order 2343/Roll8265 G200 2343")
        try Fixture.jpeg(at: second.appending(path: "10_09_2026_0001.jpg"), taken: "2026:09:10 12:00:00", model: "35 RC", shade: 0.2)
        return scratch.path("Order 2343")
    }

    @Test func aLabDeliveryIsSuggestedAsFilm() async throws {
        let scratch = try Scratch()
        let items = try await CardScanner.scan(try delivery(in: scratch))
        #expect(ImportProfile.suggested(isCard: false, sourceName: "Order 2343", items: items) == .film)
        #expect(ImportProfile.suggested(isCard: true, sourceName: "Order 2343", items: items) == .camera)
    }

    @Test func aFolderWithRawsIsACameraImport() async throws {
        let scratch = try Scratch()
        try Fixture.bytes(4096, at: scratch.path("Roll of the dice/DSCF0001.RAF"))
        try Fixture.jpeg(at: scratch.path("Roll of the dice/DSCF0001.JPG"))
        let items = try await CardScanner.scan(scratch.url)
        #expect(ImportProfile.suggested(isCard: false, sourceName: "Roll of the dice", items: items) == .camera)
    }

    @Test func eachFolderIsARollNamedByWhatTheLabSays() async throws {
        let scratch = try Scratch()
        let items = try await CardScanner.scan(try delivery(in: scratch))

        let rolls = FilmRoll.rolls(in: items, today: today)

        #expect(rolls.map(\.source) == ["Roll8264 G200 2343", "Roll8265 G200 2343"])
        #expect(rolls.map(\.name) == ["2026-09-10 Kodak Gold 200 (8264)", "2026-09-10 Kodak Gold 200 (8265)"])
        #expect(rolls.allSatisfy { $0.details.developed == DayKey(year: 2026, month: 9, day: 10) })
        #expect(rolls.allSatisfy { $0.details.camera == "35 RC" && $0.details.stock == "Kodak Gold 200" })
        #expect(rolls.map(\.details.labRoll) == ["8264", "8265"])
    }

    @Test func rollsAreFiledUnderTheYearTheyWereDeveloped() async throws {
        let scratch = try Scratch()
        let items = try await CardScanner.scan(try delivery(in: scratch))
        let rolls = FilmRoll.rolls(in: items, today: today)
        let primary = Destination(root: try scratch.folder("ssd/pictures"), template: .filmRoll)

        let plan = await ImportPlanner.plan(
            items, primary: primary, backup: nil,
            filing: .byRoll(Dictionary(uniqueKeysWithValues: rolls.map { ($0.id, $0) }))
        )

        #expect(Set(plan.map(\.folder)) == [
            "film/2026/2026-09-10 Kodak Gold 200 (8264)", "film/2026/2026-09-10 Kodak Gold 200 (8265)",
        ])
        let frame = try #require(plan.first { $0.item.name == "10_09_2026_0002" })
        #expect(frame.files[0].primary == primary.root.appending(path: "film/2026/2026-09-10 Kodak Gold 200 (8264)/10_09_2026_0002.jpg"))
    }

    /// The reason film is filed by development: a roll shot from December into January
    /// has no single year to be shot in, but it was developed on exactly one day.
    @Test func aRollShotAcrossNewYearStaysInOneFolder() async throws {
        let scratch = try Scratch()
        let roll = scratch.path("Roll9000 Portra 400")
        try Fixture.jpeg(at: roll.appending(path: "0001.jpg"), taken: "2025:12:28 15:00:00")
        try Fixture.jpeg(at: roll.appending(path: "0002.jpg"), taken: "2025:12:31 23:40:00", shade: 0.7)
        try Fixture.jpeg(at: roll.appending(path: "0003.jpg"), taken: "2026:01:03 11:00:00", shade: 0.9)
        let items = try await CardScanner.scan(scratch.url)
        var developed = try #require(FilmRoll.rolls(in: items, today: today).first)
        developed.details.developed = DayKey(year: 2026, month: 1, day: 20)
        let primary = Destination(root: try scratch.folder("ssd"), template: .filmRoll)

        let plan = await ImportPlanner.plan(items, primary: primary, backup: nil, filing: .byRoll([developed.id: developed]))

        #expect(plan.count == 3)
        #expect(Set(plan.map(\.folder)) == ["film/2026/2026-01-20 Kodak Portra 400 (9000)"])
    }

    @Test func rollNamesCantAddFolders() {
        let values = TemplateValues(date: CaptureTime(assigned: DayKey(year: 2026, month: 8, day: 19)), roll: "Roll 1/2: pushed")
        #expect(FolderTemplate.filmRoll.relativePath(for: values) == "film/2026/Roll 1-2- pushed")
        let untitled = TemplateValues(date: CaptureTime(assigned: DayKey(year: 2026, month: 8, day: 19)), roll: "  ")
        #expect(FolderTemplate.filmRoll.relativePath(for: untitled) == "film/2026/Untitled Roll")
    }

    @Test func filmImportsAreRememberedWithTheirRolls() async throws {
        let scratch = try Scratch()
        let items = try await CardScanner.scan(try delivery(in: scratch))
        var rolls = FilmRoll.rolls(in: items, today: today)
        rolls[0].details.camera = "Olympus 35 RC"
        let primary = Destination(root: try scratch.folder("ssd/pictures"), template: .filmRoll)
        let store = try LibraryStore()
        let filing = Filing.byRoll(Dictionary(uniqueKeysWithValues: rolls.map { ($0.id, $0) }))
        let plan = await ImportPlanner.plan(items, primary: primary, backup: nil, filing: filing)

        let report = await Importer(store: store).run(
            plan, primary: primary, backup: nil, sourceName: "Order 2343", profile: .film, rolls: rolls
        ) { _ in }

        #expect(report.copied == 3)
        let session = try #require(try store.sessions().first)
        #expect(session.session.profile == .film)
        #expect(session.rollNames == ["2026-09-10 Kodak Gold 200 (8264)", "2026-09-10 Kodak Gold 200 (8265)"])
        #expect(FileManager.default.fileExists(
            atPath: primary.root.appending(path: "film/2026/2026-09-10 Kodak Gold 200 (8265)/10_09_2026_0001.jpg").path(percentEncoded: false)
        ))
        // What's known about each roll from now on, by its folder under the import folder.
        let kept = try store.rollDetails()
        #expect(kept.map(\.folder) == ["film/2026/2026-09-10 Kodak Gold 200 (8264)", "film/2026/2026-09-10 Kodak Gold 200 (8265)"])
        #expect(kept[0].frames == ["10_09_2026_0001.jpg", "10_09_2026_0002.jpg"])
        #expect(kept[0].details.camera == "Olympus 35 RC")
        #expect(kept[1].details.labRoll == "8265")
    }

    // MARK: What a delivery says

    @Test func aLabsShorthandNamesTheFilm() {
        #expect(FilmStock.known(inFolderName: "Roll8264 G200 2343")?.title == "Kodak Gold 200")
        #expect(FilmStock.known(inFolderName: "Roll6929 S400 8925")?.title == "Fujifilm Superia X-TRA 400")
        #expect(FilmStock.known(inFolderName: "Roll02 - Ultramax 400")?.title == "Kodak UltraMax 400")
        #expect(FilmStock.known(inFolderName: "Roll01 - Gold 200")?.title == "Kodak Gold 200")
        #expect(FilmStock.known(inFolderName: "2026-08-31 Kodak T-Max 400 (8264)")?.title == "Kodak T-Max 400")
        // A speed alone could be any film; words that aren't a film aren't one.
        #expect(FilmStock.known(inFolderName: "Roll 400") == nil)
        #expect(FilmStock.known(inFolderName: "Lisbon in purple") == nil)
    }

    @Test func aStockTypedAnyWayComesOutTheSame() {
        #expect(FilmStock("kodak gold 200").title == "Kodak Gold 200")
        #expect(FilmStock("Gold 200").title == "Kodak Gold 200")
        #expect(FilmStock("Fuji Superia 400").title == "Fujifilm Superia X-TRA 400")
        #expect(FilmStock("hp5+").title == "Ilford HP5 Plus 400")
        #expect(FilmStock("Lomography Fancy 200") == FilmStock(brand: "Lomography", name: "Fancy 200"))
        #expect(FilmStock("Mystery 100") == FilmStock(brand: nil, name: "Mystery 100"))
        #expect(FilmStock("CineStill 800T").iso == 800)
        #expect(FilmStock("Ilford Delta 3200").iso == 3200)
    }

    @Test func aPushedRollIsNamedAndKeywordedAsTheCatalogDoesIt() {
        let details = FilmDetails.guess(
            folderName: "Roll6696 +1 G200 8926",
            frames: [.init(name: "19_08_2026_0001-9.jpg", cameraMake: "Olympus", cameraModel: "35 RC")],
            today: today
        )

        #expect(details == FilmDetails(
            developed: DayKey(year: 2026, month: 8, day: 19), camera: "Olympus 35 RC", stock: "Kodak Gold 200", push: 1, labRoll: "6696"
        ))
        #expect(details.exposureIndex == 400)
        #expect(details.folderName(otherwise: "Roll6696 +1 G200 8926") == "2026-08-19 Kodak Gold 200 +1 (6696)")
        #expect(details.keywords == [
            "Film > Kodak > Gold 200", "Film > Camera > Olympus 35 RC", "Film > Exposure > EI 400", "Film > Development > Push +1",
        ])
    }

    @Test func oneOfOurOwnFoldersReadsBackTheSame() {
        let details = FilmDetails.guess(folderName: "2026-08-31 Kodak Gold 200 (8264)", frames: [], today: today)

        #expect(details.developed == DayKey(year: 2026, month: 8, day: 31))
        #expect(details.stock == "Kodak Gold 200")
        #expect(details.labRoll == "8264")
        #expect(details.folderName(otherwise: "") == "2026-08-31 Kodak Gold 200 (8264)")
    }

    /// Roll01 was filed under 2027 once: the scanner's clock said 2027-10-02.
    @Test func aDevelopmentDayAfterTodayIsNeverGuessed() {
        let details = FilmDetails.guess(
            folderName: "Roll01 - Gold 200",
            frames: [.init(
                name: "Arden-587.jpg", captureDay: DayKey(year: 2027, month: 10, day: 2),
                modified: DayKey(year: 2026, month: 10, day: 6).noon, cameraMake: "FUJI PHOTO FILM CO., LTD.", cameraModel: "SP-3000"
            )],
            today: today
        )

        #expect(details.developed == DayKey(year: 2026, month: 10, day: 6))
        #expect(details.camera == nil)
        #expect(FilmDetails(developed: DayKey(year: 2027, month: 10, day: 2)).isDeveloped(after: today))
        #expect(!details.isDeveloped(after: today))
    }

    @Test func aFilmScannerIsNeverTheCamera() {
        #expect(FilmDetails.cameraName(make: "FUJI PHOTO FILM CO., LTD.", model: "SP-3000") == nil)
        #expect(FilmDetails.cameraName(make: "NORITSU KOKI", model: "EZ Controller") == nil)
        #expect(FilmDetails.cameraName(make: "Olympus", model: "35 RC") == "Olympus 35 RC")
        #expect(FilmDetails.cameraName(make: "Fujifilm", model: "Fujifilm QuickSnap Flash 400") == "Fujifilm QuickSnap Flash 400")
        #expect(FilmDetails.cameraName(make: "Leica", model: nil) == nil)
    }

    @Test func twoRollsOfOneFilmWithoutANumberNeverShareAFolder() {
        let details = FilmDetails(developed: DayKey(year: 2026, month: 9, day: 10), stock: "Kodak Gold 200")
        var rolls = FilmRoll.numbered([
            FilmRoll(id: "/a", source: "Order 5 Gold", details: details),
            FilmRoll(id: "/b", source: "Order 5 Gold again", details: details),
        ])

        #expect(rolls.map(\.name) == ["2026-09-10 Kodak Gold 200", "2026-09-10 Kodak Gold 200 2"])

        // A name typed in is the user's, and the other roll doesn't need a number any more.
        rolls[0].name = "Lisbon"
        rolls = FilmRoll.numbered(rolls)
        #expect(rolls.map(\.name) == ["Lisbon", "2026-09-10 Kodak Gold 200"])
        rolls[0].name = "  "
        #expect(rolls[0].customName == nil)
    }

    // MARK: After they're filed

    @Test func aRollIsItsFolderUnderAnyRoot() {
        let roll = record("film/2026/Roll8264 G200 2343", frames: ["01.jpg"])
        let folders = FilmFolders([roll])

        #expect(folders.roll(atFolder: "/Volumes/Extreme SSD/pictures/film/2026/Roll8264 G200 2343")?.folder == roll.folder)
        #expect(folders.roll(atFolder: "/Volumes/photography/lightroom/film/2026/Roll8264 G200 2343/")?.folder == roll.folder)
        #expect(folders.roll(atFolder: "/Volumes/photography/lightroom/film/2026/XRoll8264 G200 2343") == nil)
        #expect(FilmFolders.relative("/ssd/pictures/film/2026/R", roots: ["/ssd", "/ssd/pictures"]) == "film/2026/R")
        #expect(FilmFolders.isUnderFilm("film/2026/R"))
        #expect(!FilmFolders.isUnderFilm("2026/09/25"))
    }

    @Test func aRenamedRollIsFoundByItsFrames() {
        var roll = record("film/2026/Roll8264 G200 2343", frames: ["01.jpg", "02.jpg", "03.jpg"])
        roll.id = 7
        var other = record("film/2026/Roll8265 G200 2343", frames: ["04.jpg"])
        other.id = 8
        let folders = FilmFolders([roll, other])

        let renamed = "film/2026/2026-09-10 Kodak Gold 200 (8264)"
        let moves = folders.moved(
            folders: [
                "/ssd/pictures/\(renamed)": ["01.jpg", "02.jpg", "03.jpg"],
                "/nas/lightroom/\(renamed)": ["01.jpg", "02.jpg", "03.jpg"],
                "/ssd/pictures/film/2026/Roll8265 G200 2343": ["04.jpg"],
                "/ssd/pictures/2026/09/10": ["01.jpg"],
            ],
            roots: ["/ssd/pictures", "/nas/lightroom"]
        )

        #expect(moves.map(\.id) == [7])
        #expect(moves.map(\.folder) == [renamed])
    }

    /// Being wrong would stick: a roll only follows a folder that's plainly it.
    @Test func aRollDoesntFollowFramesThatCouldBeAnotherFolders() {
        var roll = record("film/2026/Roll8264 G200 2343", frames: ["000001.jpg", "000002.jpg", "000003.jpg"])
        roll.id = 7
        let folders = FilmFolders([roll])

        // A copy somewhere else as well as the renamed folder: which is it?
        #expect(folders.moved(
            folders: [
                "/ssd/pictures/film/2026/Renamed": ["000001.jpg", "000002.jpg", "000003.jpg"],
                "/home/exports/Roll8264": ["000001.jpg", "000002.jpg", "000003.jpg"],
            ],
            roots: ["/ssd/pictures", "/home"]
        ).isEmpty)
        // Another roll's folder, whose frames are numbered the same way and go on further.
        #expect(folders.moved(
            folders: ["/ssd/pictures/film/2026/Other": Set((1...36).map { String(format: "%06d.jpg", $0) })],
            roots: ["/ssd/pictures"]
        ).isEmpty)
    }

    @Test func aDeliveryThatsBeenFiledFindsItsFolderAgain() async throws {
        let scratch = try Scratch()
        let items = try await CardScanner.scan(try delivery(in: scratch))
        // As its import kept it: the lab's number, guessed from the folder's name.
        var filed = record("film/2026/Roll8264 G200 2343", frames: ["10_09_2026_0001.jpg"])
        filed.details.camera = "Olympus 35 RC"
        filed.details.stock = "Kodak Gold 200"
        filed.details.labRoll = "8264"
        let primary = Destination(root: try scratch.folder("ssd/pictures"), template: .filmRoll)

        let rolls = FilmRoll.rolls(in: items, today: today, known: [filed])

        // Imported in part before, under the lab's name: the rest goes in with it.
        #expect(rolls.map(\.name) == ["Roll8264 G200 2343", "2026-09-10 Kodak Gold 200 (8265)"])
        #expect(rolls[0].details.camera == "Olympus 35 RC")
        let plan = await ImportPlanner.plan(
            items, primary: primary, backup: nil, filing: .byRoll(Dictionary(uniqueKeysWithValues: rolls.map { ($0.id, $0) }))
        )
        #expect(plan.filter { $0.item.folderPath == rolls[0].id }.allSatisfy { $0.folder == "film/2026/Roll8264 G200 2343" })

        // A roll whose lab number says it's another isn't that one, whatever its frames are called;
        // nor is one that both rolls here could be.
        var other = filed
        other.details.labRoll = "9999"
        #expect(FilmRoll.rolls(in: items, today: today, known: [other]).map(\.customName) == [nil, nil])
        other.details.labRoll = nil
        #expect(FilmRoll.rolls(in: items, today: today, known: [other]).map(\.customName) == [nil, nil])
    }

    @Test func aNameAnotherRollIsFiledUnderIsTaken() {
        let details = FilmDetails(developed: DayKey(year: 2026, month: 9, day: 10), stock: "Kodak Gold 200")
        let rolls = FilmRoll.numbered(
            [FilmRoll(id: "/a", source: "Order 6", details: details)], taken: ["2026-09-10 Kodak Gold 200"]
        )
        #expect(rolls.map(\.name) == ["2026-09-10 Kodak Gold 200 2"])
    }

    @Test func aTypedNameKeepsItsSpacesUntilItsAFolder() {
        var roll = FilmRoll(id: "/a", source: "Roll1", details: FilmDetails(developed: today))
        roll.name = "Lisbon "
        #expect(roll.customName == "Lisbon ")
        #expect(roll.name == "Lisbon")
    }

    @Test func aRollIsKeyedTheWayTheImportFolderKeysIt() {
        // A location holding the whole NAS keys a roll as the backup does.
        #expect(FilmFolders.relative(
            "/nas/lightroom/film/2026/R", archive: ["/ssd/pictures", "/nas/lightroom"], locations: ["/nas"]
        ) == "film/2026/R")
        #expect(FilmFolders.relative("/nas/scans/R", archive: ["/ssd/pictures", "/nas/lightroom"], locations: ["/nas"]) == "scans/R")
    }

    @Test func savingARollKeepsTheFramesItHad() throws {
        let store = try LibraryStore()
        try store.saveRoll(record("film/2026/R", frames: ["01.jpg"]))
        var changed = record("film/2026/R", frames: ["02.jpg"])
        changed.details.stock = "Kodak Portra 400"
        try store.saveRoll(changed)

        let kept = try #require(try store.rollDetails().first)
        #expect(try store.rollDetails().count == 1)
        #expect(kept.frames == ["01.jpg", "02.jpg"])
        #expect(kept.details.stock == "Kodak Portra 400")

        // An import that knows less doesn't clear what's known; a film typed any way is the known one.
        var imported = record("film/2026/R", frames: ["03.jpg"])
        imported.details.camera = "Olympus 35 RC"
        imported.details.stock = "gold 200"
        try store.saveRoll(imported, keepingKnown: true)
        try store.saveRoll(record("film/2026/R", frames: []), keepingKnown: true)
        let merged = try #require(try store.rollDetails().first)
        #expect(merged.details.camera == "Olympus 35 RC")
        #expect(merged.stock == "Kodak Gold 200")
        #expect(merged.frames == ["01.jpg", "02.jpg", "03.jpg"])

        try store.moveRoll(try #require(kept.id), to: "film/2026/2026-09-10 Kodak Portra 400")
        #expect(try store.rollDetails().map(\.folder) == ["film/2026/2026-09-10 Kodak Portra 400"])
        try store.forgetRoll(folder: "film/2026/2026-09-10 Kodak Portra 400")
        #expect(try store.rollDetails().isEmpty)
    }

    private let today = DayKey(year: 2026, month: 10, day: 11)

    private func record(_ folder: String, frames: [String]) -> RollDetailsRecord {
        RollDetailsRecord(folder: folder, frames: frames, details: FilmDetails(developed: DayKey(year: 2026, month: 9, day: 10)))
    }
}
