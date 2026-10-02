import Foundation

/// The date a folder is named for, in an archive filed by date: `2026/09/25` is a day,
/// `2026/09` a month and `2026` a year — and so is Lightroom's `2026-09-25`, with or without
/// words after it. Wall-clock digits, like the capture dates the folders are filed by.
///
/// Read from the end of the path only, so it doesn't matter where the archive starts.
/// Anything else — `film`, a roll, `2024-mac-variants` — isn't a date.
public enum FolderDate: Hashable, Sendable {
    case day(year: Int, month: Int, day: Int)
    case month(year: Int, month: Int)
    case year(Int)

    public init?(_ folder: URL) {
        self.init(pathComponents: folder.standardizedFileURL.pathComponents)
    }

    public init?(pathComponents: [String]) {
        guard let last = pathComponents.last else { return nil }
        if let date = Self.lightroomDay(last) {
            self = date
            return
        }
        let tail = Array(pathComponents.suffix(3))
        if tail.count == 3, let year = Self.year(tail[0]), let month = Self.month(tail[1]),
           let day = Self.number(tail[2], digits: 1...2), Self.isDay(year, month, day) {
            self = .day(year: year, month: month, day: day)
        } else if tail.count >= 2, let year = Self.year(tail[tail.count - 2]), let month = Self.month(last) {
            self = .month(year: year, month: month)
        } else if let year = Self.year(last) {
            self = .year(year)
        } else {
            return nil
        }
    }

    /// `2026-09-25`, `2026-09-25 Lisbon`, `2026-09-25_2`.
    private static func lightroomDay(_ name: String) -> FolderDate? {
        let parts = name.prefix(10).split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, parts[1].count == 2, parts[2].count == 2,
              let year = year(parts[0]), let month = month(parts[1]),
              let day = number(parts[2], digits: 2...2), isDay(year, month, day)
        else { return nil }
        let rest = name.dropFirst(10)
        guard rest.isEmpty || rest.first == " " || rest.first == "_" || rest.first == "-" else { return nil }
        return .day(year: year, month: month, day: day)
    }

    private static func year(_ name: String) -> Int? {
        number(name, digits: 4...4).flatMap { (1800...2199).contains($0) ? $0 : nil }
    }

    private static func month(_ name: String) -> Int? {
        number(name, digits: 1...2).flatMap { (1...12).contains($0) ? $0 : nil }
    }

    private static func number(_ name: String, digits: ClosedRange<Int>) -> Int? {
        guard digits.contains(name.count), name.allSatisfy(\.isASCIIDigit) else { return nil }
        return Int(name)
    }

    private static func isDay(_ year: Int, _ month: Int, _ day: Int) -> Bool {
        let calendar = Calendar(identifier: .gregorian)
        return DateComponents(calendar: calendar, year: year, month: month, day: day).isValidDate
    }
}
