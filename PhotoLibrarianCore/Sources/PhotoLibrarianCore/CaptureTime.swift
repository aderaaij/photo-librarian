import Foundation

/// When a shot was taken, as the camera's clock read it.
///
/// Kept as wall-clock components with no time zone on purpose. EXIF `DateTimeOriginal`
/// carries none, and the folder a photo lands in is the date the camera showed: going
/// through `Date` would move a 23:30 shot taken in Tokyo into the next day's folder on a
/// Mac set to Lisbon.
public struct CaptureTime: Sendable, Hashable, Codable, Comparable, CustomStringConvertible {
    public let year: Int
    public let month: Int
    public let day: Int
    public let hour: Int
    public let minute: Int
    public let second: Int
    public let source: Source

    public enum Source: String, Sendable, Codable {
        /// Read from the file's EXIF or TIFF date.
        case exif
        /// Read from a movie's QuickTime creation date, which a phone writes in local time.
        case movie
        /// The file's modification date — what the camera stamped when it wrote the file.
        case fileDate
        /// Given at import rather than read from a file — a film roll's development day.
        case assigned
    }

    public init?(
        year: Int, month: Int, day: Int, hour: Int = 0, minute: Int = 0, second: Int = 0,
        source: Source
    ) {
        guard (1...9999).contains(year), (1...12).contains(month), (1...31).contains(day),
              (0...23).contains(hour), (0...59).contains(minute), (0...60).contains(second)
        else { return nil }
        self.year = year
        self.month = month
        self.day = day
        self.hour = hour
        self.minute = minute
        self.second = second
        self.source = source
    }

    /// Parses EXIF's `yyyy:MM:dd HH:mm:ss`. Sub-seconds or an offset after it are ignored.
    /// A camera whose clock was never set writes zeros, which fail — callers fall back to
    /// the file date.
    public init?(exif: String) {
        let numbers = exif.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        guard numbers.count >= 6 else { return nil }
        self.init(
            year: numbers[0], month: numbers[1], day: numbers[2],
            hour: numbers[3], minute: numbers[4], second: numbers[5], source: .exif
        )
    }

    /// Parses a QuickTime `creationdate`, e.g. `2025-08-04T21:14:03+0100`. An iPhone writes
    /// the local time and its offset, so the digits are the clock the phone showed. A date
    /// in UTC (`…Z`) is an instant instead, and reads on `timeZone`'s clock.
    public init?(quickTime: String, timeZone: TimeZone = .current) {
        let text = quickTime.trimmingCharacters(in: .whitespaces)
        if text.hasSuffix("Z") {
            guard let date = try? Date(text, strategy: .iso8601) else { return nil }
            self.init(fileDate: date, timeZone: timeZone)
            return
        }
        let numbers = text.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        guard numbers.count >= 6 else { return nil }
        self.init(
            year: numbers[0], month: numbers[1], day: numbers[2],
            hour: numbers[3], minute: numbers[4], second: numbers[5], source: .movie
        )
    }

    /// What the clock read at `date` in `timeZone`.
    public init(fileDate date: Date, timeZone: TimeZone = .current) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        year = c.year ?? 1970
        month = c.month ?? 1
        day = c.day ?? 1
        hour = c.hour ?? 0
        minute = c.minute ?? 0
        second = c.second ?? 0
        source = .fileDate
    }

    /// Noon on `day`: a date given at import, like the day a film roll was developed.
    public init(assigned day: DayKey) {
        year = day.year
        month = day.month
        self.day = day.day
        hour = 12
        minute = 0
        second = 0
        source = .assigned
    }

    /// How far a date in a file may be ahead of the file's own and still be believed. Clocks
    /// are at most 26 hours apart, and a file's date is read on this Mac's.
    public static let slack: TimeInterval = 2 * 86_400

    /// Whether this is a date its file can't have been taken on: later than the file was last
    /// written. Nothing holds a photo before the photo's taken, so the clock that wrote the date
    /// was wrong: a lab's scanner a year ahead dated two rolls to a day that hadn't come.
    /// Only a date read from inside the file can be; `written` is read on `timeZone`'s clock.
    public func isLater(thanFileWritten written: Date, timeZone: TimeZone = .current) -> Bool {
        guard source == .exif || source == .movie else { return false }
        return self > CaptureTime(fileDate: written.addingTimeInterval(Self.slack), timeZone: timeZone)
    }

    public var dayKey: DayKey { DayKey(year: year, month: month, day: day) }

    /// `14:03`, for captions.
    public var timeOfDay: String { String(format: "%02d:%02d", hour, minute) }

    public var description: String {
        String(format: "%04d-%02d-%02d %02d:%02d:%02d", year, month, day, hour, minute, second)
    }

    public static func < (a: CaptureTime, b: CaptureTime) -> Bool {
        (a.year, a.month, a.day, a.hour, a.minute, a.second)
            < (b.year, b.month, b.day, b.hour, b.minute, b.second)
    }
}

/// A calendar day as the camera saw it — what the import grid groups by.
public struct DayKey: Sendable, Hashable, Comparable, Codable, Identifiable, CustomStringConvertible {
    public let year: Int
    public let month: Int
    public let day: Int

    public init(year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    /// The day `date` falls on in `timeZone` — how a date picker's answer becomes a day.
    public init(_ date: Date, timeZone: TimeZone = .current) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        self.init(year: components.year ?? 1970, month: components.month ?? 1, day: components.day ?? 1)
    }

    public var id: String { description }

    public var description: String { String(format: "%04d-%02d-%02d", year, month, day) }

    /// Noon that day in the current time zone. Only ever used to format a heading.
    public var noon: Date? {
        DateComponents(
            calendar: Calendar(identifier: .gregorian), timeZone: .current,
            year: year, month: month, day: day, hour: 12
        ).date
    }

    public static func < (a: DayKey, b: DayKey) -> Bool {
        (a.year, a.month, a.day) < (b.year, b.month, b.day)
    }
}
