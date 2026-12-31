import AppKit
import PhotoLibrarianCore
import QuickLook
import SwiftUI

/// A folder of a location: its photos and, when subfolders are shown, those in every folder
/// beneath it, a section per folder, newest first — the way Picasa showed a drive. Otherwise
/// its folders come first, as tiles.
///
/// As in All Photos, a click picks a photo and the arrow keys move from it; Space, Return or
/// a double click shows it large, in the viewer over the grid (`PhotoViewer`).
struct LocationView: View {
    @Bindable var model: LocationModel
    @Environment(AppModel.self) private var app
    /// Its own, not the card and iCloud grids': pictures without captions go smaller. In
    /// rows, it's how tall a row is meant to be.
    @AppStorage("locationTileSize") private var tileSize = 150.0
    /// Cropped squares in a grid, rather than whole pictures in rows.
    @AppStorage("squareThumbnails") private var squareThumbnails = false
    @AppStorage("viewerShowsFilmstrip") private var showsFilmstrip = true
    /// What there is to fill with rows of pictures.
    @State private var width = 0.0
    @FocusState private var gridFocused: Bool

    /// The space tiles and the viewer measure themselves in, so the viewer can open out of
    /// a tile and close back into it.
    static let space = "location"

    var body: some View {
        let visible = model.visible
        content(visible)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .top, spacing: 0) {
                if model.phase != .offline { PathBar(model: model) }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if model.isWalking, model.phase == .ready {
                    WalkProgress(items: visible.totalItemCount, folders: model.folders.count)
                }
            }
            .overlay {
                if let file = model.straightening {
                    StraightenView(model: model, file: file)
                        .id(file.url)
                } else if model.isViewing {
                    PhotoViewer(model: model, space: Self.space)
                }
            }
            .coordinateSpace(.named(Self.space))
            .navigationTitle(model.location.name)
            .navigationSubtitle(subtitle(visible))
            .toolbar { toolbar(visible) }
            .quickLookPreview($model.previewURL, in: visible.previewURLs)
            .task { model.loadIfNeeded() }
            .onChange(of: app.settings.showSubfolders) { model.load() }
            // What's picked isn't in the grid any more: filtered out, unstacked into two, or
            // gone when the folder was read again.
            .onChange(of: model.selected.map { visible.places[$0] != nil }, initial: true) { _, isThere in
                if isThere == false { model.dropSelection() }
            }
            .onDisappear { model.pause() }
    }

    @ViewBuilder private func content(_ visible: LocationModel.Visible) -> some View {
        switch model.phase {
        case .loading:
            ProgressView("Reading \(model.folder.lastPathComponent)…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .offline:
            ContentUnavailableView {
                Label("\(model.location.url.driveName) Isn't Connected", systemImage: "externaldrive.badge.xmark")
            } description: {
                Text("\(model.location.name) shows up here again as soon as it's back.")
            } actions: {
                Button("Try Again") { model.load() }
            }
        case .failed(let message):
            ContentUnavailableView {
                Label("Couldn't Read \(model.folder.lastPathComponent)", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Try Again") { model.load() }
                if !model.isAtRoot {
                    Button("Go to \(model.location.name)") { model.go(to: 0) }
                }
            }
        case .ready:
            if model.showsSubfolders {
                if visible.itemCount > 0 {
                    sections(visible)
                } else if model.isWalking {
                    ProgressView("Reading \(model.folder.lastPathComponent)…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    empty(visible)
                }
            } else if let contents = model.contents {
                if contents.subfolders.isEmpty && visible.itemCount == 0 {
                    empty(visible)
                } else {
                    sections(visible, folders: visible.subfolders)
                }
            }
        }
    }

    private func empty(_ visible: LocationModel.Visible) -> some View {
        let name = model.folder.lastPathComponent
        let description: Text = if visible.totalItemCount > 0 {
            Text("Nothing in \(name) matches “\(model.filter.title)”.")
        } else if model.showsSubfolders {
            Text("Nothing in \(name) or the folders in it is a photo or a video.")
        } else if visible.otherFileCount > 0 {
            Text("^[\(visible.otherFileCount) file](inflect: true) here, none of them a photo or a video.")
        } else {
            Text("\(name) is empty.")
        }
        return ContentUnavailableView {
            Label("No Photos Here", systemImage: "folder")
        } description: {
            description
        }
    }

    /// What to scroll to for a picture: the row it's in, when pictures are in rows.
    private func scrollTarget(_ id: String, in visible: LocationModel.Visible) -> AnyHashable? {
        if squareThumbnails { return id }
        guard let place = visible.places[id], visible.sections.indices.contains(place.section) else { return nil }
        let section = visible.sections[place.section]
        return section.layout.rows(
            of: section.items, width: width - 2 * SectionPictures.margin, height: tileSize, spacing: SectionPictures.gap
        ).first { $0.range.contains(place.index) }?.id
    }

    private func key(_ key: KeyEquivalent, in visible: LocationModel.Visible) -> KeyPress.Result {
        switch key {
        case .leftArrow: model.step(-1)
        case .rightArrow: model.step(1)
        case .upArrow, .downArrow:
            guard let place = model.selected.flatMap({ visible.places[$0] }) else {
                model.step(0)
                return .handled
            }
            let sections = visible.sections
            let target = GridMove.vertical(
                from: GridMove.Place(section: place.section, index: place.index), up: key == .upArrow,
                sectionCount: sections.count, spacing: SectionPictures.gap
            ) { rows(of: sections[$0]) }
            if let target { model.select(sections[target.section].items[target.index].id) }
        case .space, .return:
            guard let selected = model.selected else { return .ignored }
            model.view(selected)
        case .escape:
            guard model.selected != nil else { return .ignored }
            model.select(nil)
        default:
            return .ignored
        }
        return .handled
    }

    /// A section's rows as the grid lays them out, for the arrow keys.
    private func rows(of section: FolderSection) -> [GridMove.Row] {
        let width = width - 2 * SectionPictures.margin
        if squareThumbnails {
            let columns = GridMove.columns(width: width, minimum: tileSize, spacing: SectionPictures.gap)
            return GridMove.squares(count: section.items.count, columns: columns)
        }
        return section.layout.rows(of: section.items, width: width, height: tileSize, spacing: SectionPictures.gap)
            .map { GridMove.Row(range: $0.range, widths: $0.widths) }
    }

    /// A section per folder under its heading: the open folder's own photos, and with
    /// subfolders shown, those of every folder beneath it, newest first. Only the open folder
    /// on its own has folder tiles; with subfolders shown, the sidebar's tree is the way around.
    private func sections(_ visible: LocationModel.Visible, folders: [URL] = []) -> some View {
        let highlighted = model.highlightedItemID(in: visible)
        let openKey = model.folderKey
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    if !folders.isEmpty {
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 120, maximum: 120), spacing: 16, alignment: .top)],
                            alignment: .leading,
                            spacing: 16
                        ) {
                            ForEach(folders, id: \.self) { subfolder in
                                FolderTile(url: subfolder, size: 120) { model.open(subfolder) }
                            }
                        }
                        .padding(20)
                    }
                    ForEach(visible.sections) { section in
                        Section {
                            SectionPictures(
                                model: model,
                                section: section,
                                width: width,
                                height: tileSize,
                                square: squareThumbnails,
                                // Only the open folder's own section can hold it.
                                highlighted: section.id == openKey ? highlighted : nil
                            )
                        } header: {
                            FolderSectionHeader(
                                title: section.title,
                                path: section.path,
                                photos: section.photoCount,
                                videos: section.videoCount,
                                isOpenFolder: section.id == openKey
                            ) {
                                model.reveal(section.folder)
                            } accessory: {
                                FolderRollAccessory(
                                    folder: section.folder,
                                    folderKey: section.id,
                                    rootKey: model.location.id,
                                    files: section.items.flatMap(\.files)
                                )
                            }
                        }
                    }
                    otherFiles(visible)
                }
                // A click between the pictures picks nothing.
                .background {
                    Color.clear
                        .contentShape(.rect)
                        .onTapGesture {
                            model.select(nil)
                            gridFocused = true
                        }
                }
            }
            // The keys are the grid's once a picture's been picked, never just for showing
            // a folder: the arrow keys may be going through the sidebar's folders.
            .focusable()
            .focusEffectDisabled()
            .focused($gridFocused)
            .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow, .space, .return, .escape]) { press in
                // An arrow key carries the function and keypad flags; ⌘, ⌥ and ⌃ are for others.
                guard press.modifiers.isDisjoint(with: [.command, .option, .control, .shift]) else { return .ignored }
                return key(press.key, in: visible)
            }
            .scrollingToHighlight(highlighted, proxy) { scrollTarget($0, in: visible) }
            // The picked photo stays in sight as the keys move it, and as the viewer steps
            // through: closing, the viewer goes back into its tile.
            .onChange(of: model.selected) { _, id in
                guard let id else { return }
                // Picked without a click, by a script: the keys go on from it all the same.
                if !model.isViewing { gridFocused = true }
                if let target = scrollTarget(id, in: visible) { proxy.scrollTo(target) }
            }
            // A click on a picture, counted by the model: a section isn't handed the focus
            // to set, so that it's still drawn again only when what it shows changes.
            .onChange(of: model.clicks) { gridFocused = true }
            .onChange(of: model.isViewing) { _, viewing in
                if !viewing { gridFocused = true }
            }
            .onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
        }
    }

    @ViewBuilder private func otherFiles(_ visible: LocationModel.Visible) -> some View {
        let unreadable = model.unreadableFolders.count
        if visible.otherFileCount > 0 || unreadable > 0 {
            VStack(spacing: 4) {
                if visible.otherFileCount > 0 {
                    Text("^[\(visible.otherFileCount) other file](inflect: true) not shown")
                }
                if unreadable > 0 {
                    Text("^[\(unreadable) folder](inflect: true) couldn't be read")
                        .help(model.unreadableFolders.map { $0.path(percentEncoded: false) }.joined(separator: "\n"))
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.bottom, 20)
        }
    }

    private func subtitle(_ visible: LocationModel.Visible) -> Text {
        guard model.phase == .ready else { return Text(verbatim: "") }
        if model.showsSubfolders {
            if model.isWalking { return Text("Reading…") }
            return Text("^[\(visible.itemCount) item](inflect: true) in ^[\(model.folders.count) folder](inflect: true)")
        }
        var parts: [Text] = []
        if let contents = model.contents, !contents.subfolders.isEmpty {
            parts.append(Text("^[\(contents.subfolders.count) folder](inflect: true)"))
        }
        if visible.totalItemCount > 0 { parts.append(Text("^[\(visible.itemCount) item](inflect: true)")) }
        guard var line = parts.first else { return Text(verbatim: "") }
        for part in parts.dropFirst() { line = Text("\(line) · \(part)") }
        return line
    }

    @ToolbarContentBuilder private func toolbar(_ visible: LocationModel.Visible) -> some ToolbarContent {
        if model.isViewing, model.straightening == nil {
            viewerToolbar
        } else {
            gridToolbar(visible)
        }
    }

    @ToolbarContentBuilder private var viewerToolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button {
                model.leaveViewer()
            } label: {
                Label(model.folder.lastPathComponent, systemImage: "chevron.backward")
            }
            .help("Back to the grid (Esc)")
        }
        ToolbarItem {
            Toggle(isOn: zoomed) {
                Label("Zoom", systemImage: "plus.magnifyingglass")
            }
            .toggleStyle(.button)
            .help("Zoom to 100%, or back to fitting the window (Z)")
        }
        ToolbarItem {
            Toggle(isOn: $showsFilmstrip) {
                Label("Filmstrip", systemImage: "film")
            }
            .toggleStyle(.button)
            .help(showsFilmstrip ? "Hide the photos either side" : "Show the photos either side")
        }
        ToolbarItem {
            Button {
                guard let files = model.selected.flatMap({ model.viewerEntry($0) })?.tile.files else { return }
                NSWorkspace.shared.activateFileViewerSelecting(files.map(\.url))
            } label: {
                Label("Show in Finder", systemImage: "folder")
            }
            .help("Show this photo in the Finder")
        }
    }

    private var zoomed: Binding<Bool> {
        Binding(get: { model.isZoomed }, set: { if $0 != model.isZoomed { model.toggleZoom() } })
    }

    @ToolbarContentBuilder private func gridToolbar(_ visible: LocationModel.Visible) -> some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button {
                model.goUp()
            } label: {
                Label("Enclosing Folder", systemImage: "chevron.up")
            }
            .keyboardShortcut(.upArrow, modifiers: .command)
            .disabled(model.isAtRoot)
            .help("Enclosing folder")
        }
        ToolbarItem {
            Picker("Show", selection: $model.filter) {
                ForEach(LocationModel.Filter.allCases) { filter in
                    Text(filter.title).tag(filter)
                }
            }
            .pickerStyle(.segmented)
            .help("Show photos, videos or both")
        }
        ToolbarItem {
            Toggle(isOn: showSubfolders) {
                Label("Show Photos in Subfolders", systemImage: "list.bullet.indent")
            }
            .toggleStyle(.button)
            .help(app.settings.showSubfolders
                ? "Showing the photos in every folder beneath this one"
                : "Show the photos in every folder beneath this one too")
        }
        if visible.hasPairs {
            ToolbarItem {
                Toggle(isOn: stackPairs) {
                    Label("Stack Pairs", systemImage: "square.stack")
                }
                .toggleStyle(.button)
                .help("Show a RAW and its JPEG, or a Live Photo and its movie, as one item")
            }
        }
        ToolbarItem {
            Slider(value: $tileSize, in: 80...320) {
                Text("Thumbnail Size")
            }
            .frame(width: 110)
            .help("Thumbnail size")
        }
        ToolbarItem {
            Button {
                model.reload()
            } label: {
                Label("Reload", systemImage: "arrow.clockwise")
            }
            .keyboardShortcut("r")
            .disabled(model.phase == .loading)
            .help(model.showsSubfolders ? "Read this folder and the folders in it again" : "Read this folder again")
        }
        ToolbarItem {
            Button {
                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: model.folder.path(percentEncoded: false))
            } label: {
                Label("Show in Finder", systemImage: "folder")
            }
            .disabled(model.phase == .offline)
            .help("Open this folder in the Finder")
        }
    }

    /// Remembered for every card and folder, so it lives in the settings.
    private var stackPairs: Binding<Bool> {
        Binding(get: { app.settings.stackPairs }, set: { app.settings.stackPairs = $0 })
    }

    private var showSubfolders: Binding<Bool> {
        Binding(get: { app.settings.showSubfolders }, set: { app.settings.showSubfolders = $0 })
    }
}

/// One folder's pictures: whole, in rows that fill the width, or cropped to a grid of squares.
///
/// A view of its own, so that it's drawn again only when something it shows changes — its
/// own pictures' shapes, the width, the size — and not for every other section in a walk.
/// Its body is a `ForEach` of rows, which the lazy stack it's in makes as they're scrolled to.
private struct SectionPictures: View {
    let model: LocationModel
    let section: FolderSection
    let width: Double
    let height: Double
    let square: Bool
    let highlighted: String?
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Between pictures, across and down.
    static let gap = 4.0
    static let margin = 16.0

    var body: some View {
        let family = app.photos.importer.family
        if square {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: height), spacing: Self.gap)], spacing: Self.gap) {
                ForEach(Array(section.items.enumerated()), id: \.element.id) { index, item in
                    tile(item, at: index, family: family)
                        .aspectRatio(1, contentMode: .fit)
                        .modifier(ScrollingIntoView(reduceMotion: reduceMotion))
                }
            }
            .padding(.horizontal, Self.margin)
            .padding(.top, 10)
            .padding(.bottom, 28)
        } else {
            // A row at a time, so only the rows on screen are made.
            let rows = section.layout.rows(
                of: section.items, width: width - 2 * Self.margin, height: height, spacing: Self.gap
            )
            ForEach(rows) { row in
                HStack(spacing: Self.gap) {
                    ForEach(row.range, id: \.self) { index in
                        tile(section.items[index], at: index, family: family)
                            .frame(width: row.widths[index - row.range.lowerBound], height: row.height)
                    }
                }
                // A row's pictures come into view together, so they rise together: one
                // effect for the row costs a fifth of one for each picture, every frame.
                .modifier(ScrollingIntoView(reduceMotion: reduceMotion))
                .padding(.horizontal, Self.margin)
                .padding(.top, row.isFirst ? 10 : 0)
                .padding(.bottom, row.isLast ? 28 : Self.gap)
                .id(row.id)
            }
        }
    }

    private func tile(_ item: FolderItem, at index: Int, family: ExportFamily) -> some View {
        FolderItemTile(
            item: item,
            isHighlighted: item.id == highlighted,
            exports: exports(of: item, in: family),
            onAspect: { [layout = section.layout] in model.learnAspect($0, of: item, at: index, in: layout) },
            preview: .viewer
        ) {
            model.view(item.id)
        }
        .overlay { ViewerSelectionRing(model: model, id: item.id, space: LocationView.space) }
        .id(item.id)
        .onTapGesture { model.click(item.id) }
        // A double click picks it as its first click does, then shows it.
        .simultaneousGesture(TapGesture(count: 2).onEnded { model.view(item.id) })
        .dragsOut(thumbnail: item.thumbnailFile) { try model.handout(item.id) }
        .contextMenu {
            Button("View") { model.view(item.id) }
            Button("Quick Look") { model.previewURL = item.previewFile.url }
            Button("Copy") { app.handout.copy { try model.handout(item.id) } }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(item.files.map(\.url)) }
            // A scan: a still that isn't a RAW. The picture inside its border is turned into
            // a new file beside it.
            if item.files.count == 1, item.previewFile.kind == .image {
                Divider()
                Button("Straighten…") { model.straightening = item.previewFile }
            }
        }
    }

    /// The exports in iCloud Photos made from any of an item's files: a pair's RAF or its JPEG.
    private func exports(of item: FolderItem, in family: ExportFamily) -> [String] {
        guard item.files.count > 1 else { return item.files.first.map { family.exports(ofFile: $0.url) } ?? [] }
        var seen = Set<String>()
        return item.files.flatMap { family.exports(ofFile: $0.url) }.filter { seen.insert($0).inserted }
    }
}

/// Pictures fade in, rising into place, as they're scrolled into view; with Reduce Motion
/// they only fade.
struct ScrollingIntoView: ViewModifier {
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        content.scrollTransition(.animated(.smooth(duration: 0.45)).threshold(.visible(0.2))) { [reduceMotion] content, phase in
            content
                .opacity(phase.isIdentity ? 1 : 0)
                .scaleEffect(phase.isIdentity || reduceMotion ? 1 : 0.94)
                .offset(y: phase.isIdentity || reduceMotion ? 0 : phase.value * 24)
        }
    }
}

/// A folder's heading, with a rule under it: its date or name, where it is, how many photos
/// and videos it has, and the way into it.
struct FolderSectionHeader<Accessory: View>: View {
    let title: String
    let path: String?
    let photos: Int
    let videos: Int
    let isOpenFolder: Bool
    let open: () -> Void
    /// After the heading: a film roll's details, in Locations.
    @ViewBuilder var accessory: Accessory

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.title3.weight(.semibold))
                    if let path {
                        Text(path)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .truncationMode(.head)
                    }
                }
                .lineLimit(1)
                Spacer()
                accessory
                count
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                if !isOpenFolder {
                    Button("Open Folder", action: open)
                        .buttonStyle(.link)
                        .help("Open \(path.map { "\($0) › " } ?? "")\(title)")
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 9)
            Divider()
        }
        .background(.bar)
    }

    private var count: Text {
        switch (photos, videos) {
        case (_, 0): Text("^[\(photos) photo](inflect: true)")
        case (0, _): Text("^[\(videos) video](inflect: true)")
        default: Text("^[\(photos) photo](inflect: true), ^[\(videos) video](inflect: true)")
        }
    }
}

extension FolderSectionHeader where Accessory == EmptyView {
    init(title: String, path: String?, photos: Int, videos: Int, isOpenFolder: Bool, open: @escaping () -> Void) {
        self.init(title: title, path: path, photos: photos, videos: videos, isOpenFolder: isOpenFolder, open: open) {
            EmptyView()
        }
    }
}

extension FolderDate {
    /// `Thursday 25 September 2026`, the way the iCloud Photos view names a day;
    /// `September 2026`; `2026`.
    var title: String {
        let calendar = Calendar(identifier: .gregorian)
        switch self {
        case .day(let year, let month, let day):
            let date = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))
            return date?.formatted(.dateTime.weekday(.wide).day().month(.wide).year()) ?? String(year)
        case .month(let year, let month):
            let date = calendar.date(from: DateComponents(year: year, month: month, day: 1, hour: 12))
            return date?.formatted(.dateTime.month(.wide).year()) ?? String(year)
        case .year(let year):
            return String(year)
        }
    }
}

/// What a walk has found so far. Over a network share a whole archive takes minutes.
struct WalkProgress: View {
    let items: Int
    let folders: Int

    var body: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text("Reading… ^[\(items) item](inflect: true) in ^[\(folders) folder](inflect: true) so far")
                .monospacedDigit()
            Spacer()
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .background(.bar)
    }
}

/// Where the open folder is, from the location's root down. Each step goes back there.
struct PathBar: View {
    let model: LocationModel

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(Array(model.trail.enumerated()), id: \.offset) { index, url in
                    if index > 0 {
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    let label = Label(
                        index == 0 ? model.location.name : url.lastPathComponent,
                        systemImage: index == 0 ? model.location.symbol : "folder"
                    )
                    if index == model.trail.count - 1 {
                        label.fontWeight(.semibold)
                    } else {
                        Button { model.go(to: index) } label: { label }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .font(.callout)
            .lineLimit(1)
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
        }
        .background(.bar)
    }
}

/// A folder inside the open one. Clicking it goes in.
struct FolderTile: View {
    let url: URL
    let size: Double
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(.quaternary)
                    Image(systemName: "folder.fill")
                        .font(.system(size: size * 0.28))
                        .foregroundStyle(.tint)
                }
                .frame(width: size, height: size * 0.8)
                VStack(alignment: .leading, spacing: 1) {
                    Text(url.lastPathComponent)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                    Text("Folder")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 2)
            }
            .frame(width: size)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(url.lastPathComponent)
        .contextMenu {
            Button("Open", action: open)
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
    }
}

/// A photo or video in a folder, or a RAW+JPEG pair of them: just the picture, filling the
/// frame it's given — a square of the grid, or its own shape in a row — the way Picasa and
/// iCloud Photos show them. Its name shows on hover.
struct FolderItemTile: View {
    let item: FolderItem
    /// Picked out: the original of an export, shown from iCloud Photos.
    var isHighlighted = false
    /// The exports in iCloud Photos made from it.
    var exports: [String] = []
    /// Its shape, width over height, once its thumbnail's here.
    var onAspect: (Double) -> Void = { _ in }
    /// More about it in its tooltip: in the library, which copy it's shown by and where
    /// the others are.
    var caption: String?
    /// The drive the file it's shown by is on, `Extreme SSD`, after its name on the hover
    /// label: in the library, where one photo can be on several.
    var source: String?
    /// Every copy's on a drive that isn't connected: shown from the cache, faded.
    var isDimmed = false
    var preview = TilePreview.quickLook
    let onPreview: () -> Void

    @State private var thumbnail: Thumbnail?
    @State private var isHovering = false

    var body: some View {
        // One already in memory is there in the first frame, with no placeholder before it.
        let shown = thumbnail ?? ThumbnailLoader.shared.cached(for: item.thumbnailFile, maxPixelSize: 640)
        Color.clear
            .overlay { decorated(picture(shown)) }
            .contentShape(.rect)
            .onHover { isHovering = $0 }
        // By the file, not its URL: a file that changed since (⌘R) is a new thumbnail.
        .task(id: item.thumbnailFile) {
            let loader = ThumbnailLoader.shared
            let asked = ContinuousClock.now
            var loaded = await loader.thumbnail(for: item.thumbnailFile, maxPixelSize: 640, keepsOnDisk: true)
            // A RAW with no usable preview: the JPEG beside it shows the same picture.
            if loaded == nil, item.previewFile != item.thumbnailFile, !Task.isCancelled {
                loaded = await loader.thumbnail(for: item.previewFile, maxPixelSize: 640, keepsOnDisk: true)
            }
            // One that had to be read fades in; one already in memory is just there.
            if ContinuousClock.now - asked > .milliseconds(30) {
                withAnimation(.easeOut(duration: 0.25)) { thumbnail = loaded }
            } else {
                thumbnail = loaded
            }
            if let loaded, loaded.height > 0 { onAspect(Double(loaded.width) / Double(loaded.height)) }
        }
        .opacity(isDimmed ? 0.5 : 1)
        .help([item.files.map(\.name).joined(separator: " + "), caption].compactMap { $0 }.joined(separator: "\n"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([item.name, item.formatLabel, source].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: Text(preview.title), onPreview)
    }

    /// Filling the frame: cropped to a square, or very nearly not at all in a row — only
    /// until a picture's own shape is known.
    private func picture(_ thumbnail: Thumbnail?) -> some View {
        Rectangle()
            .fill(.quaternary)
            .overlay {
                if let thumbnail {
                    Image(decorative: thumbnail.cgImage, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: item.isVideo ? "video" : "photo")
                        .font(.title2)
                        .foregroundStyle(.tertiary)
                }
            }
    }

    private func decorated(_ picture: some View) -> some View {
        picture
            .clipShape(.rect(cornerRadius: 3))
            .overlay {
                if isHighlighted {
                    RoundedRectangle(cornerRadius: 3)
                        .strokeBorder(Color.accentColor, lineWidth: 3)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if !exports.isEmpty {
                    ExportStack(ids: exports)
                        .padding(6)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if item.isVideo {
                    Badge(title: nil, symbol: "video.fill", tint: .secondary)
                        .padding(6)
                }
            }
            .overlay(alignment: .topLeading) {
                if isHovering {
                    HStack(spacing: 4) {
                        QuickLookButton(preview: preview, action: onPreview)
                        Text([item.name, item.formatLabel, source].compactMap { $0 }.joined(separator: " · "))
                            .font(.caption2.weight(.semibold))
                            .lineLimit(1)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                            .background(.regularMaterial, in: Capsule())
                    }
                    .padding(6)
                }
            }
    }
}

extension View {
    /// Scrolls to the picked-out item once it's been read: once, so a walk that goes on
    /// growing doesn't pull the grid back from wherever it's been scrolled. `target` is
    /// what to scroll to for it: the row it's in, when pictures are in rows. Worked out
    /// then, not again as the rows settle.
    func scrollingToHighlight(
        _ id: String?, _ proxy: ScrollViewProxy, target: @escaping (String) -> AnyHashable? = { $0 }
    ) -> some View {
        onChange(of: id, initial: true) { _, id in
            guard let id, let target = target(id) else { return }
            withAnimation { proxy.scrollTo(target, anchor: .center) }
        }
    }
}
