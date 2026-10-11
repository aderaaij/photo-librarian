import Foundation
import PhotoLibrarianCore

/// The film rolls the library has details for, wherever they're filed (`RollDetailsRecord`),
/// for Locations' headings, All Photos and `photolib film`.
///
/// Only the app's own records: details live in `LibraryStore`, and nothing is ever written
/// into the scans or the folders. Saving details never renames a folder either; the name its
/// details give it is shown, to rename it by, on both drives, with Lightroom.
@MainActor @Observable
final class FilmRollsModel {
    private(set) var folders = FilmFolders([])
    private(set) var error: String?

    /// Called after details change: All Photos dates and describes frames by them.
    @ObservationIgnored var onChange: @MainActor () -> Void = {}
    @ObservationIgnored private let store: LibraryStore?
    @ObservationIgnored private var read: Task<Void, Never>?

    init(store: LibraryStore?) {
        self.store = store
    }

    var records: [RollDetailsRecord] { folders.records }

    /// Cameras used before, the most recent first, for suggestions.
    var cameras: [String] {
        Self.distinct(records.sorted { $0.updatedAt > $1.updatedAt }.compactMap(\.details.camera))
    }

    /// Stocks used before, the most recent first, then every stock the app knows.
    var stocks: [String] {
        let used = records.sorted { $0.updatedAt > $1.updatedAt }.compactMap(\.details.stock)
        return Self.distinct(used + FilmStock.catalog.map(\.title))
    }

    /// Once what's being read is read: the first catalog waits for it, or it'd have no rolls.
    func waitUntilRead() async {
        await read?.value
    }

    func load() {
        guard let store else { return }
        let previous = read
        read = Task {
            await previous?.value
            do {
                folders = FilmFolders(try await Self.read(store))
                error = nil
            } catch {
                self.error = error.localizedDescription
                Log.store.error("Couldn't read film rolls: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Where a folder is filed (`FilmFolders.relative`): under the import folder or its backup,
    /// else the innermost location. Links are followed if need be — a listing can give
    /// `/private/tmp` for `/tmp` — off the main actor, since that asks the file system.
    @concurrent
    nonisolated static func relative(_ folder: URL, settings: (archive: [String], locations: [String])) async -> String? {
        func resolved(_ paths: [String]) -> [String] {
            paths + paths.map { URL(filePath: $0, directoryHint: .isDirectory).resolvingSymlinksInPath().folderKey }
        }
        let (archive, locations) = (resolved(settings.archive), resolved(settings.locations))
        for path in [folder.folderKey, folder.resolvingSymlinksInPath().folderKey] {
            if let relative = FilmFolders.relative(path, archive: archive, locations: locations) { return relative }
        }
        return nil
    }

    /// Keeps `details` for the folder at `relative` under the root it's filed in, with the
    /// names of its frames, which find it again if it's renamed.
    @discardableResult
    func save(_ details: FilmDetails, folder relative: String, frames: [String]) async throws -> RollDetailsRecord {
        guard let store else { throw CocoaError(.fileNoSuchFile) }
        let record = try await Self.save(RollDetailsRecord(folder: relative, frames: frames, details: details), in: store)
        await reload()
        return record
    }

    func forget(folder relative: String) async throws {
        guard let store else { return }
        try await Self.forget(relative, in: store)
        await reload()
    }

    /// Rolls found again in folders of other names (`FilmFolders.moved`).
    func moved(_ moves: [(id: Int64, folder: String)]) async {
        guard let store, !moves.isEmpty else { return }
        for move in moves {
            Log.store.notice("Film roll \(move.id) is now at \(move.folder, privacy: .public)")
        }
        do { try await Self.move(moves, in: store) } catch {
            Log.store.error("Couldn't follow renamed rolls: \(error.localizedDescription, privacy: .public)")
        }
        await reload()
    }

    /// Reads them again — an import kept some — and tells All Photos.
    func refresh() {
        Task { await reload() }
    }

    private func reload() async {
        load()
        await read?.value
        onChange()
    }

    // MARK: Off the main actor

    @concurrent
    private nonisolated static func read(_ store: LibraryStore) async throws -> [RollDetailsRecord] {
        try store.rollDetails()
    }

    @concurrent
    private nonisolated static func save(_ record: RollDetailsRecord, in store: LibraryStore) async throws -> RollDetailsRecord {
        try store.saveRoll(record)
    }

    @concurrent
    private nonisolated static func forget(_ folder: String, in store: LibraryStore) async throws {
        try store.forgetRoll(folder: folder)
    }

    @concurrent
    private nonisolated static func move(_ moves: [(id: Int64, folder: String)], in store: LibraryStore) async throws {
        for move in moves { try store.moveRoll(move.id, to: move.folder) }
    }

    private static func distinct(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { seen.insert($0.lowercased()).inserted }
    }
}
