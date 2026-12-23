import PhotoLibrarianCore
import SwiftUI

/// The archive's backup: each mirror, how it stands, and its history.
struct BackupView: View {
    let model: BackupModel
    @Environment(AppModel.self) private var app
    @Environment(\.openSettings) private var openSettings
    @AppStorage(SettingsTab.storageKey) private var settingsTab = SettingsTab.general

    var body: some View {
        Group {
            if model.mirrors.isEmpty {
                empty
            } else {
                // Once a minute, so "3 hours ago" stays true while the view is open.
                TimelineView(.everyMinute) { context in
                    Form {
                        Section {
                            BackupSummary(model: model, now: context.date)
                        }
                        ForEach(model.mirrors) { mirror in
                            MirrorSection(model: model, mirror: mirror, now: context.date)
                        }
                        BackupHistorySection(runs: model.recentRuns)
                    }
                    .formStyle(.grouped)
                }
            }
        }
        .navigationTitle("Backup")
        .toolbar { toolbar }
        .task { model.prepareNotifications() }
    }

    private var canRunAll: Bool { !model.isBusy && model.mirrors.contains(where: \.isEnabled) }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if !model.mirrors.isEmpty {
            ToolbarItem {
                Button {
                    model.checkAll()
                } label: {
                    Label("Check All", systemImage: "magnifyingglass")
                }
                .disabled(!canRunAll)
                .help("Compare every mirror's folders, copying nothing")
            }
            ToolbarItem {
                Button {
                    model.runAll(reason: "toolbar")
                } label: {
                    Label("Back Up All", systemImage: "externaldrive.badge.timemachine")
                }
                .disabled(!canRunAll)
                .help("Copy what's missing into every mirror's destination, and verify every copy")
            }
            ToolbarItem {
                Button {
                    openBackupSettings()
                } label: {
                    Label("Edit Mirrors…", systemImage: "slider.horizontal.3")
                }
                .help("Choose which folders are backed up, and when")
            }
        }
    }

    private var empty: some View {
        let suggested = app.settings.suggestedMirrors
        return ContentUnavailableView {
            Label("No Backups Set Up", systemImage: "externaldrive.badge.timemachine")
        } description: {
            Text("A mirror keeps one folder copied into another, like the import folder onto a backup drive. It copies what's missing and verifies every copy. Nothing is ever deleted.")
            if let missing = missingFolders {
                Text(missing)
            }
        } actions: {
            if suggested.isEmpty {
                Button(app.settings.backupRootPath.isEmpty ? "Set Backup Folder…" : "Set Import Folder…") {
                    openSettings(at: .general)
                }
                .buttonStyle(.borderedProminent)
                Button("Add a Mirror Yourself…") { openBackupSettings() }
            } else {
                Button("Use Suggested Mirrors") {
                    app.settings.mirrors = suggested
                    app.backup.mirrorsChanged()
                }
                .buttonStyle(.borderedProminent)
                .help(suggested.map { "\($0.name): \(MirrorRoute.text($0))" }.joined(separator: "\n"))
                Button("Open Settings…") { openBackupSettings() }
            }
        }
    }

    /// Which folder has to be set before there's anything to suggest, and where that's done.
    /// Nil when both are.
    private var missingFolders: String? {
        let settings = app.settings
        // The folder's field is greyed out while the second copy is off.
        let turnOn = settings.backupEnabled ? "" : "turn on “Keep a second copy” and "
        switch (settings.primaryRootPath.isEmpty, settings.backupRootPath.isEmpty) {
        case (false, false):
            return nil
        case (false, true):
            return "No backup folder is set. In Settings › General, under Back Up Imports To, \(turnOn)choose one, and mirrors into it are suggested here."
        case (true, false):
            return "No import folder is set. Choose one in Settings › General, under Import To, and mirrors from it are suggested here."
        case (true, true):
            return "No backup folder is set, and no import folder. In Settings › General, choose one under Import To, then \(turnOn)choose one under Back Up Imports To, and mirrors are suggested here."
        }
    }

    /// Settings, at its Backup tab.
    private func openBackupSettings() { openSettings(at: .backup) }

    private func openSettings(at tab: SettingsTab) {
        settingsTab = tab
        openSettings()
    }
}

/// The line at the top: all's well, or how many mirrors need looking at.
struct BackupSummary: View {
    let model: BackupModel
    let now: Date

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 28))
                .foregroundStyle(tint)
                .frame(width: 36)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                headline
                    .font(.headline)
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    private var enabled: [Mirror] { model.mirrors.filter(\.isEnabled) }

    private var symbol: String {
        if enabled.isEmpty { return "pause.circle.fill" }
        if model.problemCount > 0 { return "exclamationmark.triangle.fill" }
        return "checkmark.circle.fill"
    }

    private var tint: Color {
        if enabled.isEmpty { return .secondary }
        return model.problemCount > 0 ? .orange : .green
    }

    private var headline: Text {
        if enabled.isEmpty { return Text("Backups are off") }
        if model.problemCount > 0 { return Text(BackupWording.attention(model.problemCount)) }
        return Text("Everything's backed up")
    }

    private var detail: String {
        if let activity = BackupWording.activity(model) { return activity }
        if enabled.isEmpty { return "Every mirror is turned off. Turn one on in Settings." }
        if model.problemCount > 0 { return "Each one below says what's wrong." }
        guard let oldest = BackupWording.oldestSuccess(model) else { return "Nothing has been backed up yet." }
        let ago = BackupWording.ago(oldest, now: now)
        return enabled.count == 1 ? "Backed up \(ago)." : "The oldest backup is from \(ago)."
    }
}

/// One mirror: where it copies, how it stands, what it found, and what it's doing.
struct MirrorSection: View {
    let model: BackupModel
    let mirror: Mirror
    let now: Date

    var body: some View {
        let status = model.status(for: mirror)
        Section {
            header(status)
            LabeledContent("Last backup") {
                lastBackup(status)
            }
            if let run = status.history.latest {
                LabeledContent("Last run") {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(BackupWording.line(for: run, now: now))
                            .monospacedDigit()
                        if let note = run.note {
                            Text(note)
                                .font(.caption)
                                .foregroundStyle(run.outcome == .failed ? Color.orange : Color.secondary)
                                .multilineTextAlignment(.trailing)
                        }
                    }
                }
            }
            if let reason = status.blockedReason {
                LabeledContent("Paused") {
                    Label(reason, systemImage: "pause.circle")
                }
            }
            if isActive {
                MirrorProgressRow(model: model, mirror: mirror)
            } else if let plan = status.plan {
                MirrorPlanNumbers(plan: plan, run: run(using: plan, status), now: now)
            }
            details(status)
        }
    }

    private var isActive: Bool {
        model.activity == .checking(mirror.id) || model.activity == .copying(mirror.id)
    }

    private func header(_ status: BackupModel.Status) -> some View {
        let look = state(status)
        return HStack(spacing: 12) {
            Image(systemName: look.symbol)
                .font(.title2)
                .foregroundStyle(look.tint)
                .frame(width: 28)
                .accessibilityLabel(look.label)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(mirror.name)
                        .font(.headline)
                    if !mirror.isEnabled {
                        Text("Off")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(.quaternary, in: Capsule())
                    }
                }
                MirrorEndLine(role: "From", path: mirror.source, isOnline: status.sourceOnline)
                MirrorEndLine(role: "To", path: mirror.destination, isOnline: status.destinationOnline)
            }
            Spacer(minLength: 16)
            Button("Check") { model.check(mirror.id) }
                .disabled(model.isBusy || !mirror.isEnabled)
                .help(mirror.isEnabled ? "Compare the two folders, copying nothing" : "It's off. Turn it on in Settings to run it.")
            Button("Back Up Now") { model.run(mirror.id) }
                .disabled(model.isBusy || !mirror.isEnabled)
                .help(mirror.isEnabled
                    ? "Copy what's missing into \(URL(filePath: mirror.destination).driveName), and verify every copy"
                    : "It's off. Turn it on in Settings to run it.")
        }
        .padding(.vertical, 4)
    }

    private func state(_ status: BackupModel.Status) -> (symbol: String, tint: Color, label: String) {
        if isActive { return ("arrow.triangle.2.circlepath.circle.fill", .accentColor, "Running") }
        if !mirror.isEnabled { return ("minus.circle.fill", .secondary, "Off") }
        if needsAttention(status) { return ("exclamationmark.triangle.fill", .orange, "Needs attention") }
        if status.blockedReason != nil { return ("pause.circle.fill", .secondary, "Paused") }
        return ("checkmark.circle.fill", .green, "Backed up")
    }

    /// Overdue, failed last time, or with something it left alone.
    private func needsAttention(_ status: BackupModel.Status) -> Bool {
        if status.isStale || status.history.latest?.outcome == .failed { return true }
        if let plan = status.plan, !plan.conflicts.isEmpty || !plan.unreadable.isEmpty { return true }
        return status.report?.failures.isEmpty == false
    }

    @ViewBuilder private func lastBackup(_ status: BackupModel.Status) -> some View {
        let overdue = mirror.isEnabled && status.isStale
        if let date = status.history.lastSuccess {
            if overdue {
                Label("Overdue — \(BackupWording.ago(date, now: now))", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            } else {
                Text(BackupWording.ago(date, now: now))
            }
        } else if overdue {
            Label("Never", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        } else {
            Text("Never")
        }
    }

    /// The run that copied from this compare, if one did: what it copied isn't left to copy.
    private func run(using plan: MirrorPlan, _ status: BackupModel.Status) -> MirrorRun? {
        guard let run = status.history.latest,
              run.outcome != .checked, run.outcome != .skipped,
              run.startedAt <= plan.checkedAt
        else { return nil }
        return run
    }

    @ViewBuilder private func details(_ status: BackupModel.Status) -> some View {
        if let plan = status.plan {
            if !plan.conflicts.isEmpty {
                DisclosureGroup {
                    MirrorDifferenceList(differences: plan.conflicts, mirror: mirror)
                } label: {
                    Text("^[\(plan.conflicts.count) conflict](inflect: true): different at the destination, left alone")
                        .foregroundStyle(.orange)
                }
            }
            if plan.mirror.changed == .keep, !plan.changed.isEmpty {
                DisclosureGroup {
                    MirrorDifferenceList(differences: plan.changed, mirror: mirror)
                } label: {
                    Text("^[\(plan.changed.count) file](inflect: true) newer at the source, not replaced")
                }
            }
            if !plan.unreadable.isEmpty {
                DisclosureGroup {
                    ForEach(Array(plan.unreadable.prefix(MirrorDifferenceList.limit)), id: \.self) { folder in
                        Label(folder, systemImage: "folder.badge.questionmark")
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                    }
                    if plan.unreadable.count > MirrorDifferenceList.limit {
                        Text("And \(plan.unreadable.count - MirrorDifferenceList.limit) more")
                            .foregroundStyle(.secondary)
                    }
                } label: {
                    Text("^[\(plan.unreadable.count) folder](inflect: true) couldn't be read")
                        .foregroundStyle(.orange)
                }
            }
        }
        if let failures = status.report?.failures, !failures.isEmpty {
            MirrorFailuresButton(failures: failures)
        }
    }
}

/// `From  ● Extreme SSD  pictures`: one end of a mirror, and whether its drive is there.
struct MirrorEndLine: View {
    let role: String
    let path: String
    /// Nil until it's been looked at.
    let isOnline: Bool?

    var body: some View {
        let url = URL(filePath: path, directoryHint: .isDirectory)
        let isThisMac = url.driveName == "This Mac"
        HStack(spacing: 8) {
            Text(role)
                .foregroundStyle(.secondary)
                .frame(width: 36, alignment: .leading)
            if path.isEmpty {
                Text("Not set")
                    .foregroundStyle(.secondary)
            } else {
                Image(systemName: symbol(isThisMac: isThisMac))
                    .foregroundStyle(tint)
                    .accessibilityLabel(isOnline == false ? "Not connected" : "Connected")
                    .accessibilityHidden(isOnline == nil)
                Text(url.driveName)
                    .fontWeight(.medium)
                Text(place(url))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if isOnline == false {
                    Text(isThisMac ? "isn't there" : "isn't connected")
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                }
            }
        }
        .font(.callout)
        .help(path)
    }

    private func symbol(isThisMac: Bool) -> String {
        if isOnline == false { return "externaldrive.badge.xmark" }
        let base = isThisMac ? "internaldrive" : "externaldrive"
        return isOnline == true ? "\(base).fill" : base
    }

    private var tint: Color {
        switch isOnline {
        case true?: .green
        case false?: .orange
        case nil: .secondary
        }
    }

    /// Where on the drive: `pictures` for `/Volumes/Extreme SSD/pictures`, `~/Pictures` on
    /// this Mac.
    private func place(_ url: URL) -> String {
        let components = url.pathComponents
        if components.count > 2, components[1] == "Volumes" {
            return components.dropFirst(3).joined(separator: "/")
        }
        return (path as NSString).abbreviatingWithTildeInPath
    }
}

/// What the latest compare found, as a row of numbers.
struct MirrorPlanNumbers: View {
    let plan: MirrorPlan
    /// The run that copied from this compare, if one did.
    let run: MirrorRun?
    let now: Date

    var body: some View {
        let copied = min(run?.copied ?? 0, plan.missing.count)
        let replaced = min(run?.replaced ?? 0, plan.changed.count)
        let bytesLeft = max(0, plan.bytesToCopy - (run?.bytesCopied ?? 0))
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 28) {
                MirrorStat(value: plan.inSync + copied + replaced, label: "in sync")
                MirrorStat(
                    value: plan.missing.count - copied,
                    label: "to copy",
                    detail: bytesLeft > 0 ? bytesLeft.formatted(.byteCount(style: .file)) : nil
                )
                if plan.mirror.changed == .replaceWithNewer {
                    MirrorStat(value: plan.changed.count - replaced, label: "to replace")
                } else {
                    MirrorStat(value: plan.changed.count, label: "changed")
                }
                MirrorStat(
                    value: plan.conflicts.count,
                    label: "in conflict",
                    tint: plan.conflicts.isEmpty ? nil : .orange
                )
                if !plan.unreadable.isEmpty {
                    MirrorStat(
                        value: plan.unreadable.count,
                        label: plan.unreadable.count == 1 ? "folder unreadable" : "folders unreadable",
                        tint: .orange
                    )
                }
                Spacer(minLength: 0)
            }
            Text(caption)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }

    private var caption: String {
        let files = BackupWording.inflect("^[\(plan.sourceFileCount) file](inflect: true)")
        let bytes = plan.sourceBytes.formatted(.byteCount(style: .file))
        return "Checked \(BackupWording.ago(plan.checkedAt, now: now)) · \(files), \(bytes) at the source"
    }
}

private struct MirrorStat: View {
    let value: Int
    let label: String
    var detail: String?
    var tint: Color?

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value, format: .number)
                .font(.title3.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(tint ?? .primary)
            Text(detail.map { "\(label) · \($0)" } ?? label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A mirror's compare or copy as it goes, and the way to stop it.
struct MirrorProgressRow: View {
    let model: BackupModel
    let mirror: Mirror

    var body: some View {
        HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.callout.weight(.medium))
                if let value = fraction {
                    ProgressView(value: value)
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                }
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Button("Stop", role: .cancel) { model.cancel() }
                .help("Stop after the file being copied. Everything copied so far stays, verified.")
        }
        .padding(.vertical, 4)
    }

    private var isCopying: Bool { model.activity == .copying(mirror.id) }

    private var title: String {
        let source = URL(filePath: mirror.source).driveName
        let destination = URL(filePath: mirror.destination).driveName
        return isCopying ? "Copying to \(destination) and verifying…" : "Comparing \(source) with \(destination)…"
    }

    private var fraction: Double? {
        if isCopying { return model.copyProgress?.fraction ?? 0 }
        guard let progress = model.checkProgress, progress.folderCount > 0 else { return nil }
        return progress.fraction
    }

    private var detail: String {
        if isCopying {
            guard let progress = model.copyProgress else { return " " }
            var parts = ["File \(min(progress.filesDone + 1, progress.fileCount)) of \(progress.fileCount)"]
            if progress.byteCount > 0 {
                parts.append("\(progress.bytesDone.formatted(.byteCount(style: .file))) of \(progress.byteCount.formatted(.byteCount(style: .file)))")
            }
            if let name = progress.currentFile { parts.append(name) }
            return parts.joined(separator: " · ")
        }
        guard let progress = model.checkProgress, progress.folderCount > 0 else { return "Listing folders…" }
        var parts = ["Folder \(min(progress.foldersDone + 1, progress.folderCount)) of \(progress.folderCount)"]
        if let folder = progress.currentFolder { parts.append(folder) }
        return parts.joined(separator: " · ")
    }
}

/// Files at both ends that aren't the same: where, and each copy's size and date.
struct MirrorDifferenceList: View {
    /// More than this is a list nobody reads; the count says how many there are.
    static let limit = 100

    let differences: [MirrorDifference]
    let mirror: Mirror

    var body: some View {
        ForEach(Array(differences.prefix(Self.limit)), id: \.self) { difference in
            VStack(alignment: .leading, spacing: 2) {
                Text(difference.source.relativePath)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Text("From \(describe(difference.source.size, difference.source.modified)) · To \(describe(difference.destinationSize, difference.destinationModified))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                if let explanation = difference.explanation {
                    Text(explanation)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .contextMenu {
                Button("Show Both in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([
                        mirror.sourceURL.appending(path: difference.source.relativePath),
                        mirror.destinationURL.appending(path: difference.source.relativePath),
                    ])
                }
            }
        }
        if differences.count > Self.limit {
            Text("And \(differences.count - Self.limit) more")
                .foregroundStyle(.secondary)
        }
    }

    private func describe(_ size: Int64, _ modified: Date) -> String {
        "\(size.formatted(.byteCount(style: .file))), \(modified.formatted(date: .abbreviated, time: .shortened))"
    }
}

private struct MirrorFailuresButton: View {
    let failures: [FileFailure]
    @State private var showing = false

    var body: some View {
        Button("^[\(failures.count) file](inflect: true) failed last time — show why") { showing = true }
            .buttonStyle(.link)
            .foregroundStyle(.orange)
            .popover(isPresented: $showing) { FailureList(failures: failures) }
    }
}

/// Every compare and run, newest first.
struct BackupHistorySection: View {
    let runs: [MirrorRun]

    var body: some View {
        Section("History") {
            if runs.isEmpty {
                Text("Nothing has run yet.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(runs) { run in
                    MirrorRunRow(run: run)
                }
            }
        }
    }
}

struct MirrorRunRow: View {
    let run: MirrorRun

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: BackupWording.symbol(for: run.outcome))
                .foregroundStyle(BackupWording.tint(for: run.outcome))
                .frame(width: 20)
                .accessibilityLabel(BackupWording.title(for: run.outcome))
            VStack(alignment: .leading, spacing: 2) {
                Text(run.mirrorName)
                    .fontWeight(.medium)
                Text(run.startedAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 16)
            VStack(alignment: .trailing, spacing: 2) {
                Text(summary)
                    .monospacedDigit()
                if let note = run.note {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(run.outcome == .failed ? Color.orange : Color.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.trailing)
                }
            }
        }
        .font(.callout)
        .padding(.vertical, 2)
    }

    private var summary: String {
        let result = BackupWording.result(of: run)
        let title = BackupWording.title(for: run.outcome)
        return result.isEmpty ? title : "\(title) · \(result)"
    }
}

/// The sidebar's Backup row, with how the mirrors stand.
struct BackupSidebarRow: View {
    let model: BackupModel

    var body: some View {
        TimelineView(.everyMinute) { context in
            Label {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Backup")
                        .lineLimit(1)
                    caption(now: context.date)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            } icon: {
                Image(systemName: model.problemCount > 0 ? "externaldrive.badge.exclamationmark" : "externaldrive.badge.timemachine")
            }
        }
    }

    private func caption(now: Date) -> Text {
        if model.mirrors.isEmpty { return Text("Not set up") }
        switch model.activity {
        case .copying: return Text("Backing up…")
        case .checking: return Text("Checking…")
        case .idle: break
        }
        let problems = model.problemCount
        if problems > 0 { return Text(problems == 1 ? "1 needs attention" : "\(problems) need attention") }
        guard model.mirrors.contains(where: \.isEnabled) else { return Text("Off") }
        guard let oldest = BackupWording.oldestSuccess(model) else { return Text("Not backed up yet") }
        return Text("Backed up \(BackupWording.ago(oldest, now: now))")
    }
}

/// How the Backup view, the sidebar and the menu bar put things.
@MainActor
enum BackupWording {
    private static let relative: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.dateTimeStyle = .named
        formatter.unitsStyle = .full
        return formatter
    }()

    /// "3 hours ago", "yesterday", "just now".
    static func ago(_ date: Date, now: Date = .now) -> String {
        if now.timeIntervalSince(date) < 60 { return "just now" }
        return relative.localizedString(for: date, relativeTo: now)
    }

    /// `BackupModel.staleAfter` in words: "2 days".
    static var staleInterval: String {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.day, .hour]
        formatter.unitsStyle = .full
        formatter.maximumUnitCount = 1
        return formatter.string(from: BackupModel.staleAfter) ?? "2 days"
    }

    /// A count with its noun agreeing: "1 file", "12 files".
    static func inflect(_ value: String.LocalizationValue) -> String {
        String(AttributedString(localized: value).characters)
    }

    /// "1 mirror needs attention", "2 mirrors need attention".
    static func attention(_ count: Int) -> LocalizedStringKey {
        count == 1
            ? "^[\(count) mirror](inflect: true) needs attention"
            : "^[\(count) mirror](inflect: true) need attention"
    }

    /// The mirror running now, and what it's doing; nil when nothing is.
    static func activity(_ model: BackupModel) -> String? {
        switch model.activity {
        case .idle: return nil
        case .checking(let id): return "Checking \(name(of: id, in: model))…"
        case .copying(let id): return "Backing up \(name(of: id, in: model))…"
        }
    }

    static func name(of id: UUID, in model: BackupModel) -> String {
        model.mirrors.first { $0.id == id }?.name ?? "a mirror"
    }

    /// When every mirror that's on last got through: the oldest of their last successes, so
    /// "backed up 2 hours ago" holds for all of them. Nil when one never has.
    static func oldestSuccess(_ model: BackupModel) -> Date? {
        let dates = model.mirrors.filter(\.isEnabled).map { model.status(for: $0).history.lastSuccess }
        guard !dates.isEmpty, !dates.contains(nil) else { return nil }
        return dates.compactMap(\.self).min()
    }

    static func title(for outcome: MirrorRun.Outcome) -> String {
        switch outcome {
        case .ok: "Backed up"
        case .checked: "Checked"
        case .failed: "Failed"
        case .skipped: "Skipped"
        case .cancelled: "Stopped"
        case .running: "Started"
        }
    }

    static func symbol(for outcome: MirrorRun.Outcome) -> String {
        switch outcome {
        case .ok: "checkmark.circle.fill"
        case .checked: "magnifyingglass.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .skipped: "pause.circle.fill"
        case .cancelled: "stop.circle.fill"
        case .running: "arrow.triangle.2.circlepath.circle.fill"
        }
    }

    static func tint(for outcome: MirrorRun.Outcome) -> Color {
        switch outcome {
        case .ok: .green
        case .failed: .orange
        case .running: .accentColor
        case .checked, .skipped, .cancelled: .secondary
        }
    }

    /// What a run found or did, in a few words: "12 files copied · 1.2 GB". Empty for a
    /// skipped one, whose note says why.
    static func result(of run: MirrorRun) -> String {
        var parts: [String] = []
        switch run.outcome {
        case .checked:
            if run.missing > 0 { parts.append(inflect("^[\(run.missing) file](inflect: true) to copy")) }
            if run.changed > 0 { parts.append("\(run.changed) changed") }
            if run.conflicts > 0 { parts.append(inflect("^[\(run.conflicts) conflict](inflect: true)")) }
            if parts.isEmpty { parts.append("all in sync") }
        case .ok, .failed, .cancelled:
            if run.copied > 0 { parts.append(inflect("^[\(run.copied) file](inflect: true) copied")) }
            if run.replaced > 0 { parts.append("\(run.replaced) replaced") }
            if run.bytesCopied > 0 { parts.append(run.bytesCopied.formatted(.byteCount(style: .file))) }
            if run.failures > 0 { parts.append("\(run.failures) failed") }
            if run.conflicts > 0 { parts.append(inflect("^[\(run.conflicts) conflict](inflect: true)")) }
            if parts.isEmpty { parts.append(run.outcome == .ok ? "nothing to copy" : "nothing copied") }
        case .skipped, .running:
            break
        }
        return parts.joined(separator: " · ")
    }

    /// "Backed up 3 hours ago · 12 files copied · 1.2 GB".
    static func line(for run: MirrorRun, now: Date) -> String {
        let when = "\(title(for: run.outcome)) \(ago(run.finishedAt ?? run.startedAt, now: now))"
        let what = result(of: run)
        return what.isEmpty ? when : "\(when) · \(what)"
    }
}
