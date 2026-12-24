import CoreGraphics
import Foundation
import Synchronization
import Testing
@testable import PhotoLibrarianCore

/// The thumbnails the analysis waits for: made from the originals, which stay as they are.
struct ThumbnailPassTests {
    /// Photos on a disk and a share, an index of them, and a thumbnail cache.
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

        /// The share first, so that the order of the roots isn't what puts the disk before it.
        var roots: [String] { [nas.folderKey, ssd.folderKey] }

        func scan() async { _ = await LibraryScanner(index: index).scan([nas, ssd]) }

        /// Taken on `day` September.
        @discardableResult
        func photo(_ folder: URL, _ day: Int, _ name: String? = nil) throws -> URL {
            try Fixture.jpeg(
                at: folder.appending(path: name ?? String(format: "DSCF%04d.JPG", day)),
                taken: String(format: "2026:09:%02d 10:00:00", day), shade: CGFloat(day) / 40
            )
        }

        func analysis(_ version: Int = 1) -> AnalysisPass {
            AnalysisPass(index: index, cache: cache, version: version, rest: 0) { _, fingerprint in
                PhotoAnalyzer.Result(
                    analysis: PhotoAnalysis(fingerprint: fingerprint, version: version, subjects: [], text: "", isUtility: false, score: 0),
                    print: FeaturePrint(fingerprint: fingerprint, version: version, vector: [1, 0])
                )
            }
        }

        func pass(_ read: Read = Read(), budget: Int64 = 1 << 30) -> ThumbnailPass {
            let nas = nas.folderKey
            return ThumbnailPass(
                passes: [analysis()], cache: cache, budget: budget, rest: 0, isNetwork: { $0.folderKey == nas },
                make: { file in await read.make(file) }
            )
        }

        func file(_ url: URL) throws -> CardFile {
            CardFile(try #require(try index.files(inFolder: url.deletingLastPathComponent().folderKey)
                .first { $0.name == url.lastPathComponent }))
        }

        func key(_ url: URL) throws -> ThumbnailKey {
            try #require(ThumbnailKey(try file(url), maxPixelSize: AnalysisPass.thumbnailSize))
        }
    }

    /// Which files were read, in order, and which ones can't be.
    private final class Read: Sendable {
        private let names = Mutex<[String]>([])
        let broken: @Sendable (CardFile) -> Bool
        init(broken: @escaping @Sendable (CardFile) -> Bool = { _ in false }) { self.broken = broken }

        func make(_ file: CardFile) async -> Thumbnail? {
            names.withLock { $0.append(file.url.deletingLastPathComponent().lastPathComponent + "/" + file.url.lastPathComponent) }
            return broken(file) ? nil : await Thumbnailer.thumbnail(for: file.url, kind: file.kind, maxPixelSize: 640)
        }

        var all: [String] { names.withLock { $0 } }
    }

    // MARK: Which, and in what order

    @Test func disksComeBeforeSharesAndNewBeforeOld() async throws {
        let library = try Library()
        for day in [1, 5] { try library.photo(library.ssd, day) }
        for day in [3, 9] { try library.photo(library.nas, day) }
        // On both: read from the disk, once.
        try FileManager.default.copyItem(at: library.photo(library.nas, 4), to: library.ssd.appending(path: "DSCF0004.JPG"))
        await library.scan()
        let read = Read()

        let report = try await library.pass(read).run(under: library.roots)

        #expect(read.all == ["ssd/DSCF0005.JPG", "ssd/DSCF0004.JPG", "ssd/DSCF0001.JPG", "nas/DSCF0009.JPG", "nas/DSCF0003.JPG"])
        #expect(report.made == 5)
        #expect(try await library.analysis().run(under: library.roots).analysed == 5)
    }

    /// A grid that stacks pairs shows the RAW's, so that's the one to make, and one's enough.
    @Test func aPairGetsItsRAWs() async throws {
        let library = try Library()
        try library.photo(library.ssd, 1, "DSCF0001.JPG")
        // Named like one: what's in it doesn't matter here.
        try library.photo(library.ssd, 2, "DSCF0001.RAF")
        await library.scan()
        let read = Read()

        _ = try await library.pass(read).run(under: library.roots)

        #expect(read.all == ["ssd/DSCF0001.RAF"])
        #expect(try await library.pass().coverage(under: library.roots) == ThumbnailPass.Coverage())
    }

    /// Opening a scan of hundreds of megabytes takes gigabytes of memory.
    @Test func whatsVeryLargeWaitsToBeShown() async throws {
        let library = try Library()
        let scan = library.ssd.appending(path: "Scan.TIF")
        try Fixture.jpeg(at: scan, type: .tiff)
        let handle = try FileHandle(forWritingTo: scan)
        try handle.truncate(atOffset: UInt64(ThumbnailPass.largest) + 1)
        try handle.close()
        await library.scan()
        let read = Read()

        _ = try await library.pass(read).run(under: library.roots)

        #expect(read.all.isEmpty)
        #expect(try await library.pass().coverage(under: library.roots).large == 1)
    }

    @Test func theOriginalsStayAsTheyAre() async throws {
        let library = try Library()
        let photo = try library.photo(library.ssd, 1)
        await library.scan()
        func state() throws -> [String] {
            let attributes = try FileManager.default.attributesOfItem(atPath: photo.path(percentEncoded: false))
            let names = try FileManager.default.contentsOfDirectory(atPath: library.ssd.path(percentEncoded: false))
            return ["\(try Data(contentsOf: photo).hashValue)", "\(attributes[.modificationDate]!)", "\(names)"]
        }
        let before = try state()

        _ = try await library.pass().run(under: library.roots)

        #expect(try state() == before)
    }

    // MARK: Giving way, and going on

    @Test func itAsksBeforeEachAndStopsWhenTold() async throws {
        let library = try Library()
        for day in 1...4 { try library.photo(library.ssd, day) }
        await library.scan()
        let asked = Mutex(0)
        let read = Read()

        let report = try await library.pass(read).run(under: library.roots, hold: { asked.withLock { $0 += 1; return $0 < 3 } })
        let rest = try await library.pass(read).run(under: library.roots)

        #expect(report.made == 2)
        // The next pass goes on from there, and reads nothing twice.
        #expect(rest.made == 2)
        #expect(Set(read.all).count == 4)
        #expect(read.all.count == 4)
    }

    @Test func aBatchIsOnlySoMany() async throws {
        let library = try Library()
        for day in 1...5 { try library.photo(library.ssd, day) }
        await library.scan()

        #expect(try await library.pass().run(under: library.roots, limit: 3).made == 3)
        #expect(try await library.pass().coverage(under: library.roots).missing == 2)
    }

    @Test func readingOriginalsGivesWayToMore() {
        func pause(_ set: (inout PassConditions) -> Void) -> [PassConditions.Pause?] {
            var conditions = PassConditions()
            set(&conditions)
            return [conditions.pause(readingOriginals: false), conditions.pause(readingOriginals: true)]
        }
        #expect(pause { _ in } == [nil, nil])
        #expect(pause { $0.isBusy = true } == [.busy, .busy])
        #expect(pause { $0.isHot = true } == [.hot, .hot])
        #expect(pause { $0.isInLowPowerMode = true } == [.lowPower, .lowPower])
        #expect(pause { $0.isOnBattery = true } == [nil, .onBattery])
        #expect(pause { $0.isInUse = true } == [nil, .inUse])
    }

    // MARK: Drives that aren't there

    @Test func aDriveThatIsntConnectedIsWaitedFor() async throws {
        let library = try Library()
        try library.photo(library.ssd, 1)
        try library.photo(library.nas, 2)
        await library.scan()
        let away = library.scratch.path("away")
        try FileManager.default.moveItem(at: library.nas, to: away)

        let report = try await library.pass().run(under: library.roots)
        let coverage = try await library.pass().coverage(under: library.roots)
        try FileManager.default.moveItem(at: away, to: library.nas)
        let back = try await library.pass().run(under: library.roots)

        #expect(report.made == 1)
        #expect(report.unreadable == 0)
        #expect(coverage.offline == 1)
        #expect(coverage.missing == 0)
        #expect(back.made == 1)
    }

    /// The share goes in the middle of a read: what's on it isn't called broken.
    @Test func aDriveThatGoesAwayBreaksNoPhoto() async throws {
        let library = try Library()
        for day in 1...4 { try library.photo(library.nas, day) }
        await library.scan()
        let (nas, away) = (library.nas, library.scratch.path("away"))
        let read = Read(broken: { _ in
            try? FileManager.default.moveItem(at: nas, to: away)
            return true
        })

        let report = try await library.pass(read).run(under: library.roots)
        try FileManager.default.moveItem(at: away, to: nas)

        #expect(read.all.count == 1)
        #expect(report.unreadable == 0)
        #expect(try await library.pass().run(under: library.roots).made == 4)
    }

    // MARK: Files that can't be read

    @Test func whatIsntAPictureIsTriedOnce() async throws {
        let library = try Library()
        try library.photo(library.ssd, 1)
        try Data("not a picture".utf8).write(to: library.ssd.appending(path: "DSCF0002.JPG"))
        try Data().write(to: library.ssd.appending(path: "DSCF0003.JPG"))
        await library.scan()
        let read = Read()

        let report = try await library.pass(read).run(under: library.roots)
        let again = try await library.pass(read).run(under: library.roots)

        #expect(report.made == 1)
        #expect(report.unreadable == 2)
        #expect(again == ThumbnailPass.Report())
        #expect(read.all.count == 3)
        #expect(try await library.pass().coverage(under: library.roots).unreadable == 2)
    }

    /// A file that's there and can't be opened: its own fault once others on the drive can be, and
    /// the drive's when none can.
    @Test func aFileIsBlamedOnlyWhenOthersOnItsDriveCanBeRead() async throws {
        let library = try Library()
        let locked = try library.photo(library.ssd, 9)
        try library.photo(library.ssd, 1)
        for day in 1...8 { try library.photo(library.nas, day) }
        await library.scan()
        let fm = FileManager.default
        let shared = try fm.contentsOfDirectory(at: library.nas, includingPropertiesForKeys: nil)
        for url in shared + [locked] { try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path(percentEncoded: false)) }
        let read = Read()

        let report = try await library.pass(read).run(under: library.roots)
        for url in shared + [locked] { try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path(percentEncoded: false)) }

        #expect(report.unreadable == 1)
        #expect(library.cache.hasFailed(try library.key(locked)))
        #expect(read.all.filter { $0.hasPrefix("nas") }.count == ThumbnailPass.failuresInARow)
        #expect(try await library.pass().run(under: library.roots).made == 7)
    }

    /// The other copy does.
    @Test func aBrokenCopyIsntTheEndOfIt() async throws {
        let library = try Library()
        try FileManager.default.copyItem(at: library.photo(library.nas, 4), to: library.ssd.appending(path: "DSCF0004.JPG"))
        await library.scan()
        let read = Read(broken: { $0.url.path.contains("/ssd/") })

        #expect(try await library.pass(read).run(under: library.roots).made == 1)
        #expect(read.all == ["ssd/DSCF0004.JPG", "nas/DSCF0004.JPG"])
    }

    // MARK: The cache

    @Test func whatPeopleLookedAtIsEvictedLast() async throws {
        let library = try Library()
        let seen = try library.photo(library.ssd, 1)
        try library.photo(library.ssd, 2)
        await library.scan()
        // Long before the pass made the other one.
        await library.cache.write(Thumbnail(cgImage: Picture.shapes(seed: 1, width: 96, height: 64)), for: try library.key(seen))
        let file = library.cache.file(try library.key(seen), "jpg")
        try FileManager.default.setAttributes([.modificationDate: Date.now - 30 * 86400], ofItemAtPath: file.path(percentEncoded: false))
        _ = try await library.pass().run(under: library.roots)

        let report = await library.cache.evict(budget: library.cache.usedBytes() - 1)

        #expect(report.removedFiles == 1)
        #expect(library.cache.contains(try library.key(seen)))
    }

    /// Looked at by a person, it's as good as any other.
    @Test func aFirstLookCounts() async throws {
        let library = try Library()
        let photo = try library.photo(library.ssd, 1)
        await library.scan()
        _ = try await library.pass().run(under: library.roots)
        func used() throws -> Date? {
            let path = library.cache.file(try library.key(photo), "jpg").path(percentEncoded: false)
            return try FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date
        }
        #expect(try used() == ThumbnailCache.unseen)

        _ = await library.cache.read(try library.key(photo))

        #expect(try #require(try used()) > Date.now - 60)
    }

    @Test func itStopsBeforeTheCacheIsFull() async throws {
        let library = try Library()
        for day in 1...5 { try library.photo(library.ssd, day) }
        await library.scan()
        #expect(try await library.pass().run(under: library.roots, limit: 1).made == 1)
        let one = library.cache.usedBytes()
        // Room for about two and a half in its share of it.
        let budget = Int64(Double(one) * 2.5 / ThumbnailPass.share)

        let report = try await library.pass(budget: budget).run(under: library.roots)

        #expect(report.isFull)
        #expect(library.cache.usedBytes() < budget)
        #expect(await library.cache.evict(budget: budget).removedFiles == 0)
        #expect(try await library.pass(budget: budget).run(under: library.roots).made == 0)
    }

    /// Emptied by macOS or evicted: what's been found out about the photos stays, and nothing's read
    /// again for it.
    @Test func whatsBeenLookedAtNeedsNoThumbnail() async throws {
        let library = try Library()
        for day in 1...3 { try library.photo(library.ssd, day) }
        await library.scan()
        _ = try await library.pass().run(under: library.roots)
        #expect(try await library.analysis().run(under: library.roots).analysed == 3)

        #expect(await library.cache.evict(budget: 0).keptFiles == 0)
        let read = Read()

        #expect(try await library.pass(read).run(under: library.roots) == ThumbnailPass.Report())
        #expect(read.all.isEmpty)
        #expect(try library.index.analyses().count == 3)
    }

    @Test func aPhotoThatFailsIsLeftOutTheNextTime() async throws {
        let library = try Library()
        for day in 1...2 { try library.photo(library.ssd, day) }
        await library.scan()
        _ = try await library.pass().run(under: library.roots)
        let failing = AnalysisPass(index: library.index, cache: library.cache, version: 1, rest: 0) { _, _ in
            throw CocoaError(.featureUnsupported)
        }
        let failed = Mutex(Set<String>())

        let first = try await failing.run(under: library.roots, failed: { photo in failed.withLock { _ = $0.insert(photo) } })
        let second = try await failing.run(under: library.roots, skipping: failed.withLock { $0 })

        #expect(first.failed == 2)
        #expect(second.failed == 0)
    }
}
