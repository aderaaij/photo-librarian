import AppKit
import Observation
import PhotoLibrarianCore

/// One photo in the panel, with what its tile and its menu need. A case for each source.
enum FinderPhoto: Identifiable {
    /// From All Photos: what's shown for it, and whether every drive it's on is away.
    case library(LibraryItem, tile: FolderItem, isOffline: Bool)
    /// From iCloud Photos.
    case photos(FinderAsset)

    var id: String {
        switch self {
        case .library(let item, _, _): item.id
        case .photos(let asset): asset.id
        }
    }
}

/// What a source lists, all of it at once: the grid goes on drawing the list it was given while
/// the next one takes its place.
@MainActor
struct FinderList {
    let count: Int
    /// The photos' shapes, in the order they're shown.
    let layout: SectionLayout
    let id: (Int) -> String
    let photo: (Int) -> FinderPhoto

    static let empty = FinderList(count: 0, layout: SectionLayout(aspects: []), id: { _ in "" }, photo: { _ in fatalError("Nothing's listed") })

    func rows(width: Double) -> [SectionLayout.Row] {
        layout.rows(count: count, width: width, height: FinderModel.rowHeight, spacing: FinderModel.gap, id: id)
    }
}

/// The places the panel can look in, one at a time.
enum FinderPlace: String, CaseIterable, Identifiable {
    case library
    case photos

    var id: Self { self }

    var title: String {
        switch self {
        case .library: "All Photos"
        case .photos: "iCloud Photos"
        }
    }

    /// As in the window's sidebar.
    var symbol: String {
        switch self {
        case .library: "photo.on.rectangle.angled"
        case .photos: "icloud"
        }
    }
}

/// A quick choice beside the search, to narrow a list with one click.
struct FinderChoice: Identifiable {
    let id: String
    let title: String
    let symbol: String
    let help: String
    var isOn = false
}

/// Somewhere the panel finds photos: All Photos (`LibraryFinderSource`) or iCloud Photos
/// (`PhotosFinderSource`). It lists them, narrows
/// them, and hands one over; the panel picks, moves and shows, and knows nothing else about them.
///
/// Another one conforms to this, adds its case to `FinderPhoto` with a tile for it (`FinderTile`),
/// and goes in `FinderModel.sources`.
@MainActor
protocol FinderSource: AnyObject, Observable {
    var place: FinderPlace { get }
    var phase: FinderPhase { get }
    var list: FinderList { get }
    /// The list isn't by the words typed any more, but by what this says: photos that look like
    /// words, or like a photo.
    var narrowedTo: String? { get }
    /// Whether it can look for photos that look like words.
    var canDescribe: Bool { get }
    /// Why the last description found nothing.
    var problem: String? { get }
    /// What the words are looked for in, when that needs saying.
    var coverage: String? { get }
    /// Said when nothing's found.
    var nothingMatches: String { get }
    var choices: [FinderChoice] { get }

    func index(of id: String) -> Int?

    /// The panel's up: read what there is to list, if that hasn't been done.
    func open()
    func close()
    /// Lists the photos these words are found in; every photo, newest first, for none.
    func find(_ words: String)
    func describe(_ words: String)
    func toggle(choice id: String)
    func clearChoices()

    /// Reads what `handout` needs to know, for one that has to ask first.
    func prepare(_ id: String) async
    /// What dragging or copying a photo hands over; throws when its drives aren't connected.
    func handout(_ id: String) throws -> Handout
    /// Shows a photo large, in the main window.
    func view(_ id: String)
}

extension FinderSource {
    var coverage: String? { nil }
    var choices: [FinderChoice] { [] }
    func toggle(choice id: String) {}
    func clearChoices() {}
    func prepare(_ id: String) async {}
}

enum FinderPhase: Equatable {
    case loading
    case ready
    /// There's nowhere to find photos in yet.
    case noLocations
    /// The app may not read the Photos library: nobody's been asked yet, or it was refused.
    case noAccess(canAsk: Bool)
    case failed(String)
}

/// The panel under the menu bar icon: what's typed, which photo's picked, and who has the keys.
/// Its own, apart from All Photos' in the window: neither changes what the other shows.
///
/// The panel itself is AppKit's (`FinderPanel`), and says when it's up.
@MainActor @Observable
final class FinderModel {
    let sources: [any FinderSource]
    /// The one that's shown.
    private(set) var source: any FinderSource

    var text = "" {
        didSet {
            guard text != oldValue else { return }
            picked = nil
            source.find(text)
        }
    }
    private(set) var picked: String?
    /// The arrow keys move through the photos; otherwise the search field has the keys.
    private(set) var isInGrid = false
    private(set) var isShown = false
    /// Counts the times the panel's come up: the grid goes back to its top.
    private(set) var openings = 0

    /// The width the rows fill, as it's laid out.
    var gridWidth = 0.0

    static let rowHeight = 104.0
    static let gap = 4.0

    /// Puts the panel away (`FinderPanel`).
    @ObservationIgnored var putAway: @MainActor () -> Void = {}
    /// Takes the keys from the search field.
    @ObservationIgnored var onGridTookKeys: @MainActor () -> Void = {}
    /// Gives them back to it.
    @ObservationIgnored var onFieldWanted: @MainActor () -> Void = {}
    /// Another place to look in was chosen: it's where the panel looks the next time too.
    @ObservationIgnored var onShow: @MainActor (FinderPlace) -> Void = { _ in }
    @ObservationIgnored private let handout: PhotoHandout
    @ObservationIgnored let timing = FinderTiming()

    init(sources: [any FinderSource], showing place: FinderPlace, handout: PhotoHandout) {
        self.handout = handout
        self.sources = sources
        source = sources.first { $0.place == place } ?? sources[0]
    }

    // MARK: Where to look

    /// Looks somewhere else, for the same words.
    func show(_ place: FinderPlace) {
        guard place != source.place, let next = sources.first(where: { $0.place == place }) else { return }
        let last = source
        source = next
        picked = nil
        onShow(place)
        guard isShown else { return }
        // The one that's left starts from the newest photos the next time.
        last.close()
        last.clearChoices()
        if !text.isEmpty || last.narrowedTo != nil { last.find("") }
        next.open()
        if !text.isEmpty { next.find(text) }
        openings += 1
        onFieldWanted()
    }

    // MARK: Coming and going

    func opened() {
        openings += 1
        isShown = true
        isInGrid = false
        picked = nil
        source.open()
    }

    /// The next opening starts from the newest photos again, and has them ready.
    func closed() {
        isShown = false
        isInGrid = false
        clearSearch()
        source.close()
        // Read, or as good as: the window would say it again otherwise.
        handout.problem = nil
    }

    // MARK: Narrowing

    var words: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    var isNarrowed: Bool { !text.isEmpty || source.narrowedTo != nil || source.choices.contains(where: \.isOn) }

    func clearSearch() {
        picked = nil
        onFieldWanted()
        source.clearChoices()
        if text.isEmpty {
            if source.narrowedTo != nil { source.find("") }
        } else {
            text = ""
        }
    }

    func toggle(choice id: String) {
        picked = nil
        source.toggle(choice: id)
        onFieldWanted()
    }

    func describe() {
        guard source.canDescribe, !words.isEmpty else { return }
        picked = nil
        source.describe(words)
    }

    /// The panel's list becomes the photos most like one, instead of what's typed.
    func findSimilar(to item: LibraryItem, in library: LibraryFinderSource) {
        clearSearch()
        library.findSimilar(to: item)
    }

    // MARK: Picking

    func pick(_ id: String?) {
        // A double click shows the photo and puts the panel away before its last click is told.
        guard isShown else { return }
        picked = id
        isInGrid = id != nil
        if isInGrid { onGridTookKeys() }
    }

    /// The search field's been given the keys.
    func fieldTookKeys() {
        isInGrid = false
    }

    /// The picked photo, if it's still listed.
    var pickedIndex: Int? { picked.flatMap(source.index(of:)) }

    func enterGrid() {
        guard source.list.count > 0 else { return }
        pick(source.list.id(pickedIndex ?? 0))
    }

    /// False going up from the top row: the search field is what's above it.
    func move(_ move: FinderKeys.Move) -> Bool {
        guard let index = pickedIndex else {
            enterGrid()
            return true
        }
        let target: Int?
        switch move {
        case .left: target = index - 1
        case .right: target = index + 1
        case .up, .down:
            target = GridMove.vertical(
                from: GridMove.Place(section: 0, index: index), up: move == .up, sectionCount: 1, spacing: Self.gap
            ) { _ in source.list.rows(width: gridWidth).map { GridMove.Row(range: $0.range, widths: $0.widths) } }?.index
            if target == nil, move == .up { return false }
        }
        if let target, (0..<source.list.count).contains(target) { pick(source.list.id(target)) }
        return true
    }

    func copyPicked() {
        if let picked { copy(picked) }
    }

    func copy(_ id: String) {
        let source = source
        Task {
            await source.prepare(id)
            handout.copy { try source.handout(id) }
        }
    }

    /// Shows a photo in the main window, and the panel's done.
    func view(_ id: String) {
        putAway()
        source.view(id)
    }
}

/// How long the panel took, from being asked for to its first pictures: logged, and with
/// `-debugFinderReport <file>` written there.
@MainActor
final class FinderTiming {
    private var asked: ContinuousClock.Instant?
    private var pictures = 0

    func start() {
        asked = .now
        pictures = 0
    }

    func panelUp() { report("the panel's up") }
    func listed(_ count: Int) { report("\(count) photos listed") }

    /// A tile has its picture. The first screenful is what's waited for.
    func pictureShown() {
        pictures += 1
        if pictures == 1 || pictures == 12 { report("\(pictures) pictures shown") }
    }

    private func report(_ what: String) {
        guard let asked else { return }
        let taken = ContinuousClock.now - asked
        let line = "\(what) after \(taken.formatted(.units(allowed: [.milliseconds], width: .abbreviated)))"
        Log.library.debug("Finder: \(line, privacy: .public)")
        #if DEBUG
        DebugFinder.report(line)
        #endif
    }
}
