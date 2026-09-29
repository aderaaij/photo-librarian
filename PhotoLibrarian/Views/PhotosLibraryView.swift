import AppKit
import AVKit
import Photos
import PhotoLibrarianCore
import SwiftUI

/// The Photos library on this Mac, by day, newest first. With iCloud Photos on, that's
/// everything in iCloud.
struct PhotosLibraryView: View {
    @Bindable var model: PhotosLibraryModel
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
            .inspector(isPresented: $model.isInspectorShown) {
                PhotosInspector(editor: model.editor)
                    .inspectorColumnWidth(min: 260, ideal: 300, max: 420)
            }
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
            if model.days.isEmpty {
                ContentUnavailableView(
                    "No Photos",
                    systemImage: "photo.on.rectangle.angled",
                    description: Text("The Photos library on this Mac is empty.")
                )
            } else {
                grid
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
                                // By place within the day, so a new photo elsewhere doesn't
                                // rebuild every tile after it.
                                ForEach(0..<day.range.count, id: \.self) { offset in
                                    tile(day.range.lowerBound + offset)
                                }
                            }
                            .padding(.horizontal, 20)
                            .padding(.top, 14)
                            .padding(.bottom, 24)
                        } header: {
                            PhotosDayHeader(day: day)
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
        }
    }

    @ViewBuilder private func tile(_ index: Int) -> some View {
        if let asset = model.asset(at: index) {
            PhotosTile(asset: asset, size: tileSize, isSelected: model.isSelected(asset))
                .onTapGesture { model.select(index, mode: Self.selectMode) }
                // A double click selects as its first click does, then previews.
                .simultaneousGesture(TapGesture(count: 2).onEnded { model.previewIndex = index })
                .accessibilityAction { model.select(index, mode: .only) }
                .accessibilityAction(named: "Preview") { model.previewIndex = index }
                .contextMenu {
                    Button("Preview") { model.previewIndex = index }
                    Button("Show Info") {
                        if !model.isSelected(asset) { model.select(index, mode: .only) }
                        model.isInspectorShown = true
                    }
                }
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
        switch model.filter {
        case .all: return Text("^[\(model.photoCount) photo](inflect: true) · ^[\(model.videoCount) video](inflect: true)")
        case .photos: return Text("^[\(model.photoCount) photo](inflect: true)")
        case .videos: return Text("^[\(model.videoCount) video](inflect: true)")
        }
    }

    private var previewing: Binding<Bool> {
        Binding(get: { model.previewIndex != nil }, set: { if !$0 { model.previewIndex = nil } })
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

/// A day's heading: the date and how much was taken.
struct PhotosDayHeader: View {
    let day: PhotosDay

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(day.title)
                .font(.title3.weight(.semibold))
            Text("^[\(day.range.count) item](inflect: true)")
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(.bar)
    }
}

/// One asset in the grid: its thumbnail, its name, and when it was taken.
struct PhotosTile: View {
    let asset: PHAsset
    let size: Double
    var isSelected = false

    @State private var thumbnail: Thumbnail?
    /// Whose thumbnail is showing. A tile keeps its place in the grid when the library
    /// changes, so it can come to show a different asset.
    @State private var thumbnailID: String?
    @State private var details: PhotosAssetDetails?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            picture
            VStack(alignment: .leading, spacing: 1) {
                Text(details?.filename ?? " ")
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                Text([asset.timeOfDay, details?.formatLabel].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 2)
        }
        .frame(width: size)
        .contentShape(.rect)
        .task(id: PhotosImageLoader.key(for: asset, maxPixelSize: 640)) {
            if thumbnailID != asset.localIdentifier { thumbnail = nil }
            let loaded = await PhotosImageLoader.shared.thumbnail(for: asset, maxPixelSize: 640)
            guard !Task.isCancelled else { return }
            thumbnail = loaded
            thumbnailID = asset.localIdentifier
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
            if let thumbnail {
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
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 3)
        }
        .overlay(alignment: .bottomLeading) {
            PhotosBadges(asset: asset)
                .padding(7)
        }
    }

    private var accessibilityDescription: String {
        var parts = [details?.filename, details?.formatLabel].compactMap { $0 }
        if let date = asset.creationDate { parts.append(date.formatted(date: .abbreviated, time: .shortened)) }
        if asset.mediaType == .video { parts.append("video, \(asset.durationLabel)") }
        if asset.isFavorite { parts.append("favorite") }
        if let rating = asset.ratingValue, rating > 0 { parts.append("\(rating) stars") }
        return parts.joined(separator: ", ")
    }
}

/// What kind of asset a tile is, when it's not a plain photo.
struct PhotosBadges: View {
    let asset: PHAsset

    var body: some View {
        HStack(spacing: 4) {
            if asset.mediaType == .video {
                Badge(title: asset.durationLabel, symbol: "video.fill", tint: .secondary)
            }
            if asset.mediaSubtypes.contains(.photoLive) {
                Badge(title: nil, symbol: "livephoto", tint: .secondary)
                    .help("Live Photo")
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
