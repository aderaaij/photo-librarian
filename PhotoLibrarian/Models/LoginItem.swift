import AppKit
import Observation
import PhotoLibrarianCore
import ServiceManagement

/// Open at Login: the app's entry in System Settings › General › Login Items.
@MainActor @Observable
final class LoginItem {
    private(set) var status: SMAppService.Status
    private(set) var error: String?

    @ObservationIgnored private var observer: (any NSObjectProtocol)?

    init() {
        status = SMAppService.mainApp.status
        // It can be switched off in System Settings while the app runs.
        observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    var isEnabled: Bool { status == .enabled }

    /// Registered, but waiting to be allowed in System Settings.
    var needsApproval: Bool { status == .requiresApproval }

    /// A development build never changes it: the login item belongs to the installed app,
    /// and switching it from a build folder would point it away from there.
    var canChange: Bool {
        #if DEBUG
        false
        #else
        true
        #endif
    }

    func setEnabled(_ enabled: Bool) {
        guard canChange else { return }
        error = nil
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            Log.app.notice("Open at login \(enabled ? "on" : "off", privacy: .public)")
        } catch {
            self.error = error.localizedDescription
            Log.app.error("Couldn't turn open at login \(enabled ? "on" : "off", privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
        refresh()
    }

    func refresh() {
        let current = SMAppService.mainApp.status
        if current != status { status = current }
    }

    func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    // MARK: How the app was started

    /// Whether macOS just started the app as a login item, rather than someone opening it.
    ///
    /// A classic login item's open-application event says so. Whether an `SMAppService`
    /// launch is marked the same way isn't documented, so a launch within two minutes of
    /// logging in, with Open at Login on, counts too. If both miss, the window shows at
    /// login — which is all that's at stake.
    static func isLoginLaunch(_ event: NSAppleEventDescriptor?) -> Bool {
        let marked = event?.eventID == AEEventID(kAEOpenApplication)
            && event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem)
        let enabled = SMAppService.mainApp.status == .enabled
        let sinceLogin = consoleLoginDate().map { Date.now.timeIntervalSince($0) }
        Log.app.notice("Launched: login item event \(marked), open at login \(enabled), \(sinceLogin.map { "\(Int($0)) s" } ?? "unknown time", privacy: .public) after logging in")
        return marked || (enabled && (sinceLogin ?? .infinity) < 120)
    }

    /// When this user last logged in at the console, from the login records `who` reads.
    private static func consoleLoginDate() -> Date? {
        let user = NSUserName()
        var latest: Date?
        setutxent()
        defer { endutxent() }
        while let entry = getutxent() {
            let record = entry.pointee
            guard Int32(record.ut_type) == USER_PROCESS,
                  string(record.ut_line) == "console",
                  string(record.ut_user) == user
            else { continue }
            let date = Date(timeIntervalSince1970: TimeInterval(record.ut_tv.tv_sec))
            if latest.map({ date > $0 }) ?? true { latest = date }
        }
        return latest
    }

    /// A fixed-size C string field.
    private static func string<Field>(_ field: Field) -> String {
        withUnsafeBytes(of: field) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
}
