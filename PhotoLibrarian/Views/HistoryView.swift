import PhotoLibrarianCore
import SwiftUI

/// Every import, where it went, and whether its backup has happened.
struct HistoryView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Group {
            if app.history.isEmpty {
                ContentUnavailableView(
                    "No Imports Yet",
                    systemImage: "clock.arrow.circlepath",
                    description: Text("Everything imported with Photo Librarian is listed here, with where it went and whether it's backed up.")
                )
            } else {
                List(app.history) { summary in
                    HistoryRow(summary: summary)
                        .contextMenu {
                            Button("Show in Finder") { reveal(summary) }
                        }
                }
            }
        }
        .navigationTitle("Import History")
        .toolbar {
            if app.pendingBackups > 0 {
                ToolbarItem {
                    Button {
                        Task { await app.resumePendingBackups() }
                    } label: {
                        Label("Back Up Now", systemImage: "externaldrive.badge.timemachine")
                    }
                    .disabled(app.isRunningPendingBackups || !app.backupOnline)
                    .help(app.backupOnline ? "Copy the files that are waiting" : "The backup drive isn't connected")
                }
            }
        }
        .task { app.refreshHistory() }
    }

    private func reveal(_ summary: SessionSummary) {
        let folders = (try? app.store?.folders(inSession: summary.id)) ?? []
        if !folders.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(folders) }
    }
}

struct HistoryRow: View {
    let summary: SessionSummary

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: summary.session.origin == .photos ? "icloud" : summary.session.profile.symbol)
                .font(.title2)
                .foregroundStyle(.secondary)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(summary.session.sourceName)
                    .font(.headline)
                if !summary.rollNames.isEmpty {
                    Text(summary.rollNames.joined(separator: " · "))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Text(summary.session.startedAt.formatted(date: .complete, time: .shortened))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text("^[\(summary.fileCount) file](inflect: true) · \(summary.byteCount.formatted(.byteCount(style: .file)))")
                    .monospacedDigit()
                backup
            }
        }
        .font(.callout)
        .padding(.vertical, 6)
    }

    @ViewBuilder private var backup: some View {
        if summary.session.backupRoot == nil {
            Label("No backup", systemImage: "shield")
                .foregroundStyle(.secondary)
        } else if summary.pendingBackups > 0 {
            Label("^[\(summary.pendingBackups) file](inflect: true) waiting for backup", systemImage: "clock.badge.exclamationmark")
                .foregroundStyle(.orange)
        } else if summary.goneBeforeBackup > 0 {
            // Not "Backed up": these never were, and there's nothing left to copy.
            Label("^[\(summary.goneBeforeBackup) file](inflect: true) gone before backup", systemImage: "shield.lefthalf.filled")
                .foregroundStyle(.secondary)
                .help("Deleted or moved out of the import folder before the backup was made, so the import no longer owes it. The rest is backed up.")
        } else {
            Label("Backed up", systemImage: "checkmark.shield.fill")
                .foregroundStyle(.green)
        }
    }
}
