import PhotoLibrarianCore
import SwiftUI

extension View {
    /// Lets the photo a view shows be dragged into another app, as a copy (`PhotoHandout`).
    /// `handout` is asked when a drag starts, and throws for a photo that can't be handed over,
    /// which then isn't dragged. `thumbnail` is the file whose thumbnail follows the pointer.
    ///
    /// SwiftUI's own drag modifiers can't keep a drag to copying, or say where it was dropped. So
    /// SwiftUI only tells that a drag began here, and AppKit does the dragging: no view of its own
    /// for each tile, and what's over a tile — a pinned heading, the viewer — is still over it.
    func dragsOut(thumbnail: CardFile, _ handout: @escaping @MainActor () throws -> Handout) -> some View {
        dragsOut(picture: { ThumbnailLoader.shared.cached(for: thumbnail, maxPixelSize: 640)?.cgImage }, handout)
    }

    /// The same, with the picture itself, for a photo that's no file on a drive.
    func dragsOut(picture: @escaping @MainActor () -> CGImage?, _ handout: @escaping @MainActor () throws -> Handout) -> some View {
        modifier(DragOut(picture: picture, handout: handout))
    }
}

private struct DragOut: ViewModifier {
    let picture: @MainActor () -> CGImage?
    let handout: @MainActor () throws -> Handout
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        content
            .simultaneousGesture(DragGesture(minimumDistance: 4).onChanged { _ in
                app.handout.dragged(handout, picture: picture())
            })
            // Out of a window behind the one it's going to, without a click to bring it forward first.
            .allowsWindowActivationEvents()
    }
}

/// What's keeping a photo that was dragged or copied: a download from iCloud, how far it is and a
/// button to stop it, or a slow drive.
struct HandoutNotices: View {
    let handout: PhotoHandout

    var body: some View {
        if !handout.downloads.current.isEmpty {
            VStack(spacing: 8) {
                ForEach(handout.downloads.current) { DownloadNotice(download: $0) }
            }
            .padding(.bottom, 24)
        } else if let name = handout.waitingFor {
            HandoutNotice(name: name)
        }
    }
}

private struct DownloadNotice: View {
    let download: PhotoDownloads.Download

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .monospacedDigit()
                if let fraction = download.fraction {
                    ProgressView(value: min(max(fraction, 0), 1))
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                }
            }
            .frame(width: 300)
            Button(action: download.cancel) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Stop: nothing is copied")
            .accessibilityLabel("Stop getting \(download.name)")
        }
        .font(.callout)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private var title: String {
        let name = "Getting \(download.name) from iCloud Photos"
        guard let fraction = download.fraction else { return "\(name)…" }
        return "\(name), \(min(max(fraction, 0), 1).formatted(.percent.precision(.fractionLength(0))))"
    }
}

/// A copy that's taking its time, off a slow drive.
struct HandoutNotice: View {
    let name: String

    var body: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text("Copying \(name)…")
        }
        .font(.callout)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .padding(.bottom, 24)
        .allowsHitTesting(false)
    }
}
