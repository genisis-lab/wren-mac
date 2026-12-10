import Foundation
import WrenEngine

/// Mail kept on disk for one sign-in, so the app opens with mail showing and still shows it offline:
/// the accounts and mailboxes, the last list of each mailbox looked at, and the conversations opened most recently.
/// The lists can be searched offline (`search`).
public struct MailCache: Sendable {
    /// What the sidebar needs.
    public struct State: Codable, Sendable {
        public var accounts: [Account]
        public var mailboxes: [String: [Mailbox]]
        public var identities: [String: [Identity]]

        public init(accounts: [Account], mailboxes: [String: [Mailbox]], identities: [String: [Identity]]) {
            self.accounts = accounts
            self.mailboxes = mailboxes
            self.identities = identities
        }
    }

    public struct List: Codable, Sendable {
        public var conversations: [Conversation]
        public var total: Int

        public init(conversations: [Conversation], total: Int) {
            self.conversations = conversations
            self.total = total
        }
    }

    /// Copies of this cache share a lifetime and one store. Late requests cannot recreate a signed-out account's file.
    private final class Lifetime: @unchecked Sendable {
        private let lock = NSLock()
        private var active = true
        private var opened: Store?
        let folder: URL

        init(folder: URL) {
            self.folder = folder
        }

        /// Runs `work` on the store, opening it the first time; nil once signed out, or when it can't be opened.
        func whileActive<T>(_ work: (Store) -> T) -> T? {
            lock.lock()
            defer { lock.unlock() }
            guard active else { return nil }
            if opened == nil {
                opened = try? Store.open(path: folder.appendingPathComponent("Mail.sqlite").path)
                // The JSON files this cache was kept in before (a cache, so nothing is moved over).
                for old in ["state.json", "lists", "threads"] { try? FileManager.default.removeItem(at: folder.appendingPathComponent(old)) }
            }
            return opened.map(work)
        }

        func invalidate(_ work: () -> Void) {
            lock.lock()
            defer { lock.unlock() }
            guard active else { return }
            active = false
            opened?.close()
            opened = nil
            work()
        }
    }

    private let lifetime: Lifetime
    public var folder: URL { lifetime.folder }
    /// How many opened conversations to keep.
    public let keep: Int

    /// The cache is one SQLite file in `folder` (the Rust engine's store, engine/src/store.rs), made when first used.
    public init(folder: URL, keep: Int = 150) {
        lifetime = Lifetime(folder: folder)
        self.keep = keep
    }

    private func write<T: Encodable>(_ value: T, _ save: (Store, Data) -> Void) {
        // A cache: if it can't be written, the app still works from the server.
        guard let data = try? JSONEncoder().encode(value) else { return }
        lifetime.whileActive { save($0, data) }
    }

    private func read<T: Decodable>(_ type: T.Type, _ key: String) -> T? {
        guard let data = lifetime.whileActive({ $0.get(key: key) }) ?? nil else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    /// Keys in the store; ids are escaped so "/" in one can't stand for another key.
    private static func key(_ parts: String...) -> String {
        parts.map { $0.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? $0 }.joined(separator: "/")
    }

    public var state: State? {
        get { read(State.self, "state") }
        nonmutating set { if let newValue { write(newValue) { $0.put(key: "state", value: $1) } } }
    }

    public func list(account: String, mailbox: String) -> List? {
        read(List.self, Self.key("list", account, mailbox))
    }

    /// Keep a mailbox's list to show next time, and its rows to search offline.
    public func saveList(_ list: List, account: String, mailbox: String) {
        let key = Self.key("list", account, mailbox)
        write(list) { $0.put(key: key, value: $1) }
        let encoder = JSONEncoder()
        let rows = list.conversations.compactMap { c -> StoreRow? in
            guard let json = try? encoder.encode(c) else { return nil }
            let e = c.email
            func people(_ list: [EmailAddress]?) -> String { (list ?? []).flatMap { [$0.name ?? "", $0.email] }.joined(separator: " ") }
            return StoreRow(
                threadId: c.id, receivedMs: e.receivedAt.map { Int64(($0.timeIntervalSince1970 * 1000).rounded(.down)) }, subject: e.subject ?? "",
                sender: people(e.from), recipients: people((e.to ?? []) + (e.cc ?? []) + (e.bcc ?? [])), preview: e.preview ?? "",
                mailboxIds: e.mailboxIds.filter(\.value).keys.sorted(), keywords: e.keywords.filter(\.value).keys.sorted(),
                hasAttachment: e.hasAttachment ?? false, json: json
            )
        }
        lifetime.whileActive { $0.index(account: account, list: mailbox, rows: rows) }
    }

    /// What a search finds among the lists kept, newest first, for when the server can't be reached. It reads the
    /// search as the server does, but finds only what was in a list when it was last shown, and looks for words in
    /// subjects, people and previews. `unsupported` is what was typed that it couldn't search by.
    public func search(
        _ text: String, account: String, mailboxes: [Mailbox], in mailbox: String?, excluding: [String] = [], unreadOnly: Bool = false,
        limit: Int, now: Date = .now
    ) -> (list: List, unsupported: [String])? {
        let request = StoreSearch(
            account: account, text: text, nowMs: Int64((now.timeIntervalSince1970 * 1000).rounded(.down)),
            mailboxes: mailboxes.map { StoreMailbox(id: $0.id, name: $0.name, role: $0.role) }, mailbox: mailbox, excluding: excluding,
            unreadOnly: unreadOnly, limit: UInt32(clamping: max(0, limit))
        )
        guard let found = lifetime.whileActive({ $0.search(request: request) }) else { return nil }
        let decoder = JSONDecoder()
        let rows = found.rows.compactMap { try? decoder.decode(Conversation.self, from: $0) }
        return (List(conversations: rows, total: Int(clamping: found.total)), found.unsupported)
    }

    public func thread(_ id: String) -> [Email]? {
        read([Email].self, Self.key("thread", id))
    }

    /// Keep a conversation, and forget the ones saved longest ago beyond `keep`.
    public func saveThread(_ emails: [Email], id: String) {
        let key = Self.key("thread", id)
        let keep = UInt32(clamping: max(1, self.keep))
        write(emails) { $0.putKept(group: "thread", key: key, value: $1, keep: keep) }
    }

    /// Everything, for signing out. This instance and its copies cannot be used again; a new sign-in gets a new cache.
    public func delete() {
        let folder = folder
        lifetime.invalidate { try? FileManager.default.removeItem(at: folder) }
    }
}
