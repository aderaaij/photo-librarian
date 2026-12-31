import Foundation

/// An asset of the Photos library as the panel under the menu bar icon lists it: what PhotoKit
/// gives with the asset itself, for the whole library at once.
public struct PhotosEntry: Sendable, Hashable, Identifiable {
    /// The local identifier.
    public let id: String
    public let created: Date?
    /// When the asset or a detail of it last changed.
    public let modified: Date?
    public let isVideo: Bool
    public let isFavorite: Bool
    public let isLivePhoto: Bool
    public let width: Int
    public let height: Int
    public let duration: Double

    public init(
        id: String, created: Date?, modified: Date?, isVideo: Bool = false, isFavorite: Bool = false, isLivePhoto: Bool = false,
        width: Int = 0, height: Int = 0, duration: Double = 0
    ) {
        self.id = id
        self.created = created
        self.modified = modified
        self.isVideo = isVideo
        self.isFavorite = isFavorite
        self.isLivePhoto = isLivePhoto
        self.width = width
        self.height = height
        self.duration = duration
    }

    /// Width over height; 3:2 when Photos doesn't say.
    public var aspect: Double { width > 0 && height > 0 ? Double(width) / Double(height) : 1.5 }
}

/// What's written about an asset in Photos. Read apart from the assets: it takes seconds for a
/// library, where they take a fraction of one.
public struct PhotosWords: Sendable, Hashable {
    /// The asset's `modified` when it was read.
    public let modified: Date?
    public let filename: String?
    public let caption: String?
    public let keywords: [String]

    public init(modified: Date?, filename: String?, caption: String? = nil, keywords: [String] = []) {
        self.modified = modified
        self.filename = filename
        self.caption = caption
        self.keywords = keywords
    }
}

/// The quick choices beside the search. Several narrow each other.
public enum PhotosChoice: String, Sendable, CaseIterable, Identifiable {
    case favorites
    case notImported
    /// Exports of photos in the archive.
    case exports
    case videos

    public var id: Self { self }

    /// The choices with this one switched. What's an export is never "not imported", so choosing
    /// one of those lets go of the other.
    public func toggled(in choices: Set<PhotosChoice>) -> Set<PhotosChoice> {
        var choices = choices
        guard choices.remove(self) == nil else { return choices }
        if self == .exports { choices.remove(.notImported) }
        if self == .notImported { choices.remove(.exports) }
        choices.insert(self)
        return choices
    }
}

/// What the archive holds of the Photos library, and what counts as holding it.
public struct PhotosArchiveRules: Sendable {
    public var archive: [String: PhotosArchiveState]
    public var exports: [String: PhotosExportRecord]
    /// A RAW pair's rendered picture has to be there too.
    public var needsRendered: Bool
    /// So has a Live Photo's movie.
    public var needsLiveMovie: Bool

    public init(
        archive: [String: PhotosArchiveState] = [:], exports: [String: PhotosExportRecord] = [:],
        needsRendered: Bool = false, needsLiveMovie: Bool = false
    ) {
        self.archive = archive
        self.exports = exports
        self.needsRendered = needsRendered
        self.needsLiveMovie = needsLiveMovie
    }

    /// As "Not Imported" has it: an export of a photo that's there isn't waiting to be.
    func isNotImported(_ entry: PhotosEntry) -> Bool {
        guard exports[entry.id] == nil else { return false }
        guard let state = archive[entry.id], state.hasMain else { return true }
        return needsRendered && !state.hasRendered || needsLiveMovie && entry.isLivePhoto && !state.hasLiveMovie
    }
}

/// Finds assets by words, in memory: a keystroke asks PhotoKit nothing.
///
/// A word is found in the asset's name, its caption and keywords, and for a Lightroom export the
/// name of the photo it was made from, whatever the case or accents. Or it's when the asset was
/// taken: `2025`, `august`, `2025-08`, `2025-08-04`. Every word has to be found. Nothing here knows
/// what's in a picture.
public struct PhotosSearch: Sendable {
    public let entries: [PhotosEntry]
    private let texts: [String]
    private let days: [DateComponents?]
    private let months: [[String]]

    /// - Parameter names: names the app's own records have, by asset: what there is to go by until
    ///   Photos' are read, and before macOS 27, which gives them.
    public init(
        _ entries: [PhotosEntry], words: [String: PhotosWords], names: [String: [String]] = [:],
        exports: [String: PhotosExportRecord] = [:], calendar: Calendar = .current, locale: Locale = .current
    ) {
        self.entries = entries
        texts = entries.map { entry in
            let words = words[entry.id]
            let export = exports[entry.id]
            let all = [words?.filename, words?.caption, export?.fileName, export?.sourceName].compactMap { $0 }
                + (words?.keywords ?? []) + (names[entry.id] ?? [])
            return Self.folded(all.joined(separator: "\n"))
        }
        days = entries.map { $0.created.map { calendar.dateComponents([.year, .month, .day], from: $0) } }
        months = Self.monthNames(locale)
    }

    static func folded(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// Each month's names, in the user's language and in English.
    private static func monthNames(_ locale: Locale) -> [[String]] {
        var names = Array(repeating: [String](), count: 12)
        for locale in [locale, Locale(identifier: "en_US")] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.locale = locale
            for symbols in [calendar.monthSymbols, calendar.standaloneMonthSymbols] {
                for (month, name) in symbols.enumerated() where month < 12 { names[month].append(folded(name)) }
            }
        }
        return names
    }

    /// Which entries, by their place, in the order they came.
    public func find(_ words: String, choices: Set<PhotosChoice> = [], rules: PhotosArchiveRules = PhotosArchiveRules()) -> [Int] {
        let words = Self.folded(words).split(whereSeparator: \.isWhitespace).map { (text: String($0), date: date(String($0))) }
        guard !words.isEmpty || !choices.isEmpty else { return Array(entries.indices) }
        return entries.indices.filter { index in
            let entry = entries[index]
            for choice in choices {
                let isIn = switch choice {
                case .favorites: entry.isFavorite
                case .videos: entry.isVideo
                case .exports: rules.exports[entry.id] != nil
                case .notImported: rules.isNotImported(entry)
                }
                if !isIn { return false }
            }
            return words.allSatisfy { word in
                if let date = word.date, let day = days[index], date.holds(day) { return true }
                return texts[index].contains(word.text)
            }
        }
    }

    // MARK: Dates

    /// When a word says something was taken.
    struct When: Equatable {
        var year: Int?
        /// More than one when it's only the start of a name: `jan` in a language with two.
        var months: Set<Int> = []
        var day: Int?

        func holds(_ date: DateComponents) -> Bool {
            (year == nil || year == date.year) && (months.isEmpty || months.contains(date.month ?? 0)) && (day == nil || day == date.day)
        }
    }

    /// `2025`; `aug` and longer; `2025-08`, `08/2025`; `2025-08-04`. A day before a year isn't read:
    /// 4/8/2025 is two different days.
    func date(_ word: String) -> When? {
        let parts = word.split(omittingEmptySubsequences: false) { "-/.".contains($0) }.map(String.init)
        let numbers = parts.compactMap { part in part.allSatisfy(\.isNumber) ? Int(part) : nil }
        func isYear(_ index: Int) -> Bool { parts[index].count == 4 && (1800...2199).contains(numbers[index]) }
        if numbers.count == parts.count {
            switch numbers.count {
            case 1 where isYear(0): return When(year: numbers[0])
            case 2 where isYear(0) && (1...12).contains(numbers[1]): return When(year: numbers[0], months: [numbers[1]])
            case 2 where isYear(1) && (1...12).contains(numbers[0]): return When(year: numbers[1], months: [numbers[0]])
            case 3 where isYear(0) && (1...12).contains(numbers[1]) && (1...31).contains(numbers[2]):
                return When(year: numbers[0], months: [numbers[1]], day: numbers[2])
            default: return nil
            }
        }
        guard word.count >= 3 else { return nil }
        let named = months.indices.filter { month in months[month].contains { $0.hasPrefix(word) } }
        return named.isEmpty ? nil : When(months: Set(named.map { $0 + 1 }))
    }
}
