import AppKit
import PhotoLibrarianCore
import SwiftUI

/// A film scan over the grid, with the picture inside its border turned live by the angle
/// chosen, against a grid to judge a horizon by. Save writes the result beside the scan as
/// `<name>-straight.jpg` (`ScanStraightener`); the scan itself is never touched.
///
/// In the window, not a panel: a photo is looked at where it is. The border is found from
/// the whole scan in the background; until then the picture shows as it is.
struct StraightenView: View {
    let model: LocationModel
    let file: CardFile
    @Environment(\.displayScale) private var displayScale
    @FocusState private var focused: Bool
    /// Degrees, counter-clockwise positive, as the command line takes them.
    @State private var degrees = 0.0
    @State private var preview: Thumbnail?
    /// The border in the scan's own pixels, and the scan's size, once found.
    @State private var found: (border: ScanBorder, width: Int, height: Int)?
    @State private var showsGrid = true
    @State private var showsBorder = false
    @State private var isSaving = false
    @State private var problem: String?
    @State private var area = CGSize.zero

    private static let step = 0.1
    private static let range = -6.0...6.0

    var body: some View {
        VStack(spacing: 0) {
            picture
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { area = $0 }
            Divider()
            controls
        }
        .background(PhotoViewer.backdrop)
        .environment(\.colorScheme, .dark)
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(.escape) { close(); return .handled }
        .onKeyPress(.leftArrow) { turn(by: -Self.step); return .handled }
        .onKeyPress(.rightArrow) { turn(by: Self.step); return .handled }
        .onKeyPress(.return) { save(); return .handled }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Straighten \(file.name)")
        .task { await load() }
        .onAppear { focused = true }
    }

    // MARK: The scan

    /// The scan as it is, and over its picture the picture turned and enlarged, clipped to
    /// the border's inside — what `ScanStraightener.straighten` does, drawn live.
    private var picture: some View {
        GeometryReader { geometry in
            if let preview {
                let fit = fitted(CGSize(width: preview.width, height: preview.height), in: geometry.size)
                let scale = fit.width / CGFloat(found?.width ?? preview.width)
                let frame = found.map { CGRect(x: fit.minX + CGFloat($0.border.left) * scale, y: fit.minY + CGFloat($0.border.top) * scale,
                                               width: CGFloat($0.width - $0.border.left - $0.border.right) * scale,
                                               height: CGFloat($0.height - $0.border.top - $0.border.bottom) * scale) }
                ZStack(alignment: .topLeading) {
                    image(preview, in: fit)
                    if let frame {
                        // The picture's frame in the image's own space, where the turn, the
                        // zoom and the clip all happen; the image is placed after.
                        let local = frame.offsetBy(dx: -fit.minX, dy: -fit.minY)
                        let zoom = ScanStraightener.zoom(for: degrees, width: local.width, height: local.height)
                        let anchor = UnitPoint(x: local.midX / fit.width, y: local.midY / fit.height)
                        Image(decorative: preview.cgImage, scale: 1)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: fit.width, height: fit.height)
                            // SwiftUI's angles run clockwise; the straightener's counter-clockwise.
                            .rotationEffect(.degrees(-degrees), anchor: anchor)
                            .scaleEffect(zoom, anchor: anchor)
                            .clipShape(FrameShape(rect: local))
                            .offset(x: fit.minX, y: fit.minY)
                        if showsGrid { Grid(rect: frame) }
                        if showsBorder {
                            Rectangle().stroke(.red, lineWidth: 1).frame(width: frame.width, height: frame.height)
                                .offset(x: frame.minX, y: frame.minY)
                        }
                    }
                }
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            } else {
                ProgressView("Reading \(file.name)…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(16)
    }

    private func image(_ thumbnail: Thumbnail, in fit: CGRect) -> some View {
        Image(decorative: thumbnail.cgImage, scale: 1)
            .resizable()
            .interpolation(.high)
            .frame(width: fit.width, height: fit.height)
            .offset(x: fit.minX, y: fit.minY)
    }

    /// Where a picture of `size` sits, whole and centred, in `area`.
    private func fitted(_ size: CGSize, in area: CGSize) -> CGRect {
        guard size.width > 0, size.height > 0, area.width > 0, area.height > 0 else { return .zero }
        let scale = min(area.width / size.width, area.height / size.height)
        let fitted = CGSize(width: size.width * scale, height: size.height * scale)
        return CGRect(x: (area.width - fitted.width) / 2, y: (area.height - fitted.height) / 2, width: fitted.width, height: fitted.height)
    }

    /// Lines across the picture, every twelfth of its short side, with the middle ones
    /// heavier: a horizon or a wall is judged against them.
    private struct Grid: View {
        let rect: CGRect

        var body: some View {
            Canvas { context, _ in
                let step = min(rect.width, rect.height) / 12
                guard step > 4 else { return }
                var x = rect.minX + step
                while x < rect.maxX - 1 {
                    let heavy = abs(x - rect.midX) < step / 2
                    context.stroke(Path { $0.move(to: CGPoint(x: x, y: rect.minY)); $0.addLine(to: CGPoint(x: x, y: rect.maxY)) },
                                   with: .color(.white.opacity(heavy ? 0.8 : 0.35)), lineWidth: heavy ? 1.5 : 0.5)
                    x += step
                }
                var y = rect.minY + step
                while y < rect.maxY - 1 {
                    let heavy = abs(y - rect.midY) < step / 2
                    context.stroke(Path { $0.move(to: CGPoint(x: rect.minX, y: y)); $0.addLine(to: CGPoint(x: rect.maxX, y: y)) },
                                   with: .color(.white.opacity(heavy ? 0.8 : 0.35)), lineWidth: heavy ? 1.5 : 0.5)
                    y += step
                }
            }
            .allowsHitTesting(false)
        }
    }

    /// The inside of the border, as a clip in the picture's own coordinates.
    private struct FrameShape: Shape {
        let rect: CGRect
        func path(in _: CGRect) -> Path { Path(rect) }
    }

    // MARK: The controls

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Text(file.name)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                Toggle("Grid", isOn: $showsGrid).toggleStyle(.checkbox)
                Toggle("Border", isOn: $showsBorder).toggleStyle(.checkbox)
                    .help("The picture the straightener found inside the scan's rebate.")
            }
            HStack(spacing: 12) {
                Button { turn(by: -Self.step) } label: { Image(systemName: "rotate.right") }
                    .help("A tenth of a degree clockwise (←)")
                Slider(value: $degrees, in: Self.range, step: 0.05) { Text("Angle") }
                    .labelsHidden()
                    .frame(minWidth: 240, maxWidth: 480)
                Button { turn(by: Self.step) } label: { Image(systemName: "rotate.left") }
                    .help("A tenth of a degree counter-clockwise (→)")
                TextField("Degrees", value: $degrees, format: .number.precision(.fractionLength(2)))
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 72)
                    .onSubmit { degrees = min(max(degrees, Self.range.lowerBound), Self.range.upperBound) }
                Text("°")
                Button("Reset") { degrees = 0 }
                    .disabled(degrees == 0)
                Spacer(minLength: 8)
                status
                Button("Cancel") { close() }
                    .keyboardShortcut(.cancelAction)
                Button(isSaving ? "Saving…" : "Save Beside Scan") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isSaving || found == nil || degrees == 0)
                    .help("Writes \(ScanStraightener.outputURL(for: file.url).lastPathComponent) next to the scan. The scan isn't touched, and nothing is written over.")
            }
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .font(.callout)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.bar)
    }

    @ViewBuilder private var status: some View {
        if let found {
            let border = found.border
            let enlarged = (ScanStraightener.zoom(for: degrees, width: Double(found.width - border.left - border.right),
                                                  height: Double(found.height - border.top - border.bottom)) - 1) * 100
            VStack(alignment: .trailing, spacing: 2) {
                Text("Enlarged \(enlarged.formatted(.number.precision(.fractionLength(1))))% to fill the frame")
                if !border.inferred.isEmpty {
                    Text("\(border.inferred.map(\.rawValue).formatted(.list(type: .and)).capitalized) side worked out from the frame's shape")
                        .foregroundStyle(.secondary)
                }
                if let warning = border.warnings.first {
                    Text(warning).foregroundStyle(.orange)
                }
            }
            .font(.callout)
            .lineLimit(1)
            .truncationMode(.middle)
        } else if preview != nil {
            Text("Finding the border…").font(.callout).foregroundStyle(.secondary)
        }
    }

    // MARK: Doing

    private func load() async {
        #if DEBUG
        // `-debugStraightenAngle <degrees>`, with `-debugStraighten`: opens turned, for a snapshot.
        if UserDefaults.standard.object(forKey: "debugStraightenAngle") != nil {
            degrees = UserDefaults.standard.double(forKey: "debugStraightenAngle")
        }
        #endif
        let pixels = max(area.width, area.height, 1200) * displayScale
        async let shown = ViewerImages.shared.image(file, edge: ViewerImages.edge(for: pixels))
        async let detected = try? ScanStraightener.detectBorder(of: file.url)
        preview = await shown
        if preview == nil {
            problem = "Couldn't read \(file.name) as a picture."
            return
        }
        found = await detected
        if found == nil { problem = "Couldn't find the picture inside \(file.name)." }
        #if DEBUG
        // `-debugStraightenSave YES`: saves as soon as the border's found, as Save would.
        if UserDefaults.standard.bool(forKey: "debugStraightenSave") { save() }
        #endif
    }

    private func turn(by step: Double) {
        degrees = min(max((degrees + step * 1).rounded(toNearest: 0.05), Self.range.lowerBound), Self.range.upperBound)
    }

    private func save() {
        guard !isSaving, found != nil, degrees != 0 else { return }
        isSaving = true
        problem = nil
        let file = file, degrees = degrees
        Task {
            do {
                _ = try await ScanStraightener.straighten(file: file.url, degrees: degrees)
                model.reload()
                close()
            } catch {
                problem = error.localizedDescription
            }
            isSaving = false
        }
    }

    private func close() {
        model.straightening = nil
    }
}

private extension Double {
    func rounded(toNearest step: Double) -> Double {
        (self / step).rounded() * step
    }
}
