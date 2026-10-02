import Foundation
import Observation
import Photos
import PhotoLibrarianCore
import Synchronization

/// What looking for exports found.
struct PhotosExportScan: Sendable {
    /// An export whose source isn't in the archive.
    struct Unmatched: Sendable {
        let assetID: String
        let filename: String
        let source: ExportSource
    }

    /// Assets whose original was read.
    var checked = 0
    /// Exports of photos in the archive, now linked to their source.
    var found: [PhotosExportRecord] = []
    /// Exports whose source isn't in the archive. They're imported like any photo.
    var unmatched: [Unmatched] = []
    var failures: [FileFailure] = []
    var cancelled = false
}

/// Finds which assets of the Photos library are exports of photos in the archive — a
/// Lightroom export AirDropped to the phone — by reading the start of each one's original,
/// where Lightroom names the file it was made from (`ExportSource`), and looking for that file
/// where the archive keeps it (`ExportMatcher`).
///
/// It only reads. An original that's only in iCloud downloads, which is Photos caching, not
/// a change to the library — unless `allowsNetwork` is off, as for the inspector's quiet
/// look at a photo it shows. Only the first megabyte is kept, in memory.
enum PhotosExportFinder {
    /// How much of each original is read. The headers, XMP and all, are in the first few
    /// tens of KB of an export; Camera Raw settings with masks can run longer.
    static let headBytes = 1 << 20
    /// Originals read at once. iCloud's latency sets the pace.
    static let concurrency = 4

    /// Checks `ids` and records what it finds. `progress` gets how many are done, of how many.
    @concurrent
    static func find(
        _ ids: [String],
        roots: [Destination],
        rolls: RollFolders? = nil,
        store: LibraryStore?,
        allowsNetwork: Bool = true,
        progress: @escaping @Sendable (Int, Int) -> Void
    ) async -> PhotosExportScan {
        let candidates = await self.candidates(ids)
        var scan = PhotosExportScan()
        progress(0, candidates.count)
        await withTaskGroup(of: Checked.self) { group in
            var pending = candidates.makeIterator()
            func next() -> Bool {
                guard let (resource, cloudID) = pending.next() else { return false }
                group.addTask {
                    await check(resource, cloudID: cloudID, roots: roots, rolls: rolls, store: store, allowsNetwork: allowsNetwork)
                }
                return true
            }
            for _ in 0..<concurrency {
                guard next() else { break }
            }
            while let checked = await group.next() {
                switch checked {
                case .notAnExport:
                    scan.checked += 1
                case .found(let export):
                    scan.checked += 1
                    do { try store?.save(export) } catch {
                        Log.store.error("Couldn't record \(export.localIdentifier, privacy: .public) as an export: \(error.localizedDescription, privacy: .public)")
                    }
                    scan.found.append(export)
                case .unmatched(let unmatched):
                    scan.checked += 1
                    scan.unmatched.append(unmatched)
                case .failed(let failure):
                    scan.failures.append(failure)
                case .cancelled:
                    scan.cancelled = true
                }
                progress(scan.checked + scan.failures.count, candidates.count)
                if scan.cancelled || Task.isCancelled {
                    scan.cancelled = true
                    group.cancelAll()
                } else {
                    _ = next()
                }
            }
        }
        Log.photos.notice("""
            Looked for exports in \(candidates.count) of \(ids.count) assets: \(scan.found.count) of archived photos, \
            \(scan.unmatched.count) of photos not in the archive, \(scan.failures.count) failed
            """)
        return scan
    }

    private enum Checked: Sendable {
        case notAnExport
        case found(PhotosExportRecord)
        case unmatched(PhotosExportScan.Unmatched)
        case failed(FileFailure)
        case cancelled
    }

    /// The assets that could be exports: a single still, the way an export arrives. A phone's
    /// Live Photo, a RAW pair or a video never is, and neither is a RAW: exports are JPEG,
    /// TIFF or HEIC, and a phone's ProRAW DNG runs to tens of MB.
    private static func candidates(_ ids: [String]) async -> [(PhotosResource, String?)] {
        await PhotoKitReads.run {
            var stills: [PhotosResource] = []
            PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil).enumerateObjects { asset, _, _ in
                guard asset.mediaType == .image else { return }
                let originals = PhotosResources.originals(of: asset)
                guard !originals.hasUnrecognised, originals.resources.count == 1,
                      let still = originals.resources.first, still.kind == .photo, !still.isRaw
                else { return }
                stills.append(still)
            }
            let cloudIDs = PhotosResources.cloudIdentifiers(for: stills.map(\.assetID))
            return stills.map { ($0, cloudIDs[$0.assetID]) }
        }
    }

    private static func check(
        _ resource: PhotosResource, cloudID: String?, roots: [Destination], rolls: RollFolders?, store: LibraryStore?,
        allowsNetwork: Bool
    ) async -> Checked {
        let head: Data
        do {
            head = try await self.head(of: resource, allowsNetwork: allowsNetwork)
        } catch {
            if error is CancellationError || Task.isCancelled { return .cancelled }
            if allowsNetwork {
                Log.photos.error("Couldn't read \(resource.filename, privacy: .public): \(error.localizedDescription, privacy: .public)")
            } else {
                // Only in iCloud, most likely: a quiet look doesn't download it.
                Log.photos.debug("Didn't read \(resource.filename, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
            return .failed(FileFailure(id: resource.assetID, fileName: resource.filename, error: error))
        }
        guard let source = ExportSource.read(head, type: resource.type) else { return .notAnExport }
        guard let match = ExportMatcher.locate(source, exportSize: resource.size, in: roots, rolls: rolls, store: store) else {
            return .unmatched(PhotosExportScan.Unmatched(assetID: resource.assetID, filename: resource.filename, source: source))
        }
        return .found(PhotosExportRecord(assetID: resource.assetID, cloudID: cloudID, fileName: resource.filename, match: match))
    }

    /// The start of an original: up to `headBytes`, then the read stops.
    private static func head(of resource: PhotosResource, allowsNetwork: Bool) async throws -> Data {
        let buffer = HeadBuffer()
        do {
            try await PhotosLibraryReader(allowsNetwork: allowsNetwork).read(resource) { data in
                if buffer.append(data) >= headBytes { throw Enough() }
            } progress: { _ in }
        } catch is Enough {}
        return buffer.data
    }

    private struct Enough: Error {}

    private final class HeadBuffer: Sendable {
        private let state = Mutex(Data())

        /// Adds to it, and says how much there is.
        func append(_ data: Data) -> Int {
            state.withLock { buffer in
                buffer.append(data)
                return buffer.count
            }
        }

        var data: Data { state.withLock { $0 } }
    }
}

/// Looking for exports of archived photos among iCloud Photos: for a selection, on the user's
/// action, and quietly for the one photo the inspector shows.
@MainActor @Observable
final class PhotosExportsModel {
    struct Progress: Equatable {
        var done: Int
        var total: Int
    }

    /// A search the user asked for is running.
    private(set) var isFinding = false
    private(set) var progress: Progress?
    /// What the last search the user asked for found, until it's dismissed.
    private(set) var lastScan: PhotosExportScan?

    let importer: PhotosImportModel
    @ObservationIgnored private var task: Task<PhotosExportScan, Never>?
    /// Read this session and naming no source at all. An original never changes, so these
    /// aren't read again. An export whose source wasn't found is: the source may turn up.
    @ObservationIgnored private var namesNoSource: Set<String> = []
    /// What the inspector has checked, or is checking, this session.
    @ObservationIgnored private var quietlyChecked: Set<String> = []

    init(importer: PhotosImportModel) {
        self.importer = importer
    }

    /// Where film scans are filed: the import folder and the backup, laid out for film.
    private var rolls: RollFolders {
        RollFolders([importer.settings.primary(for: .film), importer.settings.backup(for: .film)].compactMap { $0 })
    }

    private var roots: [Destination] {
        [importer.settings.photosPrimary, importer.settings.photosBackup].compactMap { $0 }
    }

    /// Of `ids`, what's worth reading: not in the archive, and not already found to name no
    /// source. A search the user asks for reads known exports again too — their originals
    /// may have moved, and an export recorded by an older version lacks its own ids — the
    /// inspector's quiet look doesn't.
    func worthChecking(_ ids: some Sequence<String>, includingKnown: Bool = true) -> [String] {
        ids.filter {
            importer.archive[$0] == nil && !namesNoSource.contains($0) && (includingKnown || importer.exports[$0] == nil)
        }
    }

    /// Looks for exports among `ids`. Returns the search it started, or nil when it didn't:
    /// one is running, or there's nothing to read.
    @discardableResult
    func find(_ ids: some Sequence<String>) -> Task<PhotosExportScan, Never>? {
        guard !isFinding else { return nil }
        let ids = worthChecking(ids)
        guard !ids.isEmpty else { return nil }
        isFinding = true
        progress = Progress(done: 0, total: ids.count)
        lastScan = nil
        let task = Task {
            let scan = await run(ids) { done, total in
                Task { @MainActor in
                    guard self.isFinding, self.progress.map({ done >= $0.done }) != false else { return }
                    self.progress = Progress(done: done, total: total)
                }
            }
            lastScan = scan
            isFinding = false
            progress = nil
            return scan
        }
        self.task = task
        return task
    }

    func cancel() { task?.cancel() }

    func dismissResult() { lastScan = nil }

    /// The inspector's quiet look at the one photo it shows: once a session, and only if its
    /// original is on this Mac. Selecting a photo shouldn't download it.
    func check(_ id: String) async {
        guard !worthChecking([id], includingKnown: false).isEmpty, quietlyChecked.insert(id).inserted else { return }
        _ = await run([id], allowsNetwork: false) { _, _ in }
    }

    private func run(
        _ ids: [String], allowsNetwork: Bool = true, progress: @escaping @Sendable (Int, Int) -> Void
    ) async -> PhotosExportScan {
        let scan = await PhotosExportFinder.find(
            ids, roots: roots, rolls: rolls, store: importer.store, allowsNetwork: allowsNetwork, progress: progress
        )
        let named = Set(scan.found.map(\.localIdentifier)).union(scan.unmatched.map(\.assetID))
        let failed = Set(scan.failures.map(\.id))
        if !scan.cancelled {
            namesNoSource.formUnion(ids.filter { !named.contains($0) && !failed.contains($0) })
        }
        if !scan.found.isEmpty { await importer.loadArchive() }
        return scan
    }
}
