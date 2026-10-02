import PhotoLibrarianCore
import SwiftUI

/// The bar under the iCloud Photos grid: where the selection goes and the Import button,
/// then the progress, then the result.
struct PhotosImportBar: View {
    let model: PhotosLibraryModel

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            Group {
                switch model.importer.phase {
                case .ready where model.exports.isFinding || model.exports.lastScan != nil:
                    PhotosExportsBar(exports: model.exports)
                case .ready: PhotosImportReady(model: model)
                case .preparing, .importing: PhotosImportProgress(importer: model.importer)
                case .finished: PhotosImportResult(importer: model.importer)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .background(.bar)
    }
}

struct PhotosImportReady: View {
    let model: PhotosLibraryModel
    @Environment(AppModel.self) private var app

    var body: some View {
        HStack(alignment: .center, spacing: 24) {
            VStack(alignment: .leading, spacing: 6) {
                // The day each goes in comes from the file, once it's downloaded.
                DestinationLine(
                    role: "Copy to",
                    destination: app.settings.photosPrimary,
                    isOnline: app.primaryOnline,
                    folders: [],
                    offlineNote: "not connected"
                )
                if app.settings.backupEnabled {
                    DestinationLine(
                        role: "Back up to",
                        destination: app.settings.photosBackup,
                        isOnline: app.backupOnline,
                        folders: [],
                        offlineNote: "not connected — copies when it is"
                    )
                }
            }
            Spacer(minLength: 16)
            VStack(alignment: .trailing, spacing: 2) {
                Text("^[\(model.selectedIDs.count) item](inflect: true) selected")
                    .font(.callout.weight(.medium))
                    .monospacedDigit()
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Button {
                model.importSelection()
            } label: {
                Text("Import").frame(minWidth: 80)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(model.importableCount == 0 || !app.primaryOnline)
            .help(help)
        }
    }

    private var detail: String {
        let count = model.importableCount
        if model.selectedIDs.isEmpty { return "Select what to copy into the archive" }
        if count == 0 {
            let exports = model.selectedIDs.count { model.importer.exports[$0] != nil }
            if exports == model.selectedIDs.count {
                return exports == 1 ? "An export of a photo in the archive" : "Exports of photos in the archive"
            }
            return exports > 0 ? "In the archive already, or exports of photos that are" : "All in the archive already"
        }
        let backUp = model.backupOnlyCount
        let toImport = count - backUp
        var parts: [String] = []
        if toImport > 0 {
            parts.append(toImport == model.selectedIDs.count ? "None imported yet" : "\(toImport) not imported yet")
        }
        if backUp > 0 { parts.append("\(backUp) to back up") }
        return parts.joined(separator: " · ")
    }

    private var help: String {
        if !app.primaryOnline { return "The import folder isn't connected" }
        if model.importableCount == 0 { return "Nothing selected that isn't imported already" }
        return "Download the originals, copy them into the archive and verify every copy (⌘↩)"
    }
}

struct PhotosImportProgress: View {
    let importer: PhotosImportModel
    @Environment(AppModel.self) private var app

    var body: some View {
        HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.callout.weight(.medium))
                if importer.phase == .preparing {
                    ProgressView()
                        .progressViewStyle(.linear)
                } else {
                    ProgressView(value: importer.progress?.fraction ?? 0)
                }
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            Button("Stop", role: .cancel) { importer.cancel() }
                .controlSize(.large)
                .help("Stop after the files in flight. Everything already copied stays, verified.")
        }
    }

    private var title: String {
        guard importer.phase == .importing, let progress = importer.progress else { return "Reading the selection…" }
        switch progress.stage {
        case .copying:
            return "Downloading from iCloud and copying to \(app.settings.photosPrimary?.driveName ?? "the import folder")…"
        case .backingUp:
            return "Backing up to \(app.settings.photosBackup?.driveName ?? "the backup") and verifying…"
        }
    }

    private var detail: String {
        guard let progress = importer.progress else { return " " }
        let file = min(progress.filesDone + 1, progress.fileCount)
        var parts = ["File \(file) of \(progress.fileCount)"]
        if progress.byteCount > 0 {
            parts.append("\(progress.bytesDone.formatted(.byteCount(style: .file))) of \(progress.byteCount.formatted(.byteCount(style: .file)))")
        }
        if let name = progress.currentFile { parts.append(name) }
        return parts.joined(separator: " · ")
    }
}

struct PhotosImportResult: View {
    let importer: PhotosImportModel
    @Environment(AppModel.self) private var app

    var body: some View {
        if let report = importer.report {
            HStack(alignment: .center, spacing: 16) {
                ImportReportSummary(report: report, backup: app.settings.photosBackup) {
                    if report.copied + report.alreadyThere + report.failures.count == 0 && !report.cancelled {
                        Text("Everything selected was already in the archive.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    if report.exports > 0 {
                        Text("^[\(report.exports) export](inflect: true) of photos in the archive linked to them, not copied.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 16)
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(report.folders) }
                    .disabled(report.folders.isEmpty)
                Button("Done") { importer.dismissReport() }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }
}

/// Looking for exports of archived photos, and what it found.
struct PhotosExportsBar: View {
    let exports: PhotosExportsModel

    var body: some View {
        HStack(spacing: 20) {
            if exports.isFinding {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Looking for Lightroom exports…")
                        .font(.callout.weight(.medium))
                    if let progress = exports.progress, progress.total > 0 {
                        ProgressView(value: Double(progress.done), total: Double(progress.total))
                        Text("\(progress.done) of \(progress.total)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    } else {
                        ProgressView().progressViewStyle(.linear)
                    }
                }
                Button("Stop", role: .cancel) { exports.cancel() }
                    .controlSize(.large)
            } else if let scan = exports.lastScan {
                Image(systemName: scan.failures.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(scan.failures.isEmpty ? .green : .orange)
                    .frame(width: 36)
                VStack(alignment: .leading, spacing: 3) {
                    headline(scan)
                        .font(.headline)
                    Group {
                        if !scan.unmatched.isEmpty {
                            Text("Also ^[\(scan.unmatched.count) export](inflect: true) of photos the archive doesn't have (\(unmatchedNames(scan))): imported like any photo.")
                        }
                        if let failure = scan.failures.first {
                            Text("^[\(scan.failures.count) photo](inflect: true) couldn't be read: \(failure.message)")
                        }
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                }
                Spacer(minLength: 16)
                Button("Done") { exports.dismissResult() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func headline(_ scan: PhotosExportScan) -> Text {
        if scan.cancelled { return Text("Stopped after reading \(scan.checked)") }
        if scan.found.isEmpty { return Text("No exports of archived photos among the \(scan.checked) read") }
        return Text("^[\(scan.found.count) export](inflect: true) of archived photos found and linked")
    }

    private func unmatchedNames(_ scan: PhotosExportScan) -> String {
        let names = scan.unmatched.prefix(3).map(\.source.fileName).joined(separator: ", ")
        return scan.unmatched.count > 3 ? "\(names) and \(scan.unmatched.count - 3) more" : names
    }
}
