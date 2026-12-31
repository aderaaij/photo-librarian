import Carbon.HIToolbox
import Testing
@testable import PhotoLibrarianCore

/// A shortcut as text, as a key and modifiers, and as it's shown.
struct KeyShortcutTests {
    @Test func readsTheTextOfASetting() throws {
        let shortcut = try KeyShortcut("ctrl+opt+cmd+p")
        #expect(shortcut.keyCode == UInt16(kVK_ANSI_P))
        #expect(shortcut.modifiers == [.control, .option, .command])
        #expect(shortcut == .findPhoto)
        #expect(shortcut.text == "ctrl+opt+cmd+p")
    }

    @Test(arguments: ["Cmd + Option+CONTROL+P", "command+alt+ctrl+p", "⌃+⌥+⌘+p", "cmd+p+opt+ctrl"])
    func readsOtherWaysOfWritingItAndSpellsItOneWay(_ text: String) throws {
        #expect(try KeyShortcut(text).text == "ctrl+opt+cmd+p")
    }

    /// Every key there's a name for comes back as itself. What macOS calls each is Carbon's to say.
    @Test func everyKeyGoesToTextAndBack() throws {
        var count = 0
        for code in UInt16(0)..<128 {
            guard let shortcut = try? KeyShortcut(keyCode: code, modifiers: [.shift, .command]) else { continue }
            #expect(try KeyShortcut(shortcut.text) == shortcut)
            count += 1
        }
        #expect(count == 82)
    }

    @Test(arguments: [
        ("a", kVK_ANSI_A), ("z", kVK_ANSI_Z), ("m", kVK_ANSI_M), ("0", kVK_ANSI_0), ("6", kVK_ANSI_6), ("9", kVK_ANSI_9),
        ("-", kVK_ANSI_Minus), ("=", kVK_ANSI_Equal), ("`", kVK_ANSI_Grave), ("\\", kVK_ANSI_Backslash), ("/", kVK_ANSI_Slash),
        ("section", kVK_ISO_Section), ("space", kVK_Space), ("return", kVK_Return), ("escape", kVK_Escape),
        ("delete", kVK_Delete), ("forwarddelete", kVK_ForwardDelete), ("pageup", kVK_PageUp), ("pagedown", kVK_PageDown),
        ("left", kVK_LeftArrow), ("up", kVK_UpArrow), ("f1", kVK_F1), ("f10", kVK_F10), ("f12", kVK_F12), ("f19", kVK_F19), ("f20", kVK_F20),
    ])
    func keysAreWhereCarbonSaysTheyAre(_ name: String, _ code: Int) throws {
        #expect(try KeyShortcut("cmd+" + name).keyCode == UInt16(code))
    }

    /// Without Command or Control it's typing: a global Option-P would take π from every app.
    @Test(arguments: ["p", "opt+p", "shift+p", "opt+shift+p", "f19"])
    func refusesOneWithNeitherCommandNorControl(_ text: String) {
        #expect(throws: KeyShortcut.Problem.needsCommandOrControl) { try KeyShortcut(text) }
    }

    @Test func refusesWhatIsntAKey() {
        #expect(throws: KeyShortcut.Problem.unknownKey("hyper")) { try KeyShortcut("hyper+p") }
        #expect(throws: KeyShortcut.Problem.unknownKey("f21")) { try KeyShortcut("cmd+f21") }
        #expect(throws: KeyShortcut.Problem.unknownKey("off")) { try KeyShortcut("off") }
        #expect(throws: KeyShortcut.Problem.unknownKey("key 63")) { try KeyShortcut(keyCode: 63, modifiers: .command) }
        #expect(throws: KeyShortcut.Problem.noKey) { try KeyShortcut("ctrl+cmd") }
        #expect(throws: KeyShortcut.Problem.noKey) { try KeyShortcut("") }
        #expect(throws: KeyShortcut.Problem.severalKeys) { try KeyShortcut("cmd+a+b") }
    }

    /// What's the same on every keyboard is said here; what a key types isn't.
    @Test func showsWhatDoesntDependOnTheKeyboard() throws {
        #expect(try KeyShortcut("cmd+shift+opt+ctrl+f19").modifiers.symbols == "⌃⌥⇧⌘")
        #expect(try KeyShortcut("cmd+f19").keySymbol == "F19")
        #expect(try KeyShortcut("cmd+space").keySymbol == "Space")
        #expect(try KeyShortcut("cmd+left").keySymbol == "←")
        #expect(try KeyShortcut("cmd+p").keySymbol == nil)
        #expect(try KeyShortcut("cmd+f").keySymbol == nil)
        #expect(try KeyShortcut("cmd+section").keySymbol == nil)
    }
}
