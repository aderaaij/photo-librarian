#if DEBUG
import AppKit
import PhotoLibrarianCore

/// `-debugLibraryFilter 'camera=X-T4,X100S;year=2026;text=dscf'` opens All Photos narrowed
/// that way, as if the values had been clicked in the filter bar: a facet's values after its
/// name (`LibraryFacet`), `text` for the search field, `shows` for a description to find photos by.
@MainActor
enum DebugLibrary {
    static func applyIfRequested(_ model: LibraryModel) {
        guard let spec = UserDefaults.standard.string(forKey: "debugLibraryFilter") else { return }
        var filter = LibraryFilter()
        var shows: String?
        for part in spec.split(separator: ";") {
            let pair = part.split(separator: "=", maxSplits: 1).map(String.init)
            guard pair.count == 2 else { continue }
            if pair[0] == "text" {
                filter.text = pair[1]
            } else if pair[0] == "shows" {
                shows = pair[1]
            } else if let facet = LibraryFacet(rawValue: pair[0]) {
                filter.selected[facet] = Set(pair[1].split(separator: ",").map(String.init))
            }
        }
        model.filter = filter
        if let shows { model.find(described: shows) }
    }

    /// `-debugViewer 'open 2; next; zoom; wait; grid'` drives the viewer once All Photos has
    /// photos to show, a command a second (`-debugViewerEvery <seconds>`): `open <n>` shows
    /// the grid's nth item (from 0), `select <n>` picks it, `next` and `previous` step, `zoom`
    /// zooms in or back out, `grid` goes back to the grid, and `wait` lets a turn go by.
    /// `key <left|right|up|down|space|return|escape|z|g|command-return|command-c>` presses a key in the window, the
    /// way the keyboard does: through whatever has the focus. `click <x> <y>` clicks the
    /// window at that fraction of its width and height, from the top left, and `click <x> <y> 2`
    /// double-clicks it. `drag <x> <y>`
    /// drags from there, as far as the point where the photo would be picked up: never further
    /// (`DebugDragOut`).
    ///
    /// With `-debugShowLocation <folder>` it's that folder's viewer instead.
    static func runViewerScript(_ model: LibraryModel) {
        guard UserDefaults.standard.string(forKey: "debugShowLocation") == nil else { return }
        // Or words that are found nowhere, which can still be a description.
        runViewerScript(model) { !model.visible.order.isEmpty || (model.catalog != nil && !model.filter.text.isEmpty) }
    }

    static func runViewerScript(_ model: LocationModel) {
        runViewerScript(model) { model.viewerCount > 0 }
    }

    private static func runViewerScript(_ model: any PhotoViewing, isReady: @escaping @MainActor () -> Bool) {
        guard let script = UserDefaults.standard.string(forKey: "debugViewer") else { return }
        let every = UserDefaults.standard.double(forKey: "debugViewerEvery")
        let commands = script.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        Task {
            while !isReady() {
                try? await Task.sleep(for: .milliseconds(250))
            }
            // Thumbnails first, as someone looking would have them.
            try? await Task.sleep(for: .seconds(2))
            for command in commands {
                let words = command.split(separator: " ")
                let n = words.count > 1 ? Int(words[1]).map { min(max($0, 0), model.viewerCount - 1) } : nil
                let id = n.flatMap { model.viewerEntry(at: $0)?.tile.id }
                switch words.first {
                case "open": if let id { model.view(id) }
                case "select": if let id { model.select(id) }
                case "next": model.step(1)
                case "previous": model.step(-1)
                case "zoom": model.toggleZoom()
                case "grid": model.leaveViewer()
                default: runInWindow(words, NSApp.windows.first { $0.isVisible && $0.canBecomeMain })
                }
                Log.library.debug("debugViewer: \(command, privacy: .public)")
                try? await Task.sleep(for: .seconds(every > 0 ? every : 1))
            }
        }
    }

    /// `key`, `click` and `drag`, in a window: the main one, or the panel (`DebugFinder`).
    static func runInWindow(_ words: [Substring], _ window: NSWindow?) {
        guard let window else { return }
        switch words.first {
        case "key": if words.count > 1 { press(String(words[1]), in: window) }
        case "click":
            if words.count > 2, let x = Double(words[1]), let y = Double(words[2]) {
                click(x, y, times: words.count > 3 ? Int(words[3]) ?? 1 : 1, in: window)
            }
        case "drag":
            if words.count > 2, let x = Double(words[1]), let y = Double(words[2]) { drag(x, y, in: window) }
        default: break
        }
    }

    private static func click(_ x: Double, _ y: Double, times: Int = 1, in window: NSWindow) {
        guard let content = window.contentView else { return }
        let point = point(x, y, in: content)
        for count in 1...max(times, 1) {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(
                    with: type, location: content.convert(point, to: nil), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 0, clickCount: count, pressure: type == .leftMouseDown ? 1 : 0
                ) else { continue }
                window.sendEvent(event)
            }
        }
    }

    /// From the top left, whichever way the view counts: SwiftUI's count down.
    private static func point(_ x: Double, _ y: Double, in view: NSView) -> NSPoint {
        NSPoint(x: view.bounds.width * x, y: view.bounds.height * (view.isFlipped ? y : 1 - y))
    }

    /// The button goes down and the pointer moves away with it, through the window. No button
    /// comes up: a real drag swallows that.
    private static func drag(_ x: Double, _ y: Double, in window: NSWindow) {
        guard let content = window.contentView else { return }
        DebugDragOut.isRehearsing = true
        let start = point(x, y, in: content)
        for (index, type) in [NSEvent.EventType.leftMouseDown, .leftMouseDragged, .leftMouseDragged, .leftMouseDragged].enumerated() {
            guard let event = NSEvent.mouseEvent(
                with: type, location: content.convert(NSPoint(x: start.x + Double(index) * 6, y: start.y), to: nil), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1
            ) else { continue }
            // Posted, not sent: the drag goes by the app's current event.
            NSApp.postEvent(event, atStart: false)
        }
    }

    /// Chooses Edit › Copy, if it's enabled: the item ⌘C is for. The key itself only reaches the menu
    /// of the active app, which a test instance isn't.
    private static func copyFromTheMenu() {
        let copy = #selector(NSText.copy(_:))
        for menu in NSApp.mainMenu?.items.compactMap(\.submenu) ?? [] {
            guard let index = menu.items.firstIndex(where: { $0.action == copy }) else { continue }
            menu.update()
            let isEnabled = menu.items[index].isEnabled
            DebugDragOut.report("\(menu.title) › \(menu.items[index].title): \(isEnabled ? "chosen" : "disabled")")
            if isEnabled { menu.performActionForItem(at: index) }
            return
        }
        DebugDragOut.report("no menu item copies")
    }

    /// A key down and up in the window, with the flags a keyboard's arrow keys carry.
    private static func press(_ name: String, in window: NSWindow) {
        // The panel answers ⌘C itself.
        if name == "command-c", window.canBecomeMain {
            copyFromTheMenu()
            return
        }
        let keys: [String: (code: UInt16, characters: String)] = [
            "left": (123, "\u{F702}"), "right": (124, "\u{F703}"), "down": (125, "\u{F701}"), "up": (126, "\u{F700}"),
            "space": (49, " "), "return": (36, "\r"), "escape": (53, "\u{1B}"), "z": (6, "z"), "g": (5, "g"),
            "command-return": (36, "\r"), "command-c": (8, "c"), "command-a": (0, "a"), "command-w": (13, "w"),
            "command-q": (12, "q"), "command-1": (18, "1"), "command-2": (19, "2"), "tab": (48, "\t"), "delete": (51, "\u{7F}"),
        ]
        guard let key = keys[name] else { return }
        let flags: NSEvent.ModifierFlags = (123...126).contains(key.code) ? [.numericPad, .function] : []
        let isShortcut = name.hasPrefix("command-")
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: isShortcut ? .command : flags, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: key.characters,
                charactersIgnoringModifiers: key.characters, isARepeat: false, keyCode: key.code
            ) else { continue }
            if isShortcut {
                if type == .keyDown { _ = window.performKeyEquivalent(with: event) }
            } else {
                window.sendEvent(event)
            }
        }
    }
}

/// Dragging a photo out, and copying it, without anyone dragging:
///
///     -debugDragOut "<n> <folder>" -debugDragOutReport /tmp/pl/drag.txt
///
/// takes the grid's nth item (from 0) — All Photos', or `-debugShowLocation`'s folder's — puts on
/// a pasteboard of the instance's own exactly what a drag puts on the dragging one, writes what's
/// there to the report, and then has the promise kept in that folder, the way a drop would. The
/// folder can be in the archive, to see the refusal. `-debugViewer`'s `drag <x> <y>` and `key
/// command-c` go through the window, and add what they led to.
///
/// No drag ever starts from a script: it would follow the pointer of whoever's using the Mac,
/// and drop wherever that is.
@MainActor
enum DebugDragOut {
    /// Set by the script's `drag`: a drag stops where it would begin.
    static var isRehearsing = false
    /// A test instance's own, in place of the Mac's.
    static let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.ardennl.PhotoLibrarian.debug.\(ProcessInfo.processInfo.processIdentifier)"))

    static func rehearsed(_ handout: Handout) {
        report("drag began: \(handout.name)")
    }

    static func runIfRequested(_ model: any PhotoViewing, handout: PhotoHandout) {
        guard DebugIsolation.isTestRun, !DebugFinder.isRequested else { return }
        let inLocation = UserDefaults.standard.string(forKey: "debugShowLocation") != nil
        guard inLocation == (model is LocationModel) else { return }
        run(handout, count: { model.viewerCount }, id: { model.viewerEntry(at: $0)?.tile.id }, photo: { try model.handout($0) })
    }

    /// With the panel up (`DebugFinder`), it's the panel's nth photo.
    static func runIfRequested(_ finder: FinderModel, handout: PhotoHandout) {
        guard DebugIsolation.isTestRun, DebugFinder.isRequested else { return }
        run(handout, count: { finder.isShown ? finder.source.list.count : 0 }, id: { finder.source.list.id($0) }, photo: { id in
            await finder.source.prepare(id)
            return try finder.source.handout(id)
        })
    }

    private static func run(
        _ handout: PhotoHandout, count: @escaping @MainActor () -> Int, id: @escaping @MainActor (Int) -> String?,
        photo find: @escaping @MainActor (String) async throws -> Handout
    ) {
        watchCopies(handout)
        guard let spec = UserDefaults.standard.string(forKey: "debugDragOut") else { return }
        let words = spec.split(separator: " ", maxSplits: 1).map(String.init)
        guard words.count == 2, let n = Int(words[0]) else { return }
        Task {
            while count() <= n { try? await Task.sleep(for: .milliseconds(250)) }
            try? await Task.sleep(for: .seconds(1))
            guard let id = id(n) else { return }
            let photo: Handout
            do {
                photo = try await find(id)
            } catch {
                report("can't be dragged: \(error.localizedDescription)")
                return
            }
            let promise = handout.promise(for: photo)
            let board = NSPasteboard.Name(pasteboard.name.rawValue + ".drag")
            NSPasteboard(name: board).clearContents()
            NSPasteboard(name: board).writeObjects([promise])
            report("drag of \(photo.name):\n" + describe(NSPasteboard(name: board), archive: handout.archiveRoots()))
            // As a receiver does: its name first, then where to write it.
            guard let writer = promise.delegate else { return }
            let name = writer.filePromiseProvider(promise, fileNameForType: promise.fileType)
            let folder = words[1]
            let target = URL(filePath: folder, directoryHint: .isDirectory).appending(path: name)
            let copy = promise.temporaryCopy
            writer.filePromiseProvider(promise, writePromiseTo: target) { error in
                let outcome = error.map { "refused: \($0.localizedDescription)" } ?? "kept in \(folder)"
                Task { @MainActor in
                    report("promise \(outcome)")
                    _ = try? await copy?.finished()
                    if let copy { report("temporary copy: \(copy.state)") }
                    NSPasteboard(name: board).releaseGlobally()
                }
            }
        }
    }

    /// Describes what Copy puts on the instance's pasteboard, each time it does.
    private static func watchCopies(_ handout: PhotoHandout) {
        guard UserDefaults.standard.string(forKey: "debugDragOutReport") != nil else { return }
        Task {
            var last = pasteboard.changeCount
            while true {
                try? await Task.sleep(for: .milliseconds(200))
                guard pasteboard.changeCount != last, pasteboard.types?.isEmpty == false else { continue }
                last = pasteboard.changeCount
                report("copied:\n" + describe(pasteboard, archive: handout.archiveRoots()))
            }
        }
    }

    private static func describe(_ board: NSPasteboard, archive: ArchiveRoots) -> String {
        (board.pasteboardItems ?? []).enumerated().map { index, item in
            var lines = ["item \(index)"]
            for type in item.types {
                let data = item.data(forType: type)
                let text = data.flatMap { $0.count < 2000 ? String(data: $0, encoding: .utf8) : nil }
                lines.append("  \(type.rawValue): \(data?.count ?? 0) bytes\(text.map { " " + $0.filter { !$0.isNewline } } ?? "")")
            }
            if let url = item.string(forType: .fileURL).flatMap(URL.init(string:)) {
                lines.append("  its path is in the archive: \(archive.root(containing: url) ?? "no")")
            }
            return lines.joined(separator: "\n")
        }.joined(separator: "\n")
    }

    static func report(_ text: String) {
        Log.app.notice("debug: \(text, privacy: .public)")
        guard let path = UserDefaults.standard.string(forKey: "debugDragOutReport") else { return }
        let old = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        try? (old + text + "\n").write(toFile: path, atomically: true, encoding: .utf8)
    }
}

/// The panel under the menu bar icon, without anyone clicking or typing:
///
///     -debugFinder 4 -debugFinderScript 'type red; key down; key right; wait; key escape' -debugFinderReport /tmp/pl/finder.txt
///
/// opens it that many seconds after launch, the way `photolib open finder` does, and then runs the
/// commands once it has photos, one a second (`-debugFinderEvery <seconds>`): `type <words>` types
/// them, `select <n>` picks the nth photo (from 0), `key …`, `click <x> <y>` and `drag <x> <y>` are
/// `-debugViewer`'s, in the panel. `icon` clicks the menu bar icon, `shortcut` does what the
/// shortcut does, `outside` presses the mouse somewhere in another app, `open` opens the panel
/// again, and `problem <n>` drops the nth photo into the import folder, to see it refused.
/// `source <library|photos>` looks there, `choose <favorites|notImported|exports|videos>` clicks one of
/// iCloud Photos' quick choices, `copy <n>` chooses Copy in the nth photo's menu, and `cancel` stops
/// what's downloading. `-finderSource photos` opens it on iCloud Photos, and `-debugPhotosAccess
/// <neverAsked|refused>` as if the app weren't allowed to read the library.
/// `-debugFinderSearch <words>` is `type` on its own.
///
/// The report has how long the panel took, and where things stand after each command.
///
/// `-debugPressFinderShortcut <seconds>` calls what the shortcut calls, that long after launch:
/// nothing can press a real one for a test. The `shortcut` log category says what came of it.
@MainActor
enum DebugFinder {
    private static var defaults: UserDefaults { .standard }

    /// SwiftUI's own delegate stands in front of the app's, so `NSApp` doesn't lead here.
    static weak var menuBar: MenuBarItem?
    static var isRequested: Bool { defaults.double(forKey: "debugFinder") > 0 }
    static var panel: FinderPanel? { NSApp.windows.lazy.compactMap { $0 as? FinderPanel }.first }

    static var pretendedAccess: PhotosFinderSource.Access? {
        switch defaults.string(forKey: "debugPhotosAccess") {
        case "neverAsked": .neverAsked
        case "refused": .refused
        default: nil
        }
    }

    /// How far a download is, once for every tenth of it.
    static func downloaded(_ name: String, _ fraction: Double) {
        let tenth = Int(fraction * 10)
        guard isRequested, tenths[name] != tenth else { return }
        tenths[name] = tenth
        report("downloading \(name): \(Int(fraction * 100)) %")
    }

    private static var tenths: [String: Int] = [:]

    static func pressIfRequested(_ press: @escaping @MainActor () -> Void) {
        let after = defaults.double(forKey: "debugPressFinderShortcut")
        guard after > 0 else { return }
        Task {
            try? await Task.sleep(for: .seconds(after))
            press()
            try? await Task.sleep(for: .seconds(2))
            Log.shortcut.notice("debug: \(state(of: nil), privacy: .public)")
        }
    }

    static func runIfRequested(_ app: AppModel) {
        guard DebugIsolation.isTestRun, isRequested else { return }
        let every = defaults.double(forKey: "debugFinderEvery")
        let commands = [defaults.string(forKey: "debugFinderSearch").map { "type \($0)" }, defaults.string(forKey: "debugFinderScript")]
            .compactMap { $0 }.joined(separator: ";").split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        DebugDragOut.runIfRequested(app.finder, handout: app.handout)
        Task {
            try? await Task.sleep(for: .seconds(defaults.double(forKey: "debugFinder")))
            report("before: \(state(of: app.finder))")
            app.showFinder()
            while app.finder.source.phase == .loading { try? await Task.sleep(for: .milliseconds(100)) }
            try? await Task.sleep(for: .seconds(2))
            report("opened: \(state(of: app.finder))")
            for command in commands {
                run(command, app)
                try? await Task.sleep(for: .seconds(every > 0 ? every : 1))
                report("\(command): \(state(of: app.finder))")
            }
        }
    }

    private static func run(_ command: String, _ app: AppModel) {
        let words = command.split(separator: " ")
        switch words.first {
        case "type": type(String(command.dropFirst(5)))
        case "select": if let n = words.last.flatMap({ Int($0) }), n < app.finder.source.list.count { app.finder.pick(app.finder.source.list.id(n)) }
        case "icon": app.menuBar?.click()
        case "shortcut": app.showFinder(toggling: true)
        case "open": app.showFinder()
        case "outside": panel?.pressed(in: nil, at: NSPoint(x: 5, y: 5))
        case "source": if let place = words.last.flatMap({ FinderPlace(rawValue: String($0)) }) { app.finder.show(place) }
        case "choose": if let choice = words.last { app.finder.toggle(choice: String(choice)) }
        case "copy": if let n = words.last.flatMap({ Int($0) }), n < app.finder.source.list.count { app.finder.copy(app.finder.source.list.id(n)) }
        case "cancel": app.handout.downloads.current.forEach { $0.cancel() }
        case "problem":
            guard let n = words.last.flatMap({ Int($0) }), n < app.finder.source.list.count else { return }
            let (source, id) = (app.finder.source, app.finder.source.list.id(n))
            Task {
                await source.prepare(id)
                guard let photo = try? source.handout(id) else { return }
                let promise = app.handout.promise(for: photo)
                let target = URL(filePath: app.settings.primaryRootPath, directoryHint: .isDirectory).appending(path: photo.name)
                // Kept until it's answered.
                nonisolated(unsafe) let kept = promise
                promise.delegate?.filePromiseProvider(promise, writePromiseTo: target) { _ in _ = kept }
            }
        default: DebugLibrary.runInWindow(words, panel)
        }
    }

    /// A letter at a time, as a keyboard does.
    private static func type(_ text: String) {
        guard let panel else { return }
        for letter in text {
            guard let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: panel.windowNumber, context: nil, characters: String(letter), charactersIgnoringModifiers: String(letter),
                isARepeat: false, keyCode: letter == " " ? 49 : 0
            ) else { continue }
            panel.sendEvent(event)
        }
    }

    static func state(of finder: FinderModel?) -> String {
        var parts = ["panel \(panel?.isVisible == true ? "up" : "away")"]
        if let panel, panel.isVisible {
            parts.append("has the keyboard: \(panel.isKeyWindow)")
            parts.append("first responder: \(panel.firstResponder is NSTextView ? "the search field" : "the grid")")
            parts.append("frame: \(NSStringFromRect(panel.frame))")
        }
        if let finder {
            parts.append("in \(finder.source.place.title): \(finder.source.phase)")
            parts.append("text “\(finder.text)”, chosen: \(finder.source.choices.filter(\.isOn).map(\.id).joined(separator: "+")), \(finder.source.list.count) photos, picked: \(finder.pickedIndex.map(String.init) ?? "none")")
        }
        parts.append("dock: \(NSApp.activationPolicy() == .regular ? "icon" : "no icon"), active: \(NSApp.isActive), in front: \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "nothing")")
        let windows = NSApp.windows.filter { $0.isVisible && $0.level == .normal && !($0 is NSPanel) }.map { $0.identifier?.rawValue ?? $0.title }
        parts.append("windows: \(windows.isEmpty ? "none" : windows.joined(separator: ", "))")
        return parts.joined(separator: "; ")
    }

    static func report(_ text: String) {
        Log.library.notice("debug: finder: \(text, privacy: .public)")
        guard let path = defaults.string(forKey: "debugFinderReport") else { return }
        let old = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        try? (old + text + "\n").write(toFile: path, atomically: true, encoding: .utf8)
    }
}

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

/// `-debugToggleClicks <n>` ⌘-clicks the newest asset in and out of the selection n times,
/// ten a second, once the library's read — with the inspector shown, then again with it
/// hidden — and logs how much of the main thread the clicks took. With `-debugSelectNewest
/// <count>`, it's what a click costs beside a selection that size. `-debugToggleClicksReport
/// <file>` writes it there too. Selecting changes nothing in Photos.
@MainActor
enum DebugPhotosClicks {
    static func runIfRequested(_ model: PhotosLibraryModel) {
        let defaults = UserDefaults.standard
        let count = defaults.integer(forKey: "debugToggleClicks")
        guard count > 0 else { return }
        let report = defaults.string(forKey: "debugToggleClicksReport")
        Task {
            var lines: [String] = []
            for shown in [true, false] {
                model.isInspectorShown = shown
                // Let the grid and the inspector settle first.
                try? await Task.sleep(for: .seconds(3))
                let cpu = threadCPUTime()
                for _ in 0..<count {
                    model.select(0, parts: [.main], mode: .toggle)
                    try? await Task.sleep(for: .milliseconds(100))
                }
                // The last click's redraw and reads.
                try? await Task.sleep(for: .milliseconds(500))
                let busy = (threadCPUTime() - cpu) * 1000
                lines.append(String(
                    format: "inspector %@: %d clicks beside %d picks, main thread busy %.1f ms a click",
                    shown ? "shown" : "hidden", count, model.picks.count, busy / Double(count)))
            }
            let summary = lines.joined(separator: "; ")
            Log.app.notice("debug: clicks: \(summary, privacy: .public)")
            if let report { try? summary.write(toFile: report, atomically: true, encoding: .utf8) }
        }
    }

    private static func threadCPUTime() -> Double {
        var time = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
        return Double(time.tv_sec) + Double(time.tv_nsec) / 1e9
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

/// Scrolls the window's grid down and back up at a steady speed and counts the frames that
/// came late, to measure scrolling without moving the pointer:
///
///     -debugAutoScroll 3000 -debugAutoScrollAfter 5 -debugAutoScrollFor 6 \
///     -debugAutoScrollRounds 2 -debugAutoScrollReport /tmp/pl/scroll.txt
///
/// Speed is in points a second; each round scrolls `-debugAutoScrollFor` seconds down, then
/// as long up. The display link only fires when the main thread is free, so a late frame is
/// the main thread being busy. The report — frames, hitches (a frame more than half a frame
/// late), hitch time per second scrolled, the longest frame — is logged in the `app`
/// category and, with `-debugAutoScrollReport`, written to that file. Run it under
/// Instruments' Time Profiler to see what the late frames were doing.
@MainActor
final class DebugAutoScroll: NSObject {
    private static var running: DebugAutoScroll?

    static func startIfRequested() {
        let defaults = UserDefaults.standard
        let speed = defaults.double(forKey: "debugAutoScroll")
        guard speed > 0 else { return }
        let after = defaults.double(forKey: "debugAutoScrollAfter")
        let duration = defaults.double(forKey: "debugAutoScrollFor")
        let rounds = max(defaults.integer(forKey: "debugAutoScrollRounds"), 1)
        let report = defaults.string(forKey: "debugAutoScrollReport")
        Task {
            try? await Task.sleep(for: .seconds(after > 0 ? after : 5))
            guard let scrollView = gridScrollView() else {
                Log.app.error("debug: auto-scroll found no scroll view")
                return
            }
            let scroller = DebugAutoScroll(scrollView: scrollView, speed: speed,
                                           legs: rounds * 2, duration: duration > 0 ? duration : 6, report: report)
            running = scroller
            scroller.start()
        }
    }

    /// The largest scroll view in the main window with somewhere to scroll to.
    private static func gridScrollView() -> NSScrollView? {
        func all(_ view: NSView) -> [NSScrollView] {
            (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(all)
        }
        guard let window = NSApp.windows.first(where: { $0.identifier?.rawValue == WindowPresenter.mainID }),
              let content = window.contentView
        else { return nil }
        return all(content)
            .filter { ($0.documentView?.frame.height ?? 0) > $0.contentView.bounds.height + 100 }
            .max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }

    private let scrollView: NSScrollView
    private let speed: Double
    private let legs: Int
    private let duration: Double
    private let report: String?
    private var link: CADisplayLink?
    /// Instead of the link, for a window that's covered: macOS doesn't run a display link
    /// for what isn't on screen. Frame times then mean nothing; the main thread's time does.
    private var timer: Timer?
    private var leg = 0
    private var legStarted: CFTimeInterval = 0
    private var last: CFTimeInterval = 0
    private var frameTime: CFTimeInterval = 1.0 / 60
    private var frames: [CFTimeInterval] = []
    /// The main thread's own CPU time when scrolling started: what it did, however busy the
    /// rest of the Mac was.
    private var cpuStarted: Double = 0

    private init(scrollView: NSScrollView, speed: Double, legs: Int, duration: Double, report: String?) {
        self.scrollView = scrollView
        self.speed = speed
        self.legs = legs
        self.duration = duration
        self.report = report
    }

    private func start() {
        let link = scrollView.displayLink(target: self, selector: #selector(tick))
        // Without this a ProMotion display's link runs at 60 Hz; a trackpad scrolls at 120.
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
        Task {
            try? await Task.sleep(for: .seconds(1))
            guard last == 0, self.link != nil else { return }
            Log.app.notice("debug: auto-scroll: the window isn't on screen, so it's scrolled by a timer")
            self.link?.invalidate()
            self.link = nil
            // Kept until `finish` invalidates it.
            let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { _ in
                MainActor.assumeIsolated { self.step(now: CACurrentMediaTime(), interval: 1.0 / 60) }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
    }

    @objc private func tick(_ link: CADisplayLink) {
        step(now: link.timestamp, interval: link.targetTimestamp - link.timestamp)
    }

    private func step(now: CFTimeInterval, interval: CFTimeInterval) {
        if interval > 0 { frameTime = interval }
        guard last > 0 else {
            last = now
            legStarted = now
            cpuStarted = Self.threadCPUTime()
            return
        }
        let elapsed = now - last
        last = now
        frames.append(elapsed)
        let clip = scrollView.contentView
        let flipped = scrollView.documentView?.isFlipped ?? true
        let down: Double = leg.isMultiple(of: 2) ? 1 : -1
        let height = scrollView.documentView?.frame.height ?? 0
        let maxY = max(0, height - clip.bounds.height)
        var y = clip.bounds.origin.y + (flipped ? 1 : -1) * down * speed * elapsed
        y = min(max(y, 0), maxY)
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: y))
        scrollView.reflectScrolledClipView(clip)
        if now - legStarted >= duration {
            leg += 1
            legStarted = now
            if leg >= legs { finish() }
        }
    }

    private func finish() {
        link?.invalidate()
        link = nil
        timer?.invalidate()
        timer = nil
        // A window that isn't frontmost gets its frames at 60 Hz even on a 120 Hz display,
        // while the link still says 120: the run's own quickest frames say what's on offer.
        let lengths = frames
        let sorted = lengths.sorted()
        let budget = sorted.isEmpty ? frameTime : max(frameTime, sorted[sorted.count / 10])
        let late = lengths.filter { $0 > budget * 1.5 }
        let hitchTime = late.reduce(0) { $0 + ($1 - budget) }
        let total = lengths.reduce(0, +)
        let cpu = Self.threadCPUTime() - cpuStarted
        let summary = String(
            format: "frames %d (%.0f fps), hitches %d, hitch time %.0f ms (%.1f ms/s), longest frame %.1f ms, frame budget %.1f ms, main thread busy %.0f ms/s",
            frames.count, total > 0 ? Double(frames.count) / total : 0, late.count, hitchTime * 1000,
            total > 0 ? hitchTime * 1000 / total : 0, (sorted.last ?? 0) * 1000, budget * 1000,
            total > 0 ? cpu * 1000 / total : 0)
        Log.app.notice("debug: auto-scroll: \(summary, privacy: .public)")
        if let report {
            let worst = sorted.reversed().prefix(10).map { String(format: "%.1f", $0 * 1000) }.joined(separator: " ")
            try? "\(summary)\nworst frames (ms): \(worst)\n".write(toFile: report, atomically: true, encoding: .utf8)
        }
        Self.running = nil
    }

    /// Seconds of CPU the calling thread has used.
    private static func threadCPUTime() -> Double {
        var time = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
        return Double(time.tv_sec) + Double(time.tv_nsec) / 1e9
    }
}

/// Writes PNGs of the app's own window on a timer, so a scripted run can be checked
/// without screen-recording permission and without capturing anything but this app:
///
///     -debugSnapshotDir /tmp/pl/shots -debugSnapshotEvery 2 -debugSnapshotCount 10
///
/// `-debugSnapshotScrollToEnd YES` scrolls the window to the bottom first, and
/// `-debugSnapshotScrollTo <0…1>` part of the way, for a row halfway down Settings.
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
        if let panel = DebugFinder.panel, panel.isVisible, let content = panel.contentView {
            write(content, to: URL(filePath: url.deletingPathExtension().path(percentEncoded: false) + "-finder.png"), on: .windowBackgroundColor)
        }
        guard let window = NSApp.windows
                .filter({ $0.isVisible && !($0 is NSPanel) && $0.level == .normal })
                .max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }),
              let view = window.contentView?.superview ?? window.contentView
        else { return }
        if UserDefaults.standard.bool(forKey: "debugSnapshotScrollToEnd") { scroll(view, to: 1) }
        if UserDefaults.standard.object(forKey: "debugSnapshotScrollTo") != nil {
            scroll(view, to: min(max(UserDefaults.standard.double(forKey: "debugSnapshotScrollTo"), 0), 1))
        }
        write(view, to: url)
        // A sheet is a window of its own.
        if let sheet = window.attachedSheet, let sheetView = sheet.contentView?.superview ?? sheet.contentView {
            write(sheetView, to: URL(filePath: url.deletingPathExtension().path(percentEncoded: false) + "-sheet.png"))
        }
    }

    /// How far down, from 0 to 1: Settings shows a third of itself at a time.
    private static func scroll(_ view: NSView, to part: Double) {
        if let scrollView = view as? NSScrollView, let document = scrollView.documentView {
            let end = max(0, document.bounds.height - scrollView.contentView.bounds.height)
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: end * (document.isFlipped ? part : 1 - part)))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
        view.subviews.forEach { scroll($0, to: part) }
    }

    private static func snapshotIcon(to url: URL) {
        guard let button = statusButtons().first else { return }
        write(button, to: url)
    }

    /// `background` stands in for a material, which isn't drawn.
    private static func write(_ view: NSView, to url: URL, on background: NSColor? = nil) {
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        if let background, let context = NSGraphicsContext(bitmapImageRep: bitmap) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            view.effectiveAppearance.performAsCurrentDrawingAppearance {
                background.setFill()
                view.bounds.fill(using: .destinationOver)
            }
            NSGraphicsContext.restoreGraphicsState()
        }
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
        // Opening the menu puts the panel away.
        if let panel = DebugFinder.panel, panel.isVisible {
            lines.append("panel: up")
        } else {
            lines.append("menu:")
            lines.append(menuItems() ?? "  (didn't open)")
        }
        try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    /// Opens the menu the way a right click on the icon does, reads it once SwiftUI has filled it
    /// in, and closes it.
    private static func menuItems() -> String? {
        guard let menuBar = DebugFinder.menuBar else { return nil }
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
        menuBar.showMenu()   // returns once the timer has closed the menu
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