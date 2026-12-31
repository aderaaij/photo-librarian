import AppKit
import Observation
import PhotoLibrarianCore

/// The shortcut that brings up the place to find a photo, from any app: whether macOS gave it
/// to us, and changing it.
///
/// What a press does isn't here: `AppModel.showFinder`.
@MainActor @Observable
final class FinderShortcutModel {
    enum Status: Equatable {
        case off
        case on
        /// It's set, and pressing it does nothing: why, for the user.
        case failed(String)
    }

    /// A combination that wasn't taken over, so the one before stays.
    struct Refused: LocalizedError {
        let errorDescription: String?
    }

    private(set) var status: Status = .off
    /// Settings is waiting for a new combination. The one in use is let go of meanwhile, or
    /// pressing it would bring the finder up instead of being recorded.
    private(set) var isRecording = false

    @ObservationIgnored var onPress: @MainActor () -> Void = {}
    @ObservationIgnored private let settings: ImportSettings
    @ObservationIgnored private lazy var hotKey = HotKey { [weak self] in self?.pressed() }
    @ObservationIgnored private var retries: Task<Void, Never>?
    /// Another app had it when it was last asked for.
    @ObservationIgnored private var isTaken = false

    init(settings: ImportSettings) {
        self.settings = settings
    }

    var shortcut: KeyShortcut? { settings.finderShortcut }

    /// The installed app owns the real shortcut, and only one app can hold it. A development
    /// build has one only when its launch gave it one, and changes only that.
    var canChange: Bool {
        #if DEBUG
        settings.isGivenOnCommandLine(ImportSettings.Key.finderShortcut)
        #else
        true
        #endif
    }

    /// Once the app has launched.
    func start() {
        apply()
        // A copy of the app that's quitting as this one starts may still hold it for a moment.
        retries = Task { [weak self] in
            for _ in 0..<15 {
                guard let self, self.isTaken else { return }
                try? await Task.sleep(for: .seconds(2))
                self.tryAgain()
            }
        }
        #if DEBUG
        DebugFinder.pressIfRequested { [weak self] in self?.pressed() }
        #endif
    }

    /// Whatever had it may be gone: asked when Settings opens.
    func tryAgain() {
        guard case .failed = status, !isRecording else { return }
        apply()
    }

    /// Changes it, or switches it off with nil. Throws a `Refused` that says why not, and
    /// leaves the one before in use.
    func change(to new: KeyShortcut?) throws {
        guard canChange else {
            throw Refused(errorDescription: "A development build has a shortcut only when it's launched with -finderShortcut.")
        }
        if let new {
            if let use = Self.everyAppsUse(of: new) {
                throw Refused(errorDescription: "\(new.display) is \(use) in every app, and would stop working there.")
            }
            do throws(HotKey.Failure) {
                try register(new)
            } catch {
                apply()
                throw Refused(errorDescription: Self.explain(error, new))
            }
            settings.finderShortcut = new
            update(.on)
        } else {
            settings.finderShortcut = nil
            apply()
        }
        isTaken = false
    }

    func beginRecording() {
        guard canChange, !isRecording else { return }
        isRecording = true
        hotKey.unregister()
    }

    func endRecording() {
        guard isRecording else { return }
        isRecording = false
        apply()
    }

    // MARK: Registering

    /// Registers what's set, unless it is already.
    private func apply() {
        isTaken = false
        guard let shortcut else {
            hotKey.unregister()
            update(.off)
            return
        }
        guard canChange else {
            hotKey.unregister()
            update(.failed("A development build has no shortcut unless it's launched with one: the installed app has the real one."))
            return
        }
        do throws(HotKey.Failure) {
            try register(shortcut)
            update(.on)
        } catch {
            isTaken = error == .taken
            update(.failed(Self.explain(error, shortcut)))
        }
    }

    private func register(_ shortcut: KeyShortcut) throws(HotKey.Failure) {
        #if DEBUG
        // Never the installed app's, whatever a test was launched with.
        guard shortcut != .findPhoto else {
            Log.shortcut.error("Not registering \(shortcut.text, privacy: .public): that's the installed app's")
            throw .taken
        }
        #endif
        do throws(HotKey.Failure) {
            try hotKey.register(shortcut)
            Log.shortcut.notice("Registered \(shortcut.text, privacy: .public)")
        } catch {
            Log.shortcut.error("Couldn't register \(shortcut.text, privacy: .public): \(String(describing: error), privacy: .public)")
            throw error
        }
    }

    private func update(_ new: Status) {
        if status != new { status = new }
    }

    private func pressed() {
        Log.shortcut.notice("Pressed")
        onPress()
    }

    private static func explain(_ failure: HotKey.Failure, _ shortcut: KeyShortcut) -> String {
        switch failure {
        case .taken: "Another app uses \(shortcut.display)."
        case .system: "macOS uses \(shortcut.display) itself: System Settings › Keyboard › Keyboard Shortcuts."
        case .status(let status): "macOS wouldn't register \(shortcut.display) (error \(status))."
        }
    }

    /// What nearly every app has ⌘ and one key for, by the character it types. Taken here, ⌘C
    /// would copy nothing in any app. The app's own menus can't be asked: SwiftUI fills them in
    /// only once the app has been in front.
    private static func everyAppsUse(of shortcut: KeyShortcut) -> String? {
        guard shortcut.modifiers == .command else { return nil }
        let uses = [
            "a": "Select All", "c": "Copy", "f": "Find", "h": "Hide", "m": "Minimise", "n": "New", "o": "Open", "p": "Print",
            "q": "Quit", "s": "Save", "t": "New Tab", "v": "Paste", "w": "Close", "x": "Cut", "z": "Undo", ",": "Settings",
        ]
        return uses[shortcut.keyName.lowercased()]
    }
}
