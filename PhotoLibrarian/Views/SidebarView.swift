import PhotoLibrarianCore
import SwiftUI
import UniformTypeIdentifiers

struct SidebarView: View {
    @Environment(AppModel.self) private var app
    @State private var choosingFolder = false

    var body: some View {
        @Bindable var app = app
        List(selection: $app.selection) {
            Section("Import") {
                ForEach(app.sources) { model in
                    SourceRow(model: model)
                        .tag(SidebarItem.source(model.id))
                        .contextMenu {
                            if model.source.isCard {
                                Button("Eject") { Task { if await model.eject() { app.close(model) } } }
                                    .disabled(model.isImporting)
                            } else {
                                Button("Close") { app.close(model) }
                                    .disabled(model.isImporting)
                            }
                        }
                }
                if app.cards.isEmpty {
                    Label("No card inserted", systemImage: "sdcard")
                        .foregroundStyle(.secondary)
                        .selectionDisabled()
                }
            }
            Section("Library") {
                Label("Import History", systemImage: "clock.arrow.circlepath")
                    .tag(SidebarItem.history)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            SidebarFooter(choosingFolder: $choosingFolder)
        }
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { app.openFolder(url) }
        }
    }
}

struct SourceRow: View {
    let model: ImportModel

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 1) {
                Text(model.source.name)
                    .lineLimit(1)
                Text(model.statusLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        } icon: {
            Image(systemName: model.source.symbol)
        }
    }
}

/// Backups that are waiting or running, and the way to import from a folder.
struct SidebarFooter: View {
    @Environment(AppModel.self) private var app
    @Binding var choosingFolder: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let progress = app.backupProgress {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Backing up to \(app.settings.backup?.driveName ?? "backup")…")
                        .font(.caption)
                    ProgressView(value: progress.fraction)
                        .controlSize(.small)
                }
            } else if app.pendingBackups > 0 {
                Label(
                    "^[\(app.pendingBackups) file](inflect: true) waiting for \(app.settings.backup?.driveName ?? "the backup drive")",
                    systemImage: "clock.badge.exclamationmark"
                )
                .font(.caption)
                .foregroundStyle(.orange)
            }
            Button {
                choosingFolder = true
            } label: {
                Label("Import from Folder…", systemImage: "folder.badge.plus")
            }
            .buttonStyle(.borderless)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
