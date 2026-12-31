import AppKit

/// Launching and reopening: whether the window shows, and with it the Dock icon.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    /// Answers `photolib`.
    private var commands: CommandServer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // First: it opens the windows, and the panel that `photolib` can ask for.
        model.menuBar = MenuBarItem(app: model)
        #if DEBUG
        DebugFinder.menuBar = model.menuBar
        DebugFinder.runIfRequested(model)
        #endif
        commands = CommandServer(app: model)
        commands?.start()
        model.updates.windows = model.windows
        model.updates.start()
        model.finderShortcut.start()
        // The open-application event is only current while launching finishes.
        var atLogin = LoginItem.isLoginLaunch(NSAppleEventManager.shared().currentAppleEvent)
        #if DEBUG
        atLogin = atLogin || DebugIsolation.launchedAtLogin
        #endif
        // `photolib` starts the app when it isn't running; that's not someone opening it.
        if atLogin || CommandServer.launchedByCommandLine {
            // Started with the Mac: watch from the menu bar, with no window and no Dock icon.
            NSApp.setActivationPolicy(.accessory)
        } else {
            model.windows.showMain()
        }
    }

    /// Opening the app while it runs — from the Finder, Spotlight or the Dock — shows the
    /// window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        model.windows.showMain()
        return false
    }

    /// Closing the window leaves Photo Librarian watching from the menu bar.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        commands?.stop()
    }
}

/// Edit › Copy, ⌘C: a copy of the photo that's picked in the window's grid, or shown in the viewer.
///
/// AppKit asks the app's delegate last, when nothing that has the keys copies anything itself. So
/// ⌘C in the search field is still the field's, and it doesn't depend on the grid having the keys.
extension AppDelegate: NSMenuItemValidation {
    @objc func copy(_ sender: Any?) {
        model.copyPicked()
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard menuItem.action == #selector(copy(_:)) else { return true }
        return isMainWindowInFront && model.pickedFrom != nil
    }

    /// Not from Settings, a sheet or a panel of the app's.
    private var isMainWindowInFront: Bool {
        #if DEBUG
        // A test instance isn't the active app, and has no window with the keys.
        if DebugIsolation.isTestRun, NSApp.keyWindow == nil { return true }
        #endif
        return NSApp.keyWindow?.identifier?.rawValue == WindowPresenter.mainID
    }
}
