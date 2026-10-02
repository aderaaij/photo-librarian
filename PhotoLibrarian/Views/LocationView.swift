import AppKit
import PhotoLibrarianCore
import QuickLook
import SwiftUI

/// A folder of a location: its photos and, when subfolders are shown, those in every folder
/// beneath it, a section per folder. Otherwise its folders come first, as tiles.
struct LocationView: View {
    @Bindable var model: LocationModel
    @Environment(AppModel.self) private var app
    @AppStorage("tileSize") private var tileSize = 180.0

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
            .navigationTitle(model.location.name)
            .navigationSubtitle(subtitle(visible))
            .toolbar { toolbar(visible) }
            .quickLookPreview($model.previewURL, in: visible.previewURLs)
            .task { model.loadIfNeeded() }
            .onChange(of: app.settings.showSubfolders) { model.load() }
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
                    grid(contents, visible)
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

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: tileSize, maximum: tileSize), spacing: 16, alignment: .top)]
    }

    /// Just the open folder: its folders as tiles, then its photos.
    private func grid(_ contents: FolderContents, _ visible: LocationModel.Visible) -> some View {
        let highlighted = model.highlightedItemID(in: visible)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 20) {
                    ForEach(contents.subfolders, id: \.self) { subfolder in
                        FolderTile(url: subfolder, size: tileSize) { model.open(subfolder) }
                    }
                    ForEach(visible.sections.first?.items ?? []) { item in
                        tile(item, highlighted: highlighted)
                    }
                }
                .padding(20)
                otherFiles(visible)
            }
            .scrollingToHighlight(highlighted, proxy)
        }
    }

    /// The open folder and every folder beneath it, a section each, in tree order. The tree
    /// in the sidebar is the way around, so there are no folder tiles.
    private func sections(_ visible: LocationModel.Visible) -> some View {
        let highlighted = model.highlightedItemID(in: visible)
        return ScrollViewReader { proxy in
            ScrollView {
                sectionStack(visible, highlighted: highlighted)
            }
            .scrollingToHighlight(highlighted, proxy)
        }
    }

    private func sectionStack(_ visible: LocationModel.Visible, highlighted: String?) -> some View {
        LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
            ForEach(visible.sections) { section in
                Section {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 20) {
                        ForEach(section.items) { item in
                            tile(item, highlighted: highlighted)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 14)
                    .padding(.bottom, 24)
                } header: {
                    FolderSectionHeader(
                        title: title(of: section),
                        count: section.items.count,
                        isOpenFolder: section.id == model.folder.folderKey
                    ) {
                        model.reveal(section.folder)
                    }
                }
            }
            otherFiles(visible)
        }
    }

    /// The exports in iCloud Photos made from any of an item's files: a pair's RAF or its JPEG.
    private func exports(of item: FolderItem) -> [String] {
        let family = app.photos.importer.family
        var seen = Set<String>()
        return item.files.flatMap { family.exports(ofFile: $0.url) }.filter { seen.insert($0).inserted }
    }

    /// The folder's path from the open one: `2026 › 09 › 25`. The open folder is its name.
    private func title(of section: FolderSection) -> String {
        let open = model.folder.standardizedFileURL.pathComponents
        let path = section.folder.standardizedFileURL.pathComponents.dropFirst(open.count)
        if path.isEmpty { return model.isAtRoot ? model.location.name : model.folder.lastPathComponent }
        return path.joined(separator: " › ")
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

    private func tile(_ item: FolderItem, highlighted: String?) -> some View {
        FolderItemTile(item: item, size: tileSize, isHighlighted: item.id == highlighted, exports: exports(of: item)) {
            model.previewURL = item.previewFile.url
        }
        .id(item.id)
        .onTapGesture(count: 2) { model.previewURL = item.previewFile.url }
        .contextMenu {
            Button("Quick Look") { model.previewURL = item.previewFile.url }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(item.files.map(\.url)) }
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
            Slider(value: $tileSize, in: 120...300) {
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

/// A folder's heading when subfolders are shown: its path from the open folder, how many
/// photos it has, and the way into it.
struct FolderSectionHeader: View {
    let title: String
    let count: Int
    let isOpenFolder: Bool
    let open: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Label(title, systemImage: "folder")
                .font(.title3.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.head)
            Text("^[\(count) item](inflect: true)")
                .foregroundStyle(.secondary)
            Spacer()
            if !isOpenFolder {
                Button("Open Folder", action: open)
                    .buttonStyle(.link)
                    .help("Open \(title)")
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(.bar)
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

/// A photo or video in the open folder, or a RAW+JPEG pair of them.
struct FolderItemTile: View {
    let item: FolderItem
    let size: Double
    /// Picked out: the original of an export, shown from iCloud Photos.
    var isHighlighted = false
    /// The exports in iCloud Photos made from it.
    var exports: [String] = []
    let onPreview: () -> Void

    @State private var thumbnail: Thumbnail?
    @State private var isHovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            TilePicture(thumbnail: thumbnail, isVideo: item.isVideo, size: size)
                .overlay {
                    if isHighlighted {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.accentColor, lineWidth: 3)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if !exports.isEmpty {
                        ExportStack(ids: exports)
                            .padding(7)
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    if item.isVideo {
                        Badge(title: nil, symbol: "video.fill", tint: .secondary)
                            .padding(7)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if isHovering {
                        QuickLookButton(action: onPreview)
                            .padding(7)
                    }
                }
            VStack(alignment: .leading, spacing: 1) {
                Text(item.name)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                Text("\(item.formatLabel) · \(item.totalSize.formatted(.byteCount(style: .file)))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 2)
        }
        .frame(width: size)
        .contentShape(.rect)
        .onHover { isHovering = $0 }
        // By the file, not its URL: a file that changed since (⌘R) is a new thumbnail.
        .task(id: item.thumbnailFile) {
            let loader = ThumbnailLoader.shared
            var loaded = await loader.thumbnail(for: item.thumbnailFile, maxPixelSize: 640, keepsOnDisk: true)
            // A RAW with no usable preview: the JPEG beside it shows the same picture.
            if loaded == nil, item.previewFile != item.thumbnailFile, !Task.isCancelled {
                loaded = await loader.thumbnail(for: item.previewFile, maxPixelSize: 640, keepsOnDisk: true)
            }
            thumbnail = loaded
        }
        .help(item.files.map(\.name).joined(separator: " + "))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(item.name), \(item.formatLabel)")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: "Quick Look", onPreview)
    }
}

extension View {
    /// Scrolls to the picked-out item once it's been read: once, so a walk that goes on
    /// growing doesn't pull the grid back from wherever it's been scrolled.
    func scrollingToHighlight(_ id: String?, _ proxy: ScrollViewProxy) -> some View {
        onChange(of: id, initial: true) { _, id in
            guard let id else { return }
            withAnimation { proxy.scrollTo(id, anchor: .center) }
        }
    }
}
