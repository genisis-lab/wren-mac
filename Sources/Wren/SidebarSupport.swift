import SwiftUI

/// What the sidebar's list selects. Favorites repeat mailboxes that also have rows of their own, and a List can't
/// tell two rows with the same tag apart (both would highlight), so a favorite's row carries `favorite: true`.
/// Either way the selection means the same `ref`: the sidebar maps it back to `MailStore.selectedMailbox`.
struct SidebarItem: Hashable {
    var ref: MailboxRef
    var favorite: Bool
}

/// Which sidebar sections are collapsed, and which mailboxes are favorites; both kept in UserDefaults.
@MainActor
@Observable
final class SidebarState {
    static let shared = SidebarState()

    private static let collapsedKey = "sidebarCollapsedSections"
    private static let favoritesKey = "sidebarFavorites"

    private(set) var collapsed: Set<String>
    /// The favorites the person chose (nil until they add or remove one: then the defaults show).
    private(set) var chosen: [MailboxRef]?

    private init() {
        let defaults = UserDefaults.standard
        collapsed = Set(defaults.stringArray(forKey: Self.collapsedKey) ?? [])
        if let text = defaults.string(forKey: Self.favoritesKey), let data = text.data(using: .utf8) {
            chosen = try? JSONDecoder().decode([MailboxRef].self, from: data)
        } else {
            chosen = nil
        }
    }

    // MARK: Collapsing

    func binding(_ key: String) -> Binding<Bool> {
        Binding(
            get: { !self.collapsed.contains(key) },
            set: { expanded in
                if expanded { self.collapsed.remove(key) } else { self.collapsed.insert(key) }
                UserDefaults.standard.set(self.collapsed.sorted(), forKey: Self.collapsedKey)
            }
        )
    }

    // MARK: Favorites

    /// All Inboxes (with several sign-ins), and the first sign-in's Starred, Drafts and Sent.
    private func defaultFavorites(_ store: MailStore) -> [MailboxRef] {
        var refs: [MailboxRef] = []
        if store.logins.count > 1 { refs.append(.allInboxes) }
        if let login = store.logins.first, let account = login.personal {
            let boxes = store.sidebar(login, account: account)
            for role in ["flagged", "drafts", "sent"] {
                if let box = boxes.first(where: { $0.role == role }) {
                    refs.append(MailboxRef(login: login.id, account: account.id, mailbox: box.id))
                }
            }
        }
        return refs
    }

    /// The favorites to show: the ones that still exist.
    func favorites(_ store: MailStore) -> [MailboxRef] {
        var seen = Set<MailboxRef>()
        return (chosen ?? defaultFavorites(store)).filter { ref in
            let exists = ref == .allInboxes ? store.logins.count > 1 : store.mailbox(ref) != nil
            return exists && seen.insert(ref).inserted
        }
    }

    func isFavorite(_ ref: MailboxRef, _ store: MailStore) -> Bool {
        favorites(store).contains(ref)
    }

    func add(_ ref: MailboxRef, _ store: MailStore) {
        var list = favorites(store)
        guard !list.contains(ref) else { return }
        list.append(ref)
        save(list)
    }

    func remove(_ ref: MailboxRef, _ store: MailStore) {
        save(favorites(store).filter { $0 != ref })
    }

    private func save(_ list: [MailboxRef]) {
        chosen = list
        if let data = try? JSONEncoder().encode(list), let text = String(data: data, encoding: .utf8) {
            UserDefaults.standard.set(text, forKey: Self.favoritesKey)
        }
    }
}

/// One quiet line at the bottom of the sidebar: what Wren is doing, or when it last heard from the server.
struct SidebarStatusLine: View {
    @Environment(MailStore.self) private var store

    private struct Status {
        var text: String
        /// Clicking runs Get New Mail.
        var canRefresh: Bool
    }

    var body: some View {
        TimelineView(.everyMinute) { context in
            content(now: context.date)
        }
    }

    @ViewBuilder
    private func content(now: Date) -> some View {
        if let status = status(now: now) {
            Button {
                Task { await store.refresh() }
            } label: {
                Text(status.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .allowsHitTesting(status.canRefresh)
            .help(status.canRefresh ? "Get New Mail" : status.text)
        }
    }

    private func status(now: Date) -> Status? {
        let sending = store.logins.reduce(0) { $0 + (store.outbox.sending.contains($1.id) ? store.outbox.count($1.id) : 0) }
        if sending > 0 {
            return Status(text: sending == 1 ? "Sending 1 message…" : "Sending \(sending) messages…", canRefresh: false)
        }
        let waiting = store.logins.reduce(0) { $0 + store.queuedCount($1) + store.outbox.count($1.id) }
        if store.online == false {
            let text = waiting == 0 ? "Offline" : "Offline · \(waiting) \(waiting == 1 ? "change" : "changes") waiting"
            return Status(text: text, canRefresh: true)
        }
        if let failing = store.logins.first(where: { $0.problem != nil }) {
            let server = failing.client.server.host ?? failing.username
            return Status(text: "Can’t connect to \(server)", canRefresh: true)
        }
        if store.refreshing {
            return Status(text: "Checking for mail…", canRefresh: false)
        }
        guard let updated = store.lastUpdated else { return nil }
        return Status(text: "Updated \(Self.ago(updated, now: now))", canRefresh: true)
    }

    private static func ago(_ date: Date, now: Date) -> String {
        let minutes = max(0, Int(now.timeIntervalSince(date) / 60))
        if minutes < 1 { return "just now" }
        if minutes < 60 { return minutes == 1 ? "1 minute ago" : "\(minutes) minutes ago" }
        let hours = minutes / 60
        if hours < 24 { return hours == 1 ? "1 hour ago" : "\(hours) hours ago" }
        let days = hours / 24
        return days == 1 ? "1 day ago" : "\(days) days ago"
    }
}
