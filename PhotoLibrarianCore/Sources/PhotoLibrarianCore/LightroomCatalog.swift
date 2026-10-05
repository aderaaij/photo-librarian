import Foundation
import GRDB

/// What Lightroom Classic holds about one photo: the flag, stars, colour label, keywords,
/// collections and caption given it there.
///
/// Read from a copy of the catalog (`LightroomCatalog.read`), and kept in the library's index
/// so All Photos can narrow by it. Nothing is ever written to the catalog, or to a photo.
public struct LightroomPhoto: Codable, Sendable, Hashable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "lightroomPhoto"

    /// Where Lightroom has it: `/Volumes/Extreme SSD/pictures/2024/05/03/DSCF1234.RAF`.
    public var path: String
    /// `DSCF1234.RAF`, and when it was taken as Lightroom has it, `2024-05-03 10:00:00`: to
    /// know it by when the library has it somewhere Lightroom doesn't look.
    public var name: String
    public var capture: String?
    /// 1 to 5; nil when it has no stars.
    public var rating: Int?
    /// Lightroom's flag: 1 picked, -1 rejected, 0 neither.
    public var pick: Int
    /// `Red`, `Yellow`, `Green`, `Blue`, `Purple`, or a label set's own name; nil for none.
    public var label: String?
    /// Its keywords, and every keyword above them: `lisbon` brings `portugal`.
    public var keywords: [String]
    /// The collections it's in. Not smart collections: their rules are Lightroom's own code.
    public var collections: [String]
    public var caption: String?

    public init(
        path: String, name: String, capture: String?, rating: Int?, pick: Int, label: String?,
        keywords: [String], collections: [String], caption: String?
    ) {
        self.path = path
        self.name = name
        self.capture = capture
        self.rating = rating
        self.pick = pick
        self.label = label
        self.keywords = keywords
        self.collections = collections
        self.caption = caption
    }
}

extension LightroomPhoto {
    /// One shot's files as Lightroom has them, put together: picked if either is (and
    /// rejected only if none is picked), the most stars, the first label and caption, every
    /// keyword and collection. The first one's path and name: the RAW's, when there's one.
    public static func merged(_ photos: [LightroomPhoto]) -> LightroomPhoto? {
        guard var merged = photos.first else { return nil }
        guard photos.count > 1 else { return merged }
        merged.pick = photos.contains { $0.pick > 0 } ? 1 : photos.contains { $0.pick < 0 } ? -1 : 0
        merged.rating = photos.compactMap(\.rating).max()
        merged.label = photos.lazy.compactMap(\.label).first
        merged.caption = photos.lazy.compactMap(\.caption).first
        merged.keywords = Array(Set(photos.flatMap(\.keywords))).sorted()
        merged.collections = Array(Set(photos.flatMap(\.collections))).sorted()
        return merged
    }
}

/// A Lightroom Classic catalog, read for All Photos — only ever a copy of it, taken while
/// Lightroom has it closed.
///
/// Opening a live catalog would put SQLite's locks beside Lightroom's, and a copy taken while
/// Lightroom writes is torn in ways that still open. So it's copied only once Lightroom has
/// let go of it — no lock file, no write-ahead log, the same test the catalog's mirror uses —
/// and the copy is checked to be the catalog as it was before it's read, then removed.
public enum LightroomCatalog {
    public enum State: Sendable, Equatable {
        case missing
        /// Lightroom has it open, or didn't close it cleanly: its lock file or its
        /// write-ahead log isn't empty.
        case inUse
        /// Closed: a copy now is the whole of it. Its size and modification date.
        case closed(size: Int64, modified: Double)
    }

    public enum ReadError: Error, LocalizedError, Sendable, Equatable {
        case inUse
        case missing
        /// It changed while it was copied: Lightroom opened it.
        case changedWhileCopied
        /// Not a catalog this can read: another app's database, or a Lightroom too old or new.
        case unreadable(String)

        public var errorDescription: String? {
            switch self {
            case .inUse: "Lightroom has the catalog open."
            case .missing: "The catalog isn't there: is its drive connected?"
            case .changedWhileCopied: "The catalog changed while it was being copied: Lightroom opened it."
            case .unreadable(let reason): "That isn't a catalog Photo Librarian can read: \(reason)"
            }
        }
    }

    public static func state(of catalog: URL) -> State {
        let path = catalog.path(percentEncoded: false)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = (attributes[.size] as? NSNumber)?.int64Value
        else { return .missing }
        for companion in [path + ".lock", path + "-wal"] {
            let companionSize = (try? FileManager.default.attributesOfItem(atPath: companion))?[.size] as? NSNumber
            if let companionSize, companionSize.int64Value > 0 { return .inUse }
        }
        var info = stat()
        guard stat(path, &info) == 0 else { return .missing }
        let modified = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000
        return .closed(size: size, modified: modified)
    }

    /// Copies the catalog into `folder`, checks the copy is the catalog as it was, reads it,
    /// and removes the copy. Check Lightroom isn't running first: it can open a catalog
    /// before its lock file says so.
    @concurrent
    public static func read(_ catalog: URL, copyingInto folder: URL = .temporaryDirectory) async throws -> [LightroomPhoto] {
        guard case .closed(let size, let modified) = state(of: catalog) else {
            throw state(of: catalog) == .missing ? ReadError.missing : ReadError.inUse
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appending(path: ".photolibrarian-catalog-\(UUID().uuidString).lrcat")
        defer {
            for suffix in ["", "-wal", "-shm", "-journal"] {
                try? FileManager.default.removeItem(atPath: copy.path(percentEncoded: false) + suffix)
            }
        }
        try FileManager.default.copyItem(at: catalog, to: copy)
        guard state(of: catalog) == .closed(size: size, modified: modified) else { throw ReadError.changedWhileCopied }

        let started = ContinuousClock.now
        let photos = try readCopy(copy)
        Log.library.notice("""
            Read \(photos.count) photos from \(catalog.lastPathComponent, privacy: .public) \
            in \(ContinuousClock.now - started, privacy: .public)
            """)
        return photos
    }

    /// Not opened read-only: Lightroom keeps its catalog in WAL mode, and SQLite opens one of
    /// those only where it may make the shared-memory file beside it. It's the copy, which is
    /// removed straight after, and it's only read.
    private static func readCopy(_ copy: URL) throws -> [LightroomPhoto] {
        do {
            let queue = try DatabaseQueue(path: copy.path(percentEncoded: false))
            defer { try? queue.close() }
            return try queue.read(photos(in:))
        } catch let error as DatabaseError {
            throw ReadError.unreadable(error.message ?? error.description)
        }
    }

    /// Every photo the catalog has, with what was given it. A virtual copy brings its
    /// keywords and collections to the photo it's a copy of; its flag and stars stay its own.
    static func photos(in db: Database) throws -> [LightroomPhoto] {
        struct Image {
            let file: Int64
            let isMaster: Bool
            let rating: Int?
            let pick: Int
            let label: String?
            let capture: String?
        }
        var images: [Int64: Image] = [:]
        var paths: [Int64: (path: String, name: String)] = [:]
        let rows = try Row.fetchCursor(db, sql: """
            SELECT i.id_local AS image, i.rootFile AS file, i.masterImage AS master, i.rating AS rating,
                   i.pick AS pick, i.colorLabels AS label, i.captureTime AS capture,
                   r.absolutePath AS root, fo.pathFromRoot AS folder, f.baseName AS base, f.extension AS ext
            FROM Adobe_images i
            JOIN AgLibraryFile f ON f.id_local = i.rootFile
            JOIN AgLibraryFolder fo ON fo.id_local = f.folder
            JOIN AgLibraryRootFolder r ON r.id_local = fo.rootFolder
            """)
        while let row = try rows.next() {
            let file: Int64 = row["file"]
            let rating = (row["rating"] as Double?).map { Int($0.rounded()) }
            let label: String? = row["label"]
            images[row["image"]] = Image(
                file: file,
                isMaster: (row["master"] as Int64?) == nil,
                rating: rating.flatMap { $0 > 0 ? $0 : nil },
                pick: Int(((row["pick"] as Double?) ?? 0).rounded()),
                label: label?.isEmpty == false ? label : nil,
                capture: (row["capture"] as String?).flatMap(wallClock)
            )
            if paths[file] == nil {
                let ext: String = row["ext"] ?? ""
                let name = ext.isEmpty ? (row["base"] as String? ?? "") : "\(row["base"] as String? ?? "").\(ext)"
                let root: String = row["root"] ?? ""
                let folder: String = row["folder"] ?? ""
                paths[file] = (root + folder + name, name)
            }
        }

        let keywordNames = try keywordPaths(db)
        var keywords: [Int64: Set<String>] = [:]
        for row in try Row.fetchAll(db, sql: "SELECT image, tag FROM AgLibraryKeywordImage") {
            guard let image = images[row["image"]], let names = keywordNames[row["tag"]] else { continue }
            keywords[image.file, default: []].formUnion(names)
        }
        var collections: [Int64: Set<String>] = [:]
        for row in try Row.fetchAll(db, sql: """
            SELECT ci.image AS image, c.name AS name FROM AgLibraryCollectionImage ci
            JOIN AgLibraryCollection c ON c.id_local = ci.collection
            WHERE c.creationId = 'com.adobe.ag.library.collection'
            """) {
            guard let image = images[row["image"]], let name: String = row["name"] else { continue }
            let trimmed = name.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty { collections[image.file, default: []].insert(trimmed) }
        }
        var captions: [Int64: String] = [:]
        for row in try Row.fetchAll(db, sql: "SELECT image, caption FROM AgLibraryIPTC WHERE caption <> ''") {
            guard let image = images[row["image"]], let caption: String = row["caption"] else { continue }
            if captions[image.file] == nil || image.isMaster { captions[image.file] = caption }
        }

        return images.values.filter(\.isMaster).compactMap { image in
            guard let (path, name) = paths[image.file] else { return nil }
            return LightroomPhoto(
                path: path, name: name, capture: image.capture, rating: image.rating, pick: image.pick,
                label: image.label, keywords: (keywords[image.file] ?? []).sorted(),
                collections: (collections[image.file] ?? []).sorted(), caption: captions[image.file]
            )
        }
    }

    /// Each keyword's name and the names of the keywords above it, by id. The root of
    /// Lightroom's tree has no name, and isn't one.
    private static func keywordPaths(_ db: Database) throws -> [Int64: [String]] {
        var keywords: [Int64: (name: String?, parent: Int64?)] = [:]
        for row in try Row.fetchAll(db, sql: "SELECT id_local, name, parent FROM AgLibraryKeyword") {
            keywords[row["id_local"]] = (row["name"], row["parent"])
        }
        var paths: [Int64: [String]] = [:]
        for id in keywords.keys {
            var names: [String] = []
            var next: Int64? = id
            var seen = Set<Int64>()
            while let current = next, seen.insert(current).inserted, let keyword = keywords[current] {
                if let name = keyword.name?.trimmingCharacters(in: .whitespaces), !name.isEmpty { names.append(name) }
                next = keyword.parent
            }
            if !names.isEmpty { paths[id] = names }
        }
        return paths
    }

    /// `2024-05-03T10:00:00.12` or `2024-05-03T10:00:00+01:00` as the wall clock, the way
    /// `CaptureTime` keeps it: `2024-05-03 10:00:00`.
    static func wallClock(_ text: String) -> String? {
        let numbers = text.prefix(19).split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        guard numbers.count >= 3 else { return nil }
        let time = numbers.count >= 6 ? Array(numbers[3..<6]) : [0, 0, 0]
        return CaptureTime(
            year: numbers[0], month: numbers[1], day: numbers[2], hour: time[0], minute: time[1], second: time[2],
            source: .exif
        )?.description
    }
}
