import PhotoLibrarianCore
import QuickLook
import SwiftUI

/// A card's contents, grouped by the day each shot was taken.
struct ImportView: View {
    @Bindable var model: ImportModel
    @Environment(AppModel.self) private var app
    @AppStorage("tileSize") private var tileSize = 180.0

    var body: some View {
        content
            .navigationTitle(model.source.name)
            .navigationSubtitle(model.subtitle)
            .toolbar { toolbar }
            .quickLookPreview($model.previewURL, in: model.previewURLs)
    }

    @ViewBuilder private var content: some View {
        if app.settings.primary == nil {
            SetupView()
        } else {
            switch model.phase {
            case .scanning:
                ProgressView("Reading \(model.source.name)…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let message):
                ContentUnavailableView {
                    Label("Couldn't Read \(model.source.name)", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button("Try Again") { model.load() }
                }
            case .ready, .importing, .finished:
                if model.items.isEmpty {
                    ContentUnavailableView(
                        "Nothing to Import",
                        systemImage: "photo.on.rectangle.angled",
                        description: Text("Nothing on \(model.source.name) looks like a photo or a video.")
                    )
                } else {
                    grid
                        .safeAreaInset(edge: .bottom, spacing: 0) { ImportBar(model: model) }
                }
            }
        }
    }

    private var grid: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                ForEach(model.sections) { section in
                    Section {
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: tileSize, maximum: tileSize), spacing: 16, alignment: .top)],
                            alignment: .leading,
                            spacing: 20
                        ) {
                            ForEach(section.items) { planned in
                                tile(planned)
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.top, 14)
                        .padding(.bottom, 24)
                    } header: {
                        if let roll = section.roll {
                            RollHeader(section: section, roll: roll, model: model)
                        } else {
                            DayHeader(section: section, allSelected: model.isSelected(section), isEnabled: !model.isImporting) {
                                model.setSelected(section, !model.isSelected(section))
                            }
                        }
                    }
                }
            }
        }
    }

    private func tile(_ planned: PlannedItem) -> some View {
        ThumbnailTile(
            planned: planned,
            selection: model.selectionState(of: planned),
            size: tileSize,
            showsTime: model.profile == .camera
        ) {
            model.previewURL = planned.item.previewFile.url
        }
        .equatable()
        .onTapGesture { model.toggle(planned) }
        // A double click toggles twice (no change) and opens Quick Look.
        .simultaneousGesture(TapGesture(count: 2).onEnded { model.previewURL = planned.item.previewFile.url })
        .contextMenu {
            Button("Quick Look") { model.previewURL = planned.item.previewFile.url }
            Button(model.selectionState(of: planned) == .all ? "Deselect" : "Select") { model.toggle(planned) }
                .disabled(model.isImporting)
            Divider()
            let imported = planned.files.filter { $0.primaryExisting == .sameSize }.map(\.primary)
            if !imported.isEmpty {
                Button("Show Imported Copy in Finder") { NSWorkspace.shared.activateFileViewerSelecting(imported) }
            }
            Button("Show on \(model.source.isCard ? "Card" : "Disk") in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting(planned.item.files.map(\.url))
            }
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem {
            Picker("Import As", selection: $model.profile) {
                ForEach(ImportProfile.allCases) { profile in
                    Label(profile.title, systemImage: profile.symbol).tag(profile)
                }
            }
            .pickerStyle(.segmented)
            .disabled(model.phase != .ready)
            .help("Camera imports are filed by the day they were taken; film by roll")
        }
        ToolbarItem {
            Picker("Show", selection: $model.filter) {
                ForEach(ImportModel.Filter.allCases) { filter in
                    Text(filter.title).tag(filter)
                }
            }
            .pickerStyle(.segmented)
            .help("Show everything, or only what isn't imported yet")
        }
        if model.hasPairs {
            ToolbarItem {
                Toggle(isOn: stackPairs) {
                    Label("Stack Pairs", systemImage: "square.stack")
                }
                .toggleStyle(.button)
                .help("Show a RAW and its JPEG, or a Live Photo and its movie, as one item")
            }
        }
        ToolbarItem {
            Menu {
                Button("Select Not Imported") { model.selectNotImported() }
                Button("Select All") { model.selectAll() }
                Button("Select None") { model.selectNone() }
            } label: {
                Label("Selection", systemImage: "checkmark.circle")
            }
            .disabled(model.isImporting)
        }
        ToolbarItem {
            Slider(value: $tileSize, in: 120...300) {
                Text("Thumbnail Size")
            }
            .frame(width: 110)
            .help("Thumbnail size")
        }
        if model.source.isCard {
            ToolbarItem {
                Button {
                    Task { if await model.eject() { app.close(model) } }
                } label: {
                    Label("Eject", systemImage: "eject")
                }
                .disabled(model.isImporting || model.isEjecting)
                .help("Eject \(model.source.name)")
            }
        }
    }
}

extension ImportView {
    /// Remembered for every card, so it lives in the settings rather than on this import.
    fileprivate var stackPairs: Binding<Bool> {
        Binding(get: { app.settings.stackPairs }, set: { app.settings.stackPairs = $0 })
    }
}

/// A day's heading: the date, how many shots, and the folder they land in.
struct DayHeader: View {
    let section: GridSection
    let allSelected: Bool
    let isEnabled: Bool
    let toggle: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(section.title)
                .font(.title3.weight(.semibold))
            Text("^[\(section.items.count) item](inflect: true)")
                .foregroundStyle(.secondary)
            Label(section.folder, systemImage: "folder")
                .font(.callout.monospaced())
                .foregroundStyle(.secondary)
                .help("Imports into \(section.folder)")
            Spacer()
            Button(allSelected ? "Deselect Day" : "Select Day", action: toggle)
                .buttonStyle(.link)
                .disabled(!isEnabled)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(.bar)
    }
}
