import AppKit
import Foundation
import PhotoLibrarianCore

/// Answers `photolib`, the command line: everything the window does, asked for in a terminal
/// or by an agent, and carried out by the app's own models.
///
/// The app does the work so that nothing about it changes: the Photos permission is the
/// app's, mirrors still run one at a time, an import still keeps backups waiting, and a
/// development build still only pretends to write to Photos. The user sees in the window
/// what a command did. Removing from iCloud Photos opens the same sheet the window does,
/// and waits for the user to confirm it there.
///
/// The installed app listens at `CommandProtocol.defaultSocketPath`. A development build
/// listens only when launched with `-cliSocketPath <path>`, so testing never reaches the
/// user's own instance, and it only changes settings given on its own command line.
@MainActor
final class CommandServer {
    /// `photolib` started the app because it wasn't running: it stays in the menu bar.
    static var launchedByCommandLine: Bool {
        UserDefaults.standard.bool(forKey: launchedKey)
    }

    static let launchedKey = "launchedByPhotolib"

    /// Where to listen, if anywhere.
    static var socketPath: String? {
        let given = UserDefaults.standard.string(forKey: "cliSocketPath")
        #if DEBUG
        return given
        #else
        return given ?? CommandProtocol.defaultSocketPath
        #endif
    }

    let app: AppModel
    let jobs = CommandJobs()
    private(set) var listeningPath: String?
    private var listener: CommandListener?

    init(app: AppModel) {
        self.app = app
    }

    var settings: ImportSettings { app.settings }

    func start() {
        guard let path = Self.socketPath else {
            Log.app.notice("Development build without -cliSocketPath: photolib can't reach this instance")
            return
        }
        let accept: @Sendable (CommandConnection) -> Void = { [weak self] connection in
            Task { @MainActor in await self?.handle(connection) }
        }
        Task {
            // A copy of the app that's quitting as this one starts may still be answering
            // there for a moment.
            for attempt in 1...15 {
                do {
                    listener = try CommandListener(path: path, accept: accept)
                    listeningPath = path
                    Log.app.notice("Listening for photolib at \(path, privacy: .public)")
                    return
                } catch CommandSocketError.inUse where attempt < 15 {
                    try? await Task.sleep(for: .seconds(2))
                } catch {
                    Log.app.error("Couldn't listen for photolib at \(path, privacy: .public): \(error.localizedDescription, privacy: .public)")
                    return
                }
            }
        }
    }

    func stop() {
        listener?.stop()
        listener = nil
    }

    // MARK: Requests

    private func handle(_ connection: CommandConnection) async {
        let reply = Reply(connection: connection)
        do {
            let data = try await connection.readRequest()
            let head = try CommandProtocol.decoder().decode(CommandHead.self, from: data)
            guard head.version == CommandProtocol.version else {
                throw CommandError(.versionMismatch, """
                    photolib speaks version \(head.version) of the protocol and Photo Librarian \
                    \(CommandProtocol.version). Use the photolib inside the running app.
                    """)
            }
            // Lightroom's plug-in asks every few seconds: that's not worth a line each time.
            if head.method != "lightroom.pending" { Log.app.notice("photolib: \(head.method, privacy: .public)") }
            try await route(head, Request(data: data), reply)
        } catch let error as CommandError {
            reply.error(error)
        } catch let error as DecodingError {
            reply.error(CommandError(.invalidRequest, Self.describe(error)))
        } catch {
            reply.error(CommandError(.failed, error.localizedDescription))
        }
        connection.close()
    }

    private func route(_ head: CommandHead, _ request: Request, _ reply: Reply) async throws {
        switch head.method {
        case "status": reply.result(await status())
        case "open": reply.result(try await open(request.params()))

        case "sources.list": reply.result(sourcesList())
        case "sources.plan": reply.result(try await plan(request.params()))
        case "sources.import":
            switch try await importSource(request.params()) {
            case .done(let result): reply.result(result)
            case .job(let work): await run(work, wait: head.wait, reply)
            }
        case "sources.eject": reply.result(try await eject(request.params()))
        case "sources.close": reply.result(try close(request.params()))

        case "history.list": reply.result(try history(request.params()))
        case "history.show": reply.result(try session(request.params()))
        case "backups.pending": reply.result(try await pendingBackups(request.params()))
        case "backups.resume":
            switch try await resumeBackups() {
            case .done(let result): reply.result(result)
            case .job(let work): await run(work, wait: head.wait, reply)
            }

        case "mirrors.list": reply.result(mirrorsList())
        case "mirrors.show": reply.result(try mirrorShow(request.params()))
        case "mirrors.add": reply.result(try await mirrorsAdd(request.params()))
        case "mirrors.edit": reply.result(try await mirrorsEdit(request.params()))
        case "mirrors.remove": reply.result(try mirrorsRemove(request.params()))
        case "mirrors.run": await run(try mirrorsRun(request.params(), check: false), wait: head.wait, reply)
        case "mirrors.check": await run(try mirrorsRun(request.params(), check: true), wait: head.wait, reply)
        case "mirrors.cancel": reply.result(try mirrorsCancel(request.params()))
        case "mirrors.history": reply.result(try mirrorsHistory(request.params()))

        case "library.status": reply.result(try await libraryStatus())
        case "library.find": reply.result(try await libraryFind(request.params()))
        case "library.scan":
            switch try libraryScan(request.params()) {
            case .done(let result): reply.result(result)
            case .job(let work): await run(work, wait: head.wait, reply)
            }

        case "library.similar": reply.result(try await librarySimilar(request.params()))
        case "library.analyse":
            switch try libraryAnalyse(request.params()) {
            case .done(let result): reply.result(result)
            case .job(let work): await run(work, wait: head.wait, reply)
            }

        case "model.status": reply.result(try modelStatus())
        case "model.install":
            switch try modelInstall(request.params()) {
            case .done(let result): reply.result(result)
            case .job(let work): await run(work, wait: head.wait, reply)
            }

        case "locations.list": reply.result(await locationsList())
        case "locations.add": reply.result(try await locationsAdd(request.params()))
        case "locations.remove": reply.result(try locationsRemove(request.params()))
        case "folders.list": reply.result(try await listFolder(request.params()))
        case "thumbnail": reply.result(try await thumbnail(request.params()))

        case "film.list": reply.result(await filmList())
        case "film.show": reply.result(try await filmShow(request.params()))
        case "film.set": reply.result(try await filmSet(request.params()))
        case "film.forget": reply.result(try await filmForget(request.params()))
        case "film.straighten": reply.result(try await filmStraighten(request.params()))

        case "lightroom.status": reply.result(try await lightroomStatus())
        case "lightroom.pending": reply.result(try await lightroomPending(request.params()))
        case "lightroom.added": reply.result(try await lightroomAdded(request.params()))
        case "lightroom.refused": reply.result(try await lightroomRefused(request.params()))
        case "lightroom.retry": reply.result(try await lightroomRetry())
        case "lightroom.queue": reply.result(try await lightroomQueue(request.params()))
        case "lightroom.install": reply.result(try lightroomInstall(request.params()))

        case "settings.get": reply.result(try settingsGet(request.params()))
        case "settings.set": reply.result(try await settingsSet(request.params()))

        case "photos.status": reply.result(try await photosStatus())
        case "photos.list": reply.result(try await photosList(request.params()))
        case "photos.show": reply.result(try await photosShow(request.params()))
        case "photos.edit": reply.result(try await photosEdit(request.params()))
        case "photos.import":
            switch try await photosImport(request.params()) {
            case .done(let result): reply.result(result)
            case .job(let work): await run(work, wait: head.wait, reply)
            }
        case "photos.findExports":
            switch try await photosFindExports(request.params()) {
            case .done(let result): reply.result(result)
            case .job(let work): await run(work, wait: head.wait, reply)
            }
        case "photos.checkRemoval": reply.result(try await photosCheckRemoval(request.params()))
        case "photos.remove":
            switch try await photosRemove(request.params()) {
            case .done(let result): reply.result(result)
            case .job(let work): await run(work, wait: head.wait, reply)
            }

        case "jobs.list": reply.result(jobs.all.map(\.info))
        case "jobs.show":
            let ref: JobRef = try request.params()
            let job = try jobs.find(ref.job)
            if head.wait { await follow(job, reply, sendResult: false) }
            reply.result(job.info)
        case "jobs.cancel":
            let ref: JobRef = try request.params()
            let job = try jobs.find(ref.job)
            guard job.state == .running else { throw CommandError(.invalidArgument, "\(job.id) has already \(job.state.rawValue).") }
            if job.kind == "photos.remove", app.photos.removal.isRemoving {
                throw CommandError(.busy, "Too late: Remove was clicked, and the photos are being removed.")
            }
            job.cancel()
            let after = switch job.kind {
            case "photos.remove": "The removal sheet closes; nothing is removed."
            case "library.analyse": "It stops after the photo in hand; what's been looked at is kept."
            case "photos.findExports": "It stops after the photos in flight; what's found so far stays linked."
            case "model.install": "It stops now; what's come so far is kept, and the next install goes on from there."
            default: "It stops after the file in flight; what's already copied stays, verified."
            }
            reply.result(MessageResult("Cancelling \(job.id): \(job.title). \(after)"))

        default:
            throw CommandError(.invalidRequest, "Photo Librarian has no method “\(head.method)”. Is photolib newer than the app?")
        }
    }

    /// Off the main actor: an asleep NAS can take seconds to answer.
    @concurrent
    nonisolated static func isFile(_ url: URL) async -> Bool {
        (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
    }

    // MARK: Jobs

    /// Something long, checked and ready to start: `run` starts it as a job.
    struct JobWork<Result: Codable & Sendable> {
        let kind: String
        let title: String
        let body: @MainActor (CommandJob) async throws -> Result
    }

    /// Either an answer straight away — nothing to do, or a dry run — or a job to start.
    enum Outcome<Result: Codable & Sendable> {
        case done(Result)
        case job(JobWork<Result>)
    }

    /// Starts the work as a job; with `wait`, follows it to the end, and otherwise answers
    /// with the job at once.
    private func run<Result>(_ work: JobWork<Result>, wait: Bool, _ reply: Reply) async {
        let job = jobs.start(kind: work.kind, title: work.title)
        job.task = Task {
            do {
                let value = try await work.body(job)
                job.finish(try JSONValue(encoding: value))
            } catch let error as CommandError {
                job.fail(error)
            } catch is CancellationError {
                job.fail(CommandError(.cancelled, "Cancelled."))
            } catch {
                job.fail(CommandError(.failed, error.localizedDescription))
            }
        }
        guard wait else {
            reply.result(job.info)
            return
        }
        await follow(job, reply, sendResult: true)
    }

    /// Sends a job's progress until it ends; then its result, or why it has none.
    private func follow(_ job: CommandJob, _ reply: Reply, sendResult: Bool) async {
        reply.notice(job: job.id, "\(job.id): \(job.title)")
        if let progress = job.progress { reply.progress(job: job.id, progress) }
        let observer = job.observe { event in
            switch event {
            case .progress(let progress): reply.progress(job: job.id, progress)
            case .notice(let message): reply.notice(job: job.id, message)
            }
        }
        await job.finished()
        job.stopObserving(observer)
        guard sendResult else { return }
        if let error = job.error {
            reply.error(error)
        } else {
            reply.result(job.result ?? .null)
        }
    }

    /// Runs `body`, copying what `read` says into the job's progress twice a second.
    func polling<Value>(
        _ job: CommandJob, _ read: @escaping @MainActor () -> JobProgress?, _ body: () async throws -> Value
    ) async rethrows -> Value {
        let poll = Task {
            while !Task.isCancelled {
                if let progress = read() { job.progress = progress }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        defer { poll.cancel() }
        return try await body()
    }

    // MARK: Status

    func status() async -> StatusResult {
        let primary = settings.primary
        let backup = settings.backupRootPath.isEmpty
            ? nil
            : Destination(root: URL(filePath: settings.backupRootPath, directoryHint: .isDirectory))
        let online = await AppModel.availability(primary, backup)
        return StatusResult(
            app: appInfo,
            importFolder: primary.map { RootInfo(path: $0.root.path(percentEncoded: false), drive: $0.driveName, online: online.primary) },
            backupFolder: backup.map {
                RootInfo(path: $0.root.path(percentEncoded: false), drive: $0.driveName, online: online.backup, enabled: settings.backupEnabled)
            },
            pendingBackups: app.pendingBackups,
            importing: app.isImporting,
            backingUp: app.isBackingUp,
            sources: app.sources.map { sourceInfo($0) },
            backup: backupActivity,
            photos: photosActivity,
            jobs: jobs.all.filter { $0.state == .running }.map(\.info)
        )
    }

    var appInfo: AppInfo {
        let info = Bundle.main.infoDictionary ?? [:]
        #if DEBUG
        let isDevelopment = true
        #else
        let isDevelopment = false
        #endif
        return AppInfo(
            version: info["CFBundleShortVersionString"] as? String ?? "?",
            build: info["CFBundleVersion"] as? String ?? "?",
            isDevelopmentBuild: isDevelopment,
            pid: getpid(),
            socketPath: listeningPath ?? "",
            libraryPath: settings.libraryPath,
            writesToPhotos: PhotosEditor.allowsChanges,
            mirrorsCopy: BackupModel.mayCopy
        )
    }

    /// Shows a place in the window.
    func open(_ params: OpenParams) async throws -> MessageResult {
        // Moving away from iCloud Photos would take the removal sheet with it, and leave a
        // `photos remove` waiting on a sheet nobody can see.
        if app.photos.removal.isPresented, params.place != "photos", params.place != "settings" {
            throw CommandError(.busy, "The removal sheet is open in Photo Librarian: confirm or cancel it first.")
        }
        if let asset = params.asset {
            try requirePhotosAccess()
            guard await Self.assetExists(asset) else {
                throw CommandError(.notFound, "\(asset) isn't in the Photos library.")
            }
            app.showInPhotos(asset)
            return MessageResult("Showing \(asset) in iCloud Photos.")
        }
        if let path = params.path {
            let url = URL(filePath: path, directoryHint: .isDirectory).standardizedFileURL
            if let model = app.sources.first(where: { $0.source.url.standardizedFileURL == url }) ?? app.model(for: path) {
                app.show(model)
                return MessageResult("Showing \(model.source.name).")
            }
            let inLocation = app.locations.contains { url.pathComponents.starts(with: $0.url.pathComponents) }
            guard inLocation else {
                throw CommandError(.notFound, """
                    \(path) isn't open for import or in a location. `photolib plan \(path)` opens it for import; \
                    `photolib locations add` adds a folder to browse.
                    """)
            }
            // A file shows its folder, with the file picked out: the way an export's badge
            // shows its original.
            let file = URL(filePath: path).standardizedFileURL
            if await Self.isFile(file) {
                app.reveal(file: file)
                app.windows.showMain()
                return MessageResult("Showing \(file.lastPathComponent) in \(file.deletingLastPathComponent().lastPathComponent).")
            }
            app.reveal(url)
            app.windows.showMain()
            return MessageResult("Showing \(url.lastPathComponent).")
        }
        switch params.place ?? "" {
        case "library": app.selection = .library
        case "finder":
            if let name = params.finderSource {
                guard let place = FinderPlace(rawValue: name) else {
                    throw CommandError(.invalidArgument, "The panel looks in library or photos, not “\(name)”.")
                }
                app.finder.show(place)
            }
            app.showFinder()
            return MessageResult("Showing the panel to find a photo in, under the menu bar icon. It looks in \(app.finder.source.place.title).")
        case "photos": app.selection = .photos
        case "backup": app.selection = .backup
        case "history": app.selection = .history
        case "settings":
            app.windows.showSettings()
            return MessageResult("Showing Settings.")
        case "", "window": break
        default:
            throw CommandError(.invalidArgument, "Open takes finder, library, photos, backup, history, settings, or a folder's path.")
        }
        app.windows.showMain()
        return MessageResult("Showing Photo Librarian.")
    }

    // MARK: Helpers

    /// A request's parameters, read once the method is known.
    struct Request {
        let data: Data

        func params<Params: Codable & Sendable>() throws -> Params {
            try CommandProtocol.decoder().decode(CommandRequest<Params>.self, from: data).params
        }
    }

    /// Writes a request's answer, a line at a time.
    struct Reply: Sendable {
        let connection: CommandConnection

        func result(_ value: some Codable & Sendable) {
            send(CommandReply(type: .result, result: value))
        }

        func error(_ error: CommandError) {
            send(CommandReply<NoParams>(type: .error, error: error))
        }

        func progress(job: String, _ progress: JobProgress) {
            send(CommandReply<NoParams>(type: .progress, job: job, progress: progress))
        }

        func notice(job: String?, _ message: String) {
            send(CommandReply<NoParams>(type: .notice, job: job, message: message))
        }

        private func send<Result>(_ reply: CommandReply<Result>) {
            do {
                connection.send(try CommandProtocol.encoder().encode(reply))
            } catch {
                Log.app.error("Couldn't encode a photolib reply: \(error.localizedDescription, privacy: .public)")
                let fallback = CommandReply<NoParams>(type: .error, error: CommandError(.failed, "The answer couldn't be encoded."))
                if let data = try? CommandProtocol.encoder().encode(fallback) { connection.send(data) }
            }
        }
    }

    private static func describe(_ error: DecodingError) -> String {
        switch error {
        case .keyNotFound(let key, let context):
            "Missing “\(key.stringValue)”\(path(context))."
        case .typeMismatch(_, let context), .valueNotFound(_, let context), .dataCorrupted(let context):
            "\(context.debugDescription)\(path(context))"
        @unknown default:
            error.localizedDescription
        }
    }

    private static func path(_ context: DecodingError.Context) -> String {
        let path = context.codingPath.map(\.stringValue).joined(separator: ".")
        return path.isEmpty ? "" : " at \(path)"
    }

    /// A day typed as `yyyy-MM-dd`.
    nonisolated static func day(_ text: String, _ what: String) throws -> DayKey {
        guard let day = DayKey(text: text) else {
            throw CommandError(.invalidArgument, "\(what) “\(text)” isn't a day: use yyyy-MM-dd, like 2026-09-25.")
        }
        return day
    }

    /// Off the main actor: an asleep NAS can take seconds to say whether a folder is there.
    @concurrent
    nonisolated static func isAvailableFolder(_ url: URL) async -> Bool {
        url.isAvailableFolder
    }

    /// An absolute, standardised path, with `~` expanded.
    static func absolute(_ path: String) throws -> URL {
        let expanded = (path as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else {
            throw CommandError(.invalidArgument, "“\(path)” isn't an absolute path.")
        }
        return URL(filePath: expanded, directoryHint: .isDirectory).standardizedFileURL
    }

    /// In a development build, whether `photolib` may change this setting: only when this
    /// launch was given it on its command line. Saved, anything else would change the
    /// installed app's settings — they share one set of defaults.
    func checkMayChange(_ key: String, as flag: String) throws {
        #if DEBUG
        guard settings.isGivenOnCommandLine(key) else {
            throw CommandError(.refused, """
                A development build only changes settings it was launched with, so it never \
                changes the installed app's. Launch it with -\(flag) <value>.
                """)
        }
        #endif
    }
}

// MARK: - Jobs

/// The jobs `photolib` has started since launch, newest last. Kept while the app runs, at
/// most 100.
@MainActor
final class CommandJobs {
    private(set) var all: [CommandJob] = []
    private var count = 0

    func start(kind: String, title: String) -> CommandJob {
        count += 1
        let job = CommandJob(id: "j\(count)", kind: kind, title: title)
        all.append(job)
        if all.count > 100, let index = all.firstIndex(where: { $0.state != .running }) {
            all.remove(at: index)
        }
        return job
    }

    func find(_ id: String) throws -> CommandJob {
        let wanted = id.hasPrefix("j") ? id : "j\(id)"
        guard let job = all.first(where: { $0.id == wanted }) else {
            throw CommandError(.notFound, "No job \(id). `photolib jobs` lists them; they're kept until the app quits.")
        }
        return job
    }
}

@MainActor
final class CommandJob {
    enum Event {
        case progress(JobProgress)
        case notice(String)
    }

    let id: String
    let kind: String
    let title: String
    let startedAt = Date.now
    private(set) var state: JobInfo.State = .running
    private(set) var finishedAt: Date?
    private(set) var result: JSONValue?
    private(set) var error: CommandError?
    var progress: JobProgress? {
        didSet {
            guard let progress, progress != oldValue else { return }
            emit(.progress(progress))
        }
    }
    /// What stops it: the model's own cancel. Set by the work once it's started.
    var onCancel: (@MainActor () -> Void)?
    var task: Task<Void, Never>?
    private(set) var isCancelled = false

    private var observers: [UUID: @MainActor (Event) -> Void] = [:]
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(id: String, kind: String, title: String) {
        self.id = id
        self.kind = kind
        self.title = title
    }

    var info: JobInfo {
        JobInfo(
            id: id, kind: kind, title: title, state: state, startedAt: startedAt, finishedAt: finishedAt,
            progress: progress, result: result, error: error
        )
    }

    func notice(_ message: String) {
        emit(.notice(message))
    }

    func observe(_ observer: @escaping @MainActor (Event) -> Void) -> UUID {
        let id = UUID()
        observers[id] = observer
        return id
    }

    func stopObserving(_ id: UUID) {
        observers[id] = nil
    }

    /// Returns once the job has ended.
    func finished() async {
        guard state == .running else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    /// The work stops the way the window's Cancel stops it: after the file in flight.
    func cancel() {
        guard state == .running, !isCancelled else { return }
        isCancelled = true
        Log.app.notice("photolib: cancelling \(self.id, privacy: .public)")
        onCancel?()
        task?.cancel()
    }

    func finish(_ result: JSONValue) {
        end(isCancelled ? .cancelled : .finished, result: result, error: nil)
    }

    func fail(_ error: CommandError) {
        end(error.code == .cancelled ? .cancelled : .failed, result: nil, error: error)
    }

    private func end(_ state: JobInfo.State, result: JSONValue?, error: CommandError?) {
        guard self.state == .running else { return }
        self.state = state
        self.result = result
        self.error = error
        finishedAt = .now
        Log.app.notice("photolib: \(self.id, privacy: .public) \(state.rawValue, privacy: .public): \(self.title, privacy: .public)")
        let waiting = waiters
        waiters = []
        waiting.forEach { $0.resume() }
    }

    private func emit(_ event: Event) {
        for observer in observers.values { observer(event) }
    }
}
