import Foundation
import Observation
import Photos
import PhotoLibrarianCore

/// iCloud Photos in the panel under the menu bar icon: the Photos library on this Mac, newest
/// first, as the main window's view has it, and listed and narrowed on its own.
///
/// **It never asks for access.** A permission prompt out of a menu bar panel would come from
/// nowhere, so it only looks whether there is any (`access`), and otherwise sends people to the
/// view that asks. Nor does it ever change anything in Photos.
///
/// Everything PhotoKit is asked goes through `PhotoKitReads`, a tile's asset too: the panel draws
/// from what the assets were listed with (`PhotosEntry`). And a search asks it nothing: names,
/// captions and keywords are read once for the whole library, after it's listed, and kept
/// (`PhotosSearch`).
@MainActor @Observable
final class PhotosFinderSource: FinderSource {
    let place = FinderPlace.photos
    private(set) var phase: FinderPhase = .loading
    private(set) var list = FinderList.empty
    private(set) var chosen: Set<PhotosChoice> = []
    /// The names are still being read, so words don't find them all yet.
    private(set) var isReadingWords = false
    let narrowedTo: String? = nil
    let canDescribe = false
    let problem: String? = nil

    @ObservationIgnored private let photos: PhotosLibraryModel
    @ObservationIgnored private let settings: ImportSettings
    @ObservationIgnored private let reader: PhotosHandoutReader
    /// Shows an asset in the window (`AppModel.viewInPhotos`).
    @ObservationIgnored var onView: @MainActor (_ id: String, _ isVideo: Bool) -> Void = { _, _ in }
    @ObservationIgnored var onListed: @MainActor (Int) -> Void = { _ in }

    /// The library as it was last read: the assets, and the same in the same order as values.
    struct Library: Sendable {
        let assets: PHFetchResult<PHAsset>
        let entries: [PhotosEntry]
    }

    @ObservationIgnored private var library: Library?
    @ObservationIgnored private var words: [String: PhotosWords] = [:]
    /// Made from the library and the words the first time it's needed after either changed.
    @ObservationIgnored private var search: PhotosSearch?
    @ObservationIgnored private var searchVersion = 0
    @ObservationIgnored private var text = ""
    /// Where each listed asset is in the list.
    @ObservationIgnored private var places: [String: Int] = [:]
    /// What's listed, to find an asset by its id again.
    @ObservationIgnored private var shown: (indexes: [Int], library: Library)?
    /// The files of the assets whose tile has been shown, and when each had last changed: a drag has
    /// to know its file's name the moment it starts.
    @ObservationIgnored private var files: [String: (modified: Date?, asset: PhotosAssetFiles)] = [:]

    @ObservationIgnored private var isOpen = false
    /// Photos changed while nobody was looking.
    @ObservationIgnored private var isStale = true
    @ObservationIgnored private var observer: ChangeObserver?
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private var listing: Task<Void, Never>?
    @ObservationIgnored private var settling: Task<Void, Never>?
    @ObservationIgnored private var changesSince: ContinuousClock.Instant?

    init(photos: PhotosLibraryModel, settings: ImportSettings, downloads: PhotoDownloads) {
        self.photos = photos
        self.settings = settings
        reader = PhotosHandoutReader(downloads: downloads)
        photos.onArchiveChange = { [weak self] in self?.archiveChanged() }
    }

    // MARK: Access

    enum Access {
        case given
        /// The main window's view hasn't been shown yet, which is what asks.
        case neverAsked
        case refused
    }

    /// Only looks: this never puts a prompt up.
    static var access: Access {
        #if DEBUG
        if let pretended = DebugFinder.pretendedAccess { return pretended }
        #endif
        return switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .authorized, .limited: .given
        case .notDetermined: .neverAsked
        default: .refused
        }
    }

    // MARK: Coming and going

    func open() {
        isOpen = true
        switch Self.access {
        case .neverAsked: phase = .noAccess(canAsk: true)
        case .refused: phase = .noAccess(canAsk: false)
        case .given:
            if case .noAccess = phase { phase = .loading }
            observe()
            if isStale { read() }
        }
    }

    func close() { isOpen = false }

    /// Only with access: registering is something Photos asks about too.
    private func observe() {
        guard observer == nil else { return }
        let observer = ChangeObserver { [weak self] change in
            Task { @MainActor in self?.changed(change) }
        }
        PHPhotoLibrary.shared().register(observer)
        self.observer = observer
    }

    // MARK: Reading

    /// The library first, which is quick, then what's written about each asset, which isn't.
    private func read() {
        isStale = false
        reading?.cancel()
        reading = Task {
            let found = await Self.fetch()
            guard !Task.isCancelled else { return }
            library = found
            forgetSearch()
            relist()
            await readWords(found.entries)
        }
    }

    @concurrent
    nonisolated private static func fetch() async -> Library {
        await PhotoKitReads.run {
            let assets = PHAsset.fetchAssets(with: PhotosLibraryModel.options([]))
            var entries: [PhotosEntry] = []
            entries.reserveCapacity(assets.count)
            assets.enumerateObjects { asset, _, _ in
                entries.append(PhotosEntry(
                    id: asset.localIdentifier, created: asset.creationDate, modified: asset.modificationDate,
                    isVideo: asset.mediaType == .video, isFavorite: asset.isFavorite, isLivePhoto: asset.isLivePhoto,
                    width: asset.pixelWidth, height: asset.pixelHeight, duration: asset.duration
                ))
            }
            return Library(assets: assets, entries: entries)
        }
    }

    /// Reads the names, captions and keywords of the assets that are new or changed since. Before
    /// macOS 27 Photos gives them only an asset at a time, with its list of files: far too slow.
    private func readWords(_ entries: [PhotosEntry]) async {
        guard #available(macOS 27, *) else { return }
        let words = words
        let missing = await Self.missing(entries, words)
        guard !Task.isCancelled else { return }
        isReadingWords = !missing.isEmpty
        guard isReadingWords else { return }
        let started = ContinuousClock.now
        // Asking for a few by name is quicker than all of them, and for thousands it isn't.
        let found = await Self.readWords(missing.count > 500 ? nil : missing)
        Log.photos.debug("Finder: words of \(found.count) assets read in \((ContinuousClock.now - started).formatted(), privacy: .public)")
        // Kept even when the library has changed meanwhile: they're still what those say.
        self.words.merge(found) { $1 }
        forgetSearch()
        guard !Task.isCancelled else { return }
        isReadingWords = false
        if !text.isEmpty { relist() }
    }

    @concurrent
    nonisolated private static func missing(_ entries: [PhotosEntry], _ words: [String: PhotosWords]) async -> [String] {
        entries.filter { entry in words[entry.id].map { $0.modified != entry.modified } ?? true }.map(\.id)
    }

    @available(macOS 27, *) @concurrent
    nonisolated private static func readWords(_ ids: [String]?) async -> [String: PhotosWords] {
        await PhotoKitReads.run {
            let options = PhotosLibraryModel.options([])
            options.prefetchAssetExtendedMetadata = true
            let assets = ids.map { PHAsset.fetchAssets(withLocalIdentifiers: $0, options: options) } ?? PHAsset.fetchAssets(with: options)
            var words: [String: PhotosWords] = [:]
            assets.enumerateObjects { asset, _, _ in
                let extended = asset.extendedMetadata
                words[asset.localIdentifier] = PhotosWords(
                    modified: asset.modificationDate, filename: extended.originalFilename, caption: extended.caption, keywords: extended.keywords
                )
            }
            return words
        }
    }

    // MARK: Following Photos

    /// iCloud touches details all the time. Nothing's read for that until somebody looks.
    private func changed(_ change: PHChange) {
        guard isOpen, let library else {
            isStale = true
            return
        }
        Task {
            guard await PhotosLibraryModel.changes(change, in: library.assets, selected: []) != nil else { return }
            guard isOpen else {
                isStale = true
                return
            }
            readSoon()
        }
    }

    /// A second after the last change, and never more than five after the first.
    private func readSoon() {
        settling?.cancel()
        let first = changesSince ?? .now
        changesSince = first
        let wait = min(.seconds(1), max(.zero, first + .seconds(5) - .now))
        settling = Task {
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled else { return }
            changesSince = nil
            if isOpen { read() } else { isStale = true }
        }
    }

    private func archiveChanged() {
        forgetSearch()
        if library != nil { relist() }
    }

    // MARK: Listing

    var choices: [FinderChoice] {
        [
            FinderChoice(id: PhotosChoice.favorites.rawValue, title: "Favorites", symbol: "heart", help: "Only favorites"),
            FinderChoice(
                id: PhotosChoice.notImported.rawValue, title: "Not Imported", symbol: "square.and.arrow.down",
                help: "Only what isn't in the archive yet"
            ),
            FinderChoice(id: PhotosChoice.exports.rawValue, title: "Exports", symbol: "link", help: "Only Lightroom exports of photos in the archive"),
            FinderChoice(id: PhotosChoice.videos.rawValue, title: "Videos", symbol: "video", help: "Only videos"),
        ].map { choice in
            var choice = choice
            choice.isOn = chosen.contains { $0.rawValue == choice.id }
            return choice
        }
    }

    func toggle(choice id: String) {
        guard let choice = PhotosChoice(rawValue: id) else { return }
        chosen = choice.toggled(in: chosen)
        relist()
    }

    func clearChoices() {
        guard !chosen.isEmpty else { return }
        chosen = []
        relist()
    }

    /// What the words are looked for in, since it isn't what All Photos looks in.
    var coverage: String? {
        guard #available(macOS 27, *) else {
            return "Finds dates (2025, August) and the names of what's imported or exported from Lightroom, not what's in the pictures."
        }
        return isReadingWords
            ? "Still reading the names. For now words find dates, imports and exports."
            : "Finds names, captions, keywords and dates (2025, August), not what's in the pictures."
    }

    let nothingMatches = "Nothing in iCloud Photos has all of these words in its name, caption, keywords or date. What's in the pictures isn't looked at here."

    func index(of id: String) -> Int? { places[id] }

    func find(_ words: String) {
        text = words
        relist()
    }

    func describe(_ words: String) {}

    private func forgetSearch() {
        search = nil
        searchVersion += 1
    }

    private struct Found: Sendable {
        let indexes: [Int]
        let aspects: [Double]
        let places: [String: Int]
    }

    private func relist() {
        guard let library else { return }
        listing?.cancel()
        let known = search
        let version = searchVersion
        let (words, text, chosen) = (words, text, chosen)
        let rules = PhotosArchiveRules(
            archive: photos.importer.archive, exports: photos.importer.exports,
            needsRendered: !settings.copyRawOnly, needsLiveMovie: settings.copyLiveMovies
        )
        let store = photos.importer.store
        listing = Task {
            var made = known
            if made == nil { made = await Self.search(library.entries, words, rules.exports, store) }
            guard !Task.isCancelled, let made else { return }
            if version == searchVersion { search = made }
            let found = await Self.find(text, chosen, in: made, rules)
            guard !Task.isCancelled else { return }
            show(found, of: library)
        }
    }

    private func show(_ found: Found, of library: Library) {
        places = found.places
        let (indexes, entries, assets) = (found.indexes, library.entries, library.assets)
        list = FinderList(
            count: indexes.count, layout: SectionLayout(aspects: found.aspects),
            id: { entries[indexes[$0]].id },
            photo: { .photos(FinderAsset(entry: entries[indexes[$0]], assets: assets, index: indexes[$0])) }
        )
        shown = (indexes, library)
        phase = .ready
        onListed(indexes.count)
    }

    private func asset(_ id: String) -> FinderAsset? {
        guard let shown, let place = places[id] else { return nil }
        let index = shown.indexes[place]
        return FinderAsset(entry: shown.library.entries[index], assets: shown.library.assets, index: index)
    }

    @concurrent
    nonisolated private static func search(
        _ entries: [PhotosEntry], _ words: [String: PhotosWords], _ exports: [String: PhotosExportRecord], _ store: LibraryStore?
    ) async -> PhotosSearch {
        PhotosSearch(entries, words: words, names: (try? store?.photosFileNames()) ?? [:], exports: exports)
    }

    @concurrent
    nonisolated private static func find(
        _ words: String, _ choices: Set<PhotosChoice>, in search: PhotosSearch, _ rules: PhotosArchiveRules
    ) async -> Found {
        let indexes = search.find(words, choices: choices, rules: rules)
        return Found(
            indexes: indexes, aspects: indexes.map { search.entries[$0].aspect },
            places: Dictionary(indexes.enumerated().map { (search.entries[$1].id, $0) }) { first, _ in first }
        )
    }

    // MARK: Handing over

    /// Reads which files an asset has, unless that's known.
    func prepare(_ id: String) async {
        if let asset = asset(id) { await readFiles(of: asset) }
    }

    /// The name its copy would get. For a tile, as it's shown.
    @discardableResult
    func readFiles(of asset: FinderAsset) async -> String? {
        if known(asset.entry) == nil {
            guard let found = await PhotoKitReads.runUnlessCancelled({ PhotosResources.files(of: asset.assets.object(at: asset.index)) }) else {
                return nil
            }
            files[asset.id] = (asset.entry.modified, found)
        }
        return known(asset.entry).flatMap { try? Handout($0, reader: reader).name }
    }

    private func known(_ entry: PhotosEntry) -> PhotosAssetFiles? {
        guard let known = files[entry.id], known.modified == entry.modified else { return nil }
        return known.asset
    }

    func handout(_ id: String) throws -> Handout {
        guard let asset = asset(id) else { throw HandoutError.missing(name: "The photo") }
        guard let known = known(asset.entry) else {
            Task { await readFiles(of: asset) }
            throw HandoutError.stillReading(name: words[id]?.filename ?? "The photo")
        }
        return try Handout(known, reader: reader)
    }

    func view(_ id: String) { onView(id, asset(id)?.entry.isVideo ?? false) }

    func status(of entry: PhotosEntry) -> PhotosArchiveStatus { photos.archiveStatus(of: entry) }
}

/// An asset as the panel lists it. The asset itself is only fetched for its picture and its files,
/// off the main thread.
struct FinderAsset: Identifiable, Sendable {
    let entry: PhotosEntry
    let assets: PHFetchResult<PHAsset>
    let index: Int

    var id: String { entry.id }

    /// Nil for a tile that's gone before it was its turn.
    func thumbnail(maxPixelSize: Int) async -> Thumbnail? {
        guard let asset = await PhotoKitReads.runUnlessCancelled({ [assets, index] in assets.object(at: index) }) else { return nil }
        return await PhotosImageLoader.shared.thumbnail(for: asset, maxPixelSize: maxPixelSize)
    }
}
