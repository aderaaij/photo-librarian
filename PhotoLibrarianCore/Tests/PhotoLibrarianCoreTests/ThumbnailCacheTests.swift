import Foundation
import Testing
@testable import PhotoLibrarianCore

struct ThumbnailCacheTests {
    // MARK: Keys

    @Test func theKeyIsPinned() throws {
        // Every thumbnail on disk is filed under this. Changing how it's worked out orphans
        // them all: bump `ThumbnailCache.version` with it.
        let file = CardFile(
            url: URL(filePath: "/Volumes/Photo SSD/pictures/2026/09/25/DSCF0001.RAF"),
            kind: .raw,
            size: 56_123_456,
            modificationDate: Date(timeIntervalSince1970: 1_790_000_000.75)
        )
        #expect(ThumbnailKey(file, maxPixelSize: 640)?.hex == "d3d9c87bd57d32586b356ea1ea79d63d2c8c1b2ce8069185854dab95be1cf670")
    }

    @Test func aChangedSizeOrDateIsAnotherKey() throws {
        let date = try Fixture.date("2026-09-25T14:03:22Z")
        let file = CardFile(url: URL(filePath: "/tmp/a.JPG"), kind: .image, size: 100, modificationDate: date)
        let key = ThumbnailKey(file, maxPixelSize: 640)

        #expect(key == ThumbnailKey(CardFile(url: file.url, kind: .image, size: 100, modificationDate: date.addingTimeInterval(0.4)), maxPixelSize: 640))
        #expect(key != ThumbnailKey(CardFile(url: file.url, kind: .image, size: 101, modificationDate: date), maxPixelSize: 640))
        #expect(key != ThumbnailKey(CardFile(url: file.url, kind: .image, size: 100, modificationDate: date.addingTimeInterval(1)), maxPixelSize: 640))
        #expect(key != ThumbnailKey(CardFile(url: URL(filePath: "/tmp/b.JPG"), kind: .image, size: 100, modificationDate: date), maxPixelSize: 640))
        #expect(key != ThumbnailKey(file, maxPixelSize: 320))
    }

    @Test func aFileWithoutADateIsntCached() {
        let file = CardFile(url: URL(filePath: "/tmp/a.JPG"), kind: .image, size: 100, modificationDate: .distantPast)
        #expect(ThumbnailKey(file, maxPixelSize: 640) == nil)
    }

    // MARK: Reading and writing

    @Test func aThumbnailIsReadBackWithoutTheOriginal() async throws {
        let scratch = try Scratch()
        let cache = try ThumbnailCache(root: scratch.path("Thumbnails"))
        let (file, key) = try photo(in: scratch)
        let thumbnail = try #require(await Thumbnailer.thumbnail(for: file.url, kind: file.kind, maxPixelSize: 640))

        #expect(await isMiss(cache.read(key)))
        await cache.write(thumbnail, for: key)
        try FileManager.default.removeItem(at: file.url)

        guard case .hit(let read) = await cache.read(key) else { Issue.record("not a hit"); return }
        #expect(read.width == thumbnail.width && read.height == thumbnail.height)
        #expect(try Fixture.names(in: cache.file(key, "jpg").deletingLastPathComponent()) == ["\(key.hex).jpg"])
    }

    @Test func twoWritersOfOneKeyLeaveOneFileAndNoTemporaries() async throws {
        let scratch = try Scratch()
        let root = scratch.path("Thumbnails")
        let first = try ThumbnailCache(root: root)
        let second = try ThumbnailCache(root: root)    // another copy of the app
        let (file, key) = try photo(in: scratch)
        let thumbnail = try #require(await Thumbnailer.thumbnail(for: file.url, kind: file.kind, maxPixelSize: 640))

        async let a: Void = first.write(thumbnail, for: key)
        async let b: Void = second.write(thumbnail, for: key)
        _ = await (a, b)

        #expect(try Fixture.names(in: first.file(key, "jpg").deletingLastPathComponent()) == ["\(key.hex).jpg"])
    }

    @Test func aFailureIsRememberedUntilTheFileChanges() async throws {
        let scratch = try Scratch()
        let cache = try ThumbnailCache(root: scratch.path("Thumbnails"))
        let url = try Fixture.bytes(4096, at: scratch.path("DSCF0001.RAF"))
        let file = try listed(url, kind: .raw)
        let key = try #require(ThumbnailKey(file, maxPixelSize: 640))

        #expect(await Thumbnailer.thumbnail(for: url, kind: .raw, maxPixelSize: 640) == nil)
        #expect(await ThumbnailCache.isUnchangedAndReadable(file))
        await cache.markFailed(key)
        #expect(await isFailed(cache.read(key)))

        try Fixture.bytes(4097, at: url)
        let changed = try #require(ThumbnailKey(try listed(url, kind: .raw), maxPixelSize: 640))
        #expect(await isMiss(cache.read(changed)))
    }

    @Test func anOldFailureIsTriedAgain() async throws {
        let scratch = try Scratch()
        let cache = try ThumbnailCache(root: scratch.path("Thumbnails"))
        let key = ThumbnailKey(identity: "old failure")
        await cache.markFailed(key)
        try setModified(cache.file(key, "none"), to: Date.now.addingTimeInterval(-ThumbnailCache.failureLifetime - 60))

        #expect(await isMiss(cache.read(key)))
    }

    @Test func aFileThatWentAwayOrChangedIsntAFailure() async throws {
        let scratch = try Scratch()
        let url = try Fixture.bytes(4096, at: scratch.path("DSCF0001.RAF"))
        let file = try listed(url, kind: .raw)

        try Fixture.bytes(4096, at: url, seed: 9, modified: file.modificationDate.addingTimeInterval(60))
        #expect(!(await ThumbnailCache.isUnchangedAndReadable(file)))
        try FileManager.default.removeItem(at: url)
        #expect(!(await ThumbnailCache.isUnchangedAndReadable(file)))
    }

    @Test func aDamagedThumbnailIsMadeAgain() async throws {
        let scratch = try Scratch()
        let cache = try ThumbnailCache(root: scratch.path("Thumbnails"))
        let key = ThumbnailKey(identity: "damaged")
        try Fixture.bytes(512, at: cache.file(key, "jpg"))

        #expect(await isMiss(cache.read(key)))
        #expect(!FileManager.default.fileExists(atPath: cache.file(key, "jpg").path(percentEncoded: false)))
    }

    @Test func theOriginalIsNeverWritten() async throws {
        let scratch = try Scratch()
        let cache = try ThumbnailCache(root: scratch.path("Thumbnails"))
        let (file, key) = try photo(in: scratch)
        let before = try Data(contentsOf: file.url)
        let dateBefore = try Fixture.modificationDate(of: file.url)

        let thumbnail = try #require(await Thumbnailer.thumbnail(for: file.url, kind: file.kind, maxPixelSize: 640))
        await cache.write(thumbnail, for: key)
        _ = await cache.read(key)
        _ = await ThumbnailCache.isUnchangedAndReadable(file)

        #expect(try Data(contentsOf: file.url) == before)
        #expect(try Fixture.modificationDate(of: file.url) == dateBefore)
        #expect(try Fixture.names(in: scratch.url) == ["DSCF0001.JPG", "Thumbnails"])
    }

    // MARK: The folder

    @Test func aFolderWithOtherFilesInItIsRefused() throws {
        let scratch = try Scratch()
        try Fixture.jpeg(at: scratch.path("pictures/DSCF0001.JPG"))

        #expect(throws: ThumbnailCache.CacheError.self) { try ThumbnailCache(root: scratch.path("pictures")) }
        #expect(try Fixture.names(in: scratch.path("pictures")) == ["DSCF0001.JPG"])
    }

    @Test func anEmptyFolderBecomesTheCacheAndOpensAgain() throws {
        let scratch = try Scratch()
        let root = try scratch.folder("Thumbnails")

        _ = try ThumbnailCache(root: root)
        try Fixture.bytes(10, at: root.appending(path: "v1/ab/something"))
        _ = try ThumbnailCache(root: root)

        #expect(try Fixture.names(in: root).contains(ThumbnailCache.marker))
    }

    // MARK: Eviction

    @Test func evictionRemovesTheLeastRecentlyUsedFirst() async throws {
        let scratch = try Scratch()
        let cache = try ThumbnailCache(root: scratch.path("Thumbnails"))
        let now = Date.now
        var keys: [ThumbnailKey] = []
        for day in 0..<10 {
            let key = ThumbnailKey(identity: "photo \(day)")
            try Fixture.bytes(1000, at: cache.file(key, "jpg"))
            try setModified(cache.file(key, "jpg"), to: now.addingTimeInterval(Double(day - 10) * 86400))
            keys.append(key)
        }

        let report = await cache.evict(budget: 5000, now: now)

        // Down to 90% of the budget: the six used longest ago go.
        #expect(report.removedFiles == 6 && report.keptFiles == 4 && report.keptBytes == 4000)
        for (day, key) in keys.enumerated() {
            #expect(FileManager.default.fileExists(atPath: cache.file(key, "jpg").path(percentEncoded: false)) == (day >= 6))
        }
    }

    @Test func underBudgetNothingIsRemoved() async throws {
        let scratch = try Scratch()
        let cache = try ThumbnailCache(root: scratch.path("Thumbnails"))
        try Fixture.bytes(1000, at: cache.file(ThumbnailKey(identity: "a"), "jpg"))

        #expect(await cache.evict(budget: 5000) == .init(keptFiles: 1, keptBytes: 1000, removedFiles: 0, removedBytes: 0))
    }

    @Test func evictionOnlyEverRemovesItsOwnFiles() async throws {
        let scratch = try Scratch()
        let root = scratch.path("Thumbnails")
        let cache = try ThumbnailCache(root: root)
        let photos = try scratch.folder("pictures")
        try Fixture.jpeg(at: photos.appending(path: "DSCF0001.JPG"))
        let shard = cache.file(ThumbnailKey(identity: "x"), "jpg").deletingLastPathComponent()
        // Things that aren't the cache's, where the cache keeps its files.
        try Fixture.jpeg(at: root.appending(path: "DSCF0002.JPG"))
        try Fixture.jpeg(at: root.appending(path: "v1/DSCF0003.JPG"))
        try Fixture.jpeg(at: shard.appending(path: "DSCF0004.JPG"))
        try Fixture.bytes(10, at: shard.appending(path: "notes.txt"))
        try Fixture.bytes(10, at: shard.appending(path: String(repeating: "A", count: 64) + ".jpg"))
        try FileManager.default.createSymbolicLink(
            at: shard.appending(path: String(repeating: "b", count: 64) + ".jpg"),
            withDestinationURL: photos.appending(path: "DSCF0001.JPG")
        )
        try FileManager.default.createSymbolicLink(at: root.appending(path: "v1/cd"), withDestinationURL: photos)
        try FileManager.default.createSymbolicLink(at: root.appending(path: "v0"), withDestinationURL: photos)

        let report = await cache.evict(budget: 0, now: .now.addingTimeInterval(3600))

        #expect(report.removedFiles == 0)
        #expect(try Fixture.names(in: photos) == ["DSCF0001.JPG"])
        #expect(try Fixture.names(in: shard) == [
            "DSCF0004.JPG", "notes.txt", String(repeating: "A", count: 64) + ".jpg", String(repeating: "b", count: 64) + ".jpg",
        ])
        #expect(try Fixture.names(in: root).isSuperset(of: ["DSCF0002.JPG", "v1", "v0"]))
        #expect(try Fixture.names(in: root.appending(path: "v1")).contains("DSCF0003.JPG"))
    }

    @Test func aTemporaryIsRemovedOnlyOnceItsStale() async throws {
        let scratch = try Scratch()
        let cache = try ThumbnailCache(root: scratch.path("Thumbnails"))
        let key = ThumbnailKey(identity: "being written")
        let shard = cache.file(key, "jpg").deletingLastPathComponent()
        let temporary = try Fixture.bytes(100, at: shard.appending(path: ".\(key.hex).1a2b3c4d.tmp"))

        _ = await cache.evict(budget: 1 << 30, now: .now)
        #expect(FileManager.default.fileExists(atPath: temporary.path(percentEncoded: false)))

        _ = await cache.evict(budget: 1 << 30, now: .now.addingTimeInterval(ThumbnailCache.temporaryLifetime + 1))
        #expect(!FileManager.default.fileExists(atPath: temporary.path(percentEncoded: false)))
    }

    @Test func anOlderVersionsThumbnailsAreRemoved() async throws {
        let scratch = try Scratch()
        let root = scratch.path("Thumbnails")
        let cache = try ThumbnailCache(root: root)
        let key = ThumbnailKey(identity: "old")
        let old = root.appending(path: "v0/\(key.hex.prefix(2))/\(key.hex).jpg")
        try Fixture.bytes(100, at: old)
        try Fixture.bytes(100, at: cache.file(key, "jpg"))

        let report = await cache.evict(budget: 1 << 30)

        #expect(report.removedFiles == 1 && report.keptFiles == 1)
        #expect(try !Fixture.names(in: root).contains("v0"))
    }

    // MARK: Helpers

    private func photo(in scratch: Scratch) throws -> (CardFile, ThumbnailKey) {
        let file = try listed(Fixture.jpeg(at: scratch.path("DSCF0001.JPG")), kind: .image)
        return (file, try #require(ThumbnailKey(file, maxPixelSize: 640)))
    }

    /// The file as a folder listing gives it now.
    private func listed(_ url: URL, kind: MediaKind) throws -> CardFile {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))
        return CardFile(
            url: url,
            kind: kind,
            size: (attributes[.size] as? NSNumber)?.int64Value ?? 0,
            modificationDate: attributes[.modificationDate] as? Date ?? .distantPast
        )
    }

    private func setModified(_ url: URL, to date: Date) throws {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path(percentEncoded: false))
    }

    private func isMiss(_ lookup: ThumbnailCache.Lookup) -> Bool {
        if case .miss = lookup { return true }
        return false
    }

    private func isFailed(_ lookup: ThumbnailCache.Lookup) -> Bool {
        if case .failed = lookup { return true }
        return false
    }
}
