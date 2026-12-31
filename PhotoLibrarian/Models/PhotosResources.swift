import Foundation
import Photos
import PhotoLibrarianCore
import Synchronization

/// What's picked in the iCloud Photos grid: an asset, and which part of it.
struct PhotosPick: Hashable, Sendable {
    enum Part: Hashable, Sendable {
        /// The photo or video itself — for a RAW pair, the RAW.
        case main
        /// The picture a RAW pair's app rendered: Halide's HEIC, the HEIF beside ProRAW.
        case rendered
        /// A Live Photo's movie.
        case liveMovie
    }

    let assetID: String
    let part: Part
}

/// An asset's originals as PhotoKit lists them, in Core's terms.
struct PhotosOriginals: Sendable {
    /// The originals of a kind the app copies.
    let resources: [PhotosResource]
    /// Whether it has originals of a kind it doesn't: nothing would keep those.
    let hasUnrecognised: Bool
    /// Whether it was edited in Photos. The archive keeps originals, not edits.
    let hasEdits: Bool
}

enum PhotosReadError: Error, LocalizedError {
    case gone(String)
    case notGiven(String, reason: String)

    var errorDescription: String? {
        switch self {
        case .notGiven(let name, let reason):
            "Photos didn't give \(name). If it's only in iCloud, check that this Mac is online, and try again. (\(reason))"
        case .gone(let name): "\(name) is no longer in the Photos library."
        }
    }
}

/// Reads originals out of the Photos library, for `PhotosImporter`.
///
/// It only reads. Asking with network access downloads what's only in iCloud; Photos keeps
/// that download in its own storage, which isn't a change to the library.
enum PhotosResources {
    /// An asset's originals. Nothing downloads.
    ///
    /// The full-size renders and adjustment data are what an edit made in Photos adds;
    /// they aren't originals, and aren't copied.
    nonisolated static func originals(of asset: PHAsset) -> PhotosOriginals {
        var resources: [PhotosResource] = []
        var hasUnrecognised = false
        var hasEdits = false
        for resource in PHAssetResource.assetResources(for: asset) {
            let kind: PhotosResource.Kind
            switch resource.type {
            case .photo: kind = .photo
            case .alternatePhoto: kind = .alternatePhoto
            case .video: kind = .video
            case .pairedVideo: kind = .liveMovie
            case .fullSizePhoto, .fullSizeVideo, .fullSizePairedVideo, .adjustmentData:
                hasEdits = true
                continue
            case .adjustmentBasePhoto, .adjustmentBaseVideo, .adjustmentBasePairedVideo, .photoProxy:
                continue
            case .audio:
                hasUnrecognised = true
                continue
            @unknown default:
                hasUnrecognised = true
                continue
            }
            resources.append(PhotosResource(
                assetID: asset.localIdentifier,
                kind: kind,
                filename: filename(of: resource, asset: asset),
                size: size(of: resource)
            ))
        }
        return PhotosOriginals(resources: resources, hasUnrecognised: hasUnrecognised, hasEdits: hasEdits)
    }

    /// An asset's files, as handing it to another app needs them (`Handout`): its originals, and
    /// the whole picture or video an edit made in Photos left. Nothing downloads.
    nonisolated static func files(of asset: PHAsset) -> PhotosAssetFiles {
        let files = PHAssetResource.assetResources(for: asset).compactMap { resource -> PhotosFile? in
            guard let version = version(of: resource) else { return nil }
            return PhotosFile(
                version: version, filename: filename(of: resource, asset: asset), type: resource.contentType, size: size(of: resource)
            )
        }
        return PhotosAssetFiles(
            id: asset.localIdentifier, created: asset.creationDate, modified: asset.modificationDate,
            isVideo: asset.mediaType == .video, isEdited: asset.hasAdjustments,
            isSlowMotion: asset.mediaSubtypes.contains(.videoHighFrameRate), files: files
        )
    }

    fileprivate nonisolated static func version(of resource: PHAssetResource) -> PhotosFile.Version? {
        switch resource.type {
        case .photo: .original(.photo)
        case .alternatePhoto: .original(.alternatePhoto)
        case .video: .original(.video)
        case .pairedVideo: .original(.liveMovie)
        case .fullSizePhoto: .editedPhoto
        case .fullSizeVideo: .editedVideo
        default: nil
        }
    }

    /// The name it was taken with. A name can't add a folder, so `/` and `:` go.
    nonisolated static func filename(of resource: PHAssetResource, asset: PHAsset) -> String {
        var name: String?
        if #available(macOS 27, *) {
            name = resource.filename
        } else {
            name = resource.originalFilename
        }
        let cleaned = (name ?? "")
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespaces)
        if !cleaned.isEmpty, !cleaned.hasPrefix(".") { return cleaned }
        let base = asset.localIdentifier.split(separator: "/").first.map(String.init) ?? "Photo"
        let ext = resource.contentType.preferredFilenameExtension ?? "dat"
        return "\(base).\(ext)"
    }

    nonisolated static func size(of resource: PHAssetResource) -> Int64? {
        if #available(macOS 27, *) { resource.dataSize.map(Int64.init) } else { nil }
    }

    /// Which part of an asset an original is.
    nonisolated static func part(of resource: PhotosResource, in resources: [PhotosResource]) -> PhotosPick.Part {
        if resource.kind == .liveMovie { return .liveMovie }
        let stills = resources.filter(\.kind.isStill)
        let isPair = stills.contains(where: \.isRaw) && stills.contains { !$0.isRaw }
        return isPair && resource.kind.isStill && !resource.isRaw ? .rendered : .main
    }

    /// Which of these assets are RAW pairs: a RAW, and a picture rendered from it.
    nonisolated static func rawPairs(_ ids: [String]) async -> Set<String> {
        await PhotoKitReads.run {
            var found = Set<String>()
            PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil).enumerateObjects { asset, _, _ in
                let stills = originals(of: asset).resources.filter(\.kind.isStill)
                if stills.contains(where: \.isRaw) && stills.contains(where: { !$0.isRaw }) {
                    found.insert(asset.localIdentifier)
                }
            }
            return found
        }
    }

    /// Works out what importing `picks` copies: each asset's picked originals that the
    /// archive doesn't hold yet — or, with a backup set up, holds without a backup, so
    /// importing again makes one. Off the main actor, and nothing downloads.
    nonisolated static func plan(
        _ picks: [PhotosPick],
        copyLiveMovies: Bool,
        backupConfigured: Bool,
        archive: [String: PhotosArchiveState]
    ) async -> [PhotosAssetPlan] {
        await PhotoKitReads.run {
            planNow(picks, copyLiveMovies: copyLiveMovies, backupConfigured: backupConfigured, archive: archive)
        }
    }

    private nonisolated static func planNow(
        _ picks: [PhotosPick],
        copyLiveMovies: Bool,
        backupConfigured: Bool,
        archive: [String: PhotosArchiveState]
    ) -> [PhotosAssetPlan] {
        let parts = Dictionary(grouping: picks, by: \.assetID).mapValues { Set($0.map(\.part)) }
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: Array(parts.keys), options: options)
        var found: [(asset: PHAsset, resources: [PhotosResource], originals: Set<PhotosResource.Kind>)] = []
        assets.enumerateObjects { asset, _, _ in
            let wanted = parts[asset.localIdentifier] ?? []
            let state = archive[asset.localIdentifier]
            let done = backupConfigured
                ? state.map { $0.backedUp.union($0.waiting) } ?? []
                : state?.kinds ?? []
            let all = originals(of: asset).resources
            let resources = all.filter { resource in
                guard !done.contains(resource.kind), resource.kind != .liveMovie || copyLiveMovies else { return false }
                return wanted.contains(part(of: resource, in: all))
            }
            if !resources.isEmpty { found.append((asset, resources, Set(all.map(\.kind)))) }
        }
        let cloudIDs = cloudIdentifiers(for: found.map(\.asset.localIdentifier))
        return found.map { entry in
            PhotosAssetPlan(
                id: entry.asset.localIdentifier,
                cloudID: cloudIDs[entry.asset.localIdentifier],
                creationDate: entry.asset.creationDate,
                resources: entry.resources,
                originals: entry.originals
            )
        }
    }

    /// The identifier each asset has on every device, kept so a rebuilt library can be
    /// matched up with the archive again.
    nonisolated static func cloudIdentifiers(for ids: [String]) -> [String: String] {
        guard !ids.isEmpty else { return [:] }
        var found: [String: String] = [:]
        for (id, result) in PHPhotoLibrary.shared().cloudIdentifierMappings(forLocalIdentifiers: ids) {
            if case .success(let cloudID) = result { found[id] = cloudID.stringValue }
        }
        return found
    }
}

/// Hands `PhotosImporter` each original's bytes as PhotoKit delivers them.
struct PhotosLibraryReader: PhotosResourceReader {
    /// Whether what's only in iCloud downloads. Off, it fails instead.
    var allowsNetwork = true

    func read(
        _ resource: PhotosResource,
        into write: @escaping @Sendable (Data) throws -> Void,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let found = await PhotoKitReads.run { Self.original(for: resource).map(Original.init) }
        guard let original = found?.resource else { throw PhotosReadError.gone(resource.filename) }
        try await stream(original, into: write, progress: progress)
    }

    /// The same, for any file of an asset, an edit's among them.
    func read(
        _ file: PhotosFile, of assetID: String, name: String,
        into write: @escaping @Sendable (Data) throws -> Void,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let found = await PhotoKitReads.run { () -> Original? in
            guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil).firstObject else { return nil }
            let candidates = PHAssetResource.assetResources(for: asset).filter { PhotosResources.version(of: $0) == file.version }
            return (candidates.first { PhotosResources.filename(of: $0, asset: asset) == file.filename } ?? candidates.first).map(Original.init)
        }
        guard let resource = found?.resource else { throw PhotosReadError.gone(name) }
        do {
            try await stream(resource, into: write, progress: progress)
        } catch let error as NSError where error.domain == PHPhotosErrorDomain || error.domain.contains("CloudPhotoLibrary") {
            // Photos' own words are "The operation couldn't be completed", and a number.
            throw PhotosReadError.notGiven(name, reason: error.localizedDescription)
        }
    }

    private func stream(
        _ original: PHAssetResource,
        into write: @escaping @Sendable (Data) throws -> Void,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = allowsNetwork
        options.progressHandler = { progress($0) }
        let request = DataRequest()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                request.begin(continuation)
                let id = PHAssetResourceManager.default().requestData(for: original, options: options) { data in
                    do { try write(data) } catch { request.fail(error) }
                } completionHandler: { error in
                    request.finish(error)
                }
                request.started(id)
            }
        } onCancel: {
            request.fail(CancellationError())
        }
    }

    /// Carries a resource out of `PhotoKitReads`. PhotoKit's objects are safe to pass
    /// between threads once read.
    private struct Original: @unchecked Sendable {
        let resource: PHAssetResource
    }

    /// The PhotoKit resource behind `resource`, if the asset is still there. Blocks until
    /// Photos answers: only ever through `PhotoKitReads`.
    private static func original(for resource: PhotosResource) -> PHAssetResource? {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [resource.assetID], options: nil).firstObject
        else { return nil }
        let candidates = PHAssetResource.assetResources(for: asset).filter { original in
            switch original.type {
            case .photo: resource.kind == .photo
            case .alternatePhoto: resource.kind == .alternatePhoto
            case .video: resource.kind == .video
            case .pairedVideo: resource.kind == .liveMovie
            default: false
            }
        }
        return candidates.first { PhotosResources.filename(of: $0, asset: asset) == resource.filename } ?? candidates.first
    }
}

/// A resource data request that answers exactly once: when it completes, or with the
/// first error — a write that failed, or cancellation — which also stops PhotoKit.
private final class DataRequest: Sendable {
    private struct State {
        var continuation: CheckedContinuation<Void, any Error>?
        var id: PHAssetResourceDataRequestID?
        var error: (any Error)?
    }

    private let state = Mutex(State())

    func begin(_ continuation: CheckedContinuation<Void, any Error>) {
        let error = state.withLock { state in
            if state.error == nil { state.continuation = continuation }
            return state.error
        }
        if let error { continuation.resume(throwing: error) }
    }

    func started(_ id: PHAssetResourceDataRequestID) {
        let failed = state.withLock { state in
            state.id = id
            return state.error != nil
        }
        if failed { PHAssetResourceManager.default().cancelDataRequest(id) }
    }

    func finish(_ error: (any Error)?) {
        let continuation = state.withLock { $0.continuation.take() }
        if let error { continuation?.resume(throwing: error) } else { continuation?.resume() }
    }

    func fail(_ error: any Error) {
        let (continuation, id) = state.withLock { state in
            if state.error == nil { state.error = error }
            return (state.continuation.take(), state.id)
        }
        if let id { PHAssetResourceManager.default().cancelDataRequest(id) }
        continuation?.resume(throwing: error)
    }
}
