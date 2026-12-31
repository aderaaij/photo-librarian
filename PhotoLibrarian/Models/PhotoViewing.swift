import Foundation
import Observation
import PhotoLibrarianCore

/// One item as the viewer shows it.
struct ViewerEntry {
    /// What's shown for it: in All Photos, its copies on a drive that's connected.
    let tile: FolderItem
    /// Its place in the grid's order: what the viewer steps through.
    let position: Int
    /// Every copy's on a drive that isn't connected: only its thumbnail can be shown.
    var isOffline = false
    /// The shown file's size in pixels, upright, where its headers have said.
    var pixelSize: CGSize?

    /// The file the viewer shows: a pair's JPEG, which looks the way the camera showed it.
    var file: CardFile { tile.previewFile }
}

/// What the viewer says under a photo.
struct ViewerCaptionText {
    var name: String
    /// `RAF + JPEG`.
    var format: String
    /// One line: when it was taken and with what, and where it's shown from.
    var details = ""
    /// More, on hover.
    var help = ""
    var lightroom: LightroomPhoto?

    /// `Saturday 27 September 2026 at 14:05 · X-T4 · XF23mmF2 R WR · 23 mm f/2 1/250 s ISO 160`, then
    /// the place — a drive, or the folders it's in — with whatever of it there is.
    static func details(capture: CaptureTime?, camera: String?, lens: String?, exposure: String, place: String?) -> String {
        var parts: [String] = []
        if let capture {
            let components = DateComponents(
                year: capture.year, month: capture.month, day: capture.day,
                hour: capture.hour, minute: capture.minute, second: capture.second
            )
            if let date = Calendar.current.date(from: components) {
                parts.append(date.formatted(date: .complete, time: .shortened))
            }
        }
        if let camera { parts.append(camera) }
        if let lens { parts.append(lens) }
        if !exposure.isEmpty { parts.append(exposure) }
        if let place { parts.append(place) }
        return parts.joined(separator: " · ")
    }

    /// `23 mm f/2 1/250 s ISO 160`, with whatever the headers said.
    static func exposure(focalLength: Double?, fNumber: Double?, exposureTime: Double?, iso: Int?) -> String {
        var parts: [String] = []
        if let focal = focalLength, focal > 0 { parts.append("\(Int(focal.rounded())) mm") }
        if let f = fNumber, f > 0 { parts.append("f/\(f.formatted(.number.precision(.fractionLength(0...1))))") }
        if let time = exposureTime, time > 0 {
            parts.append(time < 1 ? "1/\(Int((1 / time).rounded())) s" : "\(time.formatted(.number.precision(.fractionLength(0...1)))) s")
        }
        if let iso, iso > 0 { parts.append("ISO \(iso)") }
        return parts.joined(separator: " ")
    }
}

/// A grid whose photos the viewer shows (`PhotoViewer`): All Photos, or a location's folder.
/// One of its items is picked, the arrow keys move from it, and the viewer shows it large,
/// over the grid, stepping through the grid's own order.
@MainActor
protocol PhotoViewing: AnyObject, Observable {
    /// The item picked out in the grid, by id: where the arrow keys move from, and what the
    /// viewer shows.
    var selected: String? { get }
    /// The viewer's over the grid, showing `selected`.
    var isViewing: Bool { get }
    /// The viewer's been asked to go: it shrinks back into its tile, then calls `viewerClosed`.
    var isLeavingViewer: Bool { get }
    /// The viewer's photo is closer than fitted.
    var isZoomed: Bool { get set }
    /// Counts the times zooming's been asked for: the viewer zooms in or back out each time
    /// it changes.
    var zoomRequests: Int { get }
    /// Where the selected item's tile is, in the grid's own space, while it's laid out: what
    /// the viewer opens out of and closes back into.
    var selectedFrame: CGRect? { get set }
    /// How many items the grid has, in its order.
    var viewerCount: Int { get }

    func viewerEntry(_ id: String) -> ViewerEntry?
    func viewerEntry(at position: Int) -> ViewerEntry?
    func viewerCaption(of entry: ViewerEntry) -> ViewerCaptionText

    func select(_ id: String?)
    /// Picks the item `delta` places after the selected one in the grid's order, or the first
    /// when none is. False at either end.
    @discardableResult func step(_ delta: Int) -> Bool
    /// Shows the item in the viewer, in place of the grid.
    func view(_ id: String)
    /// Back to the grid, at the item the viewer's on.
    func leaveViewer()
    /// The viewer's gone.
    func viewerClosed()
    func toggleZoom()

    /// What dragging or copying an item hands over; throws when its drives aren't connected.
    func handout(_ id: String) throws -> Handout
}

// MARK: All Photos

// Here rather than beside the model: nothing of the model's own is needed for it.
extension LibraryModel: PhotoViewing {
    var viewerCount: Int { visible.order.count }

    func viewerEntry(_ id: String) -> ViewerEntry? {
        entry(id).map { ViewerEntry($0) }
    }

    func viewerEntry(at position: Int) -> ViewerEntry? {
        entry(at: position).map { ViewerEntry($0) }
    }

    func handout(_ id: String) throws -> Handout {
        guard let item = entry(id)?.item else { throw HandoutError.missing(name: "The photo") }
        return try item.handout(online: online)
    }

    /// Its name, when it was taken and with what, and the drive it's shown from; where its
    /// other copies are on hover.
    func viewerCaption(of entry: ViewerEntry) -> ViewerCaptionText {
        guard let item = self.entry(entry.tile.id)?.item else {
            return ViewerCaptionText(name: entry.tile.name, format: entry.tile.formatLabel)
        }
        let whereabouts = whereabouts(of: item, shown: entry.tile)
        let shown = item.parts.first { $0.kind == .image }?.content ?? item.parts[0].content
        let exposure = ViewerCaptionText.exposure(
            focalLength: shown.focalLength, fNumber: shown.fNumber, exposureTime: shown.exposureTime, iso: shown.iso
        )
        return ViewerCaptionText(
            name: item.name,
            format: item.formatLabel,
            details: ViewerCaptionText.details(
                capture: item.capture, camera: item.camera, lens: item.lens, exposure: exposure, place: whereabouts.drive
            ),
            help: whereabouts.detail,
            lightroom: item.lightroom
        )
    }
}

extension ViewerEntry {
    init(_ entry: LibraryEntry) {
        self.init(tile: entry.tile, position: entry.position, isOffline: entry.isOffline, pixelSize: entry.pixelSize)
    }
}

extension LibraryEntry {
    /// The size in pixels, upright, of the file the viewer shows, as its headers said.
    var pixelSize: CGSize? {
        guard let index = tile.files.firstIndex(of: tile.previewFile), item.parts.indices.contains(index) else { return nil }
        let content = item.parts[index].content
        guard let width = content.width, let height = content.height, width > 0, height > 0 else { return nil }
        return CGSize(width: width, height: height)
    }
}
