import Foundation
import GRDB
import Testing
@testable import PhotoLibrarianCore

/// What a Lightroom Classic catalog holds, read from a copy for All Photos.
struct LightroomTests {
    /// A catalog with the tables and columns Lightroom Classic 13 has, and only those this reads.
    private struct FakeCatalog {
        let url: URL
        let queue: DatabaseQueue

        init(at url: URL) throws {
            self.url = url
            queue = try DatabaseQueue(path: url.path(percentEncoded: false))
            // Lightroom keeps its catalogs in WAL mode, which a read-only connection can't open.
            try queue.writeWithoutTransaction { db in try db.execute(sql: "PRAGMA journal_mode = WAL") }
            try queue.write { db in
                try db.execute(sql: """
                    CREATE TABLE AgLibraryRootFolder (id_local INTEGER PRIMARY KEY, absolutePath TEXT, name TEXT);
                    CREATE TABLE AgLibraryFolder (id_local INTEGER PRIMARY KEY, pathFromRoot TEXT, rootFolder INTEGER);
                    CREATE TABLE AgLibraryFile (id_local INTEGER PRIMARY KEY, baseName TEXT, extension TEXT, folder INTEGER,
                        sidecarExtensions TEXT);
                    CREATE TABLE Adobe_images (id_local INTEGER PRIMARY KEY, rootFile INTEGER, masterImage INTEGER,
                        rating REAL, pick REAL, colorLabels TEXT, captureTime TEXT);
                    CREATE TABLE AgLibraryKeyword (id_local INTEGER PRIMARY KEY, name TEXT, parent INTEGER);
                    CREATE TABLE AgLibraryKeywordImage (id_local INTEGER PRIMARY KEY, image INTEGER, tag INTEGER);
                    CREATE TABLE AgLibraryCollection (id_local INTEGER PRIMARY KEY, name TEXT, creationId TEXT);
                    CREATE TABLE AgLibraryCollectionImage (id_local INTEGER PRIMARY KEY, collection INTEGER, image INTEGER);
                    CREATE TABLE AgLibraryIPTC (id_local INTEGER PRIMARY KEY, image INTEGER, caption TEXT);
                    INSERT INTO AgLibraryKeyword VALUES (1, NULL, NULL), (2, 'portugal', 1), (3, 'lisbon', 2), (4, 'tram', 1);
                    INSERT INTO AgLibraryCollection VALUES (1, 'Trams', 'com.adobe.ag.library.collection'),
                        (2, 'Five Stars', 'com.adobe.ag.library.smart_collection');
                    """)
            }
        }

        /// A photo at `root` + `folder` + `name`; returns its image's id.
        @discardableResult
        func add(
            root: String, folder: String, name: String, id: Int64, rating: Double? = nil, pick: Double = 0,
            label: String = "", taken: String = "2024-05-03T10:00:00.25", master: Int64? = nil,
            keywords: [Int64] = [], collections: [Int64] = [], caption: String? = nil, sidecars: String = ""
        ) throws -> Int64 {
            try queue.write { db in
                let base = (name as NSString).deletingPathExtension
                let ext = (name as NSString).pathExtension
                try db.execute(sql: "INSERT OR IGNORE INTO AgLibraryRootFolder VALUES (?, ?, 'root')", arguments: [id, root])
                try db.execute(sql: "INSERT INTO AgLibraryFolder VALUES (?, ?, ?)", arguments: [id, folder, id])
                if master == nil {
                    try db.execute(sql: "INSERT INTO AgLibraryFile VALUES (?, ?, ?, ?, ?)", arguments: [id, base, ext, id, sidecars])
                }
                try db.execute(
                    sql: "INSERT INTO Adobe_images VALUES (?, ?, ?, ?, ?, ?, ?)",
                    arguments: [id, master ?? id, master, rating, pick, label, taken]
                )
                for keyword in keywords {
                    try db.execute(sql: "INSERT INTO AgLibraryKeywordImage (image, tag) VALUES (?, ?)", arguments: [id, keyword])
                }
                for collection in collections {
                    try db.execute(sql: "INSERT INTO AgLibraryCollectionImage (collection, image) VALUES (?, ?)", arguments: [collection, id])
                }
                if let caption {
                    try db.execute(sql: "INSERT INTO AgLibraryIPTC (image, caption) VALUES (?, ?)", arguments: [id, caption])
                }
            }
            return id
        }

        func close() throws { try queue.close() }
    }

    @Test func readsFlagsStarsLabelsKeywordsCollectionsAndCaptions() async throws {
        let scratch = try Scratch()
        let catalog = try FakeCatalog(at: scratch.path("Catalog.lrcat"))
        try catalog.add(
            root: "/Volumes/SSD/pictures/", folder: "2024/05/03/", name: "DSCF0001.RAF", id: 10, rating: 5, pick: 1,
            label: "Red", keywords: [3], collections: [1, 2], caption: "Tram 28", sidecars: "JPG"
        )
        // A virtual copy: its keyword comes along; its stars don't.
        try catalog.add(root: "/Volumes/SSD/pictures/", folder: "", name: "", id: 11, rating: 1, master: 10, keywords: [4])
        try catalog.add(root: "/Volumes/SSD/pictures/", folder: "2024/05/04/", name: "DSCF0002.RAF", id: 12, pick: -1)
        try catalog.close()

        let photos = try await LightroomCatalog.read(catalog.url, copyingInto: scratch.path("copies"))
            .sorted { $0.path < $1.path }

        #expect(photos.map(\.path) == ["/Volumes/SSD/pictures/2024/05/03/DSCF0001.RAF", "/Volumes/SSD/pictures/2024/05/04/DSCF0002.RAF"])
        let first = photos[0]
        #expect(first.rating == 5)
        #expect(first.pick == 1)
        #expect(first.label == "Red")
        // Every keyword above one comes with it; smart collections don't.
        #expect(first.keywords == ["lisbon", "portugal", "tram"])
        #expect(first.collections == ["Trams"])
        #expect(first.caption == "Tram 28")
        #expect(first.capture == "2024-05-03 10:00:00")
        #expect(photos[1].pick == -1)
        #expect(photos[1].rating == nil)
        #expect(photos[1].label == nil)
        // The copy is gone; the catalog is as it was.
        #expect(try FileManager.default.contentsOfDirectory(atPath: scratch.path("copies").path(percentEncoded: false)).isEmpty)
    }

    /// Lightroom has a catalog open while its lock file or write-ahead log has anything in it:
    /// a copy then could be torn.
    @Test func leavesACatalogLightroomHasOpenAlone() async throws {
        let scratch = try Scratch()
        let catalog = try FakeCatalog(at: scratch.path("Catalog.lrcat"))
        try catalog.add(root: "/x/", folder: "", name: "a.jpg", id: 1)
        try catalog.close()
        let lock = scratch.path("Catalog.lrcat.lock")

        try Data().write(to: lock)
        guard case .closed = LightroomCatalog.state(of: catalog.url) else {
            Issue.record("An empty lock file is a catalog that was closed")
            return
        }
        try Data("open".utf8).write(to: lock)
        #expect(LightroomCatalog.state(of: catalog.url) == .inUse)
        await #expect(throws: LightroomCatalog.ReadError.inUse) {
            try await LightroomCatalog.read(catalog.url, copyingInto: scratch.path("copies"))
        }
        #expect(LightroomCatalog.state(of: scratch.path("None.lrcat")) == .missing)
    }

    @Test func refusesSomethingThatIsntACatalog() async throws {
        let scratch = try Scratch()
        let other = scratch.path("Other.lrcat")
        let queue = try DatabaseQueue(path: other.path(percentEncoded: false))
        try await queue.write { db in try db.execute(sql: "CREATE TABLE notes (text TEXT)") }
        try queue.close()

        await #expect(throws: LightroomCatalog.ReadError.self) {
            try await LightroomCatalog.read(other, copyingInto: scratch.path("copies"))
        }
    }

    /// Items find what Lightroom says about them by any copy's path, or by name and time when
    /// Lightroom has the photo somewhere the library doesn't look.
    @Test func libraryItemsCarryWhatLightroomSays() async throws {
        let scratch = try Scratch()
        let ssd = try scratch.folder("ssd")
        let nas = try scratch.folder("nas")
        try Fixture.bytes(4096, at: ssd.appending(path: "2024/05/03/DSCF0001.RAF"))
        try Fixture.jpeg(at: ssd.appending(path: "2024/05/03/DSCF0001.JPG"), taken: "2024:05:03 10:00:00", shade: 0.1)
        try Fixture.jpeg(at: nas.appending(path: "2015/01/01/IMG_0001.JPG"), taken: "2015:01:01 12:00:00", shade: 0.2)
        try Fixture.jpeg(at: nas.appending(path: "2015/01/02/IMG_0002.JPG"), taken: "2015:01:02 12:00:00", shade: 0.3)
        let index = try LibraryIndex()
        await LibraryScanner(index: index).scan([ssd, nas])

        let photos = [
            LightroomPhoto(
                path: ssd.appending(path: "2024/05/03/DSCF0001.RAF").path(percentEncoded: false), name: "DSCF0001.RAF",
                capture: "2024-05-03 10:00:00", rating: 4, pick: 1, label: nil, keywords: ["lisbon", "portugal"],
                collections: ["Trams"], caption: nil
            ),
            // Lightroom has it in ~/Pictures; the library's copy is on the NAS.
            LightroomPhoto(
                path: "/Users/someone/Pictures/2015/01/01/IMG_0001.JPG", name: "IMG_0001.JPG",
                capture: "2015-01-01 12:00:00", rating: nil, pick: 0, label: "Red", keywords: [],
                collections: [], caption: "New Year"
            ),
        ]
        try index.replaceLightroom(LightroomCatalogRecord(path: "/c.lrcat", size: 1, modified: 1, photos: 2), photos: photos)
        let roots = [LibraryRoot(path: ssd.folderKey, name: "SSD"), LibraryRoot(path: nas.folderKey, name: "NAS")]
        let catalog = LibraryCatalog(
            rows: try index.catalogRows(under: roots.map(\.path)), roots: roots, lightroom: try index.lightroomPhotos()
        )

        #expect(catalog.hasLightroom)
        #expect(catalog.items.map { $0.lightroom?.name } == ["DSCF0001.RAF", nil, "IMG_0001.JPG"])
        let all = catalog.apply(LibraryFilter())
        #expect(counts(all, .flag) == ["picked": 1, "": 1])
        #expect(counts(all, .rating) == ["4": 1, "0": 1])
        #expect(counts(all, .keyword) == ["lisbon": 1, "portugal": 1, "": 1])
        #expect(counts(all, .label) == ["": 1, "Red": 1])
        #expect(titles(all, .rating) == ["★★★★", "Unrated"])

        // Something Lightroom doesn't have isn't unflagged: it has no flag at all.
        #expect(catalog.apply(LibraryFilter(selected: [.flag: [""]])).items.map(\.name) == ["IMG_0001"])
        #expect(catalog.apply(LibraryFilter(selected: [.keyword: ["portugal"]])).items.map(\.name) == ["DSCF0001"])
        #expect(catalog.apply(LibraryFilter(text: "new year")).items.map(\.name) == ["IMG_0001"])
        #expect(catalog.apply(LibraryFilter(text: "trams")).items.map(\.name) == ["DSCF0001"])

        try index.forgetLightroom()
        #expect(try index.lightroomCatalog() == nil)
        #expect(try index.lightroomPhotos().isEmpty)
    }

    /// With "Treat JPEG files next to raw files as separate photos", Lightroom has a pair as two
    /// photos, and the flag or stars can be on the JPEG. The item has them whichever it is.
    @Test func aPairLightroomKeepsAsTwoPhotosIsOneItemWithBothsMarks() async throws {
        let scratch = try Scratch()
        let ssd = try scratch.folder("ssd")
        try Fixture.bytes(4096, at: ssd.appending(path: "2024/05/11/DSCF1419.RAF"))
        try Fixture.jpeg(at: ssd.appending(path: "2024/05/11/DSCF1419.JPG"), taken: "2024:05:11 10:00:00")
        let index = try LibraryIndex()
        await LibraryScanner(index: index).scan([ssd])
        func photo(_ name: String, rating: Int?, pick: Int, keywords: [String]) -> LightroomPhoto {
            LightroomPhoto(
                path: ssd.appending(path: "2024/05/11/\(name)").path(percentEncoded: false), name: name,
                capture: "2024-05-11 10:00:00", rating: rating, pick: pick, label: nil, keywords: keywords,
                collections: [], caption: nil
            )
        }
        let photos = [
            photo("DSCF1419.RAF", rating: nil, pick: 0, keywords: ["edited"]),
            photo("DSCF1419.JPG", rating: 4, pick: 1, keywords: ["beach"]),
        ]
        let roots = [LibraryRoot(path: ssd.folderKey, name: "SSD")]

        let stacked = LibraryCatalog(rows: try index.catalogRows(under: [ssd.folderKey]), roots: roots, lightroom: photos)
        let item = try #require(stacked.items.first)
        #expect(stacked.items.count == 1)
        #expect(item.lightroom?.pick == 1)
        #expect(item.lightroom?.rating == 4)
        #expect(item.lightroom?.keywords == ["beach", "edited"])
        #expect(item.lightroom?.name == "DSCF1419.RAF")

        // Unstacked, each file is an item, with its own.
        let unstacked = LibraryCatalog(
            rows: try index.catalogRows(under: [ssd.folderKey]), roots: roots, stacked: false, lightroom: photos
        )
        #expect(Set(unstacked.items.map { "\($0.types[0]):\($0.lightroom?.pick ?? -9)" }) == ["RAF:0", "JPEG:1"])
    }

    @Test func readsLightroomsCaptureTimesAsTheWallClock() {
        #expect(LightroomCatalog.wallClock("2024-05-03T10:00:00.25") == "2024-05-03 10:00:00")
        #expect(LightroomCatalog.wallClock("2024-05-03T23:30:12+09:00") == "2024-05-03 23:30:12")
        #expect(LightroomCatalog.wallClock("2024-05-03") == "2024-05-03 00:00:00")
        #expect(LightroomCatalog.wallClock("") == nil)
    }

    private func counts(_ result: LibraryCatalog.Result, _ facet: LibraryFacet) -> [String: Int] {
        Dictionary(uniqueKeysWithValues: (result.facets[facet] ?? []).map { ($0.value, $0.count) })
    }

    private func titles(_ result: LibraryCatalog.Result, _ facet: LibraryFacet) -> [String] {
        (result.facets[facet] ?? []).map(\.title)
    }
}
