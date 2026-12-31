import Foundation

/// What the keyboard does in the panel under the menu bar icon, where typing narrows and the
/// arrow keys pick. One place for it, away from AppKit's events, so it can be tested.
///
/// The keys are in the search field or in the grid. A space is a letter of a search in one, and
/// opens the picked photo in the other.
public enum FinderKeys {
    public enum Key: Hashable, Sendable {
        case up, down, left, right
        case enter, space, escape, tab, delete
        /// A character typed, with no modifier that makes it a command.
        case text
        /// Held with Command, and with nothing else.
        case commandReturn, commandC, commandW, commandComma
        /// ⌘1 and on: the places to look in, in their order.
        case commandNumber(Int)
        /// Select All, Paste, Cut, Undo: a text field's, whoever has the keys.
        case commandEdit
        /// Any other letter with Command.
        case commandOther
    }

    public struct State: Hashable, Sendable {
        public var isInGrid: Bool
        /// Something's typed, or the grid is narrowed some other way.
        public var isNarrowed: Bool
        public var hasPick: Bool
        /// Some of what's typed is selected.
        public var hasSelectedText: Bool

        public init(isInGrid: Bool = false, isNarrowed: Bool = false, hasPick: Bool = false, hasSelectedText: Bool = false) {
            self.isInGrid = isInGrid
            self.isNarrowed = isNarrowed
            self.hasPick = hasPick
            self.hasSelectedText = hasSelectedText
        }
    }

    public enum Move: Hashable, Sendable {
        case up, down, left, right
    }

    public enum Action: Hashable, Sendable {
        /// The search field's own, or nobody's.
        case passOn
        /// Nothing happens, and nobody else hears it.
        case swallow
        case move(Move)
        /// Picks the first photo, or keeps the one that's picked, and gives the grid the keys.
        case enterGrid
        case enterField
        /// Gives the field the keys, and then the key.
        case type
        case view
        case describe
        case copyPhoto
        case clearSearch
        case putAway
        case openSettings
        case showSource(Int)
    }

    public static func action(for key: Key, in state: State) -> Action {
        switch key {
        case .up, .down, .left, .right:
            let move: Move = switch key {
            case .up: .up
            case .down: .down
            case .left: .left
            default: .right
            }
            if state.isInGrid { return state.hasPick ? .move(move) : .enterGrid }
            // Left and right move through what's typed; there's one line of it.
            return key == .down ? .enterGrid : .passOn
        case .enter:
            // With nothing picked, a first Return picks, so a search and Return never opens
            // a window by surprise.
            return state.hasPick ? .view : .enterGrid
        case .space:
            guard state.isInGrid else { return .passOn }
            return state.hasPick ? .view : .swallow
        case .tab:
            return state.isInGrid ? .enterField : .enterGrid
        case .escape:
            return state.isNarrowed ? .clearSearch : .putAway
        case .text, .delete, .commandEdit:
            return state.isInGrid ? .type : .passOn
        case .commandC:
            if !state.isInGrid, state.hasSelectedText { return .passOn }
            return state.hasPick ? .copyPhoto : .swallow
        case .commandReturn: return .describe
        case .commandW: return .putAway
        case .commandComma: return .openSettings
        case .commandNumber(let number): return .showSource(number)
        // ⌘Q is the app in front's, and over it the panel would quit Photo Librarian instead.
        case .commandOther: return .swallow
        }
    }
}

/// Where the panel goes: under the menu bar icon, wherever that is.
public enum PanelPlacement {
    /// Between the panel and the menu bar, and the edges of the screen.
    public static let gap = 6.0

    /// Coordinates count up from the bottom, as the screen's do. `visible` is the screen without
    /// its menu bar and Dock. With no icon on that screen — it's hidden behind the notch, or by
    /// a menu bar that hides — it goes where the icons are, at the right.
    public static func frame(size: CGSize, icon: CGRect?, visible: CGRect) -> CGRect {
        let width = min(size.width, visible.width - 2 * gap)
        let height = min(size.height, visible.height - 2 * gap)
        let middle = icon.map(\.midX) ?? visible.maxX
        let x = min(max(middle - width / 2, visible.minX + gap), visible.maxX - gap - width)
        return CGRect(x: x.rounded(), y: (visible.maxY - gap - height).rounded(), width: width, height: height)
    }
}
