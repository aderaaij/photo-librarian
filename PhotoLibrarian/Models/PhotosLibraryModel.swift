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

    private(set) var phase: Phase = .idle
    /// Newest first. Tiles read their asset from here by index; `days` holds the ranges.
    private(set) var assets: PHFetchResult<PHAsset>?
    private(set) var days: [PhotosDay] = []
    private(set) var years: [PhotosYear] = []
    private(set) var photoCount = 0
    private(set) var videoCount = 0
    var filter: Filter = .all {
        didSet {
            guard filter != oldValue else { return }
            clearSelection()
            reload(showingProgress: true)
        }
    }
    /// The index of the asset being previewed.
    var previewIndex: Int?
    /// The selected assets, by `localIdentifier`, so a selection outlasts a reload.
    private(set) var selection: Set<String> = [] {
        didSet { if selection != oldValue { editor.load(Array(selection)) } }
    }
    var isInspectorShown = false
    let editor = PhotosEditor()

    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var changeTask: Task<Void, Never>?
    @ObservationIgnored private var observer: ChangeObserver?
    /// Where the last plain or ⌘-click was, for ⇧-click to extend from.
    @ObservationIgnored private var anchor: (index: Int, id: String)?
    #if DEBUG
    /// `-debugPreviewVideo YES` opens the newest video in the preview once the library's read.
    @ObservationIgnored private var debugPreviewVideo = UserDefaults.standard.bool(forKey: "debugPreviewVideo")
    /// `-debugSelectNewest <n>` selects the newest n assets and shows the inspector.
    @ObservationIgnored private var debugSelectNewest = UserDefaults.standard.integer(forKey: "debugSelectNewest")
    #endif

    func asset(at index: Int) -> PHAsset? {
        guard let assets, index >= 0, index < assets.count else { return nil }
        return assets.object(at: index)
    }

    // MARK: Selection

    func isSelected(_ asset: PHAsset) -> Bool {
        selection.contains(asset.localIdentifier)
    }

    func select(_ index: Int, mode: SelectMode) {
        guard let id = asset(at: index)?.localIdentifier else { return }
        switch mode {
        case .only:
            selection = [id]
            anchor = (index, id)
        case .toggle:
            if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
            anchor = (index, id)
        case .extend:
            // The anchor's place is only good while the same asset is still there.
            guard let anchor, asset(at: anchor.index)?.localIdentifier == anchor.id else {
                select(index, mode: .only)
                return
            }
            let range = min(anchor.index, index)...max(anchor.index, index)
            selection.formUnion(range.compactMap { asset(at: $0)?.localIdentifier })
        }
    }

    func clearSelection() {
        selection = []
        anchor = nil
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
        reload(showingProgress: true)
    }

    private func reload(showingProgress: Bool) {
        loadTask?.cancel()
        if showingProgress { phase = .loading }
        let filter = filter
        loadTask = Task {
            let snapshot = await Self.fetch(filter)
            guard !Task.isCancelled else { return }
            assets = snapshot.assets
            days = snapshot.days
            years = snapshot.years
            photoCount = snapshot.photoCount
            videoCount = snapshot.videoCount
            if let index = previewIndex, index >= snapshot.assets.count { previewIndex = nil }
            // A date change moves an asset to another day; its details are read again too.
            if !selection.isEmpty { editor.refresh() }
            phase = .ready
            Log.photos.notice("Photos library: \(snapshot.photoCount) photos, \(snapshot.videoCount) videos over \(snapshot.days.count) days")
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
                selection = Set((0..<min(debugSelectNewest, snapshot.assets.count)).map {
                    snapshot.assets.object(at: $0).localIdentifier
                })
                debugSelectNewest = 0
                isInspectorShown = true
                DebugPhotoEdits.runScriptIfRequested(editor)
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
            if details.changedObjects.contains(where: { selection.contains($0.localIdentifier) }) {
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
    }

    /// Off the main actor: a library of tens of thousands takes a moment to read through.
    @concurrent
    nonisolated static func fetch(_ filter: Filter) async -> Snapshot {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        // The library itself, not shared albums: those hold other people's photos.
        options.includeAssetSourceTypes = .typeUserLibrary
        if let type = filter.mediaType {
            options.predicate = NSPredicate(format: "mediaType == %d", type.rawValue)
        }
        let assets = PHAsset.fetchAssets(with: options)
        let grouped = days(in: assets)
        return Snapshot(
            assets: assets,
            days: grouped,
            years: years(in: grouped),
            photoCount: assets.countOfAssets(with: .image),
            videoCount: assets.countOfAssets(with: .video)
        )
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
