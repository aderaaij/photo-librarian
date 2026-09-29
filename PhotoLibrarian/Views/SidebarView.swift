import PhotoLibrarianCore
import SwiftUI
import UniformTypeIdentifiers

struct SidebarView: View {
    /// One folder dialog serves both: a view takes only one `fileImporter`.
    enum FolderPurpose {
        case importFrom
        case addLocation
    }

    @Environment(AppModel.self) private var app
    @State private var choosingFolder = false
    @State private var folderPurpose = FolderPurpose.importFrom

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
            Section("Locations") {
                ForEach(app.locations) { location in
                    let isOffline = app.offlineLocations.contains(location.id)
                    LocationRow(location: location, isOffline: isOffline)
                        .tag(SidebarItem.location(location.id))
                        .contextMenu {
                            Button("Show in Finder") {
                                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: location.url.path(percentEncoded: false))
                            }
                            .disabled(isOffline)
                            if location.role == .added {
                                Divider()
                                Button("Remove Location") { app.removeLocation(location) }
                            }
                        }
                }
                Button {
                    chooseFolder(for: .addLocation)
                } label: {
                    Label("Add Location…", systemImage: "plus")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .selectionDisabled()
                .help("Add a folder to explore. It's only listed here; nothing in it changes.")
            }
            Section("Library") {
                Label("iCloud Photos", systemImage: "icloud")
                    .tag(SidebarItem.photos)
                Label("Import History", systemImage: "clock.arrow.circlepath")
                    .tag(SidebarItem.history)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            SidebarFooter { chooseFolder(for: .importFrom) }
        }
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            guard case .success(let url) = result else { return }
            switch folderPurpose {
            case .importFrom: app.openFolder(url)
            case .addLocation: app.addLocation(url)
            }
        }
    }

    private func chooseFolder(for purpose: FolderPurpose) {
        folderPurpose = purpose
        choosingFolder = true
    }
}

struct LocationRow: View {
    let location: Location
    let isOffline: Bool

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 1) {
                Text(location.name)
                    .lineLimit(1)
                Text(isOffline ? "Offline" : location.caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        } icon: {
            Image(systemName: location.symbol)
        }
        // Unplugged isn't an error: it's shown, dimmed, and comes back when the drive does.
        .opacity(isOffline ? 0.5 : 1)
        .help(location.url.path(percentEncoded: false))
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
    let importFromFolder: () -> Void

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
            Button(action: importFromFolder) {
                Label("Import from Folder…", systemImage: "folder.badge.plus")
            }
            .buttonStyle(.borderless)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
