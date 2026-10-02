import CoreLocation
import Foundation
import Photos
import PhotoLibrarianCore

/// iCloud Photos: finding assets, reading and changing their details, importing them, and
/// removing them once they're safely in the archive — the last only once the user confirms
/// it in the window.
extension CommandServer {
    var photosActivity: PhotosActivityInfo {
        let importer = app.photos.importer
        let phase = switch importer.phase {
        case .ready: "ready"
        case .preparing: "preparing"
        case .importing: "importing"
        case .finished: "finished"
        }
        return PhotosActivityInfo(
            importPhase: phase,
            progress: importer.progress.map { JobProgress($0) },
            removalOpen: app.photos.removal.isPresented
        )
    }

    /// Never asks: a permission prompt is the window's to show (`photolib open photos`).
    func requirePhotosAccess() throws {
        switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .authorized, .limited:
            return
        case .notDetermined:
            throw CommandError(.noAccess, """
                Photo Librarian hasn't been allowed to read Photos yet. `photolib open photos` shows its \
                iCloud Photos view, which asks; allow it there.
                """)
        default:
            throw CommandError(.noAccess, "Photo Librarian isn't allowed to read Photos: allow it in System Settings › Privacy & Security › Photos.")
        }
    }

    func photosStatus() async throws -> PhotosStatusResult {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        let access = switch status {
        case .authorized: "authorized"
        case .limited: "limited"
        case .denied: "denied"
        case .restricted: "restricted"
        case .notDetermined: "notDetermined"
        @unknown default: "unknown"
        }
        await app.photos.importer.loadArchive()
        let archive = app.photos.importer.archive.filter { $0.value.removedAt == nil }
        var counts: (photos: Int, videos: Int)?
        if status == .authorized || status == .limited { counts = await Self.mediaCounts() }
        return PhotosStatusResult(
            access: access,
            photos: counts?.photos,
            videos: counts?.videos,
            archived: archive.count,
            onBothDrives: archive.values.count(where: \.isOnBothDrives),
            activity: photosActivity
        )
    }

    nonisolated static func mediaCounts() async -> (photos: Int, videos: Int) {
        await PhotoKitReads.run {
            let assets = PHAsset.fetchAssets(with: fetchOptions([], oldestFirst: false))
            return (assets.countOfAssets(with: .image), assets.countOfAssets(with: .video))
        }
    }

    // MARK: Finding assets

    func photosList(_ query: PhotosQuery) async throws -> PhotosListResult {
        try requirePhotosAccess()
        var query = query
        if query.limit == nil { query.limit = 100 }
        let found = try await find(query)
        return PhotosListResult(total: found.total, assets: found.records.map(assetInfo))
    }

    /// The assets `query` matches, newest first unless asked otherwise.
    /// How much a command has to say which assets it means.
    enum Narrowing {
        case none
        /// Some filter: an import or removal can go by what the archive holds.
        case some
        /// Particular assets — ids, dates, a name or a count — not a kind across the whole
        /// library: an edit reaches every device.
        case assets
    }

    func find(_ query: PhotosQuery, requireNarrowed narrowing: Narrowing = .none) async throws -> (total: Int, records: [AssetRecord]) {
        switch narrowing {
        case .none:
            break
        case .some where !query.isNarrowed:
            throw CommandError(.invalidArgument, """
                That's the whole library. Say which: ids, --from/--to, --archive, --name or --limit.
                """)
        case .assets where !query.picksAssets:
            throw CommandError(.invalidArgument, """
                That's every photo of a kind across the whole library, and an edit reaches every device. \
                Say which: ids, --from/--to, --name or --limit.
                """)
        default:
            break
        }
        var from: Date?
        var to: Date?
        let calendar = Calendar.current
        if let text = query.from { from = try Self.day(text, "The first day").noon.map { calendar.startOfDay(for: $0) } }
        if let text = query.to {
            to = try Self.day(text, "The last day").noon.flatMap { calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: $0)) }
        }
        if let media = query.media, media != "photo", media != "video" {
            throw CommandError(.invalidArgument, "Media is photo or video, not “\(media)”.")
        }
        if let limit = query.limit, limit < 0 { throw CommandError(.invalidArgument, "The limit can't be negative.") }
        await app.photos.importer.loadArchive()
        let archive = app.photos.importer.archive
        var archiveFilter: ArchiveFilter?
        if let name = query.archive {
            let archived = PhotosLibraryModel.ArchivedIDs(
                archive, exports: app.photos.importer.exports, needsRendered: !settings.copyRawOnly
            )
            let live = settings.copyLiveMovies
            switch name {
            case "notImported": archiveFilter = .notImported(archived, live)
            case "imported": archiveFilter = .imported(archived, live)
            case "onBothDrives": archiveFilter = .ids(archive.filter { $0.value.isOnBothDrives }.map(\.key))
            case "waitingForBackup": archiveFilter = .ids(archive.filter { $0.value.isWaitingForBackup }.map(\.key))
            case "withoutBackup": archiveFilter = .ids(archive.filter { !$0.value.withoutBackup.isEmpty }.map(\.key))
            case "exports": archiveFilter = .ids(Array(app.photos.importer.exports.keys))
            default:
                throw CommandError(.invalidArgument, """
                    The archive filter is notImported, imported, onBothDrives, waitingForBackup, withoutBackup or exports, \
                    not “\(name)”.
                    """)
            }
        }
        let found = await Self.fetch(query, from: from, to: to, archive: archiveFilter)
        if !query.ids.isEmpty {
            let missing = Set(query.ids).subtracting(found.matchedIDs)
            if !missing.isEmpty, found.total == 0 || query.limit == nil {
                throw CommandError(.notFound, """
                    Not in the Photos library, or left out by the other filters: \(missing.sorted().joined(separator: ", ")).
                    """)
            }
        }
        return (found.total, found.records)
    }

    enum ArchiveFilter: Sendable {
        case notImported(PhotosLibraryModel.ArchivedIDs, Bool)
        case imported(PhotosLibraryModel.ArchivedIDs, Bool)
        case ids([String])
    }

    /// One asset, as far as a list needs it.
    struct AssetRecord: Sendable {
        let id: String
        let filename: String?
        let created: Date?
        let isVideo: Bool
        let isLive: Bool
        let subtypes: [String]
        let favorite: Bool
        let width: Int
        let height: Int
        let duration: Double?
    }

    nonisolated static func fetch(
        _ query: PhotosQuery, from: Date?, to: Date?, archive: ArchiveFilter?
    ) async -> (total: Int, records: [AssetRecord], matchedIDs: Set<String>) {
        await PhotoKitReads.run { fetchNow(query, from: from, to: to, archive: archive) }
    }

    private nonisolated static func fetchNow(
        _ query: PhotosQuery, from: Date?, to: Date?, archive: ArchiveFilter?
    ) -> (total: Int, records: [AssetRecord], matchedIDs: Set<String>) {
        var predicates: [NSPredicate] = []
        if !query.ids.isEmpty { predicates.append(NSPredicate(format: "localIdentifier IN %@", query.ids)) }
        if let from { predicates.append(NSPredicate(format: "creationDate >= %@", from as NSDate)) }
        if let to { predicates.append(NSPredicate(format: "creationDate < %@", to as NSDate)) }
        if let media = query.media {
            let type: PHAssetMediaType = media == "video" ? .video : .image
            predicates.append(NSPredicate(format: "mediaType == %d", type.rawValue))
        }
        if query.favorites { predicates.append(NSPredicate(format: "favorite == YES")) }
        switch archive {
        case .notImported(let archived, let live)?:
            predicates.append(archived.notImportedPredicate(countingLiveMovies: live))
        case .imported(let archived, let live)?:
            predicates.append(archived.predicate(countingLiveMovies: live))
        case .ids(let ids)?:
            predicates.append(NSPredicate(format: "localIdentifier IN %@", ids))
        case nil:
            break
        }
        let assets = PHAsset.fetchAssets(with: fetchOptions(predicates, oldestFirst: query.oldestFirst))
        var indexes = Array(0..<assets.count)
        if let pattern = query.name {
            indexes = indexes.filter { matches(filename(of: assets.object(at: $0)), pattern) }
        }
        var matchedIDs = Set<String>()
        if !query.ids.isEmpty {
            for index in indexes { matchedIDs.insert(assets.object(at: index).localIdentifier) }
        }
        let offset = min(max(query.offset ?? 0, 0), indexes.count)
        let end = query.limit.map { min(offset + $0, indexes.count) } ?? indexes.count
        let records = indexes[offset..<end].map { index in
            let asset = assets.object(at: index)
            return AssetRecord(
                id: asset.localIdentifier,
                filename: filename(of: asset),
                created: asset.creationDate,
                isVideo: asset.mediaType == .video,
                isLive: asset.isLivePhoto,
                subtypes: subtypes(of: asset),
                favorite: asset.isFavorite,
                width: asset.pixelWidth,
                height: asset.pixelHeight,
                duration: asset.mediaType == .video ? asset.duration : nil
            )
        }
        return (indexes.count, records, matchedIDs)
    }

    nonisolated static func fetchOptions(_ predicates: [NSPredicate], oldestFirst: Bool) -> PHFetchOptions {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: oldestFirst)]
        // The library itself, not shared albums: those hold other people's photos. Hidden
        // assets stay out too, as they do in the window.
        options.includeAssetSourceTypes = .typeUserLibrary
        if !predicates.isEmpty { options.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: predicates) }
        return options
    }

    /// The name it was taken with: a RAW pair's RAW.
    nonisolated static func filename(of asset: PHAsset) -> String? {
        let resources = PhotosResources.originals(of: asset).resources
        return (resources.first(where: \.isRaw) ?? resources.first)?.filename
    }

    /// `IMG_1234` matches `IMG_1234.HEIC`; `*` and `?` work; case doesn't matter.
    nonisolated static func matches(_ filename: String?, _ pattern: String) -> Bool {
        guard let filename else { return false }
        let name = pattern.contains(".") ? filename : (filename as NSString).deletingPathExtension
        return fnmatch(pattern.lowercased(), name.lowercased(), 0) == 0
    }

    nonisolated static func subtypes(of asset: PHAsset) -> [String] {
        let names: [(PHAssetMediaSubtype, String)] = [
            (.photoLive, "live"), (.photoPanorama, "panorama"), (.photoHDR, "hdr"), (.photoScreenshot, "screenshot"),
            (.photoDepthEffect, "portrait"), (.videoHighFrameRate, "slomo"), (.videoTimelapse, "timelapse"),
            (.videoCinematic, "cinematic"), (.videoStreamed, "streamed"),
        ]
        return names.filter { asset.mediaSubtypes.contains($0.0) }.map(\.1)
    }

    func assetInfo(_ record: AssetRecord) -> PhotosAssetInfo {
        PhotosAssetInfo(
            id: record.id,
            filename: record.filename,
            created: record.created,
            media: record.isVideo ? "video" : "photo",
            subtypes: record.subtypes,
            favorite: record.favorite,
            width: record.width,
            height: record.height,
            duration: record.duration,
            archive: archiveInfo(record)
        )
    }

    /// What the archive holds of an asset, the way its tile shows it: the photo — a pair's
    /// RAW — then the rendered picture unless only RAWs are copied, then a Live Photo's
    /// movie when movies are.
    func archiveInfo(_ record: AssetRecord) -> PhotosArchiveInfo {
        let importer = app.photos.importer
        guard let state = importer.archive[record.id] else {
            if let export = importer.exports[record.id] {
                let info = PhotosExportInfo(
                    export, derivedFrom: importer.family.parents[record.id], editedAgainAs: importer.family.children[record.id] ?? []
                )
                return PhotosArchiveInfo(status: "export", kinds: [], backedUp: [], removedAt: nil, export: info)
            }
            return PhotosArchiveInfo(status: "notImported", kinds: [], backedUp: [], removedAt: nil)
        }
        var parts: [PhotosPick.Part] = [.main]
        if !settings.copyRawOnly && !record.isVideo { parts.append(.rendered) }
        if settings.copyLiveMovies && record.isLive { parts.append(.liveMovie) }
        let kinds = state.kinds.filter { parts.contains(importer.part(of: $0, in: state)) }
        let status: String
        if parts.contains(where: { !importer.isArchived(record.id, part: $0) }) {
            status = kinds.isEmpty ? "notImported" : "partial"
        } else if !kinds.subtracting(state.backedUp).intersection(state.waiting).isEmpty {
            status = "waitingForBackup"
        } else {
            status = kinds.isSubset(of: state.backedUp) ? "onBothDrives" : "imported"
        }
        return PhotosArchiveInfo(
            status: status,
            kinds: state.kinds.sorted().map(\.rawValue),
            backedUp: state.backedUp.sorted().map(\.rawValue),
            removedAt: state.removedAt
        )
    }

    // MARK: Details

    func photosShow(_ query: PhotosQuery) async throws -> [PhotosAssetDetail] {
        try requirePhotosAccess()
        var query = query
        if query.ids.isEmpty, query.limit == nil { query.limit = 20 }
        let records = try await find(query, requireNarrowed: .some).records
        let ids = records.map(\.id)
        let details = Dictionary(uniqueKeysWithValues: await PhotosEditor.read(ids).map { ($0.id, Self.info($0)) })
        let originals = await Self.originals(ids)
        let archived = try store.photosFiles(for: ids)
        return records.compactMap { record in
            guard let details = details[record.id] else { return nil }
            return PhotosAssetDetail(
                asset: assetInfo(record),
                details: details,
                originals: originals[record.id]?.resources.map(PhotosOriginalInfo.init) ?? [],
                edited: originals[record.id]?.hasEdits ?? false,
                archived: (archived[record.id] ?? []).map(PhotosArchivedFileInfo.init)
            )
        }
    }

    nonisolated static func assetExists(_ id: String) async -> Bool {
        await PhotoKitReads.run { PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).count > 0 }
    }

    nonisolated static func originals(_ ids: [String]) async -> [String: PhotosOriginals] {
        await PhotoKitReads.run {
            var found: [String: PhotosOriginals] = [:]
            PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil).enumerateObjects { asset, _, _ in
                found[asset.localIdentifier] = PhotosResources.originals(of: asset)
            }
            return found
        }
    }

    nonisolated static func info(_ metadata: PhotosMetadata) -> PhotosMetadataInfo {
        PhotosMetadataInfo(
            id: metadata.id,
            caption: metadata.caption,
            keywords: metadata.keywords.sorted { $0.localizedStandardCompare($1) == .orderedAscending },
            rating: metadata.rating,
            favorite: metadata.isFavorite,
            date: metadata.creationDate,
            location: metadata.location.map { CoordinateInfo(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude) },
            editable: metadata.canEdit
        )
    }

    /// Changes details through `PhotosEditor`, the one way anything in Photos changes. Only
    /// details: the originals are never touched.
    func photosEdit(_ params: PhotosEditParams) async throws -> PhotosEditResult {
        try requirePhotosAccess()
        guard params.hasChanges else {
            throw CommandError(.invalidArgument, "Nothing to change: give a caption, keywords, a rating, favorite, a date or a location.")
        }
        let usesExtended = params.caption != nil || !params.addKeywords.isEmpty || !params.removeKeywords.isEmpty || params.rating != nil
        if usesExtended, !PhotosMetadata.hasExtendedFields {
            throw CommandError(.unsupported, "Captions, keywords and ratings need macOS 27.")
        }
        if let rating = params.rating, !(0...5).contains(rating) {
            throw CommandError(.invalidArgument, "A rating is 0 to 5.")
        }
        if params.date != nil, params.shift != nil {
            throw CommandError(.invalidArgument, "Set a date, or shift dates; not both.")
        }
        if params.location != nil, params.clearLocation {
            throw CommandError(.invalidArgument, "Set a location, or clear it; not both.")
        }
        if let location = params.location, !CLLocationCoordinate2DIsValid(CLLocationCoordinate2D(latitude: location.latitude, longitude: location.longitude)) {
            throw CommandError(.invalidArgument, "That isn't a place: latitude is -90 to 90, longitude -180 to 180.")
        }
        let ids = try await find(params.query, requireNarrowed: .assets).records.map(\.id)
        guard !ids.isEmpty else { throw CommandError(.notFound, "Nothing in the Photos library matches.") }
        if params.date != nil, ids.count != 1 {
            throw CommandError(.invalidArgument, """
                An exact date is for one photo; this matches \(ids.count). --shift moves them all by the same amount.
                """)
        }
        let editor = PhotosEditor()
        await editor.loadNow(ids)
        let before = editor.items.map(Self.info)
        if let caption = params.caption { editor.setCaption(caption, undo: nil) }
        for keyword in params.addKeywords { editor.addKeyword(keyword, undo: nil) }
        for keyword in params.removeKeywords { editor.removeKeyword(keyword, undo: nil) }
        if let rating = params.rating { editor.setRating(rating, undo: nil) }
        if let favorite = params.favorite { editor.setFavorite(favorite, undo: nil) }
        if let date = params.date { editor.setDate(date, undo: nil) }
        if let shift = params.shift { editor.shiftDates(by: shift, undo: nil) }
        if let location = params.location {
            editor.setLocation(CLLocation(latitude: location.latitude, longitude: location.longitude), undo: nil)
        }
        if params.clearLocation { editor.setLocation(nil, undo: nil) }
        // Each field is its own change: when Photos refuses one, the others may have taken.
        // What's there now is read back either way, with the old values to put back.
        let error = await editor.writesFinished()
        let dryRun = !PhotosEditor.allowsChanges
        // A dry run changed nothing to read back: what it would have written is the result.
        let after = dryRun ? editor.items.map(Self.info) : await PhotosEditor.read(ids).map(Self.info)
        let old = Dictionary(uniqueKeysWithValues: before.map { ($0.id, $0) })
        return PhotosEditResult(
            dryRun: dryRun,
            changed: after.count { old[$0.id] != $0 },
            notEditable: before.filter { !$0.editable }.map(\.id),
            before: before,
            after: after,
            error: error.map { "Photos refused part of the change: \($0)" }
        )
    }

    // MARK: Importing

    func photosImport(_ query: PhotosQuery) async throws -> Outcome<PhotosImportSummary> {
        try requirePhotosAccess()
        let importer = app.photos.importer
        guard !importer.isBusy else {
            throw CommandError(.busy, "An import from iCloud Photos is running already. `photolib status` shows how far it's got.")
        }
        guard let primary = settings.photosPrimary else {
            throw CommandError(.unavailable, "No import folder is set: `photolib settings set import-folder <path>`.")
        }
        let records = try await find(query, requireNarrowed: .some).records
        // What a whole tile stands for, as selecting a day in the window picks it.
        var picks = Set<PhotosPick>()
        for record in records {
            picks.insert(PhotosPick(assetID: record.id, part: .main))
            if !settings.copyRawOnly && !record.isVideo { picks.insert(PhotosPick(assetID: record.id, part: .rendered)) }
            if settings.copyLiveMovies && record.isLive { picks.insert(PhotosPick(assetID: record.id, part: .liveMovie)) }
        }
        let importable = importer.importable(picks)
        let assets = Set(importable.map(\.assetID)).count
        let exports = records.count { importer.exports[$0.id] != nil }
        guard !importable.isEmpty else {
            return .done(PhotosImportSummary(matched: records.count, importable: 0, exports: exports, report: nil))
        }
        guard await Self.isAvailableFolder(primary.root) else {
            throw CommandError(.unavailable, "\(primary.driveName) isn't connected: \(primary.root.path(percentEncoded: false)) isn't there.")
        }
        let matched = records.count
        return .job(JobWork(kind: "photos.import", title: "Importing \(assets) from iCloud Photos") { job in
            // This job's own import, and only that: never one the window, or another job, started.
            guard let task = importer.start(Set(importable)) else {
                throw CommandError(.busy, "An import from iCloud Photos started meanwhile. `photolib status` shows how far it's got.")
            }
            job.onCancel = { task.cancel() }
            let report = await self.polling(job, {
                importer.phase == .preparing
                    ? JobProgress(stage: "preparing", message: "Reading which originals each has")
                    : importer.progress.map { JobProgress($0) }
            }) {
                await task.value
            }
            guard let report else { throw CommandError(.cancelled, "Cancelled before anything was copied.") }
            return PhotosImportSummary(matched: matched, importable: assets, exports: exports, report: ImportReportInfo(report))
        })
    }

    // MARK: Exports

    /// Reads which of the matched assets are exports of photos in the archive — a Lightroom
    /// export sent to the phone — and links them to their source, as "Find Lightroom Exports"
    /// does in the window.
    func photosFindExports(_ query: PhotosQuery) async throws -> Outcome<PhotosFindExportsResult> {
        try requirePhotosAccess()
        let exports = app.photos.exports
        guard !exports.isFinding else {
            throw CommandError(.busy, "Photo Librarian is looking for exports already. Try again once it's done.")
        }
        let records = try await find(query, requireNarrowed: .some).records
        let names = Dictionary(records.map { ($0.id, $0.filename) }) { first, _ in first }
        let worth = exports.worthChecking(records.map(\.id))
        let matched = records.count
        guard !worth.isEmpty else {
            return .done(PhotosFindExportsResult(matched: matched, checked: 0, found: [], unmatched: [], failures: [], cancelled: false))
        }
        return .job(JobWork(kind: "photos.findExports", title: "Looking for exports among \(worth.count) in iCloud Photos") { job in
            // This job's own search: never one the window started.
            guard let task = exports.find(worth) else {
                throw CommandError(.busy, "Photo Librarian started looking for exports meanwhile. Try again once it's done.")
            }
            job.onCancel = { task.cancel() }
            let scan = await self.polling(job, {
                exports.progress.map { JobProgress(stage: "reading", done: $0.done, total: $0.total, message: "Reading each original's start") }
            }) {
                await task.value
            }
            return PhotosFindExportsResult(
                matched: matched,
                checked: scan.checked,
                found: scan.found.map {
                    PhotosExportFoundInfo(id: $0.localIdentifier, filename: names[$0.localIdentifier] ?? nil, export: PhotosExportInfo($0))
                },
                unmatched: scan.unmatched.map {
                    PhotosExportUnmatchedInfo(id: $0.assetID, filename: $0.filename, source: $0.source.fileName, captured: $0.source.capture?.isoText)
                },
                failures: scan.failures.map(FailureInfo.init),
                cancelled: scan.cancelled
            )
        })
    }

    // MARK: Removing

    func photosCheckRemoval(_ query: PhotosQuery) async throws -> RemovalReviewInfo {
        try requirePhotosAccess()
        let records = try await find(query, requireNarrowed: .some).records
        return reviewInfo(await PhotosRemovalModel.check(records.map(\.id), store: try store), records)
    }

    /// Checks both drives, then opens the window's removal sheet for the user to confirm.
    /// Nothing is removed without them clicking Remove.
    func photosRemove(_ query: PhotosQuery) async throws -> Outcome<RemovalResult> {
        try requirePhotosAccess()
        let removal = app.photos.removal
        guard !removal.isPresented, !removal.isRemoving else {
            throw CommandError(.busy, "The removal sheet is open in Photo Librarian already: finish or cancel it there.")
        }
        let records = try await find(query, requireNarrowed: .some).records
        let ids = records.map(\.id)
        let review = await PhotosRemovalModel.check(ids, store: try store)
        let info = reviewInfo(review, records)
        guard !review.safe.isEmpty || !review.leftOut.isEmpty else {
            return .done(RemovalResult(
                outcome: "nothingSafe", removed: [], review: info,
                message: "Nothing matched is safe to remove yet: a photo only leaves iCloud once it's verified on both drives."
            ))
        }
        let count = review.safe.count + review.leftOut.count
        return .job(JobWork(kind: "photos.remove", title: "Removing up to \(count) from iCloud Photos, once you confirm") { job in
            job.onCancel = { removal.dismiss() }
            self.app.selection = .photos
            self.app.windows.showMain()
            job.progress = JobProgress(
                stage: "waitingForUser", total: count,
                message: "Waiting for you to confirm in Photo Librarian's window. Nothing is removed until you click Remove."
            )
            let outcome = await removal.reviewAndWait(ids)
            switch outcome {
            case .removed(let removed) where removed.isEmpty:
                return RemovalResult(
                    outcome: "nothingSafe", removed: [], review: info,
                    message: "Nothing was removed: when you confirmed, the drives were checked again and none was still safe."
                )
            case .removed(let removed):
                return RemovalResult(
                    outcome: "removed", removed: removed, review: info,
                    message: "Removed \(removed.count). They're in Recently Deleted on every device for 30 days."
                )
            case .dryRun(let removed):
                return RemovalResult(
                    outcome: "dryRun", removed: [], review: info,
                    message: "A development build without -debugAllowPhotoEdits: \(removed.count) would have been removed."
                )
            case .cancelled:
                throw CommandError(.cancelled, "Cancelled. Nothing was removed.")
            case .failed(let message):
                throw CommandError(.failed, message)
            }
        })
    }

    func reviewInfo(_ review: PhotosRemovalReview, _ records: [AssetRecord]) -> RemovalReviewInfo {
        let backup = settings.photosBackup?.driveName ?? "the backup drive"
        let names = Dictionary(records.map { ($0.id, $0.filename ?? $0.id) }) { first, _ in first }
        return RemovalReviewInfo(
            safe: review.safe.map { RemovalItemInfo(id: $0, name: names[$0] ?? $0) },
            leftOut: review.leftOut.map { RemovalItemInfo(id: $0.id, name: $0.name, parts: $0.parts) },
            skipped: review.skipped.map {
                RemovalItemInfo(id: $0.id, name: $0.name, reason: $0.verdict.reason(backup: backup), verdict: $0.verdict.name)
            },
            edited: review.edited.sorted()
        )
    }

    // MARK: Thumbnails

    func photosThumbnail(_ id: String, size: Int) async throws -> (Thumbnail, String) {
        try requirePhotosAccess()
        let found = await Self.image(id, size: size)
        guard let found else {
            throw CommandError(.notFound, "No asset \(id) in the Photos library, or Photos couldn't make a picture of it.")
        }
        return found
    }

    nonisolated static func image(_ id: String, size: Int) async -> (Thumbnail, String)? {
        let found = await PhotoKitReads.run { () -> (asset: PHAsset, name: String)? in
            guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return nil }
            return (asset, filename(of: asset).map { ($0 as NSString).deletingPathExtension } ?? "photo")
        }
        guard let found, let image = await PhotosImageLoader.image(for: found.asset, maxPixelSize: size) else { return nil }
        return (image, found.name)
    }
}

extension PhotosRemoval.Verdict {
    /// The verdict's name, for scripts.
    var name: String {
        switch self {
        case .safe: "safe"
        case .notImported: "notImported"
        case .missing: "missing"
        case .leftOut: "leftOut"
        case .unrecognised: "unrecognised"
        case .differs: "differs"
        case .noBackup: "noBackup"
        case .waitingForBackup: "waitingForBackup"
        case .fileGone: "fileGone"
        }
    }
}
