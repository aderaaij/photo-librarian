#if DEBUG
import AppKit

/// Development runs must never touch a real card.
///
/// A test instance is one launched with `-debugOpenFolder <dir>` (it sees no cards at all)
/// or `-debugOnlyCard <volume name>` (it sees only that fake card). `-debugAutoImport`
/// does nothing outside a test instance. This exists because a test run with auto-import
/// once copied a real card that was inserted mid-test. It only read the card, and only
/// into scratch, but a test has no business reading someone's card at all.
enum DebugIsolation {
    private static var defaults: UserDefaults { .standard }

    static var isTestRun: Bool {
        defaults.string(forKey: "debugOpenFolder") != nil || defaults.string(forKey: "debugOnlyCard") != nil
    }

    static func allows(_ card: MountedCard) -> Bool {
        guard isTestRun else { return true }
        return card.name == defaults.string(forKey: "debugOnlyCard")
    }

    static var autoImport: Bool { isTestRun && defaults.bool(forKey: "debugAutoImport") }
}

/// Writes PNGs of the app's own window on a timer, so a scripted run can be checked
/// without screen-recording permission and without capturing anything but this app:
///
///     -debugSnapshotDir /tmp/pl/shots -debugSnapshotEvery 2 -debugSnapshotCount 10
@MainActor
enum DebugSnapshots {
    static func startIfRequested() {
        let defaults = UserDefaults.standard
        guard let directory = defaults.string(forKey: "debugSnapshotDir") else { return }
        let every = defaults.double(forKey: "debugSnapshotEvery")
        let count = defaults.integer(forKey: "debugSnapshotCount")
        Task {
            for index in 1...max(count, 1) {
                try? await Task.sleep(for: .seconds(every > 0 ? every : 2))
                snapshot(to: URL(filePath: directory).appending(path: String(format: "%02d.png", index)))
            }
        }
    }

    private static func snapshot(to url: URL) {
        guard let window = NSApp.windows
                .filter({ $0.isVisible && !($0 is NSPanel) })
                .max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }),
              let view = window.contentView?.superview ?? window.contentView,
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: url)
    }
}
#endif
