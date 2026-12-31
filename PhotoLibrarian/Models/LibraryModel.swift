import AppKit
import Observation
import PhotoLibrarianCore

/// The library's, not SwiftUI's: AppKit brings in the one Xcode's library uses.
typealias LibraryItem = PhotoLibrarianCore.LibraryItem

/// One day's photos in the library's grid.
struct LibrarySection: Identifiable {
    /// The day, `2026-09-25`.
    let id: String
    /// `Thursday 25 September 2026`.
    let title: String
    /// What's shown for each item: its copies on a drive that's connected, where it has one.
    let tiles: [FolderItem]
    /// The items themselves, in the same order.
    let items: [LibraryItem]
    /// Items whose every copy is on a drive that isn't connected, by id.
    let offline: Set<String>
    let photoCount: Int
    let videoCount: Int
    let layout: SectionLayout
}

/// Where an item is in the grid: its day, its place in the day, and its place in the whole
/// grid's order — what the arrow keys and the viewer step through.
struct LibraryPlace: Sendable, Hashable {
    let section: Int
    let index: Int
    let position: Int
}

/// One item as the viewer shows it.
struct LibraryEntry {
    /// What's shown for it: its copies on a drive that's connected, where it has one.
    let tile: FolderItem
    let item: LibraryItem
    let position: Int
    /// Every copy's on a drive that isn't connected: only its thumbnail can be shown.
    let isOffline: Bool
}

/// Every photo and video in every location, each once however many drives hold a copy —
/// newest day first, narrowed by facets and words (`LibraryCatalog`).
///
/// The index behind it (`LibraryIndex`) is kept up to date by scans: on their own a couple
/// of minutes after launch and every few hours, when a drive comes back, after an import and
/// after a mirror copies, and when asked. Only ever reads.
@MainActor @Observable
final class LibraryModel {
    enum Phase: Equatable {
        /// Nothing read yet.
        case idle
        case loading
        case ready
        case failed(String)
    }

    struct Visible {
        var sections: [LibrarySection] = []
        var itemCount = 0
        var facets: [LibraryFacet: [LibraryFacetValue]] = [:]
        var previewURLs: [URL] = []
        /// Every item's id in the grid's order, and where each is.
        var order: [String] = []
        var places: [String: LibraryPlace] = [:]
    }

    private(set) var phase: Phase = .idle
    private(set) var catalog: LibraryCatalog?
    private(set) var visible = Visible()
    /// What's chosen. Changing it narrows the grid, off the main actor.
    var filter = LibraryFilter() {
        didSet { if filter != oldValue { refreshVisible() } }
    }
    var previewURL: URL?
    /// The item picked out in the grid, by id: where the arrow keys move from, and what the
    /// viewer shows.
    private(set) var selected: String?
    /// The viewer's over the grid, showing `selected`.
    private(set) var isViewing = false
    /// The viewer's been asked to go: it shrinks back into its tile, then calls `viewerClosed`.
    private(set) var isLeavingViewer = false
    /// The viewer's photo is closer than fitted.
    var isZoomed = false
    /// Counts the times zooming's been asked for, from the toolbar or a script: the viewer
    /// zooms in or back out each time it changes.
    private(set) var zoomRequests = 0
    /// Where the selected item's tile is, in All Photos' space, while it's laid out: what the
    /// viewer opens out of and closes back into.
    @ObservationIgnored var selectedFrame: CGRect?
    /// A scan under way, and how far it's got.
    private(set) var scanProgress: LibraryScanner.Progress?
    private(set) var isScanning = false
    private(set) var lastReport: LibraryScanner.Report?
    private(set) var lastScanned: Date?
    /// The roots, in the order their copies are preferred: the import folder, its backup,
    /// then the added locations.
    private(set) var roots: [LibraryRoot] = []
    /// The roots whose drive is connected.
    private(set) var online: Set<String> = []
    /// Where the Lightroom catalog stands, when one's set.
    private(set) var lightroom: LightroomState = .off
    /// The catalog as it was when it was last read.
    private(set) var lightroomRecord: LightroomCatalogRecord?

    enum LightroomState: Equatable, Sendable {
        /// No catalog is set: All Photos goes by the files alone.
        case off
        /// Lightroom has the catalog open. It's read once Lightroom quits; until then what was
        /// read before is shown.
        case waiting
        case reading
        case read
        /// It isn't there, or couldn't be read.
        case failed(String)
    }

    let index: LibraryIndex?
    let indexError: String?
    /// Looks at what's in the photos, after each scan.
    let analysis: PhotoAnalysisModel
    /// Finds photos by a description; nil without a model for it, and then nothing offers to.
    let search: PhotoSearch?
    /// Why Find Similar, or a description, found nothing, to say so.
    var problem: Problem?

    struct Problem {
        let title: String
        let message: String
    }

    /// Whether something's importing or a mirror's copying: a scan waits for it.
    @ObservationIgnored var isBusy: @MainActor () -> Bool = { false }
    /// Whether a mirror's at work at all, if only comparing: making thumbnails waits for that too.
    @ObservationIgnored var isBackingUp: @MainActor () -> Bool = { false }

    @ObservationIgnored private let settings: ImportSettings
    /// Film rolls the library has details for: their frames are dated and described by them.
    @ObservationIgnored private let filmRolls: FilmRollsModel
    /// Renamed rolls already followed, so a move that can't be made isn't tried every read.
    @ObservationIgnored private var followedMoves: Set<String> = []
    @ObservationIgnored private var isShown = false
    /// The panel under the menu bar icon is up (`LibraryFinderSource`).
    @ObservationIgnored private var isFinding = false
    /// The catalog's been read, or read again: the panel lists it for itself.
    @ObservationIgnored var onCatalogChange: @MainActor () -> Void = {}
    /// An item to show in the viewer once the grid has it (`reveal`).
    @ObservationIgnored private var revealing: String?
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var scanAgain = false
    @ObservationIgnored private var scanEverything = false
    @ObservationIgnored private var schedule: Task<Void, Never>?
    @ObservationIgnored private var catalogRead: Task<Void, Never>?
    @ObservationIgnored private var visibleTask: Task<Void, Never>?
    /// Shapes learned from thumbnails, for pictures whose headers didn't say.
    @ObservationIgnored private var aspects: [String: Double] = [:]
    @ObservationIgnored private var learning: [SectionLayout] = []
    @ObservationIgnored private var isLearningAspects = false
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var lightroomTask: Task<Void, Never>?
    @ObservationIgnored private var lightroomObserver: (any NSObjectProtocol)?

    init(settings: ImportSettings, filmRolls: FilmRollsModel) {
        self.settings = settings
        self.filmRolls = filmRolls
        let index: LibraryIndex?
        do {
            if let path = settings.indexPath {
                index = try LibraryIndex(path: path)
            } else {
                index = try LibraryIndex()
                Log.library.notice("The library's index is in memory: a development build needs -indexPath to keep one")
            }
            indexError = nil
        } catch {
            index = nil
            indexError = error.localizedDescription
            Log.library.error("Couldn't open the library's index: \(error.localizedDescription, privacy: .public)")
        }
        self.index = index
        let encoder = Self.photoEncoder(photoModel)
        search = index.flatMap { index in encoder.map { PhotoSearch(index: index, encoder: $0) } }
        analysis = PhotoAnalysisModel(index: index, settings: settings, encoder: encoder)
        analysis.isBusy = { [weak self] in
            guard let self else { return false }
            return isScanning || isBusy()
        }
        analysis.isReadingDrives = { [weak self] in self?.isBackingUp() ?? false }
        analysis.onResults = { [weak self] in
            self?.reloadCatalog()
            Task { await self?.search?.forget() }
        }
        // The moment Lightroom quits, its catalog is whole: read what changed.
        lightroomObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.bundleIdentifier == Mirror.lightroomBundleID else { return }
            MainActor.assumeIsolated { self?.syncLightroom() }
        }
    }

    /// Where the model that finds photos by a description goes: `PhotoModelFolder.defaultURL`, or
    /// `-photoModelPath <dir>` for one launch. A development build only has one when given it.
    let photoModel: PhotoModelFolder? = {
        let compiled: URL
        #if DEBUG
        guard let path = UserDefaults.standard.string(forKey: "photoModelPath") else { return nil }
        compiled = URL.temporaryDirectory.appending(path: "PhotoLibrarian-models", directoryHint: .isDirectory)
        return PhotoModelFolder(url: URL(filePath: path, directoryHint: .isDirectory), compiled: compiled)
        #else
        compiled = URL.cachesDirectory.appending(path: "\(Log.subsystem)/Models", directoryHint: .isDirectory)
        return PhotoModelFolder(url: PhotoModelFolder.defaultURL, compiled: compiled)
        #endif
    }()

    /// The model, when all of it is there. A development build can stand in for it with
    /// `-debugColourEncoder YES`.
    private static func photoEncoder(_ folder: PhotoModelFolder?) -> (any PhotoEncoder)? {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "debugColourEncoder") { return ColourEncoder() }
        #endif
        guard let folder, folder.state == .ready else { return nil }
        return SigLIP2Encoder(folder: folder)
    }

    /// Why photos can't be found by a description, in words for the user; nil when they can.
    var photoModelProblem: String? {
        guard search == nil else { return nil }
        guard index != nil else { return "The library's index couldn't be opened." }
        guard let photoModel else { return "This development build has no model: it needs -photoModelPath." }
        let path = (photoModel.url.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath
        return switch photoModel.state {
        case .ready: "The model is there now. Quit and reopen Photo Librarian to use it."
        case .missing: "Finding photos by a description needs a model that doesn't come with the app. It goes in \(path)."
        case .incomplete(let files): "The model in \(path) isn't complete: missing, or not the right size, is \(files[0])\(files.count > 1 ? " and \(files.count - 1) more" : "")."
        }
    }

    // MARK: What it's made of

    /// The locations changed, or which of them are connected.
    func locationsChanged(_ locations: [Location], offline: Set<String>) {
        let roots = locations.map { LibraryRoot(path: $0.url.folderKey, name: $0.name) }
        let online = Set(locations.filter { !offline.contains($0.id) }.map { $0.url.folderKey })
        let cameOnline = online.subtracting(self.online)
        let rootsChanged = roots != self.roots
        let onlineChanged = online != self.online
        self.roots = roots
        self.online = online
        if rootsChanged {
            reloadCatalog()
        } else if onlineChanged {
            // Tiles show from copies on drives that are there, and fade when none is.
            refreshVisible()
        }
        // A drive that's back may have new photos on it, or have been read while it was away.
        if !cameOnline.isEmpty, lastScanned != nil || isShown { scan() }
    }

    /// Pairs were stacked or unstacked.
    func stackingChanged() {
        reloadCatalog()
    }

    /// A film roll's details changed: its frames are dated and described by them.
    func rollsChanged() {
        reloadCatalog()
    }

    // MARK: Showing

    /// The view's on screen: read the catalog, and the drives if they haven't been.
    func shown() {
        isShown = true
        readForTheFirstTime()
        // Read before this was ever shown, for the panel or `photolib`: laid out now.
        if catalog != nil, phase != .ready { refreshVisible() }
        if lastScanned == nil, !isScanning { scan() }
    }

    func hidden() {
        isShown = false
    }

    /// The panel's up. It lists the same catalog, read now if nothing has read it yet.
    func finderOpened() {
        isFinding = true
        readForTheFirstTime()
    }

    func finderClosed() {
        isFinding = false
    }

    private func readForTheFirstTime() {
        // One that's being read is for whoever asks: the panel, and then the window.
        guard catalog == nil, phase != .loading else { return }
        reloadCatalog()
        syncLightroom()
    }

    /// Shows an item in the viewer, once there's a grid to show it over: `shown` may still have
    /// to lay it out. What the grid's narrowed to is dropped only when it leaves the item out.
    func reveal(_ id: String) {
        revealing = id
        showRevealed()
    }

    private func showRevealed() {
        guard let id = revealing, phase == .ready else { return }
        if visible.places[id] != nil {
            revealing = nil
            view(id)
        } else if filter.isEmpty {
            revealing = nil
        } else {
            clearFilters()
        }
    }

    /// The item's shape: what its headers said, or its thumbnail since.
    func aspect(of item: LibraryItem) -> Double { item.aspect ?? aspects[item.id] ?? 1.5 }

    /// `followRenames` once a scan's gone through every location: only then is a roll whose
    /// folder isn't there renamed, rather than not read yet (`FilmFolders.moved`).
    private func reloadCatalog(followRenames: Bool = false) {
        guard let index else {
            phase = .failed(indexError ?? "The library's index couldn't be opened.")
            return
        }
        guard isShown || isFinding || catalog != nil else {
            // No one's looked at All Photos, so there's no catalog to read; a renamed roll's
            // details still follow it, for Locations and `photolib film`.
            if followRenames { followRenamedRolls(index) }
            return
        }
        if catalog == nil { phase = .loading }
        let previous = catalogRead
        let roots = roots
        let stacked = settings.stackPairs
        let lightroom = lightroomCatalogURL != nil
        catalogRead = Task {
            await previous?.value
            await filmRolls.waitUntilRead()
            let rolls = filmRolls.records
            do {
                let (catalog, moves) = try await Self.readCatalog(
                    index, roots: roots, stacked: stacked, lightroom: lightroom, rolls: rolls, followRenames: followRenames
                )
                self.catalog = catalog
                // Without a catalog, Lightroom's facets have no columns: a choice in one would
                // narrow the grid unseen. Nor has Film without a roll.
                if !catalog.hasLightroom, filter.selected.keys.contains(where: \.isLightroom) {
                    filter.selected = filter.selected.filter { !$0.key.isLightroom }
                }
                if catalog.filmItems == 0, filter.selected[.film] != nil {
                    filter.selected[.film] = nil
                }
                if catalog.analysedItems == 0, filter.selected[.subject] != nil {
                    filter.selected[.subject] = nil
                }
                if catalog.roots.count < 2, filter.selected[.copies] != nil {
                    filter.selected[.copies] = nil
                }
                if catalog.duplicatedItems == 0, filter.selected[.duplicates] != nil {
                    filter.selected[.duplicates] = nil
                }
                refreshVisible()
                onCatalogChange()
                await followMoves(moves)
            } catch {
                phase = .failed(error.localizedDescription)
                onCatalogChange()
                Log.library.error("Couldn't read the library: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Renamed rolls found from the index's file names alone, without a catalog.
    private func followRenamedRolls(_ index: LibraryIndex) {
        let previous = catalogRead
        let roots = roots.map(\.path)
        catalogRead = Task {
            await previous?.value
            await filmRolls.waitUntilRead()
            let rolls = FilmFolders(filmRolls.records)
            guard !rolls.isEmpty else { return }
            do {
                await followMoves(try await Self.renamedRolls(index, roots: roots, rolls: rolls))
            } catch {
                Log.library.error("Couldn't look for renamed rolls: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    @concurrent
    nonisolated static func renamedRolls(
        _ index: LibraryIndex, roots: [String], rolls: FilmFolders
    ) async throws -> [(id: Int64, folder: String)] {
        rolls.moved(folders: try index.fileNames(under: roots), roots: roots)
    }

    /// The catalog, and the film rolls whose folders were renamed (`FilmFolders.moved`).
    @concurrent
    nonisolated static func readCatalog(
        _ index: LibraryIndex, roots: [LibraryRoot], stacked: Bool, lightroom: Bool, rolls: [RollDetailsRecord],
        followRenames: Bool = false
    ) async throws -> (LibraryCatalog, [(id: Int64, folder: String)]) {
        let started = ContinuousClock.now
        let rows = try index.catalogRows(under: roots.map(\.path))
        let photos = lightroom ? try index.lightroomPhotos() : []
        let folders = FilmFolders(rolls)
        let catalog = LibraryCatalog(rows: rows, roots: roots, stacked: stacked, lightroom: photos, rolls: folders, analyses: try index.analyses())
        var moves: [(id: Int64, folder: String)] = []
        if followRenames, !folders.isEmpty {
            let names = Dictionary(grouping: rows, by: \.file.folder).mapValues { Set($0.map(\.file.name)) }
            moves = folders.moved(folders: names, roots: roots.map(\.path))
        }
        Log.library.notice("Read the library: \(rows.count) files, \(catalog.items.count) items in \(ContinuousClock.now - started, privacy: .public)")
        return (catalog, moves)
    }

    /// Rolls found again under another name: their details follow them, once.
    private func followMoves(_ moves: [(id: Int64, folder: String)]) async {
        let new = moves.filter { followedMoves.insert("\($0.id)→\($0.folder)").inserted }
        guard !new.isEmpty else { return }
        await filmRolls.moved(new)
    }

    /// Narrows the catalog and lays it out in days, off the main actor: tens of thousands of
    /// items, each of whose files is found a copy that's connected.
    private func refreshVisible() {
        // For the panel alone it isn't laid out in days: `shown` does that when it's looked at.
        guard let catalog, isShown || phase == .ready else { return }
        visibleTask?.cancel()
        let filter = filter
        let online = online
        visibleTask = Task {
            let days = await Self.days(catalog, filter: filter, online: online)
            guard !Task.isCancelled else { return }
            var visible = Visible(facets: days.facets)
            visible.sections = days.days.map { day in
                LibrarySection(
                    id: day.id,
                    title: day.title,
                    tiles: day.tiles,
                    items: day.items,
                    offline: day.offline,
                    photoCount: day.items.count - day.videoCount,
                    videoCount: day.videoCount,
                    layout: SectionLayout(aspects: day.items.map(aspect(of:)))
                )
            }
            visible.itemCount = days.itemCount
            visible.previewURLs = days.previewURLs
            visible.order = days.order
            visible.places = days.places
            self.visible = visible
            phase = .ready
            // Narrowed out of the grid, or unstacked into another item: nothing's picked.
            if let selected, visible.places[selected] == nil {
                select(nil)
                if isViewing { viewerClosed() }
            }
            showRevealed()
        }
    }

    struct Days: Sendable {
        struct Day: Sendable {
            let id: String
            let title: String
            let items: [LibraryItem]
            let tiles: [FolderItem]
            let offline: Set<String>
            let videoCount: Int
        }

        let days: [Day]
        let facets: [LibraryFacet: [LibraryFacetValue]]
        let itemCount: Int
        let previewURLs: [URL]
        let order: [String]
        let places: [String: LibraryPlace]
    }

    @concurrent
    nonisolated static func days(_ catalog: LibraryCatalog, filter: LibraryFilter, online: Set<String>) async -> Days {
        let result = catalog.apply(filter)
        var previewURLs: [URL] = []
        previewURLs.reserveCapacity(result.items.count)
        var order: [String] = []
        order.reserveCapacity(result.items.count)
        var places: [String: LibraryPlace] = [:]
        places.reserveCapacity(result.items.count)
        // Photos like one are in the order they're like it, not by day; photos that fit a
        // description, the best match first.
        let sections = filter.similar.map { [(id: "similar", title: "Similar to \($0.name)", items: result.items)] }
            ?? filter.described.map { [(id: "described", title: "Best matches for “\($0.words)”", items: result.items)] }
            ?? result.days.map { day, items in
                (id: day.description, title: FolderDate.day(year: day.year, month: day.month, day: day.day).title, items: items)
            }
        let days = sections.enumerated().map { section, entry in
            let (id, title, items) = entry
            let tiles = items.map { item in
                FolderItem(id: item.id, name: item.name, files: item.files(online: online))
            }
            previewURLs.append(contentsOf: tiles.map(\.previewFile.url))
            for (index, tile) in tiles.enumerated() {
                places[tile.id] = LibraryPlace(section: section, index: index, position: order.count)
                order.append(tile.id)
            }
            return Days.Day(
                id: id,
                title: title,
                items: items,
                tiles: tiles,
                offline: Set(items.filter { !$0.roots.contains(where: online.contains) }.map(\.id)),
                videoCount: items.count(where: \.isVideo)
            )
        }
        return Days(
            days: days, facets: result.facets, itemCount: result.items.count, previewURLs: previewURLs,
            order: order, places: places
        )
    }

    /// Which copy a tile shows and where else the photo is, for its hover text. `drive` is
    /// the shown copy's drive, `Extreme SSD`, for the label on the tile; `detail` names the
    /// locations, a line each:
    ///
    ///     Showing: pictures on Extreme SSD
    ///     Also in: lightroom on photography
    func whereabouts(of item: LibraryItem, shown tile: FolderItem) -> (drive: String?, detail: String) {
        let shown = tile.files.first.flatMap(item.root(of:))
        func name(_ root: String) -> String {
            let name = roots.first { $0.path == root }?.name ?? root
            return online.contains(root) ? name : "\(name) (not connected)"
        }
        let others = item.roots.filter { $0 != shown }
        var lines: [String] = []
        if let shown {
            // A location that has it twice doesn't have its only copy.
            let alone = others.isEmpty && !item.duplicatedIn.contains(shown)
            lines.append(alone ? "Showing its only copy: \(name(shown))" : "Showing: \(name(shown))")
        }
        if !others.isEmpty { lines.append("Also in: \(others.map(name).joined(separator: ", "))") }
        // A RAW on both drives beside a JPEG on one: in both, and not all of it.
        if !others.isEmpty, !item.onlyIn.isEmpty {
            lines.append("One of its files is only in: \(item.onlyIn.map(name).joined(separator: ", "))")
        }
        if !item.duplicatedIn.isEmpty {
            lines.append("More than once in: \(item.duplicatedIn.map(name).joined(separator: ", "))")
        }
        return (shown.map { URL(filePath: $0).driveName }, lines.joined(separator: "\n"))
    }

    // MARK: Picking and viewing

    var selectedPlace: LibraryPlace? { selected.flatMap { visible.places[$0] } }

    func select(_ id: String?) {
        guard id != selected else { return }
        selected = id
        // Its tile says where it is once it's laid out.
        selectedFrame = nil
    }

    /// Picks the item `delta` places after the selected one in the grid's order, or the first
    /// when none is. False at either end.
    @discardableResult
    func step(_ delta: Int) -> Bool {
        let order = visible.order
        guard let place = selectedPlace else {
            guard let first = order.first else { return false }
            select(first)
            return true
        }
        let next = place.position + delta
        guard order.indices.contains(next) else { return false }
        select(order[next])
        return true
    }

    func entry(_ id: String) -> LibraryEntry? {
        guard let place = visible.places[id], visible.sections.indices.contains(place.section) else { return nil }
        let section = visible.sections[place.section]
        guard section.tiles.indices.contains(place.index) else { return nil }
        let item = section.items[place.index]
        return LibraryEntry(
            tile: section.tiles[place.index], item: item, position: place.position,
            isOffline: section.offline.contains(item.id)
        )
    }

    func entry(at position: Int) -> LibraryEntry? {
        visible.order.indices.contains(position) ? entry(visible.order[position]) : nil
    }

    /// Shows the item in the viewer, in place of the grid.
    func view(_ id: String) {
        select(id)
        isViewing = true
        isLeavingViewer = false
    }

    /// Back to the grid, at the item the viewer's on.
    func leaveViewer() {
        if isViewing { isLeavingViewer = true }
    }

    /// The viewer's gone.
    func viewerClosed() {
        isViewing = false
        isLeavingViewer = false
        isZoomed = false
        ViewerImages.shared.forgetFullSize()
    }

    func toggleZoom() {
        zoomRequests += 1
    }

    // MARK: Lightroom

    /// The catalog to read, if one's set. A development build reads one only when given
    /// `-lightroomCatalogPath`: the copy it makes is the catalog's whole size, every launch.
    var lightroomCatalogURL: URL? {
        let path = settings.lightroomCatalogPath
        guard !path.isEmpty else { return nil }
        #if DEBUG
        guard settings.isGivenOnCommandLine(ImportSettings.Key.lightroomCatalog) else { return nil }
        #endif
        return URL(filePath: path)
    }

    /// The setting changed: read the new catalog, or forget the old one.
    func lightroomChanged() {
        syncLightroom()
        reloadCatalog()
    }

    /// Reads the catalog again if it's changed since it was read and Lightroom has let go of
    /// it; forgets what was read once no catalog is set. A look at the catalog's size and date
    /// when nothing's changed.
    func syncLightroom() {
        guard let index else { return }
        let previous = lightroomTask
        lightroomTask = Task {
            await previous?.value
            let catalog = lightroomCatalogURL
            let running = NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == Mirror.lightroomBundleID }
            if catalog != nil, !running, lightroomRecord == nil { lightroom = .reading }
            let sync = await Self.syncLightroom(index, catalog: catalog, lightroomIsRunning: running) { [weak self] in
                Task { @MainActor in self?.lightroom = .reading }
            }
            lightroom = sync.state
            lightroomRecord = sync.record
            if sync.changed { reloadCatalog() }
        }
    }

    struct LightroomSync: Sendable {
        var state: LightroomState
        var record: LightroomCatalogRecord?
        /// What the index holds of Lightroom changed: the catalog's to be read again.
        var changed = false
    }

    @concurrent
    nonisolated static func syncLightroom(
        _ index: LibraryIndex, catalog: URL?, lightroomIsRunning: Bool, reading: @Sendable () -> Void
    ) async -> LightroomSync {
        var known = try? index.lightroomCatalog()
        var forgot = false
        // No catalog, or another one than was read: what was read isn't what's set.
        if let record = known, record.path != catalog?.path(percentEncoded: false) {
            try? index.forgetLightroom()
            known = nil
            forgot = true
        }
        guard let catalog else { return LightroomSync(state: .off, changed: forgot) }
        if lightroomIsRunning { return LightroomSync(state: .waiting, record: known, changed: forgot) }
        switch LightroomCatalog.state(of: catalog) {
        case .missing:
            let message = "\(catalog.lastPathComponent) isn't there: is its drive connected?"
            return LightroomSync(state: .failed(message), record: known, changed: forgot)
        case .inUse:
            return LightroomSync(state: .waiting, record: known, changed: forgot)
        case .closed(let size, let modified):
            if let known, known.size == size, known.modified == modified {
                return LightroomSync(state: .read, record: known, changed: forgot)
            }
            reading()
            do {
                let photos = try await LightroomCatalog.read(catalog)
                let record = LightroomCatalogRecord(
                    path: catalog.path(percentEncoded: false), size: size, modified: modified, photos: photos.count
                )
                try index.replaceLightroom(record, photos: photos)
                return LightroomSync(state: .read, record: record, changed: true)
            } catch LightroomCatalog.ReadError.changedWhileCopied, LightroomCatalog.ReadError.inUse {
                return LightroomSync(state: .waiting, record: known, changed: forgot)
            } catch {
                Log.library.error("Couldn't read \(catalog.path(percentEncoded: false), privacy: .public): \(error.localizedDescription, privacy: .public)")
                return LightroomSync(state: .failed(error.localizedDescription), record: known, changed: forgot)
            }
        }
    }

    /// Catalogs that might be the one to use: those in `~/Pictures/Lightroom`, where Lightroom
    /// makes its first, and in the folders mirrors back up while waiting for Lightroom.
    @concurrent
    nonisolated static func suggestedCatalogs(mirrorSources: [String]) async -> [URL] {
        let folders = [URL.picturesDirectory.appending(path: "Lightroom", directoryHint: .isDirectory)]
            + mirrorSources.map { URL(filePath: $0, directoryHint: .isDirectory) }
        var found: [(url: URL, modified: Date)] = []
        for folder in folders {
            let urls = (try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]
            )) ?? []
            for url in urls where url.pathExtension.lowercased() == "lrcat" {
                let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                found.append((url, modified ?? .distantPast))
            }
        }
        var seen = Set<String>()
        return found.sorted { $0.modified > $1.modified }.map(\.url).filter { seen.insert($0.path(percentEncoded: false)).inserted }
    }

    // MARK: Narrowing

    func setSelection(_ values: Set<String>, for facet: LibraryFacet) {
        filter.selected[facet] = values.isEmpty ? nil : values
    }

    /// The setting to look at what's in photos was turned on or off.
    func analysisSettingChanged() {
        if settings.analysePhotos {
            // Before the first scan there's nothing new to look at, and the scan starts a pass.
            if lastScanned != nil { analysis.startOnItsOwn(under: roots.map(\.path)) }
        } else {
            analysis.cancel()
        }
    }

    /// How many photos Find Similar shows: the nearest, however near they are.
    static let similarCount = 100

    /// Narrows All Photos to the photos that look most like one, that one first. A photo that
    /// hasn't been looked at yet is looked at now, from its thumbnail.
    func findSimilar(to id: String) {
        guard let item = entry(id)?.item else { return }
        Task {
            do {
                guard let photos = try await similar(to: item, limit: Self.similarCount) else {
                    problem = Problem(
                        title: "Nothing to Compare Yet",
                        message: "\(item.name) hasn't been looked at yet. Photos are looked at in the background, once they have a thumbnail on this Mac."
                    )
                    return
                }
                // On its own: with other facets still chosen, few of the hundred would be left.
                filter = LibraryFilter(similar: LibraryFilter.Similar(id: item.id, name: item.name, photos: photos))
                leaveViewer()
            } catch {
                problem = Problem(title: "Nothing to Compare Yet", message: error.localizedDescription)
            }
        }
    }

    /// Narrows All Photos to the photos the words describe, best match first. The facets chosen
    /// stay chosen; the words go from the search field, where they'd have to be in a name too.
    func find(described words: String) {
        guard let search else { return }
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        searchTask?.cancel()
        searchTask = Task {
            do {
                let scores = try await search.matches(words)
                guard !Task.isCancelled else { return }
                filter = LibraryFilter(selected: filter.selected, described: LibraryFilter.Described(words: words, scores: scores))
            } catch {
                guard !Task.isCancelled else { return }
                problem = Problem(title: "Couldn't Search by Description", message: error.localizedDescription)
            }
        }
    }

    /// The photos nearest to an item, itself first; nil when it hasn't been looked at and has
    /// no thumbnail to look at now.
    func similar(to item: LibraryItem, limit: Int) async throws -> [SimilarPhoto]? {
        guard let index else { return nil }
        if let found = try await Self.similar(index, to: item.analysis?.fingerprints ?? [], limit: limit) { return found }
        guard !item.isVideo, let print = try await analysis.analyseNow(item) else { return nil }
        reloadCatalog()
        return try await Self.similar(index, to: [print.fingerprint], limit: limit)
    }

    @concurrent
    nonisolated private static func similar(
        _ index: LibraryIndex, to fingerprints: [String], limit: Int
    ) async throws -> [SimilarPhoto]? {
        for fingerprint in fingerprints {
            if let print = try index.featurePrint(fingerprint) { return try index.similar(to: print, limit: limit) }
        }
        return nil
    }

    func clearFilters() {
        searchTask?.cancel()
        filter = LibraryFilter()
    }

    // MARK: Shapes

    /// A thumbnail's been shown, of a picture whose headers didn't say its shape. Taken a
    /// screenful at a time, as Locations does.
    func learnAspect(_ aspect: Double, of item: FolderItem, at index: Int, in layout: SectionLayout) {
        guard aspect.isFinite, aspect > 0 else { return }
        aspects[item.id] = aspect
        guard layout.learn(aspect, at: index) else { return }
        if !learning.contains(where: { $0 === layout }) { learning.append(layout) }
        guard !isLearningAspects else { return }
        isLearningAspects = true
        Task {
            try? await Task.sleep(for: .milliseconds(80))
            for layout in learning { layout.applyLearned() }
            learning = []
            isLearningAspects = false
        }
    }

    // MARK: Scanning

    /// Scans on their own: a couple of minutes after launch, then every six hours. A
    /// development build only with `-indexPath`: its index is otherwise gone when it quits,
    /// and it has no business reading the archive on its own.
    func startSchedule() {
        #if DEBUG
        guard settings.indexPath != nil else { return }
        #endif
        schedule = Task {
            try? await Task.sleep(for: .seconds(120))
            while !Task.isCancelled {
                scan()
                try? await Task.sleep(for: .seconds(6 * 3600))
            }
        }
    }

    /// Something's changed on the drives — an import, a mirror's copies. Scans once whatever's
    /// running now is done; the folders that didn't change cost a question each.
    func drivesChanged() {
        #if DEBUG
        guard settings.indexPath != nil || lastScanned != nil else { return }
        #endif
        scan()
    }

    /// Goes through every root. With `everything`, every folder is read again whatever its
    /// date says (`LibraryScanner`). One at a time: asked for while one runs, another
    /// follows it.
    func scan(everything: Bool = false) {
        guard let index, !roots.isEmpty else { return }
        if scanTask != nil {
            scanAgain = true
            scanEverything = scanEverything || everything
            return
        }
        isScanning = true
        scanTask = Task {
            var everything = everything
            repeat {
                scanAgain = false
                while isBusy(), !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(30))
                }
                if Task.isCancelled { break }
                await runScan(index, everything: everything)
                everything = scanEverything
                scanEverything = false
            } while scanAgain && !Task.isCancelled
            scanTask = nil
            isScanning = false
        }
    }

    func cancelScan() {
        scanTask?.cancel()
    }

    /// Scans, as the window's Update Library does, and waits for it: for `photolib`. Asked
    /// for while one runs, it waits for the one that follows. Nil when there's no index.
    func scanAndWait(everything: Bool = false) async -> LibraryScanner.Report? {
        guard index != nil else { return nil }
        scan(everything: everything)
        await scanTask?.value
        // And the rolls it found renamed, so `photolib film` has them at once.
        await catalogRead?.value
        return lastReport
    }

    /// The catalog the window shows, read now if it hasn't been: `photolib` can ask before
    /// the view's ever been opened.
    func currentCatalog() async throws -> LibraryCatalog {
        guard let index else { throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey: indexError ?? "No index."]) }
        await catalogRead?.value
        if let catalog { return catalog }
        await filmRolls.waitUntilRead()
        let (catalog, _) = try await Self.readCatalog(
            index, roots: roots, stacked: settings.stackPairs, lightroom: lightroomCatalogURL != nil, rolls: filmRolls.records
        )
        if self.catalog == nil {
            self.catalog = catalog
            if isShown { refreshVisible() }
            onCatalogChange()
        }
        return catalog
    }

    private func runScan(_ index: LibraryIndex, everything: Bool) async {
        let roots = roots
        let urls = roots.map { URL(filePath: $0.path, directoryHint: .isDirectory) }
        scanProgress = LibraryScanner.Progress()
        let shown = ProgressThrottle<LibraryScanner.Progress> { [weak self] progress in
            guard let self, self.isScanning else { return }
            self.scanProgress = progress
        }
        // The grid fills as a first scan goes: what's found so far, every few seconds.
        let filling = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(8))
                if !Task.isCancelled, isShown || isFinding { reloadCatalog() }
            }
        }
        let report = await Self.scan(index, urls, everything: everything, keeping: roots.map(\.path)) { progress in
            Task { @MainActor in shown.send(progress) }
        }
        filling.cancel()
        scanProgress = nil
        lastReport = report
        if !report.cancelled { lastScanned = .now }
        reloadCatalog(followRenames: !report.cancelled)
        syncLightroom()
        if !report.cancelled { analysis.startOnItsOwn(under: roots.map(\.path)) }
    }

    @concurrent
    nonisolated static func scan(
        _ index: LibraryIndex, _ roots: [URL], everything: Bool, keeping: [String],
        progress: @escaping @Sendable (LibraryScanner.Progress) -> Void
    ) async -> LibraryScanner.Report {
        let report = await LibraryScanner(index: index).scan(roots, everything: everything, progress: progress)
        do {
            try index.prune(keeping: keeping)
        } catch {
            Log.library.error("Couldn't tidy the library's index: \(error.localizedDescription, privacy: .public)")
        }
        return report
    }
}
