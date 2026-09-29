import AppKit

/// Launching and reopening: whether the window shows, and with it the Dock icon.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // The open-application event is only current while launching finishes.
        var atLogin = LoginItem.isLoginLaunch(NSAppleEventManager.shared().currentAppleEvent)
        #if DEBUG
        atLogin = atLogin || DebugIsolation.launchedAtLogin
        #endif
        if atLogin {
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
}
