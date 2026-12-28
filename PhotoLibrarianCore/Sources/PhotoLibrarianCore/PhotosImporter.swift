import Foundation
import Synchronization
import UniformTypeIdentifiers

/// One original file of an asset in the Photos library.
public struct PhotosResource: Sendable, Hashable {
    public enum Kind: String, Sendable, Codable, Comparable, CaseIterable {
        /// The still as it was taken: a HEIC, a JPEG, a ProRAW DNG.
        case photo
        /// The other half of a RAW+JPEG pair.
        case alternatePhoto
        /// A video.
        case video
        /// The movie that makes a still a Live Photo.
        case liveMovie

        private var rank: Int {
            switch self {
            case .photo: 0
            case .alternatePhoto: 1
            case .video: 2
            case .liveMovie: 3
            }
        }

        public static func < (a: Kind, b: Kind) -> Bool { a.rank < b.rank }

        public var isStill: Bool { self == .photo || self == .alternatePhoto }
    }

    /// The asset's local identifier.
    public let assetID: String
    public let kind: Kind
    /// The name it was taken with, e.g. `IMG_1234.HEIC`, and so its name in the archive.
    public let filename: String
    /// Its size, when Photos knows it. It may not for what's only in iCloud.
    public let size: Int64?

    public init(assetID: String, kind: Kind, filename: String, size: Int64?) {
        self.assetID = assetID
        self.kind = kind
        self.filename = filename
        self.size = size
    }

    /// A RAW file: in a RAW pair — Halide's, or ProRAW with HEIF — the one to edit.
    public var isRaw: Bool { MediaKind.of(extension: (filename as NSString).pathExtension) == .raw }

    /// What it is, going by its name. It downloads under a temporary name, so ImageIO and
    /// AVFoundation have to be told.
    public var type: UTType? { UTType(filenameExtension: (filename as NSString).pathExtension) }

    /// How a failure names it: there's no file to name yet.
    var failureID: String { "\(assetID)/\(kind.rawValue)" }
}

/// An asset to import, and which of its originals.
public struct PhotosAssetPlan: Sendable, Hashable, Identifiable {
    /// The local identifier.
    public let id: String
    /// The identifier that's the same on every device, when Photos has one.
    public let cloudID: String?
    /// PhotoKit's instant for it. Files are filed by the date inside them; this is only for
    /// when they carry none.
    public let creationDate: Date?
    /// The originals to copy.
    public let resources: [PhotosResource]
    /// Every original the asset has, copied now or not, so the history knows when it has
    /// all of them: a JPEG whose RAW failed isn't imported yet.
    public let originals: Set<PhotosResource.Kind>

    public init(
        id: String, cloudID: String?, creationDate: Date?, resources: [PhotosResource],
        originals: Set<PhotosResource.Kind>? = nil
    ) {
        self.id = id
        self.cloudID = cloudID
        self.creationDate = creationDate
        self.resources = resources.sorted { $0.kind < $1.kind }
        self.originals = originals ?? Set(resources.map(\.kind))
    }
}

public enum PhotosImportError: Error, LocalizedError {
    /// The name, what arrived, and what Photos says it holds.
    case incomplete(String, received: Int64, expected: Int64?)

    public var errorDescription: String? {
        switch self {
        case .incomplete(let name, let received, let expected?):
            "Only \(received.formatted(.byteCount(style: .file))) of \(name)'s \(expected.formatted(.byteCount(style: .file))) arrived, so it wasn't kept."
        case .incomplete(let name, _, nil):
            "\(name) arrived empty, so it wasn't kept."
        }
    }
}

/// Where an original's bytes come from. The app reads them through PhotoKit, which Core
/// can't use: it needs the app's permission.
public protocol PhotosResourceReader: Sendable {
    /// Hands over a resource's bytes, in order, downloading it from iCloud when that's the
    /// only place it is. `progress` is the download's, from 0 to 1. Throws
    /// `CancellationError` once its task is cancelled.
    func read(
        _ resource: PhotosResource,
        into write: @escaping @Sendable (Data) throws -> Void,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws
}

/// Imports originals from the Photos library into the import folder, the way a card import
/// does: filed by the day each was taken, verified, and backed up.
///
/// The day comes from the file itself — EXIF `DateTimeOriginal` for a still, the QuickTime
/// creation date a phone writes for a movie — because PhotoKit only knows an instant, and
/// the folder is the day the phone showed. A download is only a file once it's complete,
/// so each waits at the root under a temporary name until its day is known, then moves
/// into place. The rest of an asset — a Live Photo's movie — goes where its still went.
///
/// An export of a photo the archive already has — a Lightroom export AirDropped to the
/// phone, named after its RAW — isn't copied: filed by its day, it would land beside its
/// own source, clashing with the camera's JPEG of the same name or passing for it in
/// Lightroom. It's linked to the source instead (`ExportMatcher`, `PhotosExportRecord`).
public struct PhotosImporter: Sendable {
    public let store: LibraryStore?
    /// Assets downloading at once. iCloud's latency sets the pace, not the disk.
    public var concurrency = 4
    public var chunkSize = 8 << 20
    /// Where film scans are filed, for an export made from one.
    public var rolls: RollFolders?
    /// Whether originals this import newly places are put in line for Lightroom Classic's
    /// plug-in (`LightroomHandoff`), as a card's are.
    public var addToLightroom = false

    public init(store: LibraryStore?) {
        self.store = store
    }

    @concurrent
    public func run(
        _ assets: [PhotosAssetPlan],
        reader: some PhotosResourceReader,
        primary: Destination,
        backup: Destination?,
        sourceName: String = "iCloud Photos",
        progress: @escaping @Sendable (ImportProgress) -> Void
    ) async -> ImportReport {
        var report = ImportReport()
        let resources = assets.flatMap(\.resources)
        func refuse(_ error: ImportError) -> ImportReport {
            report.failures = resources.map { FileFailure(id: $0.failureID, fileName: $0.filename, error: error) }
            return report
        }
        guard primary.isAvailable else { return refuse(.destinationUnavailable(primary.driveName)) }
        let sizes = resources.compactMap(\.size)
        let knownBytes = sizes.reduce(0, +)
        if let available = primary.root.availableCapacity, knownBytes > available {
            return refuse(.notEnoughSpace(primary.driveName, needed: knownBytes, available: available))
        }

        let importer = Importer(store: store)
        var session = ImportSession(
            id: UUID().uuidString,
            startedAt: .now,
            finishedAt: nil,
            sourceName: sourceName,
            profile: .camera,
            primaryRoot: primary.root.path(percentEncoded: false),
            backupRoot: backup?.root.path(percentEncoded: false),
            fileCount: 0,
            byteCount: 0,
            origin: .photos
        )
        importer.save(session)
        report.sessionID = store == nil ? nil : session.id
        Log.importer.notice("""
            Import from \(sourceName, privacy: .public): \(assets.count) assets, \(resources.count) files, \
            \(knownBytes) bytes known → \(primary.root.path(percentEncoded: false), privacy: .public)
            """)
        VerifiedCopier.removeStalePartials(in: primary.root)

        // Stage 1: Photos → primary, a few assets at a time.
        let tally = ProgressTally(
            fileCount: resources.count,
            // A total that's missing some sizes would run past 100%; count files instead.
            byteCount: sizes.count == resources.count ? knownBytes : 0,
            report: progress
        )
        let store = store
        let sessionID = session.id
        var placed: [ImportedFile] = []
        await withTaskGroup(of: AssetResult.self) { group in
            var pending = assets.makeIterator()
            for _ in 0..<max(1, concurrency) {
                guard let asset = pending.next() else { break }
                group.addTask {
                    await copy(asset, reader: reader, primary: primary, backup: backup, sessionID: sessionID, tally: tally)
                }
            }
            while let result = await group.next() {
                if let export = result.export {
                    report.exports += 1
                    record(export, into: store)
                }
                for entry in result.placed {
                    switch entry.outcome {
                    case .copied:
                        report.copied += 1
                        report.bytesCopied += entry.file.size
                    case .alreadyPresent:
                        report.alreadyThere += 1
                    }
                    placed.append(insert(entry.file, linkedTo: entry.link, into: store))
                }
                report.failures += result.failures
                if result.cancelled || Task.isCancelled {
                    report.cancelled = true
                    group.cancelAll()
                } else if let asset = pending.next() {
                    group.addTask {
                        await copy(asset, reader: reader, primary: primary, backup: backup, sessionID: sessionID, tally: tally)
                    }
                }
            }
        }

        // Stage 2: primary → backup, exactly as for a card.
        if let backup, !report.cancelled {
            let owed = placed.filter { $0.backupPath != nil }
            if backup.isAvailable {
                _ = await importer.backUp(owed, into: &report, progress: progress)
            } else {
                report.backupPending = owed.count
                Log.importer.notice("\(backup.driveName, privacy: .public) isn't connected: \(owed.count) backups wait")
            }
        }

        session.finishedAt = .now
        session.fileCount = placed.count
        session.byteCount = placed.reduce(0) { $0 + $1.size }
        importer.save(session)
        report.folders = Set(placed.map { URL(filePath: $0.primaryPath).deletingLastPathComponent() })
            .sorted { $0.path(percentEncoded: false) < $1.path(percentEncoded: false) }
        Log.importer.notice("""
            Import done: \(report.copied) copied, \(report.alreadyThere) already there, \
            \(report.exports) exports of archived photos linked, \
            \(report.backedUp + report.alreadyBackedUp) backed up, \(report.backupPending) waiting, \
            \(report.failures.count) failed\(report.cancelled ? ", stopped" : "")
            """)
        return report
    }

    // MARK: One asset

    private struct Placed: Sendable {
        let file: ImportedFile
        let link: PhotosLink
        let outcome: CopyOutcome
    }

    private struct AssetResult: Sendable {
        var placed: [Placed] = []
        /// It's an export of a photo in the archive: nothing was placed.
        var export: PhotosExportRecord?
        var failures: [FileFailure] = []
        var cancelled = false
    }

    /// Downloads an asset's originals, works out their day, and puts them in its folder.
    private func copy(
        _ asset: PhotosAssetPlan,
        reader: some PhotosResourceReader,
        primary: Destination,
        backup: Destination?,
        sessionID: String,
        tally: ProgressTally
    ) async -> AssetResult {
        var result = AssetResult()
        var ready: [(resource: PhotosResource, incoming: VerifiedCopier.Incoming)] = []
        var started: [VerifiedCopier.Incoming] = []
        defer { for incoming in started { incoming.discard() } }

        for resource in asset.resources {
            if Task.isCancelled {
                result.cancelled = true
                return result
            }
            let token = tally.start(resource)
            do {
                let incoming = try VerifiedCopier.Incoming(name: resource.filename, staging: primary.root, chunkSize: chunkSize)
                started.append(incoming)
                try await reader.read(resource) { data in
                    try incoming.write(data)
                    tally.received(data.count, token)
                } progress: { fraction in
                    tally.downloaded(fraction, token)
                }
                let (_, size) = try incoming.finish()
                // A download that ends early without an error is still not the photo.
                if size == 0 || resource.size.map({ $0 != size }) == true {
                    throw PhotosImportError.incomplete(resource.filename, received: size, expected: resource.size)
                }
                ready.append((resource, incoming))
                tally.finish(token)
            } catch {
                tally.finish(token)
                if error is CancellationError || Task.isCancelled {
                    result.cancelled = true
                    return result
                }
                Log.importer.error("""
                    \(resource.filename, privacy: .public) (\(resource.failureID, privacy: .public)): \
                    \(error.localizedDescription, privacy: .public)
                    """)
                result.failures.append(FileFailure(id: resource.failureID, fileName: resource.filename, error: error))
            }
        }
        guard !ready.isEmpty else { return result }

        if let match = exportSource(asset, ready: ready, roots: [primary, backup].compactMap { $0 }) {
            Log.importer.notice("""
                \(asset.id, privacy: .public) is an export of \(match.source.fileName, privacy: .public), \
                which is at \(match.paths.first ?? "", privacy: .public): linked, not copied
                """)
            result.export = PhotosExportRecord(
                assetID: asset.id, cloudID: asset.cloudID, fileName: asset.resources.first?.filename, match: match
            )
            return result
        }

        let (values, joining) = await filing(asset, ready: ready, primary: primary)
        // Reading a movie's date gives up when cancelled; a guess isn't a date to file by.
        if Task.isCancelled {
            result.cancelled = true
            return result
        }
        let folder = joining.map { primary.root.appending(path: $0, directoryHint: .isDirectory) } ?? primary.folder(for: values)
        let backupFolder = backup.map { backup in
            joining.map { backup.root.appending(path: $0, directoryHint: .isDirectory) } ?? backup.folder(for: values)
        }
        // The file's dates are when it was taken, so a mirroring sync sees one file.
        let dates = asset.creationDate.map { [FileAttributeKey.modificationDate: $0, .creationDate: $0] } ?? [:]
        for (resource, incoming) in ready {
            let final = folder.appending(path: resource.filename, directoryHint: .notDirectory)
            do {
                let outcome = try incoming.place(at: final, dates: dates)
                let (digest, size) = try incoming.finish()
                let file = ImportedFile(
                    id: nil,
                    sessionId: sessionID,
                    fileName: resource.filename,
                    size: size,
                    sha256: digest,
                    captureTime: values.date.description,
                    cameraModel: values.camera,
                    primaryPath: final.path(percentEncoded: false),
                    primaryVerifiedAt: .now,
                    backupPath: backupFolder?.appending(path: resource.filename, directoryHint: .notDirectory)
                        .path(percentEncoded: false),
                    backupVerifiedAt: nil,
                    lightroomQueuedAt: addToLightroom && outcome == .copied ? .now : nil
                )
                let link = PhotosLink(
                    assetID: asset.id, cloudID: asset.cloudID, creationDate: asset.creationDate,
                    kind: resource.kind, originals: asset.originals
                )
                result.placed.append(Placed(file: file, link: link, outcome: outcome))
            } catch {
                Log.importer.error("""
                    \(resource.filename, privacy: .public) → \(final.path(percentEncoded: false), privacy: .public): \
                    \(error.localizedDescription, privacy: .public)
                    """)
                result.failures.append(FileFailure(id: resource.failureID, fileName: resource.filename, error: error))
            }
        }
        return result
    }

    /// The day an asset is filed under, the camera for templates that use it, and — when
    /// files of it are already in the import folder — the folder they're in, relative to the
    /// root, for the rest to join them.
    ///
    /// Otherwise the still's EXIF date, then a movie's QuickTime date, and only then
    /// PhotoKit's instant, on this Mac's clock.
    private func filing(
        _ asset: PhotosAssetPlan,
        ready: [(resource: PhotosResource, incoming: VerifiedCopier.Incoming)],
        primary: Destination
    ) async -> (TemplateValues, joining: String?) {
        if let archived = try? store?.photosFiles(for: [asset.id])[asset.id]?.first?.file,
           let captureTime = archived.captureTime,
           let capture = CaptureTime(exif: captureTime) {
            let folder = URL(filePath: archived.primaryPath).deletingLastPathComponent().path(percentEncoded: false)
            var root = primary.root.path(percentEncoded: false)
            if !root.hasSuffix("/") { root += "/" }
            let joining = folder.hasPrefix(root)
                ? String(folder.dropFirst(root.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                : nil
            return (TemplateValues(date: capture, camera: archived.cameraModel), joining)
        }
        var camera: String?
        for (resource, incoming) in ready where resource.kind.isStill {
            let metadata = MetadataReader.read(incoming.temporary, type: resource.type)
            camera = camera ?? metadata.cameraModel
            if let capture = metadata.capture { return (TemplateValues(date: capture, camera: camera), nil) }
        }
        for (resource, incoming) in ready where !resource.kind.isStill {
            let metadata = await MetadataReader.readMovie(incoming.temporary, type: resource.type)
            camera = camera ?? metadata.cameraModel
            if let capture = metadata.capture { return (TemplateValues(date: capture, camera: camera), nil) }
        }
        if asset.creationDate == nil {
            Log.importer.notice("\(asset.id, privacy: .public) has no date anywhere: filed under today")
        }
        return (TemplateValues(date: CaptureTime(fileDate: asset.creationDate ?? .now), camera: camera), nil)
    }

    /// The photo in the archive this asset was made from, when it's an export: a single still
    /// that names its source, which is there. A phone's photo, a Live Photo or a RAW pair
    /// never is.
    private func exportSource(
        _ asset: PhotosAssetPlan,
        ready: [(resource: PhotosResource, incoming: VerifiedCopier.Incoming)],
        roots: [Destination]
    ) -> ExportMatch? {
        guard asset.originals == [.photo], ready.count == 1, let (resource, incoming) = ready.first,
              let source = ExportSource.read(incoming.temporary, type: resource.type)
        else { return nil }
        let size = try? incoming.finish().size
        return ExportMatcher.locate(source, exportSize: size, in: roots, rolls: rolls, store: store)
    }

    private func record(_ export: PhotosExportRecord, into store: LibraryStore?) {
        do { try store?.save(export) } catch {
            Log.store.error("Couldn't record \(export.localIdentifier, privacy: .public) as an export: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func insert(_ file: ImportedFile, linkedTo link: PhotosLink, into store: LibraryStore?) -> ImportedFile {
        guard let store else { return file }
        do { return try store.insert(file, linkedTo: link) } catch {
            Log.store.error("Couldn't record \(file.fileName, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return file
        }
    }
}

/// Adds up progress from downloads running side by side, and reports it a few times a
/// second rather than for every chunk.
final class ProgressTally: Sendable {
    typealias Token = Int

    private struct Flight {
        var name: String
        var size: Int64?
        var bytes: Int64 = 0
    }

    private struct State {
        var nextToken = 0
        var filesDone = 0
        var bytesDone: Int64 = 0
        var flights: [Token: Flight] = [:]
        var lastReport: ContinuousClock.Instant?
    }

    private let fileCount: Int
    private let byteCount: Int64
    private let report: @Sendable (ImportProgress) -> Void
    private let state = Mutex(State())

    init(fileCount: Int, byteCount: Int64, report: @escaping @Sendable (ImportProgress) -> Void) {
        self.fileCount = fileCount
        self.byteCount = byteCount
        self.report = report
    }

    func start(_ resource: PhotosResource) -> Token {
        let (token, progress) = state.withLock { state in
            let token = state.nextToken
            state.nextToken += 1
            state.flights[token] = Flight(name: resource.filename, size: resource.size)
            return (token, snapshot(&state, force: true))
        }
        if let progress { report(progress) }
        return token
    }

    func received(_ count: Int, _ token: Token) {
        update(token) { $0.bytes += Int64(count) }
    }

    /// A download's own progress, which runs ahead of the bytes: iCloud downloads first,
    /// then hands them over.
    func downloaded(_ fraction: Double, _ token: Token) {
        update(token) { flight in
            guard let size = flight.size else { return }
            flight.bytes = max(flight.bytes, Int64(Double(size) * min(1, fraction)))
        }
    }

    func finish(_ token: Token) {
        let progress = state.withLock { state -> ImportProgress? in
            guard let flight = state.flights.removeValue(forKey: token) else { return nil }
            state.filesDone += 1
            state.bytesDone += flight.size ?? flight.bytes
            return snapshot(&state, force: true)
        }
        if let progress { report(progress) }
    }

    private func update(_ token: Token, _ change: (inout Flight) -> Void) {
        let progress = state.withLock { state -> ImportProgress? in
            guard state.flights[token] != nil else { return nil }
            change(&state.flights[token]!)
            return snapshot(&state, force: false)
        }
        if let progress { report(progress) }
    }

    private func snapshot(_ state: inout State, force: Bool) -> ImportProgress? {
        let now = ContinuousClock.now
        if !force, let last = state.lastReport, last.duration(to: now) < .milliseconds(100) { return nil }
        state.lastReport = now
        let inFlight = state.flights.values.reduce(Int64(0)) { $0 + min($1.bytes, $1.size ?? $1.bytes) }
        return ImportProgress(
            stage: .copying,
            filesDone: state.filesDone,
            fileCount: fileCount,
            bytesDone: byteCount > 0 ? state.bytesDone + inFlight : 0,
            byteCount: byteCount,
            currentFile: state.flights.min { $0.key < $1.key }?.value.name
        )
    }
}

extension URL {
    /// Free space on this folder's volume, or nil when the volume won't say.
    var availableCapacity: Int64? {
        let values = try? resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 { return important }
        return values?.volumeAvailableCapacity.map(Int64.init)
    }
}
