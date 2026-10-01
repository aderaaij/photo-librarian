#if DEBUG
import AppKit
import PhotoLibrarianCore

/// Development runs must never touch a real card.
///
/// A test instance is one launched with `-debugOpenFolder <dir>` (it sees no cards at all),
/// `-debugOnlyCard <volume name>` (it sees only that fake card) or `-debugInsertCard <dir>`
/// (it sees only that simulated card). `-debugAutoImport` does nothing outside a test
/// instance. This exists because a test run with auto-import once copied a real card that
/// was inserted mid-test. It only read the card, and only into scratch, but a test has no
/// business reading someone's card at all.
@MainActor
enum DebugIsolation {
    private static var defaults: UserDefaults { .standard }

    static var isTestRun: Bool {
        ["debugOpenFolder", "debugOnlyCard", "debugInsertCard"].contains { defaults.string(forKey: $0) != nil }
    }

    static func allows(_ card: MountedCard) -> Bool {
        guard isTestRun else { return true }
        return card.name == defaults.string(forKey: "debugOnlyCard") || card == insertedCard
    }

    static var autoImport: Bool { isTestRun && defaults.bool(forKey: "debugAutoImport") }

    /// `-debugLaunchedAtLogin YES` starts the way a login launch does: menu bar only.
    static var launchedAtLogin: Bool { defaults.bool(forKey: "debugLaunchedAtLogin") }

    /// With `-debugInsertCard <folder with a DCIM folder>`, the folder turns up as a card
    /// inserted `-debugInsertCardAfter` seconds (3 by default) after launch. It tests what
    /// inserting a card does without mounting anything: a mounted fake card would turn up
    /// in the user's own instance too, which is always running.
    private(set) static var insertedCard: MountedCard?

    static func scheduleCardInsert(_ inserted: @escaping @MainActor () -> Void) {
        guard let path = defaults.string(forKey: "debugInsertCard") else { return }
        let delay = defaults.double(forKey: "debugInsertCardAfter")
        Task {
            try? await Task.sleep(for: .seconds(delay > 0 ? delay : 3))
            let url = URL(filePath: path, directoryHint: .isDirectory)
            insertedCard = MountedCard(url: url, name: url.lastPathComponent)
            inserted()
        }
    }
}

/// Importing from iCloud Photos without a person clicking, in a test instance only (see
/// `DebugIsolation`). Reading the Photos library is harmless, and a test instance writes to
/// the scratch folders it was given:
///
/// - `-debugImportSelection YES`, with `-debugSelectNewest <n>`, imports the selection once
///   the library's read.
/// - `-debugRemoveSelection YES` then checks the selection for removal from iCloud — after
///   the import, if there is one — and confirms it as a dry run; `-debugRemoveSelection all`
///   ticks "also remove" for what has parts left out. `-debugRemoveSelection review` only
///   opens the sheet, and so does anything with `-debugAllowPhotoEdits YES`: a real removal
///   always waits for a person.
@MainActor
enum DebugPhotosImport {
    static func runIfRequested(_ model: PhotosLibraryModel) {
        guard DebugIsolation.isTestRun else { return }
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: "debugImportSelection") {
            Log.photos.debug("debug: importing \(model.importablePicks.count) of \(model.picks.count) picks")
            model.importSelection()
        }
        guard defaults.string(forKey: "debugRemoveSelection") != nil else { return }
        Task {
            while model.importer.isBusy { try? await Task.sleep(for: .milliseconds(300)) }
            model.removeSelectionFromPhotos()
        }
    }
}

@MainActor
enum DebugPhotosRemoval {
    static func confirmIfRequested(_ removal: PhotosRemovalModel) {
        let defaults = UserDefaults.standard
        guard DebugIsolation.isTestRun, defaults.string(forKey: "debugRemoveSelection") != nil, let review = removal.review else { return }
        let reasons = review.skipped.map { "\($0.id): \(String(describing: $0.verdict))" }.joined(separator: "; ")
        Log.photos.notice("""
            debug: removal review: \(review.safe.count) safe, \(review.leftOut.count) with \
            \(review.leftOutParts, privacy: .public) left out, \(review.edited.count) edited, \
            skipped \(review.skipped.count): \(reasons, privacy: .public)
            """)
        guard defaults.string(forKey: "debugRemoveSelection") != "review",
              !defaults.bool(forKey: "debugAllowPhotoEdits")
        else { return }
        removal.confirm(includingLeftOut: defaults.string(forKey: "debugRemoveSelection") == "all")
    }
}

/// Mirrors in a development build. The user's own instance is always running, and backs up
/// the real archive; a development build mustn't do the same alongside it.
///
/// - A development build copies only for mirrors given on the command line
///   (`-mirrorsFile <json>`), and only then runs them on its own: on the schedule, when a drive
///   connects, after an import. Without them, a run only compares, and logs a dry run.
/// - `-debugRunMirrors YES` runs every enabled mirror about 3 seconds after launch, and
///   `-debugCheckMirrors YES` compares them, copying nothing. Both only in a test instance
///   (see `DebugIsolation`). `/usr/bin/log stream` with the `backup` category shows each
///   compare's counts and each run's outcome.
@MainActor
enum DebugMirrors {
    static var fromArguments: Bool {
        let arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        return arguments[ImportSettings.Key.mirrors] != nil || arguments[ImportSettings.Key.mirrorsFile] != nil
    }

    static func runIfRequested(_ backup: BackupModel) {
        let defaults = UserDefaults.standard
        let run = defaults.bool(forKey: "debugRunMirrors")
        let check = defaults.bool(forKey: "debugCheckMirrors")
        guard DebugIsolation.isTestRun, run || check else { return }
        Task {
            try? await Task.sleep(for: .seconds(3))
            Log.backup.debug("debug: \(run ? "running" : "checking", privacy: .public) \(backup.mirrors.count) mirrors")
            if run { backup.runAll(reason: "debug") } else { backup.checkAll() }
        }
    }
}

/// Writes PNGs of the app's own window on a timer, so a scripted run can be checked
/// without screen-recording permission and without capturing anything but this app:
///
///     -debugSnapshotDir /tmp/pl/shots -debugSnapshotEvery 2 -debugSnapshotCount 10
///
/// `-debugSnapshotScrollToEnd YES` scrolls the window to the bottom first.
///
/// With `-debugSnapshotMenuBar YES`, each round also writes the menu bar icon
/// (`NN-icon.png`) and a text file with the Dock state, the windows and the menu's items
/// (`NN.txt`). Reading the menu means opening it, for half a second.
/// `-debugCloseWindowAfter <seconds>` closes the main window the way its close button does,
/// and `-debugOpenSettingsAfter <seconds>` opens Settings the way the menu does.
@MainActor
enum DebugSnapshots {
    static func startIfRequested(windows: WindowPresenter) {
        let defaults = UserDefaults.standard
        let closeAfter = defaults.double(forKey: "debugCloseWindowAfter")
        if closeAfter > 0 {
            Task {
                try? await Task.sleep(for: .seconds(closeAfter))
                NSApp.windows.first { $0.identifier?.rawValue == WindowPresenter.mainID }?.performClose(nil)
            }
        }
        let settingsAfter = defaults.double(forKey: "debugOpenSettingsAfter")
        if settingsAfter > 0 {
            Task {
                try? await Task.sleep(for: .seconds(settingsAfter))
                windows.showSettings()
            }
        }
        guard let directory = defaults.string(forKey: "debugSnapshotDir") else { return }
        let every = defaults.double(forKey: "debugSnapshotEvery")
        let count = defaults.integer(forKey: "debugSnapshotCount")
        let menuBar = defaults.bool(forKey: "debugSnapshotMenuBar")
        Task {
            for index in 1...max(count, 1) {
                try? await Task.sleep(for: .seconds(every > 0 ? every : 2))
                let base = URL(filePath: directory).appending(path: String(format: "%02d", index))
                snapshot(to: base.appendingPathExtension("png"))
                if menuBar {
                    snapshotIcon(to: URL(filePath: base.path(percentEncoded: false) + "-icon.png"))
                    describeState(to: base.appendingPathExtension("txt"))
                }
            }
        }
    }

    private static func snapshot(to url: URL) {
        guard let window = NSApp.windows
                .filter({ $0.isVisible && !($0 is NSPanel) && $0.level == .normal })
                .max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }),
              let view = window.contentView?.superview ?? window.contentView
        else { return }
        if UserDefaults.standard.bool(forKey: "debugSnapshotScrollToEnd") { scrollToEnd(view) }
        write(view, to: url)
        // A sheet is a window of its own.
        if let sheet = window.attachedSheet, let sheetView = sheet.contentView?.superview ?? sheet.contentView {
            write(sheetView, to: URL(filePath: url.deletingPathExtension().path(percentEncoded: false) + "-sheet.png"))
        }
    }

    private static func scrollToEnd(_ view: NSView) {
        if let scrollView = view as? NSScrollView, let document = scrollView.documentView {
            let end = document.isFlipped ? max(0, document.bounds.height - scrollView.contentView.bounds.height) : 0
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: end))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
        view.subviews.forEach(scrollToEnd)
    }

    private static func snapshotIcon(to url: URL) {
        guard let button = statusButtons().first else { return }
        write(button, to: url)
    }

    private static func write(_ view: NSView, to url: URL) {
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: url)
    }

    // MARK: Menu bar

    private static var trackedMenu: NSMenu?
    private static var trackedItems: String?

    private static func describeState(to url: URL) {
        var lines = [
            "dock: \(NSApp.activationPolicy() == .regular ? "icon" : "no icon"), active: \(NSApp.isActive)",
        ]
        for window in NSApp.windows where window.level == .normal && !(window is NSPanel) {
            let name = window.identifier?.rawValue ?? window.title
            lines.append("window \(name): \(window.isVisible ? "open" : "closed"), \(window.occlusionState.contains(.visible) ? "on screen" : "hidden")")
        }
        lines.append("menu:")
        lines.append(menuItems() ?? "  (didn't open)")
        try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    /// Opens the status item's menu, reads it once SwiftUI has filled it in, and closes it.
    /// The item has a button on every display's menu bar; not every one opens the menu.
    private static func menuItems() -> String? {
        for button in statusButtons() {
            if let items = menuItems(opening: button) { return items }
        }
        return nil
    }

    private static func menuItems(opening button: NSStatusBarButton) -> String? {
        let observer = NotificationCenter.default.addObserver(
            forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main
        ) { note in
            // Posted on the main thread, where the menu lives.
            nonisolated(unsafe) let menu = note.object as? NSMenu
            MainActor.assumeIsolated { trackedMenu = menu }
        }
        let timer = Timer(timeInterval: 0.5, repeats: false) { _ in
            MainActor.assumeIsolated {
                guard let menu = trackedMenu else { return }
                trackedItems = describe(menu)
                menu.cancelTrackingWithoutAnimation()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        button.performClick(nil)   // returns once the timer has closed the menu
        timer.invalidate()
        NotificationCenter.default.removeObserver(observer)
        defer { trackedMenu = nil; trackedItems = nil }
        return trackedItems
    }

    private static func describe(_ menu: NSMenu, depth: Int = 1) -> String {
        menu.items.map { item in
            let indent = String(repeating: "  ", count: depth)
            if item.isSeparatorItem { return indent + "———" }
            var notes: [String] = []
            if item.isSectionHeader { notes.append("header") }
            if !item.isEnabled { notes.append("disabled") }
            if item.state == .on { notes.append("checked") }
            if item.image != nil { notes.append("icon") }
            if let subtitle = item.subtitle { notes.append("subtitle “\(subtitle)”") }
            if !item.keyEquivalent.isEmpty { notes.append("⌘\(item.keyEquivalent)") }
            var line = indent + item.title + (notes.isEmpty ? "" : "  [\(notes.joined(separator: ", "))]")
            if let submenu = item.submenu { line += "\n" + describe(submenu, depth: depth + 1) }
            return line
        }.joined(separator: "\n")
    }

    private static func statusButtons() -> [NSStatusBarButton] {
        func find(_ view: NSView) -> NSStatusBarButton? {
            if let button = view as? NSStatusBarButton { return button }
            for subview in view.subviews {
                if let button = find(subview) { return button }
            }
            return nil
        }
        return NSApp.windows
            .filter { $0.className == "NSStatusBarWindow" }
            .sorted { ($0.screen == NSScreen.main ? 0 : 1) < ($1.screen == NSScreen.main ? 0 : 1) }
            .compactMap { $0.contentView.flatMap(find) }
    }
}
#endif
