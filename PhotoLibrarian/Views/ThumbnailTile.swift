import PhotoLibrarianCore
import SwiftUI

/// One shot in the grid: its thumbnail, whether it's picked, and whether it's already
/// imported.
///
/// Equatable, and shown with `.equatable()`: a click on one tile otherwise redraws every
/// tile on screen, since SwiftUI can't tell that `onPreview` is the same as before.
struct ThumbnailTile: View, @MainActor Equatable {
    let planned: PlannedItem
    let selection: ImportModel.SelectionState
    let size: Double
    /// Film scans carry a scan time, not a capture time; showing it would mislead.
    var showsTime = true
    let onPreview: () -> Void

    @State private var thumbnail: Thumbnail?
    @State private var isHovering = false
    @Environment(\.displayScale) private var displayScale

    /// `onPreview` only ever opens this shot, so it's left out.
    static func == (a: Self, b: Self) -> Bool {
        a.planned == b.planned && a.selection == b.selection && a.size == b.size && a.showsTime == b.showsTime
    }

    private var item: CardItem { planned.item }
    private var isSelected: Bool { selection == .all }

    /// As sharp as the picture is shown on this screen, in a few steps so that dragging the
    /// size slider doesn't read every shot again. At the usual size that's 384 pixels, not
    /// 640: a third of the memory, so three times as many stay in memory while scrolling a
    /// big card.
    private var pixelSize: Int {
        // The picture sits 8 points in from the tile's edges (`TilePicture`).
        let needed = (size - 16) * displayScale
        return [256, 384, 512].first { Double($0) >= needed } ?? 640
    }

    private struct Request: Equatable {
        let file: CardFile
        let pixelSize: Int
    }

    /// Already imported and not picked again: shown, but stepped back.
    private var isDimmed: Bool {
        selection == .none && (planned.status == .imported || planned.status == .archived)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            picture
            VStack(alignment: .leading, spacing: 1) {
                Text(item.name)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                Text(showsTime ? "\(item.capture.timeOfDay) · \(item.formatLabel)" : item.formatLabel)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 2)
        }
        .frame(width: size)
        .contentShape(.rect)
        .onHover { isHovering = $0 }
        // Memory only: a card's thumbnails are wanted until it's imported, not next week.
        .task(id: Request(file: item.thumbnailFile, pixelSize: pixelSize)) {
            let loaded = await ThumbnailLoader.shared.thumbnail(for: item.thumbnailFile, maxPixelSize: pixelSize)
            // Replaced by a sharper or smaller one on the way: keep this picture until then.
            if !Task.isCancelled { thumbnail = loaded }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityDescription)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: "Quick Look", onPreview)
    }

    private var picture: some View {
        // One already in memory is there in the first frame, with no placeholder before it.
        TilePicture(
            thumbnail: thumbnail ?? ThumbnailLoader.shared.cached(for: item.thumbnailFile, maxPixelSize: pixelSize),
            isVideo: item.isVideo,
            size: size
        )
            .opacity(isDimmed ? 0.45 : 1)
            .overlay {
                // Dashed when only part of a pair is picked.
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        selection == .none ? Color.clear : Color.accentColor,
                        style: StrokeStyle(lineWidth: 3, dash: selection == .some ? [7, 5] : [])
                    )
            }
            .overlay(alignment: .topTrailing) {
                SelectionMark(state: selection)
                    .padding(7)
            }
            .overlay(alignment: .bottomLeading) {
                StatusBadges(planned: planned)
                    .padding(7)
            }
            .overlay(alignment: .topLeading) {
                if isHovering {
                    QuickLookButton(action: onPreview)
                        .padding(7)
                }
            }
    }

    private var accessibilityDescription: String {
        var parts = [item.name, item.formatLabel, item.capture.description]
        if selection == .some { parts.append("partly picked") }
        switch planned.status {
        case .imported: parts.append("already imported")
        case .archived: parts.append("already in the archive")
        case .partial: parts.append("partly imported")
        case .conflict: parts.append("a different file already has this name")
        case .new: break
        }
        return parts.joined(separator: ", ")
    }
}

/// A tile's picture: the thumbnail on a rounded card, or a placeholder until it's loaded.
struct TilePicture: View {
    let thumbnail: Thumbnail?
    let isVideo: Bool
    let size: Double

    var body: some View {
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
                Image(systemName: isVideo ? "video" : "photo")
                    .font(.title2)
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(width: size, height: size * 0.8)
    }
}

/// What a tile's hover button opens: Quick Look, or — in All Photos — the window's own viewer.
enum TilePreview {
    case quickLook
    case viewer

    var title: String {
        switch self {
        case .quickLook: "Quick Look"
        case .viewer: "View"
        }
    }

    var symbol: String {
        switch self {
        case .quickLook: "eye"
        case .viewer: "arrow.up.left.and.arrow.down.right"
        }
    }
}

/// The button a tile shows on hover: an eye for Quick Look.
struct QuickLookButton: View {
    var preview = TilePreview.quickLook
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: preview.symbol)
                .font(.caption.weight(.semibold))
                .padding(6)
                .background(.regularMaterial, in: Circle())
        }
        .buttonStyle(.plain)
        .help(preview.title)
    }
}

struct SelectionMark: View {
    let state: ImportModel.SelectionState

    var body: some View {
        Image(systemName: symbol)
            .font(.title3)
            .symbolRenderingMode(.palette)
            .foregroundStyle(.white, state == .none ? Color.black.opacity(0.3) : Color.accentColor)
            .shadow(color: .black.opacity(0.35), radius: 1.5)
    }

    private var symbol: String {
        switch state {
        case .all: "checkmark.circle.fill"
        case .some: "minus.circle.fill"
        case .none: "circle"
        }
    }
}

/// Why a tile isn't a plain new shot.
struct StatusBadges: View {
    let planned: PlannedItem

    var body: some View {
        HStack(spacing: 4) {
            switch planned.status {
            case .imported:
                Badge(title: "Imported", symbol: "checkmark", tint: .secondary)
            case .archived:
                Badge(title: "In Archive", symbol: "archivebox", tint: .secondary)
                    .help("Not on the import drive, but already on the backup")
            case .partial:
                Badge(title: "Partly Imported", symbol: "circle.lefthalf.filled", tint: .orange)
                    .help("Some of this shot's files are imported; the rest will be")
            case .conflict:
                Badge(title: "Name Clash", symbol: "exclamationmark.triangle.fill", tint: .orange)
                    .help("A different file with this name is already in the destination folder. It won't be overwritten.")
            case .new:
                EmptyView()
            }
            if planned.item.isVideo {
                Badge(title: nil, symbol: "video.fill", tint: .secondary)
            }
        }
    }
}

struct Badge: View {
    let title: String?
    let symbol: String
    let tint: Color

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: symbol)
            if let title { Text(title) }
        }
        .font(.caption2.weight(.semibold))
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(.regularMaterial, in: Capsule())
        .foregroundStyle(tint)
    }
}
