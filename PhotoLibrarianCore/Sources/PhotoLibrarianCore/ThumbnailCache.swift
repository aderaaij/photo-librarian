import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Which thumbnail a file has in the cache: its path, size and date as a folder listing gives
/// them. A file that changes gets a new key, so a hit never has to ask the original anything —
/// on a network share, that's the whole point.
public struct ThumbnailKey: Hashable, Sendable {
    public let hex: String

    /// Nil for a file whose date isn't known: it could change without its key changing.
    ///
    /// Whole seconds, because that's what every file system here agrees on. An exFAT drive
    /// written without a time zone offset can shift its dates when the Mac's time zone
    /// changes; that costs a miss, never a wrong picture.
    public init?(_ file: CardFile, maxPixelSize: Int) {
        guard file.modificationDate != .distantPast else { return nil }
        let seconds = Int64(file.modificationDate.timeIntervalSince1970.rounded(.down))
        let path = file.url.standardizedFileURL.path(percentEncoded: false)
        self.init(identity: "file|\(maxPixelSize)|\(path)|\(file.size)|\(seconds)")
    }

    init(identity: String) {
        hex = ContentHash.hex(SHA256.hash(data: Data(identity.utf8)))
    }
}

/// Thumbnails kept on disk, so a folder on the NAS shows at once the second time it's
/// opened, without reading a single original.
///
/// It's the app's own cache: any of it can go, and it fills itself again. Files only, no
/// database: the key comes from a folder's listing (`ThumbnailKey`), a file that isn't a
/// picture is an empty marker, and when a thumbnail was last used is its own modification
/// date. Emptying `~/Library/Caches` loses nothing, and two copies of the app share it
/// without locking anything.
///
/// ```
/// <root>/.photolibrarian-thumbnails   says the folder is this cache
/// <root>/v1/ab/<key>.jpg              a thumbnail
/// <root>/v1/ab/<key>.none             a file that isn't a picture
/// <root>/v1/ab/.<key>.<tag>.tmp       one being written
/// ```
public final class ThumbnailCache: Sendable {
    public enum Lookup: Sendable {
        case hit(Thumbnail)
        /// Tried before, and the file isn't a picture ImageIO or AVFoundation can read.
        case failed
        case miss
    }

    public enum CacheError: Error, LocalizedError {
        case notACache(URL)

        public var errorDescription: String? {
            switch self {
            case .notACache(let url):
                "\(url.path(percentEncoded: false)) has other files in it, so it isn't used for thumbnails."
            }
        }
    }

    /// Bump when thumbnails would come out differently — `Thumbnailer`'s choices, the size,
    /// the format. `evict` then removes the old version's files.
    static let version = 1
    static let marker = ".photolibrarian-thumbnails"
    /// A failure is tried again after this: a macOS update can teach ImageIO a new RAW.
    static let failureLifetime: TimeInterval = 30 * 24 * 3600
    /// A temporary nothing has written to for this long was left by a copy of the app that quit.
    static let temporaryLifetime: TimeInterval = 300

    public let root: URL
    let folder: URL

    /// Opens the cache at `root`, creating the folder if it isn't there. A folder that's
    /// there and has other things in it is refused: eviction deletes files, and a mistyped
    /// `-thumbnailCachePath` mustn't point it at photos.
    public init(root: URL) throws {
        let fm = FileManager.default
        self.root = root
        folder = root.appending(path: "v\(Self.version)", directoryHint: .isDirectory)
        let marker = root.appending(path: Self.marker)
        guard !fm.fileExists(atPath: marker.path(percentEncoded: false)) else { return }
        if root.isExistingFolder {
            let names = try fm.contentsOfDirectory(atPath: root.path(percentEncoded: false))
            guard names.allSatisfy({ $0 == ".DS_Store" }) else { throw CacheError.notACache(root) }
        } else {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
        }
        try Data().write(to: marker)
    }

    // MARK: Reading and writing

    @concurrent
    public func read(_ key: ThumbnailKey) async -> Lookup {
        let fm = FileManager.default
        let url = file(key, "jpg")
        if fm.fileExists(atPath: url.path(percentEncoded: false)) {
            if let thumbnail = Self.decode(url) {
                touch(url)
                return .hit(thumbnail)
            }
            // Written whole or not at all, so this was damaged afterwards. It's ours: make it again.
            try? fm.removeItem(at: url)
            return .miss
        }
        let none = file(key, "none")
        if let marked = Self.modificationDate(none), Date.now.timeIntervalSince(marked) < Self.failureLifetime {
            return .failed
        }
        return .miss
    }

    /// A thumbnail that's there, without marking it as used: the analysis pass goes through all
    /// of them, and eviction is to go by what people looked at.
    func peek(_ key: ThumbnailKey) -> Thumbnail? { Self.decode(file(key, "jpg")) }

    func contains(_ key: ThumbnailKey) -> Bool {
        FileManager.default.fileExists(atPath: file(key, "jpg").path(percentEncoded: false))
    }

    @concurrent
    public func write(_ thumbnail: Thumbnail, for key: ThumbnailKey) async {
        guard let data = Self.jpeg(thumbnail) else {
            Log.thumbnails.error("Couldn't encode a thumbnail")
            return
        }
        if place(data, at: file(key, "jpg")) { try? FileManager.default.removeItem(at: file(key, "none")) }
    }

    /// Keeps a thumbnail nobody has looked at yet, and says how many bytes it took. Dated long ago, so
    /// it's evicted before any that somebody did look at; the first look dates it like the rest.
    @concurrent
    func writeUnseen(_ thumbnail: Thumbnail, for key: ThumbnailKey) async -> Int64 {
        guard let data = Self.jpeg(thumbnail), place(data, at: file(key, "jpg"), dated: Self.unseen) else { return 0 }
        try? FileManager.default.removeItem(at: file(key, "none"))
        return Int64(data.count)
    }

    static let unseen = Date(timeIntervalSince1970: 0)

    /// The file behind `key` was tried, not long ago, and isn't a picture that can be read.
    func hasFailed(_ key: ThumbnailKey) -> Bool {
        guard let marked = Self.modificationDate(file(key, "none")) else { return false }
        return Date.now.timeIntervalSince(marked) < Self.failureLifetime
    }

    /// What the thumbnails take on disk.
    func usedBytes() -> Int64 { entries(in: folder).reduce(0) { $0 + $1.size } }

    /// Remembers that the file behind `key` isn't a picture. Only for a file that's still
    /// there, unchanged and readable (`isUnchangedAndReadable`): a drive that went away
    /// mid-read says nothing about the file.
    @concurrent
    public func markFailed(_ key: ThumbnailKey) async {
        place(Data(), at: file(key, "none"))
    }

    /// Whether a thumbnail that couldn't be made says something about the file rather than
    /// the drive: it's still there, still the size and date the listing gave, and its first
    /// bytes can be read.
    ///
    /// Asked of the file system, not the URL: a listing's URLs keep the values they were
    /// listed with.
    @concurrent
    public static func isUnchangedAndReadable(_ file: CardFile) async -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.url.path(percentEncoded: false)),
              let modified = attributes[.modificationDate] as? Date,
              (attributes[.size] as? NSNumber)?.int64Value == file.size,
              abs(modified.timeIntervalSince(file.modificationDate)) < 1,
              let handle = try? FileHandle(forReadingFrom: file.url)
        else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 64 << 10) else { return false }
        return file.size == 0 || !head.isEmpty
    }

    func file(_ key: ThumbnailKey, _ ext: String) -> URL {
        folder
            .appending(path: String(key.hex.prefix(2)), directoryHint: .isDirectory)
            .appending(path: "\(key.hex).\(ext)")
    }

    /// Written under a name of its own, then renamed into place without replacing anything:
    /// a half-written thumbnail never has the real name, and two copies of the app making
    /// the same one leave one file.
    @discardableResult
    private func place(_ data: Data, at final: URL, dated: Date? = nil) -> Bool {
        let fm = FileManager.default
        let shard = final.deletingLastPathComponent()
        let key = final.deletingPathExtension().lastPathComponent
        let temporary = shard.appending(path: ".\(key).\(VerifiedCopier.newTag()).tmp")
        do {
            try fm.createDirectory(at: shard, withIntermediateDirectories: true)
            try data.write(to: temporary)
            if let dated {
                try fm.setAttributes([.modificationDate: dated], ofItemAtPath: temporary.path(percentEncoded: false))
            }
        } catch {
            try? fm.removeItem(at: temporary)
            Log.thumbnails.error("Couldn't write \(final.path(percentEncoded: false), privacy: .public): \(error.localizedDescription, privacy: .public)")
            return false
        }
        do {
            try VerifiedCopier.moveWithoutReplacing(temporary, to: final)
            return true
        } catch {
            // Most likely another copy of the app wrote the same thumbnail first.
            try? fm.removeItem(at: temporary)
            return false
        }
    }

    /// Marks a thumbnail as just used, for eviction. At most once a day, so browsing isn't
    /// a stream of writes.
    private func touch(_ url: URL) {
        guard let used = Self.modificationDate(url), Date.now.timeIntervalSince(used) > 24 * 3600 else { return }
        try? FileManager.default.setAttributes([.modificationDate: Date.now], ofItemAtPath: url.path(percentEncoded: false))
    }

    static func jpeg(_ thumbnail: Thumbnail) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(
            destination, thumbnail.cgImage, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    static func decode(_ url: URL) -> Thumbnail? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        else { return nil }
        return Thumbnail(cgImage: image)
    }

    private static func modificationDate(_ url: URL) -> Date? {
        try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))[.modificationDate] as? Date
    }

    // MARK: Eviction

    public struct EvictionReport: Sendable, Equatable {
        public var keptFiles = 0
        public var keptBytes: Int64 = 0
        public var removedFiles = 0
        public var removedBytes: Int64 = 0
    }

    /// Keeps the cache under `budget` bytes, removing what was used longest ago until it's at
    /// 90% of it. Also removes temporaries a quit copy of the app left, and every file of an
    /// older version.
    ///
    /// It only ever removes names this cache writes, in the folders it writes them to, and
    /// never follows a link. Nothing else in the folder is touched, whatever it is.
    @concurrent
    public func evict(budget: Int64, now: Date = .now) async -> EvictionReport {
        let fm = FileManager.default
        var report = EvictionReport()
        let versions = (try? fm.contentsOfDirectory(atPath: root.path(percentEncoded: false))) ?? []
        for name in versions where Self.isVersionFolder(name) && name != folder.lastPathComponent {
            let version = root.appending(path: name, directoryHint: .isDirectory)
            guard Self.isRealFolder(version) else { continue }
            for entry in entries(in: version) {
                if remove(entry.url) {
                    report.removedFiles += 1
                    report.removedBytes += entry.size
                }
            }
            removeEmptyFolders(version)
        }

        var kept: [Entry] = []
        for entry in entries(in: folder) {
            if entry.isTemporary {
                if now.timeIntervalSince(entry.modified) >= Self.temporaryLifetime { remove(entry.url) }
            } else {
                kept.append(entry)
            }
        }
        var total = kept.reduce(Int64(0)) { $0 + $1.size }
        var evicted = 0
        if total > budget {
            let target = budget / 10 * 9
            for entry in kept.sorted(by: { $0.modified < $1.modified }) {
                guard total > target else { break }
                if remove(entry.url) {
                    total -= entry.size
                    evicted += 1
                    report.removedFiles += 1
                    report.removedBytes += entry.size
                }
            }
        }
        report.keptFiles = kept.count - evicted
        report.keptBytes = total
        return report
    }

    struct Entry {
        let url: URL
        let size: Int64
        let modified: Date
        let isTemporary: Bool
    }

    /// This cache's own files in a version folder: in its two-letter shard folders, named
    /// like a key. Links are never followed and anything else is skipped.
    private func entries(in version: URL) -> [Entry] {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey,
        ]
        guard Self.isRealFolder(version),
              let shards = try? fm.contentsOfDirectory(at: version, includingPropertiesForKeys: Array(keys))
        else { return [] }
        var found: [Entry] = []
        for shard in shards where Self.isShard(shard.lastPathComponent) {
            guard Self.isRealFolder(shard),
                  let files = try? fm.contentsOfDirectory(at: shard, includingPropertiesForKeys: Array(keys))
            else { continue }
            for url in files {
                let name = url.lastPathComponent
                let isTemporary = Self.isTemporary(name)
                guard isTemporary || Self.isEntry(name),
                      let values = try? url.resourceValues(forKeys: keys),
                      values.isRegularFile == true, values.isSymbolicLink != true
                else { continue }
                found.append(Entry(
                    url: url,
                    size: Int64(values.fileSize ?? 0),
                    modified: values.contentModificationDate ?? .distantPast,
                    isTemporary: isTemporary
                ))
            }
        }
        return found
    }

    @discardableResult
    private func remove(_ url: URL) -> Bool {
        (try? FileManager.default.removeItem(at: url)) != nil
    }

    /// `rmdir`, which only removes a folder that's empty.
    private func removeEmptyFolders(_ version: URL) {
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: version.path(percentEncoded: false))) ?? [] where Self.isShard(name) {
            rmdir(version.appending(path: name).path(percentEncoded: false))
        }
        rmdir(version.path(percentEncoded: false))
    }

    /// A folder, and not a link to one somewhere else.
    private static func isRealFolder(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        return values?.isDirectory == true && values?.isSymbolicLink != true
    }

    static func isVersionFolder(_ name: String) -> Bool {
        name.count > 1 && name.hasPrefix("v") && name.dropFirst().allSatisfy(\.isASCIIDigit)
    }

    static func isShard(_ name: String) -> Bool { isHex(name[...], count: 2) }

    /// `<64 hex>.jpg` or `<64 hex>.none`.
    static func isEntry(_ name: String) -> Bool {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 2 && isHex(parts[0], count: 64) && (parts[1] == "jpg" || parts[1] == "none")
    }

    /// `.<64 hex>.<tag>.tmp`.
    static func isTemporary(_ name: String) -> Bool {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts[0].isEmpty && isHex(parts[1], count: 64)
            && !parts[2].isEmpty && parts[2].allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
            && parts[3] == "tmp"
    }

    private static func isHex(_ text: Substring, count: Int) -> Bool {
        text.count == count && text.allSatisfy { $0.isHexDigit && !$0.isUppercase }
    }
}

extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
