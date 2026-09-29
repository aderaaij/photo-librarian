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
        static let locationPaths = "locationPaths"
        static let showSubfolders = "showPhotosInSubfolders"
    }

    var primaryRootPath: String { didSet { defaults.set(primaryRootPath, forKey: Key.primaryRoot) } }
    var cameraTemplate: String { didSet { defaults.set(cameraTemplate, forKey: Key.cameraTemplate) } }
    var filmTemplate: String { didSet { defaults.set(filmTemplate, forKey: Key.filmTemplate) } }
    var backupEnabled: Bool { didSet { defaults.set(backupEnabled, forKey: Key.backupEnabled) } }
    var backupRootPath: String { didSet { defaults.set(backupRootPath, forKey: Key.backupRoot) } }
    var openOnCardInsert: Bool { didSet { defaults.set(openOnCardInsert, forKey: Key.openOnCardInsert) } }
    /// Whether a RAW and its JPEG show as one tile. Only the grid changes; what's picked
    /// is kept per file either way.
    var stackPairs: Bool { didSet { defaults.set(stackPairs, forKey: Key.stackPairs) } }
    /// Folders added to Locations to explore, besides the import folder and its backup.
    /// A test run passes its own: `-locationPaths '("/tmp/a", "/tmp/b")'`.
    var locationPaths: [String] { didSet { defaults.set(locationPaths, forKey: Key.locationPaths) } }
    /// Whether a location's folder shows the photos in every folder beneath it too, the way
    /// Lightroom's "Show Photos in Subfolders" does.
    var showSubfolders: Bool { didSet { defaults.set(showSubfolders, forKey: Key.showSubfolders) } }

    /// Where the import history lives. Nobody sets this in the app. It exists so a
    /// development run can keep its imports out of the real history.
    let libraryPath: String

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            Key.backupEnabled: true,
            Key.openOnCardInsert: true,
            Key.stackPairs: true,
            Key.showSubfolders: true,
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
        libraryPath = defaults.string(forKey: Key.libraryPath) ?? LibraryStore.defaultPath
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

    /// For when only the drive matters, not the layout.
    var primary: Destination? { primary(for: .camera) }
    var backup: Destination? { backup(for: .camera) }

    /// Changes whenever anything that decides where files go changes.
    var destinationsKey: String {
        [primaryRootPath, cameraTemplate, filmTemplate, String(backupEnabled), backupRootPath].joined(separator: "|")
    }
}
