import CoreGraphics
import CoreText
import Foundation
import Synchronization
import Testing
@testable import PhotoLibrarianCore

/// What's in a photo: looked at once per content, from cached thumbnails and never an
/// original, and kept as it goes.
struct AnalysisTests {
    /// Photos on two drives, an index of them, and a thumbnail cache.
    private struct Library {
        let scratch: Scratch
        let ssd: URL
        let nas: URL
        let index: LibraryIndex
        let cache: ThumbnailCache

        init() throws {
            scratch = try Scratch()
            ssd = try scratch.folder("ssd")
            nas = try scratch.folder("nas")
            index = try LibraryIndex()
            cache = try ThumbnailCache(root: scratch.path("thumbnails"))
        }

        var roots: [String] { [ssd.folderKey, nas.folderKey] }

        func scan() async { _ = await LibraryScanner(index: index).scan([ssd, nas]) }

        /// As a grid does when it shows a file.
        func cacheThumbnail(of url: URL) async throws {
            let file = try #require(try index.files(inFolder: url.deletingLastPathComponent().folderKey)
                .first { $0.name == url.lastPathComponent })
            let key = try #require(ThumbnailKey(CardFile(file), maxPixelSize: AnalysisPass.thumbnailSize))
            await cache.write(Thumbnail(cgImage: Picture.shapes(seed: 1, width: 96, height: 64)), for: key)
        }

        /// `count` photos on the SSD, a day apart, each with its thumbnail.
        func fill(_ count: Int) async throws {
            for index in 1...count { try photo(index) }
            await scan()
            for index in 1...count { try await cacheThumbnail(of: url(index)) }
        }

        func url(_ index: Int) -> URL { ssd.appending(path: String(format: "DSCF%04d.JPG", index)) }

        @discardableResult
        func photo(_ index: Int) throws -> URL {
            try Fixture.jpeg(
                at: url(index), taken: String(format: "2026:09:%02d 10:00:00", index), shade: CGFloat(index) / 40
            )
        }

        func pass(version: Int = 1, _ looked: Looked, fails: Bool = false) -> AnalysisPass {
            AnalysisPass(index: index, cache: cache, version: version, rest: 0) { _, fingerprint in
                looked.add(fingerprint)
                if fails { throw CocoaError(.featureUnsupported) }
                return Self.result(fingerprint, version: version)
            }
        }

        static func result(
            _ fingerprint: String, version: Int = 1, subjects: [String] = ["dog"], text: String = "",
            isUtility: Bool = false, vector: [Float] = [1, 0]
        ) -> PhotoAnalyzer.Result {
            PhotoAnalyzer.Result(
                analysis: PhotoAnalysis(
                    fingerprint: fingerprint, version: version, subjects: subjects, text: text, isUtility: isUtility, score: 0
                ),
                print: FeaturePrint(fingerprint: fingerprint, version: version, vector: vector)
            )
        }

        func save(_ result: PhotoAnalyzer.Result) throws { try index.save(result.analysis, print: result.print) }

        func catalog(stacked: Bool = true) throws -> LibraryCatalog {
            LibraryCatalog(
                rows: try index.catalogRows(under: roots), roots: roots.map { LibraryRoot(path: $0, name: $0) },
                stacked: stacked, analyses: try index.analyses()
            )
        }
    }

    /// Which photos were looked at, in order.
    private final class Looked: Sendable {
        private let fingerprints = Mutex<[String]>([])
        func add(_ fingerprint: String) { fingerprints.withLock { $0.append(fingerprint) } }
        var all: [String] { fingerprints.withLock { $0 } }
    }

    // MARK: The pass

    @Test func eachContentIsLookedAtOnceWhateverItsCopies() async throws {
        let library = try Library()
        let photo = try library.photo(1)
        let copy = library.nas.appending(path: "DSCF0001.JPG")
        try FileManager.default.copyItem(at: photo, to: copy)
        await library.scan()
        // Only the NAS's copy has been shown: its thumbnail does for both.
        try await library.cacheThumbnail(of: copy)
        let looked = Looked()

        let report = try await library.pass(looked).run(under: library.roots)
        let again = try await library.pass(looked).run(under: library.roots)

        #expect(report.analysed == 1)
        #expect(report.waiting == 0)
        #expect(again.analysed == 0)
        #expect(looked.all.count == 1)
    }

    /// The pass runs on the cache alone: the originals can be gone, and one that has no
    /// thumbnail waits instead of being read.
    @Test func readsThumbnailsAndNeverAnOriginal() async throws {
        let library = try Library()
        try await library.fill(2)
        try library.photo(3)
        await library.scan()
        try FileManager.default.removeItem(at: library.ssd)
        let looked = Looked()

        let report = try await library.pass(looked).run(under: library.roots)
        let coverage = try await library.pass(looked).coverage(under: library.roots)

        #expect(report.analysed == 2)
        #expect(report.waiting == 1)
        #expect(report.failed == 0)
        #expect(coverage.photos == 3)
        #expect(coverage.analysed == 2)
        #expect(coverage.waiting == 1)
    }

    @Test func aRawStandsForItsJPEG() async throws {
        let library = try Library()
        try library.photo(1)
        let raw = try Fixture.bytes(4096, at: library.ssd.appending(path: "DSCF0001.RAF"))
        await library.scan()
        try await library.cacheThumbnail(of: raw)
        let looked = Looked()

        let report = try await library.pass(looked).run(under: library.roots)

        #expect(report.analysed == 1)
        #expect(report.waiting == 0)
        #expect(try library.catalog().items.map { $0.analysis?.subjects } == [["dog"]])
        // Unstacked, the JPEG still is what its RAW is of.
        #expect(try library.catalog(stacked: false).items.map { $0.analysis?.subjects } == [["dog"], ["dog"]])
    }

    @Test func videosAreLeftOut() async throws {
        let library = try Library()
        let movie = try Fixture.bytes(4096, at: library.ssd.appending(path: "DSCF0002.MOV"))
        await library.scan()
        try await library.cacheThumbnail(of: movie)

        let report = try await library.pass(Looked()).run(under: library.roots)

        #expect(report == AnalysisPass.Report())
    }

    /// Stopped part way, the next pass does the rest and nothing twice. Newest first.
    @Test func aStoppedPassGoesOnWhereItWas() async throws {
        let library = try Library()
        try await library.fill(5)
        let looked = Looked()
        let pass = library.pass(looked)
        let roots = library.roots

        let first = try await Task {
            try await pass.run(under: roots, hold: {
                if looked.all.count == 2 { withUnsafeCurrentTask { $0?.cancel() } }
            })
        }.value
        let second = try await pass.run(under: roots)

        #expect(first.cancelled)
        #expect(first.analysed == 2)
        #expect(second.analysed == 3)
        #expect(Set(looked.all).count == 5)
        #expect(looked.all.count == 5)
        let newestFirst = try library.catalog().items.map(\.id)
        #expect(looked.all == newestFirst)
    }

    @Test func aNewVersionLooksAgainAndKeepsTheOldUntilThen() async throws {
        let library = try Library()
        try await library.fill(3)
        _ = try await library.pass(Looked()).run(under: library.roots)

        let changed = library.pass(version: 2, Looked())
        #expect(try await changed.coverage(under: library.roots).ready == 3)
        #expect(try library.index.analyses().count == 3)
        #expect(try await changed.run(under: library.roots).analysed == 3)
        #expect(try library.index.analyses().values.allSatisfy { $0.version == 2 })

        // Asked for by hand: the same again.
        try library.index.markAnalysesStale()
        #expect(try await changed.run(under: library.roots).analysed == 3)
    }

    @Test func aPhotoThatFailsIsTriedAgainAndManyInARowEndThePass() async throws {
        let library = try Library()
        try await library.fill(12)

        let looked = Looked()
        let failed = try await library.pass(looked, fails: true).run(under: library.roots)
        let next = try await library.pass(Looked()).run(under: library.roots)

        #expect(failed.gaveUp)
        #expect(failed.failed == AnalysisPass.failuresInARow)
        #expect(looked.all.count == AnalysisPass.failuresInARow)
        #expect(next.analysed == 12)
    }

    @Test func whatLeavesTheLibraryIsForgotten() async throws {
        let library = try Library()
        try await library.fill(2)
        _ = try await library.pass(Looked()).run(under: library.roots)
        let gone = try #require(try library.index.files(inFolder: library.ssd.folderKey).first { $0.name == "DSCF0001.JPG" })
        try FileManager.default.removeItem(at: library.url(1))
        await library.scan()
        try library.index.prune(keeping: library.roots)

        #expect(try library.index.analyses().count == 1)
        #expect(try library.index.featurePrint(gone.fingerprint) == nil)
        // Finished after its photo went: not kept.
        try library.save(Library.result(gone.fingerprint))
        #expect(try library.index.analyses()[gone.fingerprint] == nil)
    }

    /// Going through every thumbnail doesn't make them all look recently used.
    @Test func thePassLeavesWhatWasLastUsedAlone() async throws {
        let library = try Library()
        try await library.fill(1)
        let file = try #require(try library.index.files(inFolder: library.ssd.folderKey).first)
        let key = try #require(ThumbnailKey(CardFile(file), maxPixelSize: AnalysisPass.thumbnailSize))
        let thumbnail = library.cache.file(key, "jpg")
        let used = try Fixture.date("2026-01-01T10:00:00Z")
        try FileManager.default.setAttributes([.modificationDate: used], ofItemAtPath: thumbnail.path(percentEncoded: false))

        _ = try await library.pass(Looked()).run(under: library.roots)

        #expect(try Fixture.modificationDate(of: thumbnail) == used)
    }

    // MARK: Finding

    @Test func subjectsNarrowAndWordsFindWhatsInAPhoto() async throws {
        let library = try Library()
        for index in 1...4 { try library.photo(index) }
        await library.scan()
        let files = Dictionary(try library.index.files(inFolder: library.ssd.folderKey).map { ($0.name, $0.fingerprint) }) { a, _ in a }
        let ids = try (1...4).map { try #require(files[String(format: "DSCF%04d.JPG", $0)]) }
        try library.save(Library.result(ids[0], subjects: ["blue sky", "dog"]))
        try library.save(Library.result(ids[1], subjects: ["document"], text: "Padaria Central\nTotal 4,20", isUtility: true))
        try library.save(Library.result(ids[2], subjects: []))
        let catalog = try library.catalog()

        func found(_ filter: LibraryFilter) -> [String] { catalog.apply(filter).items.map(\.name) }
        #expect(catalog.analysedItems == 3)
        #expect(found(LibraryFilter(selected: [.subject: ["dog"]])) == ["DSCF0001"])
        #expect(found(LibraryFilter(selected: [.subject: [LibraryFacet.utility]])) == ["DSCF0002"])
        #expect(found(LibraryFilter(selected: [.subject: [""]])) == ["DSCF0003"])
        #expect(found(LibraryFilter(text: "sky")) == ["DSCF0001"])
        #expect(found(LibraryFilter(text: "padaria 4,20")) == ["DSCF0002"])
        let titles = catalog.apply(LibraryFilter()).facets[.subject]?.map(\.title)
        #expect(titles.map(Set.init) == ["Blue sky", "Dog", "Document", "Screenshots & Receipts", "Nothing Recognised"])
        #expect(titles?.last == "Nothing Recognised")
    }

    @Test func similarPhotosComeNearestFirst() async throws {
        let library = try Library()
        for index in 1...4 { try library.photo(index) }
        await library.scan()
        let items = try library.catalog().items
        let vectors: [[Float]] = [[1, 0], [0, 1], [0.9, 0.1], [0.5, 0.5]]
        for (item, vector) in zip(items, vectors) { try library.save(Library.result(item.id, vector: vector)) }
        let print = try #require(try library.index.featurePrint(items[0].id))

        let near = try library.index.similar(to: print, limit: 3)
        let similar = LibraryFilter.Similar(id: items[0].id, name: items[0].name, photos: near)
        let found = try library.catalog().apply(LibraryFilter(similar: similar)).items

        #expect(near.map(\.fingerprint) == [items[0].id, items[2].id, items[3].id])
        #expect(near[0].distance < 0.001)
        #expect(found.map(\.id) == [items[0].id, items[2].id, items[3].id])
        // Another version's prints aren't comparable.
        try library.save(Library.result(items[2].id, version: 2, vector: vectors[2]))
        #expect(try library.index.similar(to: print, limit: 3).map(\.fingerprint) == [items[0].id, items[3].id, items[1].id])
    }

    @Test func printsKeepTheirDistances() {
        let a: [Float] = (0..<768).map { sin(Float($0)) }
        let b: [Float] = (0..<768).map { sin(Float($0) * 1.01) }
        func unit(_ vector: [Float]) -> [Float] {
            let length = vector.reduce(0) { $0 + $1 * $1 }.squareRoot()
            return vector.map { $0 / length }
        }
        let exact = zip(unit(a), unit(b)).reduce(Float(0)) { $0 + ($1.0 - $1.1) * ($1.0 - $1.1) }.squareRoot()
        let kept = FeaturePrint(fingerprint: "a", vector: a).distance(to: FeaturePrint(fingerprint: "b", vector: b))

        #expect(abs(kept - exact) < 0.001)
        #expect(FeaturePrint(fingerprint: "a", vector: a).data.count == 768 * 2)
    }

    // MARK: Vision itself, on drawn pictures

    @Test func visionReadsTextAndTellsPicturesApart() async throws {
        let sign = try await PhotoAnalyzer.analyse(Thumbnail(cgImage: Picture.sign("PADARIA CENTRAL")), fingerprint: "sign")
        let shapes = try await PhotoAnalyzer.analyse(Thumbnail(cgImage: Picture.shapes(seed: 3)), fingerprint: "shapes")
        let nearly = try await PhotoAnalyzer.analyse(Thumbnail(cgImage: Picture.shapes(seed: 3, brighter: 0.03)), fingerprint: "nearly")

        #expect(sign.analysis.text.uppercased().contains("PADARIA"))
        #expect(shapes.analysis.text.isEmpty)
        #expect(shapes.print.distance(to: nearly.print) < shapes.print.distance(to: sign.print))
    }

    /// The whole way, with Vision itself: photos on a drive, their thumbnails, the pass, and
    /// finding them by the words in them and by what they look like.
    @Test func aPassWithVisionMakesPhotosFindable() async throws {
        let library = try Library()
        for index in 1...3 { try library.photo(index) }
        await library.scan()
        let pictures = [Picture.sign("PADARIA CENTRAL"), Picture.shapes(seed: 5), Picture.shapes(seed: 5, brighter: 0.03)]
        for (index, picture) in pictures.enumerated() {
            let file = try #require(try library.index.files(inFolder: library.ssd.folderKey)
                .first { $0.name == library.url(index + 1).lastPathComponent })
            let key = try #require(ThumbnailKey(CardFile(file), maxPixelSize: AnalysisPass.thumbnailSize))
            await library.cache.write(Thumbnail(cgImage: picture), for: key)
        }

        let report = try await AnalysisPass(index: library.index, cache: library.cache).run(under: library.roots)
        let catalog = try library.catalog()
        let shapes = try #require(catalog.items.first { $0.name == "DSCF0002" })
        let print = try #require(try library.index.featurePrint(shapes.id))
        let similar = LibraryFilter.Similar(
            id: shapes.id, name: shapes.name, photos: try library.index.similar(to: print, limit: 2)
        )

        #expect(report.analysed == 3)
        #expect(report.failed == 0)
        #expect(catalog.apply(LibraryFilter(text: "padaria")).items.map(\.name) == ["DSCF0001"])
        #expect(catalog.apply(LibraryFilter(similar: similar)).items.map(\.name) == ["DSCF0002", "DSCF0003"])
    }

    /// How long a photo takes, on this Mac: `PL_MEASURE_VISION=40 swift test --filter measure`.
    /// Drawn pictures, not photos: it says what the pass costs, not what it finds.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["PL_MEASURE_VISION"] != nil))
    func measureVision() async throws {
        let count = Int(ProcessInfo.processInfo.environment["PL_MEASURE_VISION"] ?? "") ?? 40
        let pictures = (0..<count).map { index in
            Thumbnail(cgImage: index % 4 == 0 ? Picture.sign("Menu \(index) Café") : Picture.shapes(seed: UInt64(index)))
        }
        let clock = ContinuousClock()
        let first = try await clock.measure { _ = try await PhotoAnalyzer.analyse(pictures[0], fingerprint: "0") }
        var times: [Duration] = []
        for (index, picture) in pictures.enumerated() {
            times.append(try await clock.measure { _ = try await PhotoAnalyzer.analyse(picture, fingerprint: "\(index)") })
        }
        times.sort()
        let mean = times.reduce(.zero, +) / count
        print("VISION first \(first), then \(count): mean \(mean), median \(times[count / 2]), slowest \(times[count - 1])")

        // Finding what's similar, among as many prints as a big library has.
        let index = try LibraryIndex()
        let vector: [Float] = (0..<768).map { sin(Float($0)) }
        try await index.db.write { db in
            for number in 0..<31_000 {
                try FeaturePrint(fingerprint: "\(number)", vector: vector.map { $0 + Float(number % 97) / 97 }).insert(db)
            }
        }
        let wanted = FeaturePrint(fingerprint: "0", vector: vector)
        let search = try clock.measure { _ = try index.similar(to: wanted, limit: 100) }
        print("SIMILAR among 31000: \(search)")
    }
}

/// Pictures drawn for the tests, the size a thumbnail is.
enum Picture {
    static func canvas(_ width: Int, _ height: Int) -> CGContext {
        CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
    }

    /// Overlapping circles, different for every seed.
    static func shapes(seed: UInt64, width: Int = 640, height: Int = 427, brighter: CGFloat = 0) -> CGImage {
        let context = canvas(width, height)
        var state = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        func next() -> CGFloat {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return CGFloat(state >> 40) / CGFloat(1 << 24)
        }
        context.setFillColor(CGColor(red: next(), green: next(), blue: next(), alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        for _ in 0..<60 {
            let size = next() * CGFloat(height) / 2
            context.setFillColor(CGColor(red: next() + brighter, green: next() + brighter, blue: next() + brighter, alpha: 0.8))
            context.fillEllipse(in: CGRect(x: next() * CGFloat(width), y: next() * CGFloat(height), width: size, height: size))
        }
        return context.makeImage()!
    }

    /// Dark letters on a light board.
    static func sign(_ text: String) -> CGImage {
        let context = canvas(640, 427)
        context.setFillColor(CGColor(red: 0.95, green: 0.94, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 640, height: 427))
        let font = CTFontCreateWithName("Helvetica" as CFString, 48, nil)
        let attributes = [
            kCTFontAttributeName: font, kCTForegroundColorAttributeName: CGColor(red: 0.1, green: 0.1, blue: 0.1, alpha: 1),
        ] as CFDictionary
        let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text as CFString, attributes))
        context.textPosition = CGPoint(x: 60, y: 200)
        CTLineDraw(line, context)
        return context.makeImage()!
    }
}
