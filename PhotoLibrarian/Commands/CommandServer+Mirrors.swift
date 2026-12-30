import Foundation
import PhotoLibrarianCore

/// Mirrors: the archive's backup.
extension CommandServer {
    var backupActivity: BackupActivityInfo {
        let backup = app.backup
        var activity = "idle"
        var mirrorID: UUID?
        var progress: JobProgress?
        switch backup.activity {
        case .idle:
            break
        case .checking(let id):
            activity = "checking"
            mirrorID = id
            progress = backup.checkProgress.map(Self.compareProgress)
        case .copying(let id):
            activity = "copying"
            mirrorID = id
            progress = backup.copyProgress.map { JobProgress($0) }
        }
        let names = Dictionary(backup.mirrors.map { ($0.id, $0.name) }) { first, _ in first }
        return BackupActivityInfo(
            activity: activity,
            mirror: mirrorID.flatMap { names[$0] },
            progress: progress,
            queued: backup.queue.compactMap { names[$0.mirrorID] },
            problems: backup.problemCount
        )
    }

    static func compareProgress(_ progress: MirrorProgress) -> JobProgress {
        JobProgress(
            stage: "comparing", done: progress.foldersDone, total: progress.folderCount, current: progress.currentFolder
        )
    }

    func mirrorInfo(_ mirror: Mirror) -> MirrorInfo {
        let backup = app.backup
        let status = backup.status(for: mirror)
        let state = switch backup.activity {
        case .checking(mirror.id): "checking"
        case .copying(mirror.id): "copying"
        default: backup.isQueued(mirror) ? "queued" : "idle"
        }
        return MirrorInfo(
            mirror,
            sourceOnline: status.sourceOnline,
            destinationOnline: status.destinationOnline,
            state: state,
            blockedReason: status.blockedReason,
            stale: status.isStale,
            lastSuccess: status.history.lastSuccess,
            latestRun: status.history.latest,
            lastCompare: status.plan.map { MirrorPlanInfo($0) }
        )
    }

    func mirrorsList() -> [MirrorInfo] {
        app.backup.mirrors.map(mirrorInfo)
    }

    func mirrorShow(_ ref: MirrorRef) throws -> MirrorInfo {
        mirrorInfo(try mirror(ref.mirror))
    }

    /// A mirror by id, the start of its id, or its name.
    func mirror(_ reference: String) throws -> Mirror {
        let mirrors = app.backup.mirrors
        let wanted = reference.lowercased()
        if let match = mirrors.first(where: { $0.id.uuidString.lowercased() == wanted || $0.name.lowercased() == wanted }) {
            return match
        }
        let prefixed = mirrors.filter { $0.id.uuidString.lowercased().hasPrefix(wanted) }
        if prefixed.count == 1, wanted.count >= 4 { return prefixed[0] }
        let names = mirrors.map(\.name).joined(separator: ", ")
        throw CommandError(.notFound, "No mirror “\(reference)”. The mirrors are: \(names.isEmpty ? "none" : names).")
    }

    // MARK: Changing the list

    func mirrorsAdd(_ params: MirrorAddParams) async throws -> [MirrorInfo] {
        try checkMayChange(ImportSettings.Key.mirrors, as: "mirrorsFile <json file>")
        if params.suggested {
            let present = settings.mirrors
            let new = settings.suggestedMirrors.filter { suggestion in
                !present.contains {
                    MirrorRoute.samePath($0.source, suggestion.source) && MirrorRoute.samePath($0.destination, suggestion.destination)
                }
            }
            guard !new.isEmpty else {
                throw CommandError(.invalidArgument, settings.suggestedMirrors.isEmpty
                    ? "There's nothing to suggest until the import folder and the backup folder are set."
                    : "The suggested mirror is on the list already.")
            }
            settings.mirrors.append(contentsOf: new)
            app.backup.mirrorsChanged()
            return new.map(mirrorInfo)
        }
        let spec = params.spec
        var mirror: Mirror
        switch spec.preset {
        case nil, "custom": mirror = Mirror(name: "", source: "", destination: "")
        case "photos": mirror = .photoArchive(source: "", destination: "")
        case "yearFolders": mirror = .yearFolders(source: "", destination: "")
        case "lightroomCatalog": mirror = .lightroomCatalog(source: "", destination: "")
        case let preset?:
            throw CommandError(.invalidArgument, "“\(preset)” isn't a preset: photos, yearFolders or lightroomCatalog.")
        }
        guard spec.source != nil, spec.destination != nil else {
            throw CommandError(.invalidArgument, "A mirror needs a source and a destination.")
        }
        try await apply(spec, to: &mirror)
        settings.mirrors.append(mirror)
        app.backup.mirrorsChanged()
        return [mirrorInfo(mirror)]
    }

    func mirrorsEdit(_ params: MirrorEditParams) async throws -> MirrorInfo {
        try checkMayChange(ImportSettings.Key.mirrors, as: "mirrorsFile <json file>")
        var mirror = try mirror(params.mirror)
        if params.spec.preset != nil {
            throw CommandError(.invalidArgument, "A preset is for a new mirror; change the fields themselves.")
        }
        try await apply(params.spec, to: &mirror)
        guard let index = settings.mirrors.firstIndex(where: { $0.id == mirror.id }) else {
            throw CommandError(.notFound, "The mirror went while it was being changed.")
        }
        settings.mirrors[index] = mirror
        app.backup.mirrorsChanged()
        return mirrorInfo(mirror)
    }

    func mirrorsRemove(_ ref: MirrorRef) throws -> MessageResult {
        try checkMayChange(ImportSettings.Key.mirrors, as: "mirrorsFile <json file>")
        let mirror = try mirror(ref.mirror)
        settings.mirrors.removeAll { $0.id == mirror.id }
        app.backup.mirrorsChanged()
        return MessageResult("Removed the mirror \(mirror.name). Nothing on either drive changed.")
    }

    /// Checks a mirror's folders the way Settings does: both there, on their own drives,
    /// and neither inside the other.
    private func apply(_ spec: MirrorSpec, to mirror: inout Mirror) async throws {
        if let source = spec.source { mirror.source = try await existingFolder(source, "source") }
        if let destination = spec.destination { mirror.destination = try await existingFolder(destination, "destination") }
        let source = MirrorRoute.folderPath(mirror.source)
        let destination = MirrorRoute.folderPath(mirror.destination)
        if source == destination || source.hasPrefix(destination + "/") || destination.hasPrefix(source + "/") {
            throw CommandError(.invalidArgument, "The source and the destination can't be the same folder, or one inside the other.")
        }
        if let name = spec.name { mirror.name = name.trimmingCharacters(in: .whitespaces) }
        if mirror.name.isEmpty { mirror.name = URL(filePath: mirror.source).lastPathComponent }
        if let include = spec.include { mirror.include = include }
        if let exclude = spec.exclude { mirror.exclude = exclude }
        if let add = spec.addExclude { mirror.exclude += add.filter { !mirror.exclude.contains($0) } }
        if let remove = spec.removeExclude { mirror.exclude.removeAll { remove.contains($0) } }
        if let changed = spec.changed {
            guard let value = Mirror.Changed(rawValue: changed) else {
                throw CommandError(.invalidArgument, "Changed files are keep or replaceWithNewer, not “\(changed)”.")
            }
            mirror.changed = value
        }
        if let apps = spec.pausedWhileRunning { mirror.pausedWhileRunning = apps }
        if let files = spec.waitWhilePresent { mirror.waitWhilePresent = files }
        if let enabled = spec.enabled { mirror.isEnabled = enabled }
    }

    private func existingFolder(_ path: String, _ what: String) async throws -> String {
        let url = try Self.absolute(path)
        guard await Self.isAvailableFolder(url) else {
            throw CommandError(.unavailable, "The \(what) \(url.path(percentEncoded: false)) isn't a folder that's there now. Nothing creates it.")
        }
        return url.path(percentEncoded: false)
    }

    // MARK: Running

    /// Runs, or compares, one mirror or every enabled one, one at a time like everything else.
    func mirrorsRun(_ params: MirrorsParams, check: Bool) throws -> JobWork<MirrorRunsResult> {
        let chosen = try params.mirror.map { [try mirror($0)] } ?? app.backup.mirrors.filter(\.isEnabled)
        guard !chosen.isEmpty else {
            throw CommandError(.notFound, app.backup.mirrors.isEmpty
                ? "There are no mirrors yet. `photolib mirrors add --suggested` adds the one the app suggests."
                : "Every mirror is switched off. Name one to run it anyway.")
        }
        let backup = app.backup
        let ids = chosen.map(\.id)
        let names = chosen.map(\.name).joined(separator: ", ")
        let title = "\(check ? "Checking" : "Backing up") \(names)"
        return JobWork(kind: check ? "mirrors.check" : "mirrors.run", title: title) { job in
            job.onCancel = { ids.forEach(backup.cancel) }
            let runs = await self.polling(job, { self.mirrorProgress(ids) }) {
                // Each queues as its task starts, in this order, and they run one at a time.
                let waits = ids.map { id in
                    Task { job.isCancelled ? nil : await backup.runAndWait(id, check: check) }
                }
                var runs: [MirrorRun] = []
                for wait in waits {
                    if let run = await wait.value { runs.append(run) }
                }
                return runs
            }
            var compares: [String: MirrorPlanInfo] = [:]
            for id in ids {
                if let plan = backup.statuses[id]?.plan {
                    compares[id.uuidString] = MirrorPlanInfo(plan)
                }
            }
            let order = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1.uuidString, $0) })
            return MirrorRunsResult(
                runs: runs.sorted { (order[$0.mirrorId] ?? 0) < (order[$1.mirrorId] ?? 0) },
                dryRun: !check && !BackupModel.mayCopy,
                compares: compares
            )
        }
    }

    /// What the mirror being worked on is doing, when it's one of `ids`.
    private func mirrorProgress(_ ids: [UUID]) -> JobProgress? {
        let backup = app.backup
        let name = { (id: UUID) in backup.mirrors.first { $0.id == id }?.name ?? "a mirror" }
        switch backup.activity {
        case .checking(let id) where ids.contains(id):
            var progress = backup.checkProgress.map(Self.compareProgress) ?? JobProgress(stage: "comparing")
            progress.message = "Comparing \(name(id))"
            return progress
        case .copying(let id) where ids.contains(id):
            return backup.copyProgress.map { JobProgress($0, message: "Copying \(name(id))") }
        default:
            if let blocked = ids.compactMap({ backup.statuses[$0]?.blockedReason }).first {
                return JobProgress(stage: "waiting", message: blocked)
            }
            return JobProgress(stage: "waiting", message: "Waiting its turn")
        }
    }

    func mirrorsCancel(_ params: MirrorsParams) throws -> MessageResult {
        if let reference = params.mirror {
            let mirror = try mirror(reference)
            app.backup.cancel(mirror.id)
            return MessageResult("Stopping \(mirror.name) after the file in flight. What's copied stays, verified.")
        }
        app.backup.cancel()
        return MessageResult("Stopping the backup after the file in flight. What's copied stays, verified.")
    }

    func mirrorsHistory(_ params: MirrorsParams) throws -> [MirrorRun] {
        let limit = params.limit ?? 20
        let id = try params.mirror.map { try mirror($0).id.uuidString }
        let runs = try store.mirrorRuns(limit: id == nil && limit > 0 ? limit : 1000)
        let matching = runs.filter { id == nil || $0.mirrorId == id }
        return limit > 0 ? Array(matching.prefix(limit)) : matching
    }
}
