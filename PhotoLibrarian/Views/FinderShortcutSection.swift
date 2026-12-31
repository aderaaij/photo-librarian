import AppKit
import PhotoLibrarianCore
import SwiftUI

/// Settings › General: the shortcut that brings up the place to find a photo, from any app.
struct FinderShortcutSection: View {
    let model: FinderShortcutModel
    /// Why the last combination pressed wasn't taken over.
    @State private var refusal: String?
    /// The one that was in use before it was switched off, for switching it on again.
    @State private var last: KeyShortcut?

    var body: some View {
        Section {
            Toggle("Find a photo from any app", isOn: Binding(
                get: { model.shortcut != nil },
                set: { change(to: $0 ? last ?? .findPhoto : nil) }
            ))
            if let shortcut = model.shortcut {
                LabeledContent("Shortcut") {
                    ShortcutRecorder(model: model, shortcut: shortcut, refusal: $refusal) { change(to: $0) }
                }
            }
            if let problem {
                Label {
                    Text(problem)
                        .textSelection(.enabled)
                } icon: {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.orange)
                }
                .font(.callout)
            }
        } header: {
            Text("Finding Photos")
        } footer: {
            Text("Opens the panel under the menu bar icon, ready to type in, whatever app you're in; pressed again, it puts it away. To change the shortcut, click it and press another, with ⌘ or ⌃ in it.")
        }
        .disabled(!model.canChange)
        .onAppear { model.tryAgain() }
    }

    private var problem: String? {
        if let refusal { return refusal }
        if case .failed(let message) = model.status, !model.isRecording { return message }
        return nil
    }

    private func change(to shortcut: KeyShortcut?) {
        let before = model.shortcut
        do {
            try model.change(to: shortcut)
            refusal = nil
            if shortcut == nil { last = before }
        } catch {
            refusal = error.localizedDescription
        }
    }
}

/// The shortcut on a button. Clicked, it waits for a new one: the next combination pressed is
/// it, and Escape, another click or turning to another window keeps the old one.
private struct ShortcutRecorder: View {
    let model: FinderShortcutModel
    let shortcut: KeyShortcut
    @Binding var refusal: String?
    let onRecord: (KeyShortcut) -> Void

    @State private var monitor: Any?
    /// The modifiers held down so far, to show as they're pressed.
    @State private var held: KeyShortcut.Modifiers = []

    var body: some View {
        Button {
            model.isRecording ? stop() : start()
        } label: {
            Text(title)
                .monospacedDigit()
                .frame(minWidth: 110)
        }
        .accessibilityLabel("Shortcut, \(shortcut.display)")
        .accessibilityHint("Click, then press a new combination. Escape cancels.")
        .onDisappear { stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in stop() }
    }

    private var title: String {
        guard model.isRecording else { return shortcut.display }
        return held.isEmpty ? "Press a Shortcut…" : held.symbols + "…"
    }

    private func start() {
        refusal = nil
        held = []
        model.beginRecording()
        // Ahead of the menus, so ⌘W is heard here rather than closing the window.
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { event in
            heard(event)
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        held = []
        model.endRecording()
    }

    private func heard(_ event: NSEvent) {
        let modifiers = KeyShortcut.Modifiers(event.modifierFlags)
        guard event.type == .keyDown else {
            held = modifiers
            return
        }
        if modifiers.isEmpty, event.keyCode == 53 {
            refusal = nil
            stop()
            return
        }
        do throws(KeyShortcut.Problem) {
            let shortcut = try KeyShortcut(keyCode: event.keyCode, modifiers: modifiers)
            stop()
            onRecord(shortcut)
        } catch {
            // Still listening: the next one may do.
            refusal = error == .needsCommandOrControl ? error.localizedDescription : "That key can't be used for a shortcut."
        }
    }
}
