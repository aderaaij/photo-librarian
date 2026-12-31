import AppKit
import Observation
import PhotoLibrarianCore
import Sparkle

/// Updates, for a copy made to be given out.
///
/// Only a build `Tools/release.sh` made names a feed (`SUFeedURL`), so only such a copy
/// looks for updates, and it's the only thing the app itself ever asks the network. A
/// development build never does. Neither does a Release build installed from a checkout: it's
/// replaced from there, and its build number would have every release look newer.
///
/// Sparkle does the work: it reads the feed once a day unless that's switched off in Settings,
/// checks an update's signature against `SUPublicEDKey` and Apple's, and shows its own
/// windows.
@MainActor @Observable
final class Updates: NSObject {
    /// False in a build that names no feed. Nothing about updates is shown then.
    let isAvailable: Bool
    /// Whether a check can start now: not while one's going on.
    private(set) var canCheck = false
    /// Whether the feed is read on its own, once a day. Sparkle keeps it.
    var checksAutomatically = false {
        didSet {
            guard let updater = controller?.updater, updater.automaticallyChecksForUpdates != checksAutomatically else { return }
            updater.automaticallyChecksForUpdates = checksAutomatically
        }
    }
    /// A version found while the app was only in the menu bar, where Sparkle's window would
    /// have opened behind everything: the menu offers it instead.
    private(set) var waitingVersion: String?

    /// The Dock icon, while Sparkle shows an update.
    @ObservationIgnored weak var windows: WindowPresenter?
    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []

    /// The feed this build names, if it names one.
    static var feed: String? {
        #if DEBUG
        nil
        #else
        (Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String).flatMap { $0.isEmpty ? nil : $0 }
        #endif
    }

    override init() {
        #if DEBUG
        // To look at the menus and Settings: shown, with nothing behind them.
        isAvailable = UserDefaults.standard.bool(forKey: "debugShowUpdates")
        waitingVersion = isAvailable ? UserDefaults.standard.string(forKey: "debugWaitingUpdate") : nil
        #else
        isAvailable = Self.feed != nil
        #endif
        super.init()
    }

    /// Starts looking, once the app has launched.
    func start() {
        guard Self.feed != nil, controller == nil else { return }
        let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: self)
        self.controller = controller
        let updater = controller.updater
        canCheck = updater.canCheckForUpdates
        checksAutomatically = updater.automaticallyChecksForUpdates
        observations = [
            updater.observe(\.canCheckForUpdates, options: [.new]) { [weak self] _, change in
                guard let value = change.newValue else { return }
                Task { @MainActor in self?.canCheck = value }
            },
            updater.observe(\.automaticallyChecksForUpdates, options: [.new]) { [weak self] _, change in
                guard let value = change.newValue else { return }
                Task { @MainActor in
                    guard let self, self.checksAutomatically != value else { return }
                    self.checksAutomatically = value
                }
            },
        ]
        Log.app.notice("Looking for updates at \(Self.feed ?? "", privacy: .public)")
    }

    /// Looks now, and shows what it finds: asked for from a menu or Settings.
    func check() {
        guard let controller else { return }
        // From the menu bar alone the app isn't in front, and Sparkle's window would open
        // behind whatever is.
        NSApp.activate()
        controller.checkForUpdates(nil)
    }

    /// What the app calls itself: `0.1.0 (212)`.
    static var version: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }
}

// Sparkle calls these on the main thread, which its headers don't say.
extension Updates: @preconcurrency SPUStandardUserDriverDelegate {
    /// The app is often only in the menu bar, with no Dock icon: Sparkle is told the app
    /// knows how to say an update is there.
    var supportsGentleScheduledUpdateReminders: Bool { true }

    /// With a window open Sparkle shows what a daily check found, as in any app. From the menu
    /// bar alone its window would open behind everything, and nobody asked: the menu offers
    /// the update, and Sparkle shows it when that's chosen.
    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool {
        immediateFocus || NSApp.activationPolicy() == .regular
    }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        if handleShowingUpdate {
            waitingVersion = nil
            windows?.updateOpened()
        } else {
            waitingVersion = update.displayVersionString
        }
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        waitingVersion = nil
    }

    func standardUserDriverWillFinishUpdateSession() {
        waitingVersion = nil
        windows?.updateClosed()
    }
}
