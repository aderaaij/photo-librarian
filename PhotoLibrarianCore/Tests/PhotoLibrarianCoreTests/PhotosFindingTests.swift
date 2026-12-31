import Foundation
import Testing
@testable import PhotoLibrarianCore

/// What words find in the Photos library, from the panel.
struct PhotosFindingTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    private func entry(_ id: String, _ date: String?, video: Bool = false, favorite: Bool = false, live: Bool = false) throws -> PhotosEntry {
        let date = try date.map { try Fixture.date($0 + "T12:00:00Z") }
        return PhotosEntry(id: id, created: date, modified: date, isVideo: video, isFavorite: favorite, isLivePhoto: live)
    }

    private func export(_ id: String, _ name: String, of source: String) -> PhotosExportRecord {
        let source = ExportSource(fileName: source, capture: nil, documentID: nil, software: nil)
        return PhotosExportRecord(assetID: id, cloudID: nil, fileName: name, match: ExportMatch(source: source, paths: []))
    }

    /// Newest first, as the library is.
    private func search(locale: String = "en_US") throws -> PhotosSearch {
        PhotosSearch(
            [
                try entry("export", "2026-09-27"),
                try entry("captioned", "2025-08-04", favorite: true),
                try entry("clip", "2025-05-01", video: true),
                try entry("numbered", "2023-08-10"),
                try entry("undated", nil),
            ],
            words: [
                "captioned": PhotosWords(modified: nil, filename: "IMG_0001.HEIC", caption: "Caf\u{e9} by the river", keywords: ["Lisbon", "Friends"]),
                "clip": PhotosWords(modified: nil, filename: "IMG_0002.MOV"),
                "numbered": PhotosWords(modified: nil, filename: "IMG_2025.HEIC"),
            ],
            names: ["undated": ["PANO_7.JPG"]],
            exports: ["export": export("export", "DSCF7242.jpg", of: "DSCF7242.RAF")],
            calendar: calendar, locale: Locale(identifier: locale)
        )
    }

    private func found(_ words: String, _ choices: Set<PhotosChoice> = [], in search: PhotosSearch) -> [String] {
        search.find(words, choices: choices).map { search.entries[$0].id }
    }

    @Test func namesCaptionsAndKeywordsAreFound() throws {
        let search = try search()
        #expect(found("", in: search).count == 5)
        #expect(found("dscf7242", in: search) == ["export"])
        #expect(found("7242.raf", in: search) == ["export"])
        #expect(found("cafe", in: search) == ["captioned"])
        #expect(found("lisbon RIVER", in: search) == ["captioned"])
        #expect(found("lisbon clip", in: search).isEmpty)
        // Known only from the app's own records.
        #expect(found("pano", in: search) == ["undated"])
    }

    /// A year is a date and can be part of a name too.
    @Test func datesAreFound() throws {
        let search = try search()
        #expect(found("2025", in: search) == ["captioned", "clip", "numbered"])
        #expect(found("august", in: search) == ["captioned", "numbered"])
        #expect(found("aug 2025", in: search) == ["captioned", "numbered"])
        #expect(found("August 2025 img_0001", in: search) == ["captioned"])
        for word in ["2025-08", "2025/08", "08/2025", "8.2025", "2025-08-04", "2025/8/4"] {
            #expect(found(word, in: search) == ["captioned"], "\(word)")
        }
        #expect(found("2025-08-05", in: search).isEmpty)
        #expect(found("2025-13", in: search).isEmpty)
    }

    @Test func aWordThatOnlyStartsLikeADateIsAWord() throws {
        let search = try search()
        #expect(search.date("au") == nil)
        #expect(search.date("4/8/2025") == nil)
        #expect(search.date("202") == nil)
        #expect(search.date("img_2025") == nil)
        #expect(search.date("-") == nil)
        #expect(search.date("mar")?.months == [3])
        #expect(search.date("may")?.months == [5])
    }

    @Test func monthsAreFoundInTheUsersLanguageAndEnglish() throws {
        let search = try search(locale: "nl_NL")
        #expect(found("augustus", in: search) == ["captioned", "numbered"])
        #expect(found("august", in: search) == ["captioned", "numbered"])
        #expect(found("mei", in: search) == ["clip"])
    }

    @Test func choicesNarrowTheWordsAndEachOther() throws {
        let search = try search()
        #expect(found("", [.favorites], in: search) == ["captioned"])
        #expect(found("2025", [.videos], in: search) == ["clip"])
        #expect(found("", [.videos, .favorites], in: search).isEmpty)
        #expect(PhotosChoice.exports.toggled(in: [.notImported, .favorites]) == [.exports, .favorites])
        #expect(PhotosChoice.notImported.toggled(in: [.exports]) == [.notImported])
        #expect(PhotosChoice.videos.toggled(in: [.videos]).isEmpty)
    }

    /// As the main view's Not Imported has it.
    @Test func notImportedIsWhatTheArchiveLacks() throws {
        var still = PhotosArchiveState()
        still.originals = [.photo, .liveMovie]
        still.kinds = [.photo]
        var raw = PhotosArchiveState()
        raw.originals = [.photo, .alternatePhoto]
        raw.kinds = [.alternatePhoto]
        raw.rawKinds = [.alternatePhoto]
        var rules = PhotosArchiveRules(archive: ["live": still, "pair": raw], exports: ["export": export("export", "a.jpg", of: "a.RAF")])
        let search = PhotosSearch(
            [try entry("export", nil), try entry("live", nil, live: true), try entry("pair", nil), try entry("new", nil)], words: [:]
        )
        func ids(_ choice: PhotosChoice) -> [String] { search.find("", choices: [choice], rules: rules).map { search.entries[$0].id } }
        #expect(ids(.notImported) == ["new"])
        #expect(ids(.exports) == ["export"])
        rules.needsLiveMovie = true
        #expect(ids(.notImported) == ["live", "new"])
        rules.needsRendered = true
        #expect(ids(.notImported) == ["live", "pair", "new"])
    }

    @Test func theStoreKnowsTheNamesOfWhatCameFromPhotos() async throws {
        let scratch = try Scratch()
        var library = PhotosImporterTests.Library()
        let still = try Fixture.jpeg(at: scratch.path("phone/IMG_0001.JPG"))
        try library.add("A", created: nil, [(.photo, "IMG_0001.JPG", still)])
        let store = try LibraryStore()
        _ = await PhotosImporter(store: store).run(
            [library.plan("A")], reader: library.reader, primary: Destination(root: try scratch.folder("ssd")), backup: nil
        ) { _ in }
        #expect(try store.photosFileNames() == ["A": ["IMG_0001.JPG"]])
    }
}
