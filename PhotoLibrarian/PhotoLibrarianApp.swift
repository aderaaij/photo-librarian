import SwiftUI

@main
struct PhotoLibrarianApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    /// Locations' pictures: cropped squares in a grid, or whole in rows.
    @AppStorage("squareThumbnails") private var squareThumbnails = false

    private var model: AppModel { delegate.model }

    var body: some Scene {
        Window("Photo Librarian", id: WindowPresenter.mainID) {
            RootView()
                .environment(model)
                .frame(minWidth: 860, minHeight: 560)
        }
        .defaultSize(width: 1280, height: 820)
        // Opened by AppDelegate when someone opens the app, but not when the Mac starts it
        // at login — and never brought back on its own from a previous session.
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .commands {
            CommandGroup(after: .appInfo) {
                if model.updates.isAvailable {
                    Button("Check for Updates…") { model.updates.check() }
                        .disabled(!model.updates.canCheck)
                }
            }
            CommandGroup(after: .toolbar) {
                Toggle("Stack Pairs", isOn: Binding(
                    get: { model.settings.stackPairs },
                    set: { model.settings.stackPairs = $0 }
                ))
                .keyboardShortcut("s", modifiers: [.command, .option])
                Toggle("Show Photos in Subfolders", isOn: Binding(
                    get: { model.settings.showSubfolders },
                    set: { model.settings.showSubfolders = $0 }
                ))
                Toggle("Square Thumbnails", isOn: $squareThumbnails)
            }
        }

        Settings {
            SettingsView()
                .environment(model)
        }

        MenuBarExtra {
            MenuBarMenu()
                .environment(model)
        } label: {
            MenuBarIcon()
                .environment(model)
        }
    }
}
