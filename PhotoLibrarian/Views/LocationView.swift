import AppKit
import PhotoLibrarianCore
import QuickLook
import SwiftUI

/// One folder of a location at a time: its folders, then its photos and videos.
struct LocationView: View {
    @Bindable var model: LocationModel
    @Environment(AppModel.self) private var app
    @AppStorage("tileSize") private var tileSize = 180.0

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .top, spacing: 0) {
                if model.phase != .offline { PathBar(model: model) }
            }
            .navigationTitle(model.location.name)
            .navigationSubtitle(subtitle)
            .toolbar { toolbar }
            .quickLookPreview($model.previewURL, in: model.previewURLs)
            .task { model.loadIfNeeded() }
    }

    @ViewBuilder private var content: some View {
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
            if let contents = model.contents {
                if contents.subfolders.isEmpty && model.visibleItems.isEmpty {
                    empty(contents)
                } else {
                    grid(contents)
                }
            }
        }
    }

    private func empty(_ contents: FolderContents) -> some View {
        let description: Text = if !contents.items.isEmpty {
            Text("Nothing in \(model.folder.lastPathComponent) matches “\(model.filter.title)”.")
        } else if contents.otherFileCount > 0 {
            Text("^[\(contents.otherFileCount) file](inflect: true) here, none of them a photo or a video.")
        } else {
            Text("\(model.folder.lastPathComponent) is empty.")
        }
        return ContentUnavailableView {
            Label("No Photos Here", systemImage: "folder")
        } description: {
            description
        }
    }

    private func grid(_ contents: FolderContents) -> some View {
        ScrollView {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: tileSize, maximum: tileSize), spacing: 16, alignment: .top)],
                alignment: .leading,
                spacing: 20
            ) {
                ForEach(contents.subfolders, id: \.self) { subfolder in
                    FolderTile(url: subfolder, size: tileSize) { model.open(subfolder) }
                }
                ForEach(model.visibleItems) { item in
                    tile(item)
                }
            }
            .padding(20)
            if contents.otherFileCount > 0 {
                Text("^[\(contents.otherFileCount) other file](inflect: true) not shown")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 20)
            }
        }
    }

    private func tile(_ item: FolderItem) -> some View {
        FolderItemTile(item: item, size: tileSize) {
            model.previewURL = item.previewFile.url
        }
        .onTapGesture(count: 2) { model.previewURL = item.previewFile.url }
        .contextMenu {
            Button("Quick Look") { model.previewURL = item.previewFile.url }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(item.files.map(\.url)) }
        }
    }

    private var subtitle: Text {
        guard model.phase == .ready, let contents = model.contents else { return Text(verbatim: "") }
        var parts: [Text] = []
        if !contents.subfolders.isEmpty { parts.append(Text("^[\(contents.subfolders.count) folder](inflect: true)")) }
        if !contents.items.isEmpty { parts.append(Text("^[\(model.visibleItems.count) item](inflect: true)")) }
        guard var line = parts.first else { return Text(verbatim: "") }
        for part in parts.dropFirst() { line = Text("\(line) · \(part)") }
        return line
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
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
        if model.hasPairs {
            ToolbarItem {
                Toggle(isOn: stackPairs) {
                    Label("Stack RAW + JPEG", systemImage: "square.stack")
                }
                .toggleStyle(.button)
                .help("Stack RAW + JPEG")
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
                model.load()
            } label: {
                Label("Reload", systemImage: "arrow.clockwise")
            }
            .keyboardShortcut("r")
            .disabled(model.phase == .loading)
            .help("Read this folder again")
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
    let onPreview: () -> Void

    @State private var thumbnail: Thumbnail?
    @State private var isHovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            TilePicture(thumbnail: thumbnail, isVideo: item.isVideo, size: size)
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
        .task(id: item.thumbnailFile.url) {
            var loaded = await ThumbnailLoader.shared.thumbnail(for: item.thumbnailFile, maxPixelSize: 640)
            // A RAW with no usable preview: the JPEG beside it shows the same picture.
            if loaded == nil, item.previewFile != item.thumbnailFile, !Task.isCancelled {
                loaded = await ThumbnailLoader.shared.thumbnail(for: item.previewFile, maxPixelSize: 640)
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
