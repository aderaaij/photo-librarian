import Darwin
import Foundation
import PhotoLibrarianCore

/// Exit statuses, for scripts and agents. `docs/CLI.md` lists them.
enum Exit {
    static let ok: Int32 = 0
    /// The command failed: nothing by that name, a drive not there, refused.
    static let failed: Int32 = 1
    /// It finished, but something needs looking at: files that failed to copy, nothing safe
    /// to remove.
    static let attention: Int32 = 2
    /// Photo Librarian couldn't be reached.
    static let unreachable: Int32 = 3
    /// Cancelled: in the window, or with `photolib jobs cancel`.
    static let cancelled: Int32 = 4
}

/// Talks to the running app: one request, its progress, its answer.
struct Client {
    let options: GlobalOptions

    /// Where the app listens: `--socket`, then `PHOTOLIB_SOCKET`, then the installed app's.
    var socketPath: String {
        options.socket ?? ProcessInfo.processInfo.environment["PHOTOLIB_SOCKET"] ?? CommandProtocol.defaultSocketPath
    }

    private var isDefaultSocket: Bool { socketPath == CommandProtocol.defaultSocketPath }

    /// Sends `method` and returns its result. Progress goes to standard error as it comes.
    func call<Params: Codable & Sendable, Result: Codable & Sendable>(
        _ method: String, _ params: Params, as type: Result.Type, wait: Bool = true
    ) throws -> Result {
        #if DEBUG
        // A development photolib is for test instances: the installed app, and the real
        // archive, only by asking for it.
        if options.socket == nil, ProcessInfo.processInfo.environment["PHOTOLIB_SOCKET"] == nil {
            throw CommandError(.refused, """
                A development photolib talks only to the instance given with --socket or PHOTOLIB_SOCKET, \
                so a test never reaches the real archive. To reach the installed app on purpose: \
                --socket \(CommandProtocol.defaultSocketPath)
                """)
        }
        #endif
        let connection = try connect()
        let request = CommandRequest(method: method, wait: wait, params: params)
        try connection.send(CommandProtocol.encoder().encode(request))
        let progress = ProgressPrinter(quiet: options.quiet || options.json)
        let interrupt = Interrupt()
        defer { progress.finish() }
        while let line = try connection.readLine() {
            let reply: CommandReply<Result>
            do {
                reply = try CommandProtocol.decoder().decode(CommandReply<Result>.self, from: line)
            } catch {
                throw CommandError(.failed, "Couldn't read Photo Librarian's answer: \(error). Is photolib from the same version as the app?")
            }
            switch reply.type {
            case .progress:
                if let job = reply.job { interrupt.job = job }
                if let value = reply.progress { progress.show(value) }
            case .notice:
                if let job = reply.job { interrupt.job = job }
                if let message = reply.message { progress.note(message) }
            case .result:
                guard let result = reply.result else {
                    throw CommandError(.failed, "Photo Librarian answered without a result.")
                }
                return result
            case .error:
                throw reply.error ?? CommandError(.failed, "Photo Librarian answered with an error it didn't describe.")
            }
        }
        throw CommandError(.failed, "Photo Librarian closed the connection before answering. It may have quit.")
    }

    /// Connects, starting the installed app first if it isn't running.
    private func connect() throws -> CommandClientConnection {
        do {
            return try CommandClientConnection(path: socketPath)
        } catch CommandSocketError.notListening {
            guard isDefaultSocket, !options.noLaunch, let app = Self.appToLaunch() else {
                throw Unreachable(path: socketPath, launched: false)
            }
            try launch(app)
            let deadline = Date.now.addingTimeInterval(30)
            while Date.now < deadline {
                if let connection = try? CommandClientConnection(path: socketPath) { return connection }
                usleep(250_000)
            }
            throw Unreachable(path: socketPath, launched: true)
        }
    }

    /// The app this photolib belongs to — the bundle it's inside — or the installed one. A
    /// development build never starts one: a development instance has to be isolated from
    /// the real archive by hand (CLAUDE.md).
    static func appToLaunch() -> URL? {
        #if DEBUG
        return nil
        #else
        if let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() {
            var url = executable
            while url.pathComponents.count > 1 {
                url.deleteLastPathComponent()
                if url.pathExtension == "app" { return url }
            }
        }
        let installed = URL(filePath: "/Applications/Photo Librarian.app")
        return FileManager.default.fileExists(atPath: installed.path(percentEncoded: false)) ? installed : nil
        #endif
    }

    /// Starts the app in the background, in the menu bar only.
    private func launch(_ app: URL) throws {
        if !options.quiet && !options.json {
            FileHandle.standardError.write(Data("Starting Photo Librarian…\n".utf8))
        }
        let open = Process()
        open.executableURL = URL(filePath: "/usr/bin/open")
        open.arguments = ["-g", "-j", "-a", app.path(percentEncoded: false), "--args", "-launchedByPhotolib", "YES"]
        try open.run()
        open.waitUntilExit()
    }
}

/// Photo Librarian isn't listening.
struct Unreachable: Error, LocalizedError {
    let path: String
    let launched: Bool

    var errorDescription: String? {
        if launched {
            return "Started Photo Librarian, but it didn't start listening at \(path) within 30 seconds."
        }
        if path == CommandProtocol.defaultSocketPath {
            return """
                Photo Librarian isn't running, and this photolib can't start it. Open Photo Librarian, \
                or use the photolib inside it: /Applications/Photo Librarian.app/Contents/Helpers/photolib.
                """
        }
        return """
            Nothing is listening at \(path). A development build listens only when launched with \
            -cliSocketPath \(path).
            """
    }
}

/// On Ctrl-C while following a job: the job goes on in the app, and this says how to
/// follow or stop it.
final class Interrupt: @unchecked Sendable {
    private let lock = NSLock()
    private var current: String?
    private let source: any DispatchSourceSignal

    var job: String? {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }

    init() {
        signal(SIGINT, SIG_IGN)
        source = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
        source.setEventHandler { [weak self] in
            var message = "\n"
            if let job = self?.job {
                message += """
                    Stopped following \(job). It's still running in Photo Librarian:
                      photolib jobs show \(job) --wait   follows it again
                      photolib jobs cancel \(job)        stops it after the file in flight

                    """
            }
            FileHandle.standardError.write(Data(message.utf8))
            exit(130)
        }
        source.resume()
    }

    deinit {
        source.cancel()
        signal(SIGINT, SIG_DFL)
    }
}

/// Progress on standard error: one line rewritten in a terminal, and a line now and then
/// otherwise, so a log or an agent isn't flooded.
final class ProgressPrinter {
    private let quiet: Bool
    private let isTerminal = isatty(STDERR_FILENO) == 1
    private var lastLine = ""
    private var lastPrinted = Date.distantPast
    private var lastStage = ""
    private var showing = false

    init(quiet: Bool) {
        self.quiet = quiet
    }

    func note(_ message: String) {
        guard !quiet else { return }
        clear()
        write(message + "\n")
    }

    func show(_ progress: JobProgress) {
        guard !quiet else { return }
        let line = Self.describe(progress)
        guard line != lastLine else { return }
        lastLine = line
        if isTerminal {
            let width = Int(Self.terminalWidth()) - 1
            let shown = line.count > width ? String(line.prefix(max(width - 1, 10))) + "…" : line
            write("\r\u{1B}[K" + shown)
            showing = true
        } else if progress.stage != lastStage || Date.now.timeIntervalSince(lastPrinted) >= 30 {
            write(line + "\n")
            lastPrinted = .now
        }
        lastStage = progress.stage
    }

    func finish() {
        clear()
    }

    private func clear() {
        if showing {
            write("\r\u{1B}[K")
            showing = false
        }
    }

    private func write(_ text: String) {
        FileHandle.standardError.write(Data(text.utf8))
    }

    static func describe(_ progress: JobProgress) -> String {
        var parts: [String] = [progress.message ?? Self.stageName(progress.stage)]
        if progress.total > 0 {
            let unit = progress.stage == "comparing" ? "folders" : progress.stage == "waitingForUser" ? "items" : "files"
            parts.append("\(progress.done)/\(progress.total) \(unit)")
        }
        if let done = progress.bytesDone, let total = progress.byteCount, total > 0 {
            parts.append("\(Format.bytes(done)) of \(Format.bytes(total))")
        }
        if let fraction = progress.fraction, progress.stage != "waitingForUser" {
            parts.append("\(Int(fraction * 100))%")
        }
        if let current = progress.current { parts.append(current) }
        return parts.joined(separator: " · ")
    }

    static func stageName(_ stage: String) -> String {
        switch stage {
        case "copying": "Copying"
        case "backingUp": "Backing up"
        case "comparing": "Comparing"
        case "preparing": "Preparing"
        case "waiting": "Waiting"
        case "waitingForUser": "Waiting for you"
        default: stage.prefix(1).uppercased() + stage.dropFirst()
        }
    }

    private static func terminalWidth() -> UInt16 {
        var size = winsize()
        return ioctl(STDERR_FILENO, TIOCGWINSZ, &size) == 0 && size.ws_col > 0 ? size.ws_col : 80
    }
}
