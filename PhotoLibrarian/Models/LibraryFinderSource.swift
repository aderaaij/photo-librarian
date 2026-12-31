import Observation
import PhotoLibrarianCore

/// All Photos in the panel under the menu bar icon: the same catalog, the one copy in memory
/// (`LibraryModel.catalog`), listed newest first and narrowed on its own.
@MainActor @Observable
final class LibraryFinderSource: FinderSource {
    let place = FinderPlace.library
    let nothingMatches = "No photo has all of these words in its name, its folders, its camera or lens, or what's in it."
    private(set) var phase: FinderPhase = .loading
    private(set) var list = FinderList.empty
    private(set) var narrowedTo: String?
    private(set) var problem: String?
    @ObservationIgnored private var items: [LibraryItem] = []

    @ObservationIgnored private let library: LibraryModel
    /// Shows an item in the window's viewer (`AppModel.viewInWindow`).
    @ObservationIgnored var onView: @MainActor (String) -> Void = { _ in }
    @ObservationIgnored var onListed: @MainActor (Int) -> Void = { _ in }
    @ObservationIgnored private var filter = LibraryFilter()
    @ObservationIgnored private var listing: Task<Void, Never>?
    @ObservationIgnored private var searching: Task<Void, Never>?

    init(library: LibraryModel) {
        self.library = library
        library.onCatalogChange = { [weak self] in self?.relist() }
    }

    var canDescribe: Bool { library.search != nil }

    func index(of id: String) -> Int? { items.firstIndex { $0.id == id } }

    private static func photo(_ item: LibraryItem, online: Set<String>) -> FinderPhoto {
        .library(
            item, tile: FolderItem(id: item.id, name: item.name, files: item.files(online: online)),
            isOffline: !item.roots.contains(where: online.contains)
        )
    }

    // MARK: Listing

    /// Never before: at launch nobody's asked for a photo yet.
    func open() {
        library.finderOpened()
        updatePhase()
        // Nothing's ever been read from the drives, so there's nothing to list until it has.
        if library.catalog?.items.isEmpty == true, library.lastScanned == nil { library.scan() }
        if library.catalog != nil, items.isEmpty { relist() }
    }

    func close() { library.finderClosed() }

    func find(_ words: String) {
        narrow(LibraryFilter(text: words))
    }

    func describe(_ words: String) {
        guard let search = library.search else { return }
        searching?.cancel()
        problem = nil
        searching = Task {
            do {
                let scores = try await search.matches(words)
                guard !Task.isCancelled else { return }
                narrow(LibraryFilter(described: LibraryFilter.Described(words: words, scores: scores)), as: "Photos that look like “\(words)”, best match first")
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
            }
        }
    }

    func findSimilar(to item: LibraryItem) {
        searching?.cancel()
        problem = nil
        searching = Task {
            do {
                let photos = try await library.similar(to: item, limit: LibraryModel.similarCount)
                guard !Task.isCancelled else { return }
                guard let photos else {
                    problem = "\(item.name) hasn't been looked at yet. Photos are looked at in the background, once they have a thumbnail on this Mac."
                    return
                }
                let similar = LibraryFilter.Similar(id: item.id, name: item.name, photos: photos)
                narrow(LibraryFilter(similar: similar), as: "The photos most like \(item.name), nearest first")
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
            }
        }
    }

    private func narrow(_ filter: LibraryFilter, as narrowedTo: String? = nil) {
        searching?.cancel()
        problem = nil
        self.filter = filter
        if narrowedTo != self.narrowedTo { self.narrowedTo = narrowedTo }
        relist()
    }

    /// Again when the catalog's read again, whether the panel's up or not: it has its photos ready
    /// the next time.
    private func relist() {
        updatePhase()
        guard let catalog = library.catalog else { return }
        listing?.cancel()
        let filter = filter
        listing = Task {
            let items = await Self.items(catalog, filter)
            guard !Task.isCancelled else { return }
            self.items = items
            list = FinderList(
                count: items.count, layout: SectionLayout(aspects: items.map(library.aspect(of:))),
                id: { items[$0].id },
                // Asked as each is drawn, so a photo fades when its drive goes.
                photo: { [library] in Self.photo(items[$0], online: library.online) }
            )
            phase = .ready
            onListed(items.count)
        }
    }

    /// Not narrowed, it's the catalog's own list, and no second one is made.
    @concurrent
    nonisolated private static func items(_ catalog: LibraryCatalog, _ filter: LibraryFilter) async -> [LibraryItem] {
        filter.isEmpty ? catalog.items : catalog.apply(filter).items
    }

    private func updatePhase() {
        let new: FinderPhase
        if case .failed(let message) = library.phase {
            new = .failed(message)
        } else if library.roots.isEmpty {
            new = .noLocations
        } else if library.catalog == nil {
            new = .loading
        } else {
            new = .ready
        }
        // Read, and not listed yet: still loading, or it would say that nothing matches.
        let shown: FinderPhase = new == .ready && phase != .ready ? .loading : new
        if shown != phase { phase = shown }
    }

    // MARK: Handing over

    func handout(_ id: String) throws -> Handout {
        guard let index = index(of: id) else { throw HandoutError.missing(name: "The photo") }
        return try items[index].handout(online: library.online)
    }

    func view(_ id: String) { onView(id) }
}
