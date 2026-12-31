import Foundation
import Observation
import PhotoLibrarianCore

/// Where imports go, kept in user defaults.
///
/// Every key can be overridden for one launch from the command line
/// (`-primaryRootPath /tmp/x`). That's how development runs stay out of the real
/// archive — see CLAUDE.md.
@MainActor @Observable
final class ImportSettings {
    enum Key {
        static let primaryRoot = "primaryRootPath"
        /// Named before there was more than one profile; it holds the camera layout.
        static let cameraTemplate = "primaryTemplate"
        static let filmTemplate = "filmTemplate"
        static let backupEnabled = "backupEnabled"
        static let backupRoot = "backupRootPath"
        static let openOnCardInsert = "openOnCardInsert"
        static let stackPairs = "stackRawAndJPEG"
        static let libraryPath = "libraryPath"
        static let indexPath = "indexPath"
        static let lightroomCatalog = "lightroomCatalogPath"
        static let addToLightroom = "addImportsToLightroom"
        static let finderShortcut = "finderShortcut"
        static let finderPlace = "finderSource"
        static let locationPaths = "locationPaths"
        static let analysePhotos = "analysePhotos"
        static let makeThumbnails = "makeThumbnails"
        static let showSubfolders = "showPhotosInSubfolders"
        static let copyLiveMovies = "copyLiveMovies"
        static let copyRawOnly = "photosRawOnly"
        /// JSON. A test run passes its own as a file, `-mirrorsFile <path>`: the command line
        /// reads values as property lists, and quietly drops a JSON array.
        static let mirrors = "mirrors"
        static let mirrorsFile = "mirrorsFile"
        static let backupSchedule = "backupSchedule"
        static let backupOnMount = "backupWhenDriveConnects"
        static let backupAfterImport = "backupAfterImport"
        static let notifyBackupProblems = "notifyBackupProblems"
    }

    /// How often the mirrors run on their own.
    enum BackupSchedule: String, CaseIterable, Identifiable {
        case hourly
        case every6Hours
        case daily
        /// Only when a drive connects, after an import, or when asked.
        case manual

        var id: Self { self }

        var interval: Duration? {
            switch self {
            case .hourly: .seconds(3600)
            case .every6Hours: .seconds(6 * 3600)
            case .daily: .seconds(24 * 3600)
            case .manual: nil
            }
        }

        var title: String {
            switch self {
            case .hourly: "Every hour"
            case .every6Hours: "Every 6 hours"
            case .daily: "Once a day"
            case .manual: "Only when asked"
            }
        }
    }

    var primaryRootPath: String { didSet { save(primaryRootPath, Key.primaryRoot) } }
    var cameraTemplate: String { didSet { save(cameraTemplate, Key.cameraTemplate) } }
    var filmTemplate: String { didSet { save(filmTemplate, Key.filmTemplate) } }
    var backupEnabled: Bool { didSet { save(backupEnabled, Key.backupEnabled) } }
    var backupRootPath: String { didSet { save(backupRootPath, Key.backupRoot) } }
    var openOnCardInsert: Bool { didSet { save(openOnCardInsert, Key.openOnCardInsert) } }
    /// Whether a RAW and its JPEG show as one tile. Only the grid changes; what's picked
    /// is kept per file either way.
    var stackPairs: Bool { didSet { save(stackPairs, Key.stackPairs) } }
    /// Folders added to Locations to explore, besides the import folder and its backup.
    /// A test run passes its own: `-locationPaths '("/tmp/a", "/tmp/b")'`.
    var locationPaths: [String] { didSet { save(locationPaths, Key.locationPaths) } }
    /// Whether a location's folder shows the photos in every folder beneath it too, the way
    /// Lightroom's "Show Photos in Subfolders" does.
    var showSubfolders: Bool { didSet { save(showSubfolders, Key.showSubfolders) } }
    /// Whether an import from iCloud Photos copies a Live Photo's movie as well as its still.
    var copyLiveMovies: Bool { didSet { save(copyLiveMovies, Key.copyLiveMovies) } }
    /// Whether an import from iCloud Photos copies only the RAW of a RAW pair — Halide's DNG
    /// without the HEIC it rendered. Unstacked, the HEIC can still be picked on its own.
    var copyRawOnly: Bool { didSet { save(copyRawOnly, Key.copyRawOnly) } }
    /// A Lightroom Classic catalog whose keywords, flags, ratings, labels and collections All
    /// Photos shows (`LightroomCatalog`). Empty: none, and All Photos goes by the files alone.
    var lightroomCatalogPath: String { didSet { save(lightroomCatalogPath, Key.lightroomCatalog) } }
    /// Whether an import's new files are put in line for Lightroom Classic's plug-in to add to
    /// its catalog (`LightroomHandoff`). Off unless switched on: the app needs no Lightroom.
    var addImportsToLightroom: Bool { didSet { save(addImportsToLightroom, Key.addToLightroom) } }
    /// The shortcut that brings up the place to find a photo from any app (`FinderShortcutModel`),
    /// kept as text: `ctrl+opt+cmd+p`, or `off`, which is nil here.
    var finderShortcut: KeyShortcut? { didSet { save(finderShortcut?.text ?? Self.noShortcut, Key.finderShortcut) } }
    /// Where the panel under the menu bar icon last looked (`FinderModel`).
    var finderPlace: FinderPlace { didSet { save(finderPlace.rawValue, Key.finderPlace) } }
    /// Whether photos are looked at in the background, on this Mac, for what's in them
    /// (`PhotoAnalysisModel`).
    var analysePhotos: Bool { didSet { save(analysePhotos, Key.analysePhotos) } }
    /// Whether that includes photos no grid has shown, whose thumbnails are then made from the
    /// originals.
    var makeThumbnails: Bool { didSet { save(makeThumbnails, Key.makeThumbnails) } }
    /// Folders kept copied into others: the archive's backup (`Mirror`).
    var mirrors: [Mirror] { didSet { saveMirrors() } }
    var backupSchedule: BackupSchedule { didSet { save(backupSchedule.rawValue, Key.backupSchedule) } }
    /// Run the mirrors when a drive they use connects.
    var backupOnMount: Bool { didSet { save(backupOnMount, Key.backupOnMount) } }
    /// Run the mirrors after an import, so what it copied gets everywhere else too.
    var backupAfterImport: Bool { didSet { save(backupAfterImport, Key.backupAfterImport) } }
    /// Say so, in a notification, when a backup fails or hasn't succeeded in two days.
    var notifyBackupProblems: Bool { didSet { save(notifyBackupProblems, Key.notifyBackupProblems) } }

    /// Where the import history lives. Nobody sets this in the app. It exists so a
    /// development run can keep its imports out of the real history.
    let libraryPath: String
    /// Where the library's index lives (`LibraryIndex`), which nobody sets in the app either.
    /// Nil keeps it in memory: a development build does unless given `-indexPath`, so a
    /// test instance never writes into the user's index, nor shows what's in it.
    let indexPath: String?

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            Key.backupEnabled: true,
            Key.openOnCardInsert: true,
            Key.stackPairs: true,
            Key.showSubfolders: true,
            Key.copyRawOnly: true,
            Key.analysePhotos: true,
            Key.makeThumbnails: true,
            Key.backupSchedule: BackupSchedule.every6Hours.rawValue,
            Key.backupOnMount: true,
            Key.backupAfterImport: true,
            Key.notifyBackupProblems: true,
        ])
        primaryRootPath = defaults.string(forKey: Key.primaryRoot) ?? ""
        cameraTemplate = defaults.string(forKey: Key.cameraTemplate) ?? ""
        filmTemplate = defaults.string(forKey: Key.filmTemplate) ?? ""
        backupEnabled = defaults.bool(forKey: Key.backupEnabled)
        backupRootPath = defaults.string(forKey: Key.backupRoot) ?? ""
        openOnCardInsert = defaults.bool(forKey: Key.openOnCardInsert)
        stackPairs = defaults.bool(forKey: Key.stackPairs)
        locationPaths = defaults.stringArray(forKey: Key.locationPaths) ?? []
        showSubfolders = defaults.bool(forKey: Key.showSubfolders)
        copyLiveMovies = defaults.bool(forKey: Key.copyLiveMovies)
        copyRawOnly = defaults.bool(forKey: Key.copyRawOnly)
        lightroomCatalogPath = defaults.string(forKey: Key.lightroomCatalog) ?? ""
        addImportsToLightroom = defaults.bool(forKey: Key.addToLightroom)
        finderShortcut = Self.readShortcut(defaults)
        finderPlace = defaults.string(forKey: Key.finderPlace).flatMap(FinderPlace.init) ?? .library
        analysePhotos = defaults.bool(forKey: Key.analysePhotos)
        makeThumbnails = defaults.bool(forKey: Key.makeThumbnails)
        mirrors = Self.readMirrors(defaults)
        backupSchedule = defaults.string(forKey: Key.backupSchedule).flatMap(BackupSchedule.init) ?? .every6Hours
        backupOnMount = defaults.bool(forKey: Key.backupOnMount)
        backupAfterImport = defaults.bool(forKey: Key.backupAfterImport)
        notifyBackupProblems = defaults.bool(forKey: Key.notifyBackupProblems)
        libraryPath = defaults.string(forKey: Key.libraryPath) ?? LibraryStore.defaultPath
        #if DEBUG
        indexPath = defaults.string(forKey: Key.indexPath)
        #else
        indexPath = defaults.string(forKey: Key.indexPath) ?? LibraryIndex.defaultPath
        #endif
    }

    /// Keeps a changed setting.
    ///
    /// A development build doesn't keep a value given on its command line
    /// (`-primaryRootPath /tmp/pl/ssd`): it's that launch's own, and saved it would be the
    /// installed app's setting too — they share these defaults.
    private func save(_ value: Any?, _ key: String) {
        #if DEBUG
        if isGivenOnCommandLine(key) { return }
        // Where a test looked isn't where the user's own panel should open.
        if key == Key.finderPlace, DebugIsolation.isTestRun { return }
        #endif
        defaults.set(value, forKey: key)
    }

    #if DEBUG
    /// Whether this launch was given `key` on its command line. A test instance changes only
    /// those settings from `photolib`: anything else would be saved where the installed app
    /// reads it.
    func isGivenOnCommandLine(_ key: String) -> Bool {
        let arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        if key == Key.mirrors { return arguments[Key.mirrors] != nil || arguments[Key.mirrorsFile] != nil }
        return arguments[key] != nil
    }
    #endif

    static let noShortcut = "off"

    /// Control-Option-Command-P until it's changed. Text that says nothing registers nothing:
    /// another shortcut than the one somebody wrote would be worse than none.
    private static func readShortcut(_ defaults: UserDefaults) -> KeyShortcut? {
        guard let text = defaults.string(forKey: Key.finderShortcut) else { return .findPhoto }
        guard text != noShortcut else { return nil }
        do {
            return try KeyShortcut(text)
        } catch {
            Log.shortcut.error("The finderShortcut setting, \(text, privacy: .public), isn't a shortcut: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private static func readMirrors(_ defaults: UserDefaults) -> [Mirror] {
        var data = defaults.string(forKey: Key.mirrors).map { Data($0.utf8) } ?? defaults.data(forKey: Key.mirrors)
        #if DEBUG
        if let path = defaults.string(forKey: Key.mirrorsFile) { data = FileManager.default.contents(atPath: path) }
        #endif
        guard let data else { return [] }
        do {
            return try JSONDecoder().decode([Mirror].self, from: data)
        } catch {
            Log.app.error("Couldn't read the mirrors setting: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    private func saveMirrors() {
        guard let data = try? JSONEncoder().encode(mirrors) else { return }
        #if DEBUG
        // A test run's mirrors stay its own. The installed app shares these defaults: saved
        // here, scratch folders would be what it backs up at the next login.
        let arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        if let path = arguments[Key.mirrorsFile] as? String {
            try? data.write(to: URL(filePath: path))
            return
        }
        if arguments[Key.mirrors] != nil { return }
        #endif
        defaults.set(String(decoding: data, as: UTF8.self), forKey: Key.mirrors)
    }

    /// The mirror to start from: the import folder into its backup. Nothing else is suggested.
    /// `~/Pictures`' year folders once were, from the sync this app replaced, and one click
    /// would have had a stranger's Pictures folder copied into their photo backup. That preset
    /// and a Lightroom catalog's are in Settings' Add Mirror, for folders the user picks.
    var suggestedMirrors: [Mirror] {
        guard !primaryRootPath.isEmpty, !backupRootPath.isEmpty else { return [] }
        return [.photoArchive(source: primaryRootPath, destination: backupRootPath)]
    }

    /// The layout for a kind of import. An empty field means the default.
    func template(for profile: ImportProfile) -> FolderTemplate {
        let pattern = switch profile {
        case .camera: cameraTemplate
        case .film: filmTemplate
        }
        return pattern.trimmingCharacters(in: .whitespaces).isEmpty ? profile.defaultTemplate : FolderTemplate(pattern)
    }

    /// The import folder, laid out for `profile`.
    func primary(for profile: ImportProfile) -> Destination? {
        guard !primaryRootPath.isEmpty else { return nil }
        return Destination(root: URL(filePath: primaryRootPath, directoryHint: .isDirectory), template: template(for: profile))
    }

    /// The backup folder, with the same layout as the import folder — so both copies sit at
    /// the same path, the way a mirroring sync lays it out.
    func backup(for profile: ImportProfile) -> Destination? {
        guard backupEnabled, !backupRootPath.isEmpty else { return nil }
        return Destination(root: URL(filePath: backupRootPath, directoryHint: .isDirectory), template: template(for: profile))
    }

    /// Where imports from iCloud Photos go: the import folder, laid out like a camera's.
    var photosPrimary: Destination? { primary(for: .camera) }
    var photosBackup: Destination? { backup(for: .camera) }

    /// For when only the drive matters, not the layout.
    var primary: Destination? { primary(for: .camera) }
    var backup: Destination? { backup(for: .camera) }

    /// Changes whenever anything that decides where files go changes.
    var destinationsKey: String {
        [primaryRootPath, cameraTemplate, filmTemplate, String(backupEnabled), backupRootPath].joined(separator: "|")
    }
}
