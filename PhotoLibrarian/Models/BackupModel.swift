import AppKit
import Foundation
import Observation
import PhotoLibrarianCore
import Synchronization
import UserNotifications

/// Keeps the archive's second copy: runs the mirrors (`Mirror`) on a schedule, when a drive
/// they use connects, after an import, or when asked — and says how each one stands. What
/// `sync-photo-archive.sh` and `check-backup-health.sh` did, from the menu bar.
///
/// One mirror runs at a time. A run compares first (`MirrorRunner.plan`), then copies
/// (`MirrorRunner.run`); a check only compares. Every run is recorded (`MirrorRun`), so the
/// Backup view and a notification can say when one last succeeded.
@MainActor @Observable
final class BackupModel {
    /// How one mirror stands.
    struct Status {
        var history = MirrorHistory()
        /// The latest compare since launch: what's only at the source, what differs.
        var plan: MirrorPlan?
        /// The latest run's report since launch, for its failures.
        var report: MirrorReport?
        /// Whether its folders are there right now; nil until looked at.
        var sourceOnline: Bool?
        var destinationOnline: Bool?
        /// Why it isn't running now when it otherwise would: "Lightroom Classic is open".
        var blockedReason: String?

        /// No successful run in `BackupModel.staleAfter`, or never.
        var isStale: Bool {
            guard let lastSuccess = history.lastSuccess else { return true }
            return Date.now.timeIntervalSince(lastSuccess) > BackupModel.staleAfter
        }
    }

    enum Activity: Equatable {
        case idle
        /// Comparing, for a check or before copying.
        case checking(UUID)
        case copying(UUID)
    }

    /// A mirror waiting its turn.
    struct Job: Equatable {
        enum Kind { case run, check }

        let mirrorID: UUID
        var kind: Kind
        /// What asked for it, for the log: "scheduled", "after an import".
        let reason: String
        /// Asked for by the user, for this mirror: it runs even when it's switched off.
        /// Nothing else runs a mirror that's off.
        var isAsked = false
        /// What `photolib` waits on (`runAndWait`).
        let token = UUID()
    }

    /// A mirror that hasn't succeeded in this long is worth a warning: what the health
    /// check's 48 hours were.
    nonisolated static let staleAfter: TimeInterval = 48 * 3600
    /// How often the schedule looks for a mirror that's due.
    nonisolated static let tickInterval: Duration = .seconds(5 * 60)
    /// The schedule's first look after launch. A login launch stays quiet while the Mac
    /// settles; a drive that connects meanwhile gets its run from `volumesChanged`.
    nonisolated static let firstTick: Duration = .seconds(2 * 60)
    /// How long after an import the mirrors run, so a burst of imports — one card, then
    /// the next — starts one round rather than several.
    nonisolated static let afterImportDelay: Duration = .seconds(30)
    /// How often a mirror waiting for an import looks again.
    nonisolated static let importPoll: Duration = .seconds(5)

    private(set) var activity: Activity = .idle
    /// While comparing: folders listed so far.
    private(set) var checkProgress: MirrorProgress?
    /// While copying.
    private(set) var copyProgress: ImportProgress?
    private(set) var statuses: [UUID: Status] = [:]
    /// Newest first, across every mirror.
    private(set) var recentRuns: [MirrorRun] = []
    /// Waiting their turn, in order. The one running now isn't in it.
    private(set) var queue: [Job] = []

    let settings: ImportSettings
    let store: LibraryStore?

    /// Whether anything is importing: a card, a folder, iCloud Photos, or backups that
    /// waited for their drive. `AppModel` sets it. The schedule waits for imports, and no
    /// mirror starts copying during one: an import's backup and a mirror could otherwise
    /// be writing the same file at the same time.
    @ObservationIgnored var isImporting: @MainActor () -> Bool = { false }
    /// A notification was clicked: show the Backup view.
    @ObservationIgnored var onShowBackup: (@MainActor () -> Void)?
    /// A run copied or replaced something: the library has new copies to find.
    @ObservationIgnored var onCopied: (@MainActor () -> Void)?

    private struct Current {
        let job: Job
        let task: Task<MirrorRun?, Never>
    }

    @ObservationIgnored private var current: Current?
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var schedule: Task<Void, Never>?
    @ObservationIgnored private var afterImport: Task<Void, Never>?
    @ObservationIgnored private var isStarted = false
    @ObservationIgnored private var askedForNotifications = false
    @ObservationIgnored private let apps: RunningApps
    @ObservationIgnored private var appObservers: [any NSObjectProtocol] = []
    @ObservationIgnored private var notificationDelegate: NotificationDelegate?
    /// `photolib` waiting for jobs, by `Job.token`: each gets the job's record, or nil when
    /// it never ran.
    @ObservationIgnored private var waiters: [UUID: [CheckedContinuation<MirrorRun?, Never>]] = [:]
    /// Mirrors that didn't run, or stopped, because an app they wait for was open. They run
    /// once it quits.
    @ObservationIgnored private var blockedByApp: Set<UUID> = []
    /// Each mirror's conflicts at its latest compare since launch, by relative path, so the
    /// same ones don't notify twice.
    @ObservationIgnored private var knownConflicts: [UUID: Set<String>] = [:]
    /// The mirrors as they were last seen, to tell which ones `mirrorsChanged` changed.
    @ObservationIgnored private var knownMirrors: [Mirror]

    init(settings: ImportSettings, store: LibraryStore?) {
        self.settings = settings
        self.store = store
        apps = RunningApps(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        knownMirrors = settings.mirrors
    }

    var mirrors: [Mirror] { settings.mirrors }

    var isBusy: Bool { activity != .idle }

    /// Copying right now. Imports' backups that waited for their drive wait for this, as a
    /// mirror waits for them.
    var isCopying: Bool {
        if case .copying = activity { true } else { false }
    }

    func status(for mirror: Mirror) -> Status { statuses[mirror.id] ?? Status() }

    /// Waiting its turn.
    func isQueued(_ mirror: Mirror) -> Bool { queue.contains { $0.mirrorID == mirror.id } }

    /// Mirrors that need attention: stale, failed last time, or with conflicts.
    var problemCount: Int {
        mirrors.count { mirror in
            guard mirror.isEnabled else { return false }
            let status = status(for: mirror)
            // Since launch the plan knows; before the first compare, the last record does.
            let conflicts = status.plan?.conflicts.count ?? status.history.latest?.conflicts ?? 0
            return status.isStale
                || status.history.latest?.outcome == .failed
                || conflicts > 0
                || status.plan?.unreadable.isEmpty == false
        }
    }

    /// Whether mirrors copy, and run on their own. Always in the app the user runs; a
    /// development build only for mirrors it was given on the command line (`DebugMirrors`),
    /// so it never backs up the real archive alongside the user's own instance.
    static var mayCopy: Bool {
        #if DEBUG
        DebugMirrors.fromArguments
        #else
        true
        #endif
    }

    // MARK: Starting and stopping

    /// At launch: reads the history, closes runs the app was stopped in the middle of,
    /// and starts the schedule. The first run waits a little, so a login launch stays quiet.
    func start() {
        guard !isStarted else { return }
        isStarted = true
        if let store {
            do {
                try store.closeUnfinishedMirrorRuns()
            } catch {
                Log.store.error("Couldn't close unfinished mirror runs: \(error.localizedDescription, privacy: .public)")
            }
        }
        reloadHistory()
        watchApps()
        let delegate = NotificationDelegate { [weak self] in self?.onShowBackup?() }
        notificationDelegate = delegate
        UNUserNotificationCenter.current().delegate = delegate
        volumesChanged()
        guard Self.mayCopy else {
            Log.backup.notice("Development build without -mirrors: mirrors don't run on their own, and a run only compares")
            return
        }
        schedule = Task { [weak self] in
            try? await Task.sleep(for: Self.firstTick)
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: Self.tickInterval)
            }
        }
    }

    /// Stops after the file in flight. What's copied stays, verified.
    func cancel() {
        guard current != nil || !queue.isEmpty || afterImport != nil else { return }
        Log.backup.notice("Backup cancelled, with \(self.queue.count) waiting")
        let waiting = queue
        queue.removeAll()
        dropped(waiting)
        afterImport?.cancel()
        afterImport = nil
        current?.task.cancel()
    }

    // MARK: Running

    /// Compares and copies every enabled mirror, one after another.
    func runAll(reason: String) {
        for mirror in mirrors where mirror.isEnabled { enqueue(mirror.id, .run, reason: reason) }
    }

    /// Compares and copies one mirror.
    func run(_ id: UUID) {
        enqueue(id, .run, reason: "asked", isAsked: true)
    }

    /// Compares one mirror, copying nothing.
    func check(_ id: UUID) {
        enqueue(id, .check, reason: "asked", isAsked: true)
    }

    /// Compares every enabled mirror, copying nothing.
    func checkAll() {
        for mirror in mirrors where mirror.isEnabled { enqueue(mirror.id, .check, reason: "asked") }
    }

    /// For `photolib`: runs or compares one mirror the way Back Up Now does — even one
    /// that's switched off — and returns its record once it's done. Nil when it never ran:
    /// cancelled while it waited.
    func runAndWait(_ id: UUID, check: Bool) async -> MirrorRun? {
        guard let token = enqueue(id, check ? .check : .run, reason: "photolib", isAsked: true) else { return nil }
        return await withCheckedContinuation { waiters[token, default: []].append($0) }
    }

    /// Stops one mirror: off the queue, and stopped after the file in flight if it's running.
    func cancel(_ id: UUID) {
        let waiting = queue.filter { $0.mirrorID == id }
        queue.removeAll { $0.mirrorID == id }
        dropped(waiting)
        if current?.job.mirrorID == id { current?.task.cancel() }
    }

    /// Jobs taken off the queue before they ran: whoever waits for one gets nil.
    private func dropped(_ jobs: [Job]) {
        for job in jobs {
            waiters.removeValue(forKey: job.token)?.forEach { $0.resume(returning: nil) }
        }
    }

    /// Queues a mirror, unless it's waiting already: a check waiting becomes a run if a run
    /// is asked for. One running now is queued again only when `evenIfRunning` — after an
    /// import, whose files its compare didn't see.
    ///
    /// Returns the token of the job that will do what was asked: a new one, the one waiting,
    /// or the one running. Nil when nothing will.
    @discardableResult
    private func enqueue(
        _ id: UUID, _ kind: Job.Kind, reason: String, evenIfRunning: Bool = false, isAsked: Bool = false
    ) -> UUID? {
        guard let mirror = mirrors.first(where: { $0.id == id }), mirror.isEnabled || isAsked else { return nil }
        if let index = queue.firstIndex(where: { $0.mirrorID == id }) {
            if kind == .run { queue[index].kind = .run }
            if isAsked { queue[index].isAsked = true }
            return queue[index].token
        }
        if let running = current?.job, running.mirrorID == id, !evenIfRunning, running.kind == .run || kind == .check {
            return running.token
        }
        let job = Job(mirrorID: id, kind: kind, reason: reason, isAsked: isAsked)
        queue.append(job)
        startWorking()
        return job.token
    }

    /// Works through the queue, one mirror at a time. Each gets a task of its own, so
    /// cancelling one leaves the worker to carry on with whatever is queued after.
    private func startWorking() {
        guard worker == nil, !queue.isEmpty else { return }
        worker = Task {
            while !queue.isEmpty {
                let job = queue.removeFirst()
                let task = Task { await perform(job) }
                current = Current(job: job, task: task)
                let run = await task.value
                current = nil
                finished(job, run)
            }
            activity = .idle
            checkProgress = nil
            copyProgress = nil
            worker = nil
        }
    }

    /// Compares one mirror, and for a run copies what's missing. Returns the record, or nil
    /// when it never started: cancelled while waiting for an import.
    private func perform(_ job: Job) async -> MirrorRun? {
        // Switched off since it was queued: only the user's own Back Up Now runs it now.
        guard let mirror = mirrors.first(where: { $0.id == job.mirrorID }), mirror.isEnabled || job.isAsked else {
            return nil
        }
        let id = mirror.id
        activity = .idle
        checkProgress = nil
        copyProgress = nil
        var copies = job.kind == .run
        if copies, !Self.mayCopy {
            Log.backup.notice("Dry run of \(mirror.name, privacy: .public): a development build copies only for mirrors passed with -mirrors")
            copies = false
        }
        if copies {
            guard await waitForImports(mirror) else { return nil }
        }

        activity = .checking(id)
        Log.backup.notice("""
            \(copies ? "Running" : "Checking", privacy: .public) \(mirror.name, privacy: .public) \
            (\(job.reason, privacy: .public)): \(mirror.source, privacy: .public) → \(mirror.destination, privacy: .public)
            """)
        var record = save(MirrorRun(mirrorId: id.uuidString, mirrorName: mirror.name, outcome: .running))
        reloadHistory()

        let online = await Self.availability(of: [mirror])[id] ?? Availability(source: false, destination: false)
        setAvailability(online, for: id)
        if !online.source {
            finish(&record, .skipped, note: MirrorError.sourceUnavailable(mirror.source).localizedDescription)
            return record
        }
        if !online.destination {
            finish(&record, .skipped, note: MirrorError.destinationUnavailable(mirror.destination).localizedDescription)
            return record
        }
        if Task.isCancelled {
            finish(&record, .cancelled)
            return record
        }
        if copies, let app = runningBlocker(of: mirror) {
            block(id, by: app)
            finish(&record, .skipped, note: "\(app) is open")
            return record
        }

        let plan: MirrorPlan
        // The last folder goes at once: that's the compare done.
        let checked = ProgressThrottle<MirrorProgress>(urgent: { new, _ in new.foldersDone == new.folderCount }) { progress in
            guard self.activity == .checking(id), (self.checkProgress?.foldersDone ?? -1) <= progress.foldersDone else { return }
            self.checkProgress = progress
        }
        do {
            plan = try await MirrorRunner.plan(mirror) { progress in
                Task { @MainActor in checked.send(progress) }
            }
        } catch {
            if Task.isCancelled || error is CancellationError {
                finish(&record, .cancelled)
            } else if let error = error as? MirrorError, error != .overlapping {
                // A drive went away after it was looked at: that's a skip, not a failure.
                if case .sourceUnavailable = error { statuses[id]?.sourceOnline = false }
                if case .destinationUnavailable = error { statuses[id]?.destinationOnline = false }
                finish(&record, .skipped, note: error.localizedDescription)
            } else {
                finish(&record, .failed, note: error.localizedDescription)
            }
            return record
        }
        // A compare stopped part way may still return what it listed; that isn't a plan.
        if Task.isCancelled {
            finish(&record, .cancelled)
            return record
        }

        statuses[id, default: Status()].plan = plan
        record.sourceFiles = plan.sourceFileCount
        record.inSync = plan.inSync
        record.missing = plan.missing.count
        record.changed = plan.changed.count
        record.conflicts = plan.conflicts.count
        if !plan.unreadable.isEmpty { record.note = Self.unreadableNote(plan.unreadable) }
        noticeConflicts(in: plan)

        guard copies else {
            finish(&record, .checked)
            return record
        }
        // Folders it couldn't read hold files it can't have backed up: not a success, or
        // an SSD pulled mid-walk would look backed up.
        let unreadOutcome: MirrorRun.Outcome = plan.unreadable.isEmpty ? .ok : .failed
        guard !plan.toCopy.isEmpty else {
            statuses[id]?.report = MirrorReport()
            finish(&record, unreadOutcome)
            return record
        }
        // An import may have started while comparing, or Lightroom opened.
        guard await waitForImports(mirror) else {
            finish(&record, .cancelled)
            return record
        }
        if let app = runningBlocker(of: mirror) {
            block(id, by: app)
            finish(&record, .skipped, note: "\(app) is open")
            return record
        }

        // Nothing awaits between the last look at imports and this, so an import's own
        // backup can't start in between: it waits for `isCopying`.
        activity = .copying(id)
        unblock(id)
        copyProgress = ImportProgress(
            stage: .backingUp, filesDone: 0, fileCount: plan.toCopy.count,
            bytesDone: 0, byteCount: plan.bytesToCopy, currentFile: nil
        )
        let apps = apps
        let waitsFor = mirror.pausedWhileRunning
        // A first backup of a whole archive takes hours; the Mac mustn't sleep on it.
        let sleepless = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled], reason: "Backing up \(mirror.name)"
        )
        let copied = ProgressThrottle<ImportProgress> { progress in
            guard self.activity == .copying(id), self.copyProgress.map(progress.isBehind) != true else { return }
            self.copyProgress = progress
        }
        let report = await MirrorRunner.run(plan, shouldPause: { apps.isRunning(any: waitsFor) }) { progress in
            Task { @MainActor in copied.send(progress) }
        }
        ProcessInfo.processInfo.endActivity(sleepless)
        if report.copied + report.replaced > 0 { onCopied?() }

        statuses[id, default: Status()].report = report
        record.copied = report.copied
        record.replaced = report.replaced
        record.bytesCopied = report.bytesCopied
        record.failures = report.failures.count
        // A drive that went mid-run fails every file left. That's the drive missing, as
        // it is when it's gone before a run starts, not the copy going wrong.
        let driveGone = [
            MirrorError.sourceUnavailable(mirror.source), .destinationUnavailable(mirror.destination),
        ].map(\.localizedDescription)
        if report.cancelled {
            finish(&record, .cancelled)
        } else if let first = report.failures.first, report.failures.allSatisfy({ driveGone.contains($0.message) }) {
            record.failures = 0
            finish(&record, .skipped, note: first.message)
            volumesChanged()
        } else if !report.failures.isEmpty {
            finish(&record, .failed, note: Self.failureNote(report.failures))
        } else if report.paused {
            let app = runningBlocker(of: mirror)
            if let app { block(id, by: app) }
            let why = app.map { "Stopped when \($0) opened" }
                ?? report.pausedFor.map { "Stopped: \($0) says it's in use" }
                ?? "Stopped when an app it waits for opened"
            finish(&record, .skipped, note: why)
        } else {
            if report.deferred > 0 {
                let waiting = "\(Self.count(report.deferred, "file")) still being written, copied next time"
                record.note = [record.note, waiting].compactMap(\.self).joined(separator: " · ")
                settleThenRun(mirror)
            }
            finish(&record, unreadOutcome)
        }
        return record
    }

    /// Runs the mirror again once the files it left because they were still being written
    /// have had time to settle, rather than hours later on the schedule.
    private func settleThenRun(_ mirror: Mirror) {
        let id = mirror.id
        Task {
            try? await Task.sleep(for: .seconds(MirrorRunner.settleTime + 30))
            enqueue(id, .run, reason: "files settled")
        }
    }

    /// Waits while anything is importing. False when cancelled meanwhile.
    private func waitForImports(_ mirror: Mirror) async -> Bool {
        guard isImporting() else { return true }
        Log.backup.notice("\(mirror.name, privacy: .public) waits for an import to finish")
        statuses[mirror.id, default: Status()].blockedReason = Self.waitingForImport
        defer {
            if statuses[mirror.id]?.blockedReason == Self.waitingForImport { statuses[mirror.id]?.blockedReason = nil }
        }
        while isImporting() {
            do { try await Task.sleep(for: Self.importPoll) } catch { return false }
        }
        return true
    }

    private static let waitingForImport = "Waiting for an import to finish"

    /// Marks the run as over, saves it and logs it.
    private func finish(_ record: inout MirrorRun, _ outcome: MirrorRun.Outcome, note: String? = nil) {
        record.outcome = outcome
        if let note { record.note = note }
        record.finishedAt = .now
        record = save(record)
        var message = "\(record.mirrorName): \(outcome.rawValue)"
        if let note = record.note { message += " — \(note)" }
        if record.copied + record.replaced + record.failures > 0 {
            message += """
                . Copied \(record.copied), replaced \(record.replaced), \
                \(record.bytesCopied.formatted(.byteCount(style: .file))), \(record.failures) failed
                """
        }
        if outcome == .failed {
            Log.backup.error("\(message, privacy: .public)")
        } else {
            Log.backup.notice("\(message, privacy: .public)")
        }
    }

    /// After each mirror: its history, and anything worth a notification.
    private func finished(_ job: Job, _ run: MirrorRun?) {
        waiters.removeValue(forKey: job.token)?.forEach { $0.resume(returning: run) }
        if let run {
            // Once per episode: a file that fails every time mustn't notify every six hours.
            var failed = failedNotified
            if run.outcome == .failed, !failed.contains(run.mirrorId) {
                failed.insert(run.mirrorId)
                notify(
                    "backup-failed-\(run.mirrorId)",
                    title: job.kind == .run ? "Couldn't back up \(run.mirrorName)" : "Couldn't check \(run.mirrorName)",
                    body: run.note ?? "Something went wrong. The Backup view has the details."
                )
            } else if run.outcome == .ok {
                failed.remove(run.mirrorId)
            }
            if failed != failedNotified { failedNotified = failed }
        }
        reloadHistory()
        noticeStaleness()
    }

    @discardableResult
    private func save(_ run: MirrorRun) -> MirrorRun {
        guard let store else { return run }
        do {
            return try store.save(run)
        } catch {
            Log.store.error("Couldn't record a mirror run: \(error.localizedDescription, privacy: .public)")
            return run
        }
    }

    /// Each mirror's latest run and last success, and the recent runs, from the store.
    private func reloadHistory() {
        var histories: [String: MirrorHistory] = [:]
        if let store {
            do {
                histories = try store.mirrorHistories()
                recentRuns = try store.mirrorRuns(limit: 50)
            } catch {
                Log.store.error("Couldn't read the backup history: \(error.localizedDescription, privacy: .public)")
            }
        }
        var statuses: [UUID: Status] = [:]
        for mirror in mirrors {
            var status = self.statuses[mirror.id] ?? Status()
            status.history = histories[mirror.id.uuidString] ?? MirrorHistory()
            statuses[mirror.id] = status
        }
        self.statuses = statuses
    }

    private static func failureNote(_ failures: [FileFailure]) -> String {
        guard let first = failures.first else { return "" }
        return "\(count(failures.count, "file")) couldn't be copied. \(first.fileName): \(first.message)"
    }

    private static func unreadableNote(_ folders: [String]) -> String {
        let names = folders.prefix(3).map { $0.isEmpty ? "/" : $0 }.joined(separator: ", ")
        return "Couldn't read \(count(folders.count, "folder")): \(names)\(folders.count > 3 ? ", …" : "")"
    }

    /// "1 file", "3 files".
    private static func count(_ number: Int, _ noun: String) -> String {
        number == 1 ? "1 \(noun)" : "\(number) \(noun)s"
    }

    // MARK: Apps that pause a mirror

    /// The name of an app the mirror waits for that's running now, e.g. "Adobe Lightroom
    /// Classic".
    private func runningBlocker(of mirror: Mirror) -> String? {
        var name: String?
        for bundleID in mirror.pausedWhileRunning {
            let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first { !$0.isTerminated }
            // Keeps what a run off the main actor asks in step with AppKit.
            apps.set(bundleID, isRunning: app != nil)
            if let app, name == nil { name = app.localizedName ?? bundleID }
        }
        return name
    }

    private func block(_ id: UUID, by app: String) {
        blockedByApp.insert(id)
        statuses[id, default: Status()].blockedReason = "\(app) is open"
    }

    private func unblock(_ id: UUID) {
        blockedByApp.remove(id)
        statuses[id]?.blockedReason = nil
    }

    private func watchApps() {
        let center = NSWorkspace.shared.notificationCenter
        let changes = [
            (NSWorkspace.didLaunchApplicationNotification, true),
            (NSWorkspace.didTerminateApplicationNotification, false),
        ]
        for (name, isRunning) in changes {
            let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self, apps] note in
                guard let bundleID = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
                else { return }
                apps.set(bundleID, isRunning: isRunning)
                // Posted on the main queue, as asked.
                MainActor.assumeIsolated { self?.appChanged(bundleID, isRunning: isRunning) }
            }
            appObservers.append(observer)
        }
    }

    /// A mirror that waited for an app runs as soon as it quits: for a Lightroom catalog,
    /// that's the moment it's complete.
    private func appChanged(_ bundleID: String, isRunning: Bool) {
        guard !isRunning else { return }
        for mirror in mirrors
        where mirror.isEnabled && blockedByApp.contains(mirror.id) && mirror.pausedWhileRunning.contains(bundleID) {
            guard runningBlocker(of: mirror) == nil else { continue }
            unblock(mirror.id)
            guard Self.mayCopy else { continue }
            enqueue(mirror.id, .run, reason: "\(bundleID) quit")
        }
    }

    // MARK: Triggers

    /// A volume came or went: a mirror whose drives are both there again may run.
    func volumesChanged() {
        let mirrors = mirrors
        guard !mirrors.isEmpty else { return }
        Task {
            let found = await Self.availability(of: mirrors)
            var cameOnline: [Mirror] = []
            for mirror in mirrors where self.mirrors.contains(where: { $0.id == mirror.id }) {
                guard let now = found[mirror.id] else { continue }
                let before = status(for: mirror)
                // Unknown isn't offline: the first look, at launch, runs nothing.
                let wasOffline = before.sourceOnline == false || before.destinationOnline == false
                setAvailability(now, for: mirror.id)
                if wasOffline, now.source, now.destination, mirror.isEnabled { cameOnline.append(mirror) }
            }
            guard !cameOnline.isEmpty, settings.backupOnMount, Self.mayCopy else { return }
            for mirror in cameOnline {
                Log.backup.notice("\(mirror.name, privacy: .public): both folders are there again")
                enqueue(mirror.id, .run, reason: "a drive connected")
            }
        }
    }

    /// An import finished: what it copied goes everywhere else too.
    func importFinished() {
        guard settings.backupAfterImport, Self.mayCopy else { return }
        afterImport?.cancel()
        afterImport = Task {
            // Another import still going will call this again when it's done; backups that
            // waited for their drive won't, so this waits for those.
            do {
                repeat { try await Task.sleep(for: Self.afterImportDelay) } while isImporting()
            } catch {
                return
            }
            afterImport = nil
            for mirror in mirrors where mirror.isEnabled {
                enqueue(mirror.id, .run, reason: "after an import", evenIfRunning: true)
            }
        }
    }

    /// Mirrors were added, removed or edited in Settings.
    func mirrorsChanged() {
        let before = Dictionary(knownMirrors.map { ($0.id, $0) }) { first, _ in first }
        knownMirrors = mirrors
        let ids = Set(mirrors.map(\.id))
        var changed: Set<UUID> = []
        for mirror in mirrors {
            // Anything that decides what's copied, or when: not its name, and not the switch,
            // which has its own handling below.
            guard var old = before[mirror.id] else { continue }
            old.name = mirror.name
            old.isEnabled = mirror.isEnabled
            guard old != mirror else { continue }
            // What was found for other folders says nothing about these.
            changed.insert(mirror.id)
            statuses[mirror.id] = Status(history: status(for: mirror).history)
            knownConflicts[mirror.id] = nil
        }
        if let running = current?.job.mirrorID, !ids.contains(running) || changed.contains(running) {
            current?.task.cancel()
        }
        // Switched off: nothing runs it, but what the user asked for themselves.
        let off = Set(mirrors.filter { !$0.isEnabled }.map(\.id))
        if let running = current?.job, off.contains(running.mirrorID), !running.isAsked {
            current?.task.cancel()
        }
        let gone = queue.filter { !ids.contains($0.mirrorID) || (off.contains($0.mirrorID) && !$0.isAsked) }
        queue.removeAll { !ids.contains($0.mirrorID) || (off.contains($0.mirrorID) && !$0.isAsked) }
        dropped(gone)
        blockedByApp.subtract(off)
        statuses = statuses.filter { ids.contains($0.key) }
        knownConflicts = knownConflicts.filter { ids.contains($0.key) }
        blockedByApp.formIntersection(ids)
        let removed = Set(before.keys).subtracting(ids).map(\.uuidString)
        if !removed.isEmpty {
            staleNotified.subtract(removed)
            failedNotified.subtract(removed)
        }
        reloadHistory()
        volumesChanged()
    }

    /// Every few minutes: runs each enabled mirror whose latest run started longer ago than
    /// the schedule's interval — and waits, looking again next time, while anything imports.
    private func tick() {
        reloadHistory()
        if isImporting() {
            Log.backup.debug("Schedule: waiting for the import to finish")
            return
        }
        if let interval = settings.backupSchedule.interval {
            let seconds = interval / .seconds(1)
            for mirror in mirrors where mirror.isEnabled {
                let lastStarted = status(for: mirror).history.latest?.startedAt
                guard lastStarted.map({ Date.now.timeIntervalSince($0) >= seconds }) ?? true else { continue }
                enqueue(mirror.id, .run, reason: "scheduled")
            }
        }
        noticeStaleness()
    }

    // MARK: Availability

    struct Availability: Sendable {
        var source: Bool
        var destination: Bool
    }

    /// Off the main actor: asking an asleep NAS whether a folder exists can take seconds.
    /// Each folder is asked once, since mirrors often share one. The same test the runner
    /// makes (`isAvailableFolder`), so a folder left at a drive's mount point is offline
    /// here too, not a run that fails once it starts.
    @concurrent
    nonisolated static func availability(of mirrors: [Mirror]) async -> [UUID: Availability] {
        var known: [String: Bool] = [:]
        func exists(_ url: URL) -> Bool {
            let path = url.path(percentEncoded: false)
            if let answer = known[path] { return answer }
            let answer = url.isAvailableFolder
            known[path] = answer
            return answer
        }
        var found: [UUID: Availability] = [:]
        for mirror in mirrors {
            found[mirror.id] = Availability(source: exists(mirror.sourceURL), destination: exists(mirror.destinationURL))
        }
        return found
    }

    private func setAvailability(_ availability: Availability, for id: UUID) {
        var status = statuses[id] ?? Status()
        guard status.sourceOnline != availability.source || status.destinationOnline != availability.destination else { return }
        status.sourceOnline = availability.source
        status.destinationOnline = availability.destination
        statuses[id] = status
    }

    // MARK: Notifications

    /// Asks to be allowed to post notifications — from the Backup view or Settings, never
    /// at launch: a login launch mustn't put a permission prompt on screen.
    func prepareNotifications() {
        guard settings.notifyBackupProblems, !askedForNotifications else { return }
        askedForNotifications = true
        Task {
            do {
                let allowed = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
                Log.backup.notice("Notifications \(allowed ? "allowed" : "not allowed", privacy: .public)")
            } catch {
                Log.backup.error("Couldn't ask to post notifications: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Posts one, replacing any earlier one with the same identifier.
    private func notify(_ identifier: String, title: String, body: String) {
        guard settings.notifyBackupProblems else { return }
        Log.backup.notice("Notifying: \(title, privacy: .public) — \(body, privacy: .public)")
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error {
                Log.backup.error("Couldn't post a notification: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Says so, once, when a compare finds files that differ from their backup and weren't
    /// known to before.
    private func noticeConflicts(in plan: MirrorPlan) {
        let id = plan.mirror.id
        let found = Set(plan.conflicts.map(\.source.relativePath))
        let new: Int
        if let known = knownConflicts[id] {
            new = found.subtracting(known).count
        } else {
            // Nothing compared since launch: the last recorded compare's count is all there is.
            let before = recentRuns.first { $0.mirrorId == id.uuidString && $0.sourceFiles > 0 }?.conflicts ?? 0
            new = found.count - before
        }
        knownConflicts[id] = found
        guard new > 0 else { return }
        notify(
            "backup-conflicts-\(id.uuidString)",
            title: "\(plan.mirror.name): \(Self.count(new, "file")) differ from the backup",
            body: "Neither copy was changed. The Backup view lists them."
        )
    }

    /// Mirrors notified as stale, until they succeed again. Kept in user defaults, so a
    /// stale mirror says so once, not at every launch.
    private var staleNotified: Set<String> {
        get { notified(Self.staleNotifiedKey) }
        set { setNotified(newValue, Self.staleNotifiedKey) }
    }

    /// Mirrors notified as failing, until they succeed again.
    private var failedNotified: Set<String> {
        get { notified(Self.failedNotifiedKey) }
        set { setNotified(newValue, Self.failedNotifiedKey) }
    }

    private static let staleNotifiedKey = "backupStaleNotified"
    private static let failedNotifiedKey = "backupFailedNotified"

    /// A development build keeps these to itself: it shares its user defaults with the
    /// installed app, and a test run's mirrors and history say nothing about the real ones.
    @ObservationIgnored private var notifiedInMemory: [String: Set<String>] = [:]

    private func notified(_ key: String) -> Set<String> {
        #if DEBUG
        notifiedInMemory[key] ?? []
        #else
        Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
        #endif
    }

    private func setNotified(_ value: Set<String>, _ key: String) {
        #if DEBUG
        notifiedInMemory[key] = value
        #else
        UserDefaults.standard.set(value.sorted(), forKey: key)
        #endif
    }

    /// Says so, once per episode, when a mirror that has succeeded before hasn't in
    /// `staleAfter`. One that's waiting its turn is left until its run has had its say, and
    /// one that has never succeeded shows in the Backup view instead: it may never have had
    /// its drives.
    private func noticeStaleness() {
        var notified = staleNotified
        let before = notified
        let busy = Set(queue.map(\.mirrorID) + [current?.job.mirrorID].compactMap(\.self))
        for mirror in mirrors {
            let key = mirror.id.uuidString
            let status = status(for: mirror)
            guard mirror.isEnabled, status.isStale, let lastSuccess = status.history.lastSuccess else {
                notified.remove(key)
                continue
            }
            guard !notified.contains(key), !busy.contains(mirror.id) else { continue }
            notified.insert(key)
            let days = Int(Date.now.timeIntervalSince(lastSuccess) / 86400)
            let latest = status.history.latest
            let why = latest.flatMap { $0.outcome == .skipped || $0.outcome == .failed ? $0.note : nil }
            notify(
                "backup-stale-\(key)",
                title: "\(mirror.name) hasn't been backed up in \(days) days",
                body: why ?? "Last backed up \(lastSuccess.formatted(date: .abbreviated, time: .shortened))."
            )
        }
        if notified != before { staleNotified = notified }
    }
}

/// Which apps are running, by bundle identifier, kept in step with the workspace's launch
/// and quit notifications — so a copy running off the main actor can ask before every file
/// without going through AppKit.
private final class RunningApps: Sendable {
    private let running: Mutex<Set<String>>

    init(_ running: [String]) {
        self.running = Mutex(Set(running))
    }

    func set(_ bundleID: String, isRunning: Bool) {
        running.withLock { running in
            if isRunning {
                running.insert(bundleID)
            } else {
                running.remove(bundleID)
            }
        }
    }

    func isRunning(any bundleIDs: [String]) -> Bool {
        running.withLock { running in bundleIDs.contains(where: running.contains) }
    }
}

/// Shows backup notifications even with the window in front, and opens the Backup view
/// when one is clicked: with no window open, the app would otherwise come forward showing
/// nothing.
private final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate, Sendable {
    private let open: @MainActor @Sendable () -> Void

    init(open: @escaping @MainActor @Sendable () -> Void) {
        self.open = open
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        await open()
    }
}
