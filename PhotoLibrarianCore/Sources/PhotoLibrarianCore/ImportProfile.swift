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
        if items.contains(where: { isScanner(make: $0.metadata.cameraMake, model: $0.metadata.cameraModel) }) { return .film }
        return .camera
    }

    /// A film scanner's headers: the scans it makes name it as their camera.
    public static func isScanner(make: String?, model: String?) -> Bool {
        let maker = [make, model].compactMap { $0 }.joined(separator: " ").lowercased()
        return scannerNames.contains { maker.contains($0) }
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
    /// That folder's name, as the lab delivered it: `Roll8264 G200 2343`.
    public var source: String
    public var details: FilmDetails
    /// A folder name the user typed. Without one, the roll's details name it.
    public var customName: String?
    /// For a roll whose details name it the same as another's in the delivery — two rolls of
    /// one film developed together, with no lab number to tell them apart: 2, 3.
    public var duplicate: Int?

    public init(id: String, source: String, details: FilmDetails, customName: String? = nil) {
        self.id = id
        self.source = source
        self.details = details
        self.customName = customName
    }

    /// The roll's folder: `2026-08-31 Kodak Gold 200 (8264)` (`FilmDetails.folderName`), unless
    /// the user named it. Set empty, it goes back to the one its details give. A name's kept as
    /// typed, spaces and all, so typing it isn't fought; the folder's is trimmed.
    public var name: String {
        get { customName.map { $0.trimmingCharacters(in: .whitespaces) } ?? suggestedName }
        set { customName = newValue.trimmingCharacters(in: .whitespaces).isEmpty ? nil : newValue }
    }

    /// The name its details give it.
    public var suggestedName: String {
        let name = details.folderName(otherwise: source)
        return duplicate.map { "\(name) \($0)" } ?? name
    }

    /// One roll per folder, with what the delivery says about it (`FilmDetails.guess`) — or,
    /// for a roll that's been filed before, what the library knows (`known`): its details and
    /// its folder's name, so opening a delivery again finds its frames imported, in one folder,
    /// rather than planning a second copy under a name worked out afresh.
    public static func rolls(
        in items: [CardItem], today: DayKey = DayKey(.now), known: [RollDetailsRecord] = []
    ) -> [FilmRoll] {
        var rolls = Dictionary(grouping: items, by: \.folderPath)
            .map { path, frames in
                let source = URL(filePath: path).lastPathComponent
                let names = Set(frames.flatMap { $0.files.map(\.name) })
                let frames = frames.flatMap { item in
                    item.files.map { file in
                        FilmDetails.Frame(
                            name: file.name,
                            captureDay: item.capture.source == .fileDate ? nil : item.capture.dayKey,
                            modified: file.modificationDate,
                            cameraMake: item.metadata.cameraMake,
                            cameraModel: item.metadata.cameraModel
                        )
                    }
                }
                let guess = FilmDetails.guess(folderName: source, frames: frames, today: today)
                return (roll: FilmRoll(id: path, source: source, details: guess), filed: filed(names, guess: guess, among: known))
            }
            .sorted { $0.roll.source.localizedStandardCompare($1.roll.source) == .orderedAscending }
        // A filed roll two folders here could be is neither's: frames numbered alike.
        let claims = Dictionary(grouping: rolls.compactMap(\.filed?.folder)) { $0 }.mapValues(\.count)
        for index in rolls.indices {
            guard let record = rolls[index].filed, claims[record.folder] == 1 else { continue }
            rolls[index].roll.details = record.details
            rolls[index].roll.customName = record.name
        }
        let found = rolls.map(\.roll)
        return numbered(found, taken: taken(known, by: found))
    }

    /// The filed roll these frames are, if one is plainly it: nine in ten of the frames of
    /// whichever has fewer are the other's — a roll imported in part before, or a delivery that
    /// brings only some of a roll again — the lab's number and the film don't disagree, and no
    /// other roll is like that.
    static func filed(_ names: Set<String>, guess: FilmDetails, among records: [RollDetailsRecord]) -> RollDetailsRecord? {
        guard !names.isEmpty else { return nil }
        let matches = records.filter { record in
            guard !record.frames.isEmpty else { return false }
            let shared = Double(names.intersection(record.frames).count)
            guard shared >= Double(min(names.count, record.frames.count)) * 0.9 else { return false }
            let details = record.details
            if let a = details.labRoll, let b = guess.labRoll, a != b { return false }
            if let a = details.filmStock?.title, let b = guess.filmStock?.title, a != b { return false }
            return true
        }
        return matches.count == 1 ? matches[0] : nil
    }

    /// The folder names other rolls are filed under: what a roll of this delivery mustn't be
    /// named, unless it's that roll.
    public static func taken(_ known: [RollDetailsRecord], by rolls: [FilmRoll]) -> Set<String> {
        let own = Set(rolls.compactMap(\.customName))
        return Set(known.map(\.name).filter { !own.contains($0) })
    }

    /// Rolls whose details name them alike get a number after the first, so they never land
    /// in one folder — alike each other, a name the user typed, or a folder another roll's
    /// filed in already (`taken`, folder names). A name the user typed is theirs, and left as
    /// it is.
    public static func numbered(_ rolls: [FilmRoll], taken: Set<String> = []) -> [FilmRoll] {
        var rolls = rolls
        var used = Set(taken.map { $0.lowercased() })
        for index in rolls.indices {
            rolls[index].duplicate = nil
            if rolls[index].customName != nil { used.insert(rolls[index].name.lowercased()) }
        }
        for index in rolls.indices where rolls[index].customName == nil {
            var number = 1
            while used.contains(rolls[index].suggestedName.lowercased()) {
                number += 1
                rolls[index].duplicate = number
            }
            used.insert(rolls[index].suggestedName.lowercased())
        }
        return rolls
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
                date: CaptureTime(assigned: roll.details.developed),
                camera: roll.details.camera ?? item.metadata.cameraModel,
                roll: roll.name
            )
        }
    }
}
