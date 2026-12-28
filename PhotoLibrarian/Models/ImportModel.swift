import AppKit
import Observation
import PhotoLibrarianCore

/// Where an import reads from.
enum ImportSource: Hashable {
    case card(MountedCard)
    case folder(URL)

    var url: URL {
        switch self {
        case .card(let card): card.url
        case .folder(let url): url
        }
    }

    var name: String {
        switch self {
        case .card(let card): card.name
        case .folder(let url): url.lastPathComponent
        }
    }

    var isCard: Bool {
        if case .card = self { true } else { false }
    }

    var symbol: String { isCard ? "sdcard" : "folder" }
}

/// A block of the grid: one day for a camera import, one roll for film.
struct GridSection: Identifiable {
    let id: String
    let title: String
    let items: [PlannedItem]
    /// Set for film: the roll this section is.
    let roll: FilmRoll?

    var folder: String { items.first?.folder ?? "" }
}

/// A card or folder being imported from: what's on it, how it's filed, what's picked, and
/// how the import went.
@MainActor @Observable
final class ImportModel: Identifiable {
    enum Phase: Equatable {
        case scanning
        case ready
        case importing
        case finished
        case failed(String)
    }

    enum Filter: String, CaseIterable, Identifiable {
        case all
        case notImported

        var id: Self { self }
        var title: String { self == .all ? "All" : "Not Imported" }
    }

    /// A tile is picked, not picked, or — a pair with only its RAW picked, say — partly.
    enum SelectionState {
        case none
        case some
        case all
    }

    /// What the grid shows, worked out once for each change rather than on every redraw:
    /// the tiles, the headers and the bar under them all read it, on every click.
    struct Grid {
        /// Each RAW+JPEG pair as one tile, or every file on its own.
        var displayItems: [PlannedItem] = []
        /// After the filter.
        var visibleItems: [PlannedItem] = []
        var sections: [GridSection] = []
        var previewURLs: [URL] = []
    }

    /// What's picked, added up once for each change of the selection.
    struct Picked {
        /// Tiles with anything picked, counted the way the grid shows them.
        var count = 0
        var bytes: Int64 = 0
        /// The folders the selection lands in, e.g. `2026/09/25` — the same under both roots.
        var folders: [String] = []
    }

    let source: ImportSource
    let id: String
    private(set) var phase: Phase = .scanning
    private(set) var items: [PlannedItem] = [] {
        didSet { generation += 1 }
    }
    /// How this import is filed. Changing it works out every destination again.
    var profile: ImportProfile = .camera {
        didSet { if profile != oldValue { replan() } }
    }
    /// For film: one roll per source folder, editable until the import starts.
    private(set) var rolls: [FilmRoll] = [] {
        didSet { generation += 1 }
    }
    /// The card files picked for import. Kept per file, so a pair can be unstacked and
    /// stacked again without losing what was picked.
    var selection: Set<URL> = [] {
        didSet { selectionGeneration += 1 }
    }
    var filter: Filter = .all
    var previewURL: URL?
    private(set) var progress: ImportProgress?
    private(set) var report: ImportReport?
    private(set) var safety: CardSafety?
    private(set) var isEjecting = false
    private(set) var ejectError: String?

    @ObservationIgnored private var scanned: [CardItem] = []
    /// Folder names other film rolls are filed under, which a roll here mustn't take
    /// (`FilmRoll.numbered`).
    @ObservationIgnored private var takenRollNames: Set<String> = []
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var planTask: Task<Void, Never>?
    @ObservationIgnored private var importTask: Task<Void, Never>?
    @ObservationIgnored private var replanTask: Task<Void, Never>?
    /// Up by one whenever `items` or `rolls` change, and `selectionGeneration` whenever
    /// `selection` does: what `grid` and `picked` were last worked out from.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var selectionGeneration = 0
    @ObservationIgnored private var gridCache: (key: GridKey, value: Grid)?
    @ObservationIgnored private var pickedCache: (key: PickedKey, value: Picked)?
    private let settings: ImportSettings
    private let store: LibraryStore?
    private let onImported: @MainActor () -> Void

    private struct GridKey: Equatable {
        let generation: Int
        let profile: ImportProfile
        let filter: Filter
        let stack: Bool
    }

    private struct PickedKey: Equatable {
        let generation: Int
        let selection: Int
        let stack: Bool
    }

    init(source: ImportSource, settings: ImportSettings, store: LibraryStore?, onImported: @escaping @MainActor () -> Void) {
        self.source = source
        self.id = source.url.path(percentEncoded: false)
        self.settings = settings
        self.store = store
        self.onImported = onImported
    }

    // MARK: What's shown

    var isImporting: Bool { phase == .importing }

    var grid: Grid {
        let key = GridKey(generation: generation, profile: profile, filter: filter, stack: settings.stackPairs)
        // Read, so a view that shows this redraws when they change.
        let (items, rolls) = (items, rolls)
        if let gridCache, gridCache.key == key { return gridCache.value }
        var grid = Grid()
        grid.displayItems = key.stack ? items : items.flatMap(\.unstacked)
        grid.visibleItems = switch key.filter {
        case .all: grid.displayItems
        case .notImported: grid.displayItems.filter { $0.status.selectedByDefault || $0.status == .conflict }
        }
        switch key.profile {
        case .camera:
            grid.sections = Dictionary(grouping: grid.visibleItems) { $0.item.capture.dayKey }
                .sorted { $0.key < $1.key }
                .map { day, items in
                    GridSection(
                        id: day.description,
                        title: day.noon?.formatted(.dateTime.weekday(.wide).day().month(.wide).year()) ?? day.description,
                        items: items,
                        roll: nil
                    )
                }
        case .film:
            // Frames in scan order: every frame of a roll carries the same date.
            let byRoll = Dictionary(grouping: grid.visibleItems) { $0.item.folderPath }
            grid.sections = rolls.compactMap { roll in
                guard let frames = byRoll[roll.id] else { return nil }
                let ordered = frames.sorted { $0.item.name.localizedStandardCompare($1.item.name) == .orderedAscending }
                return GridSection(id: roll.id, title: roll.name, items: ordered, roll: roll)
            }
        }
        grid.previewURLs = grid.sections.flatMap { $0.items.map(\.item.previewFile.url) }
        gridCache = (key, grid)
        return grid
    }

    /// What the grid shows: each RAW+JPEG pair as one tile, or every file on its own.
    var displayItems: [PlannedItem] { grid.displayItems }

    /// Whether anything here is a pair — the only time stacking means anything.
    var hasPairs: Bool { items.contains { $0.files.count > 1 } }

    var visibleItems: [PlannedItem] { grid.visibleItems }
    var sections: [GridSection] { grid.sections }
    var previewURLs: [URL] { grid.previewURLs }

    var picked: Picked {
        let key = PickedKey(generation: generation, selection: selectionGeneration, stack: settings.stackPairs)
        let (items, selection) = (items, selection)
        if let pickedCache, pickedCache.key == key { return pickedCache.value }
        var picked = Picked()
        var folders = Set<String>()
        for item in items {
            let files = item.files.filter { selection.contains($0.source.url) }
            guard !files.isEmpty else { continue }
            picked.bytes += files.reduce(0) { $0 + $1.source.size }
            folders.insert(item.folder)
        }
        picked.folders = folders.sorted()
        picked.count = grid.displayItems.count { selectionState(of: $0) != .none }
        pickedCache = (key, picked)
        return picked
    }

    /// What an import would copy: each shot narrowed to its picked files.
    var selectedItems: [PlannedItem] { items.compactMap { $0.restricted(to: selection) } }
    var selectedBytes: Int64 { picked.bytes }
    /// Tiles with anything picked, counted the way the grid shows them.
    var selectedCount: Int { picked.count }
    var totalBytes: Int64 { items.reduce(0) { $0 + $1.item.totalSize } }
    var newCount: Int { items.count { $0.status.selectedByDefault } }

    /// The folders the selection lands in, e.g. `2026/09/25` — the same under both roots.
    var selectedFolders: [String] { picked.folders }

    var subtitle: String {
        guard phase != .scanning else { return "Reading…" }
        let count = profile == .film
            ? "\(rolls.count) \(rolls.count == 1 ? "roll" : "rolls") · \(displayItems.count) frames"
            : "\(displayItems.count) items"
        return "\(count) · \(totalBytes.formatted(.byteCount(style: .file)))"
    }

    var statusLine: String {
        switch phase {
        case .scanning: "Reading…"
        case .importing: "Importing…"
        case .failed: "Couldn't read"
        case .ready, .finished: newCount == 0 ? "Everything imported" : "\(newCount) not imported"
        }
    }

    func selectionState(of item: PlannedItem) -> SelectionState {
        let picked = item.files.count { selection.contains($0.source.url) }
        if picked == 0 { return .none }
        return picked == item.files.count ? .all : .some
    }

    func isSelected(_ section: GridSection) -> Bool {
        section.items.allSatisfy { selectionState(of: $0) == .all }
    }

    func roll(for id: String) -> FilmRoll? { rolls.first { $0.id == id } }

    /// Picked rolls that say they were developed after today, which can't be right — a
    /// scanner's clock, or a year typed wrong. They'd be filed under a year that hasn't come,
    /// so they don't import until it's fixed.
    var rollsDevelopedInFuture: [FilmRoll] {
        guard profile == .film else { return [] }
        let today = DayKey(.now)
        let folders = Set(selectedItems.map(\.item.folderPath))
        return rolls.filter { folders.contains($0.id) && $0.details.isDeveloped(after: today) }
    }

    // MARK: Reading the source

    func load() {
        phase = .scanning
        loadTask = Task {
            do {
                scanned = try await CardScanner.scan(source.url)
                // A roll filed before keeps its details and its folder.
                let known = await Self.knownRolls(store)
                let rolls = FilmRoll.rolls(in: scanned, known: known)
                takenRollNames = FilmRoll.taken(known, by: rolls)
                self.rolls = rolls
                profile = ImportProfile.suggested(isCard: source.isCard, sourceName: source.name, items: scanned)
                await plan(resetSelection: true)
                phase = .ready
                #if DEBUG
                if DebugIsolation.autoImport { startImport() }
                #endif
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    @concurrent
    private nonisolated static func knownRolls(_ store: LibraryStore?) async -> [RollDetailsRecord] {
        do { return try store?.rollDetails() ?? [] } catch {
            Log.store.error("Couldn't read film rolls: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    /// Works out what's already where again — after an import, or when the destinations
    /// change.
    func replan() {
        guard phase == .ready || phase == .finished else { return }
        let reset = phase == .ready
        planTask = Task { await plan(resetSelection: reset) }
    }

    private var filing: Filing {
        switch profile {
        case .camera: .byCaptureDate
        case .film: .byRoll(Dictionary(uniqueKeysWithValues: rolls.map { ($0.id, $0) }))
        }
    }

    private func plan(resetSelection: Bool) async {
        guard let primary = settings.primary(for: profile) else {
            items = []
            selection = []
            return
        }
        let planned = await ImportPlanner.plan(
            scanned, primary: primary, backup: settings.backup(for: profile), filing: filing
        )
        items = planned
        if resetSelection {
            selection = Set(planned.flatMap(\.defaultSelection))
        } else {
            selection.formIntersection(planned.flatMap(\.fileURLs))
        }
    }

    // MARK: Rolls

    /// Changes a roll before importing — its name and details move its folder.
    func editRoll(_ id: String, _ change: (inout FilmRoll) -> Void) {
        guard phase == .ready, let index = rolls.firstIndex(where: { $0.id == id }) else { return }
        var edited = rolls
        change(&edited[index])
        rolls = FilmRoll.numbered(edited, taken: takenRollNames)
        // Typing a roll name shouldn't list the destination folders on every keystroke.
        replanTask?.cancel()
        replanTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            await plan(resetSelection: false)
        }
    }

    // MARK: Picking

    /// A partly picked tile becomes fully picked; a fully picked one, not picked.
    func toggle(_ item: PlannedItem) {
        guard !isImporting else { return }
        if selectionState(of: item) == .all {
            selection.subtract(item.fileURLs)
        } else {
            selection.formUnion(item.fileURLs)
        }
    }

    func setSelected(_ section: GridSection, _ selected: Bool) {
        guard !isImporting else { return }
        let urls = section.items.flatMap(\.fileURLs)
        if selected { selection.formUnion(urls) } else { selection.subtract(urls) }
    }

    func selectNotImported() { selection = Set(items.flatMap(\.defaultSelection)) }
    func selectAll() { selection = Set(visibleItems.flatMap(\.fileURLs)) }
    func selectNone() { selection = [] }

    // MARK: Importing

    func startImport() {
        guard phase == .ready, let primary = settings.primary(for: profile), rollsDevelopedInFuture.isEmpty else { return }
        replanTask?.cancel()
        let chosen = selectedItems
        guard !chosen.isEmpty else { return }
        let backup = settings.backup(for: profile)
        var importer = Importer(store: store)
        importer.addToLightroom = settings.addImportsToLightroom
        let name = source.name
        let origin: ImportOrigin = source.isCard ? .card : .folder
        let profile = profile
        let chosenFolders = Set(chosen.map(\.item.folderPath))
        let rolls = profile == .film ? rolls.filter { chosenFolders.contains($0.id) } : []
        phase = .importing
        progress = nil
        report = nil
        safety = nil
        let shown = ProgressThrottle<ImportProgress>(urgent: { $0.stage != $1?.stage }) { progress in
            guard self.phase == .importing else { return }
            self.progress = progress
        }
        // The task keeps the model alive until the import is done, on purpose: pulling the
        // card mid-import must still end in a report.
        importTask = Task {
            let report = await importer.run(
                chosen, primary: primary, backup: backup, sourceName: name, origin: origin, profile: profile, rolls: rolls
            ) { progress in
                Task { @MainActor in shown.send(progress) }
            }
            await plan(resetSelection: false)
            selection = []
            self.report = report
            safety = source.isCard ? CardSafety.evaluate(items, report: report, backupConfigured: backup != nil) : nil
            phase = .finished
            onImported()
        }
    }

    func cancelImport() { importTask?.cancel() }

    // MARK: From the command line

    /// Once the source has been read: ready, or failed.
    func waitUntilRead() async {
        await loadTask?.value
    }

    /// How the source would be filed.
    struct Preview {
        let profile: ImportProfile
        let rolls: [FilmRoll]
        let items: [PlannedItem]
    }

    /// The source filed as `profile`, with `edit` made to a copy of its rolls, planned
    /// against what the drives hold now. Nothing here changes: the window, its profile, its
    /// rolls and what's picked stay as they are.
    func preview(profile: ImportProfile?, rolls edit: (inout [FilmRoll]) throws -> Void) async throws -> Preview {
        let profile = profile ?? self.profile
        var rolls = self.rolls
        try edit(&rolls)
        rolls = FilmRoll.numbered(rolls, taken: takenRollNames)
        guard let primary = settings.primary(for: profile) else { return Preview(profile: profile, rolls: rolls, items: []) }
        let filing: Filing = profile == .film
            ? .byRoll(Dictionary(uniqueKeysWithValues: rolls.map { ($0.id, $0) }))
            : .byCaptureDate
        let items = await ImportPlanner.plan(scanned, primary: primary, backup: settings.backup(for: profile), filing: filing)
        return Preview(profile: profile, rolls: rolls, items: items)
    }

    /// Files the source the way `preview` worked out, to import it: what the window shows
    /// from then on.
    func prepare(_ preview: Preview) async {
        if phase == .finished { dismissReport() }
        guard phase == .ready else { return }
        replanTask?.cancel()
        if preview.profile != profile {
            profile = preview.profile
            await planTask?.value
        }
        rolls = preview.rolls
        await plan(resetSelection: false)
    }

    /// Imports `files` and returns the report once the import is done. Nil when it couldn't
    /// start: something else is importing from here, or nothing was picked.
    func importFiles(_ files: Set<URL>) async -> ImportReport? {
        if phase == .finished { dismissReport() }
        guard phase == .ready else { return nil }
        selection = files
        startImport()
        guard phase == .importing else { return nil }
        await importTask?.value
        return report
    }

    /// Backups that waited for their drive have run. The result on screen should now say
    /// so — including, if it's true, that the card is safe to format.
    func backupsCaughtUp() {
        guard phase == .finished, var report, let sessionID = report.sessionID, let store else { return }
        let stillWaiting = (try? store.pendingBackupCount(inSession: sessionID)) ?? report.backupPending
        guard stillWaiting < report.backupPending else { return }
        // Not all that stopped waiting was backed up: a file that had gone from the import
        // folder by then is owed no backup, and never got one.
        let gone = (try? store.goneBeforeBackupCount(inSession: sessionID)) ?? report.goneBeforeBackup
        report.backedUp += max(0, report.backupPending - stillWaiting - max(0, gone - report.goneBeforeBackup))
        report.goneBeforeBackup = gone
        report.backupPending = stillWaiting
        self.report = report
        Task {
            await plan(resetSelection: false)
            safety = source.isCard
                ? CardSafety.evaluate(items, report: self.report, backupConfigured: settings.backup != nil)
                : nil
        }
    }

    /// Back to picking — to import more from the same card, say.
    func dismissReport() {
        report = nil
        safety = nil
        progress = nil
        phase = .ready
        selectNotImported()
    }

    /// Unmounts the card. Returns whether it went.
    func eject() async -> Bool {
        isEjecting = true
        defer { isEjecting = false }
        do {
            try await FileManager.default.unmountVolume(at: source.url, options: [.allPartitionsAndEjectDisk])
            return true
        } catch {
            ejectError = error.localizedDescription
            return false
        }
    }
}
