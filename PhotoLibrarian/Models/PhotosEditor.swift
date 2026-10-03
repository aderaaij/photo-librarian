import AppKit
import CoreLocation
import Foundation
import Observation
import Photos
import PhotoLibrarianCore

/// One asset's details as the inspector shows and edits them.
struct PhotosMetadata: Sendable {
    let asset: PHAsset
    var caption: String
    var keywords: Set<String>
    /// 0 for none, up to 5.
    var rating: Int
    var isFavorite: Bool
    var creationDate: Date?
    var location: CLLocation?
    /// Whether Photos lets this asset's details be changed. A shared or synced asset may not.
    let canEdit: Bool

    var id: String { asset.localIdentifier }

    init(_ asset: PHAsset) {
        self.asset = asset
        isFavorite = asset.isFavorite
        creationDate = asset.creationDate
        location = asset.location
        canEdit = asset.canPerform(.properties)
        if #available(macOS 27, *) {
            let extended = asset.extendedMetadata
            caption = extended.caption ?? ""
            keywords = Set(extended.keywords)
            rating = asset.rating.rawValue
        } else {
            caption = ""
            keywords = []
            rating = 0
        }
    }

    /// Caption, keywords and rating need macOS 27; favourite, date and location don't.
    static var hasExtendedFields: Bool {
        if #available(macOS 27, *) { true } else { false }
    }
}

/// One change to one field: the value it becomes.
enum PhotosChange: Sendable {
    case caption(String)
    case keywords(add: Set<String>, remove: Set<String>)
    case rating(Int)
    case favorite(Bool)
    case creationDate(Date?)
    case location(CLLocation?)

    var field: String {
        switch self {
        case .caption: "caption"
        case .keywords: "keywords"
        case .rating: "rating"
        case .favorite: "favorite"
        case .creationDate: "date"
        case .location: "location"
        }
    }

    /// The change that puts back what `metadata` had.
    func inverse(of metadata: PhotosMetadata) -> PhotosChange {
        switch self {
        case .caption: .caption(metadata.caption)
        case .keywords(let add, let remove):
            // Put back only what this changed: a keyword the asset already had stays.
            .keywords(add: remove.intersection(metadata.keywords), remove: add.subtracting(metadata.keywords))
        case .rating: .rating(metadata.rating)
        case .favorite: .favorite(metadata.isFavorite)
        case .creationDate: .creationDate(metadata.creationDate)
        case .location: .location(metadata.location)
        }
    }

    func applied(to metadata: PhotosMetadata) -> PhotosMetadata {
        var metadata = metadata
        switch self {
        case .caption(let caption): metadata.caption = caption
        case .keywords(let add, let remove): metadata.keywords = metadata.keywords.union(add).subtracting(remove)
        case .rating(let rating): metadata.rating = rating
        case .favorite(let isFavorite): metadata.isFavorite = isFavorite
        case .creationDate(let date): metadata.creationDate = date
        case .location(let location): metadata.location = location
        }
        return metadata
    }

    /// Sets the field on a change request. Only these fields: never the content, never
    /// hidden, never anything else.
    fileprivate func apply(to request: PHAssetChangeRequest) {
        switch self {
        case .caption(let caption):
            if #available(macOS 27, *) { request.caption = caption.isEmpty ? nil : caption }
        case .keywords(let add, let remove):
            if #available(macOS 27, *) {
                add.forEach(request.addKeyword)
                remove.forEach(request.removeKeyword)
            }
        case .rating(let rating):
            if #available(macOS 27, *) { request.rating = PHAsset.Rating(rawValue: rating) ?? .unset }
        case .favorite(let isFavorite):
            request.isFavorite = isFavorite
        case .creationDate(let date):
            request.creationDate = date
        case .location(let location):
            request.location = location
        }
    }

    /// The value, for a debug log.
    fileprivate var detail: String {
        switch self {
        case .caption(let caption): "caption=\"\(caption)\""
        case .keywords(let add, let remove): "keywords +\(add.sorted()) -\(remove.sorted())"
        case .rating(let rating): "rating=\(rating)"
        case .favorite(let isFavorite): "favorite=\(isFavorite)"
        case .creationDate(let date): "date=\(date.map { $0.ISO8601Format() } ?? "none")"
        case .location(let location):
            "location=\(location.map { "\($0.coordinate.latitude),\($0.coordinate.longitude)" } ?? "none")"
        }
    }
}

/// What to change on one asset.
struct PhotosAssetEdit: Sendable {
    let asset: PHAsset
    let changes: [PhotosChange]
}

/// The same value across the selection, or not.
enum Shared<Value: Equatable>: Equatable {
    case same(Value)
    case mixed

    var value: Value? {
        if case .same(let value) = self { value } else { nil }
    }

    init(_ values: [Value]) {
        guard let first = values.first else {
            self = .mixed
            return
        }
        self = values.allSatisfy { $0 == first } ? .same(first) : .mixed
    }
}

/// The selection's details: what the inspector shows, and the one place anything in the
/// Photos library is changed.
///
/// Photos keeps these details in its own database and syncs them to every device. The
/// original files are never touched (the one rule): no content edits, and nothing is ever
/// hidden or created. Every change comes from the user's own action, and each one can be
/// undone. The one exception is `remove`: an asset whose every original is verified on
/// both drives can be removed, on the user's confirmed action (`PhotosRemovalModel`).
@MainActor @Observable
final class PhotosEditor {
    /// The selected assets' details, read off the library.
    private(set) var items: [PhotosMetadata] = [] {
        didSet { summary = Summary(items) }
    }
    private(set) var summary = Summary([])
    private(set) var isLoading = false
    /// The last change Photos refused, for the inspector to say.
    var writeError: String?

    @ObservationIgnored private var ids: [String] = []
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    /// The latest write. Each waits for the one before, so an edit and a quick ⌘Z reach
    /// Photos in the order they were made.
    @ObservationIgnored private var lastWrite: Task<Void, Never>?

    /// What the inspector shows for a selection of one or many.
    struct Summary {
        let count: Int
        let editableCount: Int
        let rating: Shared<Int>
        let isFavorite: Shared<Bool>
        let caption: Shared<String>
        /// Every keyword on any of them, with how many have it.
        let keywords: [(keyword: String, count: Int)]
        let earliest: Date?
        let latest: Date?
        /// The one place they share, `.same(nil)` when none has one.
        let location: Shared<Coordinate?>
        let locationValue: CLLocation?

        init(_ items: [PhotosMetadata]) {
            count = items.count
            editableCount = items.count(where: \.canEdit)
            rating = Shared(items.map(\.rating))
            isFavorite = Shared(items.map(\.isFavorite))
            caption = Shared(items.map(\.caption))
            var counts: [String: Int] = [:]
            for item in items {
                for keyword in item.keywords { counts[keyword, default: 0] += 1 }
            }
            keywords = counts
                .map { (keyword: $0.key, count: $0.value) }
                .sorted { $0.keyword.localizedStandardCompare($1.keyword) == .orderedAscending }
            let dates = items.compactMap(\.creationDate)
            earliest = dates.min()
            latest = dates.max()
            location = Shared(items.map { $0.location.map(Coordinate.init) })
            locationValue = location.value.flatMap { _ in items.first?.location }
        }
    }

    /// A place, compared by where it is rather than by object.
    struct Coordinate: Equatable {
        let latitude: Double
        let longitude: Double

        init(_ location: CLLocation) {
            latitude = location.coordinate.latitude
            longitude = location.coordinate.longitude
        }
    }

    var selectionIDs: [String] { ids }

    // MARK: Reading

    /// Reads `ids`, `delay` from now: a selection clicked through quickly is read once it
    /// settles. A newer load replaces this one, and one that hadn't had its turn at Photos
    /// yet reads nothing.
    func load(_ ids: [String], after delay: Duration = .zero) {
        self.ids = ids
        loadTask?.cancel()
        guard !ids.isEmpty else {
            isLoading = false
            items = []
            return
        }
        isLoading = true
        loadTask = Task {
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let read = await Self.readUnlessCancelled(ids), !Task.isCancelled
            else { return }
            items = read
            isLoading = false
        }
    }

    /// Reads the selection again: the library changed, maybe by an edit made here.
    func refresh() {
        load(ids)
    }

    /// For `photolib`: reads `ids` and returns once they're read.
    func loadNow(_ ids: [String]) async {
        self.ids = ids
        loadTask?.cancel()
        isLoading = true
        items = await Self.read(ids)
        isLoading = false
    }

    /// Waits for every change made so far to reach Photos. The error Photos gave, if any.
    func writesFinished() async -> String? {
        await lastWrite?.value
        return writeError
    }

    nonisolated static func read(_ ids: [String]) async -> [PhotosMetadata] {
        await PhotoKitReads.run { readNow(ids) }
    }

    /// The same, but nil for a task cancelled while it waited its turn.
    nonisolated static func readUnlessCancelled(_ ids: [String]) async -> [PhotosMetadata]? {
        await PhotoKitReads.runUnlessCancelled { readNow(ids) }
    }

    /// Blocks until Photos answers: only ever through `PhotoKitReads`.
    private nonisolated static func readNow(_ ids: [String]) -> [PhotosMetadata] {
        let options = PHFetchOptions()
        if #available(macOS 27, *) { options.prefetchAssetExtendedMetadata = true }
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: options)
        var items: [PhotosMetadata] = []
        assets.enumerateObjects { asset, _, _ in items.append(PhotosMetadata(asset)) }
        return items
    }

    // MARK: Changing

    func setRating(_ rating: Int, undo: UndoManager?) {
        edit("Set Rating", undo: undo) { $0.rating == rating ? [] : [.rating(rating)] }
    }

    func setFavorite(_ isFavorite: Bool, undo: UndoManager?) {
        edit(isFavorite ? "Favorite" : "Unfavorite", undo: undo) {
            $0.isFavorite == isFavorite ? [] : [.favorite(isFavorite)]
        }
    }

    func setCaption(_ caption: String, undo: UndoManager?) {
        let caption = caption.trimmingCharacters(in: .whitespacesAndNewlines)
        edit("Change Caption", undo: undo) { $0.caption == caption ? [] : [.caption(caption)] }
    }

    func addKeyword(_ keyword: String, undo: UndoManager?) {
        let keyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return }
        edit("Add Keyword", undo: undo) {
            $0.keywords.contains(keyword) ? [] : [.keywords(add: [keyword], remove: [])]
        }
    }

    func removeKeyword(_ keyword: String, undo: UndoManager?) {
        edit("Remove Keyword", undo: undo) {
            $0.keywords.contains(keyword) ? [.keywords(add: [], remove: [keyword])] : []
        }
    }

    /// One asset: this exact date and time.
    func setDate(_ date: Date, undo: UndoManager?) {
        edit("Change Date", undo: undo) { $0.creationDate == date ? [] : [.creationDate(date)] }
    }

    /// Several: each moves by the same amount, so their spacing stays — the fix for a camera
    /// clock that was wrong.
    func shiftDates(by offset: TimeInterval, undo: UndoManager?) {
        guard offset != 0 else { return }
        edit("Adjust Date and Time", undo: undo) { item in
            item.creationDate.map { [.creationDate($0.addingTimeInterval(offset))] } ?? []
        }
    }

    func setLocation(_ location: CLLocation?, undo: UndoManager?) {
        edit(location == nil ? "Remove Location" : "Set Location", undo: undo) { item in
            switch (item.location, location) {
            case (nil, nil): []
            case let (old?, new?) where Coordinate(old) == Coordinate(new): []
            default: [.location(location)]
            }
        }
    }

    /// The changes each editable asset in the selection needs.
    private func edit(_ actionName: String, undo: UndoManager?, _ changes: (PhotosMetadata) -> [PhotosChange]) {
        // Only what's still selected: a selection that just changed is still being read, and
        // the details showing are the last one's.
        let selected = Set(ids)
        let edits = items
            .filter { $0.canEdit && selected.contains($0.id) }
            .map { PhotosAssetEdit(asset: $0.asset, changes: changes($0)) }
        apply(edits, actionName: actionName, undo: undo)
    }

    /// Makes the changes, and registers undo with what each asset had before.
    ///
    /// The inspector shows the result at once. Photos then reports the change, and the
    /// selection is read again from the library; if Photos refuses, reading again puts
    /// the old values back.
    func apply(_ edits: [PhotosAssetEdit], actionName: String, undo: UndoManager?) {
        let edits = edits.filter { !$0.changes.isEmpty }
        guard !edits.isEmpty else { return }
        let before = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let inverse = edits.compactMap { edit -> PhotosAssetEdit? in
            guard let old = before[edit.asset.localIdentifier] else { return nil }
            return PhotosAssetEdit(asset: edit.asset, changes: edit.changes.map { $0.inverse(of: old) })
        }
        // Registered now, not once Photos answers: undo and redo only pair up when the
        // opposite change is registered while the undo manager is undoing.
        if let undo {
            undo.registerUndo(withTarget: self) { editor in
                editor.apply(inverse, actionName: actionName, undo: undo)
            }
            undo.setActionName(actionName)
            #if DEBUG
            DebugPhotoEdits.noteUndo(undo, actionName: actionName)
            #endif
        }
        let changed = Dictionary(edits.map { ($0.asset.localIdentifier, $0.changes) }, uniquingKeysWith: { first, _ in first })
        items = items.map { item in
            (changed[item.id] ?? []).reduce(item) { $1.applied(to: $0) }
        }
        writeError = nil
        let previous = lastWrite
        lastWrite = Task {
            await previous?.value
            do {
                try await Self.write(edits)
            } catch {
                Log.photos.error("Photos refused \(actionName, privacy: .public): \(error.localizedDescription, privacy: .public)")
                writeError = error.localizedDescription
                refresh()
            }
        }
    }

    /// Sets details — only the fields `PhotosChange` covers, never the content.
    @concurrent
    nonisolated static func write(_ edits: [PhotosAssetEdit]) async throws {
        let fields = Set(edits.flatMap { $0.changes.map(\.field) }).sorted().joined(separator: ", ")
        guard allowsChanges else {
            Log.photos.notice("dry run: would set \(fields, privacy: .public) on \(edits.count) assets")
            for edit in edits.prefix(5) {
                let detail = edit.changes.map(\.detail).joined(separator: " ")
                Log.photos.debug("dry run: \(edit.asset.localIdentifier, privacy: .public) \(detail, privacy: .public)")
            }
            return
        }
        try await perform {
            for edit in edits {
                let request = PHAssetChangeRequest(for: edit.asset)
                for change in edit.changes { change.apply(to: request) }
            }
        }
        Log.photos.notice("Set \(fields, privacy: .public) on \(edits.count) assets")
    }

    /// Removes assets from the Photos library. They go to Recently Deleted, on every device,
    /// for 30 days. Only ever for assets `PhotosRemoval` has just found safe — every
    /// original verified on both drives — on the user's confirmed action.
    ///
    /// Returns false for a dry run: nothing was removed.
    @concurrent
    nonisolated static func remove(_ ids: [String]) async throws -> Bool {
        guard allowsChanges else {
            Log.photos.notice("dry run: would remove \(ids.count) assets from the Photos library")
            for id in ids.prefix(5) { Log.photos.debug("dry run: remove \(id, privacy: .public)") }
            return false
        }
        try await perform {
            PHAssetChangeRequest.deleteAssets(PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil))
        }
        Log.photos.notice("""
            Removed \(ids.count) assets from the Photos library, each verified on both drives: \
            \(ids.joined(separator: " "), privacy: .public)
            """)
        return true
    }

    /// PhotoKit only reaches the real library, so a development build changes nothing
    /// unless it's launched with `-debugAllowPhotoEdits YES`.
    nonisolated static var allowsChanges: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "debugAllowPhotoEdits")
        #else
        true
        #endif
    }

    /// The only call that changes the Photos library.
    private nonisolated static func perform(_ changes: @escaping @Sendable () -> Void) async throws {
        try await PHPhotoLibrary.shared().performChanges(changes)
    }
}

#if DEBUG
/// Debug-only ways to exercise the editor without a person at the keyboard.
///
/// `-debugEditScript <file>` runs one command per line against the selection (see
/// `-debugSelectNewest`), a second apart, with the main window's undo manager:
/// `rating 3`, `favorite on`, `caption <text>`, `keyword+ <word>`, `keyword- <word>`,
/// `date <ISO 8601>`, `shift <seconds>`, `location <lat> <lon>`, `location none`, `undo`,
/// `redo` and `show` (logs what the inspector shows). Without `-debugAllowPhotoEdits` every
/// change is a dry run.
@MainActor
enum DebugPhotoEdits {
    private static var mainUndoManager: UndoManager? {
        NSApp.windows.first { $0.identifier?.rawValue == WindowPresenter.mainID }?.undoManager
    }

    /// Whether an edit made from a view registered its undo where ⌘Z looks for it.
    static func noteUndo(_ undo: UndoManager, actionName: String) {
        let isWindows = undo === mainUndoManager
        Log.photos.debug("undo registered: \(actionName, privacy: .public), on the window's undo manager: \(isWindows)")
    }

    static func runScriptIfRequested(_ editor: PhotosEditor) {
        guard let path = UserDefaults.standard.string(forKey: "debugEditScript"),
              let script = try? String(contentsOfFile: path, encoding: .utf8)
        else { return }
        let lines = script.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        Task {
            for line in lines {
                try? await Task.sleep(for: .seconds(1))
                run(line, editor)
            }
            Log.photos.debug("script: done")
        }
    }

    private static func run(_ line: String, _ editor: PhotosEditor) {
        let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
        let command = parts[0]
        let argument = parts.count > 1 ? parts[1] : ""
        let undo = mainUndoManager
        Log.photos.debug("script: \(line, privacy: .public)")
        switch command {
        case "rating": editor.setRating(Int(argument) ?? 0, undo: undo)
        case "favorite": editor.setFavorite(argument == "on", undo: undo)
        case "caption": editor.setCaption(argument, undo: undo)
        case "keyword+": editor.addKeyword(argument, undo: undo)
        case "keyword-": editor.removeKeyword(argument, undo: undo)
        case "date":
            if let date = try? Date(argument, strategy: .iso8601) { editor.setDate(date, undo: undo) }
        case "shift": editor.shiftDates(by: TimeInterval(argument) ?? 0, undo: undo)
        case "location":
            let numbers = argument.split(separator: " ").compactMap { Double($0) }
            editor.setLocation(numbers.count == 2 ? CLLocation(latitude: numbers[0], longitude: numbers[1]) : nil, undo: undo)
        case "undo":
            Log.photos.debug("script: canUndo=\(undo?.canUndo ?? false) action=\(undo?.undoActionName ?? "", privacy: .public)")
            undo?.undo()
        case "redo":
            Log.photos.debug("script: canRedo=\(undo?.canRedo ?? false) action=\(undo?.redoActionName ?? "", privacy: .public)")
            undo?.redo()
        case "show": show(editor)
        default: Log.photos.debug("script: unknown command")
        }
    }

    private static func show(_ editor: PhotosEditor) {
        let s = editor.summary
        let keywords = s.keywords.map { "\($0.keyword)(\($0.count))" }.joined(separator: " ")
        let dates = [s.earliest, s.latest].map { $0?.ISO8601Format() ?? "-" }.joined(separator: "…")
        let location = switch s.location {
        case .same(let coordinate?): "\(coordinate.latitude),\(coordinate.longitude)"
        case .same(nil): "none"
        case .mixed: "mixed"
        }
        Log.photos.debug("""
            show: \(s.count) selected (\(s.editableCount) editable) rating=\(String(describing: s.rating), privacy: .public) \
            favorite=\(String(describing: s.isFavorite), privacy: .public) caption=\(String(describing: s.caption), privacy: .public) \
            keywords=[\(keywords, privacy: .public)] dates=\(dates, privacy: .public) location=\(location, privacy: .public)
            """)
    }
}
#endif
