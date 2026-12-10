import AppKit
import CoreSpotlight
import SwiftUI
import UserNotifications
import WrenKit

@main
struct WrenApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store = MailStore.shared
    @State private var updates = Updates.shared

    var body: some Scene {
        Window("Wren", id: "main") {
            RootView()
                .environment(store)
        }
        .defaultSize(width: 1100, height: 700)
        .commands {
            // View → Show/Hide Sidebar, Hide Toolbar and Customize Toolbar…, as in Mail.
            SidebarCommands()
            ToolbarCommands()
            MailCommands(store: store)
            ListViewCommands(store: store)
            FormatCommands()
            UpdateCommands(updates: updates)
        }
        // Links and files are the app delegate's: SwiftUI would otherwise rebuild this window for each one.
        .handlesExternalEvents(matching: [])

        WindowGroup("Conversation", id: "conversation", for: OpenConversation.self) { $conversation in
            ConversationWindow(value: $conversation)
                .environment(store)
        }
        .defaultSize(width: 760, height: 640)
        .handlesExternalEvents(matching: [])

        WindowGroup("Source", id: "source", for: RawSourceKey.self) { $key in
            RawSourceWindow(value: $key)
                .environment(store)
        }
        .defaultSize(width: 720, height: 560)
        .handlesExternalEvents(matching: [])

        WindowGroup("New Message", id: "compose", for: Draft.self) { $draft in
            ComposeView(value: $draft)
                .environment(store)
        }
        // Wide enough for every toolbar button, Send included (at 640 Send went into the toolbar's » menu).
        .defaultSize(width: 760, height: 600)
        // mailto: links go to the app delegate, which fills in the message; never a blank window from here.
        .handlesExternalEvents(matching: [])

        Settings {
            SettingsView()
                .environment(store)
        }

        // Opened from Wren → Admin Panel… (only for admins and helpdesk staff), so not listed in the Window menu.
        Window("Admin Panel", id: "admin") {
            AdminWindow()
                .environment(store)
        }
        .defaultSize(width: 1080, height: 700)
        .commandsRemoved()
        .handlesExternalEvents(matching: [])

        PageWindows(store: store)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // Before launch ends, so the click on a notification that launched Wren arrives here.
        UNUserNotificationCenter.current().delegate = self
        UNUserNotificationCenter.current().setNotificationCategories([MailStore.newMail])
    }

    /// mailto: links from other apps, and files to send (Wren is registered for both in Info.plist; the Share
    /// extension opens them here too).
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme?.lowercased() == "mailto" { MailStore.shared.openMailto(url) }
        let files = urls.filter(\.isFileURL)
        if !files.isEmpty { MailStore.shared.openFiles(files) }
    }

    /// A new-mail notification: clicking it opens the conversation; its buttons archive, mark read or reply.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        guard let login = info["login"] as? String, let account = info["account"] as? String, let mailbox = info["mailbox"] as? String,
              let thread = info["thread"] as? String else { return }
        let action = response.actionIdentifier
        let text = (response as? UNTextInputNotificationResponse)?.userText
        await MailStore.shared.notificationAction(action, thread: thread, in: MailboxRef(login: login, account: account, mailbox: mailbox), reply: text)
    }
}

struct RootView: View {
    @Environment(MailStore.self) private var store
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Group {
            switch store.phase {
            case .starting: ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .signedOut: SignInView()
            case .signedIn: MainView()
            }
        }
        .onAppear {
            store.openWindow = openWindow
            store.restore()
        }
        // And if one comes here anyway, this window takes it as it is (without these SwiftUI rebuilt it for each
        // mailto: link, losing its size and selection).
        .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
        .onContinueUserActivity(CSSearchableItemActionType) { activity in
            guard let id = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String else { return }
            Task { await store.showFound(id) }
        }
        #if DEBUG
        .modifier(Demo())
        #endif
    }
}

/// View → Bigger, Smaller and Actual Size: the text of messages in the reader and conversation windows, remembered.
struct ReaderTextSize: View {
    static let key = "readerTextSize"
    static let sizes: [Double] = [0.8, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2]
    @AppStorage(key) private var size = 1.0

    var body: some View {
        Divider()
        Button("Bigger") { step(1) }
            .keyboardShortcut("+")
            .disabled(size >= Self.sizes.last!)
        Button("Smaller") { step(-1) }
            .keyboardShortcut("-")
            .disabled(size <= Self.sizes.first!)
        Button("Actual Size") { size = 1 }
            .keyboardShortcut("0")
            .disabled(size == 1)
    }

    private func step(_ by: Int) {
        let at = Self.sizes.firstIndex { $0 >= size } ?? Self.sizes.count - 1
        size = Self.sizes[min(max(at + by, 0), Self.sizes.count - 1)]
    }
}

/// File → Print… (⌘P): the conversation in the focused window.
struct PrintCommand: View {
    let store: MailStore
    @FocusedValue(\.printable) private var printable

    var body: some View {
        Button("Print…") { if let printable { Printer.print(printable.emails, decrypted: store.decrypted) } }
            .keyboardShortcut("p")
            .disabled(printable == nil)
    }
}

struct MailCommands: Commands {
    let store: MailStore
    @Environment(\.openWindow) private var openWindow

    private var selection: Set<String> { store.selectedThreads }
    private var signedIn: Bool { store.phase == .signedIn }

    private func act(_ action: @escaping (MailStore, Set<String>) async -> Void) {
        let ids = selection
        Task { await action(store, ids) }
    }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Message") { if let d = store.newDraft() { openWindow(id: "compose", value: d) } }
                .keyboardShortcut("n")
                .disabled(!signedIn)
            Button("Open in New Window") { if let id = selection.first { store.openInWindow(id) } }
                .keyboardShortcut("o")
                .disabled(selection.count != 1)
            Divider()
            AttachmentCommands()
            Divider()
            Button("Import Mail…") { store.beginImport() }
                .disabled(!signedIn)
            Button("Export All Mail…") { store.beginExportAll() }
                .disabled(!signedIn)
        }
        CommandGroup(after: .appSettings) {
            if store.logins.contains(where: { $0.adminRole != nil }) {
                Button("Admin Panel…") { openWindow(id: "admin") }
                    .keyboardShortcut("a", modifiers: [.command, .option])
            }
        }
        // The web's other pages, each a window of its own.
        CommandGroup(before: .windowList) { PageWindowItems(store: store) }
        CommandGroup(replacing: .printItem) { PrintCommand(store: store) }
        CommandGroup(after: .help) {
            Button("Keyboard Shortcuts…") {
                store.showingShortcuts = true
                openWindow(id: "main")
                NSApp.activate()
            }
            .disabled(!signedIn)
        }
        CommandGroup(after: .toolbar) { ReaderTextSize() }
        CommandMenu("Mailbox") {
            Button("Get New Mail") { Task { await store.refresh() } }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(!signedIn)
            Divider()
            // Which loaded rows to select, as the web's Select menu.
            Menu("Select") {
                ForEach(RowChoice.allCases, id: \.self) { choice in
                    Button(choice.title) { store.select(choice) }
                }
            }
            .disabled(!signedIn || store.conversations.isEmpty)
            Button(store.unreadOnly ? "Show All Messages" : "Show Unread Only") { Task { await store.toggleUnreadOnly() } }
                .keyboardShortcut("l")
                .disabled(!signedIn)
            Button("Mark All as Read") {
                if let ref = store.selectedMailbox { Task { await store.markAllRead(in: ref) } }
            }
            .disabled(!signedIn || (store.mailbox(store.selectedMailbox)?.unreadEmails ?? 0) == 0)
            Button("New Label…") {
                if let ref = store.selectedMailbox, ref != .allInboxes { store.labelEditor = LabelEdit(login: ref.login, account: ref.account) }
                else if let ref = store.inboxes.first { store.labelEditor = LabelEdit(login: ref.login, account: ref.account) }
            }
            .disabled(!signedIn)
            Button("Export Mailbox…") { store.beginExport() }
                .disabled(!signedIn || !store.canExport(store.selectedMailbox))
            Divider()
            // The Scheduled view, where its rows can be stopped or opened to change.
            Button("Scheduled Messages") { store.showScheduled() }
                .disabled(!signedIn)
        }
        CommandMenu("Message") {
            Button("Reply") { if let d = store.replyDraft(all: false) { openWindow(id: "compose", value: d) } }
                .keyboardShortcut("r")
                .disabled(!store.canReply)
            Button("Reply All") { if let d = store.replyDraft(all: true) { openWindow(id: "compose", value: d) } }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(!store.canReply)
            Button("Forward") { if let d = store.forwardDraft() { openWindow(id: "compose", value: d) } }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .disabled(!store.canReply)
            Button("Forward as Attachment") {
                Task { if let d = await store.forwardAttachedDraft() { openWindow(id: "compose", value: d) } }
            }
                .disabled(!store.canReply || store.replyTarget?.blobId == nil)
            Button("Add Sender to Contacts") {
                if let email = store.replyTarget {
                    // Added (or already there): the Contacts window shows them; otherwise what went wrong.
                    Task { if await store.reportAddingSender(of: email) { openWindow(id: "contacts") } }
                }
            }
            .disabled(!store.canReply || !(store.replyTarget.map { store.canAddSender(of: $0) } ?? false))
            Button("Raw Source") { if let key = store.sourceKey() { openWindow(id: "source", value: key) } }
                .keyboardShortcut("u", modifiers: [.command, .option])
                .disabled(!store.canReply || store.replyTarget?.blobId == nil)
            Divider()
            Button("Archive") { act { await $0.archive($1) } }
                .keyboardShortcut("a", modifiers: [.command, .control])
                .disabled(selection.isEmpty || ["archive", "drafts", "sent", "scheduled"].contains(store.currentRole ?? ""))
            Button("Move to Inbox") { act { await $0.moveToInbox($1) } }
                .disabled(selection.isEmpty || !store.offersMoveToInbox)
            Menu("Move to") {
                ForEach(store.moveTargets, id: \.self) { target in
                    Button(MailStore.folderName(target)) { act { await $0.move($1, toFolder: target) } }
                }
            }
            .disabled(selection.isEmpty || store.moveTargets.isEmpty)
            Button(store.lastMoveFolder.map { "Move Again to \(MailStore.folderName($0))" } ?? "Move Again") {
                if let folder = store.lastMoveFolder { act { await $0.move($1, toFolder: folder) } }
            }
            .keyboardShortcut("m", modifiers: [.command, .control])
            .disabled(selection.isEmpty || !store.moveTargets.contains(store.lastMoveFolder ?? ""))
            Button(store.deletesForever ? "Delete Forever…" : "Move to Trash") { act { await $0.trash($1) } }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(selection.isEmpty || store.selectedView == .scheduled)
            Button(store.currentRole == "junk" ? "Not Junk" : "Move to Junk") { act { await $0.junk($1) } }
                .keyboardShortcut("j", modifiers: [.command, .shift])
                .disabled(selection.isEmpty || ["drafts", "sent", "scheduled"].contains(store.currentRole ?? ""))
            Divider()
            Button("Mark as Read") { act { await $0.setRead($1, true) } }
                .disabled(selection.isEmpty)
            Button("Mark as Unread") { act { await $0.setRead($1, false) } }
                .keyboardShortcut("u", modifiers: [.command, .shift])
                .disabled(selection.isEmpty)
            Button(store.selectionIsStarred ? "Remove Star" : "Add Star") { act { await $0.toggleStar($1) } }
                .keyboardShortcut("l", modifiers: [.command, .shift])
                .disabled(selection.isEmpty)
            Button(store.selectionIsImportant ? "Mark as Not Important" : "Mark as Important") { act { await $0.toggleImportant($1) } }
                .disabled(selection.isEmpty)
            Menu("Snooze") { SnoozeChoices(store: store, ids: selection) }
            .disabled(selection.isEmpty || !store.canSnooze(selection))
            ThreadActionItems(store: store, ids: selection)
        }
    }
}
