import Foundation

/// Cuts text into the numbers SigLIP 2's text encoder reads: Gemma's tokenizer, from the
/// `tokenizer.json` that comes with the model.
///
/// Byte-pair encoding: every character is a token to begin with (one that isn't in the
/// vocabulary, a token for each of its UTF-8 bytes), and the neighbours whose merge comes first
/// in the list are joined until none can be. A space is `▁`, and a token like any other.
///
/// Our own rather than a package's: it's this one kind, for a line of text at a time.
struct GemmaTokenizer: Sendable {
    enum Problem: Error { case notATokenizer }

    private struct Merge: Sendable {
        let rank: Int32
        let id: Int32
    }

    static let end: Int32 = 1
    static let padding: Int32 = 0

    /// The tokens that are one character. Longer ones are only ever made by merging.
    private var characters: [Unicode.Scalar: Int32] = [:]
    /// The tokens for the 256 bytes.
    private var bytes: [Int32]
    /// By the two tokens it joins.
    private var merges: [UInt64: Merge] = [:]

    /// 256,000 tokens and 580,000 merges, read with a scanner of its own. `JSONSerialization`
    /// makes every one an object, and Swift's strings take characters that Unicode calls the same
    /// for one, where the vocabulary has a token for each: it's read as bytes.
    init(json: Data) throws {
        let json = [UInt8](json)
        var vocabulary: [ArraySlice<UInt8>: Int32] = [:]
        vocabulary.reserveCapacity(260_000)
        bytes = Array(repeating: 3, count: 256)
        guard var scanner = JSONScanner(json, at: "vocab", opening: "{") else { throw Problem.notATokenizer }
        while let token = scanner.string() {
            guard let id = scanner.number() else { throw Problem.notATokenizer }
            vocabulary[token] = id
            let text = String(decoding: token, as: UTF8.self)
            if text.unicodeScalars.count == 1, let scalar = text.unicodeScalars.first {
                characters[scalar] = id
            } else if text.hasPrefix("<0x"), text.hasSuffix(">"), let byte = UInt8(text.dropFirst(3).dropLast(), radix: 16) {
                bytes[Int(byte)] = id
            }
        }
        guard var scanner = JSONScanner(json, at: "merges", opening: "[") else { throw Problem.notATokenizer }
        merges.reserveCapacity(600_000)
        var rank: Int32 = 0
        while let left = scanner.string(), let right = scanner.string() {
            if let a = vocabulary[left], let b = vocabulary[right], let joined = vocabulary[left + right] {
                merges[Self.pair(a, b)] = Merge(rank: rank, id: joined)
            }
            rank += 1
        }
        guard !characters.isEmpty, !merges.isEmpty else { throw Problem.notATokenizer }
    }

    /// As the model was trained to read a line: in lower case, ended, and filled up to `length`.
    /// What doesn't fit is left out.
    func line(_ text: String, length: Int) -> [Int32] {
        // Runs of spaces are tokens of their own, which no caption has.
        let words = text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let tokens = tokens(words).prefix(length - 1) + [Self.end]
        return tokens + Array(repeating: Self.padding, count: length - tokens.count)
    }

    func tokens(_ text: String) -> [Int32] {
        var tokens: [Int32] = []
        for scalar in text.unicodeScalars {
            let scalar = scalar == " " ? "▁" : scalar
            if let id = characters[scalar] {
                tokens.append(id)
            } else {
                tokens += String(scalar).utf8.map { bytes[Int($0)] }
            }
        }
        // A search is a few words: going through them again for every merge costs nothing.
        while true {
            var best: (merge: Merge, at: Int)?
            for index in tokens.indices.dropLast() {
                if let merge = merges[Self.pair(tokens[index], tokens[index + 1])], merge.rank < best?.merge.rank ?? .max {
                    best = (merge, index)
                }
            }
            guard let best else { return tokens }
            tokens.replaceSubrange(best.at...best.at + 1, with: [best.merge.id])
        }
    }

    private static func pair(_ a: Int32, _ b: Int32) -> UInt64 {
        UInt64(UInt32(bitPattern: a)) << 32 | UInt64(UInt32(bitPattern: b))
    }
}

/// Reads the strings and numbers of one object or array of a JSON file in the order they come,
/// whatever nests in it, until it closes.
private struct JSONScanner {
    private let json: [UInt8]
    private var index: Int
    private var depth = 1

    /// Starts inside the value of the first `"key":` that opens with `opening`.
    init?(_ json: [UInt8], at key: String, opening: Character) {
        let wanted = Array("\"\(key)\"".utf8)
        let opening = opening.asciiValue
        var start = 0
        while let found = json[start...].firstIndex(of: wanted[0]) {
            start = found + 1
            guard json[found...].starts(with: wanted) else { continue }
            var next = found + wanted.count
            while next < json.count, Self.isBetween(json[next]) { next += 1 }
            if next < json.count, json[next] == opening {
                self.json = json
                index = next + 1
                return
            }
        }
        return nil
    }

    /// Spaces, commas and colons.
    private static func isBetween(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09 || byte == 0x2C || byte == 0x3A
    }

    /// To the next string or number. False once what was opened has closed.
    private mutating func advance() -> Bool {
        while depth > 0, index < json.count {
            switch json[index] {
            case UInt8(ascii: "{"), UInt8(ascii: "["): depth += 1
            case UInt8(ascii: "}"), UInt8(ascii: "]"): depth -= 1
            case let byte where Self.isBetween(byte): break
            default: return true
            }
            index += 1
        }
        return false
    }

    /// The next string's UTF-8.
    mutating func string() -> ArraySlice<UInt8>? {
        guard advance(), json[index] == UInt8(ascii: "\"") else { return nil }
        index += 1
        let start = index
        var hasEscapes = false
        while index < json.count, json[index] != UInt8(ascii: "\"") {
            if json[index] == UInt8(ascii: "\\") {
                hasEscapes = true
                index += 1
            }
            index += 1
        }
        guard index < json.count else { return nil }
        defer { index += 1 }
        guard hasEscapes else { return json[start..<index] }
        // Few have any: they can take the long way.
        let quoted = Data(json[(start - 1)...index])
        return (try? JSONDecoder().decode(String.self, from: quoted)).map { ArraySlice(Array($0.utf8)) }
    }

    mutating func number() -> Int32? {
        guard advance() else { return nil }
        let start = index
        while index < json.count, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(json[index]) { index += 1 }
        return Int32(String(decoding: json[start..<index], as: UTF8.self))
    }
}
