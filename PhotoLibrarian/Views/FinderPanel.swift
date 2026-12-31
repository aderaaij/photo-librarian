import AppKit
import PhotoLibrarianCore
import SwiftUI

/// The panel under the menu bar icon: a search field over a grid of photos, to drag one straight
/// into another app.
///
/// It takes the keyboard without making Photo Librarian the active app, so the app somebody's in
/// stays in front, there's no Dock icon, and `WindowPresenter` doesn't count it. It stays up
/// while a photo's dragged out and after: only Escape, the shortcut, the icon and a press of the
/// mouse somewhere else put it away. A drag ends with the button coming *up*, which isn't one.
final class FinderPanel: NSPanel {
    static let size = CGSize(width: 480, height: 620)

    private let model: FinderModel
    private let openSettings: @MainActor () -> Void
    private var monitors: [Any] = []
    private var isMenuOpen = false
    /// Whether a click there is on the icon, which answers for itself.
    var isOnIcon: @MainActor (NSPoint) -> Bool = { _ in false }
    var onClose: @MainActor () -> Void = {}
    /// When a press outside put it away. The icon on another display is outside too, and its click
    /// comes after: it shouldn't bring the panel back.
    private(set) var pressedOutside: ContinuousClock.Instant?

    init(app: AppModel) {
        model = app.finder
        openSettings = { app.windows.showSettings() }
        super.init(
            contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: true
        )
        title = "Find a Photo"
        // Above windows and full-screen apps, below menus and what's being dragged.
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        // A panel's own default, which would take it away as soon as another app is in front: always.
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        animationBehavior = .utilityWindow

        let background = NSVisualEffectView()
        background.material = .popover
        // As it looks in the active app, which this never is.
        background.state = .active
        background.maskImage = Self.corners(radius: 14)
        let content = FinderHostingView(rootView: FinderView(model: model).environment(app))
        content.sizingOptions = []
        content.autoresizingMask = [.width, .height]
        content.frame = background.bounds
        background.addSubview(content)
        contentView = background

        model.putAway = { [weak self] in self?.putAway() }
        model.onFieldWanted = { [weak self] in self?.focusField() }
        model.onGridTookKeys = { [weak self] in self?.makeFirstResponder(nil) }
        for (name, isOpen) in [(NSMenu.didBeginTrackingNotification, true), (NSMenu.didEndTrackingNotification, false)] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.isMenuOpen = isOpen }
            }
        }
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    private static func corners(radius: Double) -> NSImage {
        let side = radius * 2 + 1
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }

    // MARK: Coming and going

    func show(at frame: CGRect) {
        setFrame(frame, display: false)
        guard !isVisible else {
            makeKeyAndOrderFront(nil)
            focusField()
            return
        }
        pressedOutside = nil
        model.opened()
        // The field has to be there to be given the keys.
        contentView?.layoutSubtreeIfNeeded()
        makeKeyAndOrderFront(nil)
        // An app in the background isn't given the front otherwise.
        orderFrontRegardless()
        focusField()
        model.timing.panelUp()
        let presses: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        // Presses in other apps, which for the mouse needs no permission, and in this one's windows.
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: presses) { [weak self] _ in
                self?.pressed(in: nil, at: NSEvent.mouseLocation)
            },
            NSEvent.addLocalMonitorForEvents(matching: presses) { [weak self] event in
                self?.pressed(in: event.window, at: NSEvent.mouseLocation)
                return event
            },
        ].compactMap { $0 }
    }

    func putAway() {
        guard isVisible else { return }
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        orderOut(nil)
        model.closed()
        onClose()
    }

    /// The mouse was pressed somewhere.
    func pressed(in window: NSWindow?, at point: NSPoint) {
        // A tile's menu, or the panel's own, can hang out over its edge.
        guard window !== self, !isMenuOpen, !isOnIcon(point) else { return }
        // A tooltip or anything else of the panel's own that's a window.
        if let window, window.parent === self || window.level.rawValue > level.rawValue { return }
        pressedOutside = .now
        putAway()
    }

    // MARK: Keys

    private var field: FinderTextField? { contentView?.descendant(FinderTextField.self) }
    private var editor: NSTextView? { firstResponder as? NSTextView }

    private func focusField() {
        guard let field else { return }
        makeFirstResponder(field)
        // Given the keys, a field selects what's in it, and the next letter would replace it.
        editor?.setSelectedRange(NSRange(location: field.stringValue.utf16.count, length: 0))
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, handled(event) { return }
        super.sendEvent(event)
    }

    /// Keys held with Command come here first, and then go to the app's menus, which SwiftUI fills in
    /// only once the app has been in front: ⌘V in the field can't count on them.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        event.type == .keyDown && handled(event) || super.performKeyEquivalent(with: event)
    }

    private func handled(_ event: NSEvent) -> Bool {
        // Return and the arrow keys are the input method's while it's making a character.
        guard editor?.hasMarkedText() != true, let key = Self.key(for: event) else { return false }
        let state = FinderKeys.State(
            isInGrid: model.isInGrid, isNarrowed: model.isNarrowed, hasPick: model.pickedIndex != nil,
            hasSelectedText: (editor?.selectedRange().length ?? 0) > 0
        )
        switch FinderKeys.action(for: key, in: state) {
        case .passOn:
            guard key == .commandEdit || key == .commandC else { return false }
            edit(event)
        case .swallow: break
        case .move(let move): if !model.move(move) { focusField() }
        case .enterGrid: model.enterGrid()
        case .enterField: focusField()
        case .type:
            focusField()
            if key == .commandEdit { edit(event) } else { super.sendEvent(event) }
        case .view: if let id = model.picked { model.view(id) }
        case .describe: model.describe()
        case .copyPhoto: model.copyPicked()
        case .clearSearch: model.clearSearch()
        case .putAway: putAway()
        case .showSource(let number):
            if model.sources.indices.contains(number - 1) { model.show(model.sources[number - 1].place) }
        case .openSettings:
            putAway()
            openSettings()
        }
        return true
    }

    private func edit(_ event: NSEvent) {
        let action: Selector? = switch event.charactersIgnoringModifiers?.lowercased() {
        case "a": #selector(NSText.selectAll(_:))
        case "c": #selector(NSText.copy(_:))
        case "v": #selector(NSText.paste(_:))
        case "x": #selector(NSText.cut(_:))
        case "z": Selector(event.modifierFlags.contains(.shift) ? ("redo:") : ("undo:"))
        default: nil
        }
        if let action { firstResponder?.tryToPerform(action, with: nil) }
    }

    private static func key(for event: NSEvent) -> FinderKeys.Key? {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if modifiers.contains(.command) {
            guard modifiers.isDisjoint(with: [.option, .control]) else { return .commandOther }
            switch event.keyCode {
            case 36, 76: return .commandReturn
            // The field's own: to the line's ends, and deleting to its start.
            case 51, 117, 123...126: return nil
            // By place, as in every app: on a French keyboard a digit takes Shift.
            case 18: return .commandNumber(1)
            case 19: return .commandNumber(2)
            default: break
            }
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "a", "v", "x", "z": return .commandEdit
            case "c": return .commandC
            case "w", ".": return .commandW
            case ",": return .commandComma
            default: return .commandOther
            }
        }
        if modifiers.isEmpty {
            switch event.keyCode {
            case 123: return .left
            case 124: return .right
            case 125: return .down
            case 126: return .up
            case 36, 76: return .enter
            case 49: return .space
            case 53: return .escape
            case 51, 117: return .delete
            default: break
            }
        }
        if event.keyCode == 48, modifiers.isSubset(of: .shift) { return .tab }
        guard !modifiers.contains(.control), let scalar = event.characters?.unicodeScalars.first else { return nil }
        // Function keys are characters of AppKit's own.
        let isTyped = !scalar.properties.generalCategory.isControl && !(0xF700...0xF8FF).contains(scalar.value)
        return isTyped ? .text : nil
    }
}

extension Unicode.GeneralCategory {
    fileprivate var isControl: Bool { self == .control }
}

extension NSView {
    fileprivate func descendant<View: NSView>(_ type: View.Type) -> View? {
        for view in subviews {
            if let found = view as? View ?? view.descendant(type) { return found }
        }
        return nil
    }
}

/// The first press in the panel counts, when another window has the keys: after a drop the app
/// it was dropped on often does, and the next photo's dragged without a click to come back.
private final class FinderHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The panel's search field. AppKit's, since the panel gives it the keys and takes them as it
/// comes up, which SwiftUI's focus does a moment later or not at all.
struct FinderField: NSViewRepresentable {
    let text: String
    /// Where it looks.
    let prompt: String
    let model: FinderModel

    func makeNSView(context: Context) -> FinderTextField {
        let field = FinderTextField()
        field.placeholderString = prompt
        field.font = .systemFont(ofSize: 18)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.lineBreakMode = .byTruncatingHead
        field.cell?.isScrollable = true
        field.setAccessibilityLabel("Find a photo")
        field.delegate = context.coordinator
        field.onKeys = { [model] in model.fieldTookKeys() }
        return field
    }

    func updateNSView(_ field: FinderTextField, context: Context) {
        if field.stringValue != text { field.stringValue = text }
        if field.placeholderString != prompt { field.placeholderString = prompt }
    }

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        private let model: FinderModel

        init(model: FinderModel) { self.model = model }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            model.text = field.stringValue
        }
    }
}

final class FinderTextField: NSTextField {
    var onKeys: @MainActor () -> Void = {}

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { onKeys() }
        return became
    }
}
