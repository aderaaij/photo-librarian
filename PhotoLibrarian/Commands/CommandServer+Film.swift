import Foundation
import PhotoLibrarianCore

/// Film rolls after they're filed: the details the library keeps for a folder of scans.
/// Nothing on disk changes — not the scans, and not the folders' names.
extension CommandServer {
    /// Where a roll can be: the import folder and its backup, then the locations.
    private var filmRootSettings: (archive: [String], locations: [String]) {
        func keys(_ paths: [String]) -> [String] {
            paths.filter { !$0.isEmpty }.map { URL(filePath: $0, directoryHint: .isDirectory).folderKey }
        }
        return (keys([settings.primaryRootPath, settings.backupRootPath]), keys(settings.locationPaths))
    }

    private var filmRoots: [String] { filmRootSettings.archive + filmRootSettings.locations }

    func filmList() async -> [FilmFolderInfo] {
        let roots = filmRoots
        var rolls: [FilmFolderInfo] = []
        for record in app.filmRolls.records {
            let paths = await Self.copies(of: record.folder, under: roots)
            rolls.append(FilmFolderInfo(
                folder: record.folder, paths: paths, saved: true, details: record.details,
                frames: record.frames.count, updatedAt: record.updatedAt
            ))
        }
        return rolls
    }

    func filmShow(_ params: FilmFolderParams) async throws -> FilmFolderInfo {
        let folder = try await filmFolder(params.folder)
        return try await info(folder)
    }

    func filmSet(_ params: FilmSetParams) async throws -> FilmFolderInfo {
        guard !params.edit.isEmpty else {
            throw CommandError(.invalidArgument, "Nothing to set: give --developed, --camera, --stock, --push, --lab-roll or the days it was shot.")
        }
        if params.edit.name != nil || params.edit.roll != nil {
            throw CommandError(.invalidArgument, "A folder's name isn't changed here: rename it on both drives, with Lightroom.")
        }
        let folder = try await filmFolder(params.folder)
        let edit = try ParsedRollEdit(params.edit)
        var details = folder.saved?.details ?? folder.guess
        edit.apply(to: &details)
        if details.isDeveloped(after: DayKey(.now)) {
            throw CommandError(.invalidArgument, "\(details.developed) is after today: a roll can't have been developed then.")
        }
        do {
            try await app.filmRolls.save(details, folder: folder.relative, frames: folder.frames.map(\.name))
        } catch {
            throw CommandError(.unavailable, "Couldn't keep the roll's details: \(error.localizedDescription)")
        }
        return try await info(filmFolder(params.folder))
    }

    func filmForget(_ params: FilmFolderParams) async throws -> MessageResult {
        let folder = try await filmFolder(params.folder)
        guard folder.saved != nil else {
            throw CommandError(.notFound, "The library has no details for \(folder.relative).")
        }
        try await app.filmRolls.forget(folder: folder.relative)
        return MessageResult("Forgot the details of \(folder.relative). Nothing on disk changed.")
    }

    // MARK: Finding the folder

    /// A folder of scans: where it is under its root, the copies there are, its frames, and
    /// the details kept for it or else what its name and frames suggest.
    private struct FilmFolder {
        let relative: String
        let paths: [String]
        let frames: [CardFile]
        let saved: RollDetailsRecord?
        let guess: FilmDetails
    }

    /// A folder by its path, or by where it is under the import folder (`film/2026/Roll8264 …`).
    private func filmFolder(_ text: String) async throws -> FilmFolder {
        let roots = filmRoots
        guard !roots.isEmpty else {
            throw CommandError(.unavailable, "No import folder or location is set: `photolib settings set import-folder <path>`.")
        }
        var relative: String
        var saved: RollDetailsRecord?
        if text.hasPrefix("/") || text.hasPrefix("~") {
            let url = try Self.absolute(text)
            guard let found = await FilmRollsModel.relative(url, settings: filmRootSettings) else {
                throw CommandError(.invalidArgument, "\(url.path(percentEncoded: false)) isn't in a folder below the import folder, its backup or a location.")
            }
            relative = found
            // Matched the way Locations and All Photos match it: by the end of its path.
            saved = app.filmRolls.folders.roll(atFolder: url.folderKey)
        } else {
            relative = text.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
            guard !relative.isEmpty, !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else {
                throw CommandError(.invalidArgument, "“\(text)” isn't a folder: give its path, or where it is under the import folder.")
            }
            saved = app.filmRolls.folders.roll(atFolder: relative)
        }
        if let saved { relative = saved.folder }
        let paths = await Self.copies(of: relative, under: roots)
        guard saved != nil || !paths.isEmpty else {
            throw CommandError(.notFound, "No folder \(relative) under the import folder, its backup or a location.")
        }
        let frames = await Self.frames(in: paths.first.map { URL(filePath: $0, directoryHint: .isDirectory) })
        var guess = FilmDetails.guess(
            folderName: (relative as NSString).lastPathComponent,
            frames: frames.map { FilmDetails.Frame(name: $0.name, modified: $0.modificationDate) },
            today: DayKey(.now)
        )
        if guess.camera == nil, let frame = frames.first(where: { $0.kind == .image }) {
            guess.camera = await Self.camera(of: frame.url)
        }
        return FilmFolder(relative: relative, paths: paths, frames: frames, saved: saved, guess: guess)
    }

    private func info(_ folder: FilmFolder) async throws -> FilmFolderInfo {
        FilmFolderInfo(
            folder: folder.relative,
            paths: folder.paths,
            saved: folder.saved != nil,
            details: folder.saved?.details ?? folder.guess,
            frames: folder.frames.isEmpty ? folder.saved?.frames.count ?? 0 : folder.frames.count,
            updatedAt: folder.saved?.updatedAt
        )
    }

    // MARK: Off the main actor

    /// The roots that have this folder now. An asleep NAS can take seconds to answer.
    @concurrent
    private nonisolated static func copies(of relative: String, under roots: [String]) async -> [String] {
        roots
            .map { URL(filePath: $0, directoryHint: .isDirectory).appending(path: relative, directoryHint: .isDirectory) }
            .filter(\.isAvailableFolder)
            .map(\.folderKey)
    }

    private static func frames(in folder: URL?) async -> [CardFile] {
        guard let folder, let contents = try? await FolderContents.read(folder) else { return [] }
        return contents.items.flatMap(\.files)
    }

    @concurrent
    private nonisolated static func camera(of url: URL) async -> String? {
        let metadata = MetadataReader.read(url)
        return FilmDetails.cameraName(make: metadata.cameraMake, model: metadata.cameraModel)
    }
}
