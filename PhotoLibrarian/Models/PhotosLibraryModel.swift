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
    /// Newest first. Tiles read their asset from here by index; `days` holds the ranges.
    private(set) var assets: PHFetchResult<PHAsset>?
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
            let ids = Set(picks.map(\.assetID))
            if ids != selectedIDs {
                selectedIDs = ids
                editor.load(Array(ids))
            }
        }
    }
    /// The assets with anything picked: what the inspector shows.
    private(set) var selectedIDs: Set<String> = []
    var isInspectorShown = false
    let editor = PhotosEditor()
    let importer: PhotosImportModel
    let removal: PhotosRemovalModel
    /// Which photos are exports of photos in the archive.
    let exports: PhotosExportsModel
    private let settings: ImportSettings

    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var changeTask: Task<Void, Never>?
    @ObservationIgnored private var observer: ChangeObserver?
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
    private(set) var rawPairs: Set<String> = []
    @ObservationIgnored private var pairsChecked: Set<String> = []

    /// What a stacked tile stands for, and what selecting a day or a range picks: the
    /// photo — a pair's RAW — then the rendered picture unless only RAWs are copied, then a
    /// Live Photo's movie when movies are.
    private func stackedParts(_ asset: PHAsset) -> [PhotosPick.Part] {
        var parts: [PhotosPick.Part] = [.main]
        if !settings.copyRawOnly && asset.mediaType == .image { parts.append(.rendered) }
        if showsLiveMovies && asset.isLivePhoto { parts.append(.liveMovie) }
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

    /// A day's tiles, in order. Identified by place within the day, so a new photo
    /// elsewhere doesn't rebuild every tile after it.
    func tiles(in day: PhotosDay) -> [PhotosTileRef] {
        if !settings.stackPairs { findRawPairs(in: day) }
        return day.range.flatMap { index in
            guard let asset = asset(at: index) else { return [PhotosTileRef]() }
            return tiles(for: asset).map { PhotosTileRef(offset: index - day.range.lowerBound, index: index, parts: $0) }
        }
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
        guard let state = importer.archive[asset.localIdentifier] else {
            guard let export = importer.exports[asset.localIdentifier] else { return .notImported }
            let parent = importer.family.parents[asset.localIdentifier].flatMap { importer.exports[$0] }
            return .export(of: export.sourceName, from: parent.map { $0.fileName ?? "another export" })
        }
        let id = asset.localIdentifier
        let kinds = state.kinds.filter { parts.contains(importer.part(of: $0, in: state)) }
        // Some of it but not all: a JPEG without its RAW, a still without its movie.
        if parts.contains(where: { !importer.isArchived(id, part: $0) }) {
            return kinds.isEmpty ? .notImported : .partial
        }
        if !kinds.subtracting(state.backedUp).intersection(state.waiting).isEmpty { return .waitingForBackup }
        return kinds.isSubset(of: state.backedUp) ? .onBothDrives : .imported
    }

    /// How many of a day's assets aren't in the archive yet. An export of a photo that is
    /// doesn't count.
    func notImportedCount(in day: PhotosDay) -> Int {
        day.range.count { index in
            guard let id = asset(at: index)?.localIdentifier else { return false }
            return !importer.isArchived(id, part: .main) && importer.exports[id] == nil
        }
    }

    /// How many of a day's assets are exports of photos in the archive.
    func exportCount(in day: PhotosDay) -> Int {
        guard !importer.exports.isEmpty else { return 0 }
        return day.range.count { index in
            asset(at: index).map { importer.exports[$0.localIdentifier] != nil } ?? false
        }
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
        day.range.allSatisfy { index in
            guard let asset = asset(at: index) else { return true }
            return allPicks(of: asset).allSatisfy(picks.contains)
        }
    }

    func clearSelection() {
        picks = []
        anchor = nil
    }

    /// The picks an import would copy now.
    var importablePicks: [PhotosPick] { importer.importable(picks) }

    /// How many selected assets have something to import, or to back up.
    var importableCount: Int { Set(importablePicks.map(\.assetID)).count }

    /// Of those, how many only need backing up: they're imported, without a backup.
    var backupOnlyCount: Int {
        let picks = importablePicks
        let needImport = Set(picks.filter { !importer.isArchived($0.assetID, part: $0.part) }.map(\.assetID))
        return Set(picks.map(\.assetID)).subtracting(needImport).count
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
    var removableCount: Int {
        selectedIDs.count { importer.archive[$0] != nil }
    }

    func removeSelectionFromPhotos() { removal.begin(Array(selectedIDs)) }

    /// Looks among `ids` for exports of photos in the archive.
    func findExports(_ ids: some Sequence<String>) { exports.find(ids) }

    /// Selects an asset and scrolls to its day: an export's parent from its badge, or an
    /// export from its original's tile in Locations. A filter that would hide it is cleared.
    func reveal(_ id: String) {
        pendingReveal = id
        if importFilter == .notImported { importFilter = .all }
        if filter == .videos { filter = .all }
        // Otherwise the library read that `start` or a filter's change begins does it.
        if phase == .ready { applyReveal() }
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
        guard phase == .ready || phase == .loading else { return }
        reload(showingProgress: false)
    }

    private func reload(showingProgress: Bool) {
        loadTask?.cancel()
        if showingProgress { phase = .loading }
        let query = Query(
            filter: filter,
            importFilter: importFilter,
            archived: ArchivedIDs(importer.archive, exports: importer.exports, needsRendered: !settings.copyRawOnly),
            countsLiveMovies: showsLiveMovies,
            selected: selectedIDs
        )
        loadTask = Task {
            let snapshot = await Self.fetch(query)
            guard !Task.isCancelled else { return }
            assets = snapshot.assets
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
            if !selectedIDs.isEmpty { editor.refresh() }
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
            }
            #endif
        }
    }

    /// iCloud delivers new photos in bursts, and touches metadata all the time. Only what
    /// adds, removes or reorders anything means working the days out again, once it's settled.
    private func libraryChanged(_ change: PHChange) {
        guard let assets, let details = change.changeDetails(for: assets) else { return }
        let reordered = !details.hasIncrementalChanges || details.hasMoves
            || (details.insertedIndexes?.count ?? 0) > 0 || (details.removedIndexes?.count ?? 0) > 0
        guard reordered else {
            // A detail changed — here, or on another device. The tiles redraw from the new
            // fetch result; the inspector reads the selection again if it's among them.
            self.assets = details.fetchResultAfterChanges
            if details.changedObjects.contains(where: { selectedIDs.contains($0.localIdentifier) }) {
                editor.refresh()
            }
            return
        }
        changeTask?.cancel()
        changeTask = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            reload(showingProgress: false)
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
    }

    /// Off the main actor: a library of tens of thousands takes a moment to read through.
    nonisolated static func fetch(_ query: Query) async -> Snapshot {
        await PhotoKitReads.run { fetchNow(query) }
    }

    private nonisolated static func fetchNow(_ query: Query) -> Snapshot {
        let imported = query.archived.predicate(countingLiveMovies: query.countsLiveMovies)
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
        let grouped = days(in: assets)
        // How much of it is imported: none of it, when it's only what isn't, or only exports.
        let importedCount = query.importFilter != .all
            ? 0
            : PHAsset.fetchAssets(with: options(predicates + [imported])).count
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

    private nonisolated static func options(_ predicates: [NSPredicate]) -> PHFetchOptions {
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
    nonisolated static func days(in assets: PHFetchResult<PHAsset>, calendar: Calendar = .current) -> [PhotosDay] {
        var days: [PhotosDay] = []
        var current: (day: DateInterval?, first: Int)?
        func close(at end: Int) {
            guard let current else { return }
            let id = current.day.map { dayID($0.start, calendar: calendar) } ?? "undated"
            days.append(PhotosDay(id: id, date: current.day?.start, range: current.first..<end))
        }
        assets.enumerateObjects { asset, index, _ in
            let date = asset.creationDate
            if let current {
                switch (date, current.day) {
                case let (date?, day?) where day.start <= date && date < day.end: return
                case (nil, nil): return
                default: close(at: index)
                }
            }
            current = (date.flatMap { calendar.dateInterval(of: .day, for: $0) }, index)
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
    /// Its place within the day.
    let offset: Int
    let index: Int
    let parts: [PhotosPick.Part]

    var id: String {
        switch parts {
        case [.rendered]: "\(offset)r"
        case [.liveMovie]: "\(offset)m"
        default: "\(offset)"
        }
    }
}

/// A day for the grid to scroll to. Each request is new, so asking twice scrolls twice.
struct ScrollRequest: Equatable {
    let dayID: String
    let id = UUID()
}

/// How much of an asset — or of the part a tile stands for — the archive holds.
enum PhotosArchiveStatus {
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
private final class ChangeObserver: NSObject, PHPhotoLibraryChangeObserver, Sendable {
    private let onChange: @Sendable (PHChange) -> Void

    init(onChange: @escaping @Sendable (PHChange) -> Void) {
        self.onChange = onChange
    }

    func photoLibraryDidChange(_ changeInstance: PHChange) {
        onChange(changeInstance)
    }
}
