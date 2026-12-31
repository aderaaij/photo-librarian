import Foundation

/// One of the folders the library is made of: the import folder, its backup, a location.
public struct LibraryRoot: Sendable, Hashable, Codable, Identifiable {
    /// Its `folderKey`.
    public let path: String
    /// As it's shown: `pictures on Extreme SSD`.
    public let name: String

    public init(path: String, name: String) {
        self.path = path
        self.name = name
    }

    public var id: String { path }
}

/// One photo or video in the library, wherever its copies are — a shot, which may be a RAW
/// and its JPEG, like a tile in Locations.
///
/// Copies are files with the same fingerprint (`ContentHash.quick`): the SSD's
/// `2024/05/03/DSCF1234.RAF` and the NAS's are one item that's on two drives. That's
/// "probably the same", which is all showing and finding need; anything that acts on a file
/// reads it whole first.
public struct LibraryItem: Sendable, Hashable, Identifiable {
    /// One of a shot's files — its RAW, say — and every copy of it.
    public struct Part: Sendable, Hashable {
        public let content: IndexedContent
        public let kind: MediaKind
        /// In the library's order of roots: the import folder's first.
        public let copies: [IndexedFile]
    }

    /// The first part's fingerprint.
    public let id: String
    /// The shared base name, e.g. `DSCF1234`.
    public let name: String
    public let capture: CaptureTime
    /// RAW first, then JPEG and HEIF, then video.
    public let parts: [Part]
    /// The roots any copy is in, in the library's order.
    public let roots: [String]
    /// The roots that alone hold one of its files: every copy of that file is there, so what's
    /// lost with that drive is lost. A RAW that's on two drives beside a JPEG that's on one is
    /// only on that one, as far as the JPEG goes.
    public let onlyIn: [String]
    /// How many roots hold all of it: the fewest any of its files is in.
    public let locationCount: Int
    /// The roots that hold one of its files more than once: a folder renamed on one drive and
    /// synced to another that never deletes, an import made twice.
    public let duplicatedIn: [String]
    public let camera: String?
    public let lens: String?
    /// `RAF`, `JPEG`, `MOV`: one for each part.
    public let types: [String]
    /// Width over height as it's shown, when its headers said.
    public let aspect: Double?
    /// What Lightroom holds about it, when a catalog is read and has it.
    public let lightroom: LightroomPhoto?
    /// The film roll it's a frame of, when its folder is one the library has details for.
    /// It's dated and described by the roll, not the scan.
    public let roll: RollDetailsRecord?
    /// What Vision saw in it, once it's been looked at.
    public let analysis: ItemAnalysis?
    /// Lower-cased: its names, the folders it's in, its camera and lens, and what's in it.
    let searchText: String

    public var isVideo: Bool { parts.allSatisfy { $0.kind == .video } }

    /// `RAF + JPEG`.
    public var formatLabel: String { types.joined(separator: " + ") }

    /// The files to show it by: copies on a drive that's connected, from one folder where
    /// they can be — a RAW and its JPEG side by side — and the import folder's before the
    /// backup's. With none connected, the first copies, whose thumbnails may be cached.
    public func files(online: Set<String>) -> [CardFile] {
        func isOnline(_ file: IndexedFile) -> Bool { online.contains { Self.isUnder(file.folder, $0) } }
        // Copies are in the order of the roots, so the first that's online is the nearest.
        let main = parts[0].copies.first(where: isOnline) ?? parts[0].copies[0]
        return parts.map { part in
            let file = part.copies.first { $0.folder == main.folder }
                ?? part.copies.first(where: isOnline)
                ?? part.copies[0]
            return CardFile(
                url: URL(filePath: file.path),
                kind: file.kind,
                size: file.size,
                modificationDate: Date(timeIntervalSince1970: file.modified)
            )
        }
    }

    /// Which of its roots a file it's shown by is in: the copy `files(online:)` picked.
    public func root(of file: CardFile) -> String? {
        let folder = file.url.deletingLastPathComponent().folderKey
        return roots.filter { Self.isUnder(folder, $0) }.max { $0.count < $1.count }
    }

    /// Every copy's path, a part at a time.
    public var paths: [String] { parts.flatMap { $0.copies.map(\.path) } }

    /// What was worked out about an item's files, put together.
    public struct ItemAnalysis: Sendable, Hashable {
        /// The files it comes from, by fingerprint: whose feature prints to compare.
        public let fingerprints: [String]
        /// Surest first.
        public let subjects: [String]
        /// The text in the photo, a line each.
        public let text: String
        /// A screenshot, a receipt, a document.
        public let isUtility: Bool

        init?(_ analyses: [PhotoAnalysis]) {
            guard !analyses.isEmpty else { return nil }
            fingerprints = analyses.map(\.fingerprint)
            var seen = Set<String>()
            subjects = analyses.flatMap(\.subjects).filter { seen.insert($0).inserted }
            // A RAW and its JPEG say the same thing: the fuller reading of the two.
            text = analyses.map(\.text).max { $0.count < $1.count } ?? ""
            isUtility = analyses.contains(where: \.isUtility)
        }
    }

    static func isUnder(_ folder: String, _ root: String) -> Bool {
        folder == root || folder.hasPrefix(root == "/" ? "/" : root + "/")
    }
}

/// A way to narrow the library, like a column of Lightroom's Library Filter.
public enum LibraryFacet: String, CaseIterable, Codable, Sendable, CodingKeyRepresentable {
    case year
    case camera
    case lens
    case type
    case location
    /// Where its copies are: the one location that alone holds it, by its path, or how many
    /// hold all of it, `2`. Copies are known by their fingerprint, so this says "probably": it
    /// finds what to look at, and never that a file's safe to remove.
    case copies
    /// The locations that hold a file of it more than once, by path.
    case duplicates
    /// A frame's film stock, from its roll's details.
    case film
    /// What Vision saw in it (`PhotoAnalysis`).
    case subject
    // What a Lightroom catalog says, when one is read.
    case keyword
    case collection
    case flag
    case rating
    case label

    public var title: String {
        switch self {
        case .year: "Date"
        case .camera: "Camera"
        case .lens: "Lens"
        case .type: "File Type"
        case .location: "Location"
        case .copies: "Copies"
        case .duplicates: "Duplicates"
        case .film: "Film"
        case .subject: "Subject"
        case .keyword: "Keyword"
        case .collection: "Collection"
        case .flag: "Flag"
        case .rating: "Rating"
        case .label: "Label"
        }
    }

    /// The Subject of a picture taken to keep something: a screenshot, a receipt, a document.
    /// Not one of Vision's labels, but its own judgement (`PhotoAnalysis.isUtility`).
    public static let utility = "utility"

    /// Known only from a Lightroom catalog.
    public var isLightroom: Bool {
        switch self {
        case .year, .camera, .lens, .type, .location, .copies, .duplicates, .film, .subject: false
        case .keyword, .collection, .flag, .rating, .label: true
        }
    }
}

/// One value of a facet, with how many items have it given everything else that's chosen.
public struct LibraryFacetValue: Sendable, Hashable, Identifiable {
    /// What's matched: `2024`, `X-T4`, a root's path. Empty for an item with none — a photo
    /// with no camera in its headers.
    public let value: String
    public let title: String
    public let count: Int

    public var id: String { value }
}

/// What the library's narrowed to: values chosen in each facet, and words to find.
///
/// Values in one facet are alternatives (X-T4 or X100S); facets narrow each other (X-T4, in
/// 2024). Words must all be found in an item's names, folders, camera or lens, or in what's in
/// the photo.
public struct LibraryFilter: Sendable, Hashable, Codable {
    /// The photos that look like one.
    public struct Similar: Sendable, Hashable, Codable {
        /// The item they're like, and what it's called.
        public var id: String
        public var name: String
        /// By fingerprint, how far each is from it.
        public var distances: [String: Float]

        public init(id: String, name: String, photos: [SimilarPhoto]) {
            self.id = id
            self.name = name
            distances = Dictionary(photos.map { ($0.fingerprint, $0.distance) }, uniquingKeysWith: min)
        }

        /// How far an item is: its nearest file. Nil when it isn't among them.
        public func distance(of item: LibraryItem) -> Float? {
            item.analysis?.fingerprints.compactMap { distances[$0] }.min()
        }
    }

    /// The photos a description fits (`PhotoSearch`).
    public struct Described: Sendable, Hashable, Codable {
        /// `red bike in the snow`.
        public var words: String
        /// By fingerprint, how well each fits.
        public var scores: [String: Float]

        public init(words: String, scores: [String: Float]) {
            self.words = words
            self.scores = scores
        }

        /// How well an item fits: its best file. Nil when it doesn't.
        public func score(of item: LibraryItem) -> Float? {
            if let score = item.parts.compactMap({ scores[$0.content.fingerprint] }).max() { return score }
            // Unstacked, a JPEG whose RAW was looked at is still that picture.
            return item.analysis?.fingerprints.compactMap { scores[$0] }.max()
        }
    }

    public var selected: [LibraryFacet: Set<String>]
    public var text: String
    /// Only the photos that look like this one, the nearest first.
    public var similar: Similar?
    /// Only the photos these words describe, the best match first.
    public var described: Described?

    public init(
        selected: [LibraryFacet: Set<String>] = [:], text: String = "", similar: Similar? = nil, described: Described? = nil
    ) {
        self.selected = selected
        self.text = text
        self.similar = similar
        self.described = described
    }

    public var isEmpty: Bool {
        selected.values.allSatisfy(\.isEmpty) && words.isEmpty && similar == nil && described == nil
    }

    var words: [String] {
        text.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
    }
}

/// Every photo and video under the library's roots, each once however many copies it has,
/// newest first — and the means to narrow them down.
///
/// Made from the index in one go (`LibraryIndex.catalogRows`) and kept in memory: tens of
/// thousands of items narrow in milliseconds, which a query per facet wouldn't.
public struct LibraryCatalog: Sendable {
    public let roots: [LibraryRoot]
    /// Newest first, by capture time.
    public let items: [LibraryItem]

    /// Whether a Lightroom catalog's been read: its facets mean something.
    public let hasLightroom: Bool
    /// How many items Lightroom has something to say about.
    public let lightroomItems: Int
    /// How many items are frames of a film roll the library has details for: the Film facet
    /// means something.
    public let filmItems: Int
    /// How many items Vision has looked at: the Subject facet means something.
    public let analysedItems: Int
    /// How many items some location holds more than once: the Duplicates facet means something.
    public let duplicatedItems: Int

    /// `stacked` makes a RAW and its JPEG one item, as Locations does unless pairs are
    /// unstacked; they pair when they share a folder and a base name in any copy.
    /// `lightroom` is what a catalog holds (`LightroomCatalog`), found for each item by the
    /// path of any of its copies, or else by its name and when it was taken. `rolls` are the
    /// film rolls the library has details for, found by any copy's folder. `analyses` is what
    /// was worked out about each content; a file that has none goes by its pair's.
    public init(
        rows: [CatalogRow], roots: [LibraryRoot], stacked: Bool = true, lightroom: [LightroomPhoto] = [],
        rolls: FilmFolders = FilmFolders([]), analyses: [String: PhotoAnalysis] = [:]
    ) {
        self.roots = roots
        hasLightroom = !lightroom.isEmpty
        let lightroom = LightroomMatch(lightroom)
        let rootPaths = roots.map(\.path)
        let order = Dictionary(rootPaths.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })

        // Which root each folder is in: the innermost, should one be inside another.
        var rootOfFolder: [String: String] = [:]
        func root(of folder: String) -> String? {
            if let known = rootOfFolder[folder] { return known }
            let found = rootPaths.filter { LibraryItem.isUnder(folder, $0) }.max { $0.count < $1.count }
            rootOfFolder[folder] = found
            return found
        }

        var rollOfFolder: [String: RollDetailsRecord?] = [:]
        func roll(of parts: [LibraryItem.Part]) -> RollDetailsRecord? {
            guard !rolls.isEmpty else { return nil }
            for folder in parts.lazy.flatMap({ $0.copies.map(\.folder) }) {
                if let known = rollOfFolder[folder] {
                    if let known { return known }
                    continue
                }
                let found = rolls.roll(atFolder: folder)
                rollOfFolder[folder] = .some(found)
                if let found { return found }
            }
            return nil
        }

        // Copies of each content, and the shots the contents make up.
        var contents: [String: IndexedContent] = [:]
        var copies: [String: [IndexedFile]] = [:]
        var shots = Shots()
        var analysedShots: [String: String] = [:]
        for row in rows {
            guard root(of: row.file.folder) != nil else { continue }
            let fingerprint = row.file.fingerprint
            if analyses[fingerprint] != nil { analysedShots[row.file.shotKey] = fingerprint }
            contents[fingerprint] = row.content
            copies[fingerprint, default: []].append(row.file)
            if stacked {
                shots.add(fingerprint, shot: row.file.shotKey)
            } else {
                shots.add(fingerprint, shot: nil)
            }
        }

        func analysis(of parts: [LibraryItem.Part]) -> LibraryItem.ItemAnalysis? {
            guard !analyses.isEmpty else { return nil }
            let own = parts.compactMap { analyses[$0.content.fingerprint] }
            if !own.isEmpty { return LibraryItem.ItemAnalysis(own) }
            // Unstacked, a JPEG whose RAW was looked at is still that picture. A Live Photo's
            // movie isn't its still.
            let other = parts.lazy.filter { $0.kind != .video }.flatMap(\.copies).compactMap { analysedShots[$0.shotKey] }.first
            return LibraryItem.ItemAnalysis([other.flatMap { analyses[$0] }].compactMap(\.self))
        }

        var items: [LibraryItem] = []
        items.reserveCapacity(contents.count)
        for group in shots.groups() {
            let parts = group.compactMap { fingerprint -> LibraryItem.Part? in
                guard let content = contents[fingerprint], var files = copies[fingerprint] else { return nil }
                files.sort { a, b in
                    let (x, y) = (order[root(of: a.folder) ?? ""] ?? .max, order[root(of: b.folder) ?? ""] ?? .max)
                    return x != y ? x < y : a.path < b.path
                }
                return LibraryItem.Part(content: content, kind: files[0].kind, copies: files)
            }
            .sorted { a, b in
                a.kind != b.kind ? a.kind < b.kind : a.copies[0].name < b.copies[0].name
            }
            guard let first = parts.first else { continue }
            items.append(Self.item(
                parts, first: first, roots: rootPaths, root: root, lightroom: lightroom.photo(for: parts), roll: roll(of: parts),
                analysis: analysis(of: parts)
            ))
        }
        self.items = items.sorted { a, b in
            a.capture != b.capture ? a.capture > b.capture : a.name > b.name
        }
        lightroomItems = hasLightroom ? items.count { $0.lightroom != nil } : 0
        filmItems = rolls.isEmpty ? 0 : items.count { $0.roll != nil }
        analysedItems = analyses.isEmpty ? 0 : items.count { $0.analysis != nil }
        duplicatedItems = items.count { !$0.duplicatedIn.isEmpty }
    }

    /// When a file was taken: what its headers say, unless that's later than every copy of it
    /// was written (`CaptureTime.isLater`). Such a date is some clock's mistake, and the file is
    /// dated like one with no date in it, by its oldest copy's own. The index keeps what the
    /// file says, which is what Lightroom has too; this is only what's believed of it.
    static func capture(of part: LibraryItem.Part) -> CaptureTime {
        let written = part.copies.map(\.modified)
        guard let read = part.content.captureTime else {
            return CaptureTime(fileDate: Date(timeIntervalSince1970: part.copies[0].modified))
        }
        guard let newest = written.max(), let oldest = written.min(),
              read.isLater(thanFileWritten: Date(timeIntervalSince1970: newest))
        else { return read }
        return CaptureTime(fileDate: Date(timeIntervalSince1970: oldest))
    }

    private static func item(
        _ parts: [LibraryItem.Part], first: LibraryItem.Part, roots: [String], root: (String) -> String?,
        lightroom: LightroomPhoto?, roll: RollDetailsRecord?, analysis: LibraryItem.ItemAnalysis?
    ) -> LibraryItem {
        // Dated and described by the picture a camera showed, as an import is.
        let preview = parts.first { $0.kind == .image } ?? first
        let held = Set(parts.flatMap { $0.copies.compactMap { root($0.folder) } })
        // Where each file's copies are, a file at a time: a shot is as safe as its least copied file.
        var only = Set<String>()
        var twice = Set<String>()
        var fewest = Int.max
        for part in parts {
            var copies: [String: Int] = [:]
            for copy in part.copies {
                if let root = root(copy.folder) { copies[root, default: 0] += 1 }
            }
            fewest = min(fewest, copies.count)
            if copies.count == 1, let root = copies.keys.first { only.insert(root) }
            twice.formUnion(copies.filter { $0.value > 1 }.keys)
        }
        let names = Set(parts.flatMap { $0.copies.map(\.name) })
        let folders = Set(parts.flatMap { $0.copies.map { file in
            root(file.folder).map { String(file.folder.dropFirst($0.count)) } ?? file.folder
        } })
        var camera = preview.content.cameraModel ?? parts.lazy.compactMap(\.content.cameraModel).first
        let lens = preview.content.lensModel ?? parts.lazy.compactMap(\.content.lensModel).first
        let film = roll?.details
        if let film {
            // A scan's headers name the scanner, or nothing: the roll knows the camera.
            camera = film.camera ?? camera.flatMap { ImportProfile.isScanner(make: nil, model: $0) ? nil : $0 }
        }
        var words = [camera, lens, lightroom?.caption, film?.stock, film?.labRoll].compactMap { $0 }
        words += Array(names) + Array(folders)
        words += (lightroom?.keywords ?? []) + (lightroom?.collections ?? [])
        if let analysis { words += analysis.subjects + [analysis.text] }
        let search = words.joined(separator: "\n")
        let aspect = preview.content.width.flatMap { width in
            preview.content.height.flatMap { $0 > 0 && width > 0 ? Double(width) / Double($0) : nil }
        }
        return LibraryItem(
            id: first.content.fingerprint,
            name: (first.copies[0].name as NSString).deletingPathExtension,
            // A scan's own date is when it was scanned.
            capture: film.map { CaptureTime(assigned: $0.day) } ?? capture(of: preview),
            parts: parts,
            roots: roots.filter(held.contains),
            onlyIn: roots.filter(only.contains),
            locationCount: fewest,
            duplicatedIn: roots.filter(twice.contains),
            camera: camera,
            lens: lens,
            types: parts.map { typeLabel($0.copies[0].name) },
            aspect: aspect,
            lightroom: lightroom,
            roll: roll,
            analysis: analysis,
            searchText: search.lowercased()
        )
    }

    /// `JPEG` for `.jpg` and `.jpeg`, `HEIF` for `.heic`, `.heif` and Fujifilm's `.hif`,
    /// `TIFF` for both spellings; otherwise the extension, `RAF`.
    static func typeLabel(_ name: String) -> String {
        let ext = (name as NSString).pathExtension.uppercased()
        switch ext {
        case "JPG", "JPEG": return "JPEG"
        case "HEIC", "HEIF", "HIF": return "HEIF"
        case "TIF", "TIFF": return "TIFF"
        default: return ext
        }
    }

    // MARK: Narrowing

    public struct Result: Sendable {
        /// Newest first, or — narrowed to photos like one, or that fit a description — the nearest
        /// or the best match first.
        public let items: [LibraryItem]
        /// Each facet's values, counted over the items every *other* facet and the words let
        /// through — so choosing a camera narrows the lenses, and the cameras stay there to
        /// choose another.
        public let facets: [LibraryFacet: [LibraryFacetValue]]
    }

    public func apply(_ filter: LibraryFilter) -> Result {
        let facets = LibraryFacet.allCases
        let selected = facets.map { filter.selected[$0] ?? [] }
        let words = filter.words
        var counts = Array(repeating: [String: Int](), count: facets.count)
        var matching: [LibraryItem] = []

        for item in items {
            if !words.isEmpty, !words.allSatisfy(item.searchText.contains) { continue }
            if let similar = filter.similar, similar.distance(of: item) == nil { continue }
            if let described = filter.described, described.score(of: item) == nil { continue }
            let values = facets.map { Self.values(of: $0, for: item) }
            // The facets that leave this item out.
            var failing: [Int] = []
            for index in facets.indices where !selected[index].isEmpty {
                if !values[index].contains(where: selected[index].contains) {
                    failing.append(index)
                    if failing.count > 1 { break }
                }
            }
            switch failing.count {
            case 0:
                matching.append(item)
                for index in facets.indices {
                    for value in values[index] { counts[index][value, default: 0] += 1 }
                }
            case 1:
                // Counted in the one facet that leaves it out: choosing that value lets it in.
                let index = failing[0]
                for value in values[index] { counts[index][value, default: 0] += 1 }
            default:
                break
            }
        }

        var result: [LibraryFacet: [LibraryFacetValue]] = [:]
        for (index, facet) in facets.enumerated() {
            var shown = counts[index]
            // A value that's chosen stays, so it can be unchosen.
            for value in selected[index] where shown[value] == nil { shown[value] = 0 }
            result[facet] = sorted(shown.map { value, count in
                LibraryFacetValue(value: value, title: title(of: value, in: facet), count: count)
            }, facet)
        }
        if let similar = filter.similar {
            let distances = matching.map { similar.distance(of: $0) ?? .infinity }
            // The photo itself is first, whatever else is as near: a second copy that was edited.
            let order = matching.indices.sorted { a, b in
                let (x, y) = (matching[a].id == similar.id, matching[b].id == similar.id)
                if x != y { return x }
                return distances[a] != distances[b] ? distances[a] < distances[b] : a < b
            }
            matching = order.map { matching[$0] }
        } else if let described = filter.described {
            let scores = matching.map { described.score(of: $0) ?? 0 }
            // As good a match, the newest first.
            let order = matching.indices.sorted { a, b in scores[a] != scores[b] ? scores[a] > scores[b] : a < b }
            matching = order.map { matching[$0] }
        }
        return Result(items: matching, facets: result)
    }

    /// An item Lightroom doesn't have has no value in its facets: choosing any leaves it out.
    /// Nor does one that isn't a frame of a film roll in Film, or that hasn't been looked at in
    /// Subject.
    static func values(of facet: LibraryFacet, for item: LibraryItem) -> [String] {
        switch facet {
        case .year: return [String(format: "%04d", item.capture.year)]
        case .camera: return [item.camera ?? ""]
        case .lens: return [item.lens ?? ""]
        case .type: return Array(Set(item.types))
        case .location: return item.roots
        case .copies: return item.onlyIn.isEmpty ? [String(item.locationCount)] : item.onlyIn
        case .duplicates: return item.duplicatedIn
        case .film: return item.roll.map { [$0.stock ?? ""] } ?? []
        case .subject:
            guard let analysis = item.analysis else { return [] }
            let subjects = analysis.subjects + (analysis.isUtility ? [LibraryFacet.utility] : [])
            return subjects.isEmpty ? [""] : subjects
        case .keyword:
            guard let lightroom = item.lightroom else { return [] }
            return lightroom.keywords.isEmpty ? [""] : lightroom.keywords
        case .collection: return item.lightroom?.collections ?? []
        case .flag:
            guard let lightroom = item.lightroom else { return [] }
            return [lightroom.pick > 0 ? "picked" : lightroom.pick < 0 ? "rejected" : ""]
        case .rating: return item.lightroom.map { [String($0.rating ?? 0)] } ?? []
        case .label: return item.lightroom.map { [$0.label ?? ""] } ?? []
        }
    }

    private func title(of value: String, in facet: LibraryFacet) -> String {
        switch facet {
        case .camera where value.isEmpty: "Unknown Camera"
        case .lens where value.isEmpty: "Unknown Lens"
        case .location, .duplicates: name(ofRoot: value)
        case .copies: Int(value).map { "In \($0) Locations" } ?? "Only in \(name(ofRoot: value))"
        case .film where value.isEmpty: "Unknown Film"
        case .subject where value.isEmpty: "Nothing Recognised"
        case .subject where value == LibraryFacet.utility: "Screenshots & Receipts"
        case .subject: value.prefix(1).uppercased() + value.dropFirst()
        case .keyword where value.isEmpty: "No Keywords"
        case .flag: value == "picked" ? "Picked" : value == "rejected" ? "Rejected" : "Unflagged"
        case .rating: Int(value).map { $0 > 0 ? String(repeating: "★", count: min($0, 5)) : "Unrated" } ?? value
        case .label where value.isEmpty: "No Label"
        default: value
        }
    }

    private func name(ofRoot path: String) -> String {
        roots.first { $0.path == path }?.name ?? path
    }

    private func sorted(_ values: [LibraryFacetValue], _ facet: LibraryFacet) -> [LibraryFacetValue] {
        switch facet {
        case .year:
            return values.sorted { $0.value > $1.value }
        case .location, .duplicates:
            let order = roots.map(\.path)
            return values.sorted { (order.firstIndex(of: $0.value) ?? .max) < (order.firstIndex(of: $1.value) ?? .max) }
        case .copies:
            // What has one home first, a location at a time; then what's in two, in three.
            let order = roots.map(\.path)
            return values.sorted { a, b in
                let (x, y) = (Int(a.value), Int(b.value))
                if let x, let y { return x < y }
                if (x == nil) != (y == nil) { return x == nil }
                return (order.firstIndex(of: a.value) ?? .max) < (order.firstIndex(of: b.value) ?? .max)
            }
        case .rating:
            return values.sorted { (Int($0.value) ?? 0) > (Int($1.value) ?? 0) }
        case .flag:
            let order = ["picked", "", "rejected"]
            return values.sorted { (order.firstIndex(of: $0.value) ?? .max) < (order.firstIndex(of: $1.value) ?? .max) }
        case .camera, .lens, .type, .film, .subject, .keyword, .collection, .label:
            // Unknown last; otherwise the most used first.
            return values.sorted { a, b in
                if a.value.isEmpty != b.value.isEmpty { return b.value.isEmpty }
                if a.count != b.count { return a.count > b.count }
                return a.title.localizedStandardCompare(b.title) == .orderedAscending
            }
        }
    }
}

extension LibraryCatalog.Result {
    /// The items by the day they were taken: the newest day first, and each day's items in
    /// the order they were taken, as the iCloud Photos view and the import grid show a day.
    public var days: [(day: DayKey, items: [LibraryItem])] {
        var days: [(day: DayKey, items: [LibraryItem])] = []
        for item in items {
            let day = item.capture.dayKey
            if days.last?.day == day {
                days[days.count - 1].items.append(item)
            } else {
                days.append((day, [item]))
            }
        }
        return days.map { ($0.day, $0.items.reversed()) }
    }
}

/// Finds what a Lightroom catalog holds about an item: each of its files by the path of any
/// of its copies, and failing that by its base name and when it was taken, for a copy
/// Lightroom knows at another path (a phone photo Lightroom has in `~/Pictures`, which the
/// backup has under its own folder).
///
/// Lightroom keeps a RAW and its JPEG as one photo, or — with "Treat JPEG files next to raw
/// files as separate photos" — as two, and then a flag or stars can be on either. Both are
/// one item here, so what's found for each file is put together (`LightroomPhoto.merged`).
private struct LightroomMatch {
    private var byPath: [String: LightroomPhoto] = [:]
    private var byLowercasedPath: [String: LightroomPhoto] = [:]
    private var byNameAndTime: [String: LightroomPhoto] = [:]

    init(_ photos: [LightroomPhoto]) {
        for photo in photos {
            byPath[photo.path] = byPath[photo.path] ?? photo
            byLowercasedPath[photo.path.lowercased()] = byLowercasedPath[photo.path.lowercased()] ?? photo
            if let capture = photo.capture {
                let key = Self.key((photo.name as NSString).deletingPathExtension, capture)
                byNameAndTime[key] = byNameAndTime[key] ?? photo
            }
        }
    }

    func photo(for parts: [LibraryItem.Part]) -> LightroomPhoto? {
        guard !byPath.isEmpty else { return nil }
        var found: [LightroomPhoto] = []
        for part in parts {
            if let photo = part.copies.lazy.compactMap({ byPath[$0.path] }).first
                ?? part.copies.lazy.compactMap({ byLowercasedPath[$0.path.lowercased()] }).first {
                found.append(photo)
            }
        }
        if found.isEmpty {
            for part in parts {
                let key = Self.key((part.copies[0].name as NSString).deletingPathExtension, part.content.capture)
                if let photo = byNameAndTime[key] { found.append(photo) }
            }
        }
        var seen = Set<String>()
        return LightroomPhoto.merged(found.filter { seen.insert($0.path).inserted })
    }

    private static func key(_ base: String, _ capture: String) -> String {
        base.lowercased() + "|" + capture
    }
}

/// Contents that make up one shot: a RAW and its JPEG share a folder and a base name, in
/// any copy. Joined as they're found, so a pair seen whole in one folder is one shot
/// wherever else its parts are.
private struct Shots {
    private var parent: [String: String] = [:]
    private var firstOfShot: [String: String] = [:]
    private var order: [String] = []

    mutating func add(_ fingerprint: String, shot: String?) {
        if parent[fingerprint] == nil {
            parent[fingerprint] = fingerprint
            order.append(fingerprint)
        }
        guard let shot else { return }
        if let other = firstOfShot[shot] {
            union(fingerprint, other)
        } else {
            firstOfShot[shot] = fingerprint
        }
    }

    private mutating func find(_ fingerprint: String) -> String {
        var root = fingerprint
        while let next = parent[root], next != root { root = next }
        // Shortened, so the next find is quick.
        var node = fingerprint
        while let next = parent[node], next != root {
            parent[node] = root
            node = next
        }
        return root
    }

    private mutating func union(_ a: String, _ b: String) {
        let (x, y) = (find(a), find(b))
        if x != y { parent[x] = y }
    }

    mutating func groups() -> [[String]] {
        var groups: [String: [String]] = [:]
        for fingerprint in order { groups[find(fingerprint), default: []].append(fingerprint) }
        return Array(groups.values)
    }
}