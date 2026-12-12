import AppKit
import SwiftUI
import WrenKit

struct ConversationList: View {
    @Environment(MailStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        @Bindable var store = store
        List(selection: $store.selectedThreads) {
            ForEach(store.conversations) { conversation in
                ConversationRow(conversation: conversation)
                    .tag(conversation.id)
                    // Onto a sidebar mailbox or label (the whole selection, when this row is in it).
                    .draggable(store.dragPayload(for: conversation.id))
                    .modifier(RowActions(conversation: conversation))
                    .listRowBackground(banded(conversation) ? UnreadBand() : nil)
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
                EmptyListView()
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) { ListHeader() }
        .navigationTitle(store.mailbox(store.selectedMailbox)?.name ?? "Wren")
        .navigationSubtitle(subtitle)
        .toolbar {
            ToolbarItem {
                FilterMenu()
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

    /// In dark mode unread rows sit on a lighter band, as on the web; never a selected row, so the selection shows.
    private func banded(_ conversation: Conversation) -> Bool {
        colorScheme == .dark && !store.selectedThreads.contains(conversation.id) && store.isUnread(conversation)
    }

    private var subtitle: String {
        if !store.search.isEmpty {
            let found = store.total == 1 ? "1 result" : "\(store.total.formatted()) results"
            return store.unsearchable.isEmpty ? found : "\(found) · Some accounts skipped. Can’t search by \(store.unsearchable.joined(separator: ", "))"
        }
        if store.selectedMailbox == .allInboxes, store.inboxLogin != nil, store.listFilter == .none {
            return store.total == 1 ? "1 conversation" : "\(store.total.formatted()) conversations"
        }
        let unread = store.mailbox(store.selectedMailbox)?.unreadThreads ?? 0
        if store.listFilter != .none { return store.listFilter.subtitle(total: store.total) }
        let all = store.total == 1 ? "1 conversation" : "\(store.total.formatted()) conversations"
        return unread > 0 && store.currentRole != "drafts" ? "\(all), \(unread.formatted()) unread" : all
    }
}

/// The bar above the list once every loaded row is selected and the list has more, as on the web: it offers every
/// conversation the list finds, then says they're all selected, with a way to clear that.
struct SelectAllBar: View {
    @Environment(MailStore.self) private var store

    var body: some View {
        // Always there (empty when there's nothing to offer), so it sees each change of the selection.
        VStack(spacing: 0) {
            if store.offersSelectAll {
                VStack(spacing: 2) {
                    Text(message)
                    Button(choice) {
                        if store.selectsAll { store.clearSelection() } else { store.selectAll() }
                    }
                    .buttonStyle(.link)
                }
                .font(.callout)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(8)
                .background(.bar)
                Divider()
            }
        }
        .onChange(of: store.selectedThreads) { store.selectionChanged() }
    }

    /// The list's name, or for a search the web's "Search results".
    private var title: String {
        store.search.trimmingCharacters(in: .whitespaces).isEmpty ? store.mailbox(store.selectedMailbox)?.name ?? "This Mailbox" : "Search results"
    }

    private var message: String {
        store.selectsAll
            ? "All \(store.total.formatted()) conversations in \(title) are selected."
            : "All \(store.conversations.count.formatted()) conversations on this page are selected."
    }

    private var choice: String {
        store.selectsAll ? "Clear selection" : "Select all \(store.total.formatted()) conversations in \(title)"
    }
}

/// Dark mode's lighter band behind an unread row (white at 6%), rounded like the sidebar's drop highlight.
private struct UnreadBand: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 5).fill(Color.white.opacity(0.06))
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

    /// …then moving it (in Scheduled, stopping it or editing it), and opening it on its own.
    @ViewBuilder
    private func moves(_ content: some View) -> some View {
        let id = conversation.id
        if store.selectedView == .scheduled {
            content
                .accessibilityAction(named: "Stop Sending") { Task { await store.stopSending([id]) } }
                .accessibilityAction(named: "Edit") { Task { await store.stopSending([id], edit: true) } }
                .accessibilityAction(named: "Open in New Window") { store.openInWindow(id) }
        } else {
            movable(content)
        }
    }

    private func movable(_ content: some View) -> some View {
        let id = conversation.id
        return content
            .accessibilityAction(named: store.canMoveToInbox ? "Move to Inbox" : "Archive") {
                Task {
                    if store.canMoveToInbox { await store.moveToInbox([id]) } else { await store.archive([id]) }
                }
            }
            .accessibilityAction(named: store.deletesForever ? "Delete Forever" : "Move to Trash") {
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
                // Mail waiting to go out is stopped from its menu, not moved.
                if store.selectedView != .scheduled {
                    Button(role: .destructive) {
                        Task { await store.trash([id]) }
                    } label: {
                        Label("Trash", systemImage: "trash")
                    }
                }
                if !["archive", "drafts", "sent", "scheduled"].contains(store.currentRole ?? "") {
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

/// What a row shows besides its message, worked out by the store (which knows the account and where the row is).
struct RowLook {
    var summary: RowSummary
    /// The role of the mailbox it's shown from (nil for a label).
    var role: String?
    /// Labels to show by the subject, three at most.
    var labels: [RowLabel] = []
    var inboxChip: Bool
    /// Where it lives, when the list mixes places: its folder (searching all mail) or its account (All Inboxes).
    var place: String?
    /// When it comes back, in Snoozed.
    var wakes: Date?
    /// When it goes out, in Scheduled.
    var sends: Date?

    init(summary: RowSummary, role: String?) {
        self.summary = summary
        self.role = role
        inboxChip = summary.inboxChip
    }

    /// "Draft" after the names, except in Drafts, where every row is one.
    var showsDraft: Bool { summary.hasDraft && role != "drafts" }
}

struct ConversationRow: View {
    let conversation: Conversation
    @Environment(MailStore.self) private var store
    @Environment(\.colorScheme) private var colorScheme

    @AppStorage(ListPrefs.showPicturesKey) private var showPictures = ListPrefs.showPicturesDefault
    @AppStorage(ListPrefs.previewLinesKey) private var previewLines = ListPrefs.previewLinesDefault
    @AppStorage(ListPrefs.compactKey) private var compact = ListPrefs.compactDefault
    @AppStorage(ListPrefs.unreadBoldKey) private var unreadBold = ListPrefs.unreadBoldDefault

    private var email: Email { conversation.email }

    private var subject: String {
        let s = email.subject ?? ""
        return s.isEmpty ? "(No Subject)" : s
    }

    var body: some View {
        let look = store.look(of: conversation)
        // Read rows are quieter in dark mode, as on the web (but not while selected).
        let quiet = colorScheme == .dark && !look.summary.unread && !store.selectedThreads.contains(conversation.id)
        HStack(alignment: .top, spacing: 8) {
            Circle()
                .fill(.tint)
                .frame(width: 8, height: 8)
                .padding(.top, 5)
                .opacity(look.summary.unread ? 1 : 0)
            if showPictures {
                RowAvatar(conversation: conversation, toRecipients: look.summary.toRecipients, size: compact ? 24 : 32)
            }
            VStack(alignment: .leading, spacing: compact ? 1 : 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    RowNames(look: look, quiet: quiet, boldUnread: unreadBold)
                    Spacer(minLength: 4)
                    RowMarkers(look: look, hasAttachment: email.hasAttachment == true)
                    RowDate(date: look.sends ?? email.receivedAt, wakes: look.wakes)
                }
                RowSubject(look: look, quiet: quiet, boldUnread: unreadBold, subject: conversation.snippet?.subject.map(highlighted) ?? AttributedString(subject), email: email)
                if previewLines > 0 {
                    RowPreview(text: conversation.snippet?.preview.map(highlighted) ?? AttributedString(email.preview ?? ""), lines: previewLines)
                }
            }
        }
        .padding(.vertical, compact ? 1 : 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText(look))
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

    private func accessibilityText(_ look: RowLook) -> String {
        let summary = look.summary
        var parts: [String] = []
        if summary.unread { parts.append("Unread") }
        if summary.starred { parts.append("Starred") }
        if email.pinned == true { parts.append("Pinned") }
        if let at = email.followUpAt { parts.append("Remind me if no reply by \(at.formatted())") }
        if summary.important { parts.append("Important") }
        let names = summary.names.map(\.name).joined(separator: ", ")
        if names.isEmpty {
            parts.append(summary.toRecipients ? "No Recipients" : "Unknown Sender")
        } else {
            parts.append((summary.toRecipients ? "To " : "From ") + names)
        }
        if look.showsDraft { parts.append("Draft") }
        parts.append(subject)
        if summary.count > 1 { parts.append("\(summary.count) messages") }
        if email.hasAttachment == true { parts.append("Has attachments") }
        if look.inboxChip { parts.append("In Inbox") }
        if email.nudged == true { parts.append(email.receivedAt.map { "No reply, sent \(snoozedText($0))" } ?? "No reply") }
        if let code = email.code, !code.isEmpty { parts.append("Code \(code)") }
        if !look.labels.isEmpty { parts.append("Labels " + look.labels.map(\.name).joined(separator: ", ")) }
        if let place = look.place { parts.append("In \(place)") }
        parts.append(look.wakes.map { "Comes back \(snoozedText($0))" } ?? look.sends.map { "Goes out \(ListDate.short($0))" } ?? ListDate.short(email.receivedAt))
        if let preview = email.preview, !preview.isEmpty { parts.append(preview) }
        return parts.joined(separator: ", ")
    }
}

/// Who's in a conversation (in bold whoever wrote something unread), how many messages, and "Draft" when one waits.
private struct RowNames: View {
    let look: RowLook
    let quiet: Bool
    var boldUnread = true
    @AppStorage("listFontName") private var fontName = ""
    @AppStorage("listFontSize") private var fontSize = 0.0

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            names
                .font(AppFonts.list(.name))
                .foregroundStyle(quiet ? HierarchicalShapeStyle.secondary : .primary)
                .lineLimit(1)
            if look.summary.count > 1 {
                Text(look.summary.count.formatted())
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            if look.showsDraft {
                Text("Draft").foregroundStyle(.red)
            }
        }
    }

    /// The last three people, as the web names them; "To: " first in Sent and Drafts.
    private var names: Text {
        let people = look.summary.names
        if people.isEmpty { return Text(look.summary.toRecipients ? "(No Recipients)" : "(Unknown)") }
        var text = look.summary.toRecipients ? Text("To: ").foregroundStyle(.secondary) : Text(verbatim: "")
        for (i, person) in people.enumerated() {
            text = text + Text(verbatim: i > 0 ? ", " : "") + Text(verbatim: person.name).fontWeight(person.unread && boldUnread ? .semibold : .regular)
        }
        return text
    }
}

/// The first lines of a message's text, as many as the View menu's List Preview says.
private struct RowPreview: View {
    let text: AttributedString
    let lines: Int
    @AppStorage("listFontName") private var fontName = ""
    @AppStorage("listFontSize") private var fontSize = 0.0

    var body: some View {
        Text(text)
            .font(AppFonts.list(.detail))
            .foregroundStyle(.secondary)
            .lineLimit(lines)
    }
}

/// The picture before a row: the sender's (or, in Sent and Drafts, the first recipient's), or their initials. A
/// picture is asked for only when the account has them, the message passed the sender checks and the synced
/// Sender pictures setting isn't off, as in the reader.
private struct RowAvatar: View {
    let conversation: Conversation
    let toRecipients: Bool
    let size: CGFloat
    @Environment(MailStore.self) private var store
    @State private var image: NSImage?

    private var email: Email { conversation.email }
    private var person: EmailAddress? { toRecipients ? email.to?.first : email.from?.first }
    private var place: MailboxRef? { store.place(of: conversation.id) }

    private var wanted: Bool {
        guard store.syncedPreferences?.senderPictures != false else { return false }
        guard store.account(in: place)?.has(Feature.avatars) == true else { return false }
        let trusted = email.spoofWarning != true && email.authResults?["dmarc"] != "fail"
        return trusted && person?.email.contains("@") == true
    }

    var body: some View {
        Avatar(address: person, image: wanted ? image : nil, size: size)
            .task(id: wanted ? person?.email.lowercased() : nil) {
                image = nil
                guard wanted, let address = person?.email else { return }
                image = await SenderPictures.shared.picture(for: address, in: place, store: store)
            }
    }
}

/// The toolbar's Filter menu: Unread, Starred, Sent to Me, Has Attachments, one at a time; filled while one is on.
private struct FilterMenu: View {
    @Environment(MailStore.self) private var store

    private var on: Bool { store.listFilter != .none }

    var body: some View {
        Menu {
            ForEach(ListFilter.allCases.filter { $0 != .none }) { filter in
                Toggle(filter.title, isOn: Binding(
                    get: { store.listFilter == filter },
                    set: { chosen in Task { await store.setListFilter(chosen ? filter : .none) } }
                ))
            }
            Divider()
            Button("Clear Filter") { Task { await store.setListFilter(.none) } }
                .disabled(!on)
        } label: {
            Label("Filter", systemImage: on ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        }
        .help(on ? "Filtered: \(store.listFilter.title) (⌘L for Unread)" : "Filter Messages (⌘L for Unread)")
    }
}

/// The Inbox chip and the labels, then the subject (semibold when unread).
private struct RowSubject: View {
    let look: RowLook
    let quiet: Bool
    let boldUnread: Bool
    let subject: AttributedString
    let email: Email
    @AppStorage("listFontName") private var fontName = ""
    @AppStorage("listFontSize") private var fontSize = 0.0

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            if look.inboxChip { Chip(text: "Inbox") }
            ForEach(look.labels) { Chip(text: $0.name, tint: $0.color.map(Color.init(labelHex:))) }
            Text(subject)
                .font(AppFonts.list(.detail, weight: look.summary.unread && boldUnread ? .semibold : .regular))
                .foregroundStyle(quiet ? HierarchicalShapeStyle.secondary : .primary)
                .lineLimit(1)
            RowExtras(email: email)
        }
    }
}

/// A star, Important and a paper clip, and where the row lives when the list mixes places.
private struct RowMarkers: View {
    let look: RowLook
    let hasAttachment: Bool

    var body: some View {
        if look.summary.starred {
            Image(systemName: "star.fill").imageScale(.small).foregroundStyle(Color.star)
        }
        if look.summary.important {
            Image(systemName: "flag.fill").imageScale(.small).foregroundStyle(Color.star)
        }
        if hasAttachment {
            Image(systemName: "paperclip").imageScale(.small).foregroundStyle(.secondary)
        }
        if let place = look.place {
            Chip(text: place)
        }
    }
}

/// The date as the web writes it; in Snoozed, when the mail comes back.
private struct RowDate: View {
    let date: Date?
    let wakes: Date?
    @AppStorage("listFontName") private var fontName = ""
    @AppStorage("listFontSize") private var fontSize = 0.0

    var body: some View {
        if let wakes {
            Text(snoozedText(wakes)).font(AppFonts.list(.detail)).foregroundStyle(.orange)
        } else {
            Text(ListDate.short(date)).font(AppFonts.list(.detail)).foregroundStyle(.secondary)
        }
    }
}

/// A small grey tag: the Inbox, a label, or where a row lives.
private struct Chip: View {
    let text: String
    /// A label's colour: the chip is filled with it (lightly) instead of grey.
    var tint: Color?

    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, 5)
            .background(fill, in: Capsule())
    }

    private var fill: AnyShapeStyle {
        guard let tint else { return AnyShapeStyle(HierarchicalShapeStyle.quaternary.opacity(0.6)) }
        return AnyShapeStyle(tint.opacity(0.28))
    }
}

extension Color {
    /// A label's "#rrggbb" (grey when it isn't one).
    init(labelHex hex: String) {
        let rgb = LabelColor.rgb(hex) ?? (r: 0.5, g: 0.5, b: 0.5)
        self.init(red: rgb.r, green: rgb.g, blue: rgb.b)
    }
}

extension Color {
    /// The web's star (and Important) yellow, #f4b400.
    static let star = Color(red: 244 / 255, green: 180 / 255, blue: 0)
}

/// When snoozed mail comes back, as the web says it: "in 3 hours", "tomorrow", or past a month the date in full.
func snoozedText(_ date: Date, now: Date = .now) -> String {
    guard let offset = ListDate.offset(of: date, from: now) else { return ListDate.long(date) }
    let formatter = RelativeDateTimeFormatter()
    formatter.dateTimeStyle = .named
    formatter.unitsStyle = .full
    return formatter.localizedString(from: offset)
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
        if store.selectedView == .scheduled {
            // Mail waiting to go out isn't moved or snoozed: it's stopped (back to Drafts), or stopped to change.
            Button("Stop Sending") { Task { await store.stopSending(ids) } }
            Button("Edit") { Task { await store.stopSending(ids, edit: true) } }
                .disabled(ids.count != 1)
        } else {
            MoveActions(ids: ids, role: role)
        }
        if store.canSnooze(ids) {
            Menu("Snooze") { SnoozeChoices(store: store, ids: ids) }
        }
        if store.offersMoveToTab { MoveToTabMenu(ids: ids) }
        ThreadActionItems(store: store, ids: ids)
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

/// The context menu's moves: back to the Inbox, Archive, Trash, Junk and Move to.
private struct MoveActions: View {
    let ids: Set<String>
    let role: String
    @Environment(MailStore.self) private var store

    var body: some View {
        if store.offersMoveToInbox {
            Button("Move to Inbox") { Task { await store.moveToInbox(ids) } }
        }
        if !["archive", "drafts", "sent"].contains(role) {
            Button("Archive") { Task { await store.archive(ids) } }
        }
        Button(store.deletesForever ? "Delete Forever…" : "Move to Trash") { Task { await store.trash(ids) } }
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
    }
}

/// What the list says when it's empty: no matches for a search, no unread mail, or the web's words for the
/// mailbox or view shown.
private struct EmptyListView: View {
    @Environment(MailStore.self) private var store

    var body: some View {
        if store.selectedMailbox == .allInboxes, store.combinedLogins.contains(where: { $0.problem != nil }) {
            ContentUnavailableView("Some mail is unavailable", systemImage: "wifi.exclamationmark")
        } else if !store.search.isEmpty {
            ContentUnavailableView.search(text: store.search)
        } else if store.listFilter != .none {
            ContentUnavailableView(store.listFilter.emptyTitle, systemImage: "tray")
        } else if let tab = store.shownInboxTab {
            EmptyTabView(tab: tab)
        } else if let box = store.mailbox(store.selectedMailbox) {
            let empty = EmptyList.text(role: box.role, allInboxes: store.selectedMailbox == .allInboxes)
            ContentUnavailableView(empty.title, systemImage: MailboxRow.icon(for: box), description: empty.message.map { Text($0) })
        } else {
            ContentUnavailableView("No Messages", systemImage: "tray")
        }
    }
}
