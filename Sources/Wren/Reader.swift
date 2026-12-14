import AppKit
import QuickLook
import SwiftUI
import UniformTypeIdentifiers
import WrenKit

struct ReaderPane: View {
    @Environment(MailStore.self) private var store
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Group {
            switch store.selectedThreads.count {
            case 0: ContentUnavailableView("No Message Selected", systemImage: "envelope")
            case 1: ConversationView().id(store.threadId)
            // After "Select all", every conversation the list finds.
            default: ContentUnavailableView("\(selectedCount.formatted()) Conversations Selected", systemImage: "tray.full")
            }
        }
        .task(id: store.selectedThreads) {
            await store.open(store.selectedThreads.count == 1 ? store.selectedThreads.first : nil)
        }
        .focusedSceneValue(\.printable, store.selectedThreads.count == 1 && !store.thread.isEmpty ? Printable(emails: store.thread) : nil)
        .toolbar(id: "mail") { actions }
    }

    /// How many conversations are selected: after "Select all", every one the list finds.
    private var selectedCount: Int { store.selectsAll ? store.total : store.selectedThreads.count }

    private func compose(_ draft: Draft?) {
        if let draft { openWindow(id: "compose", value: draft) }
    }

    private func act(_ action: @escaping (MailStore, Set<String>) async -> Void) {
        let ids = store.selectedThreads
        Task { await action(store, ids) }
    }

    /// The reader's toolbar, grouped as in Mail (reply, file, move, mark, snooze), and customizable from View →
    /// Customize Toolbar… or the toolbar's own menu. Each group is one toolbar item (one capsule on macOS 26), which
    /// moves to the toolbar's » menu as a whole when the window is narrow.
    @ToolbarContentBuilder
    private var actions: some CustomizableToolbarContent {
        ToolbarItem(id: "respond") { RespondGroup(compose: compose) }
        ToolbarItem(id: "file") { FileGroup(act: act) }
        ToolbarItem(id: "move") { MoveButton(ids: store.selectedThreads) }
        ToolbarItem(id: "mark") { MarkGroup(act: act) }
        ToolbarItem(id: "snooze") { SnoozeButton() }
        // Off until added from Customize Toolbar….
        ToolbarItem(id: "read") { ReadButton(act: act) }
            .defaultCustomization(.hidden)
        ToolbarItem(id: "getMail") {
            Button { Task { await store.refresh() } } label: { Label("Get New Mail", systemImage: "envelope.arrow.triangle.branch") }
                .help("Get New Mail")
        }
        .defaultCustomization(.hidden)
        // Last, so it sits by the search field at the toolbar's end.
        ToolbarItem(id: "searchOptions") { SearchOptionsButton() }
    }
}

/// Buttons that make one toolbar group. Not a ControlGroup: when the toolbar is short of room, macOS 26 folds a
/// ControlGroup into a menu it draws as an empty capsule.
private struct ToolbarCluster<Content: View>: View {
    let title: String
    let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        HStack(spacing: 0) { content }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(title)
    }
}

/// Reply, Reply All and Forward.
private struct RespondGroup: View {
    let compose: (Draft?) -> Void
    @Environment(MailStore.self) private var store

    var body: some View {
        ToolbarCluster("Reply") {
            Button { compose(store.replyDraft(all: false)) } label: { Label("Reply", systemImage: "arrowshape.turn.up.left") }
                .help("Reply")
            Button { compose(store.replyDraft(all: true)) } label: { Label("Reply All", systemImage: "arrowshape.turn.up.left.2") }
                .help("Reply All")
            Button { compose(store.forwardDraft()) } label: { Label("Forward", systemImage: "arrowshape.turn.up.right") }
                .help("Forward")
        }
        .disabled(!store.canReply)
    }
}

/// Archive (or Move to Inbox in Archive, Trash and Snoozed), Trash and Junk.
private struct FileGroup: View {
    let act: (@escaping (MailStore, Set<String>) async -> Void) -> Void
    @Environment(MailStore.self) private var store

    var body: some View {
        let role = store.currentRole ?? ""
        let none = store.selectedThreads.isEmpty
        ToolbarCluster("Archive, Trash and Junk") {
            if store.canMoveToInbox {
                Button { act { await $0.moveToInbox($1) } } label: { Label("Move to Inbox", systemImage: "tray.and.arrow.down") }
                    .help("Move to Inbox")
                    .disabled(none)
            } else {
                Button { act { await $0.archive($1) } } label: { Label("Archive", systemImage: "archivebox") }
                    .help("Archive")
                    .disabled(none || ["drafts", "sent", "scheduled"].contains(role))
            }
            Button { act { await $0.trash($1) } } label: { Label(store.deletesForever ? "Delete Forever" : "Trash", systemImage: "trash") }
                .help(store.deletesForever ? "Delete Forever" : "Move to Trash")
                .disabled(none || role == "scheduled")
            Button { act { await $0.junk($1) } } label: {
                Label(role == "junk" ? "Not Junk" : "Junk", systemImage: role == "junk" ? "tray.and.arrow.up" : "xmark.bin")
            }
            .help(role == "junk" ? "Not Junk" : "Move to Junk")
            .disabled(none || ["drafts", "sent", "scheduled"].contains(role))
        }
    }
}

/// Star and Important.
private struct MarkGroup: View {
    let act: (@escaping (MailStore, Set<String>) async -> Void) -> Void
    @Environment(MailStore.self) private var store

    var body: some View {
        let starred = store.selectionIsStarred
        let important = store.selectionIsImportant
        ToolbarCluster("Star and Important") {
            Button { act { await $0.toggleStar($1) } } label: { Label(starred ? "Remove Star" : "Add Star", systemImage: starred ? "star.slash" : "star") }
                .help(starred ? "Remove Star" : "Add Star")
            Button { act { await $0.toggleImportant($1) } } label: {
                Label(important ? "Mark as Not Important" : "Mark as Important", systemImage: important ? "flag.slash" : "flag")
            }
            .help(important ? "Mark as Not Important" : "Mark as Important")
        }
        .disabled(store.selectedThreads.isEmpty)
    }
}

private struct SnoozeButton: View {
    @Environment(MailStore.self) private var store

    var body: some View {
        Menu {
            SnoozeChoices(store: store, ids: store.selectedThreads)
        } label: {
            Label("Snooze", systemImage: "moon.zzz")
        }
        .help("Snooze")
        .disabled(store.selectedThreads.isEmpty || !store.canSnooze(store.selectedThreads))
    }
}

/// Mark as Read or Unread, whichever the selection isn't all of yet.
private struct ReadButton: View {
    let act: (@escaping (MailStore, Set<String>) async -> Void) -> Void
    @Environment(MailStore.self) private var store

    var body: some View {
        let unread = store.selectionHasUnread
        Button { act { await $0.setRead($1, unread) } } label: {
            Label(unread ? "Mark as Read" : "Mark as Unread", systemImage: unread ? "envelope.open" : "envelope.badge")
        }
        .help(unread ? "Mark as Read" : "Mark as Unread")
        .disabled(store.selectedThreads.isEmpty)
    }
}

/// Move to: the folders the conversations can go to, then the account's labels, as Mail's Move button.
struct MoveButton: View {
    let ids: Set<String>
    @Environment(MailStore.self) private var store

    var body: some View {
        Menu {
            MoveMenuItems(ids: ids)
        } label: {
            Label("Move to", systemImage: "folder")
        }
        .help("Move to")
        .disabled(ids.isEmpty || (store.moveTargets.isEmpty && !store.offersMoveToInbox))
    }
}

/// The folders and labels of Move to, shared by the toolbar's Move button.
struct MoveMenuItems: View {
    let ids: Set<String>
    @Environment(MailStore.self) private var store

    var body: some View {
        if store.offersMoveToInbox && !store.moveTargets.contains("inbox") {
            Button("Inbox") { Task { await store.moveToInbox(ids) } }
        }
        ForEach(store.moveTargets, id: \.self) { target in
            Button(MailStore.folderName(target)) { Task { await store.move(ids, toFolder: target) } }
        }
        if let ref = store.selectedMailbox, ref != .allInboxes, !store.labels(in: ref).isEmpty {
            Divider()
            Section("Labels") {
                ForEach(store.labels(in: ref)) { label in
                    Toggle(label.name, isOn: Binding(
                        get: { store.hasLabel(label, ids) },
                        set: { on in Task { await store.setLabel(label, on, for: ids) } }
                    ))
                }
            }
        }
    }
}

/// The conversation open in the reader.
struct ConversationView: View {
    @Environment(MailStore.self) private var store
    @State private var previewer = AttachmentPreviewer()

    /// The files of the newest message that has any, for File → Save Attachments… and Quick Look Attachments.
    private var newestFiles: [BodyPart] {
        store.thread.last { !$0.files.isEmpty }?.files ?? []
    }

    var body: some View {
        ConversationMessages(thread: store.thread, keepOpen: store.unreadWhenOpened)
            .modifier(AttachmentTools(files: newestFiles, place: nil, previewer: previewer, store: store, publishes: true))
    }
}

struct MessageView: View {
    let email: Email
    let expanded: Bool
    let toggle: () -> Void
    @Environment(MailStore.self) private var store
    @Environment(\.conversationPlace) private var windowPlace
    @Environment(\.openWindow) private var openWindow
    @AppStorage("loadRemoteContent") private var loadRemoteAlways = false
    @State private var loadRemote = false
    @State private var confirmingDelete = false
    @State private var sendStatus: SendStatus?
    @State private var showSafetyDetails = false
    @State private var senderChoice: SenderChoice?
    @State private var senderNote: String?
    @State private var hovering = false
    @State private var previewer = AttachmentPreviewer()
    @Environment(\.find) private var finding

    private var sender: EmailAddress? { email.from?.first }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerRow

            if expanded {
                safetyBlock
                sendStatusRow
                if email.isDraft, let draft = store.editDraft(email, in: windowPlace) {
                    Button("Edit Draft") { openWindow(id: "compose", value: draft) }
                }
                if let invite = email.invite { InviteCard(email: email, invite: invite) }
                if email.canUnsubscribe == true, !email.isDraft, email.unsubscribed == true || store.canSend(in: windowPlace) { UnsubscribeRow(email: email) }
                if let kind = PGPKind(email) {
                    PGPMessageView(email: email, kind: kind)
                } else {
                    plainMessage
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .task(id: email.id) { await watchSending() }
        .modifier(SenderChoiceAlert(choice: $senderChoice, note: $senderNote, email: email, place: windowPlace))
        .confirmationDialog(deleteQuestion, isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button(store.isInTrash(email, in: windowPlace) ? "Delete Forever" : "Move to Trash", role: .destructive) {
                Task { await store.deleteMessage(email, in: windowPlace) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(store.isInTrash(email, in: windowPlace) ? "You can’t undo this." : "The rest of the conversation stays where it is.")
        }
    }

    /// The header with its message menu, and the bar that shows on hover.
    private var headerRow: some View {
        HStack(alignment: .top, spacing: 8) {
            header
            if expanded { messageMenu }
        }
        .onHover { hovering = $0 }
        .overlay(alignment: .topTrailing) { hoverBar }
        .modifier(AttachmentTools(files: email.files, place: windowPlace, previewer: previewer, store: store))
    }

    /// Trash, Reply, Reply All and Forward for this message, over its header while the pointer is there.
    private var hoverBar: some View {
        let shown = hovering && expanded && !email.isDraft && finding == nil
        return HoverActions(
            // The header has its own paperclip menu, so the bar leaves it out.
            email: email, place: windowPlace, attachments: [], previewer: previewer,
            trash: { confirmingDelete = true }
        )
        .padding(.trailing, 32)
        .opacity(shown ? 1 : 0)
        .allowsHitTesting(shown)
        .animation(.easeInOut(duration: 0.15), value: shown)
    }

    /// Where the message is, when the list mixes mailboxes.
    @ViewBuilder
    private var folderLine: some View {
        if let label = store.folderLabel(of: email, in: windowPlace) {
            Label(label, systemImage: "folder")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var allowsRemote: Bool {
        loadRemote || store.loadsRemoteContent(in: windowPlace, own: loadRemoteAlways)
    }

    private var loadRemoteButton: some View {
        Button("Load All Remote Content") { loadRemote = true }
            .help("Load remote content for this message only. The sender may learn you opened it.")
    }

    private var pictureProxy: RemotePictures.Proxy? {
        guard store.account(in: windowPlace)?.has(Feature.images) == true,
              let login = store.login((windowPlace ?? store.threadPlace)?.login) else { return nil }
        return RemotePictures.Proxy(email.images, server: login.client.server)
    }

    /// A message without PGP, its remote content hidden until asked for.
    @ViewBuilder
    private var plainMessage: some View {
        let allowRemote = allowsRemote
        let content = email.html.map(Trackers.strip)
        let proxy = allowRemote ? pictureProxy : nil
        if let html = content?.html, !allowRemote, RemotePictures.hasRemoteContent(html) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    Label("Remote content is hidden.", systemImage: "eye.slash")
                    Spacer()
                    loadRemoteButton
                }
                VStack(alignment: .leading, spacing: 6) {
                    Label("Remote content is hidden.", systemImage: "eye.slash")
                    loadRemoteButton
                }
            }
            .font(.callout)
            .buttonStyle(.borderedProminent)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
        }
        if let removed = content?.removed, removed > 0 {
            Label(removed == 1 ? "1 tracker blocked" : "\(removed) trackers blocked", systemImage: "hand.raised")
                .font(.caption)
                .foregroundStyle(.secondary)
                .help("Wren removed pictures whose only job is to tell the sender when you open the message.")
        }
        MessageBody(email: email, html: content?.html, allowRemote: allowRemote, proxy: proxy)
        if !email.files.isEmpty { AttachmentList(files: email.files) }
    }

    /// Who, when and to whom; click to fold or open the message.
    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            SenderAvatar(email: email)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(sender?.displayName ?? "Unknown Sender")
                        .font(.headline)
                    if email.isDraft {
                        Text("Draft").font(.caption.weight(.medium)).foregroundStyle(.red)
                    }
                    Spacer()
                    if expanded && !email.files.isEmpty {
                        AttachmentsMenu(files: email.files, place: windowPlace, previewer: previewer)
                    }
                    Text(email.receivedAt?.formatted(date: .abbreviated, time: .shortened) ?? "")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                folderLine
                if expanded {
                    // The address itself, not just the name, so a lookalike sender is easy to spot.
                    if let address = sender?.email, address != sender?.displayName {
                        Text(address).font(.subheadline).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    recipients("To", email.to)
                    recipients("Cc", email.cc)
                    recipients("Bcc", email.bcc)
                    recipients("Reply-To", email.replyTo)
                    if let safety = store.safety(of: email, in: windowPlace) {
                        SafetyHeaderLine(safety: safety, showDetails: $showSafetyDetails)
                        if showSafetyDetails { SafetyDetails(safety: safety) }
                    }
                } else {
                    Text(email.preview ?? "").font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { toggle() }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(expanded ? "Folds this message" : "Shows this message")
    }

    @ViewBuilder
    private func recipients(_ label: String, _ list: [EmailAddress]?) -> some View {
        if let list, !list.isEmpty {
            Text("\(label): " + list.map(\.displayName).joined(separator: ", "))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .textSelection(.enabled)
                .help(list.map(\.formatted).joined(separator: ", "))
        }
    }

    /// Reply, Reply All and Forward for this message (the toolbar's act on the newest).
    private var messageMenu: some View {
        Menu {
            Button("Reply") { if let d = store.replyDraft(to: email, all: false, in: windowPlace) { openWindow(id: "compose", value: d) } }
            Button("Reply All") { if let d = store.replyDraft(to: email, all: true, in: windowPlace) { openWindow(id: "compose", value: d) } }
            Button("Forward") { if let d = store.forwardDraft(of: email, in: windowPlace) { openWindow(id: "compose", value: d) } }
            Button("Forward as Attachment") {
                Task { if let d = await store.forwardAttachedDraft(of: email, in: windowPlace) { openWindow(id: "compose", value: d) } }
            }
                .disabled(email.blobId == nil)
            Button("Add Sender to Contacts") { addSender() }
                .disabled(!store.canAddSender(of: email, in: windowPlace))
            // The banner can't recognize every way an HTML message refers to a remote resource.
            if !allowsRemote, email.html != nil, PGPKind(email) == nil {
                loadRemoteButton
            }
            Divider()
            Button(email.isFlagged ? "Remove Star" : "Add Star") { Task { await store.toggleStar(of: email, in: windowPlace) } }
            Button("Mark Unread from Here") { Task { await store.markUnread(email, in: windowPlace) } }
            if windowPlace == nil { ThreadActionItems(store: store, ids: store.selectedThreads) }
            Button(store.isInTrash(email, in: windowPlace) ? "Delete Forever" : "Delete This Message", role: .destructive) { confirmingDelete = true }
            if store.canReport(email, in: windowPlace) {
                Divider()
                Button("Report Phishing") { senderChoice = .report }
                if let address = sender?.email {
                    Button("Block \(address)") { senderChoice = .block(address) }
                }
            }
            Divider()
            Button("Raw Source") { if let key = store.sourceKey(of: email, in: windowPlace) { openWindow(id: "source", value: key) } }
                .disabled(email.blobId == nil)
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Message actions")
    }

    private func addSender() {
        Task { senderNote = await store.addSenderToContacts(of: email, in: windowPlace).note }
    }

    /// The question before one message is deleted: in the Trash for good, elsewhere into the Trash.
    private var deleteQuestion: String {
        store.isInTrash(email, in: windowPlace) ? "Delete this message forever?" : "Move this message to the Trash?"
    }

    /// The safety banners, the private-link card, and what an action just did.
    @ViewBuilder
    private var safetyBlock: some View {
        SafetyBanners(safety: store.safety(of: email, in: windowPlace), address: sender?.email ?? "", code: email.oneTimeCode)
        if let link = email.privateLink, store.showsPrivateLink(email, in: windowPlace) {
            PrivateLinkCard(email: email, link: link, choice: $senderChoice)
        }
        if let note = senderNote {
            Label(note, systemImage: "checkmark.circle").font(.callout).foregroundStyle(.secondary)
        }
    }

    /// Where sending went wrong, or is still going (Sending…, or held until its time with Cancel), for mail you sent.
    @ViewBuilder
    private var sendStatusRow: some View {
        switch sendStatus {
        case .failed(let reply):
            HStack {
                Label {
                    (Text("Not delivered.").bold() + Text(" " + reply)).textSelection(.enabled)
                } icon: {
                    Image(systemName: "exclamationmark.octagon.fill").foregroundStyle(.red)
                }
                Spacer()
                if store.canRetry(in: windowPlace) { Button("Retry") { retryDelivery() } }
            }
            .font(.callout)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        case .sending:
            Label("Sending…", systemImage: "clock")
                .font(.callout)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
        case .scheduled(let submission):
            scheduledRow(submission)
        case nil:
            EmptyView()
        }
    }

    private func scheduledRow(_ submission: Submission) -> some View {
        HStack {
            let when = submission.sendAt?.formatted(date: .complete, time: .shortened) ?? "later"
            Label("Scheduled to send \(when)", systemImage: "calendar.badge.clock")
            Spacer()
            if store.canSend(in: windowPlace) {
                Button("Cancel") { cancelSend(submission) }
                    .accessibilityLabel("Cancel scheduled send")
            }
        }
        .font(.callout)
        .padding(10)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
    }

    /// Try delivering again, then look at how it went.
    private func retryDelivery() {
        Task {
            guard await store.retryDelivery(email, in: windowPlace) else { return }
            await watchSending()
        }
    }

    /// Stop a scheduled message; it goes back to Drafts.
    private func cancelSend(_ submission: Submission) {
        guard let place = windowPlace ?? store.threadPlace else { return }
        Task {
            do {
                try await store.cancelScheduled(submission, login: place.login, account: place.account, edit: false)
                sendStatus = nil
            } catch {
                store.alert = error.localizedDescription
            }
        }
    }

    /// Look up how sending went, and look again every 3 seconds while it is still going out.
    private func watchSending() async {
        while !Task.isCancelled {
            sendStatus = await store.sendStatus(of: email, in: windowPlace)
            guard sendStatus == .sending else { return }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
        }
    }
}

/// List mail: unsubscribe from here, as on the web. Wren asks the list or writes to it; a list that only has a
/// page for it gets that page opened.
struct UnsubscribeRow: View {
    let email: Email
    @Environment(MailStore.self) private var store
    @Environment(\.conversationPlace) private var windowPlace
    @State private var working = false
    @State private var note: String?

    var body: some View {
        HStack {
            if note != nil || email.unsubscribed == true {
                Label(note ?? "You unsubscribed from this sender.", systemImage: "checkmark.circle")
            } else {
                Label("This is from a mailing list.", systemImage: "newspaper")
                Spacer()
                Button("Unsubscribe") { unsubscribe() }
                    .disabled(working)
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }

    private func unsubscribe() {
        working = true
        Task {
            defer { working = false }
            do {
                let done = try await store.unsubscribe(email, in: windowPlace)
                switch done.method {
                case "link":
                    if let url = done.url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") { NSWorkspace.shared.open(url) }
                    note = "Finish unsubscribing on the page that opened."
                case "email": note = "Wren sent the list a request to unsubscribe you."
                default: note = "You’re unsubscribed."
                }
            } catch {
                store.alert = error.localizedDescription
            }
        }
    }
}

struct MessageBody: View {
    let email: Email
    /// The HTML to show, trackers taken out (nil for a plain-text message).
    let html: String?
    let allowRemote: Bool
    var proxy: RemotePictures.Proxy? = nil

    var body: some View {
        if let html {
            // Worked out here, once for the message, rather than each time its page reports a new height.
            let pictures = allowRemote ? (proxy?.rewrite(html) ?? RemotePictures.rewrite(html, images: nil)) : html
            let marked = Quotes.mark(pictures)
            HTMLMessageBody(email: email, html: marked.html, folds: marked.folds, designed: DarkMail.looksDesigned(html), allowRemote: allowRemote, proxy: proxy)
        } else {
            PlainMessageBody(email: email)
        }
    }
}

extension MailStore {
    /// Opens a link from a message: in the browser without its tracking, or for an email address, a new message here.
    func openMessageLink(_ url: URL) {
        if url.scheme?.lowercased() == "mailto" {
            openMailto(url)
        } else {
            NSWorkspace.shared.open(Trackers.clean(url))
        }
    }
}

/// A link whose text names another site: that site, and where the link really goes.
private struct SuspectLink {
    let shows: String
    let url: URL
}

/// An HTML message in its locked-down page, with "•••" for its trimmed quotes and, in dark mode, a switch for its
/// colours, as on the web.
private struct HTMLMessageBody: View {
    let email: Email
    let html: String
    let folds: Bool
    let designed: Bool
    let allowRemote: Bool
    let proxy: RemotePictures.Proxy?
    @Environment(MailStore.self) private var store
    @Environment(\.conversationPlace) private var windowPlace
    @Environment(\.find) private var find
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(ReaderTextSize.key) private var textSize = 1.0
    @AppStorage("darkAllMessages") private var darkAll = false
    @State private var height: CGFloat = 80
    /// What Settings → Fonts & Colors adds to the page, as last used (see `WebFonts`).
    @State private var fontCSS = WebFonts.css()
    @State private var quoteCSS = WebFonts.quoteCSS
    /// Where Find's current match is, from the top of the message.
    @State private var matchY: CGFloat = 0
    @State private var showQuotes = false
    /// In dark mode, how you switched the message: to its white paper (true) or dark (false).
    @State private var paperChoice: Bool?
    @State private var suspect: SuspectLink?

    private var dark: Bool { colorScheme == .dark }
    /// Designed mail keeps its white paper; in dark mode other mail goes dark, unless switched.
    private var paper: Bool { dark ? paperChoice ?? (designed && !darkAll) : designed }
    private var look: MessageWebView.Look { paper ? .paper : dark ? .dark : .light }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            page
            if folds || dark {
                HStack(spacing: 10) {
                    if folds { TrimmedToggle(shown: $showQuotes) }
                    if dark { ColoursToggle(paper: paper) { paperChoice = !paper } }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
            let fonts = WebFonts.css(), quotes = WebFonts.quoteCSS
            if fonts != fontCSS { fontCSS = fonts }
            if quotes != quoteCSS { quoteCSS = quotes }
        }
        .alert("Check this link", isPresented: Binding(get: { suspect != nil }, set: { if !$0 { suspect = nil } }), presenting: suspect) { link in
            Button("Cancel", role: .cancel) {}
            Button("Open Link") { open(link.url) }
        } message: { link in
            Text("This link says \(Text(verbatim: link.shows).bold()), but it goes somewhere else:\n\n\(Text(verbatim: link.url.absoluteString))")
        }
    }

    private var page: some View {
        MessageWebView(
            html: html, allowRemote: allowRemote, proxy: proxy, inline: email.attachments ?? [],
            download: { [store, windowPlace] in try await store.download($0, in: windowPlace) }, emailId: email.id, openLink: open, height: $height,
            zoom: textSize, find: find?.query ?? "", findCurrent: find?.current,
            onFound: { [find] count, y in
                if let y { matchY = y }
                find?.report(count, y != nil)
            },
            look: look, showQuotes: showQuotes, fontCSS: fontCSS, quoteCSS: look == .dark ? WebFonts.quoteCSS(dark: true) : quoteCSS,
            checkLink: { shows, url in suspect = SuspectLink(shows: shows, url: url) }
        )
        .frame(height: height)
        // Mail on its own white paper has rounded corners.
        .clipShape(RoundedRectangle(cornerRadius: paper ? 8 : 0))
        .accessibilityLabel("Message")
        // Find scrolls here: the current match.
        .overlay(alignment: .topLeading) {
            if find?.current != nil {
                Color.clear.frame(width: 1, height: 1).padding(.top, matchY).id(FindRequest.marker)
            }
        }
    }

    private func open(_ url: URL) {
        store.openMessageLink(url)
    }
}

/// A plain-text message, its quoted history folded behind "•••".
private struct PlainMessageBody: View {
    let email: Email
    @Environment(MailStore.self) private var store
    @Environment(\.find) private var find
    @AppStorage(ReaderTextSize.key) private var textSize = 1.0
    @State private var showQuotes = false
    /// The Fonts & Colors settings as last drawn, so a change draws the message again.
    @State private var fontSignature = AppFonts.plainSignature

    var body: some View {
        let _ = fontSignature
        let trimmed = Quotes.trimmed(email.text)
        // Find looks through all of it, so the quotes show while it does.
        let text = (showQuotes || find != nil) ? email.text : (trimmed ?? email.text)
        VStack(alignment: .leading, spacing: 8) {
            Text(linked(text, marking: find))
                .font(AppFonts.plainMessage(scale: textSize))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .environment(\.openURL, OpenURLAction { url in
                    open(url)
                    return .handled
                })
                .task(id: "\(find?.query ?? "") \(find?.current ?? -1)") {
                    guard let find else { return }
                    find.report(FindRequest.ranges(of: find.query, in: email.text).count, find.current != nil)
                }
            if trimmed != nil { TrimmedToggle(shown: $showQuotes) }
        }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
            let now = AppFonts.plainSignature
            if now != fontSignature { fontSignature = now }
        }
        // Find scrolls here: the top of the message holding the current match.
        .overlay(alignment: .topLeading) {
            if find?.current != nil {
                Color.clear.frame(width: 1, height: 1).id(FindRequest.marker)
            }
        }
    }

    private func open(_ url: URL) {
        store.openMessageLink(url)
    }

    private func linked(_ text: String, marking find: FindRequest?) -> AttributedString {
        var s = AttributedString(text)
        QuoteColors.color(&s, from: text)
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                if let url = match.url, let range = Range(match.range, in: s) { s[range].link = url }
            }
        }
        // Find's matches, marked as in a web page: the current one orange.
        if let find {
            for (i, r) in FindRequest.ranges(of: find.query, in: text).enumerated() {
                guard let range = Range(NSRange(r, in: text), in: s) else { continue }
                s[range][AttributeScopes.SwiftUIAttributes.BackgroundColorAttribute.self] = i == find.current ? Color.orange : Color.yellow.opacity(0.6)
                s[range][AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] = Color.black
            }
        }
        return s
    }
}

/// "•••": shows or hides a message's trimmed content (its quoted history), as on the web.
private struct TrimmedToggle: View {
    @Binding var shown: Bool

    var body: some View {
        let words = shown ? "Hide trimmed content" : "Show trimmed content"
        Button {
            shown.toggle()
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 11, weight: .bold))
                .frame(width: 28, height: 14)
                .background(.quaternary, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help(words)
        .accessibilityLabel(words)
    }
}

/// In dark mode: an HTML message shown dark, or with its original colours on white paper, as on the web.
private struct ColoursToggle: View {
    let paper: Bool
    let flip: () -> Void

    var body: some View {
        Button(action: flip) {
            Label(paper ? "Dark Background" : "Original Colours", systemImage: paper ? "moon" : "sun.max")
                .font(.caption)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help(paper ? "Show this message with a dark background" : "Show this message’s original colours")
    }
}

struct Avatar: View {
    let address: EmailAddress?
    /// Their picture, when there is one to show instead of the initials.
    var image: NSImage? = nil
    var size: CGFloat = 40

    var body: some View {
        let key = address?.email ?? address?.displayName ?? "?"
        let rgb = AvatarLook.color(for: key)
        let fill = Color(red: Double((rgb >> 16) & 0xff) / 255, green: Double((rgb >> 8) & 0xff) / 255, blue: Double(rgb & 0xff) / 255)
        Circle()
            .fill(fill)
            .frame(width: size, height: size)
            .overlay { initials }
            .overlay { picture }
            .clipShape(Circle())
            .accessibilityHidden(true)
    }

    private var initials: some View {
        Text(AvatarLook.initials(address?.displayName ?? "?"))
            .font(.system(size: size * 0.4, weight: .semibold))
            .foregroundStyle(.white)
    }

    @ViewBuilder
    private var picture: some View {
        if let image {
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .clipped()
        }
    }
}

/// Files under a message, as in Mail: click to select, Space for Quick Look, double-click to open,
/// or drag one out to the Finder.
struct AttachmentList: View {
    let files: [BodyPart]
    @Environment(MailStore.self) private var store
    @Environment(\.conversationPlace) private var windowPlace
    @FocusState private var selected: BodyPart?
    @State private var preview: URL?
    @State private var keyNote: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            grid
            if let keyNote { Label(keyNote, systemImage: "key").font(.callout).foregroundStyle(.secondary) }
        }
    }

    private var grid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 8, alignment: .leading)], alignment: .leading, spacing: 8) {
            ForEach(files, id: \.self) { file in
                let name = file.name ?? "Attachment"
                HStack(spacing: 8) {
                    Image(nsImage: NSWorkspace.shared.icon(for: UTType(mimeType: file.type) ?? .data))
                        .resizable()
                        .frame(width: 28, height: 28)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(name).lineLimit(1).truncationMode(.middle)
                        Text(Int64(file.size).formatted(.byteCount(style: .file)))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(selected == file ? AnyShapeStyle(.tint.opacity(0.25)) : AnyShapeStyle(.quaternary.opacity(0.6)), in: RoundedRectangle(cornerRadius: 8))
                .contentShape(RoundedRectangle(cornerRadius: 8))
                .focusable()
                .focused($selected, equals: file)
                .focusEffectDisabled()
                .onTapGesture(count: 2) { Task { await store.openAttachment(file, in: windowPlace) } }
                .onTapGesture { selected = file }
                .onKeyPress(.space) {
                    quickLook(file)
                    return .handled
                }
                .draggable(DraggedAttachment(part: file, account: store.fileSource(in: windowPlace)?.account ?? "", client: store.fileSource(in: windowPlace)?.client))
                .help(name)
                .contextMenu {
                    Button("Open") { Task { await store.openAttachment(file, in: windowPlace) } }
                    Button("Quick Look") { quickLook(file) }
                    Button("Save to Downloads") { Task { await store.saveAttachment(file, in: windowPlace) } }
                    if store.canSaveKey(file, in: windowPlace) { Button("Save Key") { saveKey(file) } }
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { Task { await store.openAttachment(file, in: windowPlace) } }
                .accessibilityAction(named: "Quick Look") { quickLook(file) }
            }
        }
        .quickLookPreview($preview)
    }

    /// Save an attached public key, and say what came of it.
    private func saveKey(_ file: BodyPart) {
        Task {
            do {
                keyNote = try await store.saveAttachedKey(file, in: windowPlace)
            } catch {
                keyNote = error.localizedDescription
            }
        }
    }

    /// Space opens Quick Look and closes it again.
    private func quickLook(_ file: BodyPart) {
        selected = file
        if preview != nil {
            preview = nil
            return
        }
        Task {
            do {
                preview = try await store.temporaryFile(file, in: windowPlace)
            } catch {
                store.alert = error.localizedDescription
            }
        }
    }
}

/// An attachment dragged out of a message: downloaded when it's dropped.
struct DraggedAttachment: Transferable, Sendable {
    let part: BodyPart
    let account: String
    let client: JMAPClient?

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .data) { item in
            guard let client = item.client else { throw NotConnected() }
            return SentTransferredFile(try await MailStore.temporaryFile(item.part, account: item.account, client: client))
        }
        .suggestedFileName { $0.part.name ?? "Attachment" }
    }
}
