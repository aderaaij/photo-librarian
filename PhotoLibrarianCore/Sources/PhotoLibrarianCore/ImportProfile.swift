import Foundation

/// What kind of thing is being imported, which decides how it's filed.
public enum ImportProfile: String, Codable, Sendable, CaseIterable, Identifiable {
    /// A camera card, filed by the day each shot was taken.
    case camera
    /// Film scans, filed by roll under the year the roll was developed. A scan carries no
    /// capture time of its own: the date in it is when it was scanned, or whatever was
    /// typed in later.
    case film

    public var id: Self { self }

    public var title: String {
        switch self {
        case .camera: "Camera"
        case .film: "Film"
        }
    }

    public var symbol: String {
        switch self {
        case .camera: "camera"
        case .film: "film"
        }
    }

    public var defaultTemplate: FolderTemplate {
        switch self {
        case .camera: .yearMonthDay
        case .film: .filmRoll
        }
    }

    /// Where the import view starts; changing it is one click.
    ///
    /// Cards, and anything with a RAW in it, are camera imports. A folder is film when a
    /// folder name says "roll" (labs deliver `Roll8264 G200 2343`) or the files were made
    /// by a film scanner.
    public static func suggested(isCard: Bool, sourceName: String, items: [CardItem]) -> ImportProfile {
        guard !isCard, !items.isEmpty else { return .camera }
        if items.contains(where: { item in item.files.contains { $0.kind == .raw } }) { return .camera }
        let folderNames = Set(items.map(\.folder.lastPathComponent)).union([sourceName])
        if folderNames.contains(where: { $0.range(of: "roll", options: .caseInsensitive) != nil }) { return .film }
        let makers = items.map {
            [$0.metadata.cameraMake, $0.metadata.cameraModel].compactMap { $0 }.joined(separator: " ").lowercased()
        }
        if makers.contains(where: { maker in scannerNames.contains { maker.contains($0) } }) { return .film }
        return .camera
    }

    private static let scannerNames = [
        "noritsu", "frontier", "sp-3000", "sp-500", "pakon", "coolscan", "opticfilm", "plustek",
        "flextight", "imacon", "scanner",
    ]
}

/// A roll of film as it arrives: one folder of scans.
public struct FilmRoll: Sendable, Hashable, Identifiable {
    /// The folder the scans came in — what makes them one roll.
    public let id: String
    /// The roll's folder name, e.g. `Roll8264 G200 2343`.
    public var name: String
    /// The day it was developed: the one date every roll has exactly one of, so a roll's
    /// folder never depends on when its frames were shot.
    public var developed: DayKey
    public var camera: String?
    public var stock: String?
    /// When it was shot, if known. A roll can run across New Year, and so can this.
    public var shotFrom: DayKey?
    public var shotTo: DayKey?

    public init(
        id: String, name: String, developed: DayKey,
        camera: String? = nil, stock: String? = nil, shotFrom: DayKey? = nil, shotTo: DayKey? = nil
    ) {
        self.id = id
        self.name = name
        self.developed = developed
        self.camera = camera
        self.stock = stock
        self.shotFrom = shotFrom
        self.shotTo = shotTo
    }

    /// One roll per folder, named after it and dated by the day most of its scans carry —
    /// the scan date a lab writes, or the day they were downloaded.
    public static func rolls(in items: [CardItem]) -> [FilmRoll] {
        Dictionary(grouping: items, by: \.folderPath)
            .map { path, frames in
                FilmRoll(
                    id: path,
                    name: URL(filePath: path).lastPathComponent,
                    developed: mostCommon(frames.map(\.capture.dayKey)) ?? frames[0].capture.dayKey,
                    camera: mostCommon(frames.compactMap(\.metadata.cameraModel))
                )
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The most frequent value; a tie goes to the smallest.
    private static func mostCommon<Value: Hashable & Comparable>(_ values: [Value]) -> Value? {
        Dictionary(grouping: values) { $0 }
            .max { a, b in (a.value.count, b.key) < (b.value.count, a.key) }?
            .key
    }
}

/// How a shot's folder is decided.
public enum Filing: Sendable, Hashable {
    /// By the day each shot was taken.
    case byCaptureDate
    /// By roll, keyed by `FilmRoll.id`: every frame goes to its roll's folder, dated by
    /// the roll's development.
    case byRoll([String: FilmRoll])

    public func values(for item: CardItem) -> TemplateValues {
        switch self {
        case .byCaptureDate:
            return TemplateValues(date: item.capture, camera: item.metadata.cameraModel)
        case .byRoll(let rolls):
            guard let roll = rolls[item.folderPath] else {
                return TemplateValues(date: item.capture, camera: item.metadata.cameraModel)
            }
            return TemplateValues(
                date: CaptureTime(assigned: roll.developed),
                camera: roll.camera ?? item.metadata.cameraModel,
                roll: roll.name
            )
        }
    }
}
