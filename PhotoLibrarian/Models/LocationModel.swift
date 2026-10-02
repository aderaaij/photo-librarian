import Foundation
import Observation
import PhotoLibrarianCore

/// A folder of photos to explore: the import folder, its backup, or one the user added.
struct Location: Identifiable, Hashable {
    enum Role {
        case primary
        case backup
        case added
    }

    let url: URL
    let role: Role

    init(path: String, role: Role) {
        self.url = Self.url(path)
        self.role = role
    }

    /// Every location's URL is made here, so the same folder always has the same id.
    static func url(_ path: String) -> URL {
        URL(filePath: path, directoryHint: .isDirectory).standardizedFileURL
    }

    var id: String { url.path(percentEncoded: false) }

    /// `pictures on Photo SSD`; a whole drive is just its name, and a folder on this Mac
    /// just the folder's.
    var name: String {
        let folder = url.lastPathComponent
        let components = url.pathComponents
        if components.count == 3, components[1] == "Volumes" { return folder }
        return url.driveName == "This Mac" ? folder : "\(folder) on \(url.driveName)"
    }

    var caption: String {
        switch role {
        case .primary: "Import folder"
        case .backup: "Backup"
        case .added: (url.deletingLastPathComponent().path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath
        }
    }

    var symbol: String {
        switch role {
        case .primary: "externaldrive"
        case .backup: "externaldrive.badge.timemachine"
        case .added: "folder"
        }
    }

    /// The import folder and its backup, then the added folders, each once.
    @MainActor
    static func all(_ settings: ImportSettings) -> [Location] {
        var locations: [Location] = []
        if let primary = settings.primary {
            locations.append(Location(path: primary.root.path(percentEncoded: false), role: .primary))
        }
        if let backup = settings.backup {
            locations.append(Location(path: backup.root.path(percentEncoded: false), role: .backup))
        }
        for path in settings.locationPaths {
            locations.append(Location(path: path, role: .added))
        }
        var seen = Set<String>()
        return locations.filter { seen.insert($0.id).inserted }
    }
}

extension URL {
    /// One spelling per folder, whichever way the URL was made: standardized, and without a
    /// trailing slash.
    var folderKey: String {
        let path = standardizedFileURL.path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    /// Whether this is `folder` or somewhere inside it. By path component: `pictures2`
    /// isn't inside `pictures`.
    func isWithin(_ folder: URL) -> Bool {
        standardizedFileURL.pathComponents.starts(with: folder.standardizedFileURL.pathComponents)
    }
}

/// A folder in the sidebar's tree, the way Lightroom's Folders panel shows one.
///
/// Its subfolders are listed the first time it's expanded — one listing, never a walk — or
/// learned from what the grid has read. Until then it's shown as if it might have some.
@MainActor @Observable
final class FolderNode: Identifiable {
    let url: URL
    let id: String
    /// nil until listed; empty for a folder with no folders in it (or one that couldn't be
    /// read).
    private(set) var children: [FolderNode]?
    var isExpanded = false

    @ObservationIgnored private var listing: Task<Void, Never>?

    init(url: URL) {
        self.url = url
        self.id = url.folderKey
    }

    var name: String { url.lastPathComponent }

    func setExpanded(_ expanded: Bool) {
        isExpanded = expanded
        if expanded { Task { await listChildren() } }
    }

    /// Lists the folders in this one, unless they're known. `again` lists them anyway.
    func listChildren(again: Bool = false) async {
        if let listing { return await listing.value }
        guard again || children == nil else { return }
        let url = url
        let task = Task {
            let subfolders = try? await FolderContents.read(url).subfolders
            if Task.isCancelled { return }
            learn(subfolders ?? [])
        }
        listing = task
        await task.value
        listing = nil
    }

    /// The folders in this one, found another way: the grid's listing or a walk. Nodes that
    /// are already there keep what they know.
    func learn(_ subfolders: [URL]) {
        let known = Dictionary((children ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let nodes = subfolders.map { known[$0.folderKey] ?? FolderNode(url: $0) }
        if nodes.map(\.id) != children?.map(\.id) { children = nodes }
    }

    /// The node for `folder`, if every folder on the way down to it has been listed.
    func node(for folder: URL) -> FolderNode? {
        let target = folder.standardizedFileURL.pathComponents
        let start = url.standardizedFileURL.pathComponents
        guard target.starts(with: start) else { return nil }
        var node = self
        for name in target.dropFirst(start.count) {
            guard let next = node.children?.first(where: { $0.name == name }) else { return nil }
            node = next
        }
        return node
    }

    /// Expands every folder on the way down to `folder`, listing them as needed, so the
    /// tree shows it.
    func expand(toShow folder: URL) async {
        let target = folder.standardizedFileURL.pathComponents
        let start = url.standardizedFileURL.pathComponents
        guard target.starts(with: start) else { return }
        var node = self
        for name in target.dropFirst(start.count) {
            if !node.isExpanded { node.isExpanded = true }
            await node.listChildren()
            guard let next = node.children?.first(where: { $0.name == name }) else { return }
            node = next
        }
    }

    /// Forgets everything listed beneath it: the drive went away.
    func forget() {
        listing?.cancel()
        listing = nil
        children = nil
        isExpanded = false
    }
}

/// One folder's photos in the grid. With subfolders shown, each folder is a section.
struct FolderSection: Identifiable {
    let folder: URL
    let items: [FolderItem]

    var id: String { folder.folderKey }
}

/// One location as it's being explored: which folder is open, and its photos — with those
/// in every folder beneath it, when subfolders are shown.
///
/// Read-only. It lists folders and shows what's in them. Nothing here creates, renames,
/// moves or deletes anything: Lightroom finds its photos by path.
@MainActor @Observable
final class LocationModel: Identifiable {
    enum Phase: Equatable {
        case loading
        case ready
        /// The drive or share the location is on isn't there.
        case offline
        case failed(String)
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
    }

    /// What the grid shows, worked out once for each change rather than on every redraw: a
    /// walk can bring tens of thousands of photos.
    struct Visible {
        var sections: [FolderSection] = []
        var itemCount = 0
        /// Before the filter: every photo and video read so far.
        var totalItemCount = 0
        var otherFileCount = 0
        var hasPairs = false
        var previewURLs: [URL] = []
    }

    let location: Location
    let id: String
    /// The sidebar's folders for this location.
    let tree: FolderNode
    /// From the location's root down to the open folder.
    private(set) var trail: [URL]
    private(set) var phase: Phase = .loading
    /// The open folder first, then — with subfolders shown — every folder beneath it, newest
    /// first (`FolderOrder.newestFirst`), each before the folders in it.
    private(set) var folders: [FolderContents] = []
    /// Whether `folders` goes beneath the open folder.
    private(set) var showsSubfolders: Bool
    /// Subfolders are still being read; `folders` grows as they are.
    private(set) var isWalking = false
    private(set) var unreadableFolders: [URL] = []
    var filter: Filter = .all
    var previewURL: URL?
    /// A file to pick out in the grid: the original of an iCloud Photos export, say. Until
    /// the view moves to another folder.
    private(set) var highlighted: URL?
    /// Each picture's shape, width over height, by the file its thumbnail is made from:
    /// rows of whole pictures are laid out by them. Learned from the thumbnails as they're
    /// shown, so a picture not shown yet is taken to be 3:2, like most cameras' photos.
    private(set) var aspects: [String: Double] = [:]
    @ObservationIgnored private var learnedAspects: [String: Double] = [:]
    @ObservationIgnored private var isLearningAspects = false
    /// Tells the app the open folder changed, so the sidebar selects it.
    @ObservationIgnored var onNavigate: (@MainActor (URL) -> Void)?

    /// A finished walk. It also answers for every folder beneath the one it started from.
    private struct Walked {
        let folders: [FolderContents]
        let unreadable: [URL]
    }

    @ObservationIgnored private var loadTask: Task<Void, Never>?
    /// What `folders` is, or is being loaded as: which folder, with or without subfolders.
    @ObservationIgnored private var loaded: (folder: String, subfolders: Bool)?
    /// Finished walks while the app runs, by folder. Reload forgets them.
    @ObservationIgnored private var walks: [String: Walked] = [:]
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var visibleCache: (key: VisibleKey, value: Visible)?
    private let settings: ImportSettings

    private struct VisibleKey: Equatable {
        let generation: Int
        let filter: Filter
        let stack: Bool
    }

    init(location: Location, settings: ImportSettings) {
        self.location = location
        self.id = location.id
        self.tree = FolderNode(url: location.url)
        self.trail = [location.url]
        self.settings = settings
        self.showsSubfolders = settings.showSubfolders
    }

    var folder: URL { trail[trail.count - 1] }
    var isAtRoot: Bool { trail.count == 1 }
    /// The open folder's own listing, once it's read.
    var contents: FolderContents? {
        folders.first.flatMap { $0.folder.folderKey == folder.folderKey ? $0 : nil }
    }

    var visible: Visible {
        let key = VisibleKey(generation: generation, filter: filter, stack: settings.stackPairs)
        let folders = folders   // read, so a view that shows this redraws when it changes
        if let visibleCache, visibleCache.key == key { return visibleCache.value }
        var visible = Visible()
        for contents in folders {
            visible.totalItemCount += contents.items.count
            visible.otherFileCount += contents.otherFileCount
            if !visible.hasPairs { visible.hasPairs = contents.items.contains { $0.files.count > 1 } }
            var items = key.stack ? contents.items : contents.items.flatMap(\.unstacked)
            switch key.filter {
            case .all: break
            case .photos: items.removeAll(where: \.isVideo)
            case .videos: items.removeAll { !$0.isVideo }
            }
            guard !items.isEmpty else { continue }
            visible.sections.append(FolderSection(folder: contents.folder, items: items))
            visible.itemCount += items.count
            visible.previewURLs.append(contentsOf: items.map(\.previewFile.url))
        }
        visibleCache = (key, visible)
        return visible
    }

    func aspect(of item: FolderItem) -> Double {
        aspects[item.thumbnailFile.url.path(percentEncoded: false)] ?? 1.5
    }

    /// A thumbnail's been shown. Shapes come in a screenful at a time, so they're taken
    /// together: the rows are laid out again once, not once for each.
    func learnAspect(_ aspect: Double, of item: FolderItem) {
        let key = item.thumbnailFile.url.path(percentEncoded: false)
        guard aspect.isFinite, aspect > 0, aspects[key] != aspect else { return }
        learnedAspects[key] = aspect
        guard !isLearningAspects else { return }
        isLearningAspects = true
        Task {
            try? await Task.sleep(for: .milliseconds(80))
            aspects.merge(learnedAspects) { $1 }
            learnedAspects = [:]
            isLearningAspects = false
        }
    }

    // MARK: Moving around

    /// Reads the open folder when it hasn't been, or was read another way.
    func loadIfNeeded() {
        if loaded?.folder != folder.folderKey || loaded?.subfolders != settings.showSubfolders { load() }
    }

    func open(_ subfolder: URL) {
        trail.append(subfolder)
        moved()
    }

    /// Back to a folder on the way down, by its place in the trail.
    func go(to index: Int) {
        guard index < trail.count - 1 else { return }
        trail.removeSubrange((index + 1)...)
        moved()
    }

    func goUp() {
        go(to: trail.count - 2)
    }

    /// Opens a folder at or beneath the location's root, with every folder in between on the
    /// trail. Opening the one that's open does nothing.
    func reveal(_ url: URL) {
        let root = location.url.pathComponents
        let target = Location.url(url.path(percentEncoded: false)).pathComponents
        guard target.starts(with: root), url.folderKey != folder.folderKey else { return }
        var trail = [location.url]
        for component in target.dropFirst(root.count) {
            trail.append(trail[trail.count - 1].appending(path: component, directoryHint: .isDirectory))
        }
        self.trail = trail
        moved()
    }

    /// Picks out a file in the grid, which scrolls to it.
    func highlight(_ url: URL?) {
        highlighted = url
    }

    /// The item that is the picked-out file, or holds it — the RAF of a RAW+JPEG pair —
    /// once the open folder's been read. By name within the open folder: a listing gives
    /// files under the path its folder resolves to (`/private/tmp` for `/tmp`), not always
    /// the one it was opened by.
    func highlightedItemID(in visible: Visible) -> String? {
        guard let name = highlighted?.lastPathComponent,
              let section = visible.sections.first(where: { $0.folder.folderKey == folder.folderKey })
        else { return nil }
        let item = section.items.first { $0.files.contains { $0.url.lastPathComponent == name } }
            ?? section.items.first { $0.files.contains { $0.url.lastPathComponent.caseInsensitiveCompare(name) == .orderedSame } }
        return item?.id
    }

    private func moved() {
        highlighted = nil
        load()
        let folder = folder
        onNavigate?(folder)
        Task { await tree.expand(toShow: folder) }
    }

    /// Stops a walk that hasn't finished — the view went away. It starts over when it's back.
    func pause() {
        guard isWalking else { return }
        loadTask?.cancel()
        isWalking = false
        loaded = nil
    }

    /// Reads the open folder again, and anything walked before. Nothing watches folders, so
    /// what changed since shows up here.
    func reload() {
        walks.removeAll()
        let folder = folder
        Task { await tree.node(for: folder)?.listChildren(again: true) }
        load()
    }

    /// Reads the open folder — and, with subfolders shown, walks everything beneath it.
    func load() {
        loadTask?.cancel()
        let folder = folder
        let subfolders = settings.showSubfolders
        if showsSubfolders != subfolders || contents == nil { setFolders([]) }
        loaded = (folder.folderKey, subfolders)
        showsSubfolders = subfolders
        isWalking = false
        unreadableFolders = []
        previewURL = nil
        if subfolders, let walked = walked(folder) {
            setFolders(walked.folders)
            unreadableFolders = walked.unreadable
            phase = .ready
            return
        }
        if folders.isEmpty { phase = .loading }
        let root = location.url
        loadTask = Task {
            if subfolders {
                await walk(folder, root: root)
            } else {
                await read(folder, root: root)
            }
        }
    }

    private func read(_ folder: URL, root: URL) async {
        let result = await Self.read(folder, root: root)
        guard !Task.isCancelled else { return }
        switch result {
        case .read(let contents):
            setFolders([contents])
            tree.node(for: folder)?.learn(contents.subfolders)
            phase = .ready
        case .offline:
            wentOffline()
        case .failed(let message):
            failed(message)
        }
    }

    private func walk(_ folder: URL, root: URL) async {
        guard await Self.isOnline(root) else {
            if !Task.isCancelled { wentOffline() }
            return
        }
        isWalking = true
        var found: [FolderContents] = []
        var unreadable: [URL] = []
        var shown = ContinuousClock.now
        #if DEBUG
        // `-debugSlowWalk <seconds>` waits that long after each folder, the way a share does.
        let slowWalk = UserDefaults.standard.double(forKey: "debugSlowWalk")
        #endif
        do {
            // In the grid's order, so it fills from this month down.
            for try await entry in FolderWalk(folder, order: .newestFirst) {
                #if DEBUG
                if slowWalk > 0 { try await Task.sleep(for: .seconds(slowWalk)) }
                #endif
                switch entry {
                case .folder(let contents):
                    found.append(contents)
                    tree.node(for: contents.folder)?.learn(contents.subfolders)
                case .unreadable(let url):
                    unreadable.append(url)
                    Log.app.error("Couldn't read \(url.path(percentEncoded: false), privacy: .public)")
                }
                // Often enough to watch the grid fill, not so often it does nothing but redraw.
                if phase != .ready || ContinuousClock.now - shown > .milliseconds(250) {
                    setFolders(found)
                    unreadableFolders = unreadable
                    phase = .ready
                    shown = .now
                }
            }
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            isWalking = false
            failed(error.localizedDescription)
            return
        }
        guard !Task.isCancelled else { return }
        setFolders(found)
        unreadableFolders = unreadable
        isWalking = false
        phase = .ready
        walks[folder.folderKey] = Walked(folders: found, unreadable: unreadable)
        let items = found.reduce(0) { $0 + $1.items.count }
        let folders = found.count
        Log.app.notice("Walked \(folder.path(percentEncoded: false), privacy: .public): \(items) items in \(folders) folders")
    }

    /// A finished walk of this folder, or of one above it — everything beneath a folder is
    /// in its walk, in the same order.
    private func walked(_ folder: URL) -> Walked? {
        if let exact = walks[folder.folderKey] { return exact }
        for walked in walks.values {
            guard let start = walked.folders.first?.folder, folder.isWithin(start) else { continue }
            let folders = walked.folders.filter { $0.folder.isWithin(folder) }
            guard folders.first?.folder.folderKey == folder.folderKey else { continue }
            return Walked(folders: folders, unreadable: walked.unreadable.filter { $0.isWithin(folder) })
        }
        return nil
    }

    private func setFolders(_ folders: [FolderContents]) {
        self.folders = folders
        generation += 1
    }

    private func wentOffline() {
        setFolders([])
        previewURL = nil
        isWalking = false
        phase = .offline
    }

    private func failed(_ message: String) {
        setFolders([])
        phase = .failed(message)
        Log.app.error("Couldn't read \(self.folder.path(percentEncoded: false), privacy: .public): \(message, privacy: .public)")
    }

    /// The drive came or went. A location that's back is read again.
    func availabilityChanged(isOnline: Bool) {
        if !isOnline { tree.forget() }
        guard loaded != nil || phase == .offline else { return }
        if isOnline, phase == .offline {
            load()
        } else if !isOnline, phase != .offline {
            loadTask?.cancel()
            walks.removeAll()
            wentOffline()
        }
    }

    enum ReadResult: Sendable {
        case read(FolderContents)
        case offline
        case failed(String)
    }

    /// Off the main actor: an asleep NAS can take seconds to answer. A root left behind at
    /// an unplugged drive's mount point is offline, not empty.
    @concurrent
    nonisolated static func read(_ folder: URL, root: URL) async -> ReadResult {
        guard root.isAvailableFolder else { return .offline }
        do {
            return .read(try await FolderContents.read(folder))
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    @concurrent
    nonisolated static func isOnline(_ root: URL) async -> Bool {
        root.isAvailableFolder
    }
}
