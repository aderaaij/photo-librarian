import AppKit

/// Launching and reopening: whether the window shows, and with it the Dock icon.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    /// Answers `photolib`.
    private var commands: CommandServer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        commands = CommandServer(app: model)
        commands?.start()
        model.updates.windows = model.windows
        model.updates.start()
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
