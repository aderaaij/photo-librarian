import AppKit
import Observation
import PhotoLibrarianCore

/// Which windows are open, and with them whether Photo Librarian is in the Dock.
///
/// The app lives in the menu bar and keeps watching for cards with no window open. With
/// no window it has no Dock icon and no place in ⌘-Tab; opening one brings both back.
/// SwiftUI only opens windows from a view, so the requests here are carried out by
/// `WindowOpener`, the one view that's always there. The panel under the menu bar icon isn't a
/// window here: it comes and goes without the app being in front, or in the Dock.
@MainActor @Observable
final class WindowPresenter {
    static let mainID = "main"

    /// Set to open the window. `WindowOpener` opens it and clears this.
    var wantsMain = false
    var wantsSettings = false

    @ObservationIgnored private var isMainOpen = false
    @ObservationIgnored private var isSettingsOpen = false
    /// Sparkle is showing an update: its window isn't one of SwiftUI's, and needs the Dock
    /// icon as much as they do.
    @ObservationIgnored private var isUpdateOpen = false

    /// Opens the main window, or brings it forward.
    func showMain() {
        enterDock()
        wantsMain = true
    }

    /// Opens the main window and gives it the keyboard: the user has turned to the app, by
    /// opening a photo from the panel.
    func showMainWithKeyboard() {
        showMain()
        Task {
            for _ in 0..<40 {
                try? await Task.sleep(for: .milliseconds(25))
                guard !wantsMain, let window = NSApp.windows.first(where: { $0.identifier?.rawValue == Self.mainID }) else { continue }
                if window.isMiniaturized { window.deminiaturize(nil) }
                guard window.isVisible else { continue }
                NSApp.activate()
                window.makeKeyAndOrderFront(nil)
                try? await Task.sleep(for: .milliseconds(300))
                Log.app.notice("The window's up; the app is active: \(NSApp.isActive), the window has the keyboard: \(window.isKeyWindow)")
                return
            }
        }
    }

    func showSettings() {
        enterDock()
        wantsSettings = true
    }

    func mainOpened() { isMainOpen = true; updateDock() }
    func mainClosed() { isMainOpen = false; updateDock() }
    func settingsOpened() { isSettingsOpen = true; updateDock() }
    func settingsClosed() { isSettingsOpen = false; updateDock() }
    func updateOpened() { isUpdateOpen = true; updateDock() }
    func updateClosed() { isUpdateOpen = false; updateDock() }

    /// Puts a window that's opening in front of other apps' windows.
    ///
    /// macOS only lets an app take the keyboard when the user turns to it, and a card
    /// being inserted doesn't count. So the window goes on top without it; one click and
    /// it has that too.
    func bringForward(_ isWindow: @escaping @MainActor (NSWindow) -> Bool) {
        Task {
            for _ in 0..<40 {
                if let window = NSApp.windows.first(where: { $0.isVisible && isWindow($0) }) {
                    window.orderFrontRegardless()
                    return
                }
                try? await Task.sleep(for: .milliseconds(25))
            }
        }
    }

    private func enterDock() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }

    private func updateDock() {
        let policy: NSApplication.ActivationPolicy = isMainOpen || isSettingsOpen || isUpdateOpen ? .regular : .accessory
        if NSApp.activationPolicy() != policy { NSApp.setActivationPolicy(policy) }
    }
}
