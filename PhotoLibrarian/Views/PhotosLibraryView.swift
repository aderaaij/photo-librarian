import AppKit
import AVKit
import Photos
import PhotoLibrarianCore
import SwiftUI

/// The Photos library on this Mac, by day, newest first. With iCloud Photos on, that's
/// everything in iCloud.
struct PhotosLibraryView: View {
    @Bindable var model: PhotosLibraryModel
    @Environment(AppModel.self) private var app
    @AppStorage("tileSize") private var tileSize = 180.0

    var body: some View {
        content
            .navigationTitle("iCloud Photos")
            .navigationSubtitle(subtitle)
            .toolbar { toolbar }
            .task { await model.start() }
            .sheet(isPresented: previewing) {
                PhotosPreview(model: model)
            }
            .sheet(isPresented: removing) {
                PhotosRemovalSheet(removal: model.removal)
            }
            .alert("Photos Didn't Remove Them", isPresented: removalFailed) {
                Button("OK") { model.removal.error = nil }
            } message: {
                Text(model.removal.error ?? "")
            }
            .inspector(isPresented: $model.isInspectorShown) {
                PhotosInspector(editor: model.editor, library: model)
                    .inspectorColumnWidth(min: 260, ideal: 300, max: 420)
            }
            .onChange(of: app.settings.copyLiveMovies) { model.importSettingsChanged() }
            .onChange(of: app.settings.copyRawOnly) { model.importSettingsChanged() }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .idle:
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .asking:
            ContentUnavailableView {
                Label("Allow Access to Photos", systemImage: "photo.badge.checkmark")
            } description: {
                Text("Photo Librarian shows your Photos library, and changes a photo's details — its caption, keywords, rating, date or location — only when you do. The photos themselves never change.")
            }
        case .denied:
            ContentUnavailableView {
                Label("No Access to Photos", systemImage: "lock")
            } description: {
                Text("Photo Librarian can show your Photos library, including everything in iCloud, once it's allowed to read it. Allow it in Privacy & Security, then open Photo Librarian again.")
            } actions: {
                Button("Open Privacy Settings…") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        case .loading:
            ProgressView("Reading the Photos library…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .ready:
            Group {
                if model.days.isEmpty && model.importFilter == .notImported {
                    ContentUnavailableView(
                        "Everything's Imported",
                        systemImage: "checkmark.circle",
                        description: Text("Every photo and video here is in the archive.")
                    )
                } else if model.days.isEmpty && model.importFilter == .exports {
                    ContentUnavailableView(
                        "No Exports Found",
                        systemImage: "slider.horizontal.3",
                        description: Text("A Lightroom export sent to the phone shows here once it's linked to the photo it was made from: importing finds them, or select photos and choose Find Lightroom Exports.")
                    )
                } else if model.days.isEmpty {
                    ContentUnavailableView(
                        "No Photos",
                        systemImage: "photo.on.rectangle.angled",
                        description: Text("The Photos library on this Mac is empty.")
                    )
                } else {
                    grid
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if app.settings.photosPrimary == nil {
                    PhotosSetupBar()
                } else {
                    PhotosImportBar(model: model)
                }
            }
        }
    }

    private var grid: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    ForEach(model.days) { day in
                        Section {
                            LazyVGrid(
                                columns: [GridItem(.adaptive(minimum: tileSize, maximum: tileSize), spacing: 16, alignment: .top)],
                                alignment: .leading,
                                spacing: 20
                            ) {
                                // By asset, so a new photo at the top of the day doesn't move
                                // every tile after it onto another asset.
                                ForEach(model.tiles(in: day)) { ref in
                                    if let asset = model.asset(at: ref.index) {
                                        tile(ref.index, asset: asset, parts: ref.parts)
                                    }
                                }
                            }
                            .padding(.horizontal, 20)
                            .padding(.top, 14)
                            .padding(.bottom, 24)
                        } header: {
                            PhotosDayHeader(
                                day: day,
                                notImported: day.notImported,
                                exports: day.exports,
                                allSelected: model.isSelected(day)
                            ) {
                                model.selectDay(day, !model.isSelected(day))
                            }
                            .equatable()
                        }
                    }
                }
                // A click between the tiles selects nothing.
                .background {
                    Color.clear
                        .contentShape(.rect)
                        .onTapGesture { model.clearSelection() }
                }
            }
            .toolbar {
                ToolbarItem {
                    Menu {
                        ForEach(model.years) { year in
                            Button(String(year.year)) { proxy.scrollTo(year.dayID, anchor: .top) }
                        }
                    } label: {
                        Label("Go to Year", systemImage: "calendar")
                    }
                    .help("Go to a year")
                }
            }
            // `reveal` selected an asset: its day comes into view.
            .onChange(of: model.scrollRequest) { _, request in
                guard let request else { return }
                withAnimation { proxy.scrollTo(request.dayID, anchor: .top) }
            }
        }
    }

    private func tile(_ index: Int, asset: PHAsset, parts: [PhotosPick.Part]) -> some View {
        PhotosTile(
            asset: asset,
            parts: parts,
            size: tileSize,
            split: !model.stacksPairs,
            selection: model.selectionState(of: asset, parts: parts),
            status: model.archiveStatus(of: asset, parts: parts),
            showOriginal: { app.showOriginal(of: asset.localIdentifier) },
            showParent: {
                if let parent = model.importer.family.parents[asset.localIdentifier] { model.reveal(parent) }
            }
        )
        // Only the tiles whose picture, selection or status changed draw again: a click
        // changes one or two of them, not every tile on screen.
        .equatable()
        .onTapGesture { model.select(index, parts: parts, mode: Self.selectMode) }
        // A double click selects as its first click does, then previews.
        .simultaneousGesture(TapGesture(count: 2).onEnded { model.previewIndex = index })
        .accessibilityAction { model.select(index, parts: parts, mode: .only) }
        .accessibilityAction(named: "Preview") { model.previewIndex = index }
        .accessibilityActions {
            if model.importer.exports[asset.localIdentifier] != nil {
                Button("Show Original") { app.showOriginal(of: asset.localIdentifier) }
            }
            if let parent = model.importer.family.parents[asset.localIdentifier] {
                Button("Show the Export It Was Made From") { model.reveal(parent) }
            }
        }
        .contextMenu {
            PhotosTileMenu(model: model, index: index, asset: asset, parts: parts)
        }
    }

    /// ⇧ extends the selection and ⌘ toggles one, as in Photos and the Finder.
    private static var selectMode: PhotosLibraryModel.SelectMode {
        let flags = NSEvent.modifierFlags
        if flags.contains(.shift) { return .extend }
        if flags.contains(.command) { return .toggle }
        return .only
    }

    private var subtitle: Text {
        guard model.phase == .ready else { return Text(verbatim: "") }
        if model.isRefreshing { return Text("Reading…") }
        let total = model.photoCount + model.videoCount
        if model.importFilter == .notImported {
            return Text("^[\(total) item](inflect: true) not imported")
        }
        if model.importFilter == .exports {
            return Text("^[\(total) export](inflect: true) of archived photos")
        }
        let counts = switch model.filter {
        case .all: Text("^[\(model.photoCount) photo](inflect: true) · ^[\(model.videoCount) video](inflect: true)")
        case .photos: Text("^[\(model.photoCount) photo](inflect: true)")
        case .videos: Text("^[\(model.videoCount) video](inflect: true)")
        }
        guard let imported = model.importedCount else { return counts }
        return Text("\(counts) · \(total - imported - model.exportCount) not imported")
    }

    private var previewing: Binding<Bool> {
        Binding(get: { model.previewIndex != nil }, set: { if !$0 { model.previewIndex = nil } })
    }

    private var removing: Binding<Bool> {
        Binding(get: { model.removal.isPresented }, set: { if !$0 { model.removal.dismiss() } })
    }

    private var removalFailed: Binding<Bool> {
        Binding(get: { model.removal.error != nil }, set: { if !$0 { model.removal.error = nil } })
    }

    private var stackPairs: Binding<Bool> {
        Binding(get: { app.settings.stackPairs }, set: { app.settings.stackPairs = $0 })
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem {
            Picker("Show", selection: $model.filter) {
                ForEach(PhotosLibraryModel.Filter.allCases) { filter in
                    Text(filter.title).tag(filter)
                }
            }
            .pickerStyle(.segmented)
            .disabled(model.phase != .ready && model.phase != .loading)
            .help("Show photos, videos or both")
        }
        ToolbarItem {
            Picker("Imported", selection: $model.importFilter) {
                ForEach(PhotosLibraryModel.ImportFilter.allCases) { filter in
                    Text(filter.title).tag(filter)
                }
            }
            .pickerStyle(.segmented)
            .disabled(model.phase != .ready && model.phase != .loading)
            .help("Show everything, only what isn't in the archive yet, or only exports of photos that are")
        }
        ToolbarItem {
            Toggle(isOn: stackPairs) {
                Label("Stack Pairs", systemImage: "square.stack")
            }
            .toggleStyle(.button)
            .help("Show a RAW and its HEIC, or a Live Photo and its movie, as one item. Unstacked, each can be picked on its own.")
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
                model.isInspectorShown.toggle()
            } label: {
                Label("Info", systemImage: "info.circle")
            }
            .keyboardShortcut("i", modifiers: .command)
            .disabled(model.phase != .ready)
            .help("Show or hide the selection's details (⌘I)")
        }
    }
}

/// A tile's context menu. Its own view, so what it works out — over the whole selection,
/// when the tile's in it — is worked out when the menu opens, not each time the tile draws.
struct PhotosTileMenu: View {
    let model: PhotosLibraryModel
    let index: Int
    let asset: PHAsset
    let parts: [PhotosPick.Part]
    @Environment(AppModel.self) private var app

    var body: some View {
        let acting = model.contextPicks(asset, parts: parts)
        let importable = model.importer.importable(acting)
        let assets = Set(acting.map(\.assetID))
        Button("Preview") { model.previewIndex = index }
        Button("Show Info") {
            model.selectForContextMenu(index, parts: parts)
            model.isInspectorShown = true
        }
        if let export = model.importer.exports[asset.localIdentifier] {
            Divider()
            Button("Show Original") { app.showOriginal(of: asset.localIdentifier) }
                .help("Open the folder \(export.sourceName) is in")
            Button("Show Original in Finder") { app.showOriginalInFinder(of: asset.localIdentifier) }
        }
        Divider()
        Button(importable.isEmpty
               ? "Imported"
               : "Import ^[\(Set(importable.map(\.assetID)).count) Item](inflect: true)") {
            model.selectForContextMenu(index, parts: parts)
            model.importSelection()
        }
        .disabled(importable.isEmpty || model.importer.isBusy || !app.primaryOnline)
        Button("Find Lightroom Exports") { model.findExports(assets) }
            .disabled(model.exports.isFinding || model.exports.worthChecking(assets).isEmpty)
            .help("Read which file each was exported from, and link it to that photo when the archive has it")
        Button("Remove from iCloud…") {
            model.selectForContextMenu(index, parts: parts)
            model.removeSelectionFromPhotos()
        }
        .disabled(!assets.contains { model.importer.archive[$0] != nil })
    }
}

/// A day's heading: the date, how much was taken, and how much of it isn't imported.
struct PhotosDayHeader: View, Equatable {
    let day: PhotosDay
    let notImported: Int
    /// Exports of photos in the archive: neither imported nor waiting to be.
    var exports = 0
    let allSelected: Bool
    let toggle: () -> Void

    /// What it shows; `toggle` only ever selects this day.
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.day.id == rhs.day.id && lhs.day.range == rhs.day.range && lhs.day.date == rhs.day.date
            && lhs.notImported == rhs.notImported && lhs.exports == rhs.exports
            && lhs.allSelected == rhs.allSelected
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(day.title)
                .font(.title3.weight(.semibold))
            Text("^[\(day.range.count) item](inflect: true)")
                .foregroundStyle(.secondary)
            if notImported == 0 && exports == day.range.count {
                // Only exports, whose badges say so.
            } else if notImported == 0 {
                Label("Imported", systemImage: "checkmark")
                    .foregroundStyle(.secondary)
            } else if notImported < day.range.count {
                Text("\(notImported) not imported")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(allSelected ? "Deselect Day" : "Select Day", action: toggle)
                .buttonStyle(.link)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(.bar)
    }
}

/// Where an import from iCloud Photos would go, when that isn't set yet.
struct PhotosSetupBar: View {
    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack {
                Label("Choose an import folder in Settings to copy photos into the archive.", systemImage: "externaldrive.badge.plus")
                    .foregroundStyle(.secondary)
                Spacer()
                SettingsLink { Text("Open Settings…") }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .background(.bar)
    }
}

/// One asset in the grid — or, for a Live Photo that isn't stacked, its still or its
/// movie: the thumbnail, the name, when it was taken, and whether it's in the archive.
struct PhotosTile: View {
    let asset: PHAsset
    var parts: [PhotosPick.Part] = [.main]
    let size: Double
    /// One part of an unstacked pair, rather than the pair.
    var split = false
    var selection: ImportModel.SelectionState = .none
    var status: PhotosArchiveStatus = .notImported
    /// For an export: opens the photo it was made from.
    var showOriginal: (() -> Void)?
    /// For an export edited again: selects the export it was made from.
    var showParent: (() -> Void)?

    private var isSelected: Bool { selection != .none }
    /// Just a Live Photo's movie.
    private var isMovie: Bool { parts == [.liveMovie] }

    /// The file this tile is: the movie, the rendered picture — or for the photo itself,
    /// a pair's RAW, which is what's edited.
    private var name: String? {
        if isMovie { return details?.movieFilename }
        if parts == [.rendered] { return details?.renderedFilename }
        return details?.rawFilename ?? details?.filename
    }

    @State private var thumbnail: Thumbnail?
    @State private var details: PhotosAssetDetails?
    @Environment(\.displayScale) private var displayScale

    /// Pixels enough for the picture as it's drawn, in a few steps so a thumbnail made
    /// for one size serves the sizes near it: 640 for every size was twice what the
    /// default size shows, and so half as many fitted in memory.
    private var pixelSize: Int {
        let needed = (size - 16) * max(displayScale, 1)
        return [256, 384, 512].first { Double($0) >= needed } ?? 640
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            picture
            VStack(alignment: .leading, spacing: 1) {
                Text(name ?? " ")
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                Text([asset.timeOfDay, formatLabel].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 2)
        }
        .frame(width: size)
        .contentShape(.rect)
        // A tile is always the same asset (`PhotosTileRef`): the picture it has stays up
        // while one for an edit, or for a new size, is read.
        .task(id: PhotosImageLoader.key(for: asset, maxPixelSize: pixelSize)) {
            let loaded = await PhotosImageLoader.shared.thumbnail(for: asset, maxPixelSize: pixelSize)
            guard !Task.isCancelled else { return }
            thumbnail = loaded
        }
        .task(id: asset.localIdentifier) {
            details = nil
            details = await PhotosImageLoader.shared.details(for: asset)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityDescription)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var picture: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(.quaternary)
            if let thumbnail = thumbnail ?? PhotosImageLoader.shared.cached(for: asset, maxPixelSize: pixelSize) {
                Image(decorative: thumbnail.cgImage, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .clipShape(.rect(cornerRadius: 3))
                    .padding(8)
            } else {
                Image(systemName: asset.mediaType == .video ? "video" : "photo")
                    .font(.title2)
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(width: size, height: size * 0.8)
        .overlay {
            // Dashed when only part of a stacked Live Photo is picked.
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    isSelected ? Color.accentColor : .clear,
                    style: StrokeStyle(lineWidth: 3, dash: selection == .some ? [7, 5] : [])
                )
        }
        .overlay(alignment: .topLeading) {
            PhotosArchiveBadge(status: status, showOriginal: showOriginal, showParent: showParent)
                .padding(7)
        }
        .overlay(alignment: .bottomLeading) {
            if isMovie {
                Badge(title: "Live Movie", symbol: "livephoto.play", tint: .secondary)
                    .padding(7)
            } else {
                PhotosBadges(asset: asset, withMovie: parts.contains(.liveMovie))
                    .padding(7)
            }
        }
    }

    /// What's copied: a stacked RAW pair says when its rendered picture isn't.
    private var formatLabel: String? {
        let ext = { (name: String?) in name.map { ($0 as NSString).pathExtension.uppercased() } }
        if isMovie || parts == [.rendered] || (split && details?.rawFilename != nil) { return ext(name) }
        guard var label = details?.formatLabel else { return nil }
        if let raw = details?.rawFilename, let rendered = details?.renderedFilename, !parts.contains(.rendered) {
            label = "\(ext(raw) ?? "RAW") · \(ext(rendered) ?? "rendered") not copied"
        }
        guard parts.contains(.liveMovie), let movie = details?.movieFilename else { return label }
        return "\(label) + \(ext(movie) ?? "MOV")"
    }

    private var accessibilityDescription: String {
        var parts = [name, formatLabel].compactMap { $0 }
        if isMovie { parts.append("Live Photo movie") }
        if let date = asset.creationDate { parts.append(date.formatted(date: .abbreviated, time: .shortened)) }
        if asset.mediaType == .video { parts.append("video, \(asset.durationLabel)") }
        if asset.isFavorite { parts.append("favorite") }
        if let rating = asset.ratingValue, rating > 0 { parts.append("\(rating) stars") }
        switch status {
        case .notImported: break
        case .export(let source, let parent):
            parts.append(parent.map { "exported from \(source), edited again from \($0)" } ?? "exported from \(source)")
        case .partial: parts.append("partly imported")
        case .imported: parts.append("imported")
        case .waitingForBackup: parts.append("imported, backup waiting")
        case .onBothDrives: parts.append("imported and on both drives")
        }
        if selection == .some { parts.append("partly picked") }
        return parts.joined(separator: ", ")
    }
}

extension PhotosTile: Equatable {
    /// Whether anything it shows changed. The closures only ever act on this asset, so
    /// they're left out; another fetch's copy of the asset counts as the same when what the
    /// tile shows of it is.
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.parts == rhs.parts && lhs.size == rhs.size && lhs.split == rhs.split
            && lhs.selection == rhs.selection && lhs.status == rhs.status
            && (lhs.asset === rhs.asset || lhs.asset.showsTheSame(as: rhs.asset))
    }
}

extension PHAsset {
    /// Whether a tile would show this the way it shows `other`.
    fileprivate func showsTheSame(as other: PHAsset) -> Bool {
        localIdentifier == other.localIdentifier && modificationDate == other.modificationDate
            && creationDate == other.creationDate && isFavorite == other.isFavorite
            && mediaType == other.mediaType && mediaSubtypes == other.mediaSubtypes
            && duration == other.duration && ratingValue == other.ratingValue
    }
}

/// Whether a tile is in the archive, and how safely — or, for an export, which photo of
/// the archive it was made from, a click away.
struct PhotosArchiveBadge: View {
    let status: PhotosArchiveStatus
    var showOriginal: (() -> Void)?
    var showParent: (() -> Void)?

    var body: some View {
        switch status {
        case .notImported:
            EmptyView()
        case .export(let source, let parent):
            VStack(alignment: .leading, spacing: 3) {
                Button {
                    showOriginal?()
                } label: {
                    Badge(title: source, symbol: "link", tint: .secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .help("Exported from \(source). Click to show it in the archive.")
                if let parent {
                    Button {
                        showParent?()
                    } label: {
                        Badge(title: parent, symbol: "arrow.turn.down.right", tint: .secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .buttonStyle(.plain)
                    .pointerStyle(.link)
                    .help("Edited again from \(parent), which is in iCloud Photos too. Click to select it.")
                }
            }
        case .partial:
            Badge(title: "Partly Imported", symbol: "circle.lefthalf.filled", tint: .orange)
                .help("Part of it is in the archive, but not its RAW or its Live Photo movie")
        case .imported:
            Badge(title: "Imported", symbol: "checkmark", tint: .secondary)
                .help("In the archive, with no backup copy")
        case .waitingForBackup:
            Badge(title: "Imported", symbol: "clock", tint: .orange)
                .help("In the archive; its backup copy is waiting for the backup drive")
        case .onBothDrives:
            Badge(title: "Imported", symbol: "checkmark.shield.fill", tint: .green)
                .help("In the archive and verified on both drives")
        }
    }
}

/// What kind of asset a tile is, when it's not a plain photo.
struct PhotosBadges: View {
    let asset: PHAsset
    /// A Live Photo stacked with the movie that's imported with it.
    var withMovie = false

    var body: some View {
        HStack(spacing: 4) {
            if asset.mediaType == .video {
                Badge(title: asset.durationLabel, symbol: "video.fill", tint: .secondary)
            }
            if asset.mediaSubtypes.contains(.photoLive) {
                Badge(title: nil, symbol: withMovie ? "square.stack" : "livephoto", tint: .secondary)
                    .help(withMovie ? "Live Photo, stacked with its movie" : "Live Photo")
            }
            if asset.isFavorite {
                Badge(title: nil, symbol: "heart.fill", tint: .pink)
                    .help("Favorite")
            }
            if let rating = asset.ratingValue, rating > 0 {
                Badge(title: "\(rating)", symbol: "star.fill", tint: .secondary)
                    .help("Rated ^[\(rating) star](inflect: true)")
            }
        }
    }
}

/// One asset, large. The arrow keys step through the grid.
struct PhotosPreview: View {
    @Bindable var model: PhotosLibraryModel
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            if let index = model.previewIndex, let asset = model.asset(at: index) {
                PhotosPreviewContent(asset: asset)
                    .id(asset.localIdentifier)
                Divider()
                footer(asset, index: index)
            }
        }
        .frame(minWidth: 720, idealWidth: 1100, minHeight: 520, idealHeight: 800)
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress(.leftArrow) { step(-1) }
        .onKeyPress(.rightArrow) { step(1) }
        .onKeyPress(.space) {
            dismiss()
            return .handled
        }
    }

    private func footer(_ asset: PHAsset, index: Int) -> some View {
        HStack(spacing: 12) {
            ControlGroup {
                Button { _ = step(-1) } label: { Label("Previous", systemImage: "chevron.left") }
                    .disabled(index == 0)
                Button { _ = step(1) } label: { Label("Next", systemImage: "chevron.right") }
                    .disabled(index + 1 >= (model.assets?.count ?? 0))
            }
            .fixedSize()
            PhotosPreviewCaption(asset: asset)
            Spacer()
            Button("Done") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .padding(12)
    }

    private func step(_ delta: Int) -> KeyPress.Result {
        guard let index = model.previewIndex, let count = model.assets?.count else { return .ignored }
        let next = index + delta
        if next >= 0 && next < count { model.previewIndex = next }
        return .handled
    }
}

struct PhotosPreviewCaption: View {
    let asset: PHAsset
    @State private var details: PhotosAssetDetails?

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(details?.filename ?? " ")
                .font(.headline)
            Text(line)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .task(id: asset.localIdentifier) {
            details = await PhotosImageLoader.shared.details(for: asset)
        }
    }

    private var line: String {
        var parts: [String] = []
        if let date = asset.creationDate { parts.append(date.formatted(date: .complete, time: .shortened)) }
        parts.append("\(asset.pixelWidth) × \(asset.pixelHeight)")
        if let format = details?.formatLabel { parts.append(format) }
        if asset.mediaType == .video { parts.append(asset.durationLabel) }
        return parts.joined(separator: " · ")
    }
}

/// The picture or the video itself. What's on the Mac shows at once; the full-size version
/// follows, from iCloud if it's only there.
struct PhotosPreviewContent: View {
    let asset: PHAsset

    @State private var image: Thumbnail?
    @State private var player: AVPlayer?
    @State private var isLoading = true

    var body: some View {
        ZStack {
            if let player {
                PlayerView(player: player)
            } else if let image {
                Image(decorative: image.cgImage, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .padding(12)
            }
            if isLoading {
                ProgressView()
                    .padding(12)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            image = await PhotosImageLoader.shared.thumbnail(for: asset, maxPixelSize: 640)
            if asset.mediaType == .video {
                if let url = await PhotosImageLoader.videoURL(for: asset) {
                    guard !Task.isCancelled else { return }
                    let player = AVPlayer(url: url)
                    self.player = player
                    player.play()
                } else {
                    Log.photos.error("No file to play for video \(asset.localIdentifier, privacy: .public)")
                }
            } else if let large = await PhotosImageLoader.image(for: asset, maxPixelSize: 2560) {
                image = large
            }
            isLoading = false
        }
        .onDisappear { player?.pause() }
    }
}

/// AppKit's player, rather than SwiftUI's `VideoPlayer`. `VideoPlayer` subclasses
/// `AVPlayerView` without linking AVKit itself, so in an app that uses nothing else from
/// AVKit the linker leaves AVKit out, and the first video opened crashes: "failed to
/// demangle superclass of VideoPlayerView from mangled name 'So12AVPlayerViewC'".
struct PlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }
}

extension PHAsset {
    /// "14:05", on this Mac's clock.
    fileprivate var timeOfDay: String? {
        guard let creationDate else { return nil }
        let parts = Calendar.current.dateComponents([.hour, .minute], from: creationDate)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    /// Its star rating, 0 for none. Ratings need macOS 27.
    fileprivate var ratingValue: Int? {
        if #available(macOS 27, *) { rating.rawValue } else { nil }
    }

    fileprivate var durationLabel: String {
        Duration.seconds(duration.rounded()).formatted(.time(pattern: duration >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }
}
