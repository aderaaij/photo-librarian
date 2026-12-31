import AppKit
import AVFoundation
import Photos
import PhotoLibrarianCore
import Synchronization
import UniformTypeIdentifiers

/// What a tile says about an asset besides its picture.
struct PhotosAssetDetails: Sendable {
    let filename: String
    /// "HEIC", or "JPG + DNG" for a pair.
    let formatLabel: String
    /// A Live Photo's movie, e.g. `IMG_1234.MOV`.
    let movieFilename: String?
    /// For a RAW pair, the RAW, e.g. `IMG_2285.DNG`, and the picture rendered from it.
    let rawFilename: String?
    let renderedFilename: String?
}

/// Thumbnails and names from the Photos library, kept in memory once loaded.
///
/// Photos keeps a small version of every asset on the Mac, even one that's only in iCloud,
/// so a thumbnail rarely needs the network. Network access is allowed for when it does.
/// Nothing here downloads an original.
actor PhotosImageLoader {
    static let shared = PhotosImageLoader()

    /// NSCache is safe to use from any thread, so a tile can look in it without the actor.
    private nonisolated(unsafe) let cache = NSCache<NSString, Box>()
    private var knownDetails: [String: PhotosAssetDetails] = [:]

    private final class Box: Sendable {
        let thumbnail: Thumbnail
        init(_ thumbnail: Thumbnail) { self.thumbnail = thumbnail }
    }

    init() {
        cache.totalCostLimit = 384 << 20
    }

    /// Changes when the asset's picture might have: an edit changes its modification date.
    nonisolated static func key(for asset: PHAsset, maxPixelSize: Int) -> String {
        key(for: asset.localIdentifier, modified: asset.modificationDate, maxPixelSize: maxPixelSize)
    }

    nonisolated static func key(for id: String, modified: Date?, maxPixelSize: Int) -> String {
        "\(id)|\(modified?.timeIntervalSinceReferenceDate ?? 0)|\(maxPixelSize)"
    }

    /// A thumbnail that's in memory already, without waiting for the actor: a tile scrolled
    /// back into view has its picture in the first frame it's drawn, not a frame later.
    nonisolated func cached(for asset: PHAsset, maxPixelSize: Int) -> Thumbnail? {
        cache.object(forKey: Self.key(for: asset, maxPixelSize: maxPixelSize) as NSString)?.thumbnail
    }

    /// The same, for the panel, which knows an asset only by what it was listed with.
    nonisolated func cached(for entry: PhotosEntry, maxPixelSize: Int) -> Thumbnail? {
        cache.object(forKey: Self.key(for: entry.id, modified: entry.modified, maxPixelSize: maxPixelSize) as NSString)?.thumbnail
    }

    func thumbnail(for asset: PHAsset, maxPixelSize: Int) async -> Thumbnail? {
        let key = Self.key(for: asset, maxPixelSize: maxPixelSize) as NSString
        if let cached = cache.object(forKey: key) { return cached.thumbnail }
        guard let thumbnail = await Self.image(for: asset, maxPixelSize: maxPixelSize) else { return nil }
        cache.setObject(Box(thumbnail), forKey: key, cost: thumbnail.byteCost)
        return thumbnail
    }

    /// Nil when the tile went before it was its turn to be read.
    func details(for asset: PHAsset) async -> PhotosAssetDetails? {
        if let known = knownDetails[asset.localIdentifier] { return known }
        guard let found = await PhotoKitReads.runUnlessCancelled({ Self.readDetails(asset) }) else { return nil }
        knownDetails[asset.localIdentifier] = found
        return found
    }

    /// Blocks until Photos answers: only ever through `PhotoKitReads`.
    private nonisolated static func readDetails(_ asset: PHAsset) -> PhotosAssetDetails {
        let resources = PHAssetResource.assetResources(for: asset)
        let primary = resources.first { $0.type == .photo || $0.type == .video } ?? resources.first
        let alternate = resources.first { $0.type == .alternatePhoto }
        let movie = resources.first { $0.type == .pairedVideo }
        let names = [primary, alternate].compactMap { $0?.originalFilename }
        let isRaw = { (name: String) in MediaKind.of(extension: (name as NSString).pathExtension) == .raw }
        let raw = names.count == 2 ? names.first(where: isRaw) : nil
        let rendered = raw == nil ? nil : names.first { !isRaw($0) }
        // The RAW first: it's what's edited, and what's copied.
        let ordered = raw.map { [$0] + names.filter { !isRaw($0) } } ?? names
        let fallback = asset.contentType.preferredFilenameExtension?.uppercased() ?? ""
        return PhotosAssetDetails(
            filename: names.first ?? "",
            formatLabel: ordered.isEmpty ? fallback : ordered.map { ($0 as NSString).pathExtension.uppercased() }.joined(separator: " + "),
            movieFilename: movie?.originalFilename,
            rawFilename: rendered == nil ? nil : raw,
            renderedFilename: rendered
        )
    }

    /// An image no larger than `maxPixelSize` on its long edge. Uncached: the preview asks
    /// for large ones.
    @concurrent
    nonisolated static func image(for asset: PHAsset, maxPixelSize: Int) async -> Thumbnail? {
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        let size = CGSize(width: maxPixelSize, height: maxPixelSize)
        let request = PendingRequest<Thumbnail?>(ifCancelled: nil)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                request.begin(continuation)
                let id = PHImageManager.default().requestImage(
                    for: asset, targetSize: size, contentMode: .aspectFit, options: options
                ) { @Sendable image, _ in
                    request.finish(image?.cgImage(forProposedRect: nil, context: nil, hints: nil).map(Thumbnail.init))
                }
                request.started(id)
            }
        } onCancel: {
            request.cancel()
        }
    }

    /// A local file to play a video from. Downloads it from iCloud when it's only there.
    @concurrent
    nonisolated static func videoURL(for asset: PHAsset) async -> URL? {
        let options = PHVideoRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true
        let request = PendingRequest<URL?>(ifCancelled: nil)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                request.begin(continuation)
                let id = PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { @Sendable video, _, _ in
                    // Slow-motion clips come back as compositions, with no file to play.
                    request.finish((video as? AVURLAsset)?.url)
                }
                request.started(id)
            }
        } onCancel: {
            request.cancel()
        }
    }
}

/// A Photos request that answers exactly once: with its result, or with `ifCancelled` once
/// it's cancelled. Photos may call back more than once, or — for a cancelled request — not
/// at all.
private final class PendingRequest<Value: Sendable>: Sendable {
    private struct State {
        var continuation: CheckedContinuation<Value, Never>?
        var id: PHImageRequestID?
        var cancelled = false
    }

    private let state = Mutex(State())
    private let ifCancelled: Value

    init(ifCancelled: Value) {
        self.ifCancelled = ifCancelled
    }

    func begin(_ continuation: CheckedContinuation<Value, Never>) {
        let cancelled = state.withLock { state in
            if !state.cancelled { state.continuation = continuation }
            return state.cancelled
        }
        if cancelled { continuation.resume(returning: ifCancelled) }
    }

    func started(_ id: PHImageRequestID) {
        let cancelled = state.withLock { state in
            state.id = id
            return state.cancelled
        }
        if cancelled { PHImageManager.default().cancelImageRequest(id) }
    }

    func finish(_ value: Value) {
        state.withLock { $0.continuation.take() }?.resume(returning: value)
    }

    func cancel() {
        let (continuation, id) = state.withLock { state in
            state.cancelled = true
            return (state.continuation.take(), state.id)
        }
        if let id { PHImageManager.default().cancelImageRequest(id) }
        continuation?.resume(returning: ifCancelled)
    }
}
