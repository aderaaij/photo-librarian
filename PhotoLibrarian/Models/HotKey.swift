import AppKit
import Carbon.HIToolbox
import PhotoLibrarianCore

/// One key combination that reaches the app whichever app is in front.
///
/// Carbon's `RegisterEventHotKey`, since AppKit has nothing for it. It needs no permission:
/// macOS tells the app about this one combination and no other key, where an event tap or a
/// global `NSEvent` monitor hears everything typed and has to be allowed to.
@MainActor
final class HotKey {
    enum Failure: Error, Equatable {
        /// Another app has it to itself.
        case taken
        /// It's one of macOS's own, in System Settings › Keyboard.
        case system
        case status(OSStatus)
    }

    private let pressed: @MainActor () -> Void
    private var registration: EventHotKeyRef?
    private var handler: EventHandlerRef?

    init(pressed: @escaping @MainActor () -> Void) {
        self.pressed = pressed
    }

    var isRegistered: Bool { registration != nil }

    /// Takes the combination, for this app alone (`kEventHotKeyExclusive`). An ordinary
    /// registration always succeeds: another app with the same one gets the press as well, and
    /// an app holding it exclusively gets it instead, without a word. Only an exclusive one is
    /// refused, and then only when another app's is exclusive too.
    func register(_ shortcut: KeyShortcut) throws(Failure) {
        unregister()
        // macOS lets its own be registered too, but the press may never come here.
        guard !Self.isSystemShortcut(shortcut) else { throw .system }
        try listen()
        let status = RegisterEventHotKey(
            UInt32(shortcut.keyCode), shortcut.carbonModifiers, EventHotKeyID(signature: 0x504C_4B59, id: 1),  // PLKY
            GetEventDispatcherTarget(), OptionBits(kEventHotKeyExclusive), &registration
        )
        guard status == noErr else {
            registration = nil
            throw status == OSStatus(eventHotKeyExistsErr) ? .taken : .status(status)
        }
    }

    func unregister() {
        guard let registration else { return }
        UnregisterEventHotKey(registration)
        self.registration = nil
    }

    /// Carbon keeps a plain pointer to this object, which is why the app keeps one for as long
    /// as it runs.
    private func listen() throws(Failure) {
        guard handler == nil else { return }
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetEventDispatcherTarget(), { _, _, context in
            guard let context else { return OSStatus(eventNotHandledErr) }
            let hotKey = Unmanaged<HotKey>.fromOpaque(context).takeUnretainedValue()
            // Carbon dispatches events on the main thread.
            MainActor.assumeIsolated { hotKey.pressed() }
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else { throw .status(status) }
    }

    /// Whether macOS uses it, for Spotlight or a screenshot, say, and it's switched on.
    private static func isSystemShortcut(_ shortcut: KeyShortcut) -> Bool {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr, let keys = list?.takeRetainedValue() as? [[String: Any]] else { return false }
        // Arrows and function keys carry the fn flag there. With a letter it's the fn key itself.
        let carriesFn = shortcut.isFunctionKey || ["left", "right", "up", "down", "home", "end", "pageup", "pagedown", "forwarddelete"]
            .contains(shortcut.usKeyName)
        let modifiers = Int(shortcut.carbonModifiers) | (carriesFn ? 0x20000 : 0)
        return keys.contains {
            $0[kHISymbolicHotKeyEnabled as String] as? Bool == true
                && $0[kHISymbolicHotKeyCode as String] as? Int == Int(shortcut.keyCode)
                && $0[kHISymbolicHotKeyModifiers as String] as? Int == modifiers
        }
    }
}

extension KeyShortcut {
    var carbonModifiers: UInt32 {
        var flags = 0
        if modifiers.contains(.control) { flags |= controlKey }
        if modifiers.contains(.option) { flags |= optionKey }
        if modifiers.contains(.shift) { flags |= shiftKey }
        if modifiers.contains(.command) { flags |= cmdKey }
        return UInt32(flags)
    }

    /// As a menu shows it, with the character the key types on this keyboard: `⌃⌥⌘P`.
    var display: String { modifiers.symbols + keyName }

    /// `P`, or `L` on a Dvorak keyboard, whose L is where P is on a US one.
    var keyName: String { keySymbol ?? typedCharacter?.uppercased() ?? usKeyName.uppercased() }

    /// The character the key types on its own, by the keyboard layout in use, or by the Latin
    /// one beside it for a layout without Latin letters, as menus do.
    private var typedCharacter: String? {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        var deadKeys: UInt32 = 0
        var characters = [UniChar](repeating: 0, count: 4)
        var length = 0
        let status = data.withUnsafeBytes { bytes in
            UCKeyTranslate(
                bytes.assumingMemoryBound(to: UCKeyboardLayout.self).baseAddress, keyCode, UInt16(kUCKeyActionDisplay), 0,
                UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeys, characters.count, &length, &characters
            )
        }
        guard status == noErr, length > 0 else { return nil }
        let text = String(utf16CodeUnits: characters, count: length).trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
        return text.isEmpty ? nil : text
    }
}

extension KeyShortcut.Modifiers {
    init(_ flags: NSEvent.ModifierFlags) {
        self = []
        if flags.contains(.control) { insert(.control) }
        if flags.contains(.option) { insert(.option) }
        if flags.contains(.shift) { insert(.shift) }
        if flags.contains(.command) { insert(.command) }
    }
}
