import AppKit
import SwiftUI
import WrenKit

/// The web's one-key shortcuts (j, k, e, c, g then i, ...) in the main window. One local key-down monitor, installed
/// once; a key it doesn't take goes on unchanged, so the list's own keys (arrows, type-select) still work.
@MainActor
final class KeyShortcuts {
    static let shared = KeyShortcuts()

    weak var window: NSWindow?
    var store: MailStore?
    var openWindow: OpenWindowAction?
    private var monitor: Any?
    /// When "g" was pressed, while the letter after it is still wanted.
    private var goPressed: Date?
    /// The row j and k moved to, which x selects or deselects.
    private var cursor: String?

    static var isOn: Bool { UserDefaults.standard.object(forKey: "keyboardShortcuts") as? Bool ?? true }

    func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated { self.handle(event) ? nil : event }
        }
    }

    /// Whether the key was taken.
    private func handle(_ event: NSEvent) -> Bool {
        guard Self.isOn, let store, store.phase == .signedIn, let window, event.window === window, window.isKeyWindow,
              window.attachedSheet == nil, !store.showingShortcuts else { return false }
        let flags = event.modifierFlags
        guard Shortcuts.isOneKey(command: flags.contains(.command), control: flags.contains(.control), option: flags.contains(.option)),
              !flags.contains(.function) || event.keyCode == 36 || event.keyCode == 76 else { return false }
        // Not while typing: the search field's editor is an NSTextView.
        if let responder = window.firstResponder, responder is NSText || responder is NSTextField { return false }
        guard let key = event.characters, key.count == 1 else { return false }

        if let goPressed {
            self.goPressed = nil
            if Date().timeIntervalSince(goPressed) <= Shortcuts.goTimeout, let target = Shortcuts.goTargets[key] {
                go(to: target, store)
                return true
            }
        }
        // Return opens; the rest are the letters. Holding a key down repeats only j and k.
        if event.isARepeat, key != "j", key != "k" { return false }
        if key == "g" {
            goPressed = Date()
            return true
        }
        return act(key, store)
    }

    private func go(to target: String, _ store: MailStore) {
        if let view = MailView(id: target) { store.select(view: view) } else { store.select(role: target) }
    }

    /// The row j and k start from.
    private func current(_ store: MailStore) -> Int? {
        let ids = store.conversations.map(\.id)
        if let cursor, let i = ids.firstIndex(of: cursor), store.selectedThreads.isEmpty || store.selectedThreads.contains(cursor) { return i }
        return ids.firstIndex { store.selectedThreads.contains($0) }
    }

    private func step(_ by: Int, _ store: MailStore) {
        let rows = store.conversations
        guard !rows.isEmpty else { return }
        let next = current(store).map { min(max($0 + by, 0), rows.count - 1) } ?? (by > 0 ? 0 : rows.count - 1)
        cursor = rows[next].id
        store.selectedThreads = [rows[next].id]
    }

    private func act(_ key: String, _ store: MailStore) -> Bool {
        let ids = store.selectedThreads
        let role = store.currentRole ?? ""
        func run(_ work: @escaping (MailStore, Set<String>) async -> Void) -> Bool {
            guard !ids.isEmpty else { return false }
            Task { await work(store, ids) }
            return true
        }
        func compose(_ draft: Draft?) -> Bool {
            guard let draft, let openWindow else { return false }
            openWindow(id: "compose", value: draft)
            return true
        }
        switch key {
        case "j": step(1, store); return true
        case "k": step(-1, store); return true
        case "o", "\r", "\u{3}":
            guard let i = current(store).map({ store.conversations[$0].id }) ?? ids.first else { return false }
            store.openInWindow(i)
            return true
        case "x":
            guard let i = current(store) else { return false }
            let id = store.conversations[i].id
            cursor = id
            if store.selectedThreads.contains(id) { store.selectedThreads.remove(id) } else { store.selectedThreads.insert(id) }
            return true
        case "s": return run { await $0.toggleStar($1) }
        case "e":
            guard !["archive", "drafts", "sent", "scheduled"].contains(role) else { return false }
            return run { await $0.archive($1) }
        case "#":
            guard store.selectedView != .scheduled else { return false }
            return run { await $0.trash($1) }
        case "!":
            guard !["drafts", "sent", "scheduled"].contains(role) else { return false }
            return run { await $0.junk($1) }
        case "I": return run { await $0.setRead($1, true) }
        case "U": return run { await $0.setRead($1, false) }
        case "r": return store.canReply && compose(store.replyDraft(all: false))
        case "a": return store.canReply && compose(store.replyDraft(all: true))
        case "f": return store.canReply && compose(store.forwardDraft())
        case "c": return compose(store.newDraft())
        case "/":
            guard #available(macOS 15, *) else { return false }
            store.searchFocusRequests += 1
            return true
        case "?":
            store.showingShortcuts = true
            return true
        default: return false
        }
    }
}

/// Gives the shortcuts their window (this one) and what they act on, and has "/" focus the toolbar's search field.
struct KeyShortcutsHost: ViewModifier {
    @Environment(MailStore.self) private var store
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content
            .background(WindowReader { window in
                let keys = KeyShortcuts.shared
                keys.window = window
                keys.store = store
                keys.openWindow = openWindow
                keys.install()
            })
            .modifier(SearchFocusHost())
            .sheet(isPresented: Bindable(store).showingShortcuts) { ShortcutsSheet() }
    }
}

/// The window a view is in, once it has one.
private struct WindowReader: NSViewRepresentable {
    let found: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async { if let window = view.window { found(window) } }
    }
}

/// "/" moves to the search field. `searchFocused` is new in macOS 15; on 14 "/" is left out (and the sheet says so).
private struct SearchFocusHost: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15, *) { content.modifier(SearchFocus()) } else { content }
    }
}

@available(macOS 15, *)
private struct SearchFocus: ViewModifier {
    @Environment(MailStore.self) private var store
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            .searchFocused($focused)
            .onChange(of: store.searchFocusRequests) { focused = true }
    }
}
