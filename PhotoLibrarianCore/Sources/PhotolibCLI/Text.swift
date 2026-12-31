import Foundation
import PhotoLibrarianCore

/// Results as people read them. `--json` prints the results themselves.
enum Text {
    // MARK: Status and jobs

    static func status(_ status: StatusResult) -> String {
        var lines: [[String]] = []
        let app = status.app
        var build = "Photo Librarian \(app.version) (\(app.build)), pid \(app.pid)"
        if app.isDevelopmentBuild {
            build += " — development build"
            var dry: [String] = []
            if !app.writesToPhotos { dry.append("Photos edits are dry runs") }
            if !app.mirrorsCopy { dry.append("mirrors only compare") }
            if !dry.isEmpty { build += " (\(dry.joined(separator: ", ")))" }
        }
        lines.append(["App", build])
        lines.append(["Import folder", root(status.importFolder)])
        lines.append(["Backup folder", root(status.backupFolder)])
        lines.append(["Backups owed", status.pendingBackups == 0 ? "none" : Format.count(status.pendingBackups, "file")])
        if status.sources.isEmpty {
            lines.append(["Sources", "no cards in, no folders open"])
        } else {
            for (index, source) in status.sources.enumerated() {
                lines.append([index == 0 ? "Sources" : "", sourceLine(source)])
            }
        }
        var backup = status.backup.activity == "idle" ? "idle" : "\(status.backup.activity) \(status.backup.mirror ?? "")"
        if let progress = status.backup.progress { backup += " — " + ProgressPrinter.describe(progress) }
        if !status.backup.queued.isEmpty { backup += "; waiting: \(status.backup.queued.joined(separator: ", "))" }
        let problems = switch status.backup.problems {
        case 0: ""
        case 1: " · 1 mirror needs attention"
        case let count: " · \(count) mirrors need attention"
        }
        backup += problems
        lines.append(["Mirrors", backup])
        var photos = "import \(status.photos.importPhase)"
        if let progress = status.photos.progress, status.photos.importPhase == "importing" {
            photos += " — " + ProgressPrinter.describe(progress)
        }
        if status.photos.removalOpen { photos += " · removal sheet open" }
        lines.append(["iCloud Photos", photos])
        lines.append(["Jobs", status.jobs.isEmpty ? "none running" : status.jobs.map { "\($0.id) \($0.title)" }.joined(separator: "; ")])
        return Format.table(lines)
    }

    static func root(_ root: RootInfo?) -> String {
        guard let root else { return "not set" }
        if !root.enabled { return "\(root.path) (off)" }
        return "\(root.path) (\(root.drive), \(root.online ? "connected" : "not connected"))"
    }

    static func started(_ job: JobInfo) -> String {
        """
        Started \(job.id): \(job.title)
          photolib jobs show \(job.id) --wait   follows it
          photolib jobs cancel \(job.id)        stops it
        """
    }

    static func jobs(_ jobs: [JobInfo]) -> String {
        guard !jobs.isEmpty else { return "No jobs since Photo Librarian started." }
        return Format.table(jobs.map { job in
            var state = job.state.rawValue
            if job.state == .running, let progress = job.progress { state += ": " + ProgressPrinter.describe(progress) }
            if let error = job.error { state += ": " + error.message }
            return [job.id, Format.date(job.startedAt), job.title, state]
        })
    }

    static func job(_ job: JobInfo) -> String {
        var lines = ["\(job.id) \(job.state.rawValue): \(job.title)", "Started \(Format.date(job.startedAt))"]
        if let finished = job.finishedAt { lines.append("Ended \(Format.date(finished))") }
        if job.state == .running, let progress = job.progress { lines.append(ProgressPrinter.describe(progress)) }
        if let error = job.error { lines.append(error.message) }
        if let result = job.result {
            lines.append("")
            lines.append(Self.jobResult(kind: job.kind, result))
        }
        return lines.joined(separator: "\n")
    }

    /// A finished job's result, the way the command that started it prints it.
    static func jobResult(kind: String, _ result: JSONValue) -> String {
        func render<Value: Decodable>(_ type: Value.Type, _ text: (Value) -> String) -> String {
            (try? result.decode(as: type)).map(text) ?? GlobalOptions.prettyJSON(result)
        }
        return switch kind {
        case "import": render(ImportResult.self, importResult)
        case "photos.import": render(PhotosImportSummary.self, photosImport)
        case "photos.findExports": render(PhotosFindExportsResult.self, photosFindExports)
        case "photos.remove": render(RemovalResult.self, removal)
        case "mirrors.run", "mirrors.check": render(MirrorRunsResult.self, mirrorRuns)
        case "backups.resume": render(ImportReportInfo.self, backupReport)
        case "model.install": render(ModelInstallResult.self, modelInstalled)
        default: GlobalOptions.prettyJSON(result)
        }
    }

    // MARK: Sources

    static func sourceLine(_ source: SourceInfo) -> String {
        var line = "\(source.name) (\(source.kind), \(source.phase))"
        if let error = source.error { return line + ": " + error }
        line += ": \(Format.count(source.items, "shot")), \(Format.bytes(source.bytes)), \(source.notImported) not imported"
        if source.conflicts > 0 { line += ", \(Format.count(source.conflicts, "conflict"))" }
        if source.profile == "film" { line += " · film, \(Format.count(source.rolls?.count ?? 0, "roll"))" }
        if let progress = source.progress, source.phase == "importing" { line += " · " + ProgressPrinter.describe(progress) }
        if let safety = source.safety { line += " · " + safetyShort(safety) }
        return line + "\n  " + source.id
    }

    static func safetyShort(_ safety: SafetyInfo) -> String {
        switch safety.state {
        case "safeToFormat": "safe to format"
        case "waitingForBackup": "not safe to format: \(Format.count(safety.files, "file")) waiting for the backup"
        case "notImported": "not safe to format: \(Format.count(safety.files, "file")) not imported"
        default: "no backup set up"
        }
    }

    static func sources(_ sources: [SourceInfo]) -> String {
        guard !sources.isEmpty else {
            return "No cards in, and no folders open. `photolib plan <folder>` opens a folder."
        }
        return sources.map(sourceLine).joined(separator: "\n")
    }

    static func plan(_ plan: PlanResult) -> String {
        var out = [sourceLine(plan.source)]
        out.append("Import folder: \(plan.importFolder ?? "not set")")
        if let backup = plan.backupFolder { out.append("Backup folder: \(backup)") }
        if let rolls = plan.source.rolls, !rolls.isEmpty {
            out.append("")
            out.append(Format.table([["Delivered as", "Developed", "Frames", "Camera", "Film", "Push", "Shot", "Folder"]] + rolls.map { roll in
                [
                    roll.source, roll.developed + (roll.developedInFuture == true ? " (after today!)" : ""), String(roll.frames),
                    roll.camera ?? "—", roll.stock ?? "—", roll.push.map { $0 > 0 ? "+\($0)" : "\($0)" } ?? "—",
                    [roll.shotFrom, roll.shotTo].compactMap(\.self).joined(separator: "…").nilIfEmpty ?? "—",
                    roll.folder ?? "—",
                ]
            }))
        }
        guard plan.matched > 0 else {
            out.append("")
            out.append("Nothing matches.")
            return out.joined(separator: "\n")
        }
        out.append("")
        out.append(Format.table([["Folder", "Shots", "Size", "Status"]] + plan.folders.map { folder in
            [folder.folder, String(folder.items), Format.bytes(folder.bytes), statusCounts(folder.statuses)]
        }))
        if !plan.items.isEmpty {
            out.append("")
            out.append(plan.truncated ? "Shots (\(plan.items.count) of \(plan.matched); --limit 0 lists all):" : "Shots:")
            out.append(Format.table(plan.items.map { item in
                [item.status, item.captured, item.name, item.files.map { ($0.name as NSString).pathExtension.uppercased() }.joined(separator: "+"),
                 Format.bytes(item.bytes), item.folder]
            }, indent: "  "))
        }
        return out.joined(separator: "\n")
    }

    static func statusCounts(_ statuses: [String: Int]) -> String {
        let order = ["new", "partial", "imported", "archived", "conflict"]
        return order.compactMap { name in statuses[name].map { "\($0) \(name)" } }.joined(separator: ", ")
    }

    static func importResult(_ result: ImportResult) -> String {
        if result.items == 0 {
            var out = "Nothing to import from \(result.source): everything picked is imported already."
            if let safety = result.safety { out += "\n" + safety.message }
            return out
        }
        let what = "\(Format.count(result.items, "shot")) (\(Format.count(result.files, "file")), \(Format.bytes(result.bytes)))"
        if result.dryRun {
            var out = ["Would import \(what) from \(result.source) into \(result.folders.joined(separator: ", ")):"]
            out.append(Format.table((result.planned ?? []).map { item in
                [item.status, item.captured, item.name, item.files.map(\.name).joined(separator: " + "), item.folder]
            }, indent: "  "))
            return out.joined(separator: "\n")
        }
        guard let report = result.report else { return "Imported \(what) from \(result.source)." }
        var out = [report.cancelled ? "Cancelled importing from \(result.source)." : "Imported \(what) from \(result.source)."]
        out.append(reportLines(report))
        if let safety = result.safety { out.append(safety.message) }
        return out.joined(separator: "\n")
    }

    static func reportLines(_ report: ImportReportInfo) -> String {
        var lines = ["Copied \(report.copied) (\(Format.bytes(report.bytesCopied))), \(report.alreadyThere) already there and verified."]
        let backups = "Backed up \(report.backedUp), \(report.alreadyBackedUp) already there"
        lines.append(report.backupPending > 0 ? "\(backups); \(report.backupPending) waiting for the backup drive." : backups + ".")
        if let gone = goneLine(report) { lines.append(gone) }
        if !report.folders.isEmpty { lines.append("Into \(report.folders.joined(separator: ", "))") }
        if report.exports > 0 {
            lines.append("\(Format.count(report.exports, "export")) of photos in the archive linked to them, not copied.")
        }
        if !report.failures.isEmpty {
            lines.append("\(Format.count(report.failures.count, "file")) failed:")
            for failure in report.failures.prefix(20) { lines.append("  \(failure.file): \(failure.message)") }
            if report.failures.count > 20 { lines.append("  …and \(report.failures.count - 20) more (--json lists them all)") }
        }
        if let session = report.session { lines.append("Import \(session)") }
        return lines.joined(separator: "\n")
    }

    /// Backups that waited for a drive and found their file gone.
    static func goneLine(_ report: ImportReportInfo) -> String? {
        guard report.goneBeforeBackup > 0 else { return nil }
        return "\(Format.count(report.goneBeforeBackup, "file")) had gone from the import folder before the backup was made: owed no longer."
    }

    // MARK: History and backups

    static func history(_ sessions: [SessionInfo]) -> String {
        guard !sessions.isEmpty else { return "Nothing imported yet." }
        return Format.table([["Started", "Source", "Files", "Size", "Backups owed", "Id"]] + sessions.map { session in
            [
                Format.date(session.startedAt),
                session.source + (session.rolls.isEmpty ? "" : " (\(session.rolls.joined(separator: ", ")))"),
                String(session.files), Format.bytes(session.bytes),
                session.pendingBackups == 0 ? "—" : String(session.pendingBackups),
                String(session.id.prefix(8)),
            ]
        })
    }

    static func session(_ detail: SessionDetail) -> String {
        let session = detail.session
        var out = [
            "\(session.source), \(Format.date(session.startedAt)) — \(Format.count(session.files, "file")), \(Format.bytes(session.bytes))",
            "Import folder: \(session.importFolder)",
            "Backup folder: \(session.backupFolder ?? "none")",
            "Backups owed: \(session.pendingBackups)" + (session.goneBeforeBackup > 0 ? " (\(session.goneBeforeBackup) more had gone from the import folder before the backup was made)" : ""),
            "Id: \(session.id)",
        ]
        if !detail.rolls.isEmpty {
            out.append("Rolls:")
            for roll in detail.rolls {
                out.append("  \(roll.name), developed \(roll.developed)\(roll.stock.map { ", \($0)" } ?? "")\(roll.camera.map { ", \($0)" } ?? "") → \(roll.folder)")
            }
        }
        out.append("Folders:")
        out.append(contentsOf: detail.folders.map { "  " + $0 })
        out.append(detail.truncated ? "Files (first \(detail.files.count); --limit 0 lists all):" : "Files:")
        out.append(Format.table(detail.files.map { file in
            [file.name, Format.bytes(file.size), file.backupVerifiedAt == nil ? (file.backupPath == nil ? "no backup" : file.primaryMissingAt == nil ? "backup owed" : "gone before backup") : "backed up", file.primaryPath]
        }, indent: "  "))
        return out.joined(separator: "\n")
    }

    static func pending(_ result: PendingBackupsResult) -> String {
        guard result.count > 0 else { return "No backups owed." }
        var out = ["\(Format.count(result.count, "file")) waiting for the backup drive, which is \(result.backupFolderOnline ? "connected: they'll run shortly, or `photolib backups resume`" : "not connected")."]
        out.append(Format.table(result.files.map { [$0.name, Format.bytes($0.size), $0.backupPath ?? ""] }, indent: "  "))
        if result.truncated { out.append("  …--limit 0 lists all") }
        return out.joined(separator: "\n")
    }

    static func backupReport(_ report: ImportReportInfo) -> String {
        let gone = goneLine(report)
        if report.backedUp + report.alreadyBackedUp + report.failures.count == 0 { return gone ?? "No backups owed." }
        var out = ["Backed up \(report.backedUp), \(report.alreadyBackedUp) already there."]
        if let gone { out.append(gone) }
        if !report.failures.isEmpty {
            out.append("\(Format.count(report.failures.count, "file")) failed:")
            out.append(contentsOf: report.failures.prefix(20).map { "  \($0.file): \($0.message)" })
        }
        return out.joined(separator: "\n")
    }

    // MARK: Mirrors

    static func mirrors(_ mirrors: [MirrorInfo]) -> String {
        guard !mirrors.isEmpty else { return "No mirrors. `photolib mirrors add --suggested` adds the one the app suggests." }
        return mirrors.map(mirrorSummary).joined(separator: "\n\n")
    }

    static func mirrorSummary(_ mirror: MirrorInfo) -> String {
        var head = "\(mirror.name)\(mirror.enabled ? "" : " (off)") — \(mirror.state)"
        if let blocked = mirror.blockedReason { head += ": \(blocked)" }
        var lines = [head]
        let only = mirror.include.isEmpty ? "" : " (only \(mirror.include.joined(separator: ", ")))"
        lines.append("  \(mirror.source)\(only) → \(mirror.destination)")
        var health = "  Last success \(Format.ago(mirror.lastSuccess))"
        if mirror.stale { health += " — stale" }
        if let run = mirror.latestRun { health += "; latest \(run.outcome.rawValue) \(Format.ago(run.startedAt))\(run.note.map { ": \($0)" } ?? "")" }
        lines.append(health)
        if let compare = mirror.lastCompare {
            lines.append("  Compared \(Format.ago(compare.checkedAt)): \(compareLine(compare))")
        }
        lines.append("  Id \(mirror.id.prefix(8))")
        return lines.joined(separator: "\n")
    }

    static func compareLine(_ compare: MirrorPlanInfo) -> String {
        var parts = ["\(compare.inSync) of \(compare.sourceFiles) in sync"]
        if compare.missing > 0 { parts.append("\(compare.missing) missing (\(Format.bytes(compare.bytesToCopy)))") }
        if compare.changed > 0 { parts.append("\(compare.changed) newer at the source") }
        if compare.conflicts > 0 { parts.append("\(Format.count(compare.conflicts, "conflict"))") }
        if !compare.unreadable.isEmpty { parts.append("\(Format.count(compare.unreadable.count, "folder")) unreadable") }
        return parts.joined(separator: ", ")
    }

    static func mirror(_ mirror: MirrorInfo) -> String {
        var lines = [mirrorSummary(mirror)]
        lines.append("  Changed files: \(mirror.changed == "keep" ? "kept, never replaced" : "replaced with newer")")
        lines.append("  Leaves out: \(mirror.exclude.map { $0.replacingOccurrences(of: "\r", with: "\\r") }.joined(separator: ", "))")
        if !mirror.pausedWhileRunning.isEmpty { lines.append("  Waits while running: \(mirror.pausedWhileRunning.joined(separator: ", "))") }
        if !mirror.waitWhilePresent.isEmpty { lines.append("  Waits while present: \(mirror.waitWhilePresent.joined(separator: ", "))") }
        lines.append("  Source \(Format.onOff(mirror.sourceOnline)), destination \(Format.onOff(mirror.destinationOnline))")
        if let compare = mirror.lastCompare {
            if !compare.missingSample.isEmpty {
                lines.append("  Missing at the destination:")
                lines.append(contentsOf: compare.missingSample.map { "    " + $0 })
            }
            if !compare.conflictSample.isEmpty {
                lines.append("  Conflicts (different at the destination, left alone):")
                lines.append(contentsOf: compare.conflictSample.map { path in
                    let spelling = compare.otherSpellings?[path]
                    return "    " + path + (spelling.map { " — a different file whose name differs only in case: \($0)" } ?? "")
                })
            }
        }
        return lines.joined(separator: "\n")
    }

    static func mirrorRuns(_ result: MirrorRunsResult) -> String {
        guard !result.runs.isEmpty else { return "Nothing ran: cancelled while waiting." }
        var out = result.runs.map { run in
            var line = "\(run.mirrorName): \(run.outcome.rawValue)"
            if let note = run.note { line += " — \(note)" }
            if let compare = result.compares[run.mirrorId] { line += "\n  \(compareLine(compare))" }
            if run.copied + run.replaced + run.failures > 0 {
                line += "\n  Copied \(run.copied), replaced \(run.replaced), \(Format.bytes(run.bytesCopied)), \(run.failures) failed"
            }
            return line
        }
        if result.dryRun { out.append("A development build without -mirrorsFile: it compared, and copied nothing.") }
        return out.joined(separator: "\n")
    }

    static func runs(_ runs: [MirrorRun]) -> String {
        guard !runs.isEmpty else { return "No runs yet." }
        return Format.table(runs.map { run in
            var what = "\(run.inSync)/\(run.sourceFiles) in sync"
            if run.missing > 0 { what += ", \(run.missing) missing" }
            if run.conflicts > 0 { what += ", \(run.conflicts) conflicts" }
            if run.copied > 0 { what += ", copied \(run.copied) (\(Format.bytes(run.bytesCopied)))" }
            if run.failures > 0 { what += ", \(run.failures) failed" }
            return [Format.date(run.startedAt), run.mirrorName, run.outcome.rawValue, what + (run.note.map { " — \($0)" } ?? "")]
        })
    }

    // MARK: Locations and folders

    static func locations(_ locations: [LocationInfo]) -> String {
        guard !locations.isEmpty else { return "No locations: set an import folder, or `photolib locations add <folder>`." }
        return Format.table(locations.map { location in
            let role = switch location.role {
            case "importFolder": "import folder"
            case "backup": "backup"
            default: "added"
            }
            return [location.name, role, location.online ? "online" : "offline", location.path]
        })
    }

    static func folder(_ result: FolderListResult) -> String {
        guard result.online else { return "\(result.path) isn't there: is its drive connected?" }
        var out: [String] = []
        if !result.subfolders.isEmpty {
            out.append(contentsOf: result.subfolders.map { ($0 as NSString).lastPathComponent + "/" }.prefix(result.foldersRead > 1 ? 0 : .max))
        }
        var lastFolder = result.path
        for item in result.items {
            if item.folder != lastFolder {
                out.append("")
                out.append(item.folder + ":")
                lastFolder = item.folder
            }
            let files = item.files.map { ($0.name as NSString).pathExtension.uppercased() }.joined(separator: "+")
            let size = item.files.reduce(Int64(0)) { $0 + $1.size }
            let exports = Set(item.files.flatMap { $0.exports ?? [] }).count
            out.append("\(item.name)  \(files)  \(Format.bytes(size))" + (exports > 0 ? "  \(Format.count(exports, "export")) in iCloud Photos" : ""))
        }
        var summary = "\(Format.count(result.items.count, "shot"))"
        if result.foldersRead > 1 { summary += " in \(Format.count(result.foldersRead, "folder"))" }
        if result.otherFiles > 0 { summary += ", \(Format.count(result.otherFiles, "other file"))" }
        if result.truncated { summary += " — more beyond --limit" }
        if !result.unreadable.isEmpty { summary += "; couldn't read \(result.unreadable.joined(separator: ", "))" }
        out.append(summary)
        return out.joined(separator: "\n")
    }

    // MARK: Settings

    static func settings(_ settings: [SettingInfo]) -> String {
        Format.table(settings.map { setting in
            [setting.key, settingValue(setting.value), setting.writable ? "" : "(read-only)"]
        })
    }

    static func settingValue(_ value: JSONValue) -> String {
        switch value {
        case .array(let values): values.compactMap(\.stringValue).joined(separator: ", ").nilIfEmpty ?? "none"
        case .string(let string): string.isEmpty ? "\"\"" : string
        default: value.stringValue ?? "none"
        }
    }

    // MARK: iCloud Photos

    static func photosStatus(_ status: PhotosStatusResult) -> String {
        var lines = [["Access", status.access]]
        if let photos = status.photos, let videos = status.videos {
            lines.append(["Library", "\(Format.count(photos, "photo")), \(Format.count(videos, "video"))"])
        }
        lines.append(["In the archive", "\(status.archived), \(status.onBothDrives) on both drives"])
        var activity = "import \(status.activity.importPhase)"
        if let progress = status.activity.progress, status.activity.importPhase == "importing" {
            activity += " — " + ProgressPrinter.describe(progress)
        }
        if status.activity.removalOpen { activity += " · removal sheet open" }
        lines.append(["Activity", activity])
        return Format.table(lines)
    }

    static func photosList(_ result: PhotosListResult) -> String {
        guard !result.assets.isEmpty else { return result.total == 0 ? "Nothing matches." : "Nothing at that offset; \(result.total) match." }
        var out = Format.table(result.assets.map { asset in
            var kind = asset.media
            if !asset.subtypes.isEmpty { kind += " (\(asset.subtypes.joined(separator: ", ")))" }
            return [
                Format.date(asset.created), asset.filename ?? "—", kind,
                (asset.archive.export.map { "export of \($0.source)" + ($0.derivedFrom != nil ? ", edited again" : "") } ?? asset.archive.status)
                    + (asset.favorite ? " ♥" : ""), asset.id,
            ]
        })
        if result.total > result.assets.count { out += "\n\(result.assets.count) of \(result.total); --limit and --offset page through." }
        return out
    }

    static func photosDetails(_ details: [PhotosAssetDetail]) -> String {
        guard !details.isEmpty else { return "Nothing matches." }
        return details.map { detail in
            let asset = detail.asset
            var lines = ["\(asset.filename ?? asset.id) — \(asset.media), \(asset.width)×\(asset.height), \(Format.date(asset.created))"]
            lines.append("  Id: \(asset.id)")
            let info = detail.details
            if !info.caption.isEmpty { lines.append("  Caption: \(info.caption)") }
            if !info.keywords.isEmpty { lines.append("  Keywords: \(info.keywords.joined(separator: ", "))") }
            if info.rating > 0 { lines.append("  Rating: \(String(repeating: "★", count: info.rating))") }
            if info.favorite { lines.append("  Favourite") }
            if let location = info.location { lines.append("  Place: \(location.latitude),\(location.longitude)") }
            if !info.editable { lines.append("  Its details can't be changed") }
            lines.append("  Originals: " + detail.originals.map { "\($0.filename) (\($0.kind)\($0.size.map { ", " + Format.bytes($0) } ?? ""))" }.joined(separator: ", "))
            if detail.edited { lines.append("  Edited in Photos: the archive keeps the original, not the edit") }
            lines.append("  Archive: \(asset.archive.status)")
            if let export = asset.archive.export {
                lines.append("    An export of \(export.source)\(export.captured.map { ", taken \($0)" } ?? "")\(export.software.map { ", made with \($0)" } ?? "")")
                for path in export.paths { lines.append("      \(path)") }
                if let parent = export.derivedFrom { lines.append("    Edited again from export \(parent)") }
                for child in export.editedAgainAs { lines.append("    Edited again as export \(child)") }
            }
            for archived in detail.archived {
                let backup = archived.file.backupVerifiedAt != nil
                    ? archived.file.backupPath ?? ""
                    : archived.file.backupPath.map { "\($0) (owed)" } ?? "no backup"
                lines.append("    \(archived.kind): \(archived.file.primaryPath)")
                lines.append("      backup: \(backup)")
            }
            return lines.joined(separator: "\n")
        }.joined(separator: "\n\n")
    }

    static func photosEdit(_ result: PhotosEditResult) -> String {
        var out = result.dryRun
            ? "Dry run (a development build without -debugAllowPhotoEdits): \(Format.count(result.changed, "asset")) would change."
            : "Changed \(Format.count(result.changed, "asset"))."
        if !result.notEditable.isEmpty { out += " \(result.notEditable.count) can't be changed: \(result.notEditable.joined(separator: ", "))." }
        if let error = result.error { out += "\n\(error)" }
        out += "\n--json has every asset's details before and after: set the old values to put a change back."
        return out
    }

    static func photosImport(_ result: PhotosImportSummary) -> String {
        guard let report = result.report else {
            guard result.importable == 0 else { return "Nothing was imported." }
            if result.exports == 0 { return "Nothing to import: all \(result.matched) matched are in the archive already." }
            if result.exports == result.matched {
                return "Nothing to import: " + (result.matched == 1
                    ? "it's an export of a photo in the archive, linked to it."
                    : "all \(result.matched) are exports of photos in the archive, linked to them.")
            }
            return "Nothing to import: of \(result.matched) matched, \(result.exports) are exports of photos in the archive and the rest are in it already."
        }
        let headline = if report.cancelled {
            "Cancelled importing from iCloud Photos."
        } else if report.copied + report.alreadyThere == 0 && report.failures.isEmpty && report.exports > 0 {
            "Nothing copied from iCloud Photos (\(result.matched) matched): " + (report.exports == 1
                ? "it's an export of a photo in the archive."
                : "they're exports of photos in the archive.")
        } else {
            "Imported \(Format.count(result.importable, "asset")) from iCloud Photos (\(result.matched) matched)."
        }
        var out = [headline]
        out.append(reportLines(report))
        return out.joined(separator: "\n")
    }

    static func photosFindExports(_ result: PhotosFindExportsResult) -> String {
        guard result.checked + result.failures.count > 0 || result.cancelled else {
            return "Nothing to read: of \(result.matched) matched, none is a single photo that isn't imported or known."
        }
        var out = [result.cancelled
            ? "Stopped after reading \(result.checked)."
            : "Read \(Format.count(result.checked, "photo")) of \(result.matched) matched: \(Format.count(result.found.count, "export")) of archived photos found and linked."]
        for found in result.found.prefix(50) {
            out.append("  \(found.filename ?? found.id) → \(found.export.paths.first ?? found.export.source)")
        }
        if result.found.count > 50 { out.append("  …and \(result.found.count - 50) more (--json lists them all)") }
        if !result.unmatched.isEmpty {
            out.append("Exports of photos the archive doesn't have (they import like any photo): \(result.unmatched.count)")
            for unmatched in result.unmatched.prefix(20) {
                out.append("  \(unmatched.filename) → \(unmatched.source)\(unmatched.captured.map { ", taken \($0)" } ?? "")")
            }
        }
        if !result.failures.isEmpty {
            out.append("\(Format.count(result.failures.count, "photo")) couldn't be read:")
            for failure in result.failures.prefix(20) { out.append("  \(failure.file): \(failure.message)") }
        }
        return out.joined(separator: "\n")
    }

    static func removalReview(_ review: RemovalReviewInfo) -> String {
        var out = ["Safe to remove: \(review.safe.count)"]
        out.append(contentsOf: review.safe.prefix(50).map { "  \($0.name)  \($0.id)" })
        if !review.leftOut.isEmpty {
            out.append("Safe if you accept losing a part left out on purpose: \(review.leftOut.count)")
            out.append(contentsOf: review.leftOut.prefix(50).map { "  \($0.name): \(($0.parts ?? []).joined(separator: ", "))  \($0.id)" })
        }
        if !review.skipped.isEmpty {
            out.append("Staying: \(review.skipped.count)")
            out.append(contentsOf: review.skipped.prefix(50).map { "  \($0.name): \($0.reason ?? "")" })
        }
        if !review.edited.isEmpty { out.append("Edited in Photos (the edits aren't in the archive): \(review.edited.count)") }
        return out.joined(separator: "\n")
    }

    static func removal(_ result: RemovalResult) -> String {
        var out = [result.message ?? result.outcome]
        if result.outcome == "nothingSafe" { out.append(removalReview(result.review)) }
        return out.joined(separator: "\n")
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
