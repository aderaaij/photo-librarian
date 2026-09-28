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

    @Test func eachFolderIsARollNamedAfterIt() async throws {
        let scratch = try Scratch()
        let items = try await CardScanner.scan(try delivery(in: scratch))

        let rolls = FilmRoll.rolls(in: items)

        #expect(rolls.map(\.name) == ["Roll8264 G200 2343", "Roll8265 G200 2343"])
        #expect(rolls.allSatisfy { $0.developed == DayKey(year: 2026, month: 9, day: 10) })
        #expect(rolls.allSatisfy { $0.camera == "35 RC" })
    }

    @Test func rollsAreFiledUnderTheYearTheyWereDeveloped() async throws {
        let scratch = try Scratch()
        let items = try await CardScanner.scan(try delivery(in: scratch))
        let rolls = FilmRoll.rolls(in: items)
        let primary = Destination(root: try scratch.folder("ssd/pictures"), template: .filmRoll)

        let plan = await ImportPlanner.plan(
            items, primary: primary, backup: nil,
            filing: .byRoll(Dictionary(uniqueKeysWithValues: rolls.map { ($0.id, $0) }))
        )

        #expect(Set(plan.map(\.folder)) == ["film/2026/Roll8264 G200 2343", "film/2026/Roll8265 G200 2343"])
        let frame = try #require(plan.first { $0.item.name == "10_09_2026_0002" })
        #expect(frame.files[0].primary == primary.root.appending(path: "film/2026/Roll8264 G200 2343/10_09_2026_0002.jpg"))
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
        var developed = try #require(FilmRoll.rolls(in: items).first)
        developed.developed = DayKey(year: 2026, month: 1, day: 20)
        let primary = Destination(root: try scratch.folder("ssd"), template: .filmRoll)

        let plan = await ImportPlanner.plan(items, primary: primary, backup: nil, filing: .byRoll([developed.id: developed]))

        #expect(plan.count == 3)
        #expect(Set(plan.map(\.folder)) == ["film/2026/Roll9000 Portra 400"])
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
        var rolls = FilmRoll.rolls(in: items)
        rolls[0].stock = "Kodak Gold 200"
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
        #expect(session.rollNames == ["Roll8264 G200 2343", "Roll8265 G200 2343"])
        #expect(FileManager.default.fileExists(atPath: primary.root.appending(path: "film/2026/Roll8265 G200 2343/10_09_2026_0001.jpg").path(percentEncoded: false)))
    }
}
