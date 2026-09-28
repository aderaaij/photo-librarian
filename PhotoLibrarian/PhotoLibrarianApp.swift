import SwiftUI

@main
struct PhotoLibrarianApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        Window("Photo Librarian", id: "main") {
            RootView()
                .environment(model)
                .frame(minWidth: 860, minHeight: 560)
        }
        .defaultSize(width: 1280, height: 820)
        .commands {
            CommandGroup(after: .toolbar) {
                Toggle("Stack RAW + JPEG Pairs", isOn: Binding(
                    get: { model.settings.stackPairs },
                    set: { model.settings.stackPairs = $0 }
                ))
                .keyboardShortcut("s", modifiers: [.command, .option])
            }
        }

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}
