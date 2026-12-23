import PhotoLibrarianCore
import SwiftUI

/// Settings' Backup tab: when the mirrors run, which there are, and what to say when one
/// doesn't.
struct BackupSettingsTab: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var settings = app.settings
        Form {
            Section {
                Picker("Back up", selection: $settings.backupSchedule) {
                    ForEach(ImportSettings.BackupSchedule.allCases) { schedule in
                        Text(schedule.title).tag(schedule)
                    }
                }
                Toggle("When one of their drives connects", isOn: $settings.backupOnMount)
                Toggle("After each import", isOn: $settings.backupAfterImport)
            } header: {
                Text("When")
            } footer: {
                Text("And whenever you choose Back Up Now. A mirror whose drive isn't connected waits, and runs once it is.")
            }

            MirrorSettingsSection()

            Section {
                Toggle("Notify me about problems", isOn: $settings.notifyBackupProblems)
            } footer: {
                Text("A notification when a backup fails, or when a mirror hasn't backed up in \(BackupWording.staleInterval).")
            }
        }
        .formStyle(.grouped)
        .frame(width: 580)
        .onChange(of: settings.backupSchedule) { app.backup.mirrorsChanged() }
        .onChange(of: settings.notifyBackupProblems) { _, notify in
            if notify { app.backup.prepareNotifications() }
        }
        .onAppear {
            if settings.notifyBackupProblems { app.backup.prepareNotifications() }
        }
    }
}

/// Settings for the mirrors: which folders are kept copied where, and when.
struct MirrorSettingsSection: View {
    @Environment(AppModel.self) private var app
    @State private var editing: MirrorEdit?

    var body: some View {
        Section {
            ForEach(app.settings.mirrors) { mirror in
                row(mirror)
            }
            if app.settings.mirrors.isEmpty {
                Text("No mirrors yet.")
                    .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                addMenu
            }
            // On a row that's always there: a Section's modifiers would go to every row.
            .sheet(item: $editing) { edit in
                MirrorEditor(edit: edit, onSave: save, onRemove: remove)
            }
        } header: {
            Text("Mirrors")
        } footer: {
            Text("A mirror copies what's missing from one folder into another, and verifies every copy. It never deletes anything, so the destination keeps what's gone from the source.")
        }
    }

    private func row(_ mirror: Mirror) -> some View {
        LabeledContent {
            HStack(spacing: 12) {
                Button("Edit…") { editing = MirrorEdit(mirror: mirror, isNew: false) }
                Toggle(mirror.name, isOn: isEnabled(mirror.id))
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
        } label: {
            Text(mirror.name)
            Text(MirrorRoute.text(mirror))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .help(MirrorRoute.text(mirror))
    }

    private var addMenu: some View {
        Menu("Add Mirror") {
            let suggestions = newSuggestions
            if !suggestions.isEmpty {
                Section("Suggested") {
                    ForEach(suggestions) { mirror in
                        Button("\(mirror.name): \(MirrorRoute.text(mirror))") { save(mirror) }
                    }
                }
                Divider()
            }
            Button("Lightroom Catalog…") {
                editing = MirrorEdit(mirror: .lightroomCatalog(source: "", destination: ""), isNew: true)
            }
            Button("Custom…") {
                editing = MirrorEdit(mirror: Mirror(name: "", source: "", destination: ""), isNew: true)
            }
        }
        .fixedSize()
    }

    /// The suggestions that aren't on the list already.
    private var newSuggestions: [Mirror] {
        let present = app.settings.mirrors
        return app.settings.suggestedMirrors.filter { suggestion in
            !present.contains {
                MirrorRoute.samePath($0.source, suggestion.source) && MirrorRoute.samePath($0.destination, suggestion.destination)
            }
        }
    }

    private func isEnabled(_ id: UUID) -> Binding<Bool> {
        Binding(
            get: { app.settings.mirrors.first { $0.id == id }?.isEnabled ?? false },
            set: { isOn in
                guard let index = app.settings.mirrors.firstIndex(where: { $0.id == id }) else { return }
                app.settings.mirrors[index].isEnabled = isOn
                app.backup.mirrorsChanged()
            }
        )
    }

    private func save(_ mirror: Mirror) {
        if let index = app.settings.mirrors.firstIndex(where: { $0.id == mirror.id }) {
            app.settings.mirrors[index] = mirror
        } else {
            app.settings.mirrors.append(mirror)
        }
        app.backup.mirrorsChanged()
    }

    /// Takes it off the list. Nothing on either drive changes.
    private func remove(_ id: UUID) {
        app.settings.mirrors.removeAll { $0.id == id }
        app.backup.mirrorsChanged()
    }
}

/// A mirror open in the editor, and whether it's on the list yet.
struct MirrorEdit: Identifiable {
    var mirror: Mirror
    var isNew: Bool

    var id: UUID { mirror.id }
}

/// One mirror's settings, in a sheet. Nothing changes until Save.
struct MirrorEditor: View {
    let isNew: Bool
    let onSave: (Mirror) -> Void
    let onRemove: (UUID) -> Void
    @State private var draft: Mirror
    @State private var includeText: String
    @State private var excludeText: String
    @State private var confirmingRemoval = false
    /// Whether the folder copied from has a Lightroom catalog in it. Nil until it's been
    /// looked at, and while its drive isn't connected.
    @State private var hasCatalog: Bool?
    @State private var lookedAt: String?
    @Environment(\.dismiss) private var dismiss

    init(edit: MirrorEdit, onSave: @escaping (Mirror) -> Void, onRemove: @escaping (UUID) -> Void) {
        isNew = edit.isNew
        self.onSave = onSave
        self.onRemove = onRemove
        _draft = State(initialValue: edit.mirror)
        _includeText = State(initialValue: PatternText.text(edit.mirror.include))
        _excludeText = State(initialValue: PatternText.text(edit.mirror.exclude))
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Name", text: $draft.name, prompt: Text(defaultName))
                    Toggle("Run this mirror", isOn: $draft.isEnabled)
                }

                Section {
                    FolderField(path: $draft.source)
                } header: {
                    Text("Copy From")
                } footer: {
                    Text("When its drive isn't connected, the mirror waits for it.")
                }

                Section {
                    FolderField(path: $draft.destination)
                } header: {
                    Text("Copy Into")
                } footer: {
                    if overlaps {
                        Text("The two folders can't be inside one another: the mirror would copy into itself.")
                            .foregroundStyle(.orange)
                    } else {
                        Text("It has to exist already. Nothing ever creates it, so an unplugged drive can't turn into a folder on your Mac.")
                    }
                }

                Section {
                    TextField("Only", text: $includeText, prompt: Text("Everything"), axis: .vertical)
                        .font(.body.monospaced())
                        .lineLimit(1...8)
                    TextField("Leave out", text: $excludeText, prompt: Text("Nothing"), axis: .vertical)
                        .font(.body.monospaced())
                        .lineLimit(2...10)
                } header: {
                    Text("Which Files")
                } footer: {
                    Text("“Only” matches what's directly in the folder copied from, like 20* for year folders; empty copies everything. “Leave out” matches names at any depth, like *Previews.lrdata. One per line, or separated by commas. Hidden files are always left out.")
                }

                Section {
                    Picker("When a file has changed", selection: $draft.changed) {
                        Text("Keep").tag(Mirror.Changed.keep)
                        Text("Replace with newer").tag(Mirror.Changed.replaceWithNewer)
                    }
                    if let warning = replaceWarning {
                        Label(warning, systemImage: "exclamationmark.triangle.fill")
                            .font(.callout)
                            .foregroundStyle(.orange)
                    }
                    Toggle("Pause while Lightroom Classic is open", isOn: pausesForLightroom)
                } footer: {
                    Text("Keep never replaces a file that's already there: a difference is only reported. Replace with newer swaps in the newer copy once it's verified. That's for a Lightroom catalog, never for photos. A catalog copied while Lightroom has it open is broken, and looks fine.")
                }

                if !isNew {
                    Section {
                        Button("Remove Mirror…", role: .destructive) { confirmingRemoval = true }
                    } footer: {
                        Text("Removing only takes it off the list. Nothing in either folder changes.")
                    }
                }
            }
            .formStyle(.grouped)

            Divider()
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
            }
            .padding(16)
        }
        .frame(width: 540, height: 660)
        .task(id: draft.source) {
            // Off the main actor: an asleep NAS can take seconds to answer.
            let source = draft.source
            let found = await Mirror.hasLightroomCatalog(source)
            guard !Task.isCancelled else { return }
            hasCatalog = found
            lookedAt = source
        }
        .confirmationDialog("Remove \(savedName)?", isPresented: $confirmingRemoval) {
            Button("Remove Mirror", role: .destructive) {
                onRemove(draft.id)
                dismiss()
            }
        } message: {
            Text("It comes off the list and stops running. Nothing in \(MirrorRoute.abbreviated(draft.source)) or \(MirrorRoute.abbreviated(draft.destination)) changes.")
        }
    }

    /// Named after the folder it copies, unless it's given a name.
    private var defaultName: String {
        draft.source.isEmpty ? "New Mirror" : URL(filePath: draft.source).lastPathComponent
    }

    private var savedName: String {
        let name = draft.name.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? defaultName : name
    }

    private var overlaps: Bool {
        guard !draft.source.isEmpty, !draft.destination.isEmpty else { return false }
        let source = MirrorRoute.folderPath(draft.source)
        let destination = MirrorRoute.folderPath(draft.destination)
        return source == destination || source.hasPrefix(destination + "/") || destination.hasPrefix(source + "/")
    }

    /// Replacing is for a catalog, which changes with every edit. A photo that's changed is
    /// one something went wrong with, and its backup is the good copy.
    private var replaceWarning: String? {
        guard draft.changed == .replaceWithNewer, !draft.source.isEmpty, lookedAt == draft.source else { return nil }
        switch hasCatalog {
        case true?:
            return nil
        case false?:
            return "There's no Lightroom catalog in this folder. A photo damaged or edited by mistake would replace its good backup. Choose Keep for anything but a catalog's folder."
        case nil:
            return "This folder can't be read now, so there's no telling whether it holds a Lightroom catalog. Choose Keep for anything else: a photo damaged or edited by mistake would replace its good backup."
        }
    }

    private var canSave: Bool { !draft.source.isEmpty && !draft.destination.isEmpty && !overlaps }

    private var pausesForLightroom: Binding<Bool> {
        Binding(
            get: { draft.pausedWhileRunning.contains(Mirror.lightroomBundleID) },
            set: { pause in
                // Lightroom being open, and its catalog saying it's in use — Lightroom can
                // open a catalog before it says it has launched.
                draft.pausedWhileRunning.removeAll { $0 == Mirror.lightroomBundleID }
                draft.waitWhilePresent.removeAll { Mirror.lightroomInUse.contains($0) }
                if pause {
                    draft.pausedWhileRunning.append(Mirror.lightroomBundleID)
                    draft.waitWhilePresent += Mirror.lightroomInUse
                }
            }
        )
    }

    private func save() {
        var mirror = draft
        mirror.name = savedName
        mirror.include = PatternText.patterns(includeText)
        mirror.exclude = PatternText.patterns(excludeText)
        onSave(mirror)
        dismiss()
    }
}

/// Patterns as they're typed: one per line, or separated by commas. The carriage return in
/// `Icon\r` shows as `\r`, so it can be seen and typed.
enum PatternText {
    static func text(_ patterns: [String]) -> String {
        patterns.map { $0.replacingOccurrences(of: "\r", with: "\\r") }.joined(separator: "\n")
    }

    static func patterns(_ text: String) -> [String] {
        var seen = Set<String>()
        return text
            .split(whereSeparator: { $0.isNewline || $0 == "," })
            .map { $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\\r", with: "\r") }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}

/// A mirror's two folders, the way Settings and the Backup view show them.
enum MirrorRoute {
    /// `~/Pictures (20*) → /Volumes/photography/lightroom`, and `photography/lightroom` for a
    /// share mounted outside `/Volumes`, whose own path is long and says little.
    static func text(_ mirror: Mirror) -> String {
        let only = mirror.include.isEmpty ? "" : " (\(mirror.include.joined(separator: ", ")))"
        return "\(abbreviated(mirror.source))\(only) → \(abbreviated(mirror.destination))"
    }

    static func abbreviated(_ path: String) -> String {
        if path.isEmpty { return "not set" }
        if !path.hasPrefix("/Volumes/") {
            let url = URL(filePath: path)
            if let place = url.pathOnDrive { return place.isEmpty ? url.driveName : "\(url.driveName)/\(place)" }
        }
        return (path as NSString).abbreviatingWithTildeInPath
    }

    /// Without a trailing slash, and in one case: good enough to tell whether two folders
    /// are the same, or one is inside the other.
    static func folderPath(_ path: String) -> String {
        var folder = URL(filePath: path).standardizedFileURL.path(percentEncoded: false).lowercased()
        while folder.count > 1 && folder.hasSuffix("/") { folder.removeLast() }
        return folder
    }

    static func samePath(_ a: String, _ b: String) -> Bool { folderPath(a) == folderPath(b) }
}
