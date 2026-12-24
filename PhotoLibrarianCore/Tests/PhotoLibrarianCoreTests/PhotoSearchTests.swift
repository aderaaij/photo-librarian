import CoreGraphics
import Foundation
import Testing
@testable import PhotoLibrarianCore

/// Photos by what's in them, in words: a vector per content, kept with the model that made it,
/// and every one compared. With a stand-in for the model (`ColourEncoder`): this is about
/// everything around it.
struct PhotoSearchTests {
    /// Photos on a drive, their index, and a thumbnail of one colour each.
    private struct Library {
        let scratch: Scratch
        let ssd: URL
        let index: LibraryIndex
        let cache: ThumbnailCache
        var roots: [String] { [ssd.folderKey] }

        static let red = CGColor(red: 0.85, green: 0.1, blue: 0.1, alpha: 1)
        static let blue = CGColor(red: 0.15, green: 0.3, blue: 0.85, alpha: 1)

        /// A photo per picture, a day apart, `DSCF0001` the oldest.
        init(_ pictures: [CGImage], indexPath: String? = nil) async throws {
            scratch = try Scratch()
            ssd = try scratch.folder("ssd")
            index = try indexPath.map { try LibraryIndex(path: $0) } ?? LibraryIndex()
            cache = try ThumbnailCache(root: scratch.path("thumbnails"))
            for number in 1...pictures.count {
                try Fixture.jpeg(
                    at: ssd.appending(path: Self.name(number) + ".JPG"),
                    taken: String(format: "2026:09:%02d 10:00:00", number), shade: CGFloat(number) / 40
                )
            }
            _ = await LibraryScanner(index: index).scan([ssd])
            for file in try index.files(inFolder: ssd.folderKey) {
                let number = try #require(Int(file.name.dropFirst(4).prefix(4)))
                let key = try #require(ThumbnailKey(CardFile(file), maxPixelSize: AnalysisPass.thumbnailSize))
                await cache.write(Thumbnail(cgImage: pictures[number - 1]), for: key)
            }
        }

        static func name(_ number: Int) -> String { String(format: "DSCF%04d", number) }

        func pass(_ encoder: any PhotoEncoder = ColourEncoder()) -> AnalysisPass {
            AnalysisPass(index: index, cache: cache, encoder: encoder, rest: 0)
        }

        func catalog() throws -> LibraryCatalog {
            LibraryCatalog(rows: try index.catalogRows(under: roots), roots: roots.map { LibraryRoot(path: $0, name: $0) })
        }

        func found(_ words: String, by encoder: any PhotoEncoder = ColourEncoder()) async throws -> [String] {
            let scores = try await PhotoSearch(index: index, encoder: encoder).matches(words)
            return try catalog().apply(LibraryFilter(described: .init(words: words, scores: scores))).items.map(\.name)
        }
    }

    /// The bottom `share` of it one colour, the rest another.
    private static func picture(_ colour: CGColor, over other: CGColor = Library.blue, share: CGFloat = 1) -> CGImage {
        let context = Picture.canvas(96, 64)
        context.setFillColor(other)
        context.fill(CGRect(x: 0, y: 0, width: 96, height: 64))
        context.setFillColor(colour)
        context.fill(CGRect(x: 0, y: 0, width: 96, height: 64 * share))
        return context.makeImage()!
    }

    /// Gives every photo the vector it's told to.
    private struct Broken: PhotoEncoder {
        let model = PhotoModel(id: "broken/1", cutOff: 0)
        let vector: [Float]
        func vector(of photo: Thumbnail) async throws -> [Float] { vector }
        func vector(of words: String) async throws -> [Float] { vector }
    }

    @Test func theBestMatchComesFirstWhateverItsDate() async throws {
        let library = try await Library([
            Self.picture(Library.red), Self.picture(Library.blue), Self.picture(Library.red, share: 0.6),
        ])
        #expect(try await library.pass().run(under: library.roots).analysed == 3)

        // All red, then mostly red; the blue one is below the cut-off. By date it's 3, 2, 1.
        #expect(try await library.found("something red") == ["DSCF0001", "DSCF0003"])
        #expect(try await library.found("blue").first == "DSCF0002")
    }

    @Test func aDescriptionNarrowsWithTheFacetsAndWords() async throws {
        let library = try await Library([Self.picture(Library.red), Self.picture(Library.red)])
        _ = try await library.pass().run(under: library.roots)
        let scores = try await PhotoSearch(index: library.index, encoder: ColourEncoder()).matches("red")
        let described = LibraryFilter.Described(words: "red", scores: scores)
        let catalog = try library.catalog()

        #expect(catalog.apply(LibraryFilter(text: "dscf0001", described: described)).items.map(\.name) == ["DSCF0001"])
        #expect(catalog.apply(LibraryFilter(selected: [.year: ["2024"]], described: described)).items.isEmpty)
        #expect(catalog.apply(LibraryFilter(described: described)).facets[.year]?.map(\.count) == [2])
        // As good a match: the newest first.
        #expect(catalog.apply(LibraryFilter(described: described)).items.map(\.name) == ["DSCF0002", "DSCF0001"])
        #expect(!LibraryFilter(described: described).isEmpty)
    }

    @Test func aStoppedPassGoesOnWhereItWas() async throws {
        let library = try await Library(Array(repeating: Self.picture(Library.red), count: 4))
        let (pass, roots, index) = (library.pass(), library.roots, library.index)

        let first = try await Task {
            try await pass.run(under: roots, hold: {
                let made = try? index.photoVectors(model: "colours/1").fingerprints.count
                if made == 1 { withUnsafeCurrentTask { $0?.cancel() } }
            })
        }.value

        #expect(first.cancelled)
        #expect(first.analysed == 1)
        #expect(try await pass.run(under: roots).analysed == 3)
        #expect(try await pass.run(under: roots).analysed == 0)
    }

    /// Another model's vectors are never compared with this one's, and are replaced as it goes.
    @Test func anotherModelMakesThemAgain() async throws {
        let library = try await Library([Self.picture(Library.red), Self.picture(Library.blue)])
        _ = try await library.pass().run(under: library.roots)
        let other = ColourEncoder(id: "colours/2")

        await #expect(throws: PhotoSearch.Problem.nothingToSearch) { try await library.found("red", by: other) }
        #expect(try await library.pass(other).coverage(under: library.roots).ready == 2)
        #expect(try await library.pass(other).run(under: library.roots).analysed == 2)
        #expect(try await library.found("red", by: other) == ["DSCF0001"])
        #expect(try library.index.photoVectors(model: "colours/1").fingerprints.isEmpty)
    }

    /// Vision's pass and this one each have their own work left.
    @Test func itDoesntCountAsVisionsPass() async throws {
        let library = try await Library([Self.picture(Library.red)])
        _ = try await library.pass().run(under: library.roots)

        #expect(try await AnalysisPass(index: library.index, cache: library.cache).coverage(under: library.roots).ready == 1)
        try library.index.markAnalysesStale()
        #expect(try await library.pass().coverage(under: library.roots).analysed == 1)
    }

    @Test func whatLeavesTheLibraryIsForgotten() async throws {
        let library = try await Library([Self.picture(Library.red), Self.picture(Library.red)])
        _ = try await library.pass().run(under: library.roots)
        try FileManager.default.removeItem(at: library.ssd.appending(path: "DSCF0001.JPG"))
        _ = await LibraryScanner(index: library.index).scan([library.ssd])
        try library.index.prune(keeping: library.roots)

        #expect(try library.index.photoVectors(model: "colours/1").fingerprints.count == 1)
        let gone = try #require(PhotoVector(fingerprint: "gone", model: "colours/1", vector: [1]))
        try library.index.save(gone)
        #expect(try library.index.photoVectors(model: "colours/1").fingerprints.count == 1)
    }

    /// New vectors are found once the search is told of them.
    @Test func newVectorsAreReadAfterForgetting() async throws {
        let library = try await Library([Self.picture(Library.red)])
        let search = PhotoSearch(index: library.index, encoder: ColourEncoder())
        await #expect(throws: PhotoSearch.Problem.nothingToSearch) { try await search.matches("red") }
        await #expect(throws: PhotoSearch.Problem.noWords) { try await search.matches("  ") }

        _ = try await library.pass().run(under: library.roots)
        await search.forget()

        #expect(try await search.matches("red").count == 1)
    }

    /// A model at half precision can overflow: that photo failed, and nothing of it is kept.
    @Test(arguments: [[Float.nan, 1], [0, 0], []]) func aVectorThatPointsNowhereIsAFailure(_ vector: [Float]) async throws {
        let library = try await Library([Self.picture(Library.red)])
        let report = try await library.pass(Broken(vector: vector)).run(under: library.roots)

        #expect(report.failed == 1)
        #expect(try library.index.photoVectors(model: "broken/1").fingerprints.isEmpty)
    }

    @Test func aQueryOfAnotherLengthIsRefused() async throws {
        let library = try await Library([Self.picture(Library.red)])
        _ = try await library.pass(Broken(vector: [1, 2, 3])).run(under: library.roots)
        let search = PhotoSearch(index: library.index, encoder: Broken(vector: [1, 2]))
        await #expect(throws: PhotoSearch.Problem.unusableVector) { try await search.matches("red") }
    }

    /// More than a block of them, and not a whole number of blocks: the same as working each out
    /// by hand.
    @Test func everyVectorIsScored() throws {
        func vector(_ seed: Int) -> [Float] { (0..<64).map { sin(Float(seed * 64 + $0) * 1.7) } }
        func unit(_ vector: [Float]) -> [Float] { UnitVector.scaled(vector, to: 1) }
        let kept = try (0..<600).map { seed in
            (fingerprint: "\(seed)", data: try #require(PhotoVector(fingerprint: "", model: "", vector: vector(seed))).data)
        }
        let vectors = PhotoVectors(kept)
        let query = vector(9999)
        let scores = try #require(vectors.scores(for: query))

        #expect(scores.count == 600)
        for (seed, score) in scores.enumerated() {
            let exact = zip(unit(vector(seed)), unit(query)).reduce(Float(0)) { $0 + $1.0 * $1.1 }
            #expect(abs(score - exact) < 0.001)
        }
    }

    /// An index from before there were vectors opens, and keeps what it had.
    @Test func anIndexFromBeforeGetsTheTable() async throws {
        let scratch = try Scratch()
        let path = scratch.path("Index.sqlite").path(percentEncoded: false)
        do {
            let index = try LibraryIndex(path: path)
            try await index.db.write { db in
                try db.execute(sql: "INSERT INTO root VALUES ('/a', '2026-01-01 00:00:00.000')")
                try db.execute(sql: "DROP TABLE photoVector; DELETE FROM grdb_migrations WHERE identifier LIKE 'v4%'")
            }
        }
        let index = try LibraryIndex(path: path)
        #expect(try index.roots().map(\.path) == ["/a"])
        #expect(try index.photoVectors(model: "colours/1").fingerprints.isEmpty)
    }

    /// How long finding takes in a big library: `PL_MEASURE_SEARCH=31000 swift test --filter
    /// measureSearch`, with `-c release -Xswiftc -enable-testing -Xswiftc -DDEBUG` for the app's speed.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["PL_MEASURE_SEARCH"] != nil), arguments: [512, 768])
    func measureSearch(length: Int) async throws {
        let count = Int(ProcessInfo.processInfo.environment["PL_MEASURE_SEARCH"] ?? "") ?? 31_000
        let scratch = try Scratch()
        let file = scratch.path("Index.sqlite")
        let index = try LibraryIndex(path: file.path(percentEncoded: false))
        try await index.db.write { db in
            var state: UInt64 = 1
            for number in 0..<count {
                let vector = (0..<length).map { _ in
                    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                    return Float(state >> 40) / Float(1 << 23) - 1
                }
                try PhotoVector(fingerprint: String(format: "%064d", number), model: "m", vector: vector)?.insert(db)
            }
        }
        let clock = ContinuousClock()
        var vectors = PhotoVectors([])
        let load = try clock.measure { vectors = try index.photoVectors(model: "m") }
        let query = (0..<length).map { cos(Float($0)) }
        var times: [Duration] = []
        for _ in 0..<50 { times.append(clock.measure { _ = vectors.scores(for: query) }) }
        times.sort()
        try await index.db.writeWithoutTransaction { db in _ = try db.checkpoint(.truncate) }
        let size = try FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))[.size] as? Int ?? 0
        print("SEARCH \(vectors.fingerprints.count) x \(length): read \(load), median \(times[25]), slowest \(times[49]), \(size / 1_000_000) MB on disk")
    }
}
