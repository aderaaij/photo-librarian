import AppKit
import PhotoLibrarianCore
import QuickLook
import SwiftUI

/// Every photo and video in every location, each once however many drives hold a copy:
/// newest day first, narrowed by the filter bar's columns and the search field.
struct LibraryView: View {
    @Bindable var model: LibraryModel
    @Environment(AppModel.self) private var app
    /// Its own, like Locations': how tall a row of pictures is meant to be.
    @AppStorage("libraryTileSize") private var tileSize = 150.0
    @AppStorage("squareThumbnails") private var squareThumbnails = false
    @AppStorage("libraryShowsFilters") private var showsFilters = true
    @State private var width = 0.0

    var body: some View {
        let visible = model.visible
        content(visible)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .top, spacing: 0) {
                if showsFilters, model.catalog?.items.isEmpty == false {
                    LibraryFilterBar(model: model, facets: visible.facets)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let progress = model.scanProgress {
                    LibraryScanBar(model: model, progress: progress)
                }
            }
            .navigationTitle("All Photos")
            .navigationSubtitle(subtitle(visible))
            .searchable(
                text: $model.filter.text, placement: .toolbar,
                prompt: model.catalog?.hasLightroom == true ? "Names, folders, keywords" : "Names, folders, cameras"
            )
            .toolbar { toolbar }
            .quickLookPreview($model.previewURL, in: visible.previewURLs)
            .onAppear { model.shown() }
            .onDisappear { model.hidden() }
            .onChange(of: app.settings.stackPairs) { model.stackingChanged() }
    }

    @ViewBuilder private func content(_ visible: LibraryModel.Visible) -> some View {
        if case .failed(let message) = model.phase {
            ContentUnavailableView {
                Label("Couldn't Read the Library", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            }
        } else if model.roots.isEmpty {
            ContentUnavailableView {
                Label("No Locations", systemImage: "externaldrive")
            } description: {
                Text("Choose an import folder in Settings, or add a location: every photo in them shows up here.")
            }
        } else if let catalog = model.catalog, model.phase == .ready {
            if catalog.items.isEmpty {
                if model.isScanning {
                    ProgressView("Looking for photos…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView {
                        Label("No Photos Found", systemImage: "photo.on.rectangle.angled")
                    } description: {
                        Text("Nothing in your locations is a photo or a video, or their drives aren't connected.")
                    } actions: {
                        Button("Look Again") { model.scan() }
                    }
                }
            } else if visible.itemCount == 0 {
                ContentUnavailableView {
                    Label("Nothing Matches", systemImage: "line.3.horizontal.decrease.circle")
                } description: {
                    Text("No photo matches everything that's chosen.")
                } actions: {
                    Button("Show Everything") { model.clearFilters() }
                }
            } else {
                sections(visible)
            }
        } else {
            ProgressView("Reading the library…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func sections(_ visible: LibraryModel.Visible) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                ForEach(visible.sections) { section in
                    Section {
                        LibrarySectionPictures(
                            model: model, section: section, width: width, height: tileSize, square: squareThumbnails
                        )
                    } header: {
                        FolderSectionHeader(
                            title: section.title,
                            path: nil,
                            photos: section.photoCount,
                            videos: section.videoCount,
                            isOpenFolder: true
                        ) {}
                    }
                }
            }
        }
        .onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
    }

    private func subtitle(_ visible: LibraryModel.Visible) -> Text {
        guard let total = model.catalog?.items.count, model.phase == .ready else { return Text(verbatim: "") }
        if model.filter.isEmpty { return Text("^[\(total) item](inflect: true)") }
        return Text("\(visible.itemCount) of ^[\(total) item](inflect: true)")
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem {
            Toggle(isOn: $showsFilters) {
                Label("Filters", systemImage: "line.3.horizontal.decrease.circle")
            }
            .toggleStyle(.button)
            .help(showsFilters ? "Hide the filter bar" : "Narrow by date, camera, lens, file type, location — or what Lightroom says")
        }
        ToolbarItem {
            Toggle(isOn: stackPairs) {
                Label("Stack Pairs", systemImage: "square.stack")
            }
            .toggleStyle(.button)
            .help("Show a RAW and its JPEG, or a Live Photo and its movie, as one item")
        }
        ToolbarItem {
            Slider(value: $tileSize, in: 80...320) {
                Text("Thumbnail Size")
            }
            .frame(width: 110)
            .help("Thumbnail size")
        }
        ToolbarItem {
            Menu {
                Button("Read Every Folder Again") { model.scan(everything: true) }
                    .help("Read every folder, even those whose date says nothing changed")
            } label: {
                Label("Update Library", systemImage: "arrow.clockwise")
            } primaryAction: {
                model.scan()
            }
            .keyboardShortcut("r")
            .help("Look for photos added to your locations, or gone from them")
        }
    }

    /// Remembered for every card and folder, so it lives in the settings.
    private var stackPairs: Binding<Bool> {
        Binding(get: { app.settings.stackPairs }, set: { app.settings.stackPairs = $0 })
    }
}

/// One day's pictures: whole, in rows that fill the width, or cropped to a grid of squares —
/// Locations' `SectionPictures`, for the library's items.
private struct LibrarySectionPictures: View {
    let model: LibraryModel
    let section: LibrarySection
    let width: Double
    let height: Double
    let square: Bool
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let gap = 4.0
    static let margin = 16.0

    var body: some View {
        let family = app.photos.importer.family
        if square {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: height), spacing: Self.gap)], spacing: Self.gap) {
                ForEach(Array(section.tiles.enumerated()), id: \.element.id) { index, tile in
                    self.tile(tile, at: index, family: family)
                        .aspectRatio(1, contentMode: .fit)
                        .modifier(ScrollingIntoView(reduceMotion: reduceMotion))
                }
            }
            .padding(.horizontal, Self.margin)
            .padding(.top, 10)
            .padding(.bottom, 28)
        } else {
            let rows = section.layout.rows(
                of: section.tiles, width: width - 2 * Self.margin, height: height, spacing: Self.gap
            )
            ForEach(rows) { row in
                HStack(spacing: Self.gap) {
                    ForEach(row.range, id: \.self) { index in
                        tile(section.tiles[index], at: index, family: family)
                            .frame(width: row.widths[index - row.range.lowerBound], height: row.height)
                    }
                }
                .modifier(ScrollingIntoView(reduceMotion: reduceMotion))
                .padding(.horizontal, Self.margin)
                .padding(.top, row.isFirst ? 10 : 0)
                .padding(.bottom, row.isLast ? 28 : Self.gap)
                .id(row.id)
            }
        }
    }

    private func tile(_ tile: FolderItem, at index: Int, family: ExportFamily) -> some View {
        let item = section.items[index]
        let whereabouts = model.whereabouts(of: item, shown: tile)
        return FolderItemTile(
            item: tile,
            exports: tile.files.flatMap { family.exports(ofFile: $0.url) },
            onAspect: { [layout = section.layout] in model.learnAspect($0, of: tile, at: index, in: layout) },
            caption: whereabouts.detail,
            source: whereabouts.drive,
            isDimmed: section.offline.contains(item.id)
        ) {
            model.previewURL = tile.previewFile.url
        }
        .id(tile.id)
        .onTapGesture(count: 2) { model.previewURL = tile.previewFile.url }
        .contextMenu {
            Button("Quick Look") { model.previewURL = tile.previewFile.url }
            Button("Show in Locations") {
                if !app.reveal(file: tile.files[0].url) {
                    NSWorkspace.shared.activateFileViewerSelecting(tile.files.map(\.url))
                }
            }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(tile.files.map(\.url)) }
            if item.paths.count > tile.files.count {
                Menu("Show Copy in Finder") {
                    ForEach(item.paths, id: \.self) { path in
                        Button((path as NSString).abbreviatingWithTildeInPath) {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: path)])
                        }
                    }
                }
            }
        }
    }
}

/// The filter bar: columns of facets, the way Lightroom's Library Filter shows metadata.
/// Each value says how many photos it would show given what's chosen in the other columns.
/// Click to choose one, ⌘-click to choose several. A column's header picks what it shows,
/// and adds or removes columns; Lightroom's facets are there once a catalog's been read.
struct LibraryFilterBar: View {
    let model: LibraryModel
    let facets: [LibraryFacet: [LibraryFacetValue]]
    /// The columns, as chosen: `year,keyword,camera`. Empty until they're changed.
    @AppStorage("libraryFilterColumns") private var stored = ""

    static let maxColumns = 8

    var body: some View {
        let available = LibraryFacet.allCases.filter { !$0.isLightroom || model.catalog?.hasLightroom == true }
        let columns = columns(available)
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(Array(columns.enumerated()), id: \.element) { index, facet in
                    if index > 0 { Divider() }
                    FacetColumn(
                        facet: facet,
                        values: facets[facet] ?? [],
                        offline: facet == .location ? Set(model.roots.map(\.path)).subtracting(model.online) : [],
                        selection: Binding(
                            get: { model.filter.selected[facet] ?? [] },
                            set: { model.setSelection($0, for: facet) }
                        ),
                        header: ColumnMenu(
                            facet: facet,
                            available: available,
                            canAdd: columns.count < Self.maxColumns && columns.count < available.count,
                            canRemove: columns.count > 1,
                            choose: { show($0, at: index, in: columns) },
                            add: { add(after: index, to: columns, from: available) },
                            remove: { remove(at: index, from: columns) }
                        )
                    )
                }
            }
            .frame(height: 150)
            Divider()
        }
        .background(.bar)
    }

    /// What was chosen, of what there is; otherwise the date, the camera and lens, and — with
    /// a Lightroom catalog — keywords and flags, or else file types and locations.
    private func columns(_ available: [LibraryFacet]) -> [LibraryFacet] {
        let chosen = stored.split(separator: ",").compactMap { LibraryFacet(rawValue: String($0)) }.filter(available.contains)
        if !chosen.isEmpty { return chosen }
        return available.contains(.keyword) ? [.year, .keyword, .camera, .lens, .flag] : [.year, .camera, .lens, .type, .location]
    }

    private func save(_ columns: [LibraryFacet]) {
        stored = columns.map(\.rawValue).joined(separator: ",")
    }

    /// A column shows another facet. One that's shown already elsewhere swaps places with it.
    private func show(_ facet: LibraryFacet, at index: Int, in columns: [LibraryFacet]) {
        var columns = columns
        let old = columns[index]
        guard old != facet else { return }
        if let other = columns.firstIndex(of: facet) {
            columns.swapAt(index, other)
        } else {
            columns[index] = facet
            // A choice in a column that's gone would narrow the grid unseen.
            model.setSelection([], for: old)
        }
        save(columns)
    }

    private func add(after index: Int, to columns: [LibraryFacet], from available: [LibraryFacet]) {
        guard let next = available.first(where: { !columns.contains($0) }) else { return }
        var columns = columns
        columns.insert(next, at: index + 1)
        save(columns)
    }

    private func remove(at index: Int, from columns: [LibraryFacet]) {
        var columns = columns
        model.setSelection([], for: columns.remove(at: index))
        save(columns)
    }
}

/// A column's header: what it shows, and a menu to show something else.
private struct ColumnMenu: View {
    let facet: LibraryFacet
    let available: [LibraryFacet]
    let canAdd: Bool
    let canRemove: Bool
    let choose: (LibraryFacet) -> Void
    let add: () -> Void
    let remove: () -> Void

    var body: some View {
        Menu {
            Picker("Show", selection: Binding(get: { facet }, set: choose)) {
                ForEach(available, id: \.self) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.inline)
            Divider()
            Button("Add Column", action: add)
                .disabled(!canAdd)
            Button("Remove Column", action: remove)
                .disabled(!canRemove)
        } label: {
            Text(facet.title)
                .font(.caption.weight(.semibold))
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.visible)
        .foregroundStyle(.secondary)
        .fixedSize()
        .help("Choose what this column shows")
    }
}

private struct FacetColumn: View {
    let facet: LibraryFacet
    let values: [LibraryFacetValue]
    /// Values that are locations whose drive isn't connected.
    let offline: Set<String>
    @Binding var selection: Set<String>
    let header: ColumnMenu

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                header
                Spacer()
                if !selection.isEmpty {
                    Button("All") { selection = [] }
                        .buttonStyle(.link)
                        .font(.caption)
                        .help("Stop narrowing by \(facet.title.lowercased())")
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 6)
            .padding(.bottom, 2)
            List(values, selection: $selection) { value in
                HStack(spacing: 6) {
                    if facet == .label, let color = Self.labelColor(value.value) {
                        Circle()
                            .fill(color)
                            .frame(width: 8, height: 8)
                    }
                    Text(value.title)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(value.value.isEmpty || offline.contains(value.value) ? .secondary : .primary)
                    if offline.contains(value.value) {
                        Text("Offline")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(value.count, format: .number)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .help(value.title)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
        .frame(maxWidth: .infinity)
    }

    /// Lightroom's own five; a label set's other names have no colour of their own.
    private static func labelColor(_ label: String) -> Color? {
        switch label.lowercased() {
        case "red": .red
        case "yellow": .yellow
        case "green": .green
        case "blue": .blue
        case "purple": .purple
        default: nil
        }
    }
}

/// A scan under way: which location it's in, and what it's found so far.
private struct LibraryScanBar: View {
    let model: LibraryModel
    let progress: LibraryScanner.Progress

    var body: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text(line)
                .monospacedDigit()
                .lineLimit(1)
            Spacer()
            Button("Stop") { model.cancelScan() }
                .buttonStyle(.link)
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var line: String {
        let root = model.roots.first { $0.path == progress.root }?.name
        let found = progress.filesRead + progress.filesRecognised
        let folders = progress.folders.formatted()
        let where_ = root.map { " \($0)" } ?? ""
        return found > 0
            ? "Updating the library from\(where_)… \(folders) folders, \(found.formatted()) new files"
            : "Updating the library from\(where_)… \(folders) folders"
    }
}
