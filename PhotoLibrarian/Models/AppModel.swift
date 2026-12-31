import AppKit
import Foundation
import Observation
import PhotoLibrarianCore

enum SidebarItem: Hashable {
    case source(String)
    /// A location, at one of its folders: the location's own id, and the folder's `folderKey`.
    case location(String, folder: String)
    /// Every photo in every location, each once.
    case library
    case photos
    case backup
    case history
}

/// App-wide state: which cards are in, whether the destinations are reachable, and the
/// import history.
@MainActor @Observable
final class AppModel {
    private(set) var sources: [ImportModel] = []
    var selection: SidebarItem? {
        didSet { if selection != oldValue { selectionChanged() } }
    }
    private(set) var history: [SessionSummary] = []
    private(set) var primaryOnline = false
    private(set) var backupOnline = false
    /// Backups that waited for their drive, running now.
    private(set) var backupProgress: ImportProgress? {
        didSet {
            let running = backupProgress != nil
            if running != isRunningPendingBackups { isRunningPendingBackups = running }
        }
    }
    /// Whether `backupProgress` is set. What the menu bar icon and the toolbars go by, so
    /// they don't redraw for every file it copies.
    private(set) var isRunningPendingBackups = false
    private(set) var lastBackupReport: ImportReport?
    /// The import folder, its backup, and folders added to explore.
    private(set) var locations: [Location] = []
    /// Locations whose drive or share isn't there. Empty until checked, so a location only
    /// shows as offline once it's known to be.
    private(set) var offlineLocations: Set<String> = []

    let settings: ImportSettings
    let store: LibraryStore?
    let storeError: String?
    /// Asks for access only when it's first shown.
    let photos: PhotosLibraryModel
    /// The mirrors: the archive's second copy of everything.
    let backup: BackupModel
    /// Every photo in every location, each once however many drives hold a copy.
    let library: LibraryModel
    /// The film rolls the library has details for.
    let filmRolls: FilmRollsModel
    /// What waits for Lightroom Classic's plug-in to add to its catalog.
    let lightroom: LightroomHandoffModel
    /// Photos on their way to other apps, dragged or copied.
    let handout = PhotoHandout()
    let windows = WindowPresenter()
    /// The panel under the menu bar icon, to find a photo and drag it out.
    let finder: FinderModel
    /// The icon itself, once the app has launched.
    @ObservationIgnored var menuBar: MenuBarItem?
    let loginItem = LoginItem()
    /// The shortcut that brings up the place to find a photo, from any app.
    let finderShortcut: FinderShortcutModel
    /// Looks for a newer version, in a copy made to be given out.
    let updates = Updates()

    @ObservationIgnored private var monitor: VolumeMonitor?
    @ObservationIgnored private var isResumingBackups = false
    /// The latest read of the history. Each waits for the one before, so an older read
    /// never lands after a newer one.
    @ObservationIgnored private var historyRead: Task<Void, Never>?
    /// One for every location, kept while the app runs: each holds its tree in the sidebar
    /// and what it's read.
    @ObservationIgnored private var locationModels: [String: LocationModel] = [:]

    init() {
        // Before anything asks which drive a folder is on, or whether it's there.
        VolumeMonitor.rememberMountPoints()
        let settings = ImportSettings()
        self.settings = settings
        do {
            store = try LibraryStore(path: settings.libraryPath)
            storeError = nil
        } catch {
            store = nil
            storeError = error.localizedDescription
            Log.store.error("Couldn't open \(settings.libraryPath, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
        finderShortcut = FinderShortcutModel(settings: settings)
        photos = PhotosLibraryModel(settings: settings, store: store)
        backup = BackupModel(settings: settings, store: store)
        filmRolls = FilmRollsModel(store: store)
        lightroom = LightroomHandoffModel(settings: settings, store: store)
        library = LibraryModel(settings: settings, filmRolls: filmRolls)
        let librarySource = LibraryFinderSource(library: library)
        let photosSource = PhotosFinderSource(photos: photos, settings: settings, downloads: handout.downloads)
        finder = FinderModel(sources: [librarySource, photosSource], showing: settings.finderPlace, handout: handout)
        finder.onShow = { settings.finderPlace = $0 }
        photosSource.onView = { [weak self] in self?.viewInPhotos($0, isVideo: $1) }
        photosSource.onListed = { [weak self] in self?.finder.timing.listed($0) }
        librarySource.onView = { [weak self] in self?.viewInWindow($0) }
        librarySource.onListed = { [weak self] in self?.finder.timing.listed($0) }
        finderShortcut.onPress = { [weak self] in self?.showFinder(toggling: true) }
        filmRolls.onChange = { [weak self] in self?.library.rollsChanged() }
        filmRolls.refresh()
        let monitor = VolumeMonitor()
        monitor.onChange = { [weak self] in self?.volumesChanged() }
        self.monitor = monitor
        handout.archiveRoots = { [weak self] in self?.archiveRoots ?? ArchiveRoots([]) }
        photos.importer.onImported = { [weak self] in
            self?.refreshHistory()
            self?.refreshDestinations()
            self?.backup.importFinished()
            self?.library.drivesChanged()
            self?.lightroom.refresh()
        }
        backup.isImporting = { [weak self] in
            guard let self else { return false }
            return isImporting || isRunningPendingBackups
        }
        backup.onShowBackup = { [weak self] in self?.showBackup() }
        backup.onCopied = { [weak self] in self?.library.drivesChanged() }
        // Reading the drives while they're being written to slows both: a scan waits.
        library.isBusy = { [weak self] in
            guard let self else { return false }
            return isImporting || isRunningPendingBackups || backup.isCopying
        }
        library.isBackingUp = { [weak self] in self?.isBackingUp ?? false }
        // An import the app was stopped in the middle of would look as if it's still going.
        if let store {
            do {
                let closed = try store.closeUnfinishedImports()
                if closed > 0 { Log.store.notice("Closed \(closed) imports the app was stopped in the middle of") }
            } catch {
                Log.store.error("Couldn't close unfinished imports: \(error.localizedDescription, privacy: .public)")
            }
        }
        refreshHistory()
        lightroom.refresh()
        // What's linked to iCloud Photos, for Locations to show each original's exports.
        // Only the app's own records: Photos isn't asked for anything until its view opens.
        photos.importer.reloadArchive()
        refreshDestinations()
        refreshCards(bringForward: false)
        backup.start()
        library.startSchedule()
        Task { await ThumbnailLoader.shared.keepWithinBudget() }
        #if DEBUG
        DebugMirrors.runIfRequested(backup)
        DebugSnapshots.startIfRequested(windows: windows)
        DebugAutoScroll.startIfRequested()
        if let folder = UserDefaults.standard.string(forKey: "debugOpenFolder") {
            openFolder(URL(filePath: folder, directoryHint: .isDirectory))
        }
        if UserDefaults.standard.bool(forKey: "debugShowPhotos") { selection = .photos }
        if UserDefaults.standard.bool(forKey: "debugShowLibrary") { selection = .library }
        DebugLibrary.applyIfRequested(library)
        DebugLibrary.runViewerScript(library)
        DebugDragOut.runIfRequested(library, handout: handout)
        if UserDefaults.standard.bool(forKey: "debugShowBackup") { selection = .backup }
        if let path = UserDefaults.standard.string(forKey: "debugShowLocation") {
            let folder = URL(filePath: path, directoryHint: .isDirectory)
            reveal(folder)
            if let model = location(containing: folder).flatMap({ locationModels[$0.id] }) {
                DebugLibrary.runViewerScript(model)
                DebugDragOut.runIfRequested(model, handout: handout)
            }
        }
        // `-debugStraighten <scan>` opens the scan's folder in Locations with the scan in the
        // straightening view, as "Straighten…" in its tile's menu would.
        if let path = UserDefaults.standard.string(forKey: "debugStraighten") {
            let url = URL(filePath: path)
            if reveal(file: url), let location = location(containing: url.deletingLastPathComponent()) {
                locationModels[location.id]?.straighten(fileAt: url)
            }
        }
        DebugIsolation.scheduleCardInsert { [weak self] in self?.volumesChanged() }
        #endif
    }

    /// Where nothing but an import or a mirror may put a file: the import and backup folders, mirror
    /// ends, locations and open sources.
    var archiveRoots: ArchiveRoots {
        ArchiveRoots(
            [settings.primaryRootPath, settings.backupRootPath] + settings.locationPaths
                + settings.mirrors.flatMap { [$0.source, $0.destination] }
                + sources.map { $0.source.url.path(percentEncoded: false) }
        )
    }

    var cards: [ImportModel] { sources.filter(\.source.isCard) }

    var pendingBackups: Int { history.reduce(0) { $0 + $1.pendingBackups } }

    /// Anything importing: a card, a folder, or iCloud Photos.
    var isImporting: Bool { sources.contains(where: \.isImporting) || photos.importer.isBusy }

    /// Anything backing up: imports' backups that waited for their drive, or a mirror.
    var isBackingUp: Bool { isRunningPendingBackups || backup.isBusy }

    func model(for id: String) -> ImportModel? { sources.first { $0.id == id } }

    /// Shows a card or folder in the window, opening it if it's closed.
    func show(_ model: ImportModel) {
        selection = .source(model.id)
        windows.showMain()
    }

    func showBackup() {
        selection = .backup
        windows.showMain()
    }

    // MARK: Copying

    /// The grid in the window, when it has a photo picked: what Edit › Copy copies from.
    var pickedFrom: (any PhotoViewing)? {
        let grid: (any PhotoViewing)?
        switch selection {
        case .library: grid = library
        case .location(let id, _): grid = locationModels[id].flatMap { $0.straightening == nil ? $0 : nil }
        default: grid = nil
        }
        return grid?.selected == nil ? nil : grid
    }

    func copyPicked() {
        guard let grid = pickedFrom, let id = grid.selected else { return }
        handout.copy { try grid.handout(id) }
    }

    // MARK: Finding a photo

    /// Brings up the panel under the menu bar icon, ready to type in: what the shortcut and
    /// `photolib open finder` do, and the one method that decides what that place is.
    ///
    /// `toggling` is the shortcut, whose second press puts away what the first brought up;
    /// a script asks to see it, whatever's there.
    func showFinder(toggling: Bool = false) {
        menuBar?.showFinder(toggling: toggling)
    }

    /// Shows a photo the panel found in the window's viewer, over All Photos.
    private func viewInWindow(_ id: String) {
        // The removal sheet is on iCloud Photos, and would go with it.
        if !photos.removal.isPresented {
            selection = .library
            library.reveal(id)
        }
        windows.showMainWithKeyboard()
    }

    /// Shows an asset the panel found in the window's iCloud Photos view, selected.
    private func viewInPhotos(_ id: String, isVideo: Bool) {
        // The removal sheet is about what was selected.
        if !photos.removal.isPresented { showInPhotos(id, isVideo: isVideo) }
        windows.showMainWithKeyboard()
    }

    /// Shows iCloud Photos in the window, which is where access to it is asked for.
    func askForPhotos() {
        selection = .photos
        windows.showMainWithKeyboard()
    }

    /// Shows the photo an export the panel found was made from.
    func showOriginalInWindow(of assetID: String) {
        if !photos.removal.isPresented { showOriginal(of: assetID) }
        windows.showMainWithKeyboard()
    }

    /// Shows a photo the panel found in its folder; in the Finder, when no location has it.
    func showInLocations(_ tile: FolderItem) {
        if !photos.removal.isPresented, !reveal(file: tile.files[0].url) {
            NSWorkspace.shared.activateFileViewerSelecting(tile.files.map(\.url))
            return
        }
        windows.showMainWithKeyboard()
    }

    // MARK: Cards

    private func volumesChanged() {
        refreshDestinations()
        refreshCards(bringForward: true)
        backup.volumesChanged()
    }

    func refreshCards(bringForward: Bool) {
        Task {
            var cards = await VolumeMonitor.mountedCards()
            #if DEBUG
            if let card = DebugIsolation.insertedCard { cards.append(card) }
            #endif
            apply(cards, bringForward: bringForward)
        }
    }

    private func apply(_ cards: [MountedCard], bringForward: Bool) {
        #if DEBUG
        let cards = cards.filter(DebugIsolation.allows)
        #endif
        let mounted = Set(cards.map(\.id))
        // A card that was pulled goes away, unless it's mid-import — that fails on its own
        // and says so.
        sources.removeAll { $0.source.isCard && !mounted.contains($0.id) && !$0.isImporting }
        if case .source(let id)? = selection, model(for: id) == nil { selection = fallbackSelection }

        for card in cards where model(for: card.id) == nil {
            let model = makeModel(.card(card))
            sources.append(model)
            model.load()
            Log.cards.notice("Card mounted: \(card.name, privacy: .public)")
            if bringForward && settings.openOnCardInsert { show(model) }
        }
        if selection == nil { selection = fallbackSelection }
    }

    /// What the window shows when nothing else is chosen: a card or folder that's open —
    /// that's what the window's for then — and otherwise All Photos. Nothing, and so the
    /// setup, until there's a location to show.
    private var fallbackSelection: SidebarItem? {
        if let first = sources.first { return .source(first.id) }
        return locations.isEmpty ? nil : .library
    }

    /// Opens a folder to import from. `photolib` opens one without showing it: the window
    /// stays where the user left it.
    @discardableResult
    func openFolder(_ url: URL, show: Bool = true) -> ImportModel {
        let id = url.path(percentEncoded: false)
        let model = model(for: id) ?? {
            let model = makeModel(.folder(url))
            sources.append(model)
            model.load()
            return model
        }()
        if show { selection = .source(id) }
        return model
    }

    func close(_ model: ImportModel) {
        sources.removeAll { $0 === model }
        if selection == .source(model.id) { selection = fallbackSelection }
    }

    private func makeModel(_ source: ImportSource) -> ImportModel {
        ImportModel(source: source, settings: settings, store: store) { [weak self] in
            self?.refreshHistory()
            self?.refreshDestinations()
            self?.backup.importFinished()
            self?.library.drivesChanged()
            self?.filmRolls.refresh()
            self?.lightroom.refresh()
        }
    }

    // MARK: Destinations

    func settingsChanged() {
        refreshDestinations()
        // Set up for the first time: there's a library to show now.
        if selection == nil { selection = fallbackSelection }
        for source in sources { source.replan() }
        backup.volumesChanged()
    }

    func refreshDestinations() {
        refreshLocations()
        let primary = settings.primary
        let backup = settings.backup
        Task {
            let status = await Self.availability(primary, backup)
            primaryOnline = status.primary
            backupOnline = status.backup
            // What's owed is in the history, and an import just finished may still be
            // reading it.
            await historyRead?.value
            if status.backup, pendingBackups > 0 { await resumePendingBackups() }
        }
    }

    /// Off the main actor: asking an asleep NAS whether a folder exists can take seconds.
    @concurrent
    nonisolated static func availability(_ primary: Destination?, _ backup: Destination?) async -> (primary: Bool, backup: Bool) {
        (primary?.isAvailable ?? false, backup?.isAvailable ?? false)
    }

    // MARK: Locations

    func locationModel(for id: String) -> LocationModel? {
        locationModels[id]
    }

    /// Adds a folder to explore. `photolib` adds one without showing it.
    func addLocation(_ url: URL, show: Bool = true) {
        let location = Location(path: url.path(percentEncoded: false), role: .added)
        if !locations.contains(where: { $0.id == location.id }) {
            settings.locationPaths.append(location.id)
            refreshLocations()
        }
        if show { selection = .location(location.id, folder: location.url.folderKey) }
    }

    /// Takes it off the list. The folder itself is left exactly as it is.
    func removeLocation(_ location: Location) {
        settings.locationPaths.removeAll { Location.url($0) == location.url }
        refreshLocations()
    }

    /// Opens the location a folder is in, at that folder.
    func reveal(_ folder: URL) {
        guard let location = location(containing: folder) else { return }
        selection = .location(location.id, folder: folder.folderKey)
    }

    /// Opens the location a file is in, at its folder, with the file's tile picked out.
    /// False when no location has it.
    @discardableResult
    func reveal(file url: URL) -> Bool {
        let folder = url.deletingLastPathComponent()
        guard let location = location(containing: folder), let model = locationModels[location.id] else { return false }
        selection = .location(location.id, folder: folder.folderKey)
        model.highlight(url)
        return true
    }

    /// The innermost location a folder is at or beneath.
    private func location(containing folder: URL) -> Location? {
        // By path component: `pictures2` isn't inside `pictures`.
        let target = Location.url(folder.path(percentEncoded: false)).pathComponents
        return locations
            .filter { target.starts(with: $0.url.pathComponents) && locationModels[$0.id] != nil }
            .max { $0.url.pathComponents.count < $1.url.pathComponents.count }
    }

    // MARK: Originals of exports

    /// Shows the photo an iCloud Photos export was made from, in Locations: the first copy
    /// that's there, the import folder's before the backup's. With every drive it's on
    /// unplugged, the import folder's, offline; somewhere no location covers, the Finder.
    func showOriginal(of assetID: String) {
        guard let paths = photos.importer.exports[assetID]?.sourcePaths, !paths.isEmpty else { return }
        Task {
            let url = URL(filePath: await Self.firstPresent(paths) ?? paths[0])
            if !reveal(file: url) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
    }

    func showOriginalInFinder(of assetID: String) {
        guard let paths = photos.importer.exports[assetID]?.sourcePaths, !paths.isEmpty else { return }
        Task {
            guard let path = await Self.firstPresent(paths) else {
                NSSound.beep()
                return
            }
            NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: path)])
        }
    }

    /// Shows an iCloud Photos asset — an export, from its original's tile in Locations, or what the
    /// panel found — selected, with its day in view.
    func showInPhotos(_ assetID: String, isVideo: Bool = false) {
        selection = .photos
        photos.reveal(assetID, isVideo: isVideo)
        windows.showMain()
    }

    /// Off the main actor: an asleep NAS can take seconds to answer.
    @concurrent
    nonisolated static func firstPresent(_ paths: [String]) async -> String? {
        paths.first { FileManager.default.fileExists(atPath: $0) }
    }

    /// The sidebar picked a folder, or a location's own folder: show it.
    private func selectionChanged() {
        guard case .location(let id, let folder)? = selection, let model = locationModels[id] else { return }
        model.reveal(URL(filePath: folder, directoryHint: .isDirectory))
    }

    private func refreshLocations() {
        let locations = Location.all(settings)
        if locations != self.locations { self.locations = locations }
        let ids = Set(locations.map(\.id))
        locationModels = locationModels.filter { ids.contains($0.key) }
        for location in locations where locationModels[location.id] == nil {
            let model = LocationModel(location: location, settings: settings)
            let id = location.id
            // Moving around inside the view — a folder tile, the path bar — moves the
            // sidebar's selection with it.
            model.onNavigate = { [weak self] folder in
                let item = SidebarItem.location(id, folder: folder.folderKey)
                if self?.selection != item { self?.selection = item }
            }
            locationModels[id] = model
        }
        if case .location(let id, _)? = selection, !ids.contains(id) { selection = fallbackSelection }
        let urls = locations.map(\.url)
        Task {
            let offline = await Self.offlineFolders(urls)
            if offline != offlineLocations { offlineLocations = offline }
            for (id, model) in locationModels { model.availabilityChanged(isOnline: !offline.contains(id)) }
            library.locationsChanged(self.locations, offline: offline)
        }
    }

    /// Off the main actor, like `availability`. A folder left at an unplugged drive's
    /// mount point is offline, not an empty location.
    @concurrent
    nonisolated static func offlineFolders(_ urls: [URL]) async -> Set<String> {
        Set(urls.filter { !$0.isAvailableFolder }.map { $0.path(percentEncoded: false) })
    }

    // MARK: History and backups

    /// Reads the history off the main actor: it adds up every file ever imported.
    func refreshHistory() {
        guard let store else { return }
        let previous = historyRead
        historyRead = Task {
            await previous?.value
            if let sessions = await Self.sessions(in: store) { history = sessions }
        }
    }

    @concurrent
    nonisolated static func sessions(in store: LibraryStore) async -> [SessionSummary]? {
        do {
            return try store.sessions()
        } catch {
            Log.store.error("Couldn't read history: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// Runs the backups that had to wait for their drive. Nil when they're running already.
    @discardableResult
    func resumePendingBackups() async -> ImportReport? {
        guard !isResumingBackups, let store else { return nil }
        isResumingBackups = true
        // A mirror copying into the backup could be writing these very files: its compare
        // sees them missing too. It waits for this in turn (`BackupModel.isImporting`).
        while backup.isCopying {
            do {
                try await Task.sleep(for: .seconds(5))
            } catch {
                isResumingBackups = false
                return nil
            }
        }
        backupProgress = ImportProgress(
            stage: .backingUp, filesDone: 0, fileCount: pendingBackups, bytesDone: 0, byteCount: 0, currentFile: nil
        )
        let shown = ProgressThrottle<ImportProgress> { [weak self] progress in
            guard let self, self.isResumingBackups else { return }
            self.backupProgress = progress
        }
        // To the backup folder as it's set now, for a backup whose own root isn't there: a
        // share can be mounted somewhere else since the import.
        let report = await Importer(store: store).resumePendingBackups(into: settings.backup) { progress in
            Task { @MainActor in shown.send(progress) }
        }
        isResumingBackups = false
        backupProgress = nil
        if report.backedUp + report.alreadyBackedUp > 0 || !report.failures.isEmpty {
            lastBackupReport = report
        }
        refreshHistory()
        for source in sources { source.backupsCaughtUp() }
        photos.importer.reloadArchive()
        return report
    }
}
