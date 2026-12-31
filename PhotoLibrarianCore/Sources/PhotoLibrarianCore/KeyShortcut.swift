import Foundation

/// A key pressed with modifiers, for a shortcut that works in every app.
///
/// It's written as text, `ctrl+opt+cmd+p`: what the setting holds and `photolib` takes. A key
/// is a place on the keyboard, not a letter, since that's what macOS listens for. So the text
/// names it as a US keyboard does; the character it types on the user's own is the app's to show.
public struct KeyShortcut: Hashable, Sendable {
    public struct Modifiers: OptionSet, Hashable, Sendable {
        public let rawValue: Int

        public init(rawValue: Int) { self.rawValue = rawValue }

        public static let control = Modifiers(rawValue: 1 << 0)
        public static let option = Modifiers(rawValue: 1 << 1)
        public static let shift = Modifiers(rawValue: 1 << 2)
        public static let command = Modifiers(rawValue: 1 << 3)

        /// In the order menus show them: `⌃⌥⇧⌘`.
        public var symbols: String {
            Self.all.filter { contains($0.modifier) }.map(\.symbol).joined()
        }

        fileprivate static let all: [(modifier: Modifiers, name: String, symbol: String, others: Set<String>)] = [
            (.control, "ctrl", "⌃", ["control"]),
            (.option, "opt", "⌥", ["option", "alt"]),
            (.shift, "shift", "⇧", []),
            (.command, "cmd", "⌘", ["command"]),
        ]
    }

    public enum Problem: Error, Hashable, LocalizedError {
        /// Neither Command nor Control. Without one it's typing: Option and a letter is how
        /// many keyboards write `ø` or `@`.
        case needsCommandOrControl
        case unknownKey(String)
        case noKey
        case severalKeys

        public var errorDescription: String? {
            switch self {
            case .needsCommandOrControl: "A shortcut needs Command or Control in it: without one it's a key somebody types with."
            case .unknownKey(let key): "There's no key called “\(key)”. A shortcut is written like ctrl+opt+cmd+p, with a letter, a digit, f1 to f20, space or left."
            case .noKey: "A shortcut needs a key as well: ctrl+opt+cmd+p."
            case .severalKeys: "A shortcut has one key, with ctrl, opt, shift or cmd before it: ctrl+opt+cmd+p."
            }
        }
    }

    /// The key's place on the keyboard, as events number it (`kVK_ANSI_P` is 35).
    public let keyCode: UInt16
    public let modifiers: Modifiers

    public init(keyCode: UInt16, modifiers: Modifiers) throws(Problem) {
        guard Self.names[keyCode] != nil else { throw .unknownKey("key \(keyCode)") }
        guard !modifiers.isDisjoint(with: [.command, .control]) else { throw .needsCommandOrControl }
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    /// Reads `ctrl+opt+cmd+p`, whatever its case, order and spaces, and `control`, `option`,
    /// `alt` and `command` too.
    public init(_ text: String) throws(Problem) {
        var modifiers: Modifiers = []
        var code: UInt16?
        for part in text.lowercased().split(separator: "+") {
            let word = part.trimmingCharacters(in: .whitespaces)
            if word.isEmpty { continue }
            if let known = Modifiers.all.first(where: { $0.name == word || $0.symbol == word || $0.others.contains(word) }) {
                modifiers.insert(known.modifier)
            } else if let key = Self.codes[word] {
                guard code == nil else { throw .severalKeys }
                code = key
            } else {
                throw .unknownKey(word)
            }
        }
        guard let code else { throw .noKey }
        try self.init(keyCode: code, modifiers: modifiers)
    }

    /// The other way round: `ctrl+opt+cmd+p`, always spelled the same.
    public var text: String {
        (Modifiers.all.filter { modifiers.contains($0.modifier) }.map(\.name) + [usKeyName]).joined(separator: "+")
    }

    /// The key as a US keyboard names it: `p`, `f19`, `space`.
    public var usKeyName: String { Self.names[keyCode] ?? "" }

    /// The key as menus show it, where that's the same on every keyboard: `F19`, `Space`, `←`.
    /// Nil for a key that types a character, which only the user's own layout knows.
    public var keySymbol: String? {
        if let symbol = Self.symbols[usKeyName] { return symbol }
        return isFunctionKey ? usKeyName.uppercased() : nil
    }

    /// F1 to F20.
    public var isFunctionKey: Bool {
        let name = usKeyName
        return name.count > 1 && name.hasPrefix("f") && Int(name.dropFirst()) != nil
    }

    /// Control-Option-Command-P, until the user chooses another.
    public static let findPhoto = try! KeyShortcut(keyCode: 35, modifiers: [.control, .option, .command])

    // MARK: Keys

    private static let symbols: [String: String] = [
        "space": "Space", "return": "↩", "tab": "⇥", "escape": "⎋", "delete": "⌫", "forwarddelete": "⌦",
        "home": "↖", "end": "↘", "pageup": "⇞", "pagedown": "⇟", "left": "←", "right": "→", "up": "↑", "down": "↓",
    ]

    /// The codes are Carbon's (`HIToolbox/Events.h`), which a test compares them with.
    private static let names: [UInt16: String] = [
        0: "a", 11: "b", 8: "c", 2: "d", 14: "e", 3: "f", 5: "g", 4: "h", 34: "i", 38: "j", 40: "k", 37: "l", 46: "m",
        45: "n", 31: "o", 35: "p", 12: "q", 15: "r", 1: "s", 17: "t", 32: "u", 9: "v", 13: "w", 7: "x", 16: "y", 6: "z",
        29: "0", 18: "1", 19: "2", 20: "3", 21: "4", 23: "5", 22: "6", 26: "7", 28: "8", 25: "9",
        27: "-", 24: "=", 33: "[", 30: "]", 42: "\\", 41: ";", 39: "'", 43: ",", 47: ".", 44: "/", 50: "`", 10: "section",
        49: "space", 36: "return", 48: "tab", 53: "escape", 51: "delete", 117: "forwarddelete",
        115: "home", 119: "end", 116: "pageup", 121: "pagedown", 123: "left", 124: "right", 125: "down", 126: "up",
        122: "f1", 120: "f2", 99: "f3", 118: "f4", 96: "f5", 97: "f6", 98: "f7", 100: "f8", 101: "f9", 109: "f10",
        103: "f11", 111: "f12", 105: "f13", 107: "f14", 113: "f15", 106: "f16", 64: "f17", 79: "f18", 80: "f19", 90: "f20",
    ]

    private static let codes = Dictionary(uniqueKeysWithValues: names.map { ($0.value, $0.key) })
}
