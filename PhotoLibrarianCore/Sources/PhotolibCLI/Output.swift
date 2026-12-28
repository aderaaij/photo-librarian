import ArgumentParser
import Foundation
import PhotoLibrarianCore

/// What every command takes.
struct GlobalOptions: ParsableArguments {
    @Flag(help: "Print the result as JSON on standard output, and errors as {\"error\": {\"code\", \"message\"}}.")
    var json = false

    @Flag(name: .shortAndLong, help: "No progress on standard error.")
    var quiet = false

    @Option(help: ArgumentHelp(
        "Talk to the app listening here, instead of the installed one. Also PHOTOLIB_SOCKET.",
        valueName: "path"
    ))
    var socket: String?

    @Flag(help: "Leave Photo Librarian closed if it isn't running, and exit 3. For what asks all day, like the Lightroom plug-in.")
    var noLaunch = false

    var client: Client { Client(options: self) }

    /// Asks the app, prints the answer, and exits with the status `status` gives it.
    func run<Params: Codable & Sendable, Result: Codable & Sendable>(
        _ method: String,
        _ params: Params,
        as type: Result.Type,
        wait: Bool = true,
        status: (Result) -> Int32 = { _ in Exit.ok },
        text: (Result) -> String
    ) throws {
        let result: Result
        do {
            result = try client.call(method, params, as: type, wait: wait)
        } catch let error as CommandError {
            throw fail(error.code.rawValue, error.message, exit: error.code == .cancelled ? Exit.cancelled : Exit.failed)
        } catch let error as Unreachable {
            throw fail("unreachable", error.localizedDescription, exit: Exit.unreachable)
        } catch let error as CommandSocketError {
            throw fail("unreachable", error.localizedDescription, exit: Exit.unreachable)
        }
        print(result, text: text)
        let code = status(result)
        if code != Exit.ok { throw ExitCode(code) }
    }

    /// Starts a job, or follows it to the end: what `--no-wait` decides.
    func runJob<Params: Codable & Sendable, Result: Codable & Sendable>(
        _ method: String,
        _ params: Params,
        as type: Result.Type,
        noWait: Bool,
        status: (Result) -> Int32 = { _ in Exit.ok },
        text: (Result) -> String
    ) throws {
        guard noWait else {
            try run(method, params, as: type, status: status, text: text)
            return
        }
        // Without waiting, the answer is the job — or the result, when there was nothing to
        // start: nothing to import, a dry run.
        try run(method, params, as: JobOrResult<Result>.self, wait: false, status: { answer in
            answer.result.map(status) ?? Exit.ok
        }, text: { answer in
            if let job = answer.job { return Text.started(job) }
            return answer.result.map(text) ?? ""
        })
    }

    func print<Result: Encodable>(_ result: Result, text: (Result) -> String) {
        if json {
            Swift.print(Self.prettyJSON(result))
        } else {
            let output = text(result)
            if !output.isEmpty { Swift.print(output) }
        }
    }

    /// Prints the error the way `--json` asks, and returns the exit to throw.
    func fail(_ code: String, _ message: String, exit status: Int32) -> ExitCode {
        if json {
            Swift.print(Self.prettyJSON(["error": ["code": code, "message": message]]))
        } else {
            FileHandle.standardError.write(Data("photolib: \(message)\n".utf8))
        }
        return ExitCode(status)
    }

    static func prettyJSON(_ value: some Encodable) -> String {
        let encoder = CommandProtocol.encoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}

/// With `--no-wait`, a job command answers with the job it started, or with its result
/// when it had nothing to start.
struct JobOrResult<Result: Codable & Sendable>: Codable, Sendable {
    var job: JobInfo?
    var result: Result?

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let job = try? container.decode(JobInfo.self), !job.id.isEmpty, !job.kind.isEmpty {
            self.job = job
        } else {
            result = try container.decode(Result.self)
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        if let job { try container.encode(job) } else { try container.encode(result) }
    }
}

/// Numbers, dates and tables for people.
enum Format {
    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    static func date(_ date: Date?) -> String {
        guard let date else { return "—" }
        return date.formatted(.dateTime.year().month(.abbreviated).day().hour().minute())
    }

    static func ago(_ date: Date?) -> String {
        guard let date else { return "never" }
        return date.formatted(.relative(presentation: .named))
    }

    static func count(_ number: Int, _ noun: String, _ plural: String? = nil) -> String {
        "\(number) \(number == 1 ? noun : plural ?? noun + "s")"
    }

    /// Columns padded to line up; the last one isn't.
    static func table(_ rows: [[String]], indent: String = "") -> String {
        guard let width = rows.map(\.count).max() else { return "" }
        var widths = Array(repeating: 0, count: width)
        for row in rows {
            for (index, cell) in row.enumerated() where index < width - 1 {
                widths[index] = max(widths[index], cell.count)
            }
        }
        return rows.map { row in
            indent + row.enumerated().map { index, cell in
                index < row.count - 1 ? cell.padding(toLength: widths[index], withPad: " ", startingAt: 0) : cell
            }.joined(separator: "  ")
        }.joined(separator: "\n")
    }

    static func onOff(_ value: Bool?) -> String {
        switch value {
        case true?: "online"
        case false?: "offline"
        case nil: "not checked"
        }
    }
}

// MARK: - Reading values typed on the command line

enum Parse {
    /// `2025-08-04T21:14:03+01:00`, or a local `2025-08-04 21:14[:03]`.
    static func date(_ text: String) throws -> Date {
        if let date = try? Date(text, strategy: .iso8601) { return date }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        for format in ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return date }
        }
        throw ValidationError("“\(text)” isn't a date and time: use 2025-08-04 21:14, or ISO 8601 with an offset.")
    }

    /// `+1h30m`, `-2d`, `90s`, `-3600`: seconds.
    static func duration(_ text: String) throws -> Double {
        var rest = Substring(text.trimmingCharacters(in: .whitespaces))
        var sign = 1.0
        if rest.hasPrefix("-") { sign = -1; rest = rest.dropFirst() } else if rest.hasPrefix("+") { rest = rest.dropFirst() }
        if let seconds = Double(rest) { return sign * seconds }
        var total = 0.0
        var number = ""
        for character in rest {
            if character.isNumber || character == "." {
                number.append(character)
                continue
            }
            let unit: Double = switch character {
            case "d": 86400
            case "h": 3600
            case "m": 60
            case "s": 1
            default: throw ValidationError("“\(text)” isn't a duration: use +1h30m, -2d or 3600.")
            }
            guard let value = Double(number) else { throw ValidationError("“\(text)” isn't a duration: use +1h30m, -2d or 3600.") }
            total += value * unit
            number = ""
        }
        guard number.isEmpty, !rest.isEmpty else {
            throw ValidationError("“\(text)” isn't a duration: use +1h30m, -2d or 3600.")
        }
        return sign * total
    }

    /// `38.7223,-9.1393`.
    static func coordinate(_ text: String) throws -> CoordinateInfo {
        let parts = text.split(separator: ",").map { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 2, let latitude = parts[0], let longitude = parts[1],
              (-90...90).contains(latitude), (-180...180).contains(longitude)
        else { throw ValidationError("“\(text)” isn't a place: use latitude,longitude, like 38.7223,-9.1393.") }
        return CoordinateInfo(latitude: latitude, longitude: longitude)
    }

    /// A path as the app needs it: absolute.
    static func path(_ text: String) -> String {
        let expanded = (text as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") { return URL(filePath: expanded).standardizedFileURL.path(percentEncoded: false) }
        let cwd = FileManager.default.currentDirectoryPath
        return URL(filePath: cwd).appending(path: expanded).standardizedFileURL.path(percentEncoded: false)
    }

    /// A card's name stays a name; a path, or a folder here by that name, becomes an
    /// absolute path.
    static func source(_ text: String) -> String {
        if text.contains("/") || text.hasPrefix("~") || text == "." || text == ".." { return path(text) }
        var isFolder: ObjCBool = false
        let here = path(text)
        return FileManager.default.fileExists(atPath: here, isDirectory: &isFolder) && isFolder.boolValue ? here : text
    }
}
