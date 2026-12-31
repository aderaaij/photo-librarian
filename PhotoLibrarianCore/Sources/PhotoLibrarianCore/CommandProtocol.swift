import Foundation

/// How `photolib` talks to the running app.
///
/// The app does the work: it holds the Photos permission, runs one mirror at a time, and
/// keeps imports and backups out of each other's way. The command line only asks. Each
/// request is one connection to a Unix socket (`CommandListener`): one line of JSON in,
/// then lines of JSON out — progress while a job runs, if the request waits for it, and
/// finally a result or an error.
///
///     → {"version":1,"method":"mirrors.run","wait":true,"params":{"mirror":"Photos"}}
///     ← {"type":"progress","job":"j3","progress":{"stage":"copying","done":10,"total":120}}
///     ← {"type":"result","result":{…}}
///
/// A result is what `photolib --json` prints, so these types are the command line's public
/// JSON. Add fields freely; renaming or removing one breaks scripts that read it.
public enum CommandProtocol {
    /// Bumped when a request or result changes in a way an older client can't read.
    public static let version = 1

    /// Where the installed app listens: `~/Library/Application Support/PhotoLibrarian/photolib.sock`.
    /// A development build never listens here (see `CommandServer`).
    public static var defaultSocketPath: String {
        URL.applicationSupportDirectory
            .appending(path: "PhotoLibrarian/photolib.sock")
            .path(percentEncoded: false)
    }

    /// One line per message: no pretty printing on the wire.
    public static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    public static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

/// What every request starts with. The server reads this first, then the parameters the
/// method takes.
public struct CommandHead: Codable, Sendable {
    public var version: Int
    public var method: String
    /// Whether to follow a job to its end. False returns the job as soon as it starts.
    public var wait: Bool

    public init(version: Int = CommandProtocol.version, method: String, wait: Bool = true) {
        self.version = version
        self.method = method
        self.wait = wait
    }
}

public struct CommandRequest<Params: Codable & Sendable>: Codable, Sendable {
    public var version: Int
    public var method: String
    public var wait: Bool
    public var params: Params

    public init(method: String, wait: Bool = true, params: Params) {
        version = CommandProtocol.version
        self.method = method
        self.wait = wait
        self.params = params
    }
}

/// For methods that take nothing, or return nothing but success.
public struct NoParams: Codable, Sendable, Hashable {
    public init() {}
}

/// One line from the server.
public struct CommandReply<Result: Codable & Sendable>: Codable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// A job moved on.
        case progress
        /// Something worth saying while waiting: "Waiting for you to confirm in Photo
        /// Librarian".
        case notice
        /// The last line: the answer.
        case result
        /// The last line: why there's no answer.
        case error
    }

    public var type: Kind
    public var job: String?
    public var progress: JobProgress?
    public var message: String?
    public var result: Result?
    public var error: CommandError?

    public init(
        type: Kind, job: String? = nil, progress: JobProgress? = nil, message: String? = nil,
        result: Result? = nil, error: CommandError? = nil
    ) {
        self.type = type
        self.job = job
        self.progress = progress
        self.message = message
        self.result = result
        self.error = error
    }
}

/// Why a request failed, in a form a script can branch on.
public struct CommandError: Error, LocalizedError, Codable, Sendable, Hashable {
    public enum Code: String, Codable, Sendable, CaseIterable {
        /// The request couldn't be read, or names no method.
        case invalidRequest
        /// A value isn't one the method takes: a malformed date, an unknown setting.
        case invalidArgument
        /// No card, folder, mirror, job, session or photo by that name or id.
        case notFound
        /// A drive or folder isn't there, or the source can't be read.
        case unavailable
        /// Something else is going on that this would clash with: an import already
        /// running, a removal sheet already open.
        case busy
        /// The one rule, or a development build's isolation, says no.
        case refused
        /// Photo Librarian may not read the Photos library.
        case noAccess
        /// Needs a newer macOS: caption, keywords and rating need macOS 27.
        case unsupported
        /// The job was cancelled, or the removal sheet was.
        case cancelled
        /// The client and the app speak different versions of this protocol.
        case versionMismatch
        /// It started, and went wrong.
        case failed
    }

    public var code: Code
    public var message: String

    public init(_ code: Code, _ message: String) {
        self.code = code
        self.message = message
    }

    public var errorDescription: String? { message }
}

/// How far a job has got. What the numbers count depends on `stage`: files while copying,
/// folders while comparing a mirror.
public struct JobProgress: Codable, Sendable, Hashable {
    /// `scanning`, `planning`, `preparing`, `copying`, `backingUp`, `comparing`, `waiting`,
    /// `waitingForUser`, `removing`, `reading`, `analysing`, `downloading`, `checking`.
    public var stage: String
    public var done: Int
    public var total: Int
    public var bytesDone: Int64?
    public var byteCount: Int64?
    /// The file or folder it's on.
    public var current: String?
    /// What it's doing, for a person: "Comparing Photos", "Waiting for an import to finish".
    public var message: String?

    public init(
        stage: String, done: Int = 0, total: Int = 0, bytesDone: Int64? = nil, byteCount: Int64? = nil,
        current: String? = nil, message: String? = nil
    ) {
        self.stage = stage
        self.done = done
        self.total = total
        self.bytesDone = bytesDone
        self.byteCount = byteCount
        self.current = current
        self.message = message
    }

    /// By bytes when their total is known, by count otherwise; nil when there's nothing to
    /// count yet.
    public var fraction: Double? {
        if let bytesDone, let byteCount, byteCount > 0 { return min(1, Double(bytesDone) / Double(byteCount)) }
        return total > 0 ? min(1, Double(done) / Double(total)) : nil
    }
}

extension JobProgress {
    public init(_ progress: ImportProgress, message: String? = nil) {
        self.init(
            stage: progress.stage.rawValue,
            done: progress.filesDone,
            total: progress.fileCount,
            bytesDone: progress.bytesDone,
            byteCount: progress.byteCount,
            current: progress.currentFile,
            message: message
        )
    }
}

/// Anything JSON can hold. Lets a job keep its result, and a setting its value, without
/// the server knowing every type a client will decode them as.
public enum JSONValue: Codable, Sendable, Hashable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let bool = try? container.decode(Bool.self) {
            self = .bool(bool)
        } else if let number = try? container.decode(Double.self) {
            self = .number(number)
        } else if let string = try? container.decode(String.self) {
            self = .string(string)
        } else if let array = try? container.decode([JSONValue].self) {
            self = .array(array)
        } else {
            self = .object(try container.decode([String: JSONValue].self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let bool): try container.encode(bool)
        case .number(let number):
            // Whole numbers as integers: a count of 3 is `3`, not `3.0`.
            if number.rounded() == number, abs(number) < 1e15 {
                try container.encode(Int64(number))
            } else {
                try container.encode(number)
            }
        case .string(let string): try container.encode(string)
        case .array(let array): try container.encode(array)
        case .object(let object): try container.encode(object)
        }
    }

    /// Any encodable value, as JSON holds it.
    public init(encoding value: some Encodable) throws {
        let data = try CommandProtocol.encoder().encode(value)
        self = try CommandProtocol.decoder().decode(JSONValue.self, from: data)
    }

    /// This value read as `type`.
    public func decode<Value: Decodable>(as type: Value.Type) throws -> Value {
        let data = try CommandProtocol.encoder().encode(self)
        return try CommandProtocol.decoder().decode(type, from: data)
    }

    public var stringValue: String? {
        switch self {
        case .string(let string): string
        case .bool(let bool): bool ? "true" : "false"
        case .number(let number): number.rounded() == number ? String(Int64(number)) : String(number)
        case .null: nil
        case .array, .object: nil
        }
    }
}
