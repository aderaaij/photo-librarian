import PhotoLibrarianCore
import SwiftUI
import UniformTypeIdentifiers

/// Settings' tabs. The one showing is kept, so the Backup view can open Settings at Backup.
enum SettingsTab: String {
    case general
    case backup

    static let storageKey = "settingsTab"
}

struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @AppStorage(SettingsTab.storageKey) private var tab = SettingsTab.general

    var body: some View {
        TabView(selection: $tab) {
            Tab("General", systemImage: "gearshape", value: SettingsTab.general) {
                GeneralSettings()
            }
            Tab("Backup", systemImage: "externaldrive.badge.timemachine", value: SettingsTab.backup) {
                BackupSettingsTab()
            }
        }
        .onChange(of: app.settings.destinationsKey) { app.settingsChanged() }
        .onAppear {
            app.windows.settingsOpened()
            app.loginItem.refresh()
        }
        .onDisappear { app.windows.settingsClosed() }
    }
}

/// Where imports go, how they're laid out, and watching for cards.
struct GeneralSettings: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var settings = app.settings
        Form {
            Section {
                FolderField(path: $settings.primaryRootPath)
            } header: {
                Text("Import To")
            } footer: {
                Text("The folder has to exist already: Photo Librarian never creates it, so an unplugged drive can't turn into a folder on your Mac.")
            }

            Section {
                Toggle("Keep a second copy", isOn: $settings.backupEnabled)
                FolderField(path: $settings.backupRootPath)
                    .disabled(!settings.backupEnabled)
            } header: {
                Text("Back Up Imports To")
            } footer: {
                Text("Each import is copied here too, and verified. When this drive isn't connected, backups wait and run as soon as it is. The Backup tab keeps everything else copied.")
            }

            Section {
                TemplateField(
                    title: "Camera",
                    template: $settings.cameraTemplate,
                    profile: .camera,
                    root: settings.primaryRootPath,
                    example: TemplateValues(date: CaptureTime(fileDate: .now), camera: "X-T4")
                )
                TemplateField(
                    title: "Film",
                    template: $settings.filmTemplate,
                    profile: .film,
                    root: settings.primaryRootPath,
                    example: TemplateValues(date: CaptureTime(fileDate: .now), camera: "35 RC", roll: "Roll8264 G200 2343")
                )
            } header: {
                Text("Folder Layout")
            } footer: {
                Text("Camera imports are filed by the day each photo was taken. Film is filed by roll, under the year it was developed, so a roll shot across New Year stays in one folder. The backup uses the same layout, so both copies sit at the same path.")
            }

            Section {
                LoginItemToggle(item: app.loginItem)
                Toggle("Show a card as soon as it's inserted", isOn: $settings.openOnCardInsert)
            } header: {
                Text("Watching for Cards")
            } footer: {
                Text("Photo Librarian lives in the menu bar. Closing its window leaves it watching for cards and running backups that wait for their drive; quitting stops it.")
            }

            FinderShortcutSection(model: app.finderShortcut)

            Section {
                Toggle("Stack pairs into one item", isOn: $settings.stackPairs)
            } footer: {
                Text("A RAW and its JPEG, or a Live Photo and its movie. Unstacked, each is an item of its own, so you can import just one of them. Also in View › Stack Pairs (⌥⌘S).")
            }

            Section {
                Toggle("Copy only the RAW of a RAW pair", isOn: $settings.copyRawOnly)
                Toggle("Copy Live Photo movies too", isOn: $settings.copyLiveMovies)
            } header: {
                Text("iCloud Photos")
            } footer: {
                Text("Photos from iCloud are copied into the import folder, filed by the day each was taken, and backed up like camera imports. A RAW pair — Halide's DNG and HEIC, ProRAW with HEIF — is the RAW to edit and the picture the app rendered from it; unstack a pair to copy its HEIC too. A Live Photo's movie goes next to its photo, with the same name.")
            }

            Section {
                Toggle("Look at what's in photos", isOn: $settings.analysePhotos)
                Toggle("Include photos you haven't scrolled past", isOn: $settings.makeThumbnails)
                    .disabled(!settings.analysePhotos)
                LabeledContent("Find photos by describing them") {
                    if let problem = app.library.photoModelProblem {
                        VStack(alignment: .trailing, spacing: 4) {
                            Text(problem)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.trailing)
                                .textSelection(.enabled)
                            Link("The Model's Page", destination: PhotoModelFolder.source)
                        }
                    } else {
                        Text("Ready")
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("All Photos")
            } footer: {
                Text("In the background, after the library's updated: what a photo shows, the text in it, and which photos look alike, to narrow and search by. It's worked out on this Mac, from the thumbnails it keeps. Nothing is sent anywhere, and no photo is changed. For photos you haven't scrolled past, it first makes thumbnails from the files on your drives. That can take hours the first time, and waits while you use the app, while anything imports or copies, and while the Mac's on battery.")
            }
            .onChange(of: settings.analysePhotos) { app.library.analysisSettingChanged() }
            .onChange(of: settings.makeThumbnails) { app.library.analysisSettingChanged() }

            LightroomSection()
            LightroomHandoffSection()
            if app.updates.isAvailable {
                UpdatesSection(updates: app.updates)
            }
        }
        .formStyle(.grouped)
        .frame(width: 580)
    }
}

/// Lightroom Classic's catalog, whose keywords, flags, ratings, labels and collections All
/// Photos can narrow by. Off unless one's chosen: the app needs no Lightroom.
struct LightroomSection: View {
    @Environment(AppModel.self) private var app
    @State private var choosing = false
    @State private var suggestion: URL?

    var body: some View {
        let settings = app.settings
        let library = app.library
        Section {
            LabeledContent("Catalog") {
                HStack(spacing: 8) {
                    if settings.lightroomCatalogPath.isEmpty {
                        Text("Not used")
                            .foregroundStyle(.secondary)
                    } else {
                        Label(
                            ((settings.lightroomCatalogPath as NSString).lastPathComponent as NSString).deletingPathExtension,
                            systemImage: "camera.aperture"
                        )
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(settings.lightroomCatalogPath)
                    }
                    Button("Choose…") { choosing = true }
                    if !settings.lightroomCatalogPath.isEmpty {
                        Button("Stop Using") { set("") }
                    }
                }
            }
            if settings.lightroomCatalogPath.isEmpty, let suggestion {
                LabeledContent {
                    Button("Use This Catalog") { set(suggestion.path(percentEncoded: false)) }
                } label: {
                    Text(suggestion.deletingPathExtension().lastPathComponent)
                    Text((suggestion.deletingLastPathComponent().path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath)
                }
            }
            if !settings.lightroomCatalogPath.isEmpty, let status = status(library) {
                Text(status)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Lightroom Classic")
        } footer: {
            Text("All Photos can narrow by the keywords, flags, ratings, colour labels and collections you've given photos in Lightroom, and find their captions. Photo Librarian reads a copy of the catalog while Lightroom is closed, and never changes it. Without a catalog, everything else works the same.")
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [UTType(filenameExtension: "lrcat") ?? .data]) { result in
            if case .success(let url) = result { set(url.path(percentEncoded: false)) }
        }
        .task(id: settings.lightroomCatalogPath) {
            guard settings.lightroomCatalogPath.isEmpty else { return }
            let sources = settings.mirrors.filter { $0.pausedWhileRunning.contains(Mirror.lightroomBundleID) }.map(\.source)
            suggestion = await LibraryModel.suggestedCatalogs(mirrorSources: sources).first
        }
    }

    private func set(_ path: String) {
        app.settings.lightroomCatalogPath = path
        app.library.lightroomChanged()
    }

    private func status(_ library: LibraryModel) -> String? {
        let read = library.lightroomRecord.map { record in
            let matched = library.catalog.map { " — \($0.lightroomItems.formatted()) of them in All Photos" } ?? ""
            return "\(record.photos.formatted()) photos, read \(record.readAt.formatted(.relative(presentation: .named)))\(matched)."
        }
        switch library.lightroom {
        case .off:
            #if DEBUG
            return "A development build reads a catalog only when given -lightroomCatalogPath."
            #else
            return nil
            #endif
        case .waiting: return "Lightroom has it open: it's read when Lightroom quits." + (read.map { " Until then: \($0)" } ?? "")
        case .reading: return "Reading…"
        case .read: return read
        case .failed(let message): return message
        }
    }
}

/// Handing each import's new files to Lightroom Classic's catalog, through the plug-in the
/// app carries. Off unless switched on.
struct LightroomHandoffSection: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var settings = app.settings
        let lightroom = app.lightroom
        Section {
            Toggle("Add imports to Lightroom Classic", isOn: $settings.addImportsToLightroom)
            LabeledContent("Plug-in") {
                HStack(spacing: 8) {
                    Text(plugIn(lightroom.plugIn))
                        .foregroundStyle(.secondary)
                    Button(installTitle(lightroom.plugIn)) {
                        lightroom.installFromSettings()
                    }
                }
            }
            if let problem = lightroom.installError {
                Text(problem)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
            // Lightroom says nothing about an install: what's left to do there is said here,
            // and that its plug-in is asking, once it is.
            if let note = lightroom.connectionNote {
                Label {
                    Text(note)
                        .foregroundStyle(lightroom.connection.needsAction ? .primary : .secondary)
                        .textSelection(.enabled)
                } icon: {
                    connectionIcon(lightroom.connection)
                }
                .font(.callout)
            }
            if lightroom.counts.refused > 0 {
                LabeledContent {
                    Button("Offer Again") { lightroom.offerAgain() }
                        .help("Puts them back in line for Lightroom, which tries them once more.")
                } label: {
                    Text("Lightroom wouldn't take \(lightroom.counts.refused.formatted()) \(lightroom.counts.refused == 1 ? "file" : "files")")
                    Text(refused(lightroom))
                        .textSelection(.enabled)
                }
            }
            if let status = status(lightroom) {
                Text(status)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        } footer: {
            Text("The new photos of each import are added to the catalog Lightroom has open, where they are, by Photo Librarian's plug-in. Lightroom changes its own catalog; Photo Librarian never writes it. While Lightroom is closed they wait. What came in last is in the collection Photo Librarian › Latest Import. Lightroom reads plug-ins when it starts and lists a new one switched off: after installing, quit and reopen Lightroom, then choose File › Plug-in Manager › Photo Librarian › Enable.")
        }
        .onChange(of: settings.addImportsToLightroom) { lightroom.refresh() }
        .task {
            lightroom.refresh()
            // While Settings is open: Lightroom being quit, opened, and its plug-in starting to ask.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                lightroom.refreshConnection()
            }
        }
    }

    @ViewBuilder
    private func connectionIcon(_ connection: LightroomConnection) -> some View {
        switch connection {
        case .connected:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .needsRestart, .notAsking:
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
        case .waiting:
            Image(systemName: "ellipsis.circle").foregroundStyle(.secondary)
        case .lightroomClosed, .notInstalled:
            Image(systemName: "moon.circle").foregroundStyle(.secondary)
        }
    }

    private func plugIn(_ plugIn: LightroomPlugInInfo) -> String {
        plugIn.installed.map { "Installed (\($0))" } ?? "Not installed"
    }

    /// The version it would become is on the button: beside the installed one, the row's text
    /// was cut short.
    private func installTitle(_ plugIn: LightroomPlugInInfo) -> String {
        if plugIn.installed == nil { return "Install" }
        if plugIn.upToDate { return "Install Again" }
        return plugIn.bundled.map { "Update to \($0)" } ?? "Update"
    }

    /// The newest few, a line each, with Lightroom's reason.
    private func refused(_ lightroom: LightroomHandoffModel) -> String {
        var lines = lightroom.newestRefused.map { "\($0.fileName): \($0.lightroomError ?? "no reason given")" }
        let more = lightroom.counts.refused - lightroom.newestRefused.count
        if more > 0 { lines.append("and \(more.formatted()) more: photolib lightroom lists them") }
        return lines.joined(separator: "\n")
    }

    private func status(_ lightroom: LightroomHandoffModel) -> String? {
        var parts: [String] = []
        if lightroom.counts.waiting > 0 {
            parts.append("\(lightroom.counts.waiting.formatted()) waiting for Lightroom\(lightroom.isLightroomRunning ? "" : ", which isn't open").")
        }
        if lightroom.isEnabled, lightroom.jpegsAreSeparatePhotos == false {
            parts.append("Lightroom's “Treat JPEG files next to raw files as separate photos” is off, in its Settings › General: a JPEG beside a RAW may not become a photo of its own.")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}

/// Looking for a newer version, in a copy that does (`Updates`).
struct UpdatesSection: View {
    let updates: Updates

    var body: some View {
        @Bindable var updates = updates
        Section {
            Toggle("Check for updates automatically", isOn: $updates.checksAutomatically)
            LabeledContent("Version \(Updates.version)") {
                Button("Check Now") { updates.check() }
                    .disabled(!updates.canCheck)
            }
        } header: {
            Text("Updates")
        } footer: {
            Text("Once a day Photo Librarian asks whether there's a newer version, and offers it. Nothing about you, your Mac or your photos goes with the question.")
        }
    }
}

/// Open at Login, and what to do when System Settings is holding it back.
struct LoginItemToggle: View {
    let item: LoginItem

    var body: some View {
        Toggle(isOn: Binding(get: { item.isEnabled }, set: { item.setEnabled($0) })) {
            Text("Open at login")
            if !item.canChange {
                Text("Only the installed app can open at login, not a development build.")
            } else if let error = item.error {
                Text(error)
            }
        }
        .disabled(!item.canChange)
        if item.needsApproval {
            LabeledContent {
                Button("Open Login Items…") { item.openSystemSettings() }
            } label: {
                Text("Waiting for approval")
                Text("Allow Photo Librarian in System Settings › General › Login Items.")
            }
        }
    }
}

struct FolderField: View {
    @Binding var path: String
    @State private var choosing = false

    var body: some View {
        LabeledContent("Folder") {
            HStack(spacing: 8) {
                if path.isEmpty {
                    Text("Not set")
                        .foregroundStyle(.secondary)
                } else {
                    Label((path as NSString).abbreviatingWithTildeInPath, systemImage: "folder")
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Button("Choose…") { choosing = true }
            }
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { path = url.path(percentEncoded: false) }
        }
    }
}

/// A layout pattern, with what it makes of an example right under it.
struct TemplateField: View {
    let title: String
    @Binding var template: String
    let profile: ImportProfile
    let root: String
    let example: TemplateValues

    var body: some View {
        LabeledContent(title) {
            VStack(alignment: .trailing, spacing: 4) {
                TextField(title, text: $template, prompt: Text(profile.defaultTemplate.pattern))
                    .labelsHidden()
                    .font(.body.monospaced())
                    .multilineTextAlignment(.trailing)
                Text("e.g. \(exampleText)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
        }
        .help(FolderTemplate.tokens)
    }

    private var exampleText: String {
        let pattern = template.trimmingCharacters(in: .whitespaces).isEmpty ? profile.defaultTemplate : FolderTemplate(template)
        let relative = pattern.relativePath(for: example)
        var base = root.isEmpty ? "…" : (root as NSString).abbreviatingWithTildeInPath
        while base.count > 1 && base.hasSuffix("/") { base.removeLast() }
        return relative.isEmpty ? base : "\(base)/\(relative)"
    }
}
