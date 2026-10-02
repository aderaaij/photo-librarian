import Photos
import PhotoLibrarianCore
import SwiftUI

/// The exports in iCloud Photos made from an original in the archive, on its tile in
/// Locations: their thumbnails stacked, and how many. A click lists them; each opens in
/// iCloud Photos.
///
/// Thumbnails come from Photos only once the app has access: Locations never asks for it.
struct ExportStack: View {
    let ids: [String]
    @State private var thumbnails: [String: Thumbnail] = [:]
    @State private var isListing = false

    var body: some View {
        Button {
            isListing = true
        } label: {
            HStack(spacing: 5) {
                ZStack {
                    // The first on top, the others peeking out behind it.
                    ForEach(Array(ids.prefix(3).enumerated()).reversed(), id: \.element) { place, id in
                        ExportThumbnail(thumbnail: thumbnails[id], size: 24)
                            .offset(x: CGFloat(place) * -5, y: CGFloat(place) * -4)
                    }
                }
                .padding(.leading, CGFloat(min(ids.count, 3) - 1) * 5)
                .padding(.top, CGFloat(min(ids.count, 3) - 1) * 4)
                Text("\(ids.count)")
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
            }
            .padding(4)
            .padding(.trailing, 2)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .help(Text("^[\(ids.count) export](inflect: true) in iCloud Photos. Click to see them."))
        .accessibilityLabel(Text("^[\(ids.count) export](inflect: true) in iCloud Photos"))
        .popover(isPresented: $isListing, arrowEdge: .bottom) { ExportList(ids: ids) }
        .task(id: ids) { thumbnails = await ExportThumbnail.load(Array(ids.prefix(3)), size: 96) }
    }
}

/// What an original's exports are: each one's picture, name and what made it, and the
/// export it was made from when it was edited again.
struct ExportList: View {
    let ids: [String]
    @Environment(AppModel.self) private var app
    @State private var thumbnails: [String: Thumbnail] = [:]

    private var importer: PhotosImportModel { app.photos.importer }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("In iCloud Photos")
                .font(.headline)
                .padding(.horizontal, 8)
                .padding(.bottom, 4)
            ForEach(ids, id: \.self) { id in
                ExportListRow(
                    export: importer.exports[id],
                    parent: importer.family.parents[id].flatMap { importer.exports[$0] },
                    thumbnail: thumbnails[id]
                ) {
                    app.showInPhotos(id)
                }
            }
        }
        .padding(8)
        .frame(width: 300)
        .task(id: ids) { thumbnails = await ExportThumbnail.load(ids, size: 160) }
    }
}

struct ExportListRow: View {
    let export: PhotosExportRecord?
    let parent: PhotosExportRecord?
    let thumbnail: Thumbnail?
    let show: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: show) {
            HStack(spacing: 10) {
                ExportThumbnail(thumbnail: thumbnail, size: 40)
                VStack(alignment: .leading, spacing: 1) {
                    Text(export?.fileName ?? "Export")
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .padding(6)
            .contentShape(.rect)
            .background(isHovering ? Color.primary.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help("Show it in iCloud Photos")
    }

    private var detail: String {
        var parts: [String] = []
        if let software = export?.softwareName { parts.append(software) }
        if let parent { parts.append("edited again from \(parent.fileName ?? "another export")") }
        return parts.isEmpty ? "Lightroom export" : parts.joined(separator: ", ")
    }
}

/// A small picture of an export, or a placeholder until Photos has given it.
struct ExportThumbnail: View {
    let thumbnail: Thumbnail?
    let size: CGFloat

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(.quaternary)
            if let thumbnail {
                Image(decorative: thumbnail.cgImage, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "photo")
                    .font(.system(size: size * 0.4))
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: 4, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .strokeBorder(.white.opacity(0.85), lineWidth: 1)
        }
    }

    /// The assets' thumbnails, when the app may read Photos. Asking for access is the iCloud
    /// Photos view's to do.
    static func load(_ ids: [String], size: Int) async -> [String: Thumbnail] {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized || status == .limited, !ids.isEmpty else { return [:] }
        let assets = await PhotoKitReads.run { PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil) }
        var found: [String: Thumbnail] = [:]
        for index in 0..<assets.count {
            let asset = assets.object(at: index)
            if let thumbnail = await PhotosImageLoader.shared.thumbnail(for: asset, maxPixelSize: size) {
                found[asset.localIdentifier] = thumbnail
            }
        }
        return found
    }
}

extension PhotosExportRecord {
    /// What made it, without the vendor and platform: `Lightroom Classic 15.5.1`, or
    /// `Lightroom 11.5.30 (iOS)` for Lightroom on the phone.
    var softwareName: String? {
        software.map { software in
            software
                .replacingOccurrences(of: "Adobe Photoshop Lightroom", with: "Lightroom")
                .replacingOccurrences(of: "Adobe Lightroom", with: "Lightroom")
                .replacingOccurrences(of: #"\s*\((Macintosh|Windows)\)$"#, with: "", options: .regularExpression)
        }
    }
}
