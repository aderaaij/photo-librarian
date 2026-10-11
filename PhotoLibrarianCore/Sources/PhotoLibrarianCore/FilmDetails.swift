import Foundation

/// What a roll of film can't say about itself. Scans carry the scanner and the day they were
/// scanned, not the camera, the film or when it was shot. So this is typed in, or guessed from
/// the lab's folder and file names, and kept in the app's library (`RollDetailsRecord`).
/// Nothing here is ever written into the scans (the one rule).
public struct FilmDetails: Sendable, Hashable, Codable {
    /// The day it was developed: the one date every roll has exactly one of, so it decides
    /// the roll's year folder and starts its folder's name.
    public var developed: DayKey
    public var camera: String?
    /// As it's shown, `Kodak Gold 200` (`FilmStock`).
    public var stock: String?
    /// Stops pushed (+) or pulled (−) in development. Nil at box speed.
    public var push: Int?
    /// The lab's number for the roll, which is on the negatives' sleeve: `8264`.
    public var labRoll: String?
    /// When it was shot, if known. A roll can run across New Year, and so can this.
    public var shotFrom: DayKey?
    public var shotTo: DayKey?

    public init(
        developed: DayKey, camera: String? = nil, stock: String? = nil, push: Int? = nil, labRoll: String? = nil,
        shotFrom: DayKey? = nil, shotTo: DayKey? = nil
    ) {
        self.developed = developed
        self.camera = camera
        self.stock = stock
        self.push = push
        self.labRoll = labRoll
        self.shotFrom = shotFrom
        self.shotTo = shotTo
    }

    public var filmStock: FilmStock? { stock.map(FilmStock.init) }

    /// The speed it was exposed at: the box speed, doubled for each stop it was pushed.
    public var exposureIndex: Int? {
        guard let iso = filmStock?.iso else { return nil }
        let push = push ?? 0
        return push >= 0 ? iso << push : iso >> -push
    }

    /// `+1`, `-1`. Nil at box speed.
    public var pushLabel: String? {
        guard let push, push != 0 else { return nil }
        return push > 0 ? "+\(push)" : "\(push)"
    }

    /// The day All Photos puts it on: the first day it was shot when that's known, otherwise
    /// the day it was developed. Never a scan's own date, which is when it was scanned.
    public var day: DayKey { shotFrom ?? developed }

    /// Whether it says it was developed after `today`, which can't be right: a scanner's clock,
    /// or a date typed a year out.
    public func isDeveloped(after today: DayKey) -> Bool { developed > today }

    /// The name of the folder it's filed in, under its year: the day it was developed, the film,
    /// how it was pushed, and the lab's roll number: `2026-08-31 Kodak Gold 200 (8264)`,
    /// `2026-08-19 Kodak Gold 200 +1 (6696)`. The date first, so folders sort by it. The lab's
    /// number keeps two rolls of the same film developed together apart, and finds the
    /// negatives. Without a film or a number, the folder it came in names it.
    public func folderName(otherwise source: String) -> String {
        var parts = [developed.description]
        let stock = stock.map { FilmStock.known(named: $0)?.title ?? $0 }
        if let stock { parts.append(stock) }
        if let pushLabel { parts.append(pushLabel) }
        if let labRoll { parts.append("(\(labRoll))") }
        if stock == nil, labRoll == nil, !source.isEmpty { parts.append(source) }
        return parts.joined(separator: " ")
    }

    /// Lightroom keywords for it, in the hierarchy the catalog already uses for film:
    /// `Film > Kodak > Gold 200`, `Film > Camera > Olympus 35 RC`, `Film > Exposure > EI 400`,
    /// `Film > Development > Push +1`. Typed or pasted into Lightroom's Keywording panel,
    /// `>` makes the hierarchy.
    public var keywords: [String] {
        var keywords: [String] = []
        if let stock = filmStock {
            keywords.append(stock.brand.map { "Film > \($0) > \(stock.name)" } ?? "Film > \(stock.name)")
        }
        if let camera { keywords.append("Film > Camera > \(camera)") }
        if let exposureIndex { keywords.append("Film > Exposure > EI \(exposureIndex)") }
        if let push, let pushLabel {
            keywords.append("Film > Development > \(push > 0 ? "Push" : "Pull") \(pushLabel)")
        }
        return keywords
    }

    // MARK: Guessing

    /// One scan, as far as it can say anything about its roll.
    public struct Frame: Sendable {
        public var name: String
        /// The day in its headers: for a scan, the day it was scanned, or whatever was typed in.
        public var captureDay: DayKey?
        public var modified: Date?
        public var cameraMake: String?
        public var cameraModel: String?

        public init(
            name: String, captureDay: DayKey? = nil, modified: Date? = nil, cameraMake: String? = nil,
            cameraModel: String? = nil
        ) {
            self.name = name
            self.captureDay = captureDay
            self.modified = modified
            self.cameraMake = cameraMake
            self.cameraModel = cameraModel
        }
    }

    /// What a delivery says about a roll, to start from: the film, the push and the lab's
    /// number from the folder's name (`Roll6696 +1 G200 8926`); when it was developed from the
    /// folder's name if it starts with a date, then the lab's file names (`31_08_2026_0001.jpg`
    /// is the day it was scanned), then the frames' own dates. A date after `today` is never
    /// guessed. The camera comes from the frames' headers, and a film scanner is never taken for
    /// one.
    public static func guess(folderName: String, frames: [Frame], today: DayKey) -> FilmDetails {
        var details = FilmDetails(developed: today)
        details.stock = FilmStock.known(inFolderName: folderName)?.title
        details.push = push(inFolderName: folderName)
        details.labRoll = labRoll(inFolderName: folderName)

        let candidates: [DayKey?] = [
            day(startingFolderName: folderName),
            mostCommon(frames.compactMap { labDay(inFileName: $0.name) }),
            mostCommon(frames.compactMap(\.captureDay)),
            mostCommon(frames.compactMap { $0.modified.map { DayKey($0) } }),
        ]
        details.developed = candidates.lazy.compactMap { $0 }.first { $0 <= today } ?? today

        details.camera = mostCommon(frames.compactMap { cameraName(make: $0.cameraMake, model: $0.cameraModel) })
        return details
    }

    /// A camera as its headers name it, `Olympus 35 RC` from `Olympus` and `35 RC`. Nil for a
    /// film scanner: the camera that took a scan isn't the one that took the photo.
    public static func cameraName(make: String?, model: String?) -> String? {
        let make = make?.trimmingCharacters(in: .whitespaces).nilIfEmpty
        guard let model = model?.trimmingCharacters(in: .whitespaces).nilIfEmpty else { return nil }
        if ImportProfile.isScanner(make: make, model: model) { return nil }
        guard let make, let brand = make.split(separator: " ").first?.lowercased(),
              !model.lowercased().hasPrefix(brand)
        else { return model }
        return "\(make) \(model)"
    }

    /// `+1` or `-1` on its own in a lab's folder name.
    static func push(inFolderName name: String) -> Int? {
        for word in name.split(separator: " ") {
            let word = word.replacingOccurrences(of: "−", with: "-")
            guard word.count == 2, let sign = word.first, sign == "+" || sign == "-",
                  let stops = Int(word.dropFirst()), (1...3).contains(stops)
            else { continue }
            return sign == "+" ? stops : -stops
        }
        return nil
    }

    /// The number after `Roll` in a lab's folder name (`Roll8264 G200 2343`, `Roll01 - Gold
    /// 200`), or in brackets at the end of one of these folders (`… Gold 200 (8264)`).
    static func labRoll(inFolderName name: String) -> String? {
        if let match = name.firstMatch(of: /(?i)\broll\s*(\d+)/) { return String(match.1) }
        if let match = name.firstMatch(of: /\((\d+)\)\s*$/) { return String(match.1) }
        return nil
    }

    /// `2026-08-31 Kodak Gold 200 (8264)`: one of these folders, read again.
    static func day(startingFolderName name: String) -> DayKey? {
        guard case .day(let year, let month, let day)? = FolderDate(pathComponents: [name]),
              name.first?.isASCIIDigit == true
        else { return nil }
        return DayKey(year: year, month: month, day: day)
    }

    /// `31_08_2026_0001-7.jpg`, the way a lab's scanner names a frame: the day it was scanned,
    /// day first.
    static func labDay(inFileName name: String) -> DayKey? {
        guard let match = name.firstMatch(of: /^(\d{2})_(\d{2})_(\d{4})_/),
              let day = Int(match.1), let month = Int(match.2), let year = Int(match.3),
              DateComponents(calendar: Calendar(identifier: .gregorian), year: year, month: month, day: day).isValidDate
        else { return nil }
        return DayKey(year: year, month: month, day: day)
    }

    /// The most frequent value; a tie goes to the smallest.
    static func mostCommon<Value: Hashable & Comparable>(_ values: [Value]) -> Value? {
        Dictionary(grouping: values) { $0 }
            .max { a, b in (a.value.count, b.key) < (b.value.count, a.key) }?
            .key
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
