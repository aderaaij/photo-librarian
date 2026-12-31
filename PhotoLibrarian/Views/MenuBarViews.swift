import PhotoLibrarianCore
import SwiftUI

/// Opens windows, for `WindowPresenter`: SwiftUI only does that from a view. This one shows nothing,
/// and sits in the menu bar icon (`MenuBarItem`), which is there whether a window is or not.
struct WindowOpener: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    let windows: WindowPresenter

    var body: some View {
        Color.clear
            .onChange(of: windows.wantsMain, initial: true) {
                guard windows.wantsMain else { return }
                windows.wantsMain = false
                openWindow(id: WindowPresenter.mainID)
                windows.bringForward { $0.identifier?.rawValue == WindowPresenter.mainID }
            }
            .onChange(of: windows.wantsSettings, initial: true) {
                guard windows.wantsSettings else { return }
                windows.wantsSettings = false
                openSettings()
                // The settings window is the only other ordinary window the app has.
                windows.bringForward { $0.level == .normal && $0.identifier?.rawValue != WindowPresenter.mainID }
            }
    }
}

extension AppModel {
    /// The menu bar icon, at a glance: busy, then a card in, then backups owed, then a mirror
    /// running, then mirrors that need attention, then nothing.
    var menuBarSymbol: String {
        if isImporting || isRunningPendingBackups { return "photo.badge.arrow.down" }
        if !cards.isEmpty { return "sdcard" }
        if pendingBackups > 0 { return "photo.badge.exclamationmark" }
        if backup.isBusy { return "photo.badge.arrow.down" }
        if backup.problemCount > 0 { return "photo.badge.exclamationmark" }
        return "photo.stack"
    }
}

/// The menu: a right click or a Control-click on the menu bar icon, and the panel's own button.
/// What opens a window from it puts the panel away.
///
/// What shows progress is a view of its own, so a report — ten a second while copying —
/// redraws that line, not the whole menu.
struct MenuBarMenu: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let loginItem = app.loginItem
        MenuStatusLine()
        if !app.sources.isEmpty {
            Section("Import") {
                ForEach(app.sources) { model in
                    SourceMenuItem(model: model)
                }
            }
        }
        if !app.isRunningPendingBackups, app.pendingBackups > 0 {
            Label(Self.waiting(app), systemImage: "clock.badge.exclamationmark")
        }
        if !app.backup.mirrors.isEmpty {
            Section("Backup") {
                if app.backup.problemCount > 0 {
                    Button {
                        app.finder.putAway()
                        app.showBackup()
                    } label: {
                        Label(BackupWording.attention(app.backup.problemCount), systemImage: "exclamationmark.triangle")
                    }
                }
                Button("Back Up Now") { app.backup.runAll(reason: "menu") }
                    .disabled(app.backup.isBusy || !app.backup.mirrors.contains(where: \.isEnabled))
            }
        }
        Divider()
        Button("Open Photo Librarian") {
            app.finder.putAway()
            app.windows.showMain()
        }
        Divider()
        Toggle("Open at Login", isOn: Binding(
            get: { loginItem.isEnabled },
            set: { loginItem.setEnabled($0) }
        ))
        .disabled(!loginItem.canChange)
        if loginItem.needsApproval {
            Button("Allow in System Settings…") { loginItem.openSystemSettings() }
        }
        Button("Settings…") {
            app.finder.putAway()
            app.windows.showSettings()
        }
        .keyboardShortcut(",")
        if app.updates.isAvailable {
            // What a daily check found while there was no window to show it in.
            if let version = app.updates.waitingVersion {
                Button("Update to \(version)…", action: checkForUpdates)
            } else {
                Button("Check for Updates…", action: checkForUpdates)
                    .disabled(!app.updates.canCheck)
            }
        }
        Divider()
        Button("Quit Photo Librarian") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    private func checkForUpdates() {
        app.finder.putAway()
        app.updates.check()
    }

    /// Imports' backups that wait for their drive.
    static func waiting(_ app: AppModel) -> LocalizedStringKey {
        "^[\(app.pendingBackups) file](inflect: true) waiting for \(app.settings.backup?.driveName ?? "the backup drive")"
    }
}

/// What's going on, at the top of the menu.
struct MenuStatusLine: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Text(statusLine)
    }

    private var backupDrive: String { app.settings.backup?.driveName ?? "the backup drive" }

    private var statusLine: String {
        if let model = app.sources.first(where: \.isImporting) {
            guard let progress = model.progress else { return "Importing from \(model.source.name)…" }
            let action = progress.stage == .copying ? "Importing from \(model.source.name)" : "Backing up \(model.source.name)"
            return "\(action) — \(progress.position)"
        }
        let photos = app.photos.importer
        if photos.isBusy {
            guard let progress = photos.progress else { return "Importing from iCloud Photos…" }
            let action = progress.stage == .copying ? "Importing from iCloud Photos" : "Backing up iCloud Photos"
            return "\(action) — \(progress.position)"
        }
        if let progress = app.backupProgress {
            return "Backing up to \(backupDrive) — \(progress.position)"
        }
        let backup = app.backup
        switch backup.activity {
        case .copying(let id):
            let name = BackupWording.name(of: id, in: backup)
            guard let progress = backup.copyProgress else { return "Backing up \(name)…" }
            return "Backing up \(name) — \(progress.position)"
        case .checking:
            guard let progress = backup.checkProgress, progress.folderCount > 0 else { return "Checking backups…" }
            return "Checking backups — folder \(min(progress.foldersDone + 1, progress.folderCount)) of \(progress.folderCount)"
        case .idle:
            return "Watching for cards"
        }
    }
}

/// A card or folder in the menu, and how its import stands.
struct SourceMenuItem: View {
    @Environment(AppModel.self) private var app
    let model: ImportModel

    var body: some View {
        Button {
            app.finder.putAway()
            app.show(model)
        } label: {
            Label(model.source.name, systemImage: model.source.symbol)
            Text(Self.subtitle(of: model))
        }
    }

    static func subtitle(of model: ImportModel) -> String {
        switch (model.phase, model.safety) {
        case (.importing, _):
            guard let progress = model.progress else { return "Importing…" }
            return "Importing \(progress.position)"
        case (.finished, .safeToFormat?):
            return "Safe to format"
        case (.finished, .waitingForBackup?) where model.newCount == 0:
            return "Imported · backup waiting"
        default:
            return model.statusLine
        }
    }
}

extension ImportProgress {
    /// `12 of 40`, counting the file being copied.
    fileprivate var position: String {
        "\(min(filesDone + 1, fileCount)) of \(fileCount)"
    }
}
