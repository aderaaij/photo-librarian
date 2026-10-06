import AppKit
import AVKit
import PhotoLibrarianCore
import SwiftUI

/// A photo from All Photos, large, over the grid — in the window, not a panel of its own.
/// The arrow keys and a sideways swipe step through the grid's order, a click zooms to 100%
/// where it's clicked, and Escape or Space goes back to the grid, at the photo it was on.
/// It opens out of the photo's tile and closes back into it.
struct PhotoViewer: View {
    let model: LibraryModel
    @AppStorage("viewerShowsFilmstrip") private var showsFilmstrip = true
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focused: Bool
    /// The viewer's own frame and its photo's, in All Photos' space.
    @State private var frame: CGRect = .zero
    @State private var photoArea: CGRect = .zero
    /// Out of its tile and in place. The backdrop and the bars fade in with it.
    @State private var expanded = false
    /// The tile it comes out of or goes back into, in the viewer's own space; nil to fade.
    @State private var tile: CGRect?
    /// The photo's a picture moving, drawn by SwiftUI, rather than the zooming view.
    @State private var isMoving = true
    @State private var started = false

    static let backdrop = Color(white: 0.09)

    var body: some View {
        let entry = model.selected.flatMap { model.entry($0) }
        ZStack {
            Self.backdrop
                .opacity(expanded ? 1 : 0)
            if let entry {
                VStack(spacing: 0) {
                    ViewerPhoto(model: model, entry: entry, edge: edge, onStep: step)
                        .id(entry.tile.id)
                        .opacity(isMoving ? 0 : 1)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(LibraryView.space)) } action: {
                            photoArea = $0
                        }
                    VStack(spacing: 0) {
                        Divider()
                        ViewerCaption(model: model, entry: entry)
                        if showsFilmstrip {
                            Filmstrip(model: model, position: entry.position) { model.select($0) }
                        }
                    }
                    .opacity(expanded ? 1 : 0)
                }
                if isMoving, started {
                    hero(entry)
                }
            }
        }
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(entry.map { "\($0.item.name), \($0.position + 1) of \(model.visible.order.count)" } ?? "")
        .accessibilityAction(named: "Next Photo") { _ = step(1) }
        .accessibilityAction(named: "Previous Photo") { _ = step(-1) }
        .accessibilityAction(named: "Zoom") { model.toggleZoom() }
        .accessibilityAction(.escape) { model.leaveViewer() }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(LibraryView.space)) } action: { frame = $0 }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(.leftArrow) { step(-1) }
        .onKeyPress(.rightArrow) { step(1) }
        .onKeyPress(.escape) { leave() }
        .onKeyPress(.space) { leave() }
        .onKeyPress(characters: CharacterSet(charactersIn: "gGzZ")) { press in
            guard press.modifiers.isDisjoint(with: [.command, .option, .control]) else { return .ignored }
            if press.characters.lowercased() == "z" {
                model.toggleZoom()
                return .handled
            }
            return leave()
        }
        .task { await open() }
        .onChange(of: model.isLeavingViewer) { _, leaving in
            if leaving { Task { await close() } }
        }
        .onChange(of: model.selected, initial: true) { readAhead() }
        .onChange(of: edge) { readAhead() }
    }

    // MARK: Opening and closing

    private func open() async {
        // Let the tile that's just been picked say where it is.
        await Task.yield()
        await Task.yield()
        tile = reduceMotion ? nil : visibleTile()
        started = true
        focused = true
        try? await Task.sleep(for: .milliseconds(16))
        withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .smooth(duration: 0.3)) {
            expanded = true
        } completion: {
            isMoving = false
        }
    }

    private func close() async {
        isMoving = true
        // The grid's kept its tile in sight as the viewer stepped: it says where it is now.
        await Task.yield()
        tile = reduceMotion ? nil : visibleTile()
        withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .smooth(duration: 0.28)) {
            expanded = false
        } completion: {
            model.viewerClosed()
        }
    }

    /// The selected item's tile in the viewer's space, when enough of it's in sight to come
    /// out of and go back into.
    private func visibleTile() -> CGRect? {
        guard let rect = model.selectedFrame, frame.width > 0 else { return nil }
        let shown = rect.intersection(frame)
        guard !shown.isNull, shown.width >= rect.width / 2, shown.height >= rect.height / 2 else { return nil }
        return rect.offsetBy(dx: -frame.minX, dy: -frame.minY)
    }

    /// The photo on its way between its tile and its place: cropped as the tile crops it,
    /// whole once it's there.
    private func hero(_ entry: LibraryEntry) -> some View {
        let fitted = fittedRect(entry)
        let rect = expanded
            ? fitted
            : tile ?? fitted.insetBy(dx: fitted.width * 0.04, dy: fitted.height * 0.04)
        return Rectangle()
            .fill(.quaternary)
            .overlay {
                if let picture = heroPicture(entry) {
                    Image(decorative: picture.cgImage, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                }
            }
            .frame(width: max(rect.width, 1), height: max(rect.height, 1))
            .clipShape(.rect(cornerRadius: expanded ? 0 : 3))
            .position(x: rect.midX, y: rect.midY)
            .opacity(expanded || tile != nil ? 1 : 0)
            .allowsHitTesting(false)
    }

    private func heroPicture(_ entry: LibraryEntry) -> Thumbnail? {
        edge.flatMap { ViewerImages.shared.cached(entry.file, edge: $0) }
            ?? ThumbnailLoader.shared.cached(for: entry.tile.thumbnailFile, maxPixelSize: 640)
            ?? ThumbnailLoader.shared.cached(for: entry.tile.previewFile, maxPixelSize: 640)
    }

    /// Where the zooming view shows the photo fitted, in the viewer's space.
    private func fittedRect(_ entry: LibraryEntry) -> CGRect {
        let area = photoArea.offsetBy(dx: -frame.minX, dy: -frame.minY)
            .insetBy(dx: ZoomableImage.padding, dy: ZoomableImage.padding)
        let size = entry.pixelSize ?? heroPicture(entry).map { CGSize(width: $0.width, height: $0.height) }
            ?? CGSize(width: 3, height: 2)
        guard area.width > 0, area.height > 0, size.width > 0, size.height > 0 else { return area }
        let scale = min(area.width / size.width, area.height / size.height)
        let fitted = CGSize(width: size.width * scale, height: size.height * scale)
        return CGRect(
            x: area.midX - fitted.width / 2, y: area.midY - fitted.height / 2,
            width: fitted.width, height: fitted.height
        )
    }

    // MARK: Stepping

    private func step(_ delta: Int) -> KeyPress.Result {
        guard !model.isLeavingViewer else { return .handled }
        model.step(delta)
        return .handled
    }

    private func leave() -> KeyPress.Result {
        model.leaveViewer()
        return .handled
    }

    /// The long edge, in pixels, the photo's read at: the space it has. Nil until the space
    /// is known, so nothing's read at a size that's never shown.
    private var edge: Int? {
        guard photoArea.width > 0, photoArea.height > 0 else { return nil }
        return ViewerImages.edge(for: max(photoArea.width, photoArea.height) * displayScale)
    }

    /// The photo after this one first, then the one before, then the next again: the way
    /// people step through.
    private func readAhead() {
        guard let edge, let position = model.selectedPlace?.position else { return }
        let files = [1, -1, 2].compactMap { model.entry(at: position + $0) }
            .filter { !$0.isOffline && !$0.tile.isVideo }
            .map(\.file)
        ViewerImages.shared.readAhead(files, edge: edge)
    }
}

extension LibraryEntry {
    /// The file the viewer shows: a pair's JPEG, which looks the way the camera showed it.
    var file: CardFile { tile.previewFile }

    /// That file's size in pixels, upright, as its headers said.
    var pixelSize: CGSize? {
        guard let index = tile.files.firstIndex(of: file), item.parts.indices.contains(index) else { return nil }
        let content = item.parts[index].content
        guard let width = content.width, let height = content.height, width > 0, height > 0 else { return nil }
        return CGSize(width: width, height: height)
    }
}

/// One photo or video in the viewer. What's at hand shows at once — the grid's thumbnail —
/// then the picture at the size it's shown, and, zoomed in, every pixel of it.
private struct ViewerPhoto: View {
    let model: LibraryModel
    let entry: LibraryEntry
    let edge: Int?
    let onStep: (Int) -> KeyPress.Result
    @State private var zoom = ZoomState()
    @State private var picture: Thumbnail?
    @State private var whole: CGSize?
    @State private var isReadingWhole = false
    @State private var player: AVPlayer?

    var body: some View {
        ZStack {
            if entry.isOffline {
                offline
            } else if entry.tile.isVideo {
                if let player {
                    PlayerView(player: player)
                }
            } else {
                ZoomableImage(picture: picture, pixelSize: pixelSize, zoom: zoom) { _ = onStep($0) }
            }
        }
        .overlay(alignment: .topTrailing) {
            if isReadingWhole, zoom.isZoomed {
                ProgressView()
                    .controlSize(.small)
                    .padding(8)
                    .background(.regularMaterial, in: Circle())
                    .padding(12)
                    .help("Reading every pixel")
            }
        }
        .task(id: edge) { await load() }
        .task(id: zoom.isZoomed) { await loadWhole() }
        .onAppear { model.isZoomed = false }
        .onChange(of: zoom.isZoomed) { _, zoomed in model.isZoomed = zoomed }
        .onChange(of: model.zoomRequests) { zoom.toggle() }
        .onDisappear { player?.pause() }
    }

    private var offline: some View {
        ZStack(alignment: .bottom) {
            if let picture {
                Image(decorative: picture.cgImage, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .padding(ZoomableImage.padding)
            }
            Label("Its drive isn't connected: this is its thumbnail", systemImage: "externaldrive.badge.xmark")
                .font(.callout)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.regularMaterial, in: Capsule())
                .padding(16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The whole photo's size once it's been read; before that, what its headers said.
    private var pixelSize: CGSize {
        whole ?? entry.pixelSize ?? picture.map { CGSize(width: $0.width, height: $0.height) } ?? CGSize(width: 3, height: 2)
    }

    private func load() async {
        let file = entry.file
        if picture == nil {
            picture = edge.flatMap { ViewerImages.shared.cached(file, edge: $0) }
                ?? ThumbnailLoader.shared.cached(for: entry.tile.thumbnailFile, maxPixelSize: 640)
        }
        if picture == nil {
            var thumbnail = await ThumbnailLoader.shared.thumbnail(
                for: entry.tile.thumbnailFile, maxPixelSize: 640, keepsOnDisk: true
            )
            // A RAW with no usable preview: the JPEG beside it shows the same picture.
            if thumbnail == nil, entry.tile.previewFile != entry.tile.thumbnailFile {
                thumbnail = await ThumbnailLoader.shared.thumbnail(
                    for: entry.tile.previewFile, maxPixelSize: 640, keepsOnDisk: true
                )
            }
            if let thumbnail { show(thumbnail) }
        }
        guard !entry.isOffline, !Task.isCancelled else { return }
        if entry.tile.isVideo {
            if player == nil {
                let player = AVPlayer(url: file.url)
                self.player = player
                player.play()
            }
        } else if let edge {
            let asked = ContinuousClock.now
            let ready = ViewerImages.shared.cached(file, edge: edge) != nil
            if let screen = await ViewerImages.shared.image(file, edge: edge) {
                show(screen)
                Log.library.debug("viewer: \(file.name, privacy: .public) at \(screen.width)×\(screen.height) \(ready ? "read ahead" : "read", privacy: .public) in \(ContinuousClock.now - asked, privacy: .public)")
            }
        }
    }

    private func loadWhole() async {
        guard zoom.isZoomed, whole == nil, !entry.isOffline, !entry.tile.isVideo else { return }
        isReadingWhole = true
        let asked = ContinuousClock.now
        let full = await ViewerImages.shared.fullSize(entry.file)
        isReadingWhole = false
        if let full {
            Log.library.debug("viewer: \(entry.file.name, privacy: .public) whole, \(full.width)×\(full.height), in \(ContinuousClock.now - asked, privacy: .public)")
            whole = CGSize(width: full.width, height: full.height)
            show(full)
        }
    }

    /// A bigger picture than the one shown replaces it; a smaller one never does.
    private func show(_ new: Thumbnail) {
        if let picture, picture.width * picture.height >= new.width * new.height { return }
        picture = new
    }
}

/// What the photo is, under it: its name, when it was taken and with what, where it's
/// shown from, what Lightroom says, and where it is in the grid.
private struct ViewerCaption: View {
    let model: LibraryModel
    let entry: LibraryEntry

    var body: some View {
        let item = entry.item
        let whereabouts = model.whereabouts(of: item, shown: entry.tile)
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(item.name)
                        .font(.headline)
                    Text(item.formatLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text(details(item, drive: whereabouts.drive))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(whereabouts.detail)
            }
            Spacer(minLength: 12)
            if let lightroom = item.lightroom {
                LightroomMarks(photo: lightroom)
            }
            Text("\((entry.position + 1).formatted()) of \(model.visible.order.count.formatted())")
                .font(.callout)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    /// `Saturday 27 September 2026 at 14:05 · X-T4 · XF23mmF2 R WR · 23 mm f/2 1/250 s ISO 160 · Extreme SSD`
    private func details(_ item: LibraryItem, drive: String?) -> String {
        var parts: [String] = []
        let capture = item.capture
        let components = DateComponents(
            year: capture.year, month: capture.month, day: capture.day,
            hour: capture.hour, minute: capture.minute, second: capture.second
        )
        if let date = Calendar.current.date(from: components) {
            parts.append(date.formatted(date: .complete, time: .shortened))
        }
        if let camera = item.camera { parts.append(camera) }
        if let lens = item.lens { parts.append(lens) }
        let shown = item.parts.first { $0.kind == .image }?.content ?? item.parts[0].content
        let exposure = Self.exposure(shown)
        if !exposure.isEmpty { parts.append(exposure) }
        if let drive { parts.append(drive) }
        return parts.joined(separator: " · ")
    }

    /// `23 mm f/2 1/250 s ISO 160`, with whatever the headers said.
    static func exposure(_ content: IndexedContent) -> String {
        var parts: [String] = []
        if let focal = content.focalLength, focal > 0 { parts.append("\(Int(focal.rounded())) mm") }
        if let f = content.fNumber, f > 0 { parts.append("f/\(f.formatted(.number.precision(.fractionLength(0...1))))") }
        if let time = content.exposureTime, time > 0 {
            parts.append(time < 1 ? "1/\(Int((1 / time).rounded())) s" : "\(time.formatted(.number.precision(.fractionLength(0...1)))) s")
        }
        if let iso = content.iso, iso > 0 { parts.append("ISO \(iso)") }
        return parts.joined(separator: " ")
    }
}

/// Lightroom's flag, stars and colour label for a photo.
private struct LightroomMarks: View {
    let photo: LightroomPhoto

    var body: some View {
        HStack(spacing: 8) {
            if photo.pick == 1 {
                Image(systemName: "flag.fill")
                    .help("Flagged in Lightroom")
            } else if photo.pick == -1 {
                Image(systemName: "flag.slash")
                    .foregroundStyle(.secondary)
                    .help("Rejected in Lightroom")
            }
            if let rating = photo.rating, rating > 0 {
                Text(String(repeating: "★", count: rating))
                    .foregroundStyle(.secondary)
                    .help("^[\(rating) star](inflect: true) in Lightroom")
            }
            if let label = photo.label {
                Text(label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .font(.callout)
    }
}

/// The photos either side of the one shown, as in Lightroom's filmstrip: the one shown in
/// the middle, the rest sliding past as it steps.
private struct Filmstrip: View {
    let model: LibraryModel
    let position: Int
    let onPick: (String) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var width = 0.0

    static let cell = 54.0
    static let gap = 4.0

    var body: some View {
        // As many either side as fit, so the one shown stays in the middle.
        let fit = Int(((width - 32 + Self.gap) / (Self.cell + Self.gap)).rounded(.down))
        let half = max(0, (fit - 1) / 2)
        HStack(spacing: Self.gap) {
            ForEach(slots(half), id: \.id) { slot in
                if let entry = slot.entry {
                    FilmstripCell(entry: entry, isCurrent: slot.offset == 0)
                        .onTapGesture { onPick(entry.tile.id) }
                } else {
                    Color.clear
                        .frame(width: Self.cell, height: Self.cell)
                }
            }
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .clipped()
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: position)
        .onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
        .background(.black.opacity(0.25))
    }

    private struct Slot {
        let id: String
        let offset: Int
        let entry: LibraryEntry?
    }

    private func slots(_ half: Int) -> [Slot] {
        (-half...half).map { offset in
            if let entry = model.entry(at: position + offset) {
                Slot(id: entry.tile.id, offset: offset, entry: entry)
            } else {
                Slot(id: "nothing \(offset)", offset: offset, entry: nil)
            }
        }
    }
}

private struct FilmstripCell: View {
    let entry: LibraryEntry
    let isCurrent: Bool
    @State private var thumbnail: Thumbnail?

    var body: some View {
        let shown = thumbnail ?? ThumbnailLoader.shared.cached(for: entry.tile.thumbnailFile, maxPixelSize: 640)
        Rectangle()
            .fill(.quaternary)
            .overlay {
                if let shown {
                    Image(decorative: shown.cgImage, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                }
            }
            .frame(width: Filmstrip.cell, height: Filmstrip.cell)
            .clipShape(.rect(cornerRadius: 3))
            .overlay {
                if isCurrent {
                    RoundedRectangle(cornerRadius: 3)
                        .strokeBorder(.white, lineWidth: 2)
                }
            }
            .opacity(isCurrent ? 1 : entry.isOffline ? 0.35 : 0.65)
            .contentShape(.rect)
            .help(entry.item.name)
            .task(id: entry.tile.thumbnailFile) {
                guard shown == nil else { return }
                let loader = ThumbnailLoader.shared
                var loaded = await loader.thumbnail(for: entry.tile.thumbnailFile, maxPixelSize: 640, keepsOnDisk: true)
                if loaded == nil, entry.tile.previewFile != entry.tile.thumbnailFile, !Task.isCancelled {
                    loaded = await loader.thumbnail(for: entry.tile.previewFile, maxPixelSize: 640, keepsOnDisk: true)
                }
                thumbnail = loaded
            }
    }
}

// MARK: Zooming

/// Whether the viewer's photo is zoomed in, and the way the Z key and the toolbar reach the
/// view that zooms it.
@MainActor @Observable
final class ZoomState {
    var isZoomed = false
    @ObservationIgnored weak var view: PhotoScrollView?

    func toggle() {
        view?.toggleZoom(at: nil)
    }
}

/// The picture, zooming: AppKit's scroll view does it, as Preview's does — a pinch, a
/// click, panning with a drag or two fingers, all with the system's own feel.
struct ZoomableImage: NSViewRepresentable {
    /// Around the picture when it's fitted.
    static let padding = 12.0

    let picture: Thumbnail?
    /// The whole picture's size in pixels, upright: what 100% is.
    let pixelSize: CGSize
    let zoom: ZoomState
    let onStep: (Int) -> Void

    func makeNSView(context: Context) -> PhotoScrollView {
        let view = PhotoScrollView()
        view.onZoomChange = { [zoom] zoomed in zoom.isZoomed = zoomed }
        zoom.view = view
        return view
    }

    func updateNSView(_ view: PhotoScrollView, context: Context) {
        view.onStep = onStep
        view.show(picture?.cgImage, pixelSize: pixelSize)
    }
}

/// A scroll view that's fitted to its frame until it's zoomed in, and keeps the picture in
/// the middle while it's smaller than the frame. A click zooms to 100% where it's clicked,
/// or back out; a pinch zooms anywhere from fitted to 400%; zoomed in, the picture's dragged
/// or scrolled about. Fitted, a sideways swipe steps to the next photo or the one before.
final class PhotoScrollView: NSScrollView {
    var onZoomChange: (Bool) -> Void = { _ in }
    var onStep: (Int) -> Void = { _ in }

    private let photo = PhotoLayerView()
    private var pixelSize = CGSize.zero
    private(set) var isFitted = true
    private var dragFrom: NSPoint?
    private var isDragging = false
    private var swipe = 0.0

    init() {
        super.init(frame: .zero)
        let clip = CenteringClipView()
        clip.drawsBackground = false
        contentView = clip
        documentView = photo
        drawsBackground = false
        hasHorizontalScroller = false
        hasVerticalScroller = false
        allowsMagnification = true
        documentCursor = .zoomIn
        NotificationCenter.default.addObserver(
            self, selector: #selector(magnified), name: NSScrollView.didEndLiveMagnifyNotification, object: self
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show(_ image: CGImage?, pixelSize: CGSize) {
        photo.layer?.contents = image
        guard pixelSize.width > 0, pixelSize.height > 0, pixelSize != self.pixelSize else { return }
        let center = relativeCenter
        self.pixelSize = pixelSize
        layOut(keeping: center)
    }

    /// Zooms to 100% around `point`, in the picture's own space, or around its middle;
    /// zoomed in, back out to fitted.
    func toggleZoom(at point: CGPoint?) {
        let fit = fitMagnification
        if isFitted {
            // A picture smaller than its space is already past 100%: twice that, then.
            let target = fit < 1 ? 1 : min(fit * 2, maxMagnification)
            let bounds = photo.bounds
            let around = point.map {
                CGPoint(x: min(max($0.x, bounds.minX), bounds.maxX), y: min(max($0.y, bounds.minY), bounds.maxY))
            } ?? CGPoint(x: bounds.midX, y: bounds.midY)
            setMagnification(target, centeredAt: around)
            setFitted(false)
        } else {
            magnification = fit
            setFitted(true)
        }
    }

    // MARK: Size

    /// The picture's size at 100%: a pixel of it to a pixel of the screen.
    private var actualSize: CGSize {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        return CGSize(width: pixelSize.width / scale, height: pixelSize.height / scale)
    }

    private var fitMagnification: CGFloat {
        let size = actualSize
        guard size.width > 0, size.height > 0, bounds.width > 0, bounds.height > 0 else { return 1 }
        let padding = ZoomableImage.padding
        return min(
            max(bounds.width - 2 * padding, 1) / size.width,
            max(bounds.height - 2 * padding, 1) / size.height
        )
    }

    /// The middle of what's in sight, as a fraction of the picture: kept when it's resized.
    private var relativeCenter: CGPoint? {
        let size = photo.frame.size
        guard !isFitted, size.width > 0, size.height > 0 else { return nil }
        let visible = contentView.bounds
        return CGPoint(x: visible.midX / size.width, y: visible.midY / size.height)
    }

    private func layOut(keeping center: CGPoint?) {
        let size = actualSize
        photo.frame = CGRect(origin: .zero, size: size)
        let fit = fitMagnification
        minMagnification = min(fit, 1)
        maxMagnification = max(4, fit * 2)
        if isFitted {
            magnification = fit
        } else if let center {
            scroll(toCenter: CGPoint(x: center.x * size.width, y: center.y * size.height))
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        let fit = fitMagnification
        minMagnification = min(fit, 1)
        if isFitted { magnification = fit }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        layOut(keeping: relativeCenter)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        layOut(keeping: relativeCenter)
    }

    private func scroll(toCenter point: CGPoint) {
        let size = contentView.bounds.size
        let origin = CGPoint(x: point.x - size.width / 2, y: point.y - size.height / 2)
        contentView.scroll(to: contentView.constrainBoundsRect(CGRect(origin: origin, size: size)).origin)
        reflectScrolledClipView(contentView)
    }

    private func setFitted(_ fitted: Bool) {
        documentCursor = fitted ? .zoomIn : .openHand
        guard fitted != isFitted else { return }
        isFitted = fitted
        onZoomChange(!fitted)
    }

    /// A pinch ended: back to fitted when it's nearly there.
    @objc private func magnified() {
        let fit = fitMagnification
        if magnification < fit * 1.05 {
            magnification = fit
            setFitted(true)
        } else {
            setFitted(false)
        }
    }

    // MARK: Mouse and trackpad

    override func mouseDown(with event: NSEvent) {
        dragFrom = event.locationInWindow
        isDragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let from = dragFrom, !isFitted else { return }
        let now = event.locationInWindow
        if !isDragging {
            guard hypot(now.x - from.x, now.y - from.y) >= 3 else { return }
            isDragging = true
            NSCursor.closedHand.push()
        }
        let visible = contentView.bounds
        let origin = CGPoint(
            x: visible.minX - (now.x - from.x) / magnification,
            y: visible.minY - (now.y - from.y) / magnification
        )
        contentView.scroll(to: contentView.constrainBoundsRect(CGRect(origin: origin, size: visible.size)).origin)
        reflectScrolledClipView(contentView)
        dragFrom = now
    }

    override func mouseUp(with event: NSEvent) {
        if isDragging {
            NSCursor.pop()
        } else if dragFrom != nil, event.clickCount == 1 {
            toggleZoom(at: photo.convert(event.locationInWindow, from: nil))
        }
        dragFrom = nil
        isDragging = false
    }

    override func scrollWheel(with event: NSEvent) {
        guard isFitted else {
            super.scrollWheel(with: event)
            return
        }
        // Fitted, there's nothing to scroll: a sideways swipe steps instead. Content follows
        // the fingers, so a swipe to the left brings the next photo.
        guard event.momentumPhase.isEmpty else { return }
        switch event.phase {
        case .began:
            swipe = 0
        case .changed:
            swipe += event.scrollingDeltaX
        case .ended:
            if abs(swipe) > 50 { onStep(swipe < 0 ? 1 : -1) }
            swipe = 0
        default:
            swipe = 0
        }
    }
}

/// Keeps the picture in the middle while it's smaller than the space it's in.
private final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let document = documentView?.frame else { return rect }
        if rect.width > document.width { rect.origin.x = document.midX - rect.width / 2 }
        if rect.height > document.height { rect.origin.y = document.midY - rect.height / 2 }
        return rect
    }
}

/// The picture, as a layer's contents: Core Animation scales it as the scroll view zooms.
private final class PhotoLayerView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.contentsGravity = .resize
        layer?.minificationFilter = .trilinear
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {}
}
