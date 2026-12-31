import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 340)
        } detail: {
            detail
                .overlay(alignment: .bottom) {
                    // Over the panel's own it would be said twice.
                    if !app.finder.isShown { HandoutNotices(handout: app.handout) }
                }
        }
        // A photo that couldn't be dragged or copied out, and why. The panel says so itself.
        .alert(
            app.handout.problem?.title ?? "",
            isPresented: Binding(get: { app.handout.problem != nil && !app.finder.isShown }, set: { if !$0 { app.handout.problem = nil } }),
            presenting: app.handout.problem
        ) { _ in
            Button("OK") {}
        } message: { problem in
            Text(problem.message)
        }
        .onAppear { app.windows.mainOpened() }
        .onDisappear { app.windows.mainClosed() }
    }

    @ViewBuilder private var detail: some View {
        switch app.selection {
        case .source(let id):
            if let model = app.model(for: id) {
                ImportView(model: model)
                    .id(model.id)
            } else {
                WelcomeView()
            }
        case .location(let id, _):
            if let model = app.locationModel(for: id) {
                LocationView(model: model)
                    .id(model.id)
            } else {
                WelcomeView()
            }
        case .library:
            LibraryView(model: app.library)
        case .photos:
            PhotosLibraryView(model: app.photos)
        case .backup:
            BackupView(model: app.backup)
        case .history:
            HistoryView()
        case nil:
            WelcomeView()
        }
    }
}

/// What the window shows with no card selected.
struct WelcomeView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        if app.settings.primary == nil {
            SetupView()
        } else {
            ContentUnavailableView {
                Label("Insert a Camera Card", systemImage: "sdcard")
            } description: {
                Text("What's on it shows up here as soon as it's mounted. You can also import from any folder.")
            }
        }
    }
}

/// First run: nothing can be imported until there's somewhere to put it.
struct SetupView: View {
    var body: some View {
        ContentUnavailableView {
            Label("Choose Where Photos Go", systemImage: "externaldrive.badge.plus")
        } description: {
            Text("Pick the folder imports are filed into, and where their backup copy goes.")
        } actions: {
            SettingsLink {
                Text("Open Settings…")
            }
            .buttonStyle(.borderedProminent)
        }
    }
}
