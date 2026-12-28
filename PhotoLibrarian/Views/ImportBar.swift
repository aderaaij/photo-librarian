import PhotoLibrarianCore
import SwiftUI

/// The bar under the grid: where the selection goes and the Import button, then the
/// progress, then the result.
struct ImportBar: View {
    @Bindable var model: ImportModel

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            Group {
                switch model.phase {
                case .importing: ImportProgressView(model: model)
                case .finished: ImportResultView(model: model)
                default: ImportReadyView(model: model)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .background(.bar)
    }
}

struct ImportReadyView: View {
    @Bindable var model: ImportModel
    @Environment(AppModel.self) private var app

    var body: some View {
        HStack(alignment: .center, spacing: 24) {
            VStack(alignment: .leading, spacing: 6) {
                DestinationLine(
                    role: "Copy to",
                    destination: app.settings.primary(for: model.profile),
                    isOnline: app.primaryOnline,
                    folders: model.selectedFolders,
                    offlineNote: "not connected"
                )
                if app.settings.backupEnabled {
                    DestinationLine(
                        role: "Back up to",
                        destination: app.settings.backup(for: model.profile),
                        isOnline: app.backupOnline,
                        folders: model.selectedFolders,
                        offlineNote: "not connected — copies when it is"
                    )
                }
            }
            Spacer(minLength: 16)
            VStack(alignment: .trailing, spacing: 2) {
                Text("\(model.selectedCount) of \(model.displayItems.count) selected")
                    .font(.callout.weight(.medium))
                    .monospacedDigit()
                Text(model.selectedBytes.formatted(.byteCount(style: .file)))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Button {
                model.startImport()
            } label: {
                Text("Import").frame(minWidth: 80)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(model.selection.isEmpty || !app.primaryOnline || !model.rollsDevelopedInFuture.isEmpty)
            .help(importHelp)
        }
    }
}

extension ImportReadyView {
    private var importHelp: String {
        if !app.primaryOnline { return "The import folder isn't connected" }
        if let roll = model.rollsDevelopedInFuture.first {
            return "\(roll.source) says it was developed after today: fix its date first"
        }
        return "Copy the selection and verify every copy (⌘↩)"
    }
}

/// `Copy to  ● Photo SSD  pictures/2026/09/25 + 1 more`
struct DestinationLine: View {
    let role: String
    let destination: Destination?
    let isOnline: Bool
    let folders: [String]
    let offlineNote: String

    var body: some View {
        HStack(spacing: 8) {
            Text(role)
                .foregroundStyle(.secondary)
                .frame(width: 76, alignment: .leading)
            if let destination {
                Image(systemName: isOnline ? "externaldrive.fill" : "externaldrive.badge.xmark")
                    .foregroundStyle(isOnline ? Color.green : Color.orange)
                Text(destination.driveName)
                    .fontWeight(.medium)
                Text(path(in: destination))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if !isOnline {
                    Text(offlineNote)
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                }
            } else {
                SettingsLink {
                    Text("Choose a folder…")
                }
                .buttonStyle(.link)
            }
        }
        .font(.callout)
    }

    private func path(in destination: Destination) -> String {
        let root = destination.root.lastPathComponent
        guard let first = folders.first else { return root }
        let more = folders.count > 1 ? "  + \(folders.count - 1) more" : ""
        return "\(root)/\(first)\(more)"
    }
}

struct ImportProgressView: View {
    let model: ImportModel
    @Environment(AppModel.self) private var app

    var body: some View {
        HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.callout.weight(.medium))
                ProgressView(value: model.progress?.fraction ?? 0)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            Button("Stop", role: .cancel) { model.cancelImport() }
                .controlSize(.large)
                .help("Stop after the current file. Everything already copied stays, verified.")
        }
    }

    private var title: String {
        guard let progress = model.progress else { return "Starting…" }
        switch progress.stage {
        case .copying: return "Copying to \(app.settings.primary?.driveName ?? "the import folder") and verifying…"
        case .backingUp: return "Backing up to \(app.settings.backup?.driveName ?? "the backup") and verifying…"
        }
    }

    private var detail: String {
        guard let progress = model.progress else { return " " }
        let file = min(progress.filesDone + 1, progress.fileCount)
        let bytes = "\(progress.bytesDone.formatted(.byteCount(style: .file))) of \(progress.byteCount.formatted(.byteCount(style: .file)))"
        return "File \(file) of \(progress.fileCount) · \(bytes) · \(progress.currentFile ?? "")"
    }
}

struct ImportResultView: View {
    @Bindable var model: ImportModel
    @Environment(AppModel.self) private var app

    var body: some View {
        if let report = model.report {
            HStack(alignment: .center, spacing: 16) {
                ImportReportSummary(report: report, backup: app.settings.backup) {
                    if let safety = model.safety {
                        SafetyLine(safety: safety)
                    }
                }
                Spacer(minLength: 16)
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(report.folders) }
                    .disabled(report.folders.isEmpty)
                if model.source.isCard {
                    Button("Eject Card") { Task { if await model.eject() { app.close(model) } } }
                        .disabled(model.isEjecting)
                }
                Button("Done") { model.dismissReport() }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }
}

/// What an import did: how many files, where the backup stands, and what failed.
struct ImportReportSummary<Extra: View>: View {
    let report: ImportReport
    let backup: Destination?
    @ViewBuilder var extra: Extra
    @State private var showingFailures = false

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            Image(systemName: symbol)
                .font(.system(size: 30))
                .foregroundStyle(tint)
                .frame(width: 36)
            VStack(alignment: .leading, spacing: 3) {
                headline
                    .font(.headline)
                if let backupLine {
                    Text(backupLine)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                extra
                if !report.failures.isEmpty {
                    Button("^[\(report.failures.count) file](inflect: true) failed — show why") { showingFailures = true }
                        .buttonStyle(.link)
                        .popover(isPresented: $showingFailures) { FailureList(failures: report.failures) }
                }
            }
        }
    }

    private var symbol: String {
        if report.cancelled { return "stop.circle.fill" }
        if !report.failures.isEmpty { return "exclamationmark.triangle.fill" }
        return "checkmark.circle.fill"
    }

    private var tint: Color {
        if report.cancelled { return .secondary }
        if !report.failures.isEmpty { return .orange }
        return .green
    }

    private var headline: Text {
        let imported = report.copied + report.alreadyThere
        if report.cancelled {
            return Text("Stopped — ^[\(imported) file](inflect: true) imported before that, all verified")
        }
        if imported == 0 && !report.failures.isEmpty {
            return Text("Nothing was imported")
        }
        if report.alreadyThere > 0 {
            return Text("^[\(report.copied) file](inflect: true) imported and verified · \(report.alreadyThere) already there")
        }
        return Text("^[\(report.copied) file](inflect: true) imported and verified")
    }

    private var backupLine: String? {
        guard let backup else { return "No backup copy is set up." }
        if report.backupPending > 0 {
            return "\(backup.driveName) isn't connected. The \(report.backupPending) backups run as soon as it is."
        }
        let backedUp = report.backedUp + report.alreadyBackedUp
        if report.goneBeforeBackup > 0 {
            return backedUp > 0
                ? "Backed up to \(backup.driveName) and verified, except \(report.goneBeforeBackup) that had gone from the import folder by then."
                : "Nothing was backed up: what waited had gone from the import folder by then."
        }
        guard backedUp > 0 else { return nil }
        return "Backed up to \(backup.driveName) and verified."
    }
}

/// Whether the card can be formatted: the question an import exists to answer.
struct SafetyLine: View {
    let safety: CardSafety

    var body: some View {
        Group {
            switch safety {
            case .safeToFormat:
                Label("Safe to format this card: everything on it is on both drives.", systemImage: "checkmark.shield.fill")
                    .foregroundStyle(.green)
            case .waitingForBackup(let count):
                Label("Keep this card: ^[\(count) file](inflect: true) only on one drive so far.", systemImage: "exclamationmark.shield.fill")
                    .foregroundStyle(.orange)
            case .notImported(let count):
                Label("Keep this card: ^[\(count) file](inflect: true) on it not imported.", systemImage: "exclamationmark.shield.fill")
                    .foregroundStyle(.orange)
            case .noBackup:
                Label("Keep this card until there's a second copy — no backup is set up.", systemImage: "shield")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.callout.weight(.medium))
    }
}

struct FailureList: View {
    let failures: [FileFailure]

    var body: some View {
        List(failures) { failure in
            VStack(alignment: .leading, spacing: 2) {
                Text(failure.fileName)
                    .font(.callout.weight(.medium))
                Text(failure.message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)
        }
        .frame(width: 420, height: 240)
    }
}
