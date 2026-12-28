import Foundation

public struct ImportProgress: Sendable, Equatable {
    public enum Stage: String, Sendable {
        case copying
        case backingUp
    }

    public var stage: Stage
    public var filesDone: Int
    public var fileCount: Int
    public var bytesDone: Int64
    public var byteCount: Int64
    public var currentFile: String?

    public init(stage: Stage, filesDone: Int, fileCount: Int, bytesDone: Int64, byteCount: Int64, currentFile: String?) {
        self.stage = stage
        self.filesDone = filesDone
        self.fileCount = fileCount
        self.bytesDone = bytesDone
        self.byteCount = byteCount
        self.currentFile = currentFile
    }

    /// By bytes when their total is known — it isn't for everything in iCloud — and by
    /// files otherwise.
    public var fraction: Double {
        if byteCount > 0 { return min(1, Double(bytesDone) / Double(byteCount)) }
        return fileCount > 0 ? min(1, Double(filesDone) / Double(fileCount)) : 0
    }
}

public struct FileFailure: Sendable, Hashable, Identifiable {
    public let id: String
    public let fileName: String
    public let message: String

    init(url: URL, error: any Error) {
        id = url.path(percentEncoded: false)
        fileName = url.lastPathComponent
        message = error.localizedDescription
    }

    /// For something that isn't a file yet: an original in the Photos library.
    public init(id: String, fileName: String, error: any Error) {
        self.id = id
        self.fileName = fileName
        message = error.localizedDescription
    }
}

public struct ImportReport: Sendable {
    /// The import's record in the history, when there is a store.
    public var sessionID: String?
    /// New copies at the primary.
    public var copied = 0
    /// Already at the primary, verified identical.
    public var alreadyThere = 0
    public var backedUp = 0
    public var alreadyBackedUp = 0
    /// Backups waiting because the backup drive isn't connected.
    public var backupPending = 0
    /// Backups that waited and are owed no longer: the file had gone from the import folder.
    public var goneBeforeBackup = 0
    public var bytesCopied: Int64 = 0
    public var failures: [FileFailure] = []
    public var cancelled = false
    /// Primary folders that received files, for "Show in Finder".
    public var folders: [URL] = []
    /// From iCloud Photos: assets that are exports of photos in the archive — a Lightroom
    /// export sent to the phone — linked to their source instead of copied.
    public var exports = 0
    /// Card files now verified at the primary, and at the backup.
    public var verifiedAtPrimary: Set<URL> = []
    public var verifiedAtBackup: Set<URL> = []

    public init() {}
}

public enum ImportError: Error, LocalizedError {
    case destinationUnavailable(String)
    /// The drive, how much the import needs, and how much is free.
    case notEnoughSpace(String, needed: Int64, available: Int64)

    public var errorDescription: String? {
        switch self {
        case .destinationUnavailable(let drive):
            "\(drive) isn't connected."
        case .notEnoughSpace(let drive, let needed, let available):
            "\(drive) has \(available.formatted(.byteCount(style: .file))) free; this needs \(needed.formatted(.byteCount(style: .file)))."
        }
    }
}

/// Runs an import: card → primary, then primary → backup.
public struct Importer: Sendable {
    public let store: LibraryStore?
    public var copier = VerifiedCopier()
    /// Whether files this import newly places are put in line for Lightroom Classic's
    /// plug-in to add to its catalog (`LightroomHandoff`). One found already there isn't:
    /// it's not new.
    public var addToLightroom = false

    public init(store: LibraryStore?) {
        self.store = store
    }

    /// - Parameter rolls: for film, the rolls being imported. Each is remembered with the
    ///   details typed in and the folder it landed in.
    @concurrent
    public func run(
        _ items: [PlannedItem],
        primary: Destination,
        backup: Destination?,
        sourceName: String,
        origin: ImportOrigin? = nil,
        profile: ImportProfile = .camera,
        rolls: [FilmRoll] = [],
        progress: @escaping @Sendable (ImportProgress) -> Void
    ) async -> ImportReport {
        var report = ImportReport()
        let files = items.flatMap { item in item.files.map { (item: item.item, file: $0) } }
        guard primary.isAvailable else {
            let error = ImportError.destinationUnavailable(primary.driveName)
            report.failures = files.map { FileFailure(url: $0.file.source.url, error: error) }
            return report
        }

        let byteCount = files.reduce(Int64(0)) { $0 + $1.file.source.size }
        var session = ImportSession(
            id: UUID().uuidString,
            startedAt: .now,
            finishedAt: nil,
            sourceName: sourceName,
            profile: profile,
            primaryRoot: primary.root.path(percentEncoded: false),
            backupRoot: backup?.root.path(percentEncoded: false),
            fileCount: 0,
            byteCount: 0,
            origin: origin
        )
        save(session)
        report.sessionID = store == nil ? nil : session.id
        Log.importer.notice("""
            Import from \(sourceName, privacy: .public): \(files.count) files, \(byteCount) bytes \
            → \(primary.root.path(percentEncoded: false), privacy: .public)
            """)

        for folder in Set(files.map { $0.file.primary.deletingLastPathComponent() }) {
            VerifiedCopier.removeStalePartials(in: folder)
        }

        // Stage 1: card → primary, one file at a time. A card reads fastest sequentially.
        var placed: [(source: URL, folderPath: String, record: ImportedFile)] = []
        var bytesDone: Int64 = 0
        for (index, entry) in files.enumerated() {
            if Task.isCancelled {
                report.cancelled = true
                break
            }
            let file = entry.file
            let name = file.source.name
            let base = bytesDone
            let count = files.count
            let update: @Sendable (Int64) -> Void = { bytes in
                progress(ImportProgress(
                    stage: .copying, filesDone: index, fileCount: count,
                    bytesDone: base + bytes, byteCount: byteCount, currentFile: name
                ))
            }
            update(0)
            do {
                let result = try await copier.copy(file.source.url, to: [file.primary], progress: update)
                var isNew = false
                switch result.outcomes[file.primary] {
                case .copied?:
                    report.copied += 1
                    report.bytesCopied += result.size
                    isNew = true
                case .alreadyPresent?:
                    report.alreadyThere += 1
                case nil:
                    break
                }
                report.verifiedAtPrimary.insert(file.source.url)
                let record = insert(ImportedFile(
                    id: nil,
                    sessionId: session.id,
                    fileName: name,
                    size: result.size,
                    sha256: result.digest,
                    captureTime: entry.item.capture.description,
                    cameraModel: entry.item.metadata.cameraModel,
                    primaryPath: file.primary.path(percentEncoded: false),
                    primaryVerifiedAt: .now,
                    backupPath: file.backup?.path(percentEncoded: false),
                    backupVerifiedAt: nil,
                    lightroomQueuedAt: addToLightroom && isNew ? .now : nil
                ))
                placed.append((file.source.url, entry.item.folderPath, record))
            } catch is CancellationError {
                report.cancelled = true
                break
            } catch {
                Log.importer.error("""
                    \(name, privacy: .public) → \(file.primary.path(percentEncoded: false), privacy: .public): \
                    \(error.localizedDescription, privacy: .public)
                    """)
                report.failures.append(FileFailure(url: file.source.url, error: error))
            }
            bytesDone += file.source.size
        }

        for roll in rolls {
            let frames = placed.filter { $0.folderPath == roll.id }
            guard let landed = frames.first else { continue }
            let folder = URL(filePath: landed.record.primaryPath).deletingLastPathComponent()
            insert(FilmRollRecord(
                id: nil,
                sessionId: session.id,
                name: roll.name,
                developed: roll.details.developed.description,
                camera: roll.details.camera,
                stock: roll.details.stock,
                shotFrom: roll.details.shotFrom?.description,
                shotTo: roll.details.shotTo?.description,
                folder: folder.path(percentEncoded: false)
            ))
            // What's known about the roll from now on, wherever it's filed.
            if let relative = FilmFolders.relative(folder.folderKey, roots: [primary.root.folderKey]) {
                saveRoll(RollDetailsRecord(folder: relative, frames: frames.map(\.record.fileName), details: roll.details))
            }
        }

        // Stage 2: primary → backup. From the verified copy rather than the card: it is
        // faster, and it is the same path a backup that had to wait takes once the card is
        // long gone.
        if let backup, !report.cancelled {
            let owed = placed.filter { $0.record.backupPath != nil }
            if backup.isAvailable {
                let done = await backUp(owed.map(\.record), into: &report, progress: progress)
                for entry in owed where done.contains(entry.record.id ?? -1) {
                    report.verifiedAtBackup.insert(entry.source)
                }
            } else {
                report.backupPending = owed.count
                Log.importer.notice("\(backup.driveName, privacy: .public) isn't connected: \(owed.count) backups wait")
            }
        }

        session.finishedAt = .now
        session.fileCount = placed.count
        session.byteCount = placed.reduce(0) { $0 + $1.record.size }
        save(session)
        report.folders = Set(placed.map { URL(filePath: $0.record.primaryPath).deletingLastPathComponent() })
            .sorted { $0.path(percentEncoded: false) < $1.path(percentEncoded: false) }
        Log.importer.notice("""
            Import done: \(report.copied) copied, \(report.alreadyThere) already there, \
            \(report.backedUp + report.alreadyBackedUp) backed up, \(report.backupPending) waiting, \
            \(report.failures.count) failed\(report.cancelled ? ", stopped" : "")
            """)
        return report
    }

    /// Runs backups that had to wait because their drive wasn't connected.
    ///
    /// A backup is owed to the backup folder, not to the path it was planned for: a share can
    /// be mounted somewhere else since, and the folder can be changed. While the root an import
    /// recorded is there, its copies go where they were planned. When it isn't, they go to the
    /// same place under `backup`, the backup folder as it's set now, checked against the
    /// hash from the card like any other, and the history is told where they went.
    ///
    /// The copy is made from the import folder, so a backup waits for that drive too. A file
    /// that's no longer there, deleted or moved since, leaves nothing to copy: its backup is
    /// owed no longer, and the history says so (`LibraryStore.markGoneFromPrimary`).
    @concurrent
    public func resumePendingBackups(
        into backup: Destination? = nil,
        progress: @escaping @Sendable (ImportProgress) -> Void
    ) async -> ImportReport {
        var report = ImportReport()
        guard let store else { return report }
        let pending: [PendingBackup]
        do {
            pending = try store.pendingBackups()
        } catch {
            Log.store.error("Couldn't read pending backups: \(error.localizedDescription, privacy: .public)")
            return report
        }
        let waited = Self.sort(pending, backup: backup)
        report.backupPending = waited.waiting
        if !waited.gone.isEmpty {
            do {
                try store.markGoneFromPrimary(waited.gone)
                report.goneBeforeBackup = waited.gone.count
                Log.importer.notice("\(waited.gone.count) backups owed no longer: their files have gone from the import folder")
            } catch {
                Log.store.error("Couldn't record the files gone from the import folder: \(error.localizedDescription, privacy: .public)")
            }
        }
        guard !waited.ready.isEmpty else { return report }
        Log.importer.notice("Resuming \(waited.ready.count) backups, \(waited.moved) of them where the backup folder is now")
        _ = await backUp(waited.ready, into: &report, progress: progress)
        return report
    }

    /// What's to be done about the backups that waited.
    struct Waited {
        /// To copy now, each with the path its copy goes to.
        var ready: [ImportedFile] = []
        /// How many of those go to the backup folder as it's set now, not where they were planned.
        var moved = 0
        /// Gone from the import folder: nothing to copy.
        var gone: [Int64] = []
        /// Still waiting for a drive.
        var waiting = 0
    }

    /// Looks at the drives, and for each file that might have gone; copies nothing.
    static func sort(_ pending: [PendingBackup], backup: Destination?) -> Waited {
        var waited = Waited()
        var reachable: [String: Bool] = [:]
        func isThere(_ root: URL) -> Bool {
            let key = root.path(percentEncoded: false)
            let available = reachable[key] ?? Destination(root: root).isAvailable
            reachable[key] = available
            return available
        }
        for entry in pending {
            guard let root = entry.backupRoot else { continue }
            var file = entry.file
            var isMoved = false
            if !isThere(URL(filePath: root, directoryHint: .isDirectory)) {
                guard let backup, isThere(backup.root),
                      let path = file.backupPath, let there = Self.path(path, under: root, movedTo: backup.root)
                else {
                    waited.waiting += 1
                    continue
                }
                file.backupPath = there
                isMoved = true
            }
            // The copy comes from the import folder. Without its drive there's nothing to copy
            // from, and no telling whether the file is still there.
            let primary = URL(filePath: entry.primaryRoot, directoryHint: .isDirectory)
            guard isThere(primary) else {
                waited.waiting += 1
                continue
            }
            if let id = file.id, isGone(file.primaryPath, under: primary) {
                waited.gone.append(id)
                continue
            }
            waited.ready.append(file)
            if isMoved { waited.moved += 1 }
        }
        return waited
    }

    /// Whether a file an import placed is no longer there, as surely as can be told: its path
    /// is under the import folder, the file system says there's nothing by that name (not
    /// that it couldn't look), and the folder's drive is still there after the look. Every
    /// path on a drive that has just gone reads as missing too.
    static func isGone(_ path: String, under root: URL) -> Bool {
        let folder = root.path(percentEncoded: false)
        guard path.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/") else { return false }
        var info = stat()
        guard lstat(path, &info) != 0, errno == ENOENT else { return false }
        return Destination(root: root).isAvailable
    }

    /// Copies imported files from the primary to their backup path, each checked against
    /// the hash taken from the card. Returns the ids of the files now backed up.
    func backUp(
        _ files: [ImportedFile],
        into report: inout ImportReport,
        progress: @escaping @Sendable (ImportProgress) -> Void
    ) async -> Set<Int64> {
        var done = Set<Int64>()
        let byteCount = files.reduce(Int64(0)) { $0 + $1.size }
        var bytesDone: Int64 = 0
        var cleaned = Set<URL>()
        for (index, file) in files.enumerated() {
            if Task.isCancelled {
                report.cancelled = true
                break
            }
            guard let id = file.id, let backupPath = file.backupPath else { continue }
            let from = URL(filePath: file.primaryPath)
            let to = URL(filePath: backupPath)
            if cleaned.insert(to.deletingLastPathComponent()).inserted {
                VerifiedCopier.removeStalePartials(in: to.deletingLastPathComponent())
            }
            let name = file.fileName
            let base = bytesDone
            let count = files.count
            let update: @Sendable (Int64) -> Void = { bytes in
                progress(ImportProgress(
                    stage: .backingUp, filesDone: index, fileCount: count,
                    bytesDone: base + bytes, byteCount: byteCount, currentFile: name
                ))
            }
            update(0)
            do {
                let result = try await copier.copy(from, to: [to], expecting: file.sha256, progress: update)
                switch result.outcomes[to] {
                case .copied?: report.backedUp += 1
                case .alreadyPresent?: report.alreadyBackedUp += 1
                case nil: break
                }
                do { try store?.markBackedUp(id, path: backupPath) } catch {
                    Log.store.error("Couldn't record backup of \(name, privacy: .public): \(error.localizedDescription, privacy: .public)")
                }
                done.insert(id)
            } catch is CancellationError {
                report.cancelled = true
                break
            } catch {
                Log.importer.error("""
                    Backup \(name, privacy: .public) → \(backupPath, privacy: .public): \
                    \(error.localizedDescription, privacy: .public)
                    """)
                report.failures.append(FileFailure(url: from, error: error))
            }
            bytesDone += file.size
        }
        return done
    }

    /// Where a file planned for `path` under `root` goes under another root: the same place
    /// beneath it. Nil for a path that isn't under `root`.
    static func path(_ path: String, under root: String, movedTo other: URL) -> String? {
        let root = root.hasSuffix("/") ? root : root + "/"
        guard path.hasPrefix(root) else { return nil }
        let relative = path.dropFirst(root.count)
        guard !relative.isEmpty, !relative.split(separator: "/").contains(where: { $0 == ".." }) else { return nil }
        return other.appending(path: String(relative), directoryHint: .notDirectory).path(percentEncoded: false)
    }

    func save(_ session: ImportSession) {
        do { try store?.save(session) } catch {
            Log.store.error("Couldn't save import session: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func saveRoll(_ roll: RollDetailsRecord) {
        do { try store?.saveRoll(roll, keepingKnown: true) } catch {
            Log.store.error("Couldn't keep roll \(roll.folder, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    private func insert(_ roll: FilmRollRecord) {
        do { try store?.insert(roll) } catch {
            Log.store.error("Couldn't record roll \(roll.name, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    private func insert(_ file: ImportedFile) -> ImportedFile {
        guard let store else { return file }
        do { return try store.insert(file) } catch {
            Log.store.error("Couldn't record \(file.fileName, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return file
        }
    }
}

/// Whether a card can be formatted without losing anything.
public enum CardSafety: Sendable, Equatable {
    /// Everything on the card is at the backup, and at the primary unless its year was
    /// already retired to the archive.
    case safeToFormat
    /// Some files are on one disk so far.
    case waitingForBackup(Int)
    /// Some files are on neither disk — skipped, or failed.
    case notImported(Int)
    /// No backup is set up, so the card is the only second copy.
    case noBackup

    /// Files found at a destination by name and size count as present. Everything copied
    /// this session was verified by hash.
    public static func evaluate(_ items: [PlannedItem], report: ImportReport?, backupConfigured: Bool) -> CardSafety {
        var notImported = 0
        var waiting = 0
        for item in items {
            let archived = item.status == .archived
            for file in item.files {
                let atPrimary = file.primaryExisting == .sameSize
                    || report?.verifiedAtPrimary.contains(file.source.url) == true
                let atBackup = file.backupExisting == .sameSize
                    || report?.verifiedAtBackup.contains(file.source.url) == true
                if atBackup && (atPrimary || archived) { continue }
                if atPrimary || atBackup { waiting += 1 } else { notImported += 1 }
            }
        }
        if notImported > 0 { return .notImported(notImported) }
        if !backupConfigured { return .noBackup }
        if waiting > 0 { return .waitingForBackup(waiting) }
        return .safeToFormat
    }
}
