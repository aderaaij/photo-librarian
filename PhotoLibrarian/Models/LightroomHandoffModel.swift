import AppKit
import Foundation
import Observation
import PhotoLibrarianCore

/// Handing imports to Lightroom Classic (`LightroomHandoff`), and its plug-in's state.
///
/// The plug-in asks through `photolib lightroom pending` every few seconds while Lightroom is
/// open, so answering is cheap: with nothing in line it's one count.
@MainActor @Observable
final class LightroomHandoffModel {
    @ObservationIgnored private let settings: ImportSettings
    @ObservationIgnored private let store: LibraryStore?

    private(set) var counts = LightroomCounts()
    /// The newest of what Lightroom wouldn't take, for Settings to name.
    private(set) var newestRefused: [ImportedFile] = []
    private(set) var plugIn = LightroomHandoffModel.readPlugIn()
    private(set) var isLightroomRunning = false
    /// Lightroom's own "Treat JPEG files next to raw files as separate photos"; nil when it
    /// can't be read.
    private(set) var jpegsAreSeparatePhotos: Bool?
    /// Why the last install from Settings didn't happen.
    private(set) var installError: String?
    /// When the plug-in last asked, since launch, and for which catalog. Not observed: it
    /// changes every few seconds, and only `lightroom status` reads it.
    @ObservationIgnored private(set) var lastAsked: Date?
    @ObservationIgnored private(set) var catalog: String?

    /// How the plug-in stands with Lightroom, for Settings to say: an install shows nothing
    /// in Lightroom, which has to be quit and reopened, and lists a new plug-in switched off.
    /// Set only when it changes, so nothing redraws every time the plug-in asks.
    private(set) var connection = LightroomConnection.notInstalled
    /// Whether Lightroom's plug-in has ever asked this app, so whether it has been switched on
    /// there: Lightroom lists a new plug-in switched off. Kept between launches.
    private(set) var plugInHasAsked = LightroomHandoffModel.readHasAsked()
    /// The catalog the plug-in last asked for: `catalog`, for Settings.
    private(set) var connectedCatalog: String?
    @ObservationIgnored private let listeningSince = Date.now
    /// When the plug-in last asked or reported, and which install it said it was.
    @ObservationIgnored private var lastHeard: Date?
    @ObservationIgnored private var heardWith: String?
    /// Where this instance put the plug-in when it was given a folder (`install(to:)`): the
    /// copy a test instance's plug-in asks with.
    @ObservationIgnored private var installedIn: URL?

    init(settings: ImportSettings, store: LibraryStore?) {
        self.settings = settings
        self.store = store
    }

    var isEnabled: Bool { settings.addImportsToLightroom }

    func refresh() {
        Task { await refreshNow() }
    }

    /// What the connection comes to, in words; nil without a plug-in.
    var connectionNote: String? {
connection.note(hasAsked: plugInHasAsked, catalog: connectedCatalog, ownFolder: installedIn != nil)
    }

    /// Works out how the plug-in stands. Cheap enough for Settings to ask every couple of
    /// seconds while it's open: nothing is read from a drive.
    func refreshConnection() {
        let lightroom = NSRunningApplication.runningApplications(withBundleIdentifier: Mirror.lightroomBundleID)
        let state = LightroomConnection.state(.init(
            installed: plugIn.installed != nil, stamp: plugIn.stamp,
            lightroomRunning: !lightroom.isEmpty, lightroomLaunchedAt: lightroom.compactMap(\.launchDate).min(),
            listeningSince: listeningSince, lastHeard: lastHeard, heardWith: heardWith
        ))
        if state != connection { connection = state }
        if isLightroomRunning == lightroom.isEmpty { isLightroomRunning = !lightroom.isEmpty }
        if connectedCatalog != catalog { connectedCatalog = catalog }
    }

    func refreshNow() async {
        plugIn = Self.readPlugIn(in: installedIn ?? LightroomPlugIn.modulesFolder)
        refreshConnection()
        jpegsAreSeparatePhotos = Self.readJPEGSetting()
        guard let store else { return }
        do {
            counts = try await Self.perform { try store.lightroomCounts() }
            newestRefused = counts.refused == 0 ? [] : try await Self.perform { try store.refusedByLightroom(limit: 3) }
        } catch {
            Log.store.error("Couldn't count what waits for Lightroom: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: What the plug-in asks and says

    /// What Lightroom is to be given now: nothing while the setting is off.
    func offer(limit: Int, catalog: String?, plugIn stamp: String? = nil) async throws -> LightroomPendingResult {
        lastAsked = .now
        lastHeard = .now
        heardWith = stamp
        if let catalog, !catalog.isEmpty { self.catalog = catalog }
        if !plugInHasAsked {
            plugInHasAsked = true
            Self.keepHasAsked()
        }
        refreshConnection()
        guard isEnabled, let store else {
            return LightroomPendingResult(enabled: isEnabled, waiting: 0, held: 0, files: [])
        }
        let offer = try await LightroomHandoff.offer(from: store, limit: limit)
        if offer.waiting != counts.waiting { counts.waiting = offer.waiting }
        return LightroomPendingResult(
            enabled: true, waiting: offer.waiting, held: offer.held, files: offer.files.map(LightroomFileInfo.init)
        )
    }

    func added(_ ids: [Int64]) async throws -> Int {
        lastHeard = .now
        guard let store else { return 0 }
        let count = try await Self.perform { try store.markInLightroom(ids) }
        if count > 0 { Log.store.notice("Lightroom has \(count) more files") }
        await refreshNow()
        return count
    }

    func refused(_ ids: [Int64], reason: String) async throws -> Int {
        lastHeard = .now
        guard let store else { return 0 }
        let count = try await Self.perform { try store.markRefusedByLightroom(ids, reason: reason) }
        if count > 0 { Log.store.notice("Lightroom wouldn't take \(count) files: \(reason, privacy: .public)") }
        await refreshNow()
        return count
    }

    func retry() async throws -> Int {
        guard let store else { return 0 }
        let count = try await Self.perform { try store.offerLightroomAgain() }
        await refreshNow()
        return count
    }

    func queue(session id: String) async throws -> Int {
        guard let store else { return 0 }
        let count = try await Self.perform { try store.queueForLightroom(session: id) }
        await refreshNow()
        return count
    }

    func refusedFiles(limit: Int) async throws -> [ImportedFile] {
        guard let store else { return [] }
        return try await Self.perform { try store.refusedByLightroom(limit: limit) }
    }

    /// Off the main actor: the history can be large, and its drive slow.
    @concurrent
    private nonisolated static func perform<Value: Sendable>(_ work: @Sendable () throws -> Value) async throws -> Value {
        try work()
    }

    // MARK: The plug-in

    /// The plug-in the app carries.
    static var bundled: URL? {
        Bundle.main.url(forResource: "PhotoLibrarian", withExtension: "lrplugin")
    }

    private static func readPlugIn(in modules: URL = LightroomPlugIn.modulesFolder) -> LightroomPlugInInfo {
        let installed = modules.appending(path: LightroomPlugIn.folderName, directoryHint: .isDirectory)
        var path = installed.path(percentEncoded: false)
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return LightroomPlugInInfo(
            path: path,
            installed: LightroomPlugIn.isOurs(installed) ? LightroomPlugIn.version(of: installed) : nil,
            bundled: bundled.flatMap(LightroomPlugIn.version),
            stamp: LightroomPlugIn.isOurs(installed) ? LightroomPlugIn.stamp(of: installed) : nil
        )
    }

    /// That Lightroom's plug-in has asked, once: the installed app's to keep. A development
    /// build's plug-in is another copy, added by hand, and says nothing about the installed one.
    private static let hasAskedKey = "lightroomPlugInHasAsked"

    private static func readHasAsked() -> Bool {
        #if DEBUG
        false
        #else
        UserDefaults.standard.bool(forKey: hasAskedKey)
        #endif
    }

    private static func keepHasAsked() {
        #if !DEBUG
        UserDefaults.standard.set(true, forKey: hasAskedKey)
        #endif
    }

    private static func readJPEGSetting() -> Bool? {
        UserDefaults(suiteName: Mirror.lightroomBundleID)?.object(forKey: "AgImport_treatJPEGSidecarsAsSeparatePhotos") as? Bool
    }

    /// Puts the plug-in where Lightroom loads plug-ins from, or in `folder`. Only on the
    /// user's action: Settings' button, or `photolib lightroom install`.
    ///
    /// A development build installs only into a folder it's given, never the one Lightroom
    /// loads from: its plug-in asks the test instance it was installed by.
    @discardableResult
    func install(to folder: URL? = nil) throws -> LightroomPlugInInfo {
        guard let source = Self.bundled else {
            throw LightroomPlugIn.InstallError.noPlugIn("\(Bundle.main.bundlePath)/Contents/Resources/\(LightroomPlugIn.folderName)")
        }
        let photolib = Bundle.main.bundleURL
            .appending(path: "Contents/Helpers/photolib", directoryHint: .notDirectory)
            .path(percentEncoded: false)
        let standard = LightroomPlugIn.modulesFolder
        #if DEBUG
        guard let folder, folder.standardizedFileURL != standard.standardizedFileURL else {
            throw CommandError(.refused, """
                A development build doesn't install its plug-in where Lightroom loads plug-ins from: \
                `photolib lightroom install --to <folder>` puts it in a folder to add in Lightroom's Plug-in Manager.
                """)
        }
        let socket = CommandServer.socketPath
        #else
        let socket: String? = nil
        #endif
        let modules = folder ?? standard
        var isFolder: ObjCBool = false
        if folder == nil {
            // Lightroom's own settings folder: there once Lightroom has been opened.
            let lightroom = modules.deletingLastPathComponent().path(percentEncoded: false)
            guard FileManager.default.fileExists(atPath: lightroom, isDirectory: &isFolder), isFolder.boolValue else {
                throw LightroomPlugIn.InstallError.noLightroom(lightroom)
            }
        } else {
            let path = modules.path(percentEncoded: false)
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue else {
                throw CommandError(.unavailable, "\(path) isn't a folder that's there.")
            }
        }
        try LightroomPlugIn.install(source, into: modules, photolib: photolib, socket: socket)
        Log.app.notice("Installed the Lightroom plug-in in \(modules.path(percentEncoded: false), privacy: .public)")
        installedIn = folder
        plugIn = Self.readPlugIn(in: modules)
        // What's left to do in Lightroom, which says nothing about an install itself.
        refreshConnection()
        var made = plugIn
        made.note = connectionNote
        return made
    }

    /// Settings' "Offer Again": what Lightroom wouldn't take goes back in line.
    func offerAgain() {
        Task {
            do {
                _ = try await retry()
            } catch {
                Log.store.error("Couldn't offer Lightroom its refused files again: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Settings' button.
    func installFromSettings() {
        do {
            try install()
            installError = nil
        } catch {
            installError = error.localizedDescription
        }
    }
}
