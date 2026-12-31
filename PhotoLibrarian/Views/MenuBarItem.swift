import AppKit
import Observation
import PhotoLibrarianCore
import SwiftUI

/// The menu bar icon. A click opens the panel to find a photo in, or puts it away; a right click or
/// a Control-click shows the menu.
///
/// AppKit's status item rather than SwiftUI's `MenuBarExtra`, which can't be opened from code — the
/// shortcut has to — or tell one click from another. The menu is still SwiftUI's
/// (`MenuBarMenu`), and so is what opens the windows (`WindowOpener`).
@MainActor
final class MenuBarItem: NSObject {
    private let app: AppModel
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu: NSMenu
    /// Made the first time it's asked for.
    private lazy var panel = makePanel()
    private var isPanelUp: Bool { app.finder.isShown }

    init(app: AppModel) {
        self.app = app
        menu = NSHostingMenu(rootView: MenuBarMenu().environment(app))
        super.init()
        guard let button = item.button else { return }
        button.target = self
        button.action = #selector(clicked)
        // As a menu opens: as the button goes down.
        button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        button.setAccessibilityLabel("Photo Librarian")
        button.addSubview(NSHostingView(rootView: WindowOpener(windows: app.windows)))
        showSymbol()
    }

    /// The icon, and again whenever what it goes by changes.
    private func showSymbol() {
        let symbol = withObservationTracking {
            app.menuBarSymbol
        } onChange: { [weak self] in
            Task { @MainActor in self?.showSymbol() }
        }
        item.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Photo Librarian")
    }

    // MARK: Clicks

    @objc private func clicked() {
        let event = NSApp.currentEvent
        let wantsMenu = event?.type == .rightMouseDown
            || (event?.type == .leftMouseDown && event?.modifierFlags.contains(.control) == true)
        if wantsMenu {
            showMenu()
        } else if isPanelUp {
            panel.putAway()
        } else if let pressed = panel.pressedOutside, ContinuousClock.now - pressed < .milliseconds(400) {
            // The icon on another display's menu bar: the press had put the panel away already.
            return
        } else {
            showPanel(under: event?.type == .leftMouseDown ? NSEvent.mouseLocation : nil)
        }
    }

    func showMenu() {
        if isPanelUp { panel.putAway() }
        // With a menu the button opens it, where it belongs and lit up; without one it's a click.
        item.menu = menu
        item.button?.performClick(nil)
        item.menu = nil
    }

    #if DEBUG
    /// The button's click, for `DebugFinder`.
    func click() { item.button?.performClick(nil) }
    #endif

    // MARK: The panel

    /// Shows the panel, ready to type in. `toggling` puts it away when it's up already.
    func showFinder(toggling: Bool) {
        if toggling, isPanelUp { return panel.putAway() }
        showPanel(under: nil)
    }

    private func makePanel() -> FinderPanel {
        let panel = FinderPanel(app: app)
        panel.isOnIcon = { [weak self] point in self?.iconFrame?.contains(point) == true }
        panel.onClose = { [weak self] in self?.item.button?.highlight(false) }
        return panel
    }

    /// Where the icon is, when it's on a screen: hidden, it has a window off them all.
    private var iconFrame: CGRect? {
        guard let frame = item.button?.window?.frame, frame.height > 0,
              NSScreen.screens.contains(where: { $0.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) })
        else { return nil }
        return frame
    }

    /// Under the icon that was clicked; asked for some other way, on the screen somebody's
    /// working on.
    private func showPanel(under click: NSPoint?) {
        app.finder.timing.start()
        let screen = click.flatMap { point in NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) } }
            ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen else { return }
        // There's an icon on every display's menu bar, and the button knows only of one.
        let icon = iconFrame.flatMap { screen.frame.intersects($0) ? $0 : nil }
            ?? click.map { CGRect(origin: $0, size: .zero) }
        panel.show(at: PanelPlacement.frame(size: FinderPanel.size, icon: icon, visible: screen.visibleFrame))
        // The button goes dark again as it comes up.
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard let self, isPanelUp else { return }
            item.button?.highlight(true)
        }
    }
}
