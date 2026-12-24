import Accelerate
import Foundation
import GRDB

/// A photo as a `PhotoEncoder` sees it, by its content's fingerprint: near the words that
/// describe it. A cache like the rest of the index, and the largest part of it: 1 to 1.5 KB a
/// photo, depending on the model.
public struct PhotoVector: Codable, Sendable, Hashable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "photoVector"

    public var fingerprint: String
    /// The `PhotoModel.id` it was made by. Another model's can't be compared.
    public var model: String
    /// As `UnitVector` packs it.
    public var data: Data

    /// Nil for a vector that points nowhere: empty, all zeros, or with an element that isn't a
    /// number, which a model running at half precision can give.
    public init?(fingerprint: String, model: String, vector: [Float]) {
        guard vector.allSatisfy(\.isFinite), vector.contains(where: { $0 != 0 }) else { return nil }
        self.fingerprint = fingerprint
        self.model = model
        data = UnitVector.data(vector)
    }
}

/// How the index keeps a vector: at length 1, each element a little-endian `Int16` of 32767ths.
/// Half the size of floats, and much finer than the differences between photos.
enum UnitVector {
    static func data(_ vector: [Float]) -> Data {
        let elements = scaled(vector, to: Float(Int16.max)).map { Int16(max(-32767, min(32767, $0.rounded()))).littleEndian }
        return elements.withUnsafeBytes { Data($0) }
    }

    static func scaled(_ vector: [Float], to length: Float) -> [Float] {
        let current = vector.reduce(0) { $0 + $1 * $1 }.squareRoot()
        let scale = current > 0 ? length / current : 0
        return vector.map { $0 * scale }
    }
}

/// Every photo's vector by one model, in memory, one after another.
struct PhotoVectors: Sendable {
    let fingerprints: [String]
    /// How many elements a vector has.
    let length: Int
    private let elements: [Int16]

    /// Converted and multiplied this many at a time: a block stays in the processor's cache, and
    /// the whole library is never in memory as floats.
    private static let block = 256

    /// Vectors that aren't as long as the first are left out.
    init(_ vectors: some Sequence<(fingerprint: String, data: Data)>) {
        var fingerprints: [String] = []
        var packed = Data()
        var size = 0
        for (fingerprint, data) in vectors {
            if size == 0 { size = data.count }
            guard data.count == size, size > 0 else { continue }
            fingerprints.append(fingerprint)
            packed.append(data)
        }
        self.fingerprints = fingerprints
        length = size / 2
        // Little-endian, as every Mac is.
        elements = [Int16](unsafeUninitializedCapacity: packed.count / 2) { buffer, count in
            count = packed.copyBytes(to: buffer) / 2
        }
    }

    /// How near each photo is to `query`, in the order of `fingerprints`: 1 for the same
    /// direction, 0 for nothing in common. Every one is compared; nil when the query isn't as long
    /// as they are.
    func scores(for query: [Float]) -> [Float]? {
        guard query.count == length, !fingerprints.isEmpty else { return nil }
        let query = UnitVector.scaled(query, to: 1 / Float(Int16.max))
        var scores = [Float](repeating: 0, count: fingerprints.count)
        var floats = [Float](repeating: 0, count: Self.block * length)
        elements.withUnsafeBufferPointer { elements in
            scores.withUnsafeMutableBufferPointer { scores in
                for start in stride(from: 0, to: scores.count, by: Self.block) {
                    let rows = min(Self.block, scores.count - start)
                    vDSP_vflt16(elements.baseAddress! + start * length, 1, &floats, 1, vDSP_Length(rows * length))
                    vDSP_mmul(
                        floats, 1, query, 1, scores.baseAddress! + start, 1, vDSP_Length(rows), 1, vDSP_Length(length)
                    )
                }
            }
        }
        return scores
    }
}

/// Finds photos by a description of what's in them: "red bike in the snow".
///
/// The words become a vector, and every photo's vector is compared with it, in memory: a few
/// milliseconds for tens of thousands, so there's no index of them to keep. The vectors are read
/// at the first search, and again once there are new ones (`forget`).
public actor PhotoSearch {
    public enum Problem: Error, LocalizedError, Equatable {
        case noWords
        case nothingToSearch
        /// The model made a vector that can't be compared with the photos'.
        case unusableVector

        public var errorDescription: String? {
            switch self {
            case .noWords: "Describe what's in the photo: “red bike in the snow”."
            case .nothingToSearch:
                "No photo can be found by a description yet. Photos are looked at in the background, once they have a thumbnail on this Mac."
            case .unusableVector: "The model couldn't make sense of the description."
            }
        }
    }

    public nonisolated let encoder: any PhotoEncoder
    private let index: LibraryIndex
    private var vectors: PhotoVectors?

    public init(index: LibraryIndex, encoder: any PhotoEncoder) {
        self.index = index
        self.encoder = encoder
    }

    /// There are new vectors: the next search reads them.
    public func forget() { vectors = nil }

    /// The photos that match the words at least as well as the model's cut-off, by fingerprint, and
    /// how well.
    public func matches(_ words: String) async throws -> [String: Float] {
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { throw Problem.noWords }
        let vectors = try self.vectors ?? index.photoVectors(model: encoder.model.id)
        self.vectors = vectors
        guard !vectors.fingerprints.isEmpty else { throw Problem.nothingToSearch }
        let query = try await encoder.vector(of: words)
        guard query.allSatisfy(\.isFinite), query.contains(where: { $0 != 0 }), let scores = vectors.scores(for: query) else {
            throw Problem.unusableVector
        }
        var found: [String: Float] = [:]
        for (fingerprint, score) in zip(vectors.fingerprints, scores) where score >= encoder.model.cutOff {
            found[fingerprint] = score
        }
        return found
    }
}

extension LibraryIndex {
    func photoVectors(model: String) throws -> PhotoVectors {
        try db.read { db in
            let rows = try Row.fetchCursor(db, sql: "SELECT fingerprint, data FROM photoVector WHERE model = ?", arguments: [model])
            var found: [(fingerprint: String, data: Data)] = []
            while let row = try rows.next() { found.append((row["fingerprint"], row["data"])) }
            return PhotoVectors(found)
        }
    }

    /// Every still under `roots`, newest first, and whether this model has a vector of it.
    func vectorCandidates(under roots: [String], model: String) throws -> [AnalysisCandidate] {
        try stills(under: roots, done: "SELECT fingerprint FROM photoVector WHERE model = ?", [model])
    }

    /// Keeps a vector, in place of another model's. Not of a photo that left the index while it was
    /// being looked at.
    func save(_ vector: PhotoVector) throws {
        try db.write { db in
            guard try IndexedContent.exists(db, key: vector.fingerprint) else { return }
            try vector.save(db)
        }
    }
}
