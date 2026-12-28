import Foundation
import ImageIO
import PhotoLibrarianCore
import UniformTypeIdentifiers

/// The import history, backups owed, locations, folders, thumbnails and settings.
extension CommandServer {
    var store: LibraryStore {
        get throws {
            guard let store = app.store else {
                throw CommandError(.unavailable, "The import history couldn't be opened: \(app.storeError ?? "unknown error").")
            }
            return store
        }
    }

    // MARK: History

    func history(_ params: LimitParams) throws -> [SessionInfo] {
        let sessions = try store.sessions().map(SessionInfo.init)
        let limit = params.limit ?? 20
        return limit > 0 ? Array(sessions.prefix(limit)) : sessions
    }

    func session(_ params: SessionParams) throws -> SessionDetail {
        let store = try store
        let wanted = params.session.lowercased()
        let matches = try store.sessions().filter { $0.session.id.lowercased().hasPrefix(wanted) }
        guard let summary = matches.first else {
            throw CommandError(.notFound, "No import “\(params.session)”. `photolib history` lists them.")
        }
        guard matches.count == 1 else {
            throw CommandError(.invalidArgument, "“\(params.session)” is the start of \(matches.count) imports' ids: give more of it.")
        }
        let id = summary.session.id
        let limit = params.limit ?? 200
        let files = try store.files(inSession: id, limit: limit > 0 ? limit : Int.max)
        return SessionDetail(
            session: SessionInfo(summary),
            folders: try store.folders(inSession: id).map { $0.path(percentEncoded: false) },
            rolls: try store.filmRolls(inSession: id).map(FilmRollRecordInfo.init),
            files: files.files.map(ImportedFileInfo.init),
            truncated: files.files.count < files.count
        )
    }

    // MARK: Backups owed

    func pendingBackups(_ params: LimitParams) async throws -> PendingBackupsResult {
        let pending = try store.pendingBackups()
        let limit = params.limit ?? 100
        let shown = limit > 0 ? Array(pending.prefix(limit)) : pending
        let online = await AppModel.availability(nil, settings.backup).backup
        return PendingBackupsResult(
            count: pending.count,
            backupFolderOnline: online,
            files: shown.map { ImportedFileInfo($0.file) },
            truncated: shown.count < pending.count
        )
    }

    func resumeBackups() async throws -> Outcome<ImportReportInfo> {
        guard try store.pendingBackupCount() > 0 else { return .done(ImportReportInfo(ImportReport())) }
        guard app.backupProgress == nil else {
            throw CommandError(.busy, "The backups that waited are running already. `photolib status` shows how far they've got.")
        }
        guard let backup = settings.backup, await Self.isAvailableFolder(backup.root) else {
            throw CommandError(.unavailable, "The backup folder isn't there: connect its drive, and the backups run on their own.")
        }
        return .job(JobWork(kind: "backups.resume", title: "Backing up what waited for \(backup.driveName)") { job in
            let report = await self.polling(job, { self.app.backupProgress.map { JobProgress($0) } }) {
                await self.app.resumePendingBackups()
            }
            guard let report else {
                throw job.isCancelled
                    ? CommandError(.cancelled, "Cancelled. What was backed up stays, verified.")
                    : CommandError(.busy, "The backups that waited are running already.")
            }
            return ImportReportInfo(report)
        })
    }

    // MARK: Locations

    func locationsList() async -> [LocationInfo] {
        let locations = app.locations
        let offline = await AppModel.offlineFolders(locations.map(\.url))
        return locations.map { location in
            let role = switch location.role {
            case .primary: "importFolder"
            case .backup: "backup"
            case .added: "added"
            }
            return LocationInfo(path: location.id, name: location.name, role: role, online: !offline.contains(location.id))
        }
    }

    func locationsAdd(_ params: PathParams) async throws -> LocationInfo {
        try checkMayChange(ImportSettings.Key.locationPaths, as: "locationPaths '(\"<path>\")'")
        let url = try Self.absolute(params.path)
        guard await Self.isAvailableFolder(url) else {
            throw CommandError(.unavailable, "\(url.path(percentEncoded: false)) isn't a folder that's there now.")
        }
        app.addLocation(url, show: false)
        let id = Location.url(url.path(percentEncoded: false)).path(percentEncoded: false)
        guard let added = await locationsList().first(where: { $0.path == id }) else {
            throw CommandError(.failed, "The location wasn't added.")
        }
        return added
    }

    func locationsRemove(_ params: PathParams) throws -> MessageResult {
        try checkMayChange(ImportSettings.Key.locationPaths, as: "locationPaths '(\"<path>\")'")
        let url = try Self.absolute(params.path)
        let id = Location.url(url.path(percentEncoded: false)).path(percentEncoded: false)
        guard let location = app.locations.first(where: { $0.id == id }) else {
            throw CommandError(.notFound, "\(id) isn't a location. `photolib locations` lists them.")
        }
        guard location.role == .added else {
            throw CommandError(.invalidArgument, """
                That's the \(location.role == .primary ? "import folder" : "backup folder"); it's listed while it's set. \
                `photolib settings set` changes it.
                """)
        }
        app.removeLocation(location)
        return MessageResult("Removed \(location.name) from Locations. The folder itself is untouched.")
    }

    // MARK: Folders

    /// One folder, or every folder beneath it. Read-only, like Locations.
    func listFolder(_ params: FolderListParams) async throws -> FolderListResult {
        let url = try Self.absolute(params.path)
        let path = url.path(percentEncoded: false)
        guard await Self.isAvailableFolder(url) else {
            return FolderListResult(
                path: path, online: false, subfolders: [], items: [], otherFiles: 0, foldersRead: 0, unreadable: [], truncated: false
            )
        }
        let limit = params.limit ?? 500
        // Which exports in iCloud Photos each file has, as Locations shows them.
        let family = app.photos.importer.family
        return try await Self.list(url, recursive: params.recursive, limit: limit > 0 ? limit : Int.max, family: family)
    }

    @concurrent
    nonisolated static func list(
        _ url: URL, recursive: Bool, limit: Int, family: ExportFamily = ExportFamily()
    ) async throws -> FolderListResult {
        let path = url.path(percentEncoded: false)
        var subfolders: [String] = []
        var items: [FolderItemInfo] = []
        var others = 0
        var read = 0
        var unreadable: [String] = []
        var truncated = false
        do {
            if recursive {
                for try await entry in FolderWalk(url) {
                    switch entry {
                    case .folder(let contents):
                        read += 1
                        if contents.folder != url { subfolders.append(contents.folder.path(percentEncoded: false)) }
                        others += contents.otherFileCount
                        for item in contents.items {
                            guard items.count < limit else {
                                truncated = true
                                break
                            }
                            items.append(FolderItemInfo(item, folder: contents.folder, exports: family.exports(ofFile:)))
                        }
                    case .unreadable(let folder):
                        unreadable.append(folder.path(percentEncoded: false))
                    }
                    if truncated { break }
                }
            } else {
                let contents = try await FolderContents.read(url)
                read = 1
                subfolders = contents.subfolders.map { $0.path(percentEncoded: false) }
                others = contents.otherFileCount
                items = contents.items.prefix(limit).map { FolderItemInfo($0, folder: url, exports: family.exports(ofFile:)) }
                truncated = contents.items.count > limit
            }
        } catch {
            throw CommandError(.unavailable, "Couldn't read \(path): \(error.localizedDescription)")
        }
        return FolderListResult(
            path: path, online: true, subfolders: subfolders, items: items, otherFiles: others, foldersRead: read,
            unreadable: unreadable, truncated: truncated
        )
    }

    // MARK: Thumbnails

    /// A JPEG of a photo or video, for an agent to look at. Written to a new file only:
    /// never over anything, and so never over an original.
    func thumbnail(_ params: ThumbnailParams) async throws -> ThumbnailResult {
        let size = min(max(params.size, 64), 4096)
        let target = params.target
        let isFile = target.hasPrefix("/") || target.hasPrefix("~")
        let thumbnail: Thumbnail
        let name: String
        if isFile {
            let url = URL(filePath: (target as NSString).expandingTildeInPath)
            guard let kind = MediaKind.of(url) else {
                throw CommandError(.invalidArgument, "\(url.lastPathComponent) isn't a photo or video Photo Librarian reads.")
            }
            guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else {
                throw CommandError(.notFound, "There's no file at \(url.path(percentEncoded: false)).")
            }
            guard let made = await Thumbnailer.thumbnail(for: url, kind: kind, maxPixelSize: size) else {
                throw CommandError(.failed, "Couldn't make a picture of \(url.lastPathComponent).")
            }
            thumbnail = made
            name = url.deletingPathExtension().lastPathComponent
        } else {
            (thumbnail, name) = try await photosThumbnail(target, size: size)
        }
        let output = try params.output.map { URL(filePath: ($0 as NSString).expandingTildeInPath) }
            ?? Self.temporaryThumbnailURL(name: name, size: size)
        // Never a new file in the archive either: a mirror would copy it to the backup, where
        // nothing ever deletes it, and a JPEG beside a RAW would look like the camera's own.
        if let root = archiveRoot(containing: output) {
            throw CommandError(.refused, """
                \(output.path(percentEncoded: false)) is inside \(root), which photolib never writes to. \
                Leave out --output, or write it somewhere else.
                """)
        }
        guard let data = Self.jpeg(thumbnail.cgImage) else {
            throw CommandError(.failed, "Couldn't encode the picture.")
        }
        do {
            try data.write(to: output, options: .withoutOverwriting)
        } catch {
            throw CommandError(.refused, "Couldn't write \(output.path(percentEncoded: false)): \(error.localizedDescription) photolib never writes over a file.")
        }
        return ThumbnailResult(path: output.path(percentEncoded: false), width: thumbnail.width, height: thumbnail.height)
    }

    /// The import or backup folder, mirror end, location or open source that `url` is in, if
    /// any: the archive, where photolib writes nothing of its own.
    func archiveRoot(containing url: URL) -> String? {
        var roots = [settings.primaryRootPath, settings.backupRootPath] + settings.locationPaths
        roots += settings.mirrors.flatMap { [$0.source, $0.destination] }
        roots += app.sources.map { $0.source.url.path(percentEncoded: false) }
        let target = Self.comparable(url.deletingLastPathComponent())
        return roots.first { root in
            !root.isEmpty && target.starts(with: Self.comparable(URL(filePath: root, directoryHint: .isDirectory)))
        }
    }

    /// A folder's path, one spelling per place: links followed, the Data volume's firmlinks
    /// and case set aside.
    static func comparable(_ url: URL) -> [String] {
        var path = url.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
        let data = "/System/Volumes/Data"
        if path.hasPrefix(data + "/") { path.removeFirst(data.count) }
        return path.split(separator: "/").map { $0.lowercased() }
    }

    /// A new file in the temporary folder's `photolib` folder.
    static func temporaryThumbnailURL(name: String, size: Int) throws -> URL {
        let folder = URL.temporaryDirectory.appending(path: "photolib", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let tag = UUID().uuidString.prefix(8).lowercased()
        let safe = name.replacingOccurrences(of: "/", with: "-")
        return folder.appending(path: "\(safe)-\(size)-\(tag).jpg")
    }

    static func jpeg(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    // MARK: Settings

    /// One setting as `photolib` names it.
    struct Setting {
        let key: String
        /// The user default behind it, for a development build's check.
        let defaultsKey: String?
        let type: String
        let choices: [String]?
        let description: String
        let get: @MainActor (CommandServer) -> JSONValue
        let set: (@MainActor (CommandServer, String) async throws -> Void)?
    }

    static let settingsTable: [Setting] = [
        .path("import-folder", ImportSettings.Key.primaryRoot, "Where imports go, laid out by the templates. It has to exist: nothing creates it.",
              \.primaryRootPath),
        .bool("backup-enabled", ImportSettings.Key.backupEnabled, "Whether each import is copied to the backup folder too.", \.backupEnabled),
        .path("backup-folder", ImportSettings.Key.backupRoot, "Where each import's second copy goes, in the same layout. It has to exist.",
              \.backupRootPath),
        .template("camera-template", ImportSettings.Key.cameraTemplate, "Folders for camera imports. Empty means {yyyy}/{MM}/{dd}.",
                  \.cameraTemplate),
        .template("film-template", ImportSettings.Key.filmTemplate, "Folders for film rolls. Empty means film/{yyyy}/{roll}.", \.filmTemplate),
        .bool("open-on-card-insert", ImportSettings.Key.openOnCardInsert, "Open the window when a card is inserted.", \.openOnCardInsert),
        .bool("stack-pairs", ImportSettings.Key.stackPairs, "Show a RAW and its JPEG as one tile.", \.stackPairs),
        .bool("show-photos-in-subfolders", ImportSettings.Key.showSubfolders, "Locations show every photo beneath the open folder.",
              \.showSubfolders),
        .bool("copy-live-photo-movies", ImportSettings.Key.copyLiveMovies, "Imports from iCloud Photos copy a Live Photo's movie too.",
              \.copyLiveMovies),
        .bool("copy-raw-only", ImportSettings.Key.copyRawOnly, "Imports from iCloud Photos copy only the RAW of a RAW pair.", \.copyRawOnly),
        .bool("analyse-photos", ImportSettings.Key.analysePhotos,
              "Look at what's in photos in the background, on this Mac, for All Photos' subjects, text and Find Similar.",
              \.analysePhotos),
        .bool("make-thumbnails", ImportSettings.Key.makeThumbnails,
              "Include photos no grid has shown: their thumbnails are made in the background, from the originals, which are only read.",
              \.makeThumbnails),
        Setting(
            key: "backup-schedule", defaultsKey: ImportSettings.Key.backupSchedule, type: "choice",
            choices: ImportSettings.BackupSchedule.allCases.map(\.rawValue),
            description: "How often the mirrors run on their own. manual: only when a drive connects, after an import, or when asked.",
            get: { .string($0.settings.backupSchedule.rawValue) },
            set: { server, value in
                guard let schedule = ImportSettings.BackupSchedule(rawValue: value) else {
                    throw CommandError(.invalidArgument, "The schedule is hourly, every6Hours, daily or manual.")
                }
                server.settings.backupSchedule = schedule
            }
        ),
        .bool("back-up-when-drive-connects", ImportSettings.Key.backupOnMount, "Run the mirrors when a drive they use connects.",
              \.backupOnMount),
        .bool("back-up-after-import", ImportSettings.Key.backupAfterImport, "Run the mirrors after an import.", \.backupAfterImport),
        .bool("notify-backup-problems", ImportSettings.Key.notifyBackupProblems,
              "Notify when a backup fails, or hasn't succeeded in two days.", \.notifyBackupProblems),
        Setting(
            key: "open-at-login", defaultsKey: nil, type: "bool", choices: nil,
            description: "Start Photo Librarian, in the menu bar, when you log in.",
            get: { .bool($0.app.loginItem.isEnabled) },
            set: { server, value in
                let enabled = try CommandServer.bool(value)
                guard server.app.loginItem.canChange else {
                    throw CommandError(.refused, "A development build never changes the login item: it belongs to the installed app.")
                }
                server.app.loginItem.setEnabled(enabled)
                if let error = server.app.loginItem.error { throw CommandError(.failed, error) }
            }
        ),
        Setting(
            key: "lightroom-catalog", defaultsKey: ImportSettings.Key.lightroomCatalog, type: "path", choices: nil,
            description: "A Lightroom Classic catalog (.lrcat) whose keywords, flags, ratings, labels and collections All Photos narrows by. Read from a copy while Lightroom is closed, never changed. Empty: none.",
            get: { .string($0.settings.lightroomCatalogPath) },
            set: { server, value in try await server.setLightroomCatalog(value) }
        ),
        .bool("add-imports-to-lightroom", ImportSettings.Key.addToLightroom,
              "Put each import's new files in line for Photo Librarian's plug-in in Lightroom Classic, which adds them to its catalog where they are. `photolib lightroom` shows how it stands.",
              \.addImportsToLightroom),
        Setting(
            key: "locations", defaultsKey: nil, type: "paths", choices: nil,
            description: "Folders added to Locations. `photolib locations add|remove` changes them.",
            get: { .array($0.settings.locationPaths.map(JSONValue.string)) }, set: nil
        ),
        Setting(
            key: "library-path", defaultsKey: nil, type: "path", choices: nil,
            description: "The import history's database. Only a launch argument changes it.",
            get: { .string($0.settings.libraryPath) }, set: nil
        ),
    ]

    /// A catalog that's there now, or none.
    func setLightroomCatalog(_ value: String) async throws {
        guard !value.isEmpty else {
            settings.lightroomCatalogPath = ""
            return
        }
        let expanded = (value as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else {
            throw CommandError(.invalidArgument, "“\(value)” isn't an absolute path.")
        }
        let url = URL(filePath: expanded, directoryHint: .notDirectory).standardizedFileURL
        guard url.pathExtension.lowercased() == "lrcat" else {
            throw CommandError(.invalidArgument, "\(url.lastPathComponent) isn't a Lightroom catalog: those end in .lrcat.")
        }
        guard await Self.isFile(url) else {
            throw CommandError(.unavailable, "\(url.path(percentEncoded: false)) isn't there: is its drive connected?")
        }
        settings.lightroomCatalogPath = url.path(percentEncoded: false)
    }

    func settingsGet(_ params: SettingParams) throws -> [SettingInfo] {
        let table = try params.key.map { [try Self.setting($0)] } ?? Self.settingsTable
        return table.map(info)
    }

    func settingsSet(_ params: SettingParams) async throws -> SettingInfo {
        guard let key = params.key, let value = params.value else {
            throw CommandError(.invalidArgument, "Say which setting, and its new value.")
        }
        let setting = try Self.setting(key)
        guard let set = setting.set else {
            throw CommandError(.invalidArgument, "\(key) can't be set here. \(setting.description)")
        }
        if let defaultsKey = setting.defaultsKey { try checkMayChange(defaultsKey, as: defaultsKey) }
        try await set(self, value)
        // What the window does when Settings change.
        switch key {
        case "import-folder", "backup-folder", "backup-enabled", "camera-template", "film-template":
            app.settingsChanged()
        case "backup-schedule", "back-up-when-drive-connects", "back-up-after-import":
            app.backup.mirrorsChanged()
        case "copy-live-photo-movies", "copy-raw-only":
            app.photos.importSettingsChanged()
        case "notify-backup-problems":
            if settings.notifyBackupProblems { app.backup.prepareNotifications() }
        case "lightroom-catalog":
            app.library.lightroomChanged()
        case "add-imports-to-lightroom":
            app.lightroom.refresh()
        case "analyse-photos", "make-thumbnails":
            app.library.analysisSettingChanged()
        default:
            break
        }
        return info(setting)
    }

    private func info(_ setting: Setting) -> SettingInfo {
        SettingInfo(
            key: setting.key, value: setting.get(self), type: setting.type, choices: setting.choices,
            description: setting.description, writable: setting.set != nil
        )
    }

    static func setting(_ key: String) throws -> Setting {
        guard let setting = settingsTable.first(where: { $0.key == key }) else {
            let keys = settingsTable.map(\.key).joined(separator: ", ")
            throw CommandError(.invalidArgument, "No setting “\(key)”. The settings are: \(keys).")
        }
        return setting
    }

    static func bool(_ value: String) throws -> Bool {
        switch value.lowercased() {
        case "true", "yes", "on", "1": return true
        case "false", "no", "off", "0": return false
        default: throw CommandError(.invalidArgument, "“\(value)” isn't on or off: use true or false.")
        }
    }
}

@MainActor
extension CommandServer.Setting {
    static func bool(
        _ key: String, _ defaultsKey: String, _ description: String,
        _ property: ReferenceWritableKeyPath<ImportSettings, Bool>
    ) -> Self {
        Self(
            key: key, defaultsKey: defaultsKey, type: "bool", choices: nil, description: description,
            get: { .bool($0.settings[keyPath: property]) },
            set: { server, value in server.settings[keyPath: property] = try CommandServer.bool(value) }
        )
    }

    /// A root folder: it has to be there now, on its own drive. Empty unsets it.
    static func path(
        _ key: String, _ defaultsKey: String, _ description: String,
        _ property: ReferenceWritableKeyPath<ImportSettings, String>
    ) -> Self {
        Self(
            key: key, defaultsKey: defaultsKey, type: "path", choices: nil, description: description,
            get: { .string($0.settings[keyPath: property]) },
            set: { server, value in
                guard !value.isEmpty else {
                    server.settings[keyPath: property] = ""
                    return
                }
                let url = try CommandServer.absolute(value)
                guard await CommandServer.isAvailableFolder(url) else {
                    throw CommandError(.unavailable, """
                        \(url.path(percentEncoded: false)) isn't a folder that's there now. It has to exist already: \
                        Photo Librarian never creates it, so an unplugged drive can't turn into a folder on your Mac.
                        """)
                }
                server.settings[keyPath: property] = url.path(percentEncoded: false)
            }
        )
    }

    static func template(
        _ key: String, _ defaultsKey: String, _ description: String,
        _ property: ReferenceWritableKeyPath<ImportSettings, String>
    ) -> Self {
        Self(
            key: key, defaultsKey: defaultsKey, type: "template", choices: nil,
            description: description + " Tokens: " + FolderTemplate.tokens + ".",
            get: { .string($0.settings[keyPath: property]) },
            set: { server, value in
                if value.hasPrefix("/") || value.split(separator: "/").contains("..") {
                    throw CommandError(.invalidArgument, "A template is a path under the root: no leading / and no “..”.")
                }
                server.settings[keyPath: property] = value
            }
        )
    }
}
