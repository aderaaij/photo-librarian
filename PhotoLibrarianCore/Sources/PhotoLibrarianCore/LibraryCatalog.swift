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
    public let camera: String?
    public let lens: String?
    /// `RAF`, `JPEG`, `MOV`: one for each part.
    public let types: [String]
    /// Width over height as it's shown, when its headers said.
    public let aspect: Double?
    /// Lower-cased: its names, the folders it's in, its camera and lens.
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

    public var title: String {
        switch self {
        case .year: "Date"
        case .camera: "Camera"
        case .lens: "Lens"
        case .type: "File Type"
        case .location: "Location"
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
/// 2024). Words must all be found in an item's names, folders, camera or lens.
public struct LibraryFilter: Sendable, Hashable, Codable {
    public var selected: [LibraryFacet: Set<String>]
    public var text: String

    public init(selected: [LibraryFacet: Set<String>] = [:], text: String = "") {
        self.selected = selected
        self.text = text
    }

    public var isEmpty: Bool { selected.values.allSatisfy(\.isEmpty) && words.isEmpty }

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

    /// `stacked` makes a RAW and its JPEG one item, as Locations does unless pairs are
    /// unstacked; they pair when they share a folder and a base name in any copy.
    public init(rows: [CatalogRow], roots: [LibraryRoot], stacked: Bool = true) {
        self.roots = roots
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

        // Copies of each content, and the shots the contents make up.
        var contents: [String: IndexedContent] = [:]
        var copies: [String: [IndexedFile]] = [:]
        var shots = Shots()
        for row in rows {
            guard root(of: row.file.folder) != nil else { continue }
            let fingerprint = row.file.fingerprint
            contents[fingerprint] = row.content
            copies[fingerprint, default: []].append(row.file)
            if stacked {
                let base = (row.file.name as NSString).deletingPathExtension.lowercased()
                shots.add(fingerprint, shot: row.file.folder + "/" + base)
            } else {
                shots.add(fingerprint, shot: nil)
            }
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
            items.append(Self.item(parts, first: first, roots: rootPaths, root: root))
        }
        self.items = items.sorted { a, b in
            a.capture != b.capture ? a.capture > b.capture : a.name > b.name
        }
    }

    private static func item(
        _ parts: [LibraryItem.Part], first: LibraryItem.Part, roots: [String], root: (String) -> String?
    ) -> LibraryItem {
        // Dated and described by the picture a camera showed, as an import is.
        let preview = parts.first { $0.kind == .image } ?? first
        let held = Set(parts.flatMap { $0.copies.compactMap { root($0.folder) } })
        let names = Set(parts.flatMap { $0.copies.map(\.name) })
        let folders = Set(parts.flatMap { $0.copies.map { file in
            root(file.folder).map { String(file.folder.dropFirst($0.count)) } ?? file.folder
        } })
        let camera = preview.content.cameraModel ?? parts.lazy.compactMap(\.content.cameraModel).first
        let lens = preview.content.lensModel ?? parts.lazy.compactMap(\.content.lensModel).first
        let search = ([camera, lens].compactMap { $0 } + Array(names) + Array(folders)).joined(separator: "\n")
        let aspect = preview.content.width.flatMap { width in
            preview.content.height.flatMap { $0 > 0 && width > 0 ? Double(width) / Double($0) : nil }
        }
        return LibraryItem(
            id: first.content.fingerprint,
            name: (first.copies[0].name as NSString).deletingPathExtension,
            capture: preview.content.captureTime ?? CaptureTime(fileDate: Date(timeIntervalSince1970: preview.copies[0].modified)),
            parts: parts,
            roots: roots.filter(held.contains),
            camera: camera,
            lens: lens,
            types: parts.map { typeLabel($0.copies[0].name) },
            aspect: aspect,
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
        /// Newest first.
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
        return Result(items: matching, facets: result)
    }

    static func values(of facet: LibraryFacet, for item: LibraryItem) -> [String] {
        switch facet {
        case .year: [String(format: "%04d", item.capture.year)]
        case .camera: [item.camera ?? ""]
        case .lens: [item.lens ?? ""]
        case .type: Array(Set(item.types))
        case .location: item.roots
        }
    }

    private func title(of value: String, in facet: LibraryFacet) -> String {
        switch facet {
        case .camera where value.isEmpty: "Unknown Camera"
        case .lens where value.isEmpty: "Unknown Lens"
        case .location: roots.first { $0.path == value }?.name ?? value
        default: value
        }
    }

    private func sorted(_ values: [LibraryFacetValue], _ facet: LibraryFacet) -> [LibraryFacetValue] {
        switch facet {
        case .year:
            return values.sorted { $0.value > $1.value }
        case .location:
            let order = roots.map(\.path)
            return values.sorted { (order.firstIndex(of: $0.value) ?? .max) < (order.firstIndex(of: $1.value) ?? .max) }
        case .camera, .lens, .type:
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
