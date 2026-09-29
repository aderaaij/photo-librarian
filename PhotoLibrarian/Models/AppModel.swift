import Foundation
import Observation
import PhotoLibrarianCore

enum SidebarItem: Hashable {
    case source(String)
    case history
}

/// App-wide state: which cards are in, whether the destinations are reachable, and the
/// import history.
@MainActor @Observable
final class AppModel {
    private(set) var sources: [ImportModel] = []
    var selection: SidebarItem?
    private(set) var history: [SessionSummary] = []
    private(set) var primaryOnline = false
    private(set) var backupOnline = false
    /// Backups that waited for their drive, running now.
    private(set) var backupProgress: ImportProgress?
    private(set) var lastBackupReport: ImportReport?

    let settings: ImportSettings
    let store: LibraryStore?
    let storeError: String?
    let windows = WindowPresenter()
    let loginItem = LoginItem()

    @ObservationIgnored private var monitor: VolumeMonitor?
    @ObservationIgnored private var isBackingUp = false

    init() {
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
        let monitor = VolumeMonitor()
        monitor.onChange = { [weak self] in self?.volumesChanged() }
        self.monitor = monitor
        refreshHistory()
        refreshDestinations()
        refreshCards(bringForward: false)
        #if DEBUG
        DebugSnapshots.startIfRequested(windows: windows)
        if let folder = UserDefaults.standard.string(forKey: "debugOpenFolder") {
            openFolder(URL(filePath: folder, directoryHint: .isDirectory))
        }
        DebugIsolation.scheduleCardInsert { [weak self] in self?.volumesChanged() }
        #endif
    }

    var cards: [ImportModel] { sources.filter(\.source.isCard) }

    var pendingBackups: Int { history.reduce(0) { $0 + $1.pendingBackups } }

    func model(for id: String) -> ImportModel? { sources.first { $0.id == id } }

    /// Shows a card or folder in the window, opening it if it's closed.
    func show(_ model: ImportModel) {
        selection = .source(model.id)
        windows.showMain()
    }

    // MARK: Cards

    private func volumesChanged() {
        refreshDestinations()
        refreshCards(bringForward: true)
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
        if case .source(let id)? = selection, model(for: id) == nil { selection = nil }

        for card in cards where model(for: card.id) == nil {
            let model = makeModel(.card(card))
            sources.append(model)
            model.load()
            Log.cards.notice("Card mounted: \(card.name, privacy: .public)")
            if bringForward && settings.openOnCardInsert { show(model) }
        }
        if selection == nil, let first = sources.first { selection = .source(first.id) }
    }

    func openFolder(_ url: URL) {
        let id = url.path(percentEncoded: false)
        if model(for: id) == nil {
            let model = makeModel(.folder(url))
            sources.append(model)
            model.load()
        }
        selection = .source(id)
    }

    func close(_ model: ImportModel) {
        sources.removeAll { $0 === model }
        if selection == .source(model.id) { selection = sources.first.map { .source($0.id) } }
    }

    private func makeModel(_ source: ImportSource) -> ImportModel {
        ImportModel(source: source, settings: settings, store: store) { [weak self] in
            self?.refreshHistory()
            self?.refreshDestinations()
        }
    }

    // MARK: Destinations

    func settingsChanged() {
        refreshDestinations()
        for source in sources { source.replan() }
    }

    func refreshDestinations() {
        let primary = settings.primary
        let backup = settings.backup
        Task {
            let status = await Self.availability(primary, backup)
            primaryOnline = status.primary
            backupOnline = status.backup
            if status.backup, pendingBackups > 0 { await resumePendingBackups() }
        }
    }

    /// Off the main actor: asking an asleep NAS whether a folder exists can take seconds.
    @concurrent
    nonisolated static func availability(_ primary: Destination?, _ backup: Destination?) async -> (primary: Bool, backup: Bool) {
        (primary?.isAvailable ?? false, backup?.isAvailable ?? false)
    }

    // MARK: History and backups

    func refreshHistory() {
        guard let store else { return }
        do {
            history = try store.sessions()
        } catch {
            Log.store.error("Couldn't read history: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Runs the backups that had to wait for their drive.
    func resumePendingBackups() async {
        guard !isBackingUp, let store else { return }
        isBackingUp = true
        backupProgress = ImportProgress(
            stage: .backingUp, filesDone: 0, fileCount: pendingBackups, bytesDone: 0, byteCount: 0, currentFile: nil
        )
        let report = await Importer(store: store).resumePendingBackups { [weak self] progress in
            Task { @MainActor in
                guard let self, self.isBackingUp else { return }
                self.backupProgress = progress
            }
        }
        isBackingUp = false
        backupProgress = nil
        if report.backedUp + report.alreadyBackedUp > 0 || !report.failures.isEmpty {
            lastBackupReport = report
        }
        refreshHistory()
        for source in sources { source.backupsCaughtUp() }
    }
}
