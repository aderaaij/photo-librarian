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

/// One location as it's being explored: which folder is open and what's in it.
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

    let location: Location
    let id: String
    /// From the location's root down to the open folder.
    private(set) var trail: [URL]
    private(set) var phase: Phase = .loading
    private(set) var contents: FolderContents?
    var filter: Filter = .all
    var previewURL: URL?

    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var hasLoaded = false
    private let settings: ImportSettings

    init(location: Location, settings: ImportSettings) {
        self.location = location
        self.id = location.id
        self.trail = [location.url]
        self.settings = settings
    }

    var folder: URL { trail[trail.count - 1] }
    var isAtRoot: Bool { trail.count == 1 }

    /// What the grid shows: each RAW+JPEG pair as one tile, or every file on its own, the
    /// same as the import grid.
    var visibleItems: [FolderItem] {
        guard let contents else { return [] }
        let items = settings.stackPairs ? contents.items : contents.items.flatMap(\.unstacked)
        switch filter {
        case .all: return items
        case .photos: return items.filter { !$0.isVideo }
        case .videos: return items.filter(\.isVideo)
        }
    }

    var hasPairs: Bool { contents?.items.contains { $0.files.count > 1 } ?? false }
    var previewURLs: [URL] { visibleItems.map(\.previewFile.url) }

    // MARK: Moving around

    func loadIfNeeded() {
        if !hasLoaded { load() }
    }

    func open(_ subfolder: URL) {
        trail.append(subfolder)
        load()
    }

    /// Back to a folder on the way down, by its place in the trail.
    func go(to index: Int) {
        guard index < trail.count - 1 else { return }
        trail.removeSubrange((index + 1)...)
        load()
    }

    func goUp() {
        go(to: trail.count - 2)
    }

    /// Opens a folder at or beneath the location's root, with every folder in between on the
    /// trail.
    func reveal(_ url: URL) {
        let root = location.url.pathComponents
        let target = Location.url(url.path(percentEncoded: false)).pathComponents
        guard target.starts(with: root) else { return }
        var trail = [location.url]
        for component in target.dropFirst(root.count) {
            trail.append(trail[trail.count - 1].appending(path: component, directoryHint: .isDirectory))
        }
        self.trail = trail
        load()
    }

    /// Reads the open folder again. Nothing watches it, so what changed since shows up here.
    func load() {
        hasLoaded = true
        loadTask?.cancel()
        let folder = folder
        if contents?.folder != folder { phase = .loading }
        previewURL = nil
        let root = location.url
        loadTask = Task {
            let result = await Self.read(folder, root: root)
            guard !Task.isCancelled else { return }
            switch result {
            case .read(let contents):
                self.contents = contents
                phase = .ready
            case .offline:
                contents = nil
                phase = .offline
            case .failed(let message):
                contents = nil
                phase = .failed(message)
                Log.app.error("Couldn't read \(folder.path(percentEncoded: false), privacy: .public): \(message, privacy: .public)")
            }
        }
    }

    /// The drive came or went. A location that's back is read again.
    func availabilityChanged(isOnline: Bool) {
        guard hasLoaded else { return }
        if isOnline, phase == .offline {
            load()
        } else if !isOnline, phase != .offline {
            loadTask?.cancel()
            contents = nil
            previewURL = nil
            phase = .offline
        }
    }

    enum ReadResult: Sendable {
        case read(FolderContents)
        case offline
        case failed(String)
    }

    /// Off the main actor: an asleep NAS can take seconds to answer.
    @concurrent
    nonisolated static func read(_ folder: URL, root: URL) async -> ReadResult {
        guard root.isExistingFolder else { return .offline }
        do {
            return .read(try await FolderContents.read(folder))
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}
