import Foundation
import Observation
import Photos
import PhotoLibrarianCore

/// One day of the Photos library: a run of the fetch result, which is sorted by date.
struct PhotosDay: Identifiable, Sendable {
    let id: String
    /// Midnight at the start of the day; nil for what has no date.
    let date: Date?
    let range: Range<Int>
    /// How many of its assets aren't in the archive yet — an export of a photo that is
    /// doesn't count — and how many are such exports. Counted with the days, off the main
    /// actor: a header asked on every redraw would read the whole day each time. The
    /// library is read again whenever the archive changes.
    var notImported = 0
    var exports = 0

    var title: String {
        date?.formatted(.dateTime.weekday(.wide).day().month(.wide).year()) ?? "No Date"
    }
}

/// A year of the Photos library, for jumping to its newest day.
struct PhotosYear: Identifiable, Sendable {
    let year: Int
    let dayID: String

    var id: Int { year }
}

/// Every photo and video in the Photos library on this Mac. With iCloud Photos on, that
/// library is the iCloud one: everything taken on the phone, including what's only stored
/// in iCloud. Photos keeps a small version of all of it on the Mac.
///
/// Nothing here changes the library. The only changes are to a photo's details — caption,
/// keywords, rating, favourite, date, location — and they all go through `PhotosEditor`,
/// on the user's own action. The originals are never touched: the one rule covers them too.
/// Importing copies them into the archive (`PhotosImportModel`); removing one from the
/// library, once it's safely there, is the one exception (`PhotosRemovalModel`).
@MainActor @Observable
final class PhotosLibraryModel {
    /// How a click changes the selection.
    enum SelectMode {
        /// A plain click: just this one.
        case only
        /// ⌘-click: this one in or out.
        case toggle
        /// ⇧-click: everything from the last click to this one.
        case extend
    }

    enum Phase: Equatable {
        /// Access hasn't been asked for yet.
        case idle
        /// The system is asking whether the app may read the library.
        case asking
        case denied
        case loading
        case ready
    }

    enum Filter: String, CaseIterable, Identifiable {
        case all
        case photos
        case videos

        var id: Self { self }

        var title: String {
            switch self {
            case .all: "All"
            case .photos: "Photos"
            case .videos: "Videos"
            }
        }

        fileprivate var mediaType: PHAssetMediaType? {
            switch self {
            case .all: nil
            case .photos: .image
            case .videos: .video
            }
        }
    }

    /// Everything, only what isn't in the archive yet, or only exports of what is.
    enum ImportFilter: String, CaseIterable, Identifiable {
        case all
        case notImported
        /// Exports of photos in the archive: Lightroom exports sent to the phone.
        case exports

        var id: Self { self }

        var title: String {
            switch self {
            case .all: "All"
            case .notImported: "Not Imported"
            case .exports: "Exports"
            }
        }
    }

    private(set) var phase: Phase = .idle
    /// A filter changed and the library's being read again. The grid that's there stays
    /// until the new one's ready.
    private(set) var isRefreshing = false
    /// Newest first. Tiles read their asset from here by index; `days` holds the ranges.
    private(set) var assets: PHFetchResult<PHAsset>? {
        didSet { tileCache = [:] }
    }
    private(set) var days: [PhotosDay] = []
    private(set) var years: [PhotosYear] = []
    private(set) var photoCount = 0
    private(set) var videoCount = 0
    /// Of what the fetch holds, how many are in the archive. Nil until it's been counted.
    private(set) var importedCount: Int?
    /// Of what the fetch holds, how many are exports of photos in the archive.
    private(set) var exportCount = 0
    var filter: Filter = .all {
        didSet {
            guard filter != oldValue else { return }
            clearSelection()
            reload(showingProgress: true)
        }
    }
    var importFilter: ImportFilter = .all {
        didSet {
            // Before access is granted there's nothing to fetch again: `start` fetches.
            guard importFilter != oldValue, phase != .idle else { return }
            clearSelection()
            reload(showingProgress: true)
        }
    }
    /// The index of the asset being previewed.
    var previewIndex: Int?
    /// What's picked: assets by `localIdentifier`, so a selection outlasts a reload, and for
    /// a Live Photo whose movie is copied, which parts.
    private(set) var picks: Set<PhotosPick> = [] {
        didSet {
            picksVersion += 1
            let ids = Set(picks.map(\.assetID))
            if ids != selectedIDs {
                selectedIDs = ids
                inspectSelection(after: .milliseconds(150))
            }
        }
    }
    /// The assets with anything picked: what the inspector shows.
    private(set) var selectedIDs: Set<String> = []
    var isInspectorShown = false {
        didSet { if isInspectorShown && !oldValue { inspectSelection() } }
    }
    let editor = PhotosEditor()
    let importer: PhotosImportModel
    let removal: PhotosRemovalModel
    /// Which photos are exports of photos in the archive.
    let exports: PhotosExportsModel
    private let settings: ImportSettings
    /// What the archive holds of the library changed: the panel lists some of it by that.
    @ObservationIgnored var onArchiveChange: @MainActor () -> Void = {}

    @ObservationIgnored private var loadTask: Task<Void, Never>?
    /// A read of the library is under way, which may or may not see a change Photos
    /// reports meanwhile.
    @ObservationIgnored private var isFetching = false
    @ObservationIgnored private var observer: ChangeObserver?
    /// The fetch result Photos' changes are worked out against: `assets`, with every change
    /// since the grid last caught up.
    @ObservationIgnored private var latestAssets: PHFetchResult<PHAsset>?
    /// Changes are worked out one at a time, in the order Photos reported them.
    @ObservationIgnored private var changeQueue: Task<Void, Never>?
    /// The library's read again once a burst of new photos has settled.
    @ObservationIgnored private var changeTask: Task<Void, Never>?
    /// When the first change that read waits for came in.
    @ObservationIgnored private var changesSince: ContinuousClock.Instant?
    /// The grid catches up with changes to details at most once a second.
    @ObservationIgnored private var detailsTask: Task<Void, Never>?
    @ObservationIgnored private var detailsShown = ContinuousClock.now
    /// Each day's tiles, worked out once for each change rather than on every redraw.
    @ObservationIgnored private var tileCache: [TilesKey: [PhotosTileRef]] = [:]
    /// Bumped whenever the picks change, or what the archive holds: what an import of the
    /// selection would do is worked out again then.
    @ObservationIgnored private var picksVersion = 0
    @ObservationIgnored private var archiveVersion = 0
    @ObservationIgnored private var importCounts: (key: ImportCountsKey, value: ImportCounts)?
    /// Where the last plain or ⌘-click was, for ⇧-click to extend from.
    @ObservationIgnored private var anchor: (index: Int, id: String)?
    /// A day for the grid to scroll to: where an asset `reveal` selected is.
    private(set) var scrollRequest: ScrollRequest?
    /// An asset to select and scroll to once the library's read.
    @ObservationIgnored private var pendingReveal: String?
    #if DEBUG
    /// `-debugPreviewVideo YES` opens the newest video in the preview once the library's read.
    @ObservationIgnored private var debugPreviewVideo = UserDefaults.standard.bool(forKey: "debugPreviewVideo")
    /// `-debugSelectNewest <n>` selects the newest n assets and shows the inspector.
    @ObservationIgnored private var debugSelectNewest = UserDefaults.standard.integer(forKey: "debugSelectNewest")
    #endif

    init(settings: ImportSettings, store: LibraryStore?) {
        self.settings = settings
        importer = PhotosImportModel(settings: settings, store: store)
        removal = PhotosRemovalModel(store: store)
        exports = PhotosExportsModel(importer: importer)
        importer.onArchiveChanged = { [weak self] in self?.archiveChanged() }
        removal.onRemoved = { [weak self] in self?.importer.reloadArchive() }
        #if DEBUG
        // `-debugImportFilter notImported` opens on what isn't imported yet.
        if let filter = UserDefaults.standard.string(forKey: "debugImportFilter").flatMap(ImportFilter.init) {
            importFilter = filter
        }
        #endif
    }

    func asset(at index: Int) -> PHAsset? {
        guard let assets, index >= 0, index < assets.count else { return nil }
        return assets.object(at: index)
    }

    // MARK: Tiles

    /// Whether a Live Photo's movie is something to pick: only when movies are imported.
    var showsLiveMovies: Bool { settings.copyLiveMovies }

    /// Whether pairs show as one tile: a RAW and the picture rendered from it, a Live Photo
    /// and its movie.
    var stacksPairs: Bool { settings.stackPairs }

    /// Assets known to be RAW pairs — Halide's DNG and HEIC, ProRAW with HEIF. Only needed
    /// when pairs are unstacked, and read a day at a time in the background.
    private(set) var rawPairs: Set<String> = [] {
        didSet { tileCache = [:] }
    }
    @ObservationIgnored private var pairsChecked: Set<String> = []

    /// What a stacked tile stands for, and what selecting a day or a range picks: the
    /// photo — a pair's RAW — then the rendered picture unless only RAWs are copied, then a
    /// Live Photo's movie when movies are.
    private func stackedParts(_ asset: PHAsset) -> [PhotosPick.Part] {
        stackedParts(isImage: asset.mediaType == .image, isLivePhoto: asset.isLivePhoto)
    }

    private func stackedParts(isImage: Bool, isLivePhoto: Bool) -> [PhotosPick.Part] {
        var parts: [PhotosPick.Part] = [.main]
        if !settings.copyRawOnly && isImage { parts.append(.rendered) }
        if showsLiveMovies && isLivePhoto { parts.append(.liveMovie) }
        return parts
    }

    /// The tiles an asset shows as, each with the parts it stands for. Unstacked, a RAW
    /// pair is its RAW and its rendered picture, and a Live Photo whose movie is imported is
    /// a still and a movie — the way a RAW and its JPEG are on a card.
    func tiles(for asset: PHAsset) -> [[PhotosPick.Part]] {
        if settings.stackPairs { return [stackedParts(asset)] }
        var tiles: [[PhotosPick.Part]] = [[.main]]
        if rawPairs.contains(asset.localIdentifier) { tiles.append([.rendered]) }
        if showsLiveMovies && asset.isLivePhoto { tiles.append([.liveMovie]) }
        return tiles
    }

    private struct TilesKey: Hashable {
        let day: String
        let range: Range<Int>
        let stack: Bool
        let rawOnly: Bool
        let movies: Bool
    }

    /// A day's tiles, in order, each named by its asset: a new photo at the top of the day
    /// leaves every other tile showing the asset it showed. Worked out once for each change
    /// to the library or the settings, not on every redraw.
    func tiles(in day: PhotosDay) -> [PhotosTileRef] {
        let key = TilesKey(
            day: day.id, range: day.range, stack: settings.stackPairs,
            rawOnly: settings.copyRawOnly, movies: showsLiveMovies
        )
        // Read, so a view that shows the tiles redraws when either changes; the cache is
        // cleared then.
        _ = assets
        _ = rawPairs
        if let known = tileCache[key] { return known }
        if !key.stack { findRawPairs(in: day) }
        let tiles = day.range.flatMap { index in
            guard let asset = asset(at: index) else { return [PhotosTileRef]() }
            return tiles(for: asset).map { PhotosTileRef(assetID: asset.localIdentifier, index: index, parts: $0) }
        }
        tileCache[key] = tiles
        return tiles
    }

    /// Reads which of a day's photos are RAW pairs, so they can split in two. It takes a
    /// list of each one's files, so it happens off the main actor, the first time a day is
    /// shown unstacked.
    private func findRawPairs(in day: PhotosDay) {
        let ids = day.range.compactMap { index -> String? in
            guard let asset = asset(at: index), asset.mediaType == .image,
                  !pairsChecked.contains(asset.localIdentifier)
            else { return nil }
            return asset.localIdentifier
        }
        guard !ids.isEmpty else { return }
        pairsChecked.formUnion(ids)
        Task {
            let found = await PhotosResources.rawPairs(ids)
            if !found.isSubset(of: rawPairs) { rawPairs.formUnion(found) }
        }
    }

    /// How much of a tile is picked.
    func selectionState(of asset: PHAsset, parts: [PhotosPick.Part]) -> ImportModel.SelectionState {
        let picked = parts.count { picks.contains(PhotosPick(assetID: asset.localIdentifier, part: $0)) }
        if picked == 0 { return .none }
        return picked == parts.count ? .all : .some
    }

    /// How much of the archive holds of what a tile stands for.
    func archiveStatus(of asset: PHAsset, parts: [PhotosPick.Part]) -> PhotosArchiveStatus {
        archiveStatus(of: asset.localIdentifier, parts: parts)
    }

    /// The same for a whole asset, as the panel lists it.
    func archiveStatus(of entry: PhotosEntry) -> PhotosArchiveStatus {
        archiveStatus(of: entry.id, parts: stackedParts(isImage: !entry.isVideo, isLivePhoto: entry.isLivePhoto))
    }

    private func archiveStatus(of id: String, parts: [PhotosPick.Part]) -> PhotosArchiveStatus {
        guard let state = importer.archive[id] else {
            guard let export = importer.exports[id] else { return .notImported }
            let parent = importer.family.parents[id].flatMap { importer.exports[$0] }
            return .export(of: export.sourceName, from: parent.map { $0.fileName ?? "another export" })
        }
        let kinds = state.kinds.filter { parts.contains(importer.part(of: $0, in: state)) }
        // Some of it but not all: a JPEG without its RAW, a still without its movie.
        if parts.contains(where: { !importer.isArchived(id, part: $0) }) {
            return kinds.isEmpty ? .notImported : .partial
        }
        if !kinds.subtracting(state.backedUp).intersection(state.waiting).isEmpty { return .waitingForBackup }
        return kinds.isSubset(of: state.backedUp) ? .onBothDrives : .imported
    }

    // MARK: Selection

    /// What selecting a whole asset picks — by a day, or a ⇧-click range.
    private func allPicks(of asset: PHAsset) -> [PhotosPick] {
        stackedParts(asset).map { PhotosPick(assetID: asset.localIdentifier, part: $0) }
    }

    func select(_ index: Int, parts: [PhotosPick.Part], mode: SelectMode) {
        guard let id = asset(at: index)?.localIdentifier else { return }
        let tile = Set(parts.map { PhotosPick(assetID: id, part: $0) })
        switch mode {
        case .only:
            picks = tile
            anchor = (index, id)
        case .toggle:
            if tile.isSubset(of: picks) { picks.subtract(tile) } else { picks.formUnion(tile) }
            anchor = (index, id)
        case .extend:
            // The anchor's place is only good while the same asset is still there.
            guard let anchor, asset(at: anchor.index)?.localIdentifier == anchor.id else {
                select(index, parts: parts, mode: .only)
                return
            }
            let range = min(anchor.index, index)...max(anchor.index, index)
            picks.formUnion(range.compactMap { asset(at: $0) }.flatMap(allPicks))
        }
    }

    func selectDay(_ day: PhotosDay, _ selected: Bool) {
        let dayPicks = day.range.compactMap { asset(at: $0) }.flatMap(allPicks)
        if selected { picks.formUnion(dayPicks) } else { picks.subtract(dayPicks) }
    }

    func isSelected(_ day: PhotosDay) -> Bool {
        // Every asset of a selected day has at least its photo picked.
        guard picks.count >= day.range.count else { return false }
        return day.range.allSatisfy { index in
            guard let asset = asset(at: index) else { return true }
            let id = asset.localIdentifier
            return stackedParts(asset).allSatisfy { picks.contains(PhotosPick(assetID: id, part: $0)) }
        }
    }

    func clearSelection() {
        picks = []
        anchor = nil
    }

    /// The picks an import would copy now.
    var importablePicks: [PhotosPick] { importCountsNow.picks }

    /// How many selected assets have something to import, or to back up.
    var importableCount: Int { importCountsNow.assets }

    /// Of those, how many only need backing up: they're imported, without a backup.
    var backupOnlyCount: Int { importCountsNow.backupOnly }

    private struct ImportCounts {
        let picks: [PhotosPick]
        let assets: Int
        let backupOnly: Int
        let removable: Int
    }

    private struct ImportCountsKey: Equatable {
        let picks: Int
        let archive: Int
        let backupConfigured: Bool
        let movies: Bool
    }

    /// What an import of the selection would do, worked out once for each change to the
    /// selection or the archive: the import bar and the inspector each ask several times a
    /// redraw, and a selection can run to thousands.
    private var importCountsNow: ImportCounts {
        // Read, so a view that shows these redraws when any of them change.
        _ = picks
        _ = importer.archive
        _ = importer.exports
        let key = ImportCountsKey(
            picks: picksVersion, archive: archiveVersion,
            backupConfigured: settings.photosBackup != nil, movies: settings.copyLiveMovies
        )
        if let importCounts, importCounts.key == key { return importCounts.value }
        let importable = importer.importable(picks)
        // Read once, not once an asset: a read of an observed property is tracked.
        let archive = importer.archive
        let assets = Set(importable.map(\.assetID))
        let needImport = Set(importable.filter { archive[$0.assetID]?.has($0.part) != true }.map(\.assetID))
        let counts = ImportCounts(
            picks: importable,
            assets: assets.count,
            backupOnly: assets.subtracting(needImport).count,
            removable: selectedIDs.count { archive[$0] != nil }
        )
        importCounts = (key, counts)
        return counts
    }

    func importSelection() { importer.start(picks) }

    /// What a context menu on a tile acts on: the selection when the tile's in it, the tile
    /// on its own when it isn't — the way the Finder does it.
    func contextPicks(_ asset: PHAsset, parts: [PhotosPick.Part]) -> Set<PhotosPick> {
        let tile = Set(parts.map { PhotosPick(assetID: asset.localIdentifier, part: $0) })
        return tile.isSubset(of: picks) ? picks : tile
    }

    /// Selects the tile unless the context menu is acting on a selection it's part of.
    func selectForContextMenu(_ index: Int, parts: [PhotosPick.Part]) {
        guard let asset = asset(at: index), contextPicks(asset, parts: parts) != picks else { return }
        select(index, parts: parts, mode: .only)
    }

    /// Whether movies, or pairs' rendered pictures, are imported changed, and so what
    /// "imported" means.
    func importSettingsChanged() {
        guard phase == .ready else { return }
        reload(showingProgress: false)
    }

    /// Selected assets with anything in the archive: worth checking for removal. The
    /// check says why one can't go.
    var removableCount: Int { importCountsNow.removable }

    func removeSelectionFromPhotos() { removal.begin(Array(selectedIDs)) }

    /// Looks among `ids` for exports of photos in the archive.
    func findExports(_ ids: some Sequence<String>) { exports.find(ids) }

    /// Selects an asset and scrolls to its day: an export's parent from its badge, an
    /// export from its original's tile in Locations, or what the panel found. A filter that would
    /// hide it is cleared.
    func reveal(_ id: String, isVideo: Bool = false) {
        pendingReveal = id
        if importFilter == .notImported || (importFilter == .exports && importer.exports[id] == nil) { importFilter = .all }
        if filter == (isVideo ? .photos : .videos) { filter = .all }
        // Otherwise the library read that `start` or a filter's change begins does it: the grid
        // that's there until then hasn't got it.
        if phase == .ready, !isRefreshing { applyReveal() }
    }

    private func applyReveal() {
        guard let id = pendingReveal, let assets else { return }
        pendingReveal = nil
        Task {
            guard let index = await Self.index(of: id, in: assets), let asset = asset(at: index),
                  asset.localIdentifier == id
            else { return }
            picks = Set(allPicks(of: asset))
            anchor = (index, id)
            if let day = days.first(where: { $0.range.contains(index) }) { scrollRequest = ScrollRequest(dayID: day.id) }
        }
    }

    /// Where an asset is in the fetch, if it's there.
    nonisolated static func index(of id: String, in assets: PHFetchResult<PHAsset>) async -> Int? {
        await PhotoKitReads.run {
            guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return nil }
            let index = assets.index(of: asset)
            return index == NSNotFound ? nil : index
        }
    }

    /// Asks for access the first time the library is shown, never at launch: a login launch
    /// mustn't put a permission prompt on screen.
    func start() async {
        guard phase == .idle else { return }
        switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .authorized, .limited:
            begin()
        case .notDetermined:
            phase = .asking
            let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            Log.photos.notice("Photos access: \(String(describing: status), privacy: .public)")
            if status == .authorized || status == .limited {
                begin()
            } else {
                phase = .denied
            }
        default:
            phase = .denied
        }
    }

    private func begin() {
        if observer == nil {
            let observer = ChangeObserver { [weak self] change in
                Task { @MainActor in self?.libraryChanged(change) }
            }
            PHPhotoLibrary.shared().register(observer)
            self.observer = observer
        }
        importer.reloadArchive()
        reload(showingProgress: true)
    }

    /// An import or a backup changed what's in the archive: the counts, and what "Not
    /// Imported" shows, are worked out again.
    private func archiveChanged() {
        archiveVersion += 1
        onArchiveChange()
        guard phase == .ready || phase == .loading else { return }
        reload(showingProgress: false)
    }

    /// The inspector reads every selected asset's details from Photos, so it reads them only
    /// while it's shown — and, as the selection changes, once the clicking has paused.
    private func inspectSelection(after delay: Duration = .zero) {
        guard isInspectorShown else { return }
        editor.load(Array(selectedIDs), after: delay)
    }

    /// The selection's details may have changed in Photos. A hidden inspector reads them
    /// when it's next shown.
    private func refreshInspector() {
        guard isInspectorShown, !selectedIDs.isEmpty else { return }
        editor.refresh()
    }

    private func reload(showingProgress: Bool) {
        loadTask?.cancel()
        // A grid that's there stays while the new one is read: a filter's change shouldn't
        // lose the place, or blank the window for as long as the read takes.
        if showingProgress {
            if phase == .ready { isRefreshing = true } else { phase = .loading }
        }
        let query = Query(
            filter: filter,
            importFilter: importFilter,
            archived: ArchivedIDs(importer.archive, exports: importer.exports, needsRendered: !settings.copyRawOnly),
            countsLiveMovies: showsLiveMovies,
            selected: selectedIDs,
            archive: importer.archive,
            exports: importer.exports
        )
        isFetching = true
        loadTask = Task {
            let snapshot = await Self.fetch(query)
            guard !Task.isCancelled else { return }
            isFetching = false
            isRefreshing = false
            assets = snapshot.assets
            latestAssets = snapshot.assets
            days = snapshot.days
            years = snapshot.years
            photoCount = snapshot.photoCount
            videoCount = snapshot.videoCount
            importedCount = snapshot.importedCount
            exportCount = snapshot.exportCount
            // Nothing stays selected out of sight: "Not Imported" drops what was just
            // imported, and nothing should act on it unseen.
            if !snapshot.hidden.isEmpty { picks = picks.filter { !snapshot.hidden.contains($0.assetID) } }
            if let index = previewIndex, index >= snapshot.assets.count { previewIndex = nil }
            // A date change moves an asset to another day; its details are read again too.
            refreshInspector()
            phase = .ready
            applyReveal()
            Log.photos.notice("""
                Photos library: \(snapshot.photoCount) photos, \(snapshot.videoCount) videos over \(snapshot.days.count) days, \
                \(snapshot.importedCount ?? -1) imported
                """)
            #if DEBUG
            if debugPreviewVideo {
                if self.filter == .videos {
                    debugPreviewVideo = false
                    previewIndex = 0
                } else {
                    self.filter = .videos
                }
            }
            if debugSelectNewest > 0 {
                picks = Set((0..<min(debugSelectNewest, snapshot.assets.count)).flatMap {
                    allPicks(of: snapshot.assets.object(at: $0))
                })
                debugSelectNewest = 0
                isInspectorShown = true
                DebugPhotoEdits.runScriptIfRequested(editor)
                DebugPhotosImport.runIfRequested(self)
                DebugPhotosClicks.runIfRequested(self)
            }
            #endif
        }
    }

    /// iCloud delivers new photos in bursts, and touches metadata all the time. Only what
    /// adds, removes or reorders anything means working the days out again, once it's settled.
    ///
    /// Working out what changed reads the library again, so it's a PhotoKit read like any
    /// other (`PhotoKitReads`), never on the main actor. Changes are taken one at a time, in
    /// order: each is worked out against the fetch result the one before left.
    private func libraryChanged(_ change: PHChange) {
        let previous = changeQueue
        changeQueue = Task {
            await previous?.value
            // A read that's waiting to start sees this change too: it only waits longer.
            guard changeTask == nil else {
                reloadSoon()
                return
            }
            // Against the newest fetch result. A read that finished while this was worked
            // out may or may not have seen the change, so it's worked out again against that.
            var against: PHFetchResult<PHAsset>?
            var found: LibraryChange?
            repeat {
                guard let latest = latestAssets else { return }
                against = latest
                found = await Self.changes(change, in: latest, selected: selectedIDs)
            } while latestAssets !== against
            guard let found else { return }
            latestAssets = found.assets
            if found.touchesSelection { refreshInspector() }
            // Only what adds, removes or moves anything reads the library again: iCloud
            // touches details all the time, and a read swaps out the whole grid.
            if found.reordered {
                reloadSoon()
            } else {
                showDetailsSoon()
            }
        }
    }

    /// Reads the library again once the changes have settled: two seconds after the last,
    /// and never more than ten after the first, so a long burst still shows as it comes.
    private func reloadSoon() {
        detailsTask?.cancel()
        detailsTask = nil
        changeTask?.cancel()
        let first = changesSince ?? .now
        changesSince = first
        let wait = min(.seconds(2), max(.zero, first + .seconds(10) - .now))
        changeTask = Task {
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled else { return }
            changeTask = nil
            changesSince = nil
            reload(showingProgress: false)
        }
    }

    /// A detail changed — here, or on another device. The tiles redraw from the new fetch
    /// result, at most once a second: every tile reads its asset from it, so each swap
    /// redraws them all.
    private func showDetailsSoon() {
        guard detailsTask == nil else { return }
        let wait = max(.zero, detailsShown + .seconds(1) - .now)
        detailsTask = Task {
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled else { return }
            detailsTask = nil
            // A read that's pending or under way brings the days and the assets together.
            guard changeTask == nil, !isFetching, let latestAssets, latestAssets !== assets else { return }
            assets = latestAssets
            detailsShown = .now
        }
    }

    /// What a change did to a fetch result, worked out off the main actor.
    struct LibraryChange: Sendable {
        let assets: PHFetchResult<PHAsset>
        /// Anything added, removed or moved: the days have to be worked out again.
        let reordered: Bool
        /// One of the selected assets changed: the inspector reads them again.
        let touchesSelection: Bool
    }

    /// Nil when the change doesn't touch the fetch result.
    nonisolated static func changes(
        _ change: PHChange, in assets: PHFetchResult<PHAsset>, selected: Set<String>
    ) async -> LibraryChange? {
        await PhotoKitReads.run {
            guard let details = change.changeDetails(for: assets) else { return nil }
            let reordered = !details.hasIncrementalChanges || details.hasMoves
                || (details.insertedIndexes?.count ?? 0) > 0 || (details.removedIndexes?.count ?? 0) > 0
            return LibraryChange(
                assets: details.fetchResultAfterChanges,
                reordered: reordered,
                touchesSelection: !selected.isEmpty
                    && details.changedObjects.contains { selected.contains($0.localIdentifier) }
            )
        }
    }

    // MARK: Fetching

    struct Snapshot: Sendable {
        let assets: PHFetchResult<PHAsset>
        let days: [PhotosDay]
        let years: [PhotosYear]
        let photoCount: Int
        let videoCount: Int
        let importedCount: Int?
        let exportCount: Int
        /// Of what was selected, what the fetch no longer shows.
        let hidden: Set<String>
    }

    /// The archive's assets, split the way the "Not Imported" filter needs.
    struct ArchivedIDs: Sendable {
        /// The photo or video is in the archive, and so is the Live Photo movie, if any.
        let complete: [String]
        /// The photo is, but no Live Photo movie: complete only if the asset has none.
        let withoutMovie: [String]
        /// Exports of photos in the archive: not imported, and not waiting to be.
        let exports: [String]

        init(_ archive: [String: PhotosArchiveState], exports: [String: PhotosExportRecord], needsRendered: Bool) {
            self.exports = Array(exports.keys)
            var complete: [String] = []
            var withoutMovie: [String] = []
            for (id, state) in archive where state.hasMain && (!needsRendered || state.hasRendered) {
                if state.hasLiveMovie { complete.append(id) } else { withoutMovie.append(id) }
            }
            self.complete = complete
            self.withoutMovie = withoutMovie
        }

        /// What counts as imported. With Live Photo movies imported, a Live Photo is only
        /// imported once its movie is too. Which ones are Live is read off the assets:
        /// PhotoKit doesn't evaluate a bitwise test of `mediaSubtypes` reliably.
        nonisolated func predicate(countingLiveMovies: Bool) -> NSPredicate {
            guard countingLiveMovies, !withoutMovie.isEmpty else {
                return NSPredicate(format: "localIdentifier IN %@", complete + withoutMovie)
            }
            var imported = complete
            PHAsset.fetchAssets(withLocalIdentifiers: withoutMovie, options: nil).enumerateObjects { asset, _, _ in
                if !asset.isLivePhoto { imported.append(asset.localIdentifier) }
            }
            return NSPredicate(format: "localIdentifier IN %@", imported)
        }

        /// What "Not Imported" shows: what isn't imported, and isn't an export of what is.
        nonisolated func notImportedPredicate(countingLiveMovies: Bool) -> NSPredicate {
            let notImported = NSCompoundPredicate(notPredicateWithSubpredicate: predicate(countingLiveMovies: countingLiveMovies))
            guard !exports.isEmpty else { return notImported }
            return NSCompoundPredicate(andPredicateWithSubpredicates: [
                notImported, NSCompoundPredicate(notPredicateWithSubpredicate: NSPredicate(format: "localIdentifier IN %@", exports)),
            ])
        }
    }

    struct Query: Sendable {
        let filter: Filter
        let importFilter: ImportFilter
        let archived: ArchivedIDs
        let countsLiveMovies: Bool
        /// What's selected, to find which of it is still shown.
        let selected: Set<String>
        /// What the archive holds, and the exports of what it holds, for each day's counts.
        let archive: [String: PhotosArchiveState]
        let exports: [String: PhotosExportRecord]
    }

    /// Off the main actor: a library of tens of thousands takes a moment to read through.
    nonisolated static func fetch(_ query: Query) async -> Snapshot {
        await PhotoKitReads.run { fetchNow(query) }
    }

    private nonisolated static func fetchNow(_ query: Query) -> Snapshot {
        var predicates: [NSPredicate] = []
        if let type = query.filter.mediaType {
            predicates.append(NSPredicate(format: "mediaType == %d", type.rawValue))
        }
        switch query.importFilter {
        case .all: break
        case .notImported: predicates.append(query.archived.notImportedPredicate(countingLiveMovies: query.countsLiveMovies))
        case .exports: predicates.append(NSPredicate(format: "localIdentifier IN %@", query.archived.exports))
        }
        let assets = PHAsset.fetchAssets(with: options(predicates))
        let grouped = days(in: assets, archive: query.archive, exports: query.exports)
        // How much of it is imported: none of it, when it's only what isn't, or only exports.
        // Worked out only here: with Live Photo movies counted, it reads the archive's assets.
        let importedCount = query.importFilter != .all
            ? 0
            : PHAsset.fetchAssets(with: options(
                predicates + [query.archived.predicate(countingLiveMovies: query.countsLiveMovies)]
            )).count
        let exportCount = switch query.importFilter {
        case .all where !query.archived.exports.isEmpty:
            PHAsset.fetchAssets(with: options(predicates + [NSPredicate(format: "localIdentifier IN %@", query.archived.exports)])).count
        case .exports: assets.count
        default: 0
        }
        var shown = Set<String>()
        if !query.selected.isEmpty {
            let selected = options(predicates + [NSPredicate(format: "localIdentifier IN %@", Array(query.selected))])
            PHAsset.fetchAssets(with: selected).enumerateObjects { asset, _, _ in shown.insert(asset.localIdentifier) }
        }
        return Snapshot(
            assets: assets,
            days: grouped,
            years: years(in: grouped),
            photoCount: assets.countOfAssets(with: .image),
            videoCount: assets.countOfAssets(with: .video),
            importedCount: importedCount,
            exportCount: exportCount,
            hidden: query.selected.subtracting(shown)
        )
    }

    nonisolated static func options(_ predicates: [NSPredicate]) -> PHFetchOptions {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        // The library itself, not shared albums: those hold other people's photos.
        options.includeAssetSourceTypes = .typeUserLibrary
        if !predicates.isEmpty {
            options.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
        }
        return options
    }

    /// Splits a date-sorted fetch into days.
    ///
    /// PhotoKit gives each asset an instant, not the wall clock it was taken by, so days are
    /// this Mac's days: a photo taken late in the evening in another time zone can land on
    /// the next one. That's fine for finding things. Filing an original by its day has to
    /// read its `DateTimeOriginal`, the way a card import does.
    ///
    /// `archive` and `exports`, what the archive holds and the exports of what it holds, are
    /// for each day's counts.
    nonisolated static func days(
        in assets: PHFetchResult<PHAsset>,
        calendar: Calendar = .current,
        archive: [String: PhotosArchiveState],
        exports exportRecords: [String: PhotosExportRecord]
    ) -> [PhotosDay] {
        var days: [PhotosDay] = []
        var current: (day: DateInterval?, first: Int)?
        var notImported = 0
        var exports = 0
        func close(at end: Int) {
            guard let current else { return }
            let id = current.day.map { dayID($0.start, calendar: calendar) } ?? "undated"
            days.append(PhotosDay(
                id: id, date: current.day?.start, range: current.first..<end,
                notImported: notImported, exports: exports
            ))
        }
        assets.enumerateObjects { asset, index, _ in
            let date = asset.creationDate
            let starts: Bool
            if let current {
                switch (date, current.day) {
                case let (date?, day?) where day.start <= date && date < day.end: starts = false
                case (nil, nil): starts = false
                default: starts = true
                }
            } else {
                starts = true
            }
            if starts {
                close(at: index)
                current = (date.flatMap { calendar.dateInterval(of: .day, for: $0) }, index)
                notImported = 0
                exports = 0
            }
            let id = asset.localIdentifier
            if exportRecords[id] != nil {
                exports += 1
            } else if archive[id]?.hasMain != true {
                notImported += 1
            }
        }
        close(at: assets.count)
        return days
    }

    /// Each year's newest day, newest year first.
    nonisolated static func years(in days: [PhotosDay], calendar: Calendar = .current) -> [PhotosYear] {
        var seen = Set<Int>()
        return days.compactMap { day in
            guard let date = day.date else { return nil }
            let year = calendar.component(.year, from: date)
            return seen.insert(year).inserted ? PhotosYear(year: year, dayID: day.id) : nil
        }
    }

    private nonisolated static func dayID(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}

/// One tile of the grid: an asset, by its place in the fetch, and the parts it stands for.
struct PhotosTileRef: Identifiable, Hashable {
    /// The asset and the part: a tile shows the same one wherever it moves in its day.
    let id: String
    let index: Int
    let parts: [PhotosPick.Part]

    init(assetID: String, index: Int, parts: [PhotosPick.Part]) {
        self.id = switch parts {
        case [.rendered]: assetID + "|rendered"
        case [.liveMovie]: assetID + "|movie"
        default: assetID
        }
        self.index = index
        self.parts = parts
    }
}

/// A day for the grid to scroll to. Each request is new, so asking twice scrolls twice.
struct ScrollRequest: Equatable {
    let dayID: String
    let id = UUID()
}

/// How much of an asset — or of the part a tile stands for — the archive holds.
enum PhotosArchiveStatus: Equatable {
    case notImported
    /// Not imported, and not to be: an export of a photo that is, named here — and, for an
    /// export edited again, the export it was made from.
    case export(of: String, from: String?)
    /// Some of it: the still, say, but not its Live Photo movie.
    case partial
    /// Without a backup.
    case imported
    case waitingForBackup
    /// Verified on both drives. Whether it's safe to remove is for the drives to say.
    case onBothDrives
}

extension PHAsset {
    var isLivePhoto: Bool { mediaSubtypes.contains(.photoLive) }
}

/// Photos calls its observers on a queue of its own.
final class ChangeObserver: NSObject, PHPhotoLibraryChangeObserver, Sendable {
    private let onChange: @Sendable (PHChange) -> Void

    init(onChange: @escaping @Sendable (PHChange) -> Void) {
        self.onChange = onChange
    }

    func photoLibraryDidChange(_ changeInstance: PHChange) {
        onChange(changeInstance)
    }
}
