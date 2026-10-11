import AppKit
import PhotoLibrarianCore
import SwiftUI

/// A roll's heading at import: its folder name, development date, camera and film, editable
/// until it's imported. Its details name its folder (`FilmDetails.folderName`) unless a name's
/// typed in.
struct RollHeader: View {
    let section: GridSection
    let roll: FilmRoll
    let model: ImportModel
    @Environment(AppModel.self) private var app
    @State private var showingDetails = false

    private var isEditable: Bool { model.phase == .ready }
    private var current: FilmRoll { model.roll(for: roll.id) ?? roll }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: "film")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                TextField("Folder name", text: name, prompt: Text(current.suggestedName))
                    .textFieldStyle(.plain)
                    .font(.title3.weight(.semibold))
                    .frame(minWidth: 180, maxWidth: 360)
                    .disabled(!isEditable)
                    .help("The roll's folder. Left empty, its development date, film and lab number name it.")
                Text("^[\(section.items.count) frame](inflect: true)")
                    .foregroundStyle(.secondary)
                    .fixedSize()
                Label(section.folder, systemImage: "folder")
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help("Imports into \(section.folder), delivered as \(current.source)")
                Spacer(minLength: 8)
                Button("Details…") { showingDetails = true }
                    .buttonStyle(.link)
                    .popover(isPresented: $showingDetails, arrowEdge: .bottom) {
                        FilmDetailsForm(details: details, isEditable: isEditable)
                            .frame(width: 400)
                    }
                Button(model.isSelected(section) ? "Deselect Roll" : "Select Roll") {
                    model.setSelected(section, !model.isSelected(section))
                }
                .buttonStyle(.link)
                .disabled(model.isImporting)
            }
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                DatePicker("Developed", selection: developed, displayedComponents: .date)
                    .datePickerStyle(.field)
                    .fixedSize()
                    .help("Film is filed under the year it was developed, so a roll shot across New Year stays together")
                if current.details.isDeveloped(after: DayKey(.now)) {
                    Label("After today", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .help("A roll can't have been developed after today. Fix the date to import it.")
                }
                LabeledContent("Camera") {
                    FilmTextField(title: "Camera", text: field(\.camera), prompt: "Unknown", suggestions: app.filmRolls.cameras)
                        .frame(width: 180)
                }
                LabeledContent("Film") {
                    FilmTextField(title: "Film", text: field(\.stock), prompt: "Unknown", suggestions: app.filmRolls.stocks, isStock: true)
                        .frame(width: 200)
                }
                Spacer(minLength: 0)
            }
            .disabled(!isEditable)
            .padding(.leading, 34)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var name: Binding<String> {
        Binding(
            get: { current.customName ?? "" },
            set: { value in model.editRoll(roll.id) { $0.name = value } }
        )
    }

    private var details: Binding<FilmDetails> {
        Binding(
            get: { current.details },
            set: { value in model.editRoll(roll.id) { $0.details = value } }
        )
    }

    private var developed: Binding<Date> {
        Binding(
            get: { current.details.developed.noon ?? .now },
            set: { value in model.editRoll(roll.id) { $0.details.developed = DayKey(value) } }
        )
    }

    private func field(_ path: WritableKeyPath<FilmDetails, String?>) -> Binding<String> {
        Binding(
            get: { current.details[keyPath: path] ?? "" },
            set: { value in model.editRoll(roll.id) { $0.details[keyPath: path] = value.isEmpty ? nil : value } }
        )
    }
}

/// A film roll's details, to type in: at import (in its heading's Details…) and for a folder
/// after (Locations). Kept in the app's library; the one rule means nothing goes into the scans.
struct FilmDetailsForm: View {
    @Binding var details: FilmDetails
    var isEditable = true
    @Environment(AppModel.self) private var app

    var body: some View {
        Form {
            Section {
                FilmTextField(title: "Camera", text: field(\.camera), prompt: "Olympus 35 RC", suggestions: app.filmRolls.cameras)
                FilmTextField(
                    title: "Film", text: field(\.stock), prompt: "Kodak Gold 200", suggestions: app.filmRolls.stocks, isStock: true
                )
                Picker("Development", selection: push) {
                    ForEach([3, 2, 1, 0, -1, -2, -3], id: \.self) { stops in
                        Text(Self.pushTitle(stops)).tag(stops)
                    }
                }
                if let exposure = details.exposureIndex {
                    LabeledContent("Exposed at", value: "EI \(exposure)")
                }
                DatePicker("Developed", selection: developed, displayedComponents: .date)
                TextField("Lab roll number", text: field(\.labRoll), prompt: Text("8264"))
                    .help("The lab's number for the roll, on the negatives' sleeve")
            }
            Section {
                Toggle("I know when it was shot", isOn: shotKnown)
                if details.shotFrom != nil {
                    DatePicker("First frame", selection: day(\.shotFrom), displayedComponents: .date)
                    DatePicker("Last frame", selection: day(\.shotTo), displayedComponents: .date)
                }
            } footer: {
                Text("All Photos shows a roll on the day it was first shot, or else the day it was developed.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .disabled(!isEditable)
            if !details.keywords.isEmpty {
                Section {
                    Text(details.keywords.joined(separator: ", "))
                        .font(.callout)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Copy Keywords") { Self.copy(details.keywords) }
                } header: {
                    Text("Lightroom Keywords")
                } footer: {
                    Text("Select the roll in Lightroom and paste them into the Keywording panel.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .disabled(!isEditable)
    }

    static func copy(_ keywords: [String]) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(keywords.joined(separator: ", "), forType: .string)
    }

    static func pushTitle(_ stops: Int) -> String {
        switch stops {
        case 0: "Box speed"
        case let stops where stops > 0: "Pushed +\(stops)"
        default: "Pulled \(stops)"
        }
    }

    private func field(_ path: WritableKeyPath<FilmDetails, String?>) -> Binding<String> {
        Binding(
            get: { details[keyPath: path] ?? "" },
            set: { details[keyPath: path] = $0.isEmpty ? nil : $0 }
        )
    }

    private var push: Binding<Int> {
        Binding(get: { details.push ?? 0 }, set: { details.push = $0 == 0 ? nil : $0 })
    }

    private var developed: Binding<Date> {
        Binding(get: { details.developed.noon ?? .now }, set: { details.developed = DayKey($0) })
    }

    private var shotKnown: Binding<Bool> {
        Binding(
            get: { details.shotFrom != nil },
            set: { known in
                details.shotFrom = known ? (details.shotFrom ?? details.developed) : nil
                details.shotTo = known ? (details.shotTo ?? details.developed) : nil
            }
        )
    }

    private func day(_ path: WritableKeyPath<FilmDetails, DayKey?>) -> Binding<Date> {
        Binding(get: { details[keyPath: path]?.noon ?? .now }, set: { details[keyPath: path] = DayKey($0) })
    }
}

/// A camera or film, with what's been used before — and for a film every stock the app knows,
/// so `g200` offers `Kodak Gold 200`. A film typed in any other way becomes the known one's
/// name when it's entered.
struct FilmTextField: View {
    let title: String
    @Binding var text: String
    let prompt: String
    let suggestions: [String]
    var isStock = false

    var body: some View {
        TextField(title, text: $text, prompt: Text(prompt))
            .textInputSuggestions {
                ForEach(matching, id: \.self) { suggestion in
                    Text(suggestion).textInputCompletion(suggestion)
                }
            }
            .onSubmit {
                if isStock, let known = FilmStock.known(named: text), known.title != text { text = known.title }
            }
    }

    private var matching: [String] {
        let typed = text.trimmingCharacters(in: .whitespaces)
        guard !typed.isEmpty else { return Array(suggestions.prefix(8)) }
        var found = suggestions.filter { $0.localizedCaseInsensitiveContains(typed) && $0 != typed }
        if isStock, let known = FilmStock.known(named: typed)?.title, known != typed {
            found.removeAll { $0 == known }
            found.insert(known, at: 0)
        }
        return Array(found.prefix(8))
    }
}

/// A folder's film roll in Locations, at the end of its heading: what the library knows about
/// it, and a way to keep or change that. Offered for folders under `film`, and for any folder
/// the library already has details for.
struct FolderRollAccessory: View {
    let folder: URL
    /// The section's id: the folder's path, standardised once when the section was made.
    /// Headings are drawn again while scrolling, and standardising can ask the file system.
    let folderKey: String
    /// The location's path, to know what's below it.
    let rootKey: String
    let files: [CardFile]
    @Environment(AppModel.self) private var app
    @State private var editing = false

    var body: some View {
        let saved = app.filmRolls.folders.roll(atFolder: folderKey)
        if saved != nil || isUnderFilm {
            HStack(spacing: 12) {
                if let saved {
                    Text(Self.summary(saved.details, datedFolder: FolderDate(pathComponents: components.map(String.init))))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Button(saved == nil ? "Add Roll Details…" : "Roll Details…") { editing = true }
                    .buttonStyle(.link)
                    .popover(isPresented: $editing, arrowEdge: .bottom) {
                        FolderRollEditor(folder: folder, files: files, saved: saved) { editing = false }
                    }
            }
        }
    }

    private var components: [Substring] { folderKey.split(separator: "/") }

    /// Under a `film` folder below its location, by the path alone. A listing's path can have
    /// `/private` in front of the location's; that leaves the location's own name in, which
    /// only matters for a location called `film`.
    private var isUnderFilm: Bool {
        let below = components.dropFirst(rootKey.split(separator: "/").count)
        return FilmFolders.isUnderFilm(below.joined(separator: "/"))
    }

    /// `Kodak Gold 200 · Olympus 35 RC · EI 400, pushed +1 · developed 31 Aug 2026`. The
    /// development day is left out when the folder's heading is that day already.
    static func summary(_ details: FilmDetails, datedFolder: FolderDate?) -> String {
        var parts = [details.stock, details.camera].compactMap { $0 }
        if let exposure = details.exposureIndex {
            parts.append("EI \(exposure)" + (details.pushLabel.map { ", pushed \($0)" } ?? ""))
        }
        let day = details.developed
        if datedFolder != .day(year: day.year, month: day.month, day: day.day) {
            let developed = day.noon?.formatted(.dateTime.day().month(.abbreviated).year())
            parts.append("developed \(developed ?? day.description)")
        }
        return parts.joined(separator: " · ")
    }
}

/// A folder's roll details, to keep in the library. Nothing on disk changes: not the scans,
/// and not the folder's name, which is shown as its details would give it, to rename it by
/// on both drives with Lightroom.
struct FolderRollEditor: View {
    let folder: URL
    let files: [CardFile]
    let saved: RollDetailsRecord?
    let close: () -> Void
    @Environment(AppModel.self) private var app
    @State private var details: FilmDetails
    @State private var isSaving = false
    @State private var error: String?

    init(folder: URL, files: [CardFile], saved: RollDetailsRecord?, close: @escaping () -> Void) {
        self.folder = folder
        self.files = files
        self.saved = saved
        self.close = close
        let guess = FilmDetails.guess(
            folderName: folder.lastPathComponent,
            frames: files.map { FilmDetails.Frame(name: $0.name, modified: $0.modificationDate) },
            today: DayKey(.now)
        )
        _details = State(initialValue: saved?.details ?? guess)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            FilmDetailsForm(details: $details)
            VStack(alignment: .leading, spacing: 10) {
                let name = details.folderName(otherwise: folder.lastPathComponent)
                if name != folder.lastPathComponent {
                    LabeledContent("Folder name") {
                        Text(name)
                            .textSelection(.enabled)
                    }
                    .help("The name these details give the folder. It's never renamed here: rename it on both drives, with Lightroom.")
                }
                if let error {
                    Text(error)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    if saved != nil {
                        Button("Forget Details", role: .destructive, action: forget)
                    }
                    Spacer()
                    Button("Cancel", action: close)
                        .keyboardShortcut(.cancelAction)
                    Button("Save", action: save)
                        .keyboardShortcut(.defaultAction)
                        .disabled(isSaving || details == saved?.details)
                }
            }
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 420)
        .task(id: folder) { await readCamera() }
    }

    /// A scan's headers can name the camera — Lightroom writes it into them — unless they name
    /// the scanner. Read off the main actor, from one frame.
    private func readCamera() async {
        guard saved == nil, details.camera == nil,
              let frame = files.first(where: { $0.kind == .image })?.url
        else { return }
        let camera = await Self.camera(of: frame)
        if details.camera == nil { details.camera = camera }
    }

    @concurrent
    private nonisolated static func camera(of url: URL) async -> String? {
        let metadata = MetadataReader.read(url)
        return FilmDetails.cameraName(make: metadata.cameraMake, model: metadata.cameraModel)
    }

    private func save() {
        isSaving = true
        var details = details
        details.stock = details.stock.map { FilmStock.known(named: $0)?.title ?? $0 }
        let frames = files.map(\.name)
        let settings = app.settings
        let roots = (archive: [settings.primaryRootPath, settings.backupRootPath], locations: settings.locationPaths)
        Task {
            defer { isSaving = false }
            do {
                let relative: String
                if let saved {
                    relative = saved.folder
                } else if let found = await FilmRollsModel.relative(folder, settings: roots) {
                    relative = found
                } else {
                    throw CocoaError(.fileNoSuchFile, userInfo: [
                        NSLocalizedDescriptionKey: "\(folder.lastPathComponent) isn't below the import folder, its backup or a location.",
                    ])
                }
                try await app.filmRolls.save(details, folder: relative, frames: frames)
                close()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func forget() {
        guard let saved else { return }
        Task {
            do {
                try await app.filmRolls.forget(folder: saved.folder)
                close()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
