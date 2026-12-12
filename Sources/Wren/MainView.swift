import SwiftUI
import WrenKit

/// Mailboxes, conversations and the reader, side by side, as in Mail.
struct MainView: View {
    @Environment(MailStore.self) private var store
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        @Bindable var store = store
        NavigationSplitView {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 320)
        } content: {
            ConversationList()
                .navigationSplitViewColumnWidth(min: 300, ideal: 360, max: 560)
        } detail: {
            ReaderPane()
        }
        .searchable(text: $store.search, placement: .toolbar, prompt: "Search")
        .searchScopes($store.searchScope) {
            Text("All Mailboxes").tag(MailStore.SearchScope.everywhere)
            Text(store.mailbox(store.selectedMailbox)?.name ?? "This Mailbox").tag(MailStore.SearchScope.mailbox)
        }
        .onAppear { store.undoManager = undoManager }
        .modifier(KeyShortcutsHost())
        .sheet(item: $store.labelEditor) { LabelSheet(edit: $0) }
        .sheet(item: $store.mailTransfer) { TransferSheet(transfer: $0) }
        .confirmationDialog(
            "Delete the label “\(store.mailbox(store.confirmingDeleteLabel)?.name ?? "")”?",
            isPresented: Binding(get: { store.confirmingDeleteLabel != nil }, set: { if !$0 { store.confirmingDeleteLabel = nil } }),
            titleVisibility: .visible,
            presenting: store.confirmingDeleteLabel
        ) { ref in
            Button("Delete Label", role: .destructive) { Task { await store.deleteLabel(ref) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Its mail stays where it is; only the label comes off.")
        }
        .sheet(isPresented: $store.showingScheduled) { ScheduledView() }
        .modifier(SnoozePicker())
        .modifier(ThreadActionSheets())
        .alert("Something went wrong", isPresented: Binding(get: { store.alert != nil }, set: { if !$0 { store.alert = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(store.alert ?? "")
        }
        .confirmationDialog(
            deleteTitle,
            isPresented: Binding(get: { store.confirmingDelete != nil }, set: { if !$0 { store.confirmingDelete = nil } }),
            titleVisibility: .visible,
            presenting: store.confirmingDelete
        ) { ids in
            Button("Delete Forever", role: .destructive) { Task { await store.deleteForever(ids) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("You can’t undo this.")
        }
        .confirmationDialog(
            "Delete everything in \(store.mailbox(store.confirmingEmpty)?.name ?? "this mailbox") forever?",
            isPresented: Binding(get: { store.confirmingEmpty != nil }, set: { if !$0 { store.confirmingEmpty = nil } }),
            titleVisibility: .visible,
            presenting: store.confirmingEmpty
        ) { ref in
            Button("Delete Forever", role: .destructive) { Task { await store.empty(ref) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("You can’t undo this.")
        }
    }

    /// Delete Forever's question: for every conversation the list finds, after "Select all", it says how many.
    private var deleteTitle: String {
        store.deletingAll ? "Delete all \(store.total.formatted()) conversations forever?" : "Delete these conversations forever?"
    }
}

struct Sidebar: View {
    @Environment(MailStore.self) private var store
    @Environment(\.openWindow) private var openWindow

    private let state = SidebarState.shared
    /// The last selection came from a Favorites row (see SidebarItem).
    @State private var fromFavorites = false
    @State private var showingOutbox = false

    /// The list selects SidebarItems; this maps them to and from the store's MailboxRef.
    private var selection: Binding<SidebarItem?> {
        Binding(
            get: {
                guard let ref = store.selectedMailbox else { return nil }
                let favorite = state.isFavorite(ref, store) && (ref == .allInboxes || fromFavorites)
                return SidebarItem(ref: ref, favorite: favorite)
            },
            set: { item in
                fromFavorites = item?.favorite ?? false
                store.selectedMailbox = item?.ref
            }
        )
    }

    var body: some View {
        let several = store.logins.count > 1
        List(selection: selection) {
            favoritesSection
            ForEach(store.logins) { login in
                ForEach(login.accounts) { account in
                    let boxes = login.mailboxes[account.id] ?? []
                    // Your own mail is "Mailboxes" with one sign-in, and the address with several; shared mailboxes go by their name.
                    let title = account.isPersonal ? (several ? login.username : "Mailboxes") : account.name
                    Section(isExpanded: state.binding("account \(login.id) \(account.id)")) {
                        // The folders with the web's views among them (Starred, Important, All Mail, Scheduled).
                        ForEach(store.sidebar(login, account: account)) { box in
                            let ref = MailboxRef(login: login.id, account: account.id, mailbox: box.id)
                            MailboxRow(mailbox: box).tag(SidebarItem(ref: ref, favorite: false))
                                .contextMenu { MailboxActions(ref: ref) }
                                .modifier(DropConversations(ref: ref))
                        }
                    } header: {
                        Text(title)
                    }
                    let labels = boxes.filter { $0.role == nil }
                    if !labels.isEmpty {
                        Section(isExpanded: state.binding("labels \(login.id) \(account.id)")) {
                            ForEach(labels) { box in
                                let ref = MailboxRef(login: login.id, account: account.id, mailbox: box.id)
                                MailboxRow(mailbox: box).tag(SidebarItem(ref: ref, favorite: false))
                                    .contextMenu { MailboxActions(ref: ref) }
                                    .modifier(DropConversations(ref: ref))
                            }
                        } header: {
                            Text(account.isPersonal && !several ? "Labels" : "\(title) Labels")
                        }
                    }
                }
            }
            Button {
                showingOutbox = true
            } label: {
                Label("Outbox", systemImage: "tray.and.arrow.up")
            }
            .buttonStyle(.plain)
            SavedSearchesSection()
        }
        .listStyle(.sidebar)
        .sheet(isPresented: $showingOutbox) { OutboxView() }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 0) {
                if let pending = store.pendingSend { UndoSendBar(pending: pending) }
                notesView
                SidebarStatusLine()
                adminButton
            }
            // The list scrolls under it: without a background its last rows showed through the text.
            .background(.bar)
        }
    }

    /// Favorites at the top: mailboxes picked for quick reach. Each row selects the same MailboxRef as the mailbox's own row.
    @ViewBuilder
    private var favoritesSection: some View {
        let favorites = state.favorites(store)
        if !favorites.isEmpty {
            Section(isExpanded: state.binding("favorites")) {
                ForEach(favorites, id: \.self) { ref in
                    if let box = store.mailbox(ref) {
                        MailboxRow(mailbox: box).tag(SidebarItem(ref: ref, favorite: true))
                            .contextMenu { MailboxActions(ref: ref) }
                            .modifier(DropConversations(ref: ref))
                    }
                }
            } header: {
                Text("Favorites")
            }
        }
    }

    /// For admins and helpdesk staff: the admin panel, which asks them to confirm it's them first.
    @ViewBuilder
    private var adminButton: some View {
        if let admin = store.logins.first(where: { $0.adminRole != nil }) {
            Button {
                AdminPanel.shared.show(admin)
                openWindow(id: "admin")
            } label: {
                Label(admin.adminRole == "helpdesk" ? "Helpdesk" : "Admin Panel", systemImage: "lock.shield")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.borderless)
            .font(.callout)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .help("Manage people, invitations and the mail queue (⌥⌘A). You confirm it’s you first.")
        }
    }

    @ViewBuilder
    private var notesView: some View {
        if !notes.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(notes, id: \.text) { note in
                    Label(note.text, systemImage: note.icon)
                        .lineLimit(3)
                        .help(note.help)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
        }
    }

    private struct Note {
        var text: String
        var icon: String
        var help: String
    }

    /// Connection problems, and storage near the limit (where new mail starts bouncing), for each sign-in.
    private var notes: [Note] {
        store.logins.flatMap { login -> [Note] in
            let who = store.logins.count > 1 ? "\(login.username): " : ""
            var notes: [Note] = []
            if let problem = login.problem ?? login.pushConnection.problem { notes.append(Note(text: who + problem, icon: "exclamationmark.triangle", help: problem)) }
            let waiting = store.queuedCount(login)
            if waiting > 0 {
                notes.append(Note(text: who + (waiting == 1 ? "1 change" : "\(waiting) changes") + " waiting for the connection", icon: "arrow.triangle.2.circlepath",
                                  help: "What you did offline is sent to Wren when it can be reached again."))
            }
            // Messages sent offline, as on the web.
            let unsent = store.outbox.count(login.id)
            if unsent > 0 {
                notes.append(Note(text: who + (unsent == 1 ? "1 message is" : "\(unsent) messages are") + " waiting to send", icon: "paperplane",
                                  help: store.outbox.problem(login.id) ?? "Sent as soon as Wren can be reached again."))
            }
            if let quota = login.quota, quota.fraction >= 0.9 {
                let full = quota.fraction.formatted(.percent.precision(.fractionLength(0)))
                notes.append(Note(text: who + "Storage is \(full) full. Delete large messages to keep getting mail.", icon: "externaldrive.badge.exclamationmark", help: storageText(quota)))
            }
            return notes
        }
    }
}

/// A message that was just sent, held for a few seconds: Undo stops it and opens it again.
struct UndoSendBar: View {
    let pending: PendingSend
    @Environment(MailStore.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Label("Sending", systemImage: "paperplane")
                    .fixedSize()
                Spacer(minLength: 4)
                // Keep the countdown readable even at the sidebar's minimum width.
                Text(timerInterval: Date.now...max(Date.now, pending.until), countsDown: true)
                    .monospacedDigit()
                    // Sized to its text, so it isn't cut off at larger text sizes.
                    .fixedSize()
            }
            HStack(spacing: 8) {
                Text(pending.draft.subject.isEmpty ? "No Subject" : pending.draft.subject)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(pending.draft.subject.isEmpty ? "No Subject" : pending.draft.subject)
                Spacer(minLength: 0)
                if store.canSendNow(pending) {
                    Button("Send Now") { Task { await store.sendNow(pending) } }
                        .controlSize(.small)
                        .fixedSize()
                }
                Button("Undo") { Task { await store.undoSend(pending) } }
                    .controlSize(.small)
                    .fixedSize()
            }
        }
        .font(.callout)
        .padding(10)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
        .padding(8)
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "Undo Send") { Task { await store.undoSend(pending) } }
    }
}

/// Conversations dragged from the list onto a sidebar mailbox: moved there, or labelled.
struct DropConversations: ViewModifier {
    let ref: MailboxRef
    @Environment(MailStore.self) private var store
    @State private var targeted = false

    func body(content: Content) -> some View {
        content
            .dropDestination(for: String.self) { items, _ in
                let ids = MailStore.dropped(items)
                guard !ids.isEmpty, store.canDrop(on: ref) else { return false }
                Task { await store.drop(ids, on: ref) }
                return true
            } isTargeted: { targeted = $0 && store.canDrop(on: ref) }
            .listRowBackground(targeted ? RoundedRectangle(cornerRadius: 5).fill(Color.accentColor.opacity(0.25)) : nil)
    }
}

/// Naming a new label, or renaming one.
struct LabelSheet: View {
    let edit: LabelEdit
    @Environment(MailStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var working = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(edit.label == nil ? "New Label" : "Rename Label").font(.headline)
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .onSubmit(save)
            if let error {
                Text(error).font(.callout).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(edit.label == nil ? "Create" : "Rename", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(working || name.trimmingCharacters(in: .whitespaces).isEmpty || name == edit.name)
            }
        }
        .padding(20)
        .frame(width: 320)
        .onAppear { name = edit.name }
    }

    private func save() {
        guard !working, !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        working = true
        error = nil
        Task {
            do {
                try await store.saveLabel(edit, name: name)
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
            working = false
        }
    }
}

/// What a mailbox's right-click menu offers.
struct MailboxActions: View {
    let ref: MailboxRef
    @Environment(MailStore.self) private var store

    var body: some View {
        let box = store.mailbox(ref)
        if SidebarState.shared.isFavorite(ref, store) {
            Button("Remove from Favorites") { SidebarState.shared.remove(ref, store) }
        } else {
            Button("Add to Favorites") { SidebarState.shared.add(ref, store) }
        }
        Divider()
        Button("Mark All as Read") { Task { await store.markAllRead(in: ref) } }
            .disabled((box?.unreadEmails ?? 0) == 0)
        if ref != .allInboxes, let role = box?.role, role == "trash" || role == "junk" {
            Divider()
            Button(role == "trash" ? "Empty Trash…" : "Empty Junk…") { store.confirmingEmpty = ref }
                .disabled((box?.totalEmails ?? 0) == 0)
        }
        if ref != .allInboxes {
            Divider()
            Button("New Label…") { store.labelEditor = LabelEdit(login: ref.login, account: ref.account) }
            Button("Export Mailbox…") { store.beginExport(ref) }.disabled(!store.canExport(ref))
            if let box, box.role == nil {
                Button("Rename Label…") { store.labelEditor = LabelEdit(login: ref.login, account: ref.account, label: box.id, name: box.name) }
                Button("Delete Label…") { store.confirmingDeleteLabel = ref }
                if store.offersLabelColor(ref) { LabelColorMenu(ref: ref, current: box.color) }
            }
        }
    }
}

struct MailboxRow: View {
    let mailbox: Mailbox

    var body: some View {
        // The web's counts: unread conversations, all of them in Snoozed and Scheduled, the messages in Drafts (see sidebarCount).
        Label { Text(mailbox.name) } icon: { icon }
            .badge(Mailbox.countText(mailbox.sidebarCount).map { Text($0) })
    }

    /// The symbol; a label's is filled and in its colour.
    @ViewBuilder
    private var icon: some View {
        if mailbox.role == nil, let color = mailbox.color {
            Image(systemName: "tag.fill").foregroundStyle(Color(labelHex: color))
        } else {
            Image(systemName: Self.icon(for: mailbox))
        }
    }

    /// A mailbox's or view's symbol, in the sidebar and when its list is empty.
    static func icon(for mailbox: Mailbox) -> String {
        if mailbox.id == MailboxRef.allInboxes.mailbox { return "tray.2" }
        return switch mailbox.role {
        case "inbox": "tray"
        case "flagged": "star"
        case "important": "flag"
        case "all": "tray.full"
        case "waiting": "alarm"
        case "scheduled": "clock"
        case "archive": "archivebox"
        case "drafts": "doc"
        case "sent": "paperplane"
        case "junk": "xmark.bin"
        case "trash": "trash"
        case "snoozed": "moon.zzz"
        case nil: "tag"
        default: "folder"
        }
    }
}

/// "1.2 GB of 5 GB used"
func storageText(_ quota: Quota) -> String {
    let used = Int64(quota.used).formatted(.byteCount(style: .file))
    guard quota.hardLimit > 0 else { return "\(used) used" }
    return "\(used) of \(Int64(quota.hardLimit).formatted(.byteCount(style: .file))) used"
}
