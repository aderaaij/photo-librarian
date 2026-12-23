import Foundation
import GRDB

/// What Vision saw in a photo, by its content's fingerprint: once for every copy, and for a
/// RAW and its JPEG once between them where only one of the two has a thumbnail.
///
/// Worked out on this Mac from the cached thumbnail (`PhotoAnalyzer`), and a cache like the
/// rest of the index: deleting it costs the time to work it out again. It finds photos and
/// never drives an action.
public struct PhotoAnalysis: Codable, Sendable, Hashable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "analysis"

    public var fingerprint: String
    /// `PhotoAnalyzer.version` when it was made. An older one is shown until it's made again.
    public var version: Int
    public var analysedAt: Date
    /// The subjects, a line each. Every one is read each time the catalog is, and splitting a
    /// line is far cheaper than decoding JSON.
    private var subjectLines: String
    /// The text in the photo, a line for each line found. Empty when there's none.
    public var text: String
    /// A picture taken to keep something rather than look at: a screenshot, a receipt, a
    /// document.
    public var isUtility: Bool
    /// Vision's overall score, -1 to 1. Kept because it comes with `isUtility`; nothing
    /// shows it.
    public var score: Double

    /// What's in it, as Vision names it with spaces for underscores, surest first: `blue sky`.
    public var subjects: [String] { subjectLines.split(separator: "\n").map(String.init) }

    public init(
        fingerprint: String, version: Int = PhotoAnalyzer.version, analysedAt: Date = .now, subjects: [String],
        text: String, isUtility: Bool, score: Double
    ) {
        self.fingerprint = fingerprint
        self.version = version
        self.analysedAt = analysedAt
        subjectLines = subjects.joined(separator: "\n")
        self.text = text
        self.isUtility = isUtility
        self.score = score
    }
}

/// A photo as a point among all photos, from Vision's feature print: photos that look alike
/// are near each other. In a table of its own, so reading what the grid shows doesn't read
/// tens of megabytes of these.
public struct FeaturePrint: Codable, Sendable, Hashable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "featurePrint"

    public var fingerprint: String
    /// Prints of different versions can't be compared.
    public var version: Int
    /// The vector at length 1, each element a little-endian `Int16` of 32767ths: half the size
    /// of floats, and much finer than the differences between photos.
    public var data: Data

    public init(fingerprint: String, version: Int = PhotoAnalyzer.version, vector: [Float]) {
        self.fingerprint = fingerprint
        self.version = version
        let length = vector.reduce(0) { $0 + $1 * $1 }.squareRoot()
        let scale = length > 0 ? Float(Int16.max) / length : 0
        let elements = vector.map { Int16(max(-32767, min(32767, ($0 * scale).rounded()))).littleEndian }
        data = elements.withUnsafeBytes { Data($0) }
    }

    /// How far apart two photos are: 0 for the same picture, up to 2. Infinite for prints that
    /// can't be compared.
    public func distance(to other: FeaturePrint) -> Float {
        guard version == other.version else { return .infinity }
        return Self.distance(data, other.data)
    }

    static func distance(_ a: Data, _ b: Data) -> Float {
        guard a.count == b.count, !a.isEmpty else { return .infinity }
        return a.withUnsafeBytes { a in
            b.withUnsafeBytes { b in
                var sum: Float = 0
                for offset in stride(from: 0, to: a.count - 1, by: 2) {
                    let x = Int16(littleEndian: a.loadUnaligned(fromByteOffset: offset, as: Int16.self))
                    let y = Int16(littleEndian: b.loadUnaligned(fromByteOffset: offset, as: Int16.self))
                    let difference = Float(x) - Float(y)
                    sum += difference * difference
                }
                return sum.squareRoot() / Float(Int16.max)
            }
        }
    }
}

/// A photo near another, and how near.
public struct SimilarPhoto: Sendable, Hashable {
    public let fingerprint: String
    public let distance: Float
}

/// A photo that could be analysed: its content, and the copies whose thumbnail may be cached.
struct AnalysisCandidate: Sendable {
    let fingerprint: String
    var files: [IndexedFile]
    let capture: String
    /// The version it was analysed with, if it was.
    let version: Int?
}

extension LibraryIndex {
    /// What's been worked out about every photo, by fingerprint, whichever version did.
    public func analyses() throws -> [String: PhotoAnalysis] {
        try db.read { db in
            var found: [String: PhotoAnalysis] = [:]
            let all = try PhotoAnalysis.fetchCursor(db)
            while let analysis = try all.next() { found[analysis.fingerprint] = analysis }
            return found
        }
    }

    /// Every still under `roots`, newest first.
    func analysisCandidates(under roots: [String]) throws -> [AnalysisCandidate] {
        let rows = try db.read { db in
            try Row.fetchAll(db, sql: """
                SELECT file.*, content.capture AS capture, analysis.version AS analysisVersion
                FROM file JOIN content USING (fingerprint) LEFT JOIN analysis USING (fingerprint)
                WHERE file.kind <> ?
                ORDER BY content.capture DESC, file.name DESC
                """, arguments: [MediaKind.video.rawValue])
        }
        var order: [String] = []
        var candidates: [String: AnalysisCandidate] = [:]
        for row in rows {
            let file = try IndexedFile(row: row)
            guard roots.contains(where: { LibraryItem.isUnder(file.folder, $0) }) else { continue }
            if candidates[file.fingerprint] == nil {
                order.append(file.fingerprint)
                candidates[file.fingerprint] = AnalysisCandidate(
                    fingerprint: file.fingerprint, files: [], capture: row["capture"], version: row["analysisVersion"]
                )
            }
            candidates[file.fingerprint]?.files.append(file)
        }
        return order.compactMap { candidates[$0] }
    }

    /// Keeps what was worked out, both halves at once. Nothing's kept of a photo that left the
    /// index while it was being looked at.
    public func save(_ analysis: PhotoAnalysis, print: FeaturePrint) throws {
        try db.write { db in
            guard try IndexedContent.exists(db, key: analysis.fingerprint) else { return }
            try analysis.save(db)
            try print.save(db)
        }
    }

    /// Has every photo looked at again, as if each had been done by an older version. What's
    /// known stays until it's replaced, and a pass that's stopped goes on where it was.
    public func markAnalysesStale() throws {
        try db.write { db in try db.execute(sql: "UPDATE analysis SET version = 0") }
    }

    public func featurePrint(_ fingerprint: String) throws -> FeaturePrint? {
        try db.read { db in try FeaturePrint.fetchOne(db, key: fingerprint) }
    }

    /// The photos that look most like one, nearest first, itself among them at 0. Every print is
    /// compared: tens of thousands take a fraction of a second.
    public func similar(to print: FeaturePrint, limit: Int) throws -> [SimilarPhoto] {
        let all = try db.read { db in
            var found: [SimilarPhoto] = []
            let rows = try Row.fetchCursor(
                db, sql: "SELECT fingerprint, data FROM featurePrint WHERE version = ?", arguments: [print.version]
            )
            while let row = try rows.next() {
                let distance = FeaturePrint.distance(print.data, row["data"])
                if distance.isFinite { found.append(SimilarPhoto(fingerprint: row["fingerprint"], distance: distance)) }
            }
            return found
        }
        let nearest = all.sorted { a, b in a.distance != b.distance ? a.distance < b.distance : a.fingerprint < b.fingerprint }
        return Array(nearest.prefix(limit))
    }
}
