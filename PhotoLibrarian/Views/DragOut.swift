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
        modifier(DragOut(thumbnail: thumbnail, handout: handout))
    }
}

private struct DragOut: ViewModifier {
    let thumbnail: CardFile
    let handout: @MainActor () throws -> Handout
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        content
            .simultaneousGesture(DragGesture(minimumDistance: 4).onChanged { _ in
                app.handout.dragged(handout, picture: ThumbnailLoader.shared.cached(for: thumbnail, maxPixelSize: 640)?.cgImage)
            })
            // Out of a window behind the one it's going to, without a click to bring it forward first.
            .allowsWindowActivationEvents()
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
