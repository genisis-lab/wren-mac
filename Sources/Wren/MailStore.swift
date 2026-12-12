import AppKit
import Network
import Observation
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications
import WidgetKit
import WrenKit

/// A mailbox: which sign-in, which account in it (your own, or a shared mailbox), and which mailbox.
struct MailboxRef: Hashable, Codable {
    var login: String
    var account: String
    var mailbox: String

    /// Every sign-in's Inbox together, newest first.
    static let allInboxes = MailboxRef(login: "", account: "", mailbox: "all-inboxes")
}

struct NotConnected: LocalizedError {
    var errorDescription: String? { "Wren isn’t connected yet. Try again in a moment." }
}

/// One Wren sign-in (an email address and app password on a server): its connection, what it holds,
/// and the copy of its mail kept on this Mac.
@MainActor
@Observable
final class Login: Identifiable {
    let client: JMAPClient
    nonisolated let id: String
    let cache: MailCache
    var accounts: [Account] = []
    var mailboxes: [String: [Mailbox]] = [:]
    var identities: [String: [Identity]] = [:]
    /// Storage used and allowed in its own account, when the server says.
    var quota: Quota?
    /// Wren's settings for its own account (default From, signatures), on servers that share them with apps.
    var preferences: Preferences?
    /// Canned responses in its personal account (nil until loaded, or without Feature.savedReplies).
    var savedReplies: [SavedReply]?
    /// Each account's messages waiting to go out (the Scheduled view, and its count), when the server has said.
    var scheduled: [String: [Submission]] = [:]
    /// The admin panel for this sign-in, when its person is an admin or helpdesk staff. Its unlock lives only in memory.
    @ObservationIgnored let admin: AdminClient
    /// A mail-loading problem, cleared only after a successful reload or sync.
    var problem: String?
    /// Background push reconnects have their own warning, cleared even when the next state is unchanged.
    var pushConnection = PushConnectionRecovery()
    @ObservationIgnored var listening: Task<Void, Never>?
    /// Inbox messages already notified about (nil until the first look, so mail that was already there isn't announced).
    @ObservationIgnored var announced: Set<String>?
    /// Each account's state as last brought up to date from the push stream, and newer ones it has said since.
    @ObservationIgnored var states: [String: String] = [:]
    @ObservationIgnored var pushedStates: [String: String] = [:]

    init(_ client: JMAPClient) {
        let key = Login.key(server: client.server, username: client.username)
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Wren/Cache")
        self.client = client
        admin = AdminClient(client: client)
        id = key
        cache = MailCache(folder: folder.appendingPathComponent(key.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? key))
        // What it showed last time, until the server answers.
        if let state = cache.state {
            accounts = state.accounts
            mailboxes = state.mailboxes
            identities = state.identities
        }
    }

    nonisolated static func key(server: URL, username: String) -> String { "\(username) \(server.absoluteString)" }

    var username: String { client.username }

    /// Its own account (shared mailboxes have no storage limit, out-of-office reply or contacts of their own).
    var personal: Account? { accounts.first(where: \.isPersonal) }

    /// "owner", "admin" or "helpdesk" when this person may open the admin panel here.
    var adminRole: String? { personal?.adminRole }

    func ref(role: String, in account: String) -> MailboxRef? {
        mailboxes[account]?.first { $0.role == role }.map { MailboxRef(login: id, account: account, mailbox: $0.id) }
    }
}

/// A conversation in a window of its own: where it is, and which.
struct OpenConversation: Codable, Hashable {
    var place: MailboxRef
    var threadId: String
}

extension EnvironmentValues {
    /// Where the conversation being shown is, in a conversation window; nil in the main window's reader.
    @Entry var conversationPlace: MailboxRef? = nil
}

/// A label being named in the label sheet.
struct LabelEdit: Identifiable {
    var login: String
    var account: String
    /// The label being renamed; nil for a new one.
    var label: String?
    var name = ""
    /// Conversations to give the new label once it's made.
    var labelling: Set<String> = []
    var id: String { "\(login) \(account) \(label ?? "new")" }
}

/// A message held for a few seconds after Send, so it can still be stopped.
struct PendingSend: Equatable {
    var submission: String
    var login: String
    var account: String
    /// The sent message's id, for Send Now.
    var emailId: String = ""
    /// The message as it was written, to open again.
    var draft: Draft
    var until: Date
}

/// Everything the windows show, and every change they make, for every sign-in.
@MainActor
@Observable
final class MailStore {
    /// The one store: the app delegate needs it too, for links and notifications.
    static let shared = MailStore()

    enum Phase { case starting, signedOut, signedIn }

    var phase = Phase.starting
    /// Shown on the sign-in screen, such as after the app password was revoked.
    var signInMessage: String?
    /// The sign-ins, in the order they were added.
    private(set) var logins: [Login] = []

    var selectedMailbox: MailboxRef?
    var selectedThreads: Set<String> = []
    var search = ""
    /// Where a search looks: all mail in every account but Trash and Junk (where searching starts, as on the web), or
    /// the mailbox being shown.
    var searchScope = SearchScope.everywhere

    enum SearchScope: Hashable { case mailbox, everywhere }

    /// Narrow the combined list and its searches without switching to a different mailbox.
    private(set) var inboxLogin: String?
    var combinedLogins: [Login] {
        guard selectedMailbox == .allInboxes, let inboxLogin else { return logins }
        return logins.filter { $0.id == inboxLogin }
    }

    private var shownInboxes: [MailboxRef] {
        guard selectedMailbox == .allInboxes, let inboxLogin else { return inboxes }
        return inboxes.filter { $0.login == inboxLogin }
    }

    func setInboxLogin(_ id: String?) async {
        guard selectedMailbox == .allInboxes, inboxLogin != id, id == nil || login(id) != nil else { return }
        inboxLogin = id
        clearSelection()
        conversations = []
        rowPlaces = [:]
        total = 0
        limit = 50
        listEpoch += 1
        await loadList()
    }

    /// A search of all mail is showing (All Mailboxes, or words that say where to look, such as in:sent), so each row
    /// may be from a different mailbox.
    var searchingEverywhere: Bool {
        let text = search.trimmingCharacters(in: .whitespaces)
        return !text.isEmpty && (searchScope == .everywhere || saysWhere(text))
    }
    /// Words of the search Wren can't search by (filename:pdf…), to say so under the list's title.
    private(set) var unsearchable: [String] = []
    /// "Select all N conversations" was chosen (see selectsAll).
    private(set) var selectingAll = false
    /// Only a complete server result can authorize changes beyond the rows on screen.
    private var completeListKey: ListKey?
    /// "Delete Forever" was asked for every conversation the list finds, not only the loaded ones.
    private(set) var deletingAll = false
    /// The one condition the list is narrowed to (until another mailbox is chosen).
    private(set) var listFilter = ListFilter.none
    /// Only conversations with unread mail.
    var unreadOnly: Bool { listFilter == .unread }
    /// The Inbox tab shown while the Inbox has tabs (see MailStore+InboxTabs); kept for the session.
    var inboxTab = InboxTab.primary
    /// How many conversations each tab has unread, as of the last load.
    var tabUnread: [InboxTab: Int] = [:]
    /// Goes up when the list starts over with other rows. The list is made afresh then: changing a table row by row
    /// while its rows are still being measured is what AppKit logs as a reentrant operation.
    private(set) var listEpoch = 0
    private(set) var conversations: [Conversation] = []
    private(set) var total = 0
    private(set) var isLoading = false
    /// The open conversation's messages, oldest first, and where it lives.
    private(set) var thread: [Email] = []
    private(set) var threadId: String?
    private(set) var threadPlace: MailboxRef?
    /// The open conversation's messages that were unread when it opened (reading marks them read; they stay unfolded).
    private(set) var unreadWhenOpened: Set<String> = []
    /// Accounts ("login account") that refused to send: shared mailboxes you can read but not send from.
    private(set) var readOnly: Set<String> = []
    /// Encrypted messages as decrypted for reading (until Wren quits or the key is locked), so a reply can quote them.
    @ObservationIgnored var decrypted: [String: PGP.Opened] = [:]

    /// An action that failed.
    var alert: String?
    /// Conversations in the Trash waiting for "Delete Forever" to be confirmed.
    var confirmingDelete: Set<String>?
    /// The Trash or Junk mailbox waiting for "Empty" to be confirmed.
    var confirmingEmpty: MailboxRef?
    /// The label being named: a new one in an account, or one being renamed.
    var labelEditor: LabelEdit?
    /// A label waiting for "Delete" to be confirmed.
    var confirmingDeleteLabel: MailboxRef?
    /// A message just sent and still held for Undo Send.
    private(set) var pendingSend: PendingSend?
    /// The Scheduled Messages sheet is open.
    var showingScheduled = false
    /// The keyboard shortcuts sheet (Help, or ? in the main window), and how many times "/" asked for the search field.
    var showingShortcuts = false
    var searchFocusRequests = 0
    /// Conversations waiting for a time from Snooze's Pick Date & Time….
    var pickingSnooze: Set<String>?
    /// Conversations waiting for a time from Remind Me If No Reply's By…, and ones waiting for Merge's confirmation.
    var pickingFollowUp: Set<String>?
    var confirmingMerge: Set<String>?
    /// An import or export waiting in its sheet (see MailStore+Transfer.swift).
    var mailTransfer: MailTransfer?

    @ObservationIgnored var undoManager: UndoManager?
    /// For windows opened from outside a window: mailto: links and notifications. Set by the main window.
    @ObservationIgnored var openWindow: OpenWindowAction? {
        didSet { openPending() }
    }
    /// mailto: links and files to attach that came before Wren was signed in and ready.
    @ObservationIgnored private var pendingLinks: [URL] = []
    /// What the widget was last given.
    @ObservationIgnored private var widgetMail: UnreadMail?
    /// A conversation to select once the mailbox being shown has loaded (from a notification).
    @ObservationIgnored private var openAfterLoad: String?
    @ObservationIgnored private var limit = 50
    @ObservationIgnored private var listGeneration = 0
    /// Where each row of the list lives (in All Inboxes, each comes from its own sign-in's Inbox).
    @ObservationIgnored private var rowPlaces: [String: MailboxRef] = [:]
    /// What the list showed when "Select all" was chosen.
    @ObservationIgnored private var selectingAllKey: ListKey?
    /// The last search checked for words that say where to look (see saysWhere).
    @ObservationIgnored private var saidWhere: (text: String, scoped: Bool) = ("", false)
    /// The reload running now; asks for another while it runs wait for it, then share one more.
    @ObservationIgnored private var reloading: Task<Void, Never>?
    @ObservationIgnored private var reloadAll = false
    @ObservationIgnored private var reloadLogins: Set<String> = []
    /// Sign-ins whose push said what changed, to bring up to date with only that (see `sync`).
    @ObservationIgnored private var syncLogins: Set<String> = []
    @ObservationIgnored private var reloadsAsked = 0
    @ObservationIgnored private var reloadsDone = 0
    /// Watches for the network coming back, to reconnect at once rather than when the old connection times out.
    @ObservationIgnored private let network = NWPathMonitor()
    /// Whether the network is reachable (nil until the monitor first reports); the sidebar's status line shows it.
    private(set) var online: Bool?
    /// When the mailboxes were last loaded without a problem.
    private(set) var lastUpdated: Date?
    @ObservationIgnored private var lastReconnect = Date.distantPast

    init() {
        network.pathUpdateHandler = { [weak self] path in
            let up = path.status == .satisfied
            Task { @MainActor in self?.networkChanged(up) }
        }
        network.start(queue: .main)
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.reconnect() }
        }
    }

    // MARK: Mailboxes

    func login(_ id: String?) -> Login? {
        logins.first { $0.id == id }
    }

    func mailbox(_ ref: MailboxRef?) -> Mailbox? {
        guard let ref else { return nil }
        if let view = MailView(id: ref.mailbox) {
            // A view of one account's mail, for as long as that account is there.
            guard let login = login(ref.login), login.accounts.contains(where: { $0.id == ref.account }) else { return nil }
            if view == .waiting, login.accounts.first(where: { $0.id == ref.account })?.has(Feature.waiting) != true { return nil }
            return view.mailbox(scheduledThreads: login.scheduled[ref.account]?.conversationCount ?? 0)
        }
        if ref == .allInboxes {
            let all = inboxes.compactMap { mailbox($0) }
            return Mailbox(
                id: ref.mailbox, name: "All Inboxes", role: "inbox", sortOrder: 0,
                totalEmails: all.map(\.totalEmails).reduce(0, +), unreadEmails: all.map(\.unreadEmails).reduce(0, +),
                totalThreads: all.map(\.totalThreads).reduce(0, +), unreadThreads: all.map(\.unreadThreads).reduce(0, +)
            )
        }
        return login(ref.login)?.mailboxes[ref.account]?.first { $0.id == ref.mailbox }
    }

    /// The mailbox with a role (inbox, drafts, sent…) in the same account as `ref`.
    func mailbox(role: String, in ref: MailboxRef) -> Mailbox? {
        login(ref.login)?.mailboxes[ref.account]?.first { $0.role == role }
    }

    func labels(in ref: MailboxRef) -> [Mailbox] {
        login(ref.login)?.mailboxes[ref.account]?.filter { $0.role == nil } ?? []
    }

    private func folders(in ref: MailboxRef) -> Set<String> {
        Set((login(ref.login)?.mailboxes[ref.account] ?? []).filter { $0.role != nil }.map(\.id))
    }

    var currentRole: String? { mailbox(selectedMailbox)?.role }

    /// The view shown (Starred, Important, All Mail, Scheduled), when the list is one.
    var selectedView: MailView? { selectedMailbox.flatMap { MailView(id: $0.mailbox) } }

    /// A view is shown (not a search of all mail): its actions take whole conversations, as on the web.
    private var wholeConversations: Bool { selectedView != nil && !searchingEverywhere }

    /// Each row of the list has a place of its own: All Inboxes, a search of all mail, and views mix folders.
    private var rowsHavePlaces: Bool { selectedMailbox == .allInboxes || searchingEverywhere || selectedView != nil }

    /// An account's folders and views, in the sidebar's order (labels come after, on their own).
    func sidebar(_ login: Login, account: Account) -> [Mailbox] {
        MailView.sidebar(login.mailboxes[account.id] ?? [], scheduledThreads: login.scheduled[account.id]?.conversationCount ?? 0, canSend: account.canSend != false, showsWaiting: account.has(Feature.waiting))
    }

    /// The account's folders by id, with their roles (labels have none).
    private func roles(in place: MailboxRef) -> [String: String] {
        let boxes = login(place.login)?.mailboxes[place.account] ?? []
        return Dictionary(boxes.compactMap { box in box.role.map { (box.id, $0) } }, uniquingKeysWith: { a, _ in a })
    }

    /// Your addresses in the account, in lower case.
    private func me(in place: MailboxRef) -> Set<String> {
        guard let login = login(place.login) else { return [] }
        var me = Set((login.identities[place.account] ?? []).map { $0.email.lowercased() })
        if login.accounts.first(where: { $0.id == place.account })?.isPersonal == true { me.insert(login.username.lowercased()) }
        return me
    }

    /// The folder a message is in, as its row's place in a list that mixes folders (a search of all mail, a view).
    private func folderPlace(of email: Email, login: Login, account: String) -> MailboxRef {
        let folders = (login.mailboxes[account] ?? []).filter { $0.role != nil }
        let folder = folders.first { email.mailboxIds[$0.id] == true } ?? folders.first { $0.role == "inbox" }
        return MailboxRef(login: login.id, account: account, mailbox: folder?.id ?? "")
    }

    /// Each sign-in's own Inbox.
    var inboxes: [MailboxRef] {
        logins.compactMap { l in l.personal.flatMap { l.ref(role: "inbox", in: $0.id) } }
    }

    /// Where a conversation in the list lives: the mailbox being shown, or in All Inboxes, its own Inbox (searching all
    /// mail and in a view, the folder its row's message is in).
    func place(of threadId: String) -> MailboxRef? {
        rowsHavePlaces ? rowPlaces[threadId] : selectedMailbox
    }

    private func places(_ ids: Set<String>) -> [MailboxRef: Set<String>] {
        var out: [MailboxRef: Set<String>] = [:]
        for id in ids {
            if let place = place(of: id) { out[place, default: []].insert(id) }
        }
        return out
    }

    // MARK: Signing in

    /// The sign-ins saved on this Mac (their passwords are in the keychain).
    private func saved() -> [(server: URL, username: String)] {
        let defaults = UserDefaults.standard
        if let list = defaults.array(forKey: "logins") as? [[String: String]] {
            return list.compactMap { e in e["server"].flatMap(URL.init(string:)).flatMap { s in e["username"].map { (s, $0) } } }
        }
        // Wren 0.1 had one sign-in, kept here; it carries on as the first.
        guard let server = defaults.string(forKey: "server").flatMap(URL.init(string:)), let username = defaults.string(forKey: "username") else { return [] }
        return [(server, username)]
    }

    private func save() {
        UserDefaults.standard.set(logins.map { ["server": $0.client.server.absoluteString, "username": $0.username] }, forKey: "logins")
    }

    func restore() {
        guard phase == .starting else { return }
        for (server, username) in saved() {
            if let password = Keychain.read(username: username, server: server) { add(JMAPClient(server: server, username: username, password: password)) }
        }
        save()
        if logins.isEmpty { phase = .signedOut }
    }

    func signIn(server: URL, username: String, password: String) async throws {
        let client = JMAPClient(server: server, username: username, password: password)
        try await client.connect()
        try Keychain.save(password, username: username, server: server)
        // To fill in the form next time.
        UserDefaults.standard.set(server.absoluteString, forKey: "server")
        UserDefaults.standard.set(username, forKey: "username")
        signInMessage = nil
        add(client)
        save()
        // The moment to ask: they've just set up their mail.
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
    }

    /// Start using a sign-in (one signed in again replaces itself).
    func add(_ client: JMAPClient) {
        let login = Login(client)
        if let old = self.login(login.id) {
            old.listening?.cancel()
            AdminPanel.shared.signedOut(old)
            logins.removeAll { $0 === old }
        }
        logins.append(login)
        phase = .signedIn
        // With a second sign-in, start from All Inboxes.
        if selectedMailbox == nil || (logins.count == 2 && selectedMailbox == inboxes.first) {
            selectedMailbox = nil
            showFirstMailbox()
        }
        updateDockBadge()
        login.listening = Task { [weak self] in await self?.listen(login) }
    }

    /// Sign out of one sign-in: its app password and the mail kept on this Mac are deleted.
    func remove(_ login: Login, message: String? = nil) {
        guard self.login(login.id) === login else { return }
        login.listening?.cancel()
        // Its admin unlock ends with it, here and on the server.
        AdminPanel.shared.signedOut(login)
        Keychain.delete(username: login.username, server: login.client.server)
        PGP.shared.forget(login)
        decrypted = [:]
        login.cache.delete()
        Spotlight.forget(login: login.id)
        queued.removeAll { $0.place.login == login.id }
        QueuedChange.save(queued)
        // Messages waiting to send go too, unless Wren turned the app password down: then they wait for signing in again.
        if message == nil { outbox.forget(login.id) }
        logins.removeAll { $0 === login }
        if inboxLogin == login.id { inboxLogin = nil }
        if selectedMailbox == .allInboxes {
            let removed = Set(rowPlaces.filter { $0.value.login == login.id }.keys)
            selectedThreads.subtract(removed)
            conversations.removeAll { removed.contains($0.id) }
            selectingAll = false
            listGeneration += 1
            if logins.count > 1 { Task { await loadList() } }
        }
        save()
        undoManager?.removeAllActions()
        if selectedMailbox?.login == login.id || (selectedMailbox == .allInboxes && logins.count < 2) {
            selectedMailbox = nil
            showFirstMailbox()
        }
        updateDockBadge()
        guard logins.isEmpty else {
            if let message { alert = message }
            return
        }
        selectedThreads = []
        conversations = []
        total = 0
        thread = []
        threadId = nil
        threadPlace = nil
        search = ""
        NSApp.dockTile.badgeLabel = nil
        signInMessage = message
        phase = .signedOut
    }

    /// All Inboxes when there are several sign-ins, otherwise the Inbox. The list loads when the selection changes.
    private func showFirstMailbox() {
        guard selectedMailbox == nil else { return }
        selectedMailbox = logins.count > 1 ? .allInboxes : inboxes.first
    }

    /// Stay up to date: refresh whenever Wren says something changed, and reconnect when the stream ends or drops.
    private func listen(_ login: Login) async {
        while !Task.isCancelled {
            do {
                // Each connection fetches the session again, so shared mailboxes that come and go show up.
                let session = try await login.client.connect()
                guard !Task.isCancelled, self.login(login.id) === login else { return }
                login.accounts = session.mailAccounts
                for account in login.accounts { login.identities[account.id] = try await login.client.identities(account: account.id) }
                if let personal = login.personal, personal.hasPreferences == true {
                    login.preferences = try? await login.client.preferences(account: personal.id)
                }
                await sendQueued(login)
                sendOutbox(login)
                connections += 1
                guard !Task.isCancelled, self.login(login.id) === login else { return }
                openPending()
                // Wren sends the current state as soon as the stream opens, so this also loads everything.
                try await login.client.listen { [weak self] changed in await self?.pushed(changed, to: login) }
                guard !Task.isCancelled, self.login(login.id) === login else { return }
                // A clean end is normal server rotation, not a failed request.
            } catch JMAPError.unauthorized(_) {
                guard !Task.isCancelled, self.login(login.id) === login else { return }
                remove(login, message: "Wren didn’t accept the app password for \(login.username). If it was revoked, create a new one in Wren and sign in again.")
                return
            } catch {
                guard !Task.isCancelled, self.login(login.id) === login else { return }
                login.pushConnection.failed(error)
            }
            try? await Task.sleep(for: .seconds(login.pushConnection.nextRetryDelay()))
        }
    }

    private func networkChanged(_ up: Bool) {
        defer { online = up }
        // The first report is how things are at launch, not a change.
        if up, online == false { reconnect() }
    }

    /// Start every sign-in's connection over: after the Mac wakes or the network comes back, the old one is
    /// usually dead but would only time out minutes later, and a retry may be waiting up to a minute.
    func reconnect() {
        // Waking up often brings the network back too; once is enough.
        guard Date.now.timeIntervalSince(lastReconnect) > 5 else { return }
        lastReconnect = .now
        for login in logins {
            login.listening?.cancel()
            login.listening = Task { [weak self] in await self?.listen(login) }
        }
    }

    // MARK: Loading

    /// Load again: the mailboxes of one sign-in (or all), and the list and conversation when they show its mail.
    /// One reload runs at a time; asks that come in while it runs (an action, and the push that follows it) share
    /// the next one. Returns once a reload that started after the ask has finished.
    func refresh(_ only: Login? = nil) async {
        await refresh(logins: only.map { [$0.id] })
    }

    /// The sign-ins holding these places (each action reloads only the sign-ins it changed).
    private func refresh(_ places: some Sequence<MailboxRef>) async {
        await refresh(logins: Set(places.map(\.login)))
    }

    private func refresh(logins ids: Set<String>?, syncing: Set<String> = []) async {
        if !syncing.isEmpty {
            syncLogins.formUnion(syncing)
        } else if let ids {
            reloadLogins.formUnion(ids)
        } else {
            reloadAll = true
        }
        reloadsAsked += 1
        let asked = reloadsAsked
        while reloadsDone < asked {
            if let running = reloading {
                await running.value
                continue
            }
            let all = reloadAll
            let only = reloadLogins
            let sync = syncLogins
            let upTo = reloadsAsked
            reloadAll = false
            reloadLogins = []
            syncLogins = []
            // Bookkeeping happens inside the task, so whoever wakes first after it sees it finished.
            let task = Task { [self] in
                if all || !only.isEmpty { await reload(all ? nil : logins.filter { only.contains($0.id) }) }
                for login in logins where sync.contains(login.id) {
                    // Just loaded in full: what the push said is already showing.
                    if all || only.contains(login.id) {
                        login.states.merge(login.pushedStates) { $1 }
                        login.pushedStates = [:]
                    } else {
                        await self.sync(login)
                    }
                }
                reloadsDone = upTo
                reloading = nil
            }
            reloading = task
            await task.value
        }
    }

    /// Goes up after each reload, so a conversation in a window of its own loads again too.
    private(set) var reloads = 0

    private func reload(_ only: [Login]?) async {
        defer { reloads += 1 }
        for login in only ?? logins {
            do {
                for account in login.accounts {
                    login.mailboxes[account.id] = try await login.client.mailboxes(account: account.id)
                    await loadScheduled(login, account: account.id)
                }
                if let personal = login.personal, personal.capabilities.contains(Capability.quota) { login.quota = try await login.client.quota(account: personal.id) }
                guard self.login(login.id) === login else { continue }
                login.cache.state = .init(accounts: login.accounts, mailboxes: login.mailboxes, identities: login.identities)
                login.problem = nil
                lastUpdated = .now
            } catch {
                login.problem = error.localizedDescription
            }
            await notifyNewMail(login)
        }
        updateDockBadge()
        let touched = only.map { Set($0.map(\.id)) }
        if let ref = selectedMailbox, ref != .allInboxes, login(ref.login)?.mailboxes[ref.account] != nil, mailbox(ref) == nil { selectedMailbox = nil }
        if selectedMailbox == nil {
            showFirstMailbox()
        } else if touched == nil || selectedMailbox == .allInboxes || touched?.contains(selectedMailbox?.login ?? "") == true {
            await loadList()
        }
        if let threadId, touched == nil || touched?.contains(threadPlace?.login ?? "") == true { await loadThread(threadId) }
    }

    // MARK: Keeping up with the server

    /// The push stream said these accounts changed. The first time (nothing to compare with) everything loads;
    /// after that only what changed does (`sync`).
    private func pushed(_ changed: [String: String], to login: Login) async {
        guard !Task.isCancelled, self.login(login.id) === login else { return }
        login.pushConnection.receivedState()
        let fresh = changed.filter { account, state in login.states[account] != state && login.accounts.contains { $0.id == account } }
        if changed.isEmpty || login.states.isEmpty || login.problem != nil {
            // Retry a failed mail load even if the server state is unchanged. A working push alone
            // must not hide that error; only the successful reload below can clear it.
            login.states.merge(changed) { $1 }
            return await refresh(login)
        }
        guard !fresh.isEmpty else { return }
        login.pushedStates.merge(fresh) { $1 }
        await refresh(logins: nil, syncing: [login.id])
    }

    /// Bring a sign-in up to date with only what changed since the last push: each changed account's mailbox counts,
    /// the list's rows patched in place when only flags or read state changed (searched again when mail came, went or
    /// moved), and the open conversation only when its own messages changed. Falls back to loading it all.
    private func sync(_ login: Login) async {
        let pushed = login.pushedStates
        login.pushedStates = [:]
        var listChanged = false, threadChanged = false, arrived = false
        do {
            for (account, newState) in pushed {
                guard let old = login.states[account] else { throw JMAPError.method("cannotCalculateChanges", nil) }
                let changes = try await login.client.emailChanges(account: account, since: old)
                login.mailboxes[account] = try await login.client.mailboxes(account: account)
                await loadScheduled(login, account: account)
                guard self.login(login.id) === login else { return }
                login.states[account] = changes.newState == old ? newState : changes.newState
                guard !changes.isEmpty else { continue }
                if !changes.created.isEmpty { arrived = true }
                let shown = listShows(login, account: account)
                let open = threadPlace.map { $0.login == login.id && $0.account == account } ?? false
                guard shown || open else { continue }
                let fetched = try await login.client.emails(changes.created + changes.updated, account: account)
                guard self.login(login.id) === login else { return }
                if shown {
                    // A view gains and loses conversations as stars and Important change, too.
                    if !changes.created.isEmpty || !changes.destroyed.isEmpty || searchingEverywhere || selectedView != nil {
                        listChanged = true
                    } else if !patchRows(fetched.filter { changes.updated.contains($0.id) }, login: login, account: account) {
                        listChanged = true
                    }
                }
                if open, let threadId {
                    let mine = Set(thread.map(\.id))
                    if fetched.contains(where: { $0.threadId == threadId }) || changes.destroyed.contains(where: mine.contains) { threadChanged = true }
                }
            }
        } catch {
            if Self.isOffline(error) {
                login.problem = error.localizedDescription
                return
            }
            // Too old to follow, or the server doesn't keep changes: load it all, from the newest state.
            login.states.merge(pushed) { $1 }
            await reload([login])
            return
        }
        login.cache.state = .init(accounts: login.accounts, mailboxes: login.mailboxes, identities: login.identities)
        login.problem = nil
        if arrived {
            if let personal = login.personal, personal.capabilities.contains(Capability.quota) { login.quota = try? await login.client.quota(account: personal.id) }
            await notifyNewMail(login)
        }
        updateDockBadge()
        if listChanged { await loadList() }
        if threadChanged, let threadId { await loadThread(threadId) }
        reloads += 1
    }

    /// Whether the list has rows from this account.
    private func listShows(_ login: Login, account: String) -> Bool {
        guard let ref = selectedMailbox else { return false }
        if ref == .allInboxes, let inboxLogin, login.id != inboxLogin { return false }
        if searchingEverywhere { return true }
        if ref == .allInboxes { return inboxes.contains { $0.login == login.id && $0.account == account } }
        return ref.login == login.id && ref.account == account
    }

    /// Changed messages, applied to the rows they show in. False when the list has to be searched again instead
    /// (a message came into a mailbox being shown, or the one a row shows left it).
    private func patchRows(_ emails: [Email], login: Login, account: String) -> Bool {
        let shown = (selectedMailbox == .allInboxes ? shownInboxes : [selectedMailbox].compactMap { $0 }).filter { $0.login == login.id && $0.account == account }
        for email in emails {
            if let i = conversations.firstIndex(where: { $0.email.id == email.id }) {
                guard let place = place(of: conversations[i].id), email.mailboxIds[place.mailbox] == true else { return false }
                let previous = conversations[i].email
                if previous.pinned != email.pinned || previous.nudged != email.nudged || previous.followUpAt != email.followUpAt { return false }
                conversations[i].email.keywords = email.keywords
                conversations[i].email.mailboxIds = email.mailboxIds
                conversations[i].update(member: email)
            } else if let i = conversations.firstIndex(where: { $0.id == email.threadId }) {
                // A newer message of a conversation in the list, now in its mailbox, becomes the row.
                let row = conversations[i]
                guard let place = place(of: row.id) else { return false }
                if email.mailboxIds[place.mailbox] == true, (email.receivedAt ?? .distantPast) > (row.email.receivedAt ?? .distantPast) { return false }
                // Another of its messages: who the row names, and which of them is bold, may change.
                conversations[i].update(member: email)
            } else if shown.contains(where: { email.mailboxIds[$0.mailbox] == true }) {
                return false
            }
        }
        return true
    }

    /// Show the selected mailbox from the top: what it showed last time, then what's on the server.
    func showMailbox() async {
        if selectedMailbox != .allInboxes { inboxLogin = nil }
        completeListKey = nil
        selectingAll = false
        selectedThreads = openAfterLoad.map { [$0] } ?? []
        openAfterLoad = nil
        conversations = []
        total = 0
        limit = 50
        rowPlaces = [:]
        listFilter = .none
        if let ref = selectedMailbox, ref != .allInboxes, inboxFilter(for: ref).category == nil, let cached = login(ref.login)?.cache.list(account: ref.account, mailbox: ref.mailbox) {
            conversations = withQueued(cached.conversations, in: ref)
            total = cached.total
        }
        listEpoch += 1
        await loadList()
    }

    /// Show another Inbox tab.
    func selectInboxTab(_ tab: InboxTab) async {
        guard tab != inboxTab else { return }
        inboxTab = tab
        selectingAll = false
        selectedThreads = []
        limit = 50
        listEpoch += 1
        await loadList()
    }

    /// Show only unread mail, or everything again.
    func toggleUnreadOnly() async {
        await setListFilter(listFilter == .unread ? .none : .unread)
    }

    /// Narrow the list to unread, starred, sent to me or with attachments mail, or show everything again.
    func setListFilter(_ filter: ListFilter) async {
        guard filter != listFilter else { return }
        listFilter = filter
        selectingAll = false
        limit = 50
        await loadList()
    }

    /// Sort the list by another property, or the other way round (kept in the preferences the View menu shows).
    func setListSort(_ sort: ListSort, newestFirst: Bool) async {
        UserDefaults.standard.set(sort.rawValue, forKey: ListPrefs.sortKey)
        UserDefaults.standard.set(newestFirst, forKey: ListPrefs.newestFirstKey)
        selectingAll = false
        limit = 50
        listEpoch += 1
        await loadList()
    }

    /// Whether `a` comes before `b` in the list's sort, for rows that come from more than one query. Mail's size
    /// isn't loaded with a row, so a list sorted by it merges by date.
    private func comesBefore(_ a: Conversation, _ b: Conversation, by sort: ListSort, newestFirst: Bool) -> Bool {
        if currentRole == "inbox", search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           (a.email.pinned == true) != (b.email.pinned == true) {
            return a.email.pinned == true
        }
        func name(_ c: Conversation) -> String { (c.email.from?.first?.displayName ?? "").lowercased() }
        func date(_ c: Conversation) -> Date { c.email.receivedAt ?? .distantPast }
        switch sort {
        case .from where name(a) != name(b):
            return newestFirst ? name(a) < name(b) : name(a) > name(b)
        case .subject where (a.email.subject ?? "").lowercased() != (b.email.subject ?? "").lowercased():
            let x = (a.email.subject ?? "").lowercased()
            let y = (b.email.subject ?? "").lowercased()
            return newestFirst ? x < y : x > y
        case .date, .size:
            if date(a) != date(b) { return newestFirst ? date(a) > date(b) : date(a) < date(b) }
            return false
        default:
            return date(a) > date(b)
        }
    }

    func loadList() async {
        guard let ref = selectedMailbox else { return }
        listGeneration += 1
        let generation = listGeneration
        let requestedKey = listKey
        var complete = true
        let unreadOnly = self.unreadOnly
        let filter = listFilter
        let sort = ListPrefs.sort
        let newestFirst = ListPrefs.newestFirst
        let defaultOrder = sort == .date && newestFirst
        isLoading = true
        defer { if generation == listGeneration { isLoading = false } }
        var rows: [(conversation: Conversation, place: MailboxRef)] = []
        var total = 0
        var loaded = false
        let typed = search
        let searching = !typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let everywhere = searchingEverywhere
        // Older servers and the offline cache may lack some conditions. Skip those
        // accounts instead of silently showing everything matching the remaining terms.
        var missingTerms: [String] = []
        if !everywhere, MailView(id: ref.mailbox) == .scheduled, let login = login(ref.login) {
            // Scheduled isn't a search: it's the messages waiting to go out (kept for its count and for Stop Sending
            // and Edit), all of them, or those whose subject or recipients have the words typed.
            do {
                let found = try await login.client.scheduledConversations(account: ref.account)
                guard !Task.isCancelled, generation == listGeneration else { return }
                login.scheduled[ref.account] = found.submissions
                if self.login(login.id) === login {
                    let list = found.list.filter { $0.matches(typed) }
                    rows += list.map { ($0, folderPlace(of: $0.email, login: login, account: ref.account)) }
                    total += list.count
                    loaded = true
                }
            } catch {
                guard !Task.isCancelled, generation == listGeneration else { return }
                complete = false
                login.problem = error.localizedDescription
            }
        }
        for query in listQueries(ref) {
            if let missing = query.search?.unsupported, !missing.isEmpty {
                missingTerms += missing.filter { !missingTerms.contains($0) }
                loaded = true
                continue
            }
            let login = query.login
            do {
                let supportsPins = login.accounts.first { $0.id == query.account }?.has(Feature.pins) == true
                let pinnedFirst = supportsPins && !searching && mailbox(query.place)?.role == "inbox"
                let order = MailView.prioritized(sort.comparators(newestFirst: newestFirst), pins: pinnedFirst, waiting: query.waiting)
                let page = try await login.client.conversations(
                    account: query.account, mailbox: query.place?.mailbox, excluding: query.excluding, keyword: query.keyword,
                    search: query.search?.filter, unreadOnly: unreadOnly, category: query.category, nudged: query.nudged,
                    extra: query.waitingFilter + filter.conditions(addresses: ownAddresses(query)), sort: order, limit: limit
                )
                guard !Task.isCancelled, generation == listGeneration else { return }
                guard self.login(login.id) === login else { complete = false; continue }
                // Searching all mail and in a view, each row lives in the folder its message is in.
                rows += page.list.map { ($0, query.place ?? folderPlace(of: $0.email, login: login, account: query.account)) }
                total += page.total
                loaded = true
                if let place = query.place, !searching, filter == .none, defaultOrder, query.category == nil {
                    login.cache.saveList(.init(conversations: page.list, total: page.total), account: place.account, mailbox: place.mailbox)
                    Spotlight.index(page.list, in: place)
                }
            } catch {
                guard !Task.isCancelled, generation == listGeneration else { return }
                complete = false
                login.problem = error.localizedDescription
                // Offline: the list from last time.
                if let place = query.place, !searching, filter == .none, query.category == nil, let cached = login.cache.list(account: place.account, mailbox: place.mailbox) {
                    rows += withQueued(cached.conversations, in: place).map { ($0, place) }
                    total += cached.total
                    loaded = true
                } else if searching, filter == .none, query.category == nil, query.keyword == nil, !query.nudged, !query.waiting,
                          let found = login.cache.search(
                              typed.trimmingCharacters(in: .whitespacesAndNewlines), account: query.account, mailboxes: login.mailboxes[query.account] ?? [],
                              in: query.place?.mailbox, excluding: query.excluding, unreadOnly: unreadOnly, limit: limit
                          ) {
                    if found.unsupported.isEmpty {
                        rows += found.list.conversations.map { ($0, query.place ?? folderPlace(of: $0.email, login: login, account: query.account)) }
                        total += found.list.total
                    } else {
                        missingTerms += found.unsupported.filter { !missingTerms.contains($0) }
                    }
                    loaded = true
                }
            }
        }
        // Never extend a partial or cached selection to an account that reconnects later.
        guard !Task.isCancelled, generation == listGeneration, requestedKey == listKey else { return }
        completeListKey = loaded && complete && missingTerms.isEmpty ? requestedKey : nil
        if completeListKey == nil { selectingAll = false }
        guard loaded else { return }
        if ref == .allInboxes || everywhere {
            rows.sort { comesBefore($0.conversation, $1.conversation, by: sort, newestFirst: newestFirst) }
        }
        rows = Array(rows.prefix(limit))
        if filter == .unread, missingTerms.isEmpty {
            // What's selected stays in the list once reading it has marked it read, as in Mail.
            let listed = Set(rows.map(\.conversation.id))
            let kept = conversations.filter { selectedThreads.contains($0.id) && !listed.contains($0.id) }
            for row in kept {
                if let place = place(of: row.id) { rows.append((row, place)) }
            }
            if !kept.isEmpty { rows.sort { comesBefore($0.conversation, $1.conversation, by: sort, newestFirst: newestFirst) } }
        }
        // Rows arriving in an empty list: nothing on screen to keep in place.
        if conversations.isEmpty, !rows.isEmpty { listEpoch += 1 }
        conversations = rows.map(\.conversation)
        rowPlaces = Dictionary(rows.map { ($0.conversation.id, $0.place) }, uniquingKeysWith: { a, _ in a })
        self.total = total
        unsearchable = searching ? missingTerms : []
        refreshTabCounts()
        // "Select all" takes in rows that come later (more of the list, new mail), until the list shows something else.
        if selectingAll {
            if selectingAllKey == listKey { selectedThreads = Set(conversations.map(\.id)) } else { selectingAll = false }
        }
    }

    /// What the list asks one account for (see JMAPClient.listFilter): its mail in one mailbox, or with `place` nil
    /// all its mail but `excluding` (a search of all mail, a view), maybe only mail with `keyword`, and what a search
    /// finds there.
    private struct ListQuery {
        let login: Login
        let account: String
        /// The mailbox the rows are shown from; nil when each is shown from the folder its message is in.
        var place: MailboxRef?
        var excluding: [String] = []
        var keyword: String?
        var search: SearchQuery?
        /// The Inbox tab shown, and whether nudged sent mail comes with it (see MailStore+InboxTabs).
        var category: String?
        var nudged = false
        var waiting = false
        var waitingFilter: [JSON] { waiting ? [["waiting": true]] : [] }

        func filter(unreadOnly: Bool, extra: [JSON] = []) -> JSON {
            JMAPClient.listFilter(mailbox: place?.mailbox, excluding: excluding, keyword: keyword, unreadOnly: unreadOnly, search: search?.filter, category: category, nudged: nudged, extra: waitingFilter + extra)
        }
    }

    /// The addresses of an account's own identities (for the Sent to Me filter).
    private func ownAddresses(_ query: ListQuery) -> [String] {
        (query.login.identities[query.account] ?? []).map(\.email)
    }

    /// The list's queries, one for each account it shows (none for Scheduled, which isn't a search). The search is
    /// read in each account, whose labels differ. A search of all mail leaves Trash and Spam out unless its words say
    /// where to look, as on the web (in:anywhere takes them in too); in a view it keeps to the view's mail.
    private func listQueries(_ ref: MailboxRef) -> [ListQuery] {
        let text = search.trimmingCharacters(in: .whitespacesAndNewlines)
        func parsed(_ login: Login, _ account: String) -> SearchQuery? {
            guard !text.isEmpty else { return nil }
            let features = login.accounts.first { $0.id == account }?.features ?? []
            return SearchQuery(text, mailboxes: login.mailboxes[account] ?? [], features: features)
        }
        if searchingEverywhere {
            return combinedLogins.flatMap { login in
                login.accounts.map { account -> ListQuery in
                    let query = parsed(login, account.id)
                    let bins = (login.mailboxes[account.id] ?? []).filter { ["trash", "junk"].contains($0.role ?? "") }.map(\.id)
                    return ListQuery(login: login, account: account.id, excluding: query?.scoped == true ? [] : bins, search: query)
                }
            }
        }
        if let view = MailView(id: ref.mailbox) {
            guard let found = view.search, let login = login(ref.login) else { return [] }
            if view == .waiting, mailbox(ref) == nil { return [] }
            let excluding = view.excluded(roles: roles(in: ref))
            return [ListQuery(login: login, account: ref.account, excluding: excluding, keyword: found.keyword, search: parsed(login, ref.account), waiting: view == .waiting)]
        }
        return (ref == .allInboxes ? shownInboxes : [ref]).compactMap { place in
            login(place.login).map { login in
                let extra = inboxFilter(for: place)
                return ListQuery(login: login, account: place.account, place: place, search: parsed(login, place.account), category: extra.category, nudged: extra.nudged)
            }
        }
    }

    /// Whether a search's words say where to look (in:sent, in:anywhere), worked out once for each search typed.
    private func saysWhere(_ text: String) -> Bool {
        if saidWhere.text != text { saidWhere = (text, SearchQuery(text, mailboxes: []).scoped) }
        return saidWhere.scoped
    }

    /// Bring an account's messages waiting to go out up to date (Scheduled's count). They stay as they were when the
    /// server can't say; accounts that can't send have none.
    private func loadScheduled(_ login: Login, account: String) async {
        guard login.accounts.first(where: { $0.id == account })?.canSend != false,
              let list = try? await login.client.pendingSubmissions(account: account) else { return }
        login.scheduled[account] = list
    }

    /// The next page. False when nothing more came (the server couldn't be reached), so the list offers to try again.
    @discardableResult
    func loadMore() async -> Bool {
        // A load already running (a refresh) finishes first; then this one asks for more.
        while isLoading { try? await Task.sleep(for: .milliseconds(100)) }
        guard conversations.count < total else { return true }
        let before = conversations.count
        limit += 50
        await loadList()
        return conversations.count > before
    }

    /// Open a conversation in the reader (nil closes it). Reading marks it read, as in Mail.
    func open(_ id: String?) async {
        threadId = id
        guard let id else {
            thread = []
            threadPlace = nil
            return
        }
        if thread.first?.threadId != id {
            thread = []
            unreadWhenOpened = []
            threadPlace = place(of: id)
            // Opened before: show it now, then bring it up to date.
            if let place = threadPlace, let cached = login(place.login)?.cache.thread(id) { thread = visible(cached, in: place) }
        }
        await loadThread(id)
        // Another conversation was chosen while this one loaded; it does its own reading.
        guard threadId == id else { return }
        let unread = thread.filter(\.isUnread)
        unreadWhenOpened.formUnion(unread.map(\.id))
        if unread.isEmpty { return }
        switch Self.markReadWhen {
        case "never":
            return
        case "delay":
            try? await Task.sleep(for: .seconds(3))
            // Closed or changed during the wait: stays unread.
            guard threadId == id else { return }
            await markRead(thread.filter(\.isUnread))
        default:
            await markRead(unread)
        }
    }

    /// Settings → Viewing → Mark messages as read: "open" (default), "delay" or "never".
    static var markReadWhen: String { UserDefaults.standard.string(forKey: "markReadWhen") ?? "open" }
    /// Settings → Viewing: select the next row after archiving or deleting.
    static var selectsNextAfterRemove: Bool { UserDefaults.standard.object(forKey: "selectNextAfterRemove") as? Bool ?? true }
    /// Settings → Viewing: "trash" (default) or "archive".
    static var deleteGoesTo: String { UserDefaults.standard.string(forKey: "deleteGoesTo") ?? "trash" }

    private func loadThread(_ id: String) async {
        guard let place = threadPlace, let login = login(place.login) else { return }
        do {
            let emails = try await login.client.conversation(account: place.account, threadId: id)
            guard threadId == id, self.login(login.id) === login else { return }
            login.cache.saveThread(emails, id: id)
            thread = visible(emails, in: place)
        } catch {
            if threadId == id { login.problem = error.localizedDescription }
        }
    }

    /// Messages in the Trash stay out of view, unless you're looking at the Trash.
    private func visible(_ emails: [Email], in place: MailboxRef) -> [Email] {
        let trash = mailbox(role: "trash", in: place)?.id
        let showTrash = mailbox(place)?.role == "trash"
        return emails.filter { email in showTrash || trash.map { email.mailboxIds[$0] != true } ?? true }
    }

    /// The raw source of a message (the newest in the reader, by default).
    func sourceKey(of email: Email? = nil, in place: MailboxRef? = nil) -> RawSourceKey? {
        guard let email = email ?? replyTarget, let blobId = email.blobId, let place = place ?? threadPlace else { return nil }
        return RawSourceKey(place: place, blobId: blobId, subject: email.subject ?? "")
    }

    /// A conversation from the list in a window of its own.
    func openInWindow(_ id: String) {
        guard let place = place(of: id) else { return }
        openWindow?(id: "conversation", value: OpenConversation(place: place, threadId: id))
    }

    /// The messages of a conversation in a window of its own (the Trash's hidden, unless it's in the Trash).
    func messages(_ c: OpenConversation) async throws -> [Email] {
        guard let login = login(c.place.login) else { throw NotConnected() }
        return visible(try await login.client.conversation(account: c.place.account, threadId: c.threadId), in: c.place)
    }

    /// Bring up a conversation in a mailbox, such as new mail whose notification was clicked.
    func show(_ threadId: String, in ref: MailboxRef) {
        search = ""
        if selectedMailbox == ref || (selectedMailbox == .allInboxes && shownInboxes.contains(ref) && rowPlaces[threadId] == ref) {
            selectedThreads = [threadId]
        } else {
            // Changing mailbox clears the selection when the list loads; this one is selected then.
            openAfterLoad = threadId
            selectedMailbox = ref
        }
        if let openWindow { openWindow(id: "main") }
        NSApp.activate()
    }

    /// A conversation chosen in Spotlight, in the mailbox it's in now: the Inbox if it's there.
    func showFound(_ id: String) async {
        guard let found = Spotlight.found(id), let login = login(found.login) else { return }
        guard let emails = try? await login.client.conversation(account: found.account, threadId: found.threadId) else { return }
        let folders = (login.mailboxes[found.account] ?? []).filter { $0.role != nil }
        let newest = emails.max { ($0.receivedAt ?? .distantPast) < ($1.receivedAt ?? .distantPast) }
        let inbox = folders.first { folder in folder.role == "inbox" && emails.contains { $0.mailboxIds[folder.id] == true } }
        // Deleted since it was seen.
        guard let here = inbox ?? folders.first(where: { newest?.mailboxIds[$0.id] == true }) else { return Spotlight.forget(id) }
        show(found.threadId, in: MailboxRef(login: login.id, account: found.account, mailbox: here.id))
    }

    /// Whether the first sign-in is connected (or has what was kept from last time), waiting up to 10 seconds; for
    /// Shortcuts, which can launch Wren before its window has started the sign-ins.
    func ready() async -> Bool {
        restore()
        for _ in 0..<50 {
            if let login = logins.first, let personal = login.personal, login.identities[personal.id] != nil, login.mailboxes[personal.id] != nil {
                return true
            }
            if phase == .signedOut { return false }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return false
    }

    /// A folder of the first sign-in's own account, or All Inboxes for the Inbox when there are several (Shortcuts).
    func select(role: String) {
        if role == "inbox", logins.count > 1 {
            selectedMailbox = .allInboxes
        } else if let login = logins.first, let personal = login.personal, let ref = login.ref(role: role, in: personal.id) {
            selectedMailbox = ref
        }
        if let openWindow { openWindow(id: "main") }
        NSApp.activate()
    }

    /// A view of the sidebar (Starred, All Mail) in the account being shown, or the first sign-in's own.
    func select(view: MailView) {
        if let ref = selectedMailbox, ref != .allInboxes, login(ref.login)?.accounts.first(where: { $0.id == ref.account })?.canSend != false {
            selectedMailbox = MailboxRef(login: ref.login, account: ref.account, mailbox: view.id)
        } else if let login = logins.first, let personal = login.personal {
            selectedMailbox = MailboxRef(login: login.id, account: personal.id, mailbox: view.id)
        }
    }

    // MARK: Changing mail

    /// The messages an action on these conversations applies to: the ones in the mailbox each is shown from.
    private func targets(_ ids: Set<String>, in place: MailboxRef) async throws -> [Email] {
        guard let login = login(place.login) else { throw NotConnected() }
        return try await login.client.members(account: place.account, threadIds: Array(ids)).filter { $0.mailboxIds[place.mailbox] == true }
    }

    /// Every message of these conversations but drafts: what an action on whole conversations may change (in a view,
    /// and snoozing), as on the web. Which of them it does change is up to the action (see WholeConversation).
    private func wholeTargets(_ ids: Set<String>, in place: MailboxRef) async throws -> [Email] {
        guard let login = login(place.login) else { throw NotConnected() }
        let all = try await login.client.members(account: place.account, threadIds: Array(ids))
        return WholeConversation.messages(all, roles: roles(in: place))
    }

    private func update(_ emails: [Email], in place: MailboxRef, _ patch: (Email) -> JSON) async throws {
        guard let login = login(place.login) else { throw NotConnected() }
        try await login.client.update(account: place.account, Dictionary(emails.map { ($0.id, patch($0)) }, uniquingKeysWith: { a, _ in a }))
    }

    // MARK: Changes made offline

    /// Changes made while the server couldn't be reached, oldest first; sent when it's back (also after quitting).
    private(set) var queued: [QueuedChange] = QueuedChange.load()
    /// Goes up each time a sign-in connects to Wren, so message windows save then what they couldn't offline.
    private(set) var connections = 0
    /// Messages sent while Wren couldn't be reached, waiting on this Mac to go out (see Outbox.swift).
    let outbox = Outbox()

    static func isOffline(_ error: Error) -> Bool {
        guard let error = error as? URLError else { return false }
        return [.notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed,
                .timedOut, .internationalRoamingOff, .dataNotAllowed, .secureConnectionFailed].contains(error.code)
    }

    /// Make a change on the server now; offline, keep it to send later. Returns the messages it changed (nil when
    /// it waits, or failed).
    @discardableResult
    private func apply(_ change: QueuedChange) async -> [Email]? {
        do {
            return try await perform(change)
        } catch {
            if Self.isOffline(error) {
                enqueue(change)
            } else {
                alert = error.localizedDescription
            }
            return nil
        }
    }

    private func enqueue(_ change: QueuedChange) {
        queued.append(change)
        QueuedChange.save(queued)
    }

    /// One change on the server, worked out from what's there now (so one made offline still does the right thing).
    private func perform(_ change: QueuedChange) async throws -> [Email] {
        let place = change.place
        let ids = Set(change.threadIds)
        // Snoozing always takes the conversation's Inbox and Archive mail, wherever it's asked for, as on the web.
        let whole = change.whole == true || change.kind == .snooze
        var emails = try await (whole ? wholeTargets(ids, in: place) : targets(ids, in: place))
        let newest = Dictionary(grouping: emails, by: \.threadId).values.compactMap { $0.max { ($0.receivedAt ?? .distantPast) < ($1.receivedAt ?? .distantPast) } }
        switch change.kind {
        case .move:
            guard let role = change.role, let target = mailbox(role: role, in: place), whole || target.id != place.mailbox else { return [] }
            let folders = folders(in: place)
            if whole { emails = WholeConversation.moving(emails, to: role, roles: roles(in: place), me: me(in: place)) }
            try await update(emails, in: place) { Patch.move($0, to: target.id, folders: folders) }
        case .read:
            // Marking unread marks the newest message, as Mail does; marking read covers the whole conversation.
            let read = change.on ?? true
            try await update(read ? emails.filter(\.isUnread) : newest, in: place) { _ in Patch.keyword("$seen", read) }
        case .flag:
            // A star goes on the newest message; taking it off takes every star off the conversation.
            let star = change.on ?? true
            try await update(star ? newest : emails.filter(\.isFlagged), in: place) { _ in Patch.keyword("$flagged", star) }
        case .important:
            // Important, or not, is the whole conversation, as on the web.
            let important = change.on ?? true
            try await update(emails.filter { $0.isImportant != important }, in: place) { _ in Patch.keyword("$important", important) }
        case .label:
            guard let label = change.label else { return [] }
            try await update(emails, in: place) { _ in Patch.label(label, change.on ?? true) }
        case .snooze:
            guard let until = change.until, let snoozed = mailbox(role: "snoozed", in: place) else { return [] }
            let folders = folders(in: place)
            emails = WholeConversation.snoozing(emails, roles: roles(in: place))
            try await update(emails, in: place) { Patch.snooze($0, until: until, snoozedMailbox: snoozed.id, folders: folders) }
        }
        return emails
    }

    /// Send what was changed offline in one sign-in, in order, once it's connected again. A change the server refuses
    /// (the mail was deleted meanwhile, say) is dropped and said under the sidebar.
    private func sendQueued(_ login: Login) async {
        var sent = false
        for change in queued where change.place.login == login.id {
            do {
                _ = try await perform(change)
            } catch {
                if Self.isOffline(error) { break }
                login.problem = "A change made offline couldn’t be saved: \(error.localizedDescription)"
            }
            queued.removeAll { $0.id == change.id }
            sent = true
        }
        if sent { QueuedChange.save(queued) }
    }

    /// A list kept from last time, with the changes still waiting applied, so it shows what you did offline.
    private func withQueued(_ list: [Conversation], in place: MailboxRef) -> [Conversation] {
        var list = list
        for change in queued where change.place.login == place.login && change.place.account == place.account {
            let ids = Set(change.threadIds)
            switch change.kind {
            case .move, .snooze:
                if change.place.mailbox == place.mailbox { list.removeAll { ids.contains($0.id) } }
            case .label where change.on == false && change.label == place.mailbox:
                list.removeAll { ids.contains($0.id) }
            case .read, .flag, .important:
                // On the messages `perform` changes: the newest one when marking unread or adding a star.
                let on = change.on == true
                let keyword = change.kind == .read ? "$seen" : change.kind == .flag ? "$flagged" : "$important"
                let newestOnly = change.kind == .read ? !on : change.kind == .flag && on
                for i in list.indices where ids.contains(list[i].id) { list[i].setKeyword(keyword, on, in: change.place.mailbox, newestOnly: newestOnly) }
            default:
                break
            }
        }
        return list
    }

    /// How many changes are waiting for a sign-in's connection.
    func queuedCount(_ login: Login) -> Int { queued.filter { $0.place.login == login.id }.count }

    func archive(_ ids: Set<String>, in place: MailboxRef? = nil) async {
        await move(ids, in: place, to: "archive", actionName: "Archive")
    }

    /// To the Trash; in the Trash, delete for good after asking.
    func trash(_ ids: Set<String>, in place: MailboxRef? = nil) async {
        let toArchive = Self.deleteGoesTo == "archive"
        // From a conversation window, never from the Trash itself (it has no Delete Forever).
        if let place {
            let role = mailbox(place)?.role
            if toArchive, role != "archive", role != "trash", role != "scheduled" { return await archive(ids, in: place) }
            return await move(ids, in: place, to: "trash", actionName: "Move to Trash")
        }
        // Mail waiting to go out is stopped, not moved.
        guard selectedView != .scheduled else { return }
        if toArchive, !deletesForever, currentRole != "archive" { return await archive(ids) }
        if deletesForever {
            deletingAll = isAll(ids)
            confirmingDelete = ids
        } else {
            await move(ids, to: "trash", actionName: "Move to Trash")
        }
    }

    /// Whether Trash deletes for good here: in the Trash itself, not in a search of all mail (whose rows are mostly
    /// elsewhere; they're moved to the Trash).
    var deletesForever: Bool { currentRole == "trash" && !searchingEverywhere }

    /// To Spam; in Spam, back to the Inbox. Wren learns from both.
    func junk(_ ids: Set<String>) async {
        if currentRole == "junk" { await move(ids, to: "inbox", actionName: "Not Junk") } else { await move(ids, to: "junk", actionName: "Move to Junk") }
    }

    func moveToInbox(_ ids: Set<String>) async {
        await move(ids, to: "inbox", actionName: "Move to Inbox")
    }

    /// The folder last chosen in Move to, for Message → Move Again.
    var lastMoveFolder: String?

    /// The folders conversations can be moved to from Move to: Inbox, Archive, Junk and Trash, less the one they're in.
    /// Drafts and Sent keep their own (Trash only); mail in Scheduled isn't moved, only stopped.
    var moveTargets: [String] {
        guard let role = currentRole, !["drafts", "sent", "scheduled"].contains(role) else { return [] }
        return ["inbox", "archive", "junk", "trash"].filter { $0 != role }
    }

    /// Whether Move to Inbox is the way back from here (Archive, Trash and Snoozed; Junk has Not Junk).
    var canMoveToInbox: Bool { ["archive", "trash", "snoozed"].contains(currentRole ?? "") }

    /// Whether the menus offer Move to Inbox: the way back, and in Starred, Important and All Mail, where the
    /// conversations' archived mail goes back to the Inbox.
    var offersMoveToInbox: Bool { canMoveToInbox || (selectedView.map { $0 != .scheduled } ?? false) }

    static func folderName(_ role: String) -> String {
        switch role {
        case "inbox": "Inbox"
        case "archive": "Archive"
        case "junk": "Junk"
        case "trash": "Trash"
        default: role.capitalized
        }
    }

    /// To a folder chosen in Move to. Message → Move Again repeats the last one.
    func move(_ ids: Set<String>, toFolder role: String) async {
        lastMoveFolder = role
        if role == "trash" { return await trash(ids) }
        await move(ids, to: role, actionName: "Move to \(Self.folderName(role))")
    }

    /// Conversations from where they're shown (or from `only`, for a notification) to the folder with this role.
    private func move(_ ids: Set<String>, in only: MailboxRef? = nil, to role: String, actionName: String) async {
        // Mail waiting to go out is stopped, not moved.
        if only == nil, selectedView == .scheduled { return }
        if only == nil, isAll(ids) { return await changeAll(.move(role)) }
        // In a view each whole conversation moves, as on the web, and it stays in the view when it's archived or
        // back in the Inbox (views leave out only Spam, Trash and, but for Starred, Drafts).
        let whole = only == nil && wholeConversations
        var moves: [(place: MailboxRef, ids: Set<String>, target: String)] = []
        for (place, ids) in only.map({ [$0: ids] }) ?? places(ids) {
            if let target = mailbox(role: role, in: place), whole || target.id != place.mailbox { moves.append((place, ids, target.id)) }
        }
        guard !moves.isEmpty else { return }
        if !whole || !["archive", "inbox"].contains(role) { removeFromList(Set(moves.flatMap { $0.ids })) }
        var moved: [(emails: [Email], place: MailboxRef)] = []
        for move in moves {
            // Offline, it waits to be sent (and can't be undone, as nothing has happened yet).
            if let emails = await apply(QueuedChange(.move, in: move.place, ids: move.ids, role: role, whole: whole)) { moved.append((emails, move.place)) }
        }
        if !moved.isEmpty {
            let done = moved
            undoManager?.registerUndo(withTarget: self) { store in
                Task { await store.putBack(done) }
            }
            undoManager?.setActionName(actionName)
        }
        await refresh(moves.map(\.place))
    }

    /// Undo a move: back where each message was (snoozed ones come back to the Inbox).
    private func putBack(_ moved: [(emails: [Email], place: MailboxRef)]) async {
        do {
            for (emails, place) in moved {
                guard let inbox = mailbox(role: "inbox", in: place) else { continue }
                let folders = folders(in: place)
                let snoozed = mailbox(role: "snoozed", in: place)?.id
                try await update(emails, in: place) { e in
                    let wasSnoozed = snoozed.map { e.mailboxIds[$0] == true } ?? false
                    return wasSnoozed ? Patch.move(e, to: inbox.id, folders: folders) : Patch.restore(e)
                }
            }
        } catch {
            alert = error.localizedDescription
        }
        await refresh(moved.map(\.place))
    }

    func deleteForever(_ ids: Set<String>) async {
        if deletingAll {
            deletingAll = false
            return await changeAll(.destroy)
        }
        let groups = places(ids)
        removeFromList(ids)
        do {
            // Only ever what's in the Trash or Spam.
            for (place, ids) in groups where ["trash", "junk"].contains(roles(in: place)[place.mailbox] ?? "") {
                try await login(place.login)?.client.destroy(account: place.account, ids: targets(ids, in: place).map(\.id))
            }
        } catch {
            alert = error.localizedDescription
        }
        await refresh(groups.keys)
    }

    func setRead(_ ids: Set<String>, _ read: Bool, in only: MailboxRef? = nil) async {
        if only == nil, isAll(ids) { return await changeAll(.read(read)) }
        updateRows(ids, "$seen", read, newestOnly: !read)
        let groups = only.map { [$0: ids] } ?? places(ids)
        let whole = only == nil && wholeConversations
        for (place, ids) in groups {
            await apply(QueuedChange(.read, in: place, ids: ids, on: read, whole: whole))
        }
        await refresh(groups.keys)
    }

    private func markRead(_ emails: [Email]) async {
        guard let place = threadPlace else { return }
        let ids = Set(emails.map(\.id))
        let threads = Set(emails.map(\.threadId))
        for i in conversations.indices where threads.contains(conversations[i].id) {
            conversations[i].setKeyword("$seen", true, for: ids.union([conversations[i].email.id]))
        }
        for i in thread.indices where ids.contains(thread[i].id) { thread[i].keywords["$seen"] = true }
        do {
            try await update(emails, in: place) { _ in Patch.keyword("$seen", true) }
        } catch {
            // Offline: marked read once the connection is back.
            if Self.isOffline(error) { enqueue(QueuedChange(.read, in: place, ids: Set(emails.map(\.threadId)), on: true)) }
            login(place.login)?.problem = error.localizedDescription
        }
    }

    /// Add a star to these conversations, or take it off when they all have one ($flagged).
    func toggleStar(_ ids: Set<String>) async {
        let star = !conversations.filter { ids.contains($0.id) }.allSatisfy { isStarred($0) }
        if isAll(ids) { return await changeAll(.star(star)) }
        updateRows(ids, "$flagged", star, newestOnly: star)
        let groups = places(ids)
        for (place, ids) in groups {
            await apply(QueuedChange(.flag, in: place, ids: ids, on: star, whole: wholeConversations))
        }
        await refresh(groups.keys)
    }

    /// Mark these conversations as important, or not when they all are ($important).
    func toggleImportant(_ ids: Set<String>) async {
        let important = !conversations.filter { ids.contains($0.id) }.allSatisfy { isImportant($0) }
        if isAll(ids) { return await changeAll(.important(important)) }
        updateRows(ids, "$important", important)
        let groups = places(ids)
        for (place, ids) in groups {
            await apply(QueuedChange(.important, in: place, ids: ids, on: important, whole: wholeConversations))
        }
        await refresh(groups.keys)
    }

    // MARK: One message of a conversation

    /// Add a star to one message of the open conversation, or take it off (the conversation's own star is the
    /// newest message's).
    func toggleStar(of email: Email, in only: MailboxRef? = nil) async {
        await changeMessage(email, in: only) { _, _ in Patch.keyword("$flagged", !email.isFlagged) }
    }

    /// Mark just this message unread, as the web's Mark Unread from Here does.
    func markUnread(_ email: Email, in only: MailboxRef? = nil) async {
        await changeMessage(email, in: only) { _, _ in Patch.keyword("$seen", false) }
    }

    /// Move one message to the Trash; one already in the Trash is deleted for good.
    func deleteMessage(_ email: Email, in only: MailboxRef? = nil) async {
        guard let place = only ?? threadPlace, let login = login(place.login) else { return }
        do {
            let trash = mailbox(role: "trash", in: place)?.id
            if let trash, email.mailboxIds[trash] == true {
                try await login.client.destroy(account: place.account, ids: [email.id])
            } else if let trash {
                try await update([email], in: place) { Patch.move($0, to: trash, folders: folders(in: place)) }
            }
        } catch {
            alert = error.localizedDescription
        }
        await refresh([place])
    }

    /// Whether this message is in the Trash (so deleting it is for good).
    func isInTrash(_ email: Email, in only: MailboxRef? = nil) -> Bool {
        guard let place = only ?? threadPlace, let trash = mailbox(role: "trash", in: place)?.id else { return false }
        return email.mailboxIds[trash] == true
    }

    /// Patch one message on the server, then reload what's showing it.
    private func changeMessage(_ email: Email, in only: MailboxRef?, _ patch: @escaping (Email, MailboxRef) -> JSON) async {
        guard let place = only ?? threadPlace else { return }
        do {
            try await update([email], in: place) { patch($0, place) }
        } catch {
            alert = error.localizedDescription
        }
        await refresh([place])
    }

    // MARK: How sending went

    /// How sending this message went, when you sent it (it's in Sent): not delivered, sending, or scheduled.
    func sendStatus(of email: Email, in only: MailboxRef? = nil) async -> SendStatus? {
        guard let place = only ?? threadPlace, let login = login(place.login), let sent = mailbox(role: "sent", in: place)?.id,
              email.mailboxIds[sent] == true
        else { return nil }
        return try? await login.client.sendStatuses(account: place.account, emailIds: [email.id])[email.id]
    }

    /// Whether every selected conversation has a star (so Add Star reads Remove Star).
    var selectionIsStarred: Bool {
        let rows = conversations.filter { selectedThreads.contains($0.id) }
        return !rows.isEmpty && rows.allSatisfy { isStarred($0) }
    }

    /// Whether any selected conversation has unread mail (so the toolbar's read button reads Mark as Read).
    var selectionHasUnread: Bool {
        conversations.contains { selectedThreads.contains($0.id) && isUnread($0) }
    }

    /// Whether every selected conversation is important (so Mark as Important reads Mark as Not Important).
    var selectionIsImportant: Bool {
        let rows = conversations.filter { selectedThreads.contains($0.id) }
        return !rows.isEmpty && rows.allSatisfy { isImportant($0) }
    }

    /// Snoozing is offered everywhere but Trash, Spam and Scheduled, as on the web, in accounts whose server supports
    /// it, for conversations with mail in the Inbox or Archive: the server snoozes nothing else (not mail waiting to
    /// go out, nor drafts). Not for every conversation the list finds ("Select all"): only loaded ones snooze.
    func canSnooze(_ ids: Set<String>) -> Bool {
        guard !isAll(ids), let ref = selectedMailbox, !["trash", "junk", "scheduled"].contains(currentRole ?? "") else { return false }
        let refs = ref == .allInboxes ? shownInboxes : [ref]
        guard !refs.isEmpty, refs.allSatisfy({ r in login(r.login)?.accounts.first { $0.id == r.account }?.canSnooze == true }) else { return false }
        return conversations.contains { c in ids.contains(c.id) && (place(of: c.id).map { c.canSnooze(roles: roles(in: $0)) } ?? false) }
    }

    func snooze(_ ids: Set<String>, until: Date) async {
        guard selectedView != .scheduled else { return }
        let groups = places(ids)
        // It leaves the Inbox and Archive; Snoozed, Sent, Drafts, labels and views still show it.
        if !searchingEverywhere, ["inbox", "archive"].contains(currentRole ?? "") { removeFromList(ids) }
        for (place, ids) in groups where mailbox(role: "snoozed", in: place) != nil {
            await apply(QueuedChange(.snooze, in: place, ids: ids, until: until))
        }
        await refresh(groups.keys)
    }

    func hasLabel(_ label: Mailbox, _ ids: Set<String>) -> Bool {
        let rows = conversations.filter { ids.contains($0.id) }
        return !rows.isEmpty && rows.allSatisfy { $0.email.mailboxIds[label.id] == true }
    }

    func setLabel(_ label: Mailbox, _ on: Bool, for ids: Set<String>) async {
        if isAll(ids) { return await changeAll(.label(label.id, on)) }
        if !on && label.id == selectedMailbox?.mailbox { removeFromList(ids) }
        // Labels belong to one account.
        let groups = places(ids).filter { labels(in: $0.key).contains(label) }
        for (place, ids) in groups {
            await apply(QueuedChange(.label, in: place, ids: ids, on: on, label: label.id, whole: wholeConversations))
        }
        await refresh(groups.keys)
    }

    // MARK: Labels

    /// Make a label, or rename one (from `labelEditor`). Throws so the sheet can say what's wrong.
    func saveLabel(_ edit: LabelEdit, name: String) async throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let login = login(edit.login) else { throw NotConnected() }
        if let label = edit.label {
            try await login.client.renameLabel(label, to: name, account: edit.account)
        } else {
            let id = try await login.client.createLabel(name, account: edit.account)
            // Made from a conversation's Labels menu: those conversations get it straight away.
            if !edit.labelling.isEmpty {
                await refresh(login)
                if let label = labels(in: MailboxRef(login: login.id, account: edit.account, mailbox: "")).first(where: { $0.id == id }) {
                    await setLabel(label, true, for: edit.labelling)
                }
                return
            }
        }
        await refresh(login)
    }

    /// Delete a label after asking (its mail stays in its folders).
    func deleteLabel(_ ref: MailboxRef) async {
        guard let login = login(ref.login) else { return }
        do {
            try await login.client.deleteLabel(ref.mailbox, account: ref.account)
            if selectedMailbox == ref { selectedMailbox = nil }
        } catch {
            alert = error.localizedDescription
        }
        await refresh(login)
    }

    // MARK: Dragging to the sidebar

    /// What a conversation dragged out of the list carries: a marker and the thread ids (the list knows where they are).
    static let dragPrefix = "wren-conversations:"

    func dragPayload(for id: String) -> String {
        let ids = selectedThreads.contains(id) ? selectedThreads : [id]
        return Self.dragPrefix + ids.sorted().joined(separator: ",")
    }

    static func dropped(_ items: [String]) -> Set<String> {
        Set(items.filter { $0.hasPrefix(dragPrefix) }.flatMap { $0.dropFirst(dragPrefix.count).split(separator: ",").map(String.init) })
    }

    /// Whether conversations from the list can be dropped on a sidebar mailbox: one in the same account, other than
    /// the one being shown (moving between accounts would mean copying mail, which Wren doesn't do).
    func canDrop(on ref: MailboxRef) -> Bool {
        // A view isn't a mailbox, and mail waiting to go out is stopped, not moved.
        guard ref != .allInboxes, ref != selectedMailbox, MailView(id: ref.mailbox) == nil, selectedView != .scheduled, let target = mailbox(ref) else { return false }
        if ["drafts", "sent", "snoozed"].contains(target.role ?? "") { return false }
        let from = rowsHavePlaces ? Set(rowPlaces.values.map { "\($0.login) \($0.account)" }) : Set([selectedMailbox].compactMap { $0.map { "\($0.login) \($0.account)" } })
        return from.contains("\(ref.login) \(ref.account)")
    }

    /// Conversations dropped on a sidebar mailbox: moved to a folder, or given a label.
    func drop(_ ids: Set<String>, on ref: MailboxRef) async {
        // The selection, after "Select all": every conversation the list finds in that account.
        if isAll(ids), let target = mailbox(ref) {
            return await changeAll(target.role.map { BulkChange.move($0) } ?? .label(target.id, true), in: ref)
        }
        let ids = ids.filter { place(of: $0).map { $0.login == ref.login && $0.account == ref.account } ?? false }
        guard !ids.isEmpty, let target = mailbox(ref) else { return }
        if let role = target.role {
            await move(ids, toFolder: role)
        } else {
            await setLabel(target, true, for: ids)
        }
    }

    /// Mark everything in a mailbox as read.
    func markAllRead(in ref: MailboxRef) async {
        // A view isn't a mailbox the server knows.
        let places = (ref == .allInboxes ? shownInboxes : [ref]).filter { MailView(id: $0.mailbox) == nil }
        for place in places {
            do {
                try await login(place.login)?.client.markAllRead(account: place.account, mailbox: place.mailbox)
            } catch {
                alert = error.localizedDescription
            }
        }
        await refresh(places)
    }

    /// Delete everything in the Trash or Junk for good (after asking: see confirmingEmpty).
    func empty(_ ref: MailboxRef) async {
        guard let login = login(ref.login), ["trash", "junk"].contains(mailbox(ref)?.role ?? "") else { return }
        do {
            try await login.client.empty(account: ref.account, mailbox: ref.mailbox)
        } catch {
            alert = error.localizedDescription
        }
        // What was moved there can't be put back any more.
        undoManager?.removeAllActions()
        await refresh(login)
    }

    /// Show a change in the rows before the server has it: on each conversation's messages in the mailbox it's shown
    /// from (or only the newest there), as `perform` makes it.
    private func updateRows(_ ids: Set<String>, _ keyword: String, _ on: Bool, newestOnly: Bool = false) {
        for i in conversations.indices where ids.contains(conversations[i].id) {
            conversations[i].setKeyword(keyword, on, in: place(of: conversations[i].id)?.mailbox, newestOnly: newestOnly)
        }
    }

    // MARK: Rows

    /// Whether a row has unread mail, a star or Important in the mailbox it's shown from (what its actions change).
    func isUnread(_ c: Conversation) -> Bool { c.messages(in: place(of: c.id)?.mailbox).contains(where: \.isUnread) }
    func isStarred(_ c: Conversation) -> Bool { c.messages(in: place(of: c.id)?.mailbox).contains(where: \.isFlagged) }
    func isImportant(_ c: Conversation) -> Bool { c.messages(in: place(of: c.id)?.mailbox).contains(where: \.isImportant) }

    /// How the list shows a row: who's in it, its markers and chips, as Wren on the web shows them.
    func look(of c: Conversation) -> RowLook {
        guard let place = place(of: c.id), let login = login(place.login) else {
            return RowLook(summary: c.summary(RowContext(mailbox: "", roles: [:], me: [])), role: currentRole)
        }
        let boxes = login.mailboxes[place.account] ?? []
        let roles = self.roles(in: place)
        let account = login.accounts.first { $0.id == place.account }
        let view = wholeConversations ? selectedView : nil
        let summary = c.summary(RowContext(mailbox: place.mailbox, roles: roles, me: me(in: place), view: view))
        var look = RowLook(summary: summary, role: roles[place.mailbox])
        // Labels in the sidebar's order; the row has room for three.
        look.labels = boxes.filter { $0.role == nil && summary.labels.contains($0.id) }.prefix(3).map { RowLabel(id: $0.id, name: $0.name, color: $0.color) }
        if searchingEverywhere {
            // Each row's own folder says where it is.
            let folder = mailbox(place)?.name
            let address = account?.isPersonal == true ? login.username : account?.name
            look.place = logins.count > 1 ? [address, folder].compactMap { $0 }.joined(separator: " · ") : folder
            look.inboxChip = false
        } else if selectedMailbox == .allInboxes {
            look.place = account.map { $0.isPersonal ? login.username : $0.name }
        }
        // When it comes back shows in Snoozed (and searching all mail), not in views, as on the web.
        if look.role == "snoozed", view == nil { look.wakes = c.email.snoozed?.until }
        if view == .scheduled { look.sends = submissions(of: [c.id]).compactMap { $0.submission.sendAt }.min() }
        return look
    }

    /// Take rows out of the list right away; when the selection goes with them, select the next one, as Mail does.
    private func removeFromList(_ ids: Set<String>) {
        // The list isn't what "Select all" was chosen for any more.
        selectingAll = false
        var next: String?
        if !selectedThreads.isEmpty, selectedThreads.isSubset(of: ids), let last = conversations.lastIndex(where: { ids.contains($0.id) }) {
            next = conversations[(last + 1)...].first { !ids.contains($0.id) }?.id ?? conversations[..<last].last { !ids.contains($0.id) }?.id
        }
        withAnimation(Self.motion) { conversations.removeAll { ids.contains($0.id) } }
        total = max(0, total - ids.count)
        selectedThreads.subtract(ids)
        if selectedThreads.isEmpty, Self.selectsNextAfterRemove, let next { selectedThreads = [next] }
    }

    /// A critically damped spring, or none when Reduce Motion is on.
    static var motion: Animation? {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .smooth(duration: 0.3)
    }

    // MARK: Selecting

    /// Select the loaded rows the Select menu picks (All, None, Read, Unread, Starred, Unstarred), as on the web.
    func select(_ choice: RowChoice) {
        selectingAll = false
        selectedThreads = Set(conversations.filter { choice.picks(unread: isUnread($0), starred: isStarred($0)) }.map(\.id))
    }

    /// Every loaded row is selected and the list has more than are loaded: the bar above the list offers them all
    /// ("Select all N conversations"), as on the web.
    var offersSelectAll: Bool {
        completeListKey == listKey && total > conversations.count && !conversations.isEmpty && conversations.allSatisfy { selectedThreads.contains($0.id) }
    }

    /// Every conversation the list finds is selected, not only the loaded ones, for as long as the list shows what
    /// they were selected in: actions on the selection change them all on the server (see changeAll).
    var selectsAll: Bool { selectingAll && selectingAllKey == listKey && offersSelectAll }

    /// "Select all N conversations in …".
    func selectAll() {
        guard completeListKey == listKey else { return }
        selectedThreads = Set(conversations.map(\.id))
        selectingAll = true
        selectingAllKey = listKey
    }

    /// "Clear selection", after "Select all".
    func clearSelection() {
        selectingAll = false
        selectedThreads = []
    }

    /// The selection changed: once a loaded row is left out, "Select all" is over (selecting every row again selects
    /// the loaded ones, until it's chosen again).
    func selectionChanged() {
        if selectingAll, !conversations.allSatisfy({ selectedThreads.contains($0.id) }) { selectingAll = false }
    }

    /// Whether an action on these conversations is on every one the list finds: they're the selection, and it
    /// selects all.
    private func isAll(_ ids: Set<String>) -> Bool { selectsAll && ids == selectedThreads }

    /// What the list shows: "Select all" holds while it's the same.
    private struct ListKey: Equatable {
        var mailbox: MailboxRef?
        var search: String
        var scope: SearchScope
        var inboxLogin: String?
        var sources: [MailboxRef]
        var filter: ListFilter
        var sort: String
        var newestFirst: Bool
        var tab: InboxTab?
    }

    private var listKey: ListKey {
        var sources: [MailboxRef] = []
        if searchingEverywhere {
            sources = combinedLogins.flatMap { login in
                login.accounts.map { MailboxRef(login: login.id, account: $0.id, mailbox: "") }
            }
        } else if selectedMailbox == .allInboxes {
            sources = shownInboxes
        }
        return ListKey(mailbox: selectedMailbox, search: search, scope: searchScope, inboxLogin: inboxLogin, sources: sources,
                       filter: listFilter, sort: ListPrefs.sort.rawValue, newestFirst: ListPrefs.newestFirst, tab: shownInboxTab)
    }

    /// Make a change to every conversation the list finds, not only the loaded ones ("Select all"), on the server:
    /// account by account (only `only`'s, when given), in rounds of 500 messages found by the list's own filter, never
    /// a list of every id (see JMAPClient.changeAll). It can't be undone; the list loads again once it's done.
    private func changeAll(_ change: BulkChange, in only: MailboxRef? = nil) async {
        guard let ref = selectedMailbox, selectsAll else { return }
        let whole = wholeConversations
        let unreadOnly = self.unreadOnly
        let listFilter = self.listFilter
        let queries = listQueries(ref).filter { query in
            if query.search?.unsupported.isEmpty == false { return false }
            let place = MailboxRef(login: query.login.id, account: query.account, mailbox: "")
            if let only, only.login != place.login || only.account != place.account { return false }
            // A label belongs to one account.
            if case .label(let id, _) = change { return labels(in: place).contains { $0.id == id } }
            return true
        }
        clearSelection()
        for query in queries {
            let place = MailboxRef(login: query.login.id, account: query.account, mailbox: "")
            do {
                let filter = query.filter(unreadOnly: unreadOnly, extra: listFilter.conditions(addresses: ownAddresses(query)))
                try await query.login.client.changeAll(change, matching: filter, roles: roles(in: place), whole: whole, account: query.account)
            } catch {
                alert = error.localizedDescription
            }
        }
        await refresh(logins: Set(queries.map(\.login.id)))
    }

    // MARK: Writing

    var replyTarget: Email? { thread.last { !$0.isDraft } }

    /// Reply and Forward go with the selection, as the other actions do, and answer the newest message once it's loaded.
    var canReply: Bool { selectedThreads.count == 1 && currentRole != "drafts" }

    /// A draft in an account, marked with its sign-in.
    private func draft(in place: MailboxRef?, _ make: (_ account: String, _ identities: [Identity]) -> Draft) -> Draft? {
        guard let place, let login = login(place.login) else { return nil }
        var d = make(place.account, login.identities[place.account] ?? [])
        d.login = login.id
        if Self.bccsMyself, let from = (login.identities[place.account] ?? []).first(where: { $0.id == d.identityId }) ?? (login.identities[place.account] ?? []).first {
            d.addBccIfNew(from.email)
        }
        return d
    }

    /// Settings → Composing.
    static var bccsMyself: Bool { UserDefaults.standard.object(forKey: "alwaysBccMyself") as? Bool ?? false }
    private static var quotesSelection: Bool { UserDefaults.standard.object(forKey: "quoteSelection") as? Bool ?? true }
    private static var signatureAboveQuote: Bool { UserDefaults.standard.object(forKey: "signatureAboveQuote") as? Bool ?? true }

    /// What's selected in the reader for this email, when Settings → Composing says to quote it.
    private func selectedText(of email: Email) -> String? {
        Self.quotesSelection ? ReaderSelection.shared.text[email.id] : nil
    }

    /// New messages come from the account being looked at, or the sign-in chosen in Settings → General, or the first.
    private var writingPlace: MailboxRef? {
        if let ref = selectedMailbox, ref != .allInboxes { return ref }
        let chosen = UserDefaults.standard.string(forKey: "defaultLogin")
        return inboxes.first { $0.login == chosen } ?? inboxes.first
    }

    func newDraft(to: String = "") -> Draft? {
        guard let place = writingPlace else { return nil }
        let from = defaultFrom(place)
        return draft(in: place) { .new(account: $0, identity: Identity.preferred(from, among: $1), to: to) }
    }

    /// The Default From chosen in Preferences, for the login of `place`.
    private func defaultFrom(_ place: MailboxRef?) -> String? {
        login(place?.login)?.preferences?.defaultFrom
    }

    /// Whether replies and forwards in this place get the signature (Wren's setting; on when the server doesn't say).
    private func signsReplies(_ place: MailboxRef?) -> Bool {
        login(place?.login)?.preferences?.signatureOnReplies ?? true
    }

    /// `place` is where the conversation is, for one in a window of its own; otherwise the reader's.
    func replyDraft(to email: Email? = nil, all: Bool, in place: MailboxRef? = nil) -> Draft? {
        guard let email = email ?? replyTarget else { return nil }
        let signature = signsReplies(place ?? threadPlace)
        return encrypted(email) { email in draft(in: place ?? threadPlace) { .reply(to: email, all: all, account: $0, identities: $1, signature: signature, defaultFrom: defaultFrom(place ?? threadPlace), quoting: selectedText(of: email), signatureAbove: Self.signatureAboveQuote) } }
    }

    func forwardDraft(of email: Email? = nil, in place: MailboxRef? = nil) -> Draft? {
        guard let email = email ?? replyTarget else { return nil }
        let signature = signsReplies(place ?? threadPlace)
        return encrypted(email) { email in draft(in: place ?? threadPlace) { .forward(email, account: $0, identities: $1, signature: signature, defaultFrom: defaultFrom(place ?? threadPlace), quoting: selectedText(of: email), signatureAbove: Self.signatureAboveQuote) } }
    }

    /// A forward carrying the message as an attached .eml, for the message the menu names. Wren attaches only
    /// uploaded files, so the message is downloaded as it came and uploaded again as the draft's attachment.
    func forwardAttachedDraft(of email: Email? = nil, in place: MailboxRef? = nil) async -> Draft? {
        guard let email = email ?? replyTarget, let blobId = email.blobId else { return nil }
        let at = place ?? threadPlace
        let signature = signsReplies(at)
        let from = defaultFrom(at)
        guard var draft = draft(in: at, { account, identities in
            Draft.forwardAttached(email, account: account, identities: identities, signature: signature, defaultFrom: from)
        }) else { return nil }
        do {
            let raw = try await download(BodyPart(blobId: blobId, size: 0, name: "message.eml", type: "message/rfc822"), in: at)
            draft.files = [try await upload(raw, name: Draft.attachedMessageName(email), type: "message/rfc822", for: draft)]
            return draft
        } catch {
            alert = error.localizedDescription
            return nil
        }
    }

    /// Answering encrypted mail: quoted as it was decrypted (when it was), and encrypted again by default.
    /// shortcut: files inside an encrypted message aren't forwarded; upload them along if people ask.
    private func encrypted(_ email: Email, _ make: (Email) -> Draft?) -> Draft? {
        guard PGPKind(email)?.isEncrypted == true else { return make(email) }
        var d = make(decrypted[email.id].map { $0.shown(in: email) } ?? email)
        d?.encrypt = true
        return d
    }

    /// Lock a sign-in's key and forget what it decrypted.
    func lockPGP(_ login: Login) {
        PGP.shared.lock(login)
        decrypted = [:]
    }

    func editDraft(_ email: Email, in place: MailboxRef? = nil) -> Draft? {
        draft(in: place ?? threadPlace) { .editing(email, account: $0, identities: $1) }
    }

    /// The draft in a conversation in the list, to keep writing it; fetched when the reader hasn't loaded it yet.
    func draftToEdit(inThread id: String) async -> Draft? {
        if let email = thread.last(where: { $0.isDraft && $0.threadId == id }) { return editDraft(email) }
        guard let place = place(of: id), let login = login(place.login),
              let emails = try? await login.client.conversation(account: place.account, threadId: id),
              let email = emails.last(where: \.isDraft)
        else { return nil }
        return draft(in: place) { .editing(email, account: $0, identities: $1) }
    }

    /// The sign-in a draft is written in (drafts saved before there were several belong to the first).
    private func login(of draft: Draft) -> Login? {
        login(draft.login) ?? logins.first
    }

    private func place(of draft: Draft) -> MailboxRef? {
        login(of: draft).map { MailboxRef(login: $0.id, account: draft.accountId, mailbox: "") }
    }

    func identities(for draft: Draft) -> [Identity] {
        login(of: draft)?.identities[draft.accountId] ?? []
    }

    func identity(for draft: Draft) -> Identity? {
        let list = identities(for: draft)
        return list.first { $0.id == draft.identityId } ?? list.first
    }

    /// Save into Drafts (replacing the draft it came from) and return the new draft's id.
    func save(_ draft: Draft) async throws -> String {
        try await saveCopy(draft).id
    }

    /// Save into Drafts, replacing the draft it came from: the new draft's id, and the ids its files and pictures
    /// have in it, which the next save must use (`Draft.adopt`).
    func saveCopy(_ draft: Draft) async throws -> SavedDraft {
        guard let login = login(of: draft), let place = place(of: draft), let identity = identity(for: draft), let drafts = mailbox(role: "drafts", in: place) else { throw NotConnected() }
        let saved = try await login.client.save(draft, from: identity, draftsMailbox: drafts.id)
        outbox.saved(draft)
        await refresh(login)
        return saved
    }

    /// Send a saved draft, at `date` or now. Sent now from a message window (`undo` is the message as written, to
    /// open again), it's held for a few seconds first (Settings → Composing), so Undo Send can stop it.
    func send(_ draft: Draft, savedAs emailId: String, at date: Date? = nil, undo: Draft? = nil, recurrence: String? = nil, confirmTeamReply: Bool = false) async throws {
        guard let login = login(of: draft), let place = place(of: draft), let identity = identity(for: draft),
              let drafts = mailbox(role: "drafts", in: place), let sent = mailbox(role: "sent", in: place)
        else { throw NotConnected() }
        let hold = holdSeconds(for: login)
        let held = date == nil && undo != nil && hold > 0 ? Date.now.addingTimeInterval(Double(hold)) : nil
        let submission = try await login.client.submit(
            emailId: emailId, account: draft.accountId, identity: identity, recipients: draft.recipients, sendAt: date ?? held,
            privateLinkDays: draft.privateLinkDays, draftsMailbox: drafts.id, sentMailbox: sent.id,
            followUpAt: draft.followUpAt, recurrence: recurrence, confirmTeamReply: confirmTeamReply
        )
        if let held, let undo, submission.isPending {
            let pending = PendingSend(submission: submission.id, login: login.id, account: draft.accountId, emailId: submission.emailId, draft: undo, until: submission.sendAt ?? held)
            pendingSend = pending
            undoManager?.registerUndo(withTarget: self) { store in
                Task { await store.undoSend(pending) }
            }
            undoManager?.setActionName("Send")
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(max(0, pending.until.timeIntervalSinceNow) + 1))
                if self?.pendingSend == pending { self?.pendingSend = nil }
            }
        }
        await refresh(login)
    }

    /// How long a message waits before it goes, so it can be undone (0: straight away).
    static var undoSendSeconds: Int {
        UserDefaults.standard.object(forKey: "undoSendSeconds") as? Int ?? 5
    }

    /// Stop a message held for Undo Send and open it again to keep writing.
    func undoSend(_ pending: PendingSend? = nil) async {
        guard let pending = pending ?? pendingSend, let login = login(pending.login) else { return }
        if pendingSend == pending { pendingSend = nil }
        do {
            let back = try await login.client.cancel(submission: pending.submission, account: pending.account)
            var draft = pending.draft
            draft.replaces = back
            openWindow?(id: "compose", value: draft)
            NSApp.activate()
        } catch JMAPError.notSaved("cannotUnsend", _) {
            alert = "It was too late to undo: the message has been sent."
        } catch {
            alert = "The message couldn’t be stopped: \(error.localizedDescription)"
        }
        await refresh(login)
    }

    /// Send a message now that is held for Undo Send. The bar goes at once; a refusal is shown.
    func sendNow(_ pending: PendingSend) async {
        guard let login = login(pending.login) else { return }
        if pendingSend == pending { pendingSend = nil }
        do {
            try await login.client.sendNow(emailId: pending.emailId, account: pending.account)
        } catch {
            alert = error.localizedDescription
        }
        await refresh(login)
    }

    // MARK: Scheduled messages

    /// Messages waiting to go out in every sign-in's accounts, soonest first.
    func scheduled() async -> [(submission: Submission, login: String, account: String)] {
        var out: [(submission: Submission, login: String, account: String)] = []
        for login in logins {
            for account in login.accounts where account.canSend != false {
                guard let list = try? await login.client.pendingSubmissions(account: account.id) else { continue }
                out += list.map { ($0, login.id, account.id) }
            }
        }
        return out.sorted { ($0.submission.sendAt ?? .distantFuture) < ($1.submission.sendAt ?? .distantFuture) }
    }

    /// The messages waiting to go out in these conversations, in Scheduled.
    func submissions(of ids: Set<String>) -> [(submission: Submission, login: String, account: String)] {
        guard let ref = selectedMailbox, selectedView == .scheduled, let login = login(ref.login) else { return [] }
        let rows = Set(conversations.filter { ids.contains($0.id) }.map(\.email.id))
        return (login.scheduled[ref.account] ?? [])
            .filter { s in s.threadId.map { ids.contains($0) } ?? rows.contains(s.emailId) }
            .map { ($0, login.id, ref.account) }
    }

    /// Scheduled's Stop Sending: these conversations' messages don't go out, and go back to Drafts. With `edit`, the
    /// one that would go first opens to change and send again (the others stay scheduled).
    func stopSending(_ ids: Set<String>, edit: Bool = false) async {
        let waiting = submissions(of: ids)
        let stopping = edit ? Array(waiting.prefix(1)) : waiting
        guard !stopping.isEmpty else { return }
        if !edit { removeFromList(ids) }
        for item in stopping {
            do {
                try await cancelScheduled(item.submission, login: item.login, account: item.account, edit: edit)
            } catch JMAPError.notSaved("cannotUnsend", _) {
                alert = "That message has already been sent."
            } catch {
                alert = "The message couldn’t be stopped: \(error.localizedDescription)"
            }
        }
    }

    /// Mailbox › Scheduled Messages: the Scheduled view of the account being shown, or the first sign-in's own.
    func showScheduled() {
        if let ref = selectedMailbox, ref != .allInboxes, login(ref.login)?.accounts.first(where: { $0.id == ref.account })?.canSend != false {
            selectedMailbox = MailboxRef(login: ref.login, account: ref.account, mailbox: MailView.scheduled.id)
        } else if let login = logins.first, let personal = login.personal {
            selectedMailbox = MailboxRef(login: login.id, account: personal.id, mailbox: MailView.scheduled.id)
        }
    }

    /// Stop a scheduled message; it goes back to Drafts. With `edit`, it opens to change and send again.
    func cancelScheduled(_ submission: Submission, login loginId: String, account: String, edit: Bool) async throws {
        guard let login = login(loginId) else { throw NotConnected() }
        let back = try await login.client.cancel(submission: submission.id, account: account)
        if edit, let back, let threadId = submission.threadId,
           let email = try await login.client.conversation(account: account, threadId: threadId).first(where: { $0.id == back }) {
            var d = Draft.editing(email, account: account, identities: login.identities[account] ?? [])
            d.login = login.id
            openWindow?(id: "compose", value: d)
        }
        await refresh(login)
    }

    /// Whether a draft's account has Wren's extension (private links, PGP keys).
    func supportsReminders(_ draft: Draft) -> Bool {
        login(of: draft)?.accounts.first { $0.id == draft.accountId }?.has(Feature.waiting) == true
    }

    func hasWren(_ draft: Draft) -> Bool {
        login(of: draft)?.accounts.first { $0.id == draft.accountId }?.hasWren == true
    }

    /// False for a shared mailbox you can only read.
    func canRepeat(_ draft: Draft) -> Bool {
        login(of: draft)?.accounts.first { $0.id == draft.accountId }?.has(Feature.recurringSend) == true
    }

    func canSend(_ draft: Draft) -> Bool {
        login(of: draft)?.accounts.first { $0.id == draft.accountId }?.canSend != false
    }

    // MARK: Invitations

    /// Whether the conversation being read is in an account that can send (not a shared mailbox you can only read).
    /// Wren's session says; with an older server it's learned when an answer is refused.
    var canSendHere: Bool { canSend(in: nil) }

    func canSend(in place: MailboxRef?) -> Bool {
        guard let place = place ?? threadPlace else { return false }
        if readOnly.contains("\(place.login) \(place.account)") { return false }
        return login(place.login)?.accounts.first { $0.id == place.account }?.canSend ?? true
    }

    // MARK: Mailing lists

    /// Unsubscribe from the list a message came from; Wren asks the list, or writes to it. When the list only has
    /// a page for it, that's what comes back to open.
    func unsubscribe(_ email: Email, in place: MailboxRef? = nil) async throws -> Unsubscribed {
        guard let place = place ?? threadPlace, let login = login(place.login) else { throw NotConnected() }
        let done = try await login.client.unsubscribe(from: email.id, account: place.account)
        let sender = email.from?.first?.email.lowercased()
        for i in thread.indices where thread[i].from?.first?.email.lowercased() == sender { thread[i].unsubscribed = true }
        return done
    }

    /// Accept, maybe or decline the invitation in an email; the organizer gets the answer from Wren.
    /// Returns who the answer went to.
    func answer(_ email: Email, _ answer: Invite.Answer, comment: String, in place: MailboxRef? = nil) async throws -> String? {
        guard let place = place ?? threadPlace, let login = login(place.login) else { throw NotConnected() }
        let to: String?
        do {
            to = try await login.client.answer(invite: email.id, answer, comment: comment, account: place.account)
        } catch JMAPError.method("forbidden", let detail) {
            readOnly.insert("\(place.login) \(place.account)")
            throw JMAPError.method("forbidden", detail)
        }
        await refresh(login)
        return to
    }

    /// Throw away a draft that was saved before.
    func discard(_ draft: Draft) async throws {
        guard let id = draft.replaces else { return }
        guard let login = login(of: draft) else { throw NotConnected() }
        try await login.client.destroy(account: draft.accountId, ids: [id])
        await refresh(login)
    }

    func upload(_ url: URL, for draft: Draft) async throws -> Draft.File {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        let type = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        return try await upload(data, name: url.lastPathComponent, type: type, for: draft)
    }

    /// A file for a draft from what's in memory (a pasted picture, say).
    func upload(_ data: Data, name: String, type: String, for draft: Draft) async throws -> Draft.File {
        guard let login = login(of: draft) else { throw NotConnected() }
        let blob = try await login.client.upload(data, type: type, account: draft.accountId)
        return Draft.File(blobId: blob.blobId, name: name, type: blob.type, size: blob.size)
    }

    /// A picture in a draft's text, for the editor to show: from the draft's own account, as the reader gets them.
    func download(_ file: Draft.File, for draft: Draft) async throws -> Data {
        guard let login = login(of: draft) else { throw NotConnected() }
        return try await login.client.download(BodyPart(blobId: file.blobId, size: file.size, name: file.name, type: file.type), account: draft.accountId)
    }

    /// A message from a mailto: link (another app, or a link in a message), once Wren is ready to write one.
    func openMailto(_ link: URL) {
        pendingLinks.append(link)
        openPending()
    }

    /// Files opened with Wren (dropped on its Dock icon, or from the Share menu): a new message with them attached.
    func openFiles(_ files: [URL]) {
        pendingLinks += files
        openPending()
    }

    private func openPending() {
        guard let openWindow, !pendingLinks.isEmpty, let login = logins.first, let personal = login.personal, let identities = login.identities[personal.id] else { return }
        let from = Identity.preferred(login.preferences?.defaultFrom, among: identities)
        for link in pendingLinks where !link.isFileURL {
            var d = Draft.mailto(link, account: personal.id, identity: from)
            d.login = login.id
            openWindow(id: "compose", value: d)
        }
        let files = pendingLinks.filter(\.isFileURL)
        pendingLinks = []
        NSApp.activate()
        guard !files.isEmpty else { return }
        var message = Draft.new(account: personal.id, identity: from)
        message.login = login.id
        let draft = message
        Task {
            // shortcut: the files upload before the window opens, so big ones take a while with nothing shown; hand them
            // to the compose window to upload with progress if that's a bother.
            var withFiles = draft
            for file in files {
                do {
                    let attached = try await upload(file, for: withFiles)
                    withFiles.files.append(attached)
                } catch {
                    alert = "\(file.lastPathComponent) couldn’t be attached: \(error.localizedDescription)"
                }
            }
            openWindow(id: "compose", value: withFiles)
        }
    }

    /// Addresses for what's being typed in a To, Cc or Bcc field: contacts on the draft's server first,
    /// then people in the mail already loaded.
    func suggestions(for text: String, in draft: Draft) async -> [EmailAddress] {
        let text = text.trimmingCharacters(in: .whitespaces)
        guard text.count >= 2 else { return [] }
        var found: [EmailAddress] = []
        // A group's name stands for everyone in it (ComposeView expands it when chosen).
        if let login = login(of: draft) { found = await ContactGroups.shared.matching(text, in: login) }
        if let login = login(of: draft), let personal = login.personal, personal.capabilities.contains(Capability.contacts) {
            found += (try? await login.client.contacts(matching: text, account: personal.id)) ?? []
        }
        let seen = (conversations.map(\.email) + thread).flatMap { ($0.from ?? []) + ($0.to ?? []) + ($0.cc ?? []) }
        found += seen.filter { $0.email.localizedCaseInsensitiveContains(text) || ($0.name ?? "").localizedCaseInsensitiveContains(text) }
        var emails = Set<String>()
        return Array(found.filter { emails.insert($0.email.lowercased()).inserted }.prefix(8))
    }

    /// The saved contacts on the draft's server, for the contacts button in a To or Cc field.
    func savedContacts(for draft: Draft) async -> [ContactEntry] {
        guard let login = login(of: draft), let personal = login.personal, personal.capabilities.contains(Capability.contacts) else { return [] }
        return ((try? await login.client.savedContacts(account: personal.id)) ?? []).filter { !$0.email.isEmpty }
    }

    // MARK: Settings

    /// Settings → General → Notifications.
    static var notifiesNewMail: Bool { UserDefaults.standard.object(forKey: "notifyNewMail") as? Bool ?? true }
    /// "none", "default" or the name of a system sound; the old on/off switch decides when this was never chosen.
    static var newMailSound: String {
        if let chosen = UserDefaults.standard.string(forKey: "newMailSound") { return chosen }
        let old = UserDefaults.standard.object(forKey: "notificationSound") as? Bool ?? true
        return old ? "default" : "none"
    }
    /// "inbox", "primary" or "contacts".
    static var notifyScope: String { UserDefaults.standard.string(forKey: "notifyScope") ?? "inbox" }
    /// "inboxes" or "none".
    static var dockBadgeScope: String { UserDefaults.standard.string(forKey: "dockBadgeScope") ?? "inboxes" }

    /// A sign-in's Wren settings as they are on the server now, if it shares them with apps.
    func preferences(_ login: Login) async throws -> Preferences? {
        guard let personal = login.personal, personal.hasPreferences == true else { return nil }
        let prefs = try await login.client.preferences(account: personal.id)
        login.preferences = prefs
        return prefs
    }

    /// Save Wren settings (and your name), then fetch the identities again so new messages get the new signatures.
    func savePreferences(_ prefs: Preferences, was old: Preferences, name: String?, in login: Login) async throws {
        guard let personal = login.personal else { throw NotConnected() }
        let identities = login.identities[personal.id] ?? []
        if let name, let mailbox = identities.first(where: { $0.email.lowercased() == login.username.lowercased() }) ?? identities.first {
            try await login.client.rename(identity: mailbox.id, to: name, account: personal.id)
        }
        try await login.client.setPreferences(prefs, was: old, account: personal.id)
        login.preferences = try await login.client.preferences(account: personal.id)
        login.identities[personal.id] = try await login.client.identities(account: personal.id)
    }

    // MARK: Out of office

    /// A sign-in's out-of-office reply, if its server offers one.
    func vacation(_ login: Login) async throws -> VacationResponse? {
        guard let personal = login.personal, personal.capabilities.contains(Capability.vacation) else { return nil }
        return try await login.client.vacation(account: personal.id)
    }

    func saveVacation(_ reply: VacationResponse, was old: VacationResponse, in login: Login) async throws {
        guard let personal = login.personal else { throw NotConnected() }
        try await login.client.setVacation(reply, was: old, account: personal.id)
    }

    // MARK: Attachments

    /// The open conversation's sign-in and account, where its files come from.
    var fileSource: (client: JMAPClient, account: String)? { fileSource(in: nil) }

    func fileSource(in place: MailboxRef?) -> (client: JMAPClient, account: String)? {
        guard let place = place ?? threadPlace, let login = login(place.login) else { return nil }
        return (login.client, place.account)
    }

    func download(_ part: BodyPart, in place: MailboxRef? = nil) async throws -> Data {
        guard let source = fileSource(in: place) else { throw NotConnected() }
        return try await source.client.download(part, account: source.account)
    }

    nonisolated private static func fileName(_ part: BodyPart) -> String {
        let name = (part.name ?? "").replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-").trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? "Attachment" : name
    }

    /// A copy in a temporary folder, to open, preview or drag out. Files the app writes are quarantined
    /// (LSFileQuarantineEnabled), so Gatekeeper checks them before they open.
    nonisolated static func temporaryFile(_ part: BodyPart, account: String, client: JMAPClient) async throws -> URL {
        try temporaryFile(fileName(part), try await client.download(part, account: account))
    }

    nonisolated static func temporaryFile(_ name: String, _ data: Data) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Wren").appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(fileName(BodyPart(size: data.count, name: name, type: "")))
        try data.write(to: url)
        return url
    }

    func temporaryFile(_ part: BodyPart, in place: MailboxRef? = nil) async throws -> URL {
        guard let source = fileSource(in: place) else { throw NotConnected() }
        return try await Self.temporaryFile(part, account: source.account, client: source.client)
    }

    /// Open with its app.
    func openAttachment(_ part: BodyPart, in place: MailboxRef? = nil) async {
        do {
            NSWorkspace.shared.open(try await temporaryFile(part, in: place))
        } catch {
            alert = error.localizedDescription
        }
    }

    func saveAttachment(_ part: BodyPart, in place: MailboxRef? = nil) async {
        do {
            saveToDownloads(Self.fileName(part), try await download(part, in: place))
        } catch {
            alert = error.localizedDescription
        }
    }

    /// Into Downloads (numbered if the name is taken), shown in the Finder.
    func saveToDownloads(_ fileName: String, _ data: Data) {
        do {
            let downloads = try FileManager.default.url(for: .downloadsDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            let name = Self.fileName(BodyPart(size: data.count, name: fileName, type: "")) as NSString
            var url = downloads.appendingPathComponent(name as String)
            var n = 2
            while FileManager.default.fileExists(atPath: url.path) {
                let numbered = name.pathExtension.isEmpty ? "\(name) \(n)" : "\(name.deletingPathExtension) \(n).\(name.pathExtension)"
                url = downloads.appendingPathComponent(numbered)
                n += 1
            }
            try data.write(to: url, options: .withoutOverwriting)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            alert = error.localizedDescription
        }
    }

    // MARK: Dock and notifications

    /// Conversations with unread mail in every sign-in's Inbox, counted as the sidebar counts them.
    var unreadInInboxes: Int { inboxes.compactMap { mailbox($0) }.map(\.unreadThreads).reduce(0, +) }

    /// Unread conversations in every sign-in's Inbox: on the Dock icon, and in the widget when there's an App Group for it.
    func updateDockBadge() {
        NSApp.dockTile.badgeLabel = Self.dockBadgeScope == "none" ? nil : Mailbox.countText(unreadInInboxes)
        let mail = UnreadMail(inboxes: inboxes.compactMap { ref in
            guard let login = login(ref.login), let account = login.accounts.first(where: { $0.id == ref.account }) else { return nil }
            return .init(name: account.isPersonal ? login.username : account.name, unread: mailbox(ref)?.unreadThreads ?? 0)
        })
        guard mail != widgetMail, UnreadMail.defaults != nil else { return }
        widgetMail = mail
        mail.save()
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// The buttons on a new-mail notification.
    nonisolated static var newMail: UNNotificationCategory {
        UNNotificationCategory(identifier: "newMail", actions: [
            UNTextInputNotificationAction(identifier: "reply", title: "Reply", options: [], textInputButtonTitle: "Send", textInputPlaceholder: "Reply"),
            UNNotificationAction(identifier: "archive", title: "Archive", options: []),
            UNNotificationAction(identifier: "read", title: "Mark as Read", options: []),
        ], intentIdentifiers: [])
    }

    /// What a new-mail notification was clicked for: a button, done without bringing Wren forward, or the
    /// notification itself, which opens the conversation.
    func notificationAction(_ action: String, thread: String, in place: MailboxRef, reply text: String?) async {
        switch action {
        case "archive": await archive([thread], in: place)
        case "read": await setRead([thread], true, in: place)
        case "reply": await quickReply(text ?? "", to: thread, in: place)
        case UNNotificationDefaultActionIdentifier: show(thread, in: place)
        default: break
        }
    }

    private func quickReply(_ text: String, to threadId: String, in place: MailboxRef) async {
        guard let emails = try? await login(place.login)?.client.conversation(account: place.account, threadId: threadId),
              let email = emails.last(where: { !$0.isDraft }),
              var reply = draft(in: place, { .reply(to: email, all: false, account: $0, identities: $1, defaultFrom: defaultFrom(place)) })
        else {
            alert = "Wren couldn’t reach the server to send your reply: “\(text)”"
            return
        }
        reply.body = text + reply.body
        do {
            let saved = try await save(reply)
            reply.replaces = saved
            try await send(reply, savedAs: saved)
            await setRead([threadId], true, in: place)
        } catch {
            // Nothing typed is lost: the reply opens to send again.
            alert = "Your reply wasn’t sent: \(error.localizedDescription)"
            openWindow?(id: "compose", value: reply)
            NSApp.activate()
        }
    }

    /// Which of the new messages the "New message notifications" setting lets through.
    private func emailsToNotify(_ fresh: [Email], login: Login, inbox: MailboxRef) async -> [Email] {
        switch Self.notifyScope {
        case "primary":
            guard !fresh.isEmpty, tabsAvailable(in: inbox),
                  let page = try? await login.client.conversations(account: inbox.account, mailbox: inbox.mailbox, unreadOnly: true, category: InboxTab.primary.rawValue, nudged: false, limit: 20)
            else { return fresh }
            let primary = Set(page.list.map(\.email.id))
            return fresh.filter { primary.contains($0.id) }
        case "contacts":
            guard !fresh.isEmpty, let personal = login.personal, personal.capabilities.contains(Capability.contacts),
                  let saved = try? await login.client.savedContacts(account: personal.id)
            else { return fresh }
            let known = Set(saved.filter(\.saved).map { $0.email.lowercased() })
            return fresh.filter { email in (email.from ?? []).contains { known.contains($0.email.lowercased()) } }
        default:
            return fresh
        }
    }

    /// A notification for each new unread message in a sign-in's Inbox.
    private func notifyNewMail(_ login: Login) async {
        guard let personal = login.personal, let inbox = login.ref(role: "inbox", in: personal.id),
              let page = try? await login.client.conversations(account: inbox.account, mailbox: inbox.mailbox, limit: 20)
        else { return }
        let unread = page.list.map(\.email).filter(\.isUnread)
        // Notifications about mail that's been read or filed since, here or anywhere else, go away.
        // shortcut: only the newest 20 conversations are looked at, so with more unread than that the oldest
        // notifications go too.
        let center = UNUserNotificationCenter.current()
        let current = Set(unread.map(\.id))
        let stale = await center.deliveredNotifications()
            .filter { $0.request.content.userInfo["login"] as? String == login.id && !current.contains($0.request.identifier) }
            .map(\.request.identifier)
        if !stale.isEmpty { center.removeDeliveredNotifications(withIdentifiers: stale) }
        let known = login.announced
        login.announced = (known ?? []).union(unread.map(\.id))
        guard let known, Self.notifiesNewMail else { return }
        let fresh = unread.filter { !known.contains($0.id) }
        let wanted = await emailsToNotify(fresh, login: login, inbox: inbox)
        let sound = Self.newMailSound
        if !wanted.isEmpty, sound != "none", sound != "default" { NSSound(named: NSSound.Name(sound))?.play() }
        for email in wanted {
            let content = UNMutableNotificationContent()
            content.title = email.from?.first?.displayName ?? "New Message"
            content.subtitle = logins.count > 1 ? "\(login.username) · \(email.subject ?? "")" : email.subject ?? ""
            content.body = email.preview ?? ""
            content.sound = sound == "default" ? .default : nil
            content.categoryIdentifier = Self.newMail.identifier
            content.threadIdentifier = email.threadId
            // Clicking it opens the conversation; its buttons are in notificationAction (both from AppDelegate).
            content.userInfo = ["login": login.id, "account": inbox.account, "mailbox": inbox.mailbox, "thread": email.threadId]
            try? await center.add(UNNotificationRequest(identifier: email.id, content: content, trigger: nil))
        }
    }
}
