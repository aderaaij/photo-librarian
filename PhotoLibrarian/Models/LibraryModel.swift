import Foundation
import Observation
import PhotoLibrarianCore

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
    }

    private(set) var phase: Phase = .idle
    private(set) var catalog: LibraryCatalog?
    private(set) var visible = Visible()
    /// What's chosen. Changing it narrows the grid, off the main actor.
    var filter = LibraryFilter() {
        didSet { if filter != oldValue { refreshVisible() } }
    }
    var previewURL: URL?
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

    let index: LibraryIndex?
    let indexError: String?
    /// Whether something's importing or a mirror's copying: a scan waits for it.
    @ObservationIgnored var isBusy: @MainActor () -> Bool = { false }

    @ObservationIgnored private let settings: ImportSettings
    @ObservationIgnored private var isShown = false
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

    init(settings: ImportSettings) {
        self.settings = settings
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

    // MARK: Showing

    /// The view's on screen: read the catalog, and the drives if they haven't been.
    func shown() {
        isShown = true
        if catalog == nil { reloadCatalog() }
        if lastScanned == nil, !isScanning { scan() }
    }

    func hidden() {
        isShown = false
    }

    private func reloadCatalog() {
        guard let index else {
            phase = .failed(indexError ?? "The library's index couldn't be opened.")
            return
        }
        guard isShown || catalog != nil else { return }
        if catalog == nil { phase = .loading }
        let previous = catalogRead
        let roots = roots
        let stacked = settings.stackPairs
        catalogRead = Task {
            await previous?.value
            do {
                let catalog = try await Self.readCatalog(index, roots: roots, stacked: stacked)
                self.catalog = catalog
                refreshVisible()
            } catch {
                phase = .failed(error.localizedDescription)
                Log.library.error("Couldn't read the library: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    @concurrent
    nonisolated static func readCatalog(_ index: LibraryIndex, roots: [LibraryRoot], stacked: Bool) async throws -> LibraryCatalog {
        let started = ContinuousClock.now
        let rows = try index.catalogRows(under: roots.map(\.path))
        let catalog = LibraryCatalog(rows: rows, roots: roots, stacked: stacked)
        Log.library.notice("Read the library: \(rows.count) files, \(catalog.items.count) items in \(ContinuousClock.now - started, privacy: .public)")
        return catalog
    }

    /// Narrows the catalog and lays it out in days, off the main actor: tens of thousands of
    /// items, each of whose files is found a copy that's connected.
    private func refreshVisible() {
        guard let catalog else { return }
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
                    layout: SectionLayout(aspects: day.items.map { $0.aspect ?? aspects[$0.id] ?? 1.5 })
                )
            }
            visible.itemCount = days.itemCount
            visible.previewURLs = days.previewURLs
            self.visible = visible
            phase = .ready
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
    }

    @concurrent
    nonisolated static func days(_ catalog: LibraryCatalog, filter: LibraryFilter, online: Set<String>) async -> Days {
        let result = catalog.apply(filter)
        var previewURLs: [URL] = []
        previewURLs.reserveCapacity(result.items.count)
        let days = result.days.map { day, items in
            let tiles = items.map { item in
                FolderItem(id: item.id, name: item.name, files: item.files(online: online))
            }
            previewURLs.append(contentsOf: tiles.map(\.previewFile.url))
            return Days.Day(
                id: day.description,
                title: FolderDate.day(year: day.year, month: day.month, day: day.day).title,
                items: items,
                tiles: tiles,
                offline: Set(items.filter { !$0.roots.contains(where: online.contains) }.map(\.id)),
                videoCount: items.count(where: \.isVideo)
            )
        }
        return Days(days: days, facets: result.facets, itemCount: result.items.count, previewURLs: previewURLs)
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
            lines.append(others.isEmpty ? "Showing its only copy: \(name(shown))" : "Showing: \(name(shown))")
        }
        if !others.isEmpty { lines.append("Also in: \(others.map(name).joined(separator: ", "))") }
        return (shown.map { URL(filePath: $0).driveName }, lines.joined(separator: "\n"))
    }

    // MARK: Narrowing

    func setSelection(_ values: Set<String>, for facet: LibraryFacet) {
        filter.selected[facet] = values.isEmpty ? nil : values
    }

    func clearFilters() {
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
        return lastReport
    }

    /// The catalog the window shows, read now if it hasn't been: `photolib` can ask before
    /// the view's ever been opened.
    func currentCatalog() async throws -> LibraryCatalog {
        guard let index else { throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey: indexError ?? "No index."]) }
        await catalogRead?.value
        if let catalog { return catalog }
        let catalog = try await Self.readCatalog(index, roots: roots, stacked: settings.stackPairs)
        if self.catalog == nil {
            self.catalog = catalog
            if isShown { refreshVisible() }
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
                if !Task.isCancelled, isShown { reloadCatalog() }
            }
        }
        let report = await Self.scan(index, urls, everything: everything, keeping: roots.map(\.path)) { progress in
            Task { @MainActor in shown.send(progress) }
        }
        filling.cancel()
        scanProgress = nil
        lastReport = report
        if !report.cancelled { lastScanned = .now }
        reloadCatalog()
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
