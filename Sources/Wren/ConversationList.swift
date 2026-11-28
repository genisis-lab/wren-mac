import SwiftUI
import WrenKit

struct ConversationList: View {
    @Environment(MailStore.self) private var store
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var store = store
        let showRecipients = store.currentRole == "sent" || store.currentRole == "drafts"
        List(selection: $store.selectedThreads) {
            ForEach(store.conversations) { conversation in
                // Searching all mail: which mailbox each one is in.
                let folder = store.searchingEverywhere ? store.mailbox(store.place(of: conversation.id))?.name : nil
                ConversationRow(conversation: conversation, showRecipients: showRecipients, folder: folder)
                    .tag(conversation.id)
                    // Onto a sidebar mailbox or label (the whole selection, when this row is in it).
                    .draggable(store.dragPayload(for: conversation.id))
                    .modifier(RowActions(conversation: conversation))
            }
            if store.conversations.count < store.total {
                LoadMoreRow()
            }
        }
        .contextMenu(forSelectionType: String.self) { ids in
            MessageActions(ids: ids)
        } primaryAction: { ids in
            // Double-clicking a draft opens it to keep writing; anything else opens in a window of its own, as in Mail.
            guard ids.count == 1, let id = ids.first else { return }
            if store.currentRole == "drafts" {
                Task { if let d = await store.draftToEdit(inThread: id) { openWindow(id: "compose", value: d) } }
            } else {
                store.openInWindow(id)
            }
        }
        .onDeleteCommand {
            let ids = store.selectedThreads
            Task { await store.trash(ids) }
        }
        // A list that starts over is a new list (see MailStore.listEpoch).
        .id(store.listEpoch)
        .overlay {
            if store.conversations.isEmpty && !store.isLoading {
                if !store.search.isEmpty {
                    ContentUnavailableView.search(text: store.search)
                } else if store.unreadOnly {
                    ContentUnavailableView("No Unread Messages", systemImage: "tray")
                } else {
                    ContentUnavailableView("No Messages", systemImage: "tray")
                }
            }
        }
        .navigationTitle(store.mailbox(store.selectedMailbox)?.name ?? "Wren")
        .navigationSubtitle(subtitle)
        .toolbar {
            ToolbarItem {
                Button {
                    Task { await store.toggleUnreadOnly() }
                } label: {
                    Label("Unread Only", systemImage: store.unreadOnly ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                }
                .help(store.unreadOnly ? "Show All Messages (⌘L)" : "Show Unread Only (⌘L)")
            }
            ToolbarItem {
                Button {
                    if let d = store.newDraft() { openWindow(id: "compose", value: d) }
                } label: {
                    Label("New Message", systemImage: "square.and.pencil")
                }
                .help("New Message (⌘N)")
            }
        }
        .task(id: store.selectedMailbox) { await store.showMailbox() }
        .task(id: "\(store.searchScope) \(store.search)") {
            // Search as you type, once typing pauses.
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { await store.loadList() }
        }
    }

    private var subtitle: String {
        if !store.search.isEmpty { return store.total == 1 ? "1 result" : "\(store.total.formatted()) results" }
        let unread = store.mailbox(store.selectedMailbox)?.unreadThreads ?? 0
        if store.unreadOnly { return store.total == 1 ? "1 unread conversation" : "\(store.total.formatted()) unread conversations" }
        let all = store.total == 1 ? "1 conversation" : "\(store.total.formatted()) conversations"
        return unread > 0 && store.currentRole != "drafts" ? "\(all), \(unread.formatted()) unread" : all
    }
}

/// What a row offers besides a click: VoiceOver's actions and the swipes, kept apart so the list's body type-checks quickly.
private struct RowActions: ViewModifier {
    @Environment(MailStore.self) private var store
    let conversation: Conversation

    func body(content: Content) -> some View {
        swipes(moves(marks(content)))
    }

    /// VoiceOver's Actions rotor: what swipes and the right-click menu do. First reading, stars and Important…
    private func marks(_ content: Content) -> some View {
        let id = conversation.id
        let unread = store.isUnread(conversation)
        let read: String = unread ? "Mark as Read" : "Mark as Unread"
        let star: String = store.isStarred(conversation) ? "Remove Star" : "Add Star"
        let important: String = store.isImportant(conversation) ? "Mark as Not Important" : "Mark as Important"
        return content
            .accessibilityAction(named: read) {
                Task { await store.setRead([id], unread) }
            }
            .accessibilityAction(named: star) {
                Task { await store.toggleStar([id]) }
            }
            .accessibilityAction(named: important) {
                Task { await store.toggleImportant([id]) }
            }
    }

    /// …then moving it, and opening it on its own.
    private func moves(_ content: some View) -> some View {
        let id = conversation.id
        return content
            .accessibilityAction(named: store.canMoveToInbox ? "Move to Inbox" : "Archive") {
                Task {
                    if store.canMoveToInbox { await store.moveToInbox([id]) } else { await store.archive([id]) }
                }
            }
            .accessibilityAction(named: store.currentRole == "trash" ? "Delete Forever" : "Move to Trash") {
                Task { await store.trash([id]) }
            }
            .accessibilityAction(named: "Open in New Window") { store.openInWindow(id) }
    }

    private func swipes(_ content: some View) -> some View {
        let id = conversation.id
        let unread = store.isUnread(conversation)
        let starred = store.isStarred(conversation)
        return content
            .swipeActions(edge: .leading) {
                Button {
                    Task { await store.setRead([id], unread) }
                } label: {
                    Label(unread ? "Read" : "Unread", systemImage: unread ? "envelope.open" : "envelope.badge")
                }
                .tint(.blue)
                Button {
                    Task { await store.toggleStar([id]) }
                } label: {
                    Label(starred ? "Remove Star" : "Add Star", systemImage: starred ? "star.slash" : "star")
                }
                .tint(.orange)
            }
            .swipeActions(edge: .trailing) {
                Button(role: .destructive) {
                    Task { await store.trash([id]) }
                } label: {
                    Label("Trash", systemImage: "trash")
                }
                if !["archive", "drafts", "sent"].contains(store.currentRole ?? "") {
                    Button {
                        Task { await store.archive([id]) }
                    } label: {
                        Label("Archive", systemImage: "archivebox")
                    }
                    .tint(.indigo)
                }
            }
    }
}

/// The end of the list: loads the next page when it scrolls into view, or offers to try again when that failed.
struct LoadMoreRow: View {
    @Environment(MailStore.self) private var store
    @State private var failed = false

    var body: some View {
        Group {
            if failed {
                Button("Load More") { load() }
                    .buttonStyle(.link)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity)
        .onAppear { load() }
    }

    private func load() {
        failed = false
        Task { failed = !(await store.loadMore()) }
    }
}

struct ConversationRow: View {
    let conversation: Conversation
    let showRecipients: Bool
    var folder: String? = nil

    private var email: Email { conversation.email }

    private var who: String {
        let people = showRecipients ? (email.to ?? []) : (email.from ?? [])
        let names = people.map(\.displayName).joined(separator: ", ")
        return names.isEmpty ? (showRecipients ? "No Recipients" : "Unknown Sender") : names
    }

    private var subject: String {
        let s = email.subject ?? ""
        return s.isEmpty ? "(No Subject)" : s
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Circle()
                .fill(.tint)
                .frame(width: 8, height: 8)
                .padding(.top, 5)
                .opacity(email.isUnread ? 1 : 0)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(who)
                        .font(.body.weight(.semibold))
                        .lineLimit(1)
                    if conversation.count > 1 {
                        Text(conversation.count.formatted())
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    if email.isFlagged {
                        Image(systemName: "star.fill").imageScale(.small).foregroundStyle(Color.star)
                    }
                    if email.isImportant {
                        Image(systemName: "flag.fill").imageScale(.small).foregroundStyle(Color.star)
                    }
                    if email.hasAttachment == true {
                        Image(systemName: "paperclip").imageScale(.small).foregroundStyle(.secondary)
                    }
                    if let folder {
                        Text(folder)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .background(.quaternary.opacity(0.6), in: Capsule())
                    }
                    Text(listDate(email.receivedAt))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Text(conversation.snippet?.subject.map(highlighted) ?? AttributedString(subject))
                    .font(.subheadline)
                    .lineLimit(1)
                Text(conversation.snippet?.preview.map(highlighted) ?? AttributedString(email.preview ?? ""))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    /// The words a search matched, marked as Mail marks them.
    private func highlighted(_ markup: String) -> AttributedString {
        SearchSnippet.pieces(markup).reduce(into: AttributedString()) { text, piece in
            var part = AttributedString(piece.text)
            if piece.isMatch {
                part[AttributeScopes.SwiftUIAttributes.BackgroundColorAttribute.self] = Color.yellow.opacity(0.4)
                part[AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] = Color.primary
            }
            text += part
        }
    }

    private var accessibilityText: String {
        var parts: [String] = []
        if email.isUnread { parts.append("Unread") }
        if email.isFlagged { parts.append("Starred") }
        if email.isImportant { parts.append("Important") }
        parts.append((showRecipients ? "To " : "From ") + who)
        parts.append(subject)
        if conversation.count > 1 { parts.append("\(conversation.count) messages") }
        if email.hasAttachment == true { parts.append("Has attachments") }
        if let folder { parts.append("In \(folder)") }
        parts.append(listDate(email.receivedAt))
        if let preview = email.preview, !preview.isEmpty { parts.append(preview) }
        return parts.joined(separator: ", ")
    }
}

/// Today's mail shows the time; this week's the weekday; older mail the date.
func listDate(_ date: Date?, now: Date = .now, calendar: Calendar = .current) -> String {
    guard let date else { return "" }
    if calendar.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
    if calendar.isDateInYesterday(date) { return "Yesterday" }
    if let days = calendar.dateComponents([.day], from: date, to: now).day, days < 7, days >= 0 { return date.formatted(.dateTime.weekday(.wide)) }
    return date.formatted(date: .numeric, time: .omitted)
}

extension Color {
    /// The web's star (and Important) yellow, #f4b400.
    static let star = Color(red: 244 / 255, green: 180 / 255, blue: 0)
}

/// The actions for some conversations, in the list's context menu.
struct MessageActions: View {
    let ids: Set<String>
    @Environment(MailStore.self) private var store

    var body: some View {
        let role = store.currentRole ?? ""
        let rows = store.conversations.filter { ids.contains($0.id) }
        let anyUnread = rows.contains { store.isUnread($0) }
        let starred = rows.allSatisfy { store.isStarred($0) }
        let important = rows.allSatisfy { store.isImportant($0) }
        Button(anyUnread ? "Mark as Read" : "Mark as Unread") { Task { await store.setRead(ids, anyUnread) } }
        Button(starred ? "Remove Star" : "Add Star") { Task { await store.toggleStar(ids) } }
        Button(important ? "Mark as Not Important" : "Mark as Important") { Task { await store.toggleImportant(ids) } }
        Divider()
        if store.canMoveToInbox {
            Button("Move to Inbox") { Task { await store.moveToInbox(ids) } }
        }
        if !["archive", "drafts", "sent"].contains(role) {
            Button("Archive") { Task { await store.archive(ids) } }
        }
        Button(role == "trash" ? "Delete Forever…" : "Move to Trash") { Task { await store.trash(ids) } }
        if !["drafts", "sent"].contains(role) {
            Button(role == "junk" ? "Not Junk" : "Move to Junk") { Task { await store.junk(ids) } }
        }
        if !store.moveTargets.isEmpty {
            Menu("Move to") {
                ForEach(store.moveTargets, id: \.self) { target in
                    Button(MailStore.folderName(target)) { Task { await store.move(ids, toFolder: target) } }
                }
            }
        }
        if store.canSnooze {
            Menu("Snooze") {
                ForEach(SnoozeTime.snoozeChoices(), id: \.title) { choice in
                    Button(choice.title) { Task { await store.snooze(ids, until: choice.date) } }
                }
            }
        }
        if let ref = store.selectedMailbox, ref != .allInboxes {
            Menu("Labels") {
                ForEach(store.labels(in: ref)) { label in
                    Toggle(label.name, isOn: Binding(
                        get: { store.hasLabel(label, ids) },
                        set: { on in Task { await store.setLabel(label, on, for: ids) } }
                    ))
                }
                if !store.labels(in: ref).isEmpty { Divider() }
                Button("New Label…") { store.labelEditor = LabelEdit(login: ref.login, account: ref.account, labelling: ids) }
            }
        }
    }
}
