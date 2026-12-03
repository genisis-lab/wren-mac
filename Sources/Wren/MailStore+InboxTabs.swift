import Foundation
import WrenKit

/// The Inbox's tabs (Primary, Updates, Promotions) and the nudged mail that comes back to it, on servers that share
/// them (Feature.categories, Feature.nudges).
extension MailStore {
    /// The tab shown above the list: only in one account's own Inbox (not All Inboxes, a view or a search), when
    /// that account has tabs and its person turned them on.
    var shownInboxTab: InboxTab? {
        guard let ref = selectedMailbox, ref != .allInboxes, search.trimmingCharacters(in: .whitespaces).isEmpty,
              tabsAvailable(in: ref) else { return nil }
        return inboxTab
    }

    /// Whether `ref` is an Inbox whose account has tabs turned on.
    func tabsAvailable(in ref: MailboxRef) -> Bool {
        guard ref != .allInboxes, MailView(id: ref.mailbox) == nil, mailbox(ref)?.role == "inbox",
              let login = login(ref.login), login.preferences?.inboxTabs == true else { return false }
        return login.accounts.first { $0.id == ref.account }?.has(Feature.categories) == true
    }

    /// What an Inbox's query adds: the tab's category, and whether sent mail nobody replied to comes with it (in
    /// Primary, where that mail belongs, or with no tabs; not while searching).
    func inboxFilter(for place: MailboxRef) -> (category: String?, nudged: Bool) {
        guard place != .allInboxes, MailView(id: place.mailbox) == nil, mailbox(place)?.role == "inbox",
              let account = login(place.login)?.accounts.first(where: { $0.id == place.account }) else { return (nil, false) }
        let tab = place == selectedMailbox ? shownInboxTab : nil
        let searching = !search.trimmingCharacters(in: .whitespaces).isEmpty
        let nudged = account.has(Feature.nudges) && !searching && (tab == nil || tab == .primary)
        return (tab?.rawValue, nudged)
    }

    /// Bring the tabs' unread counts up to date (after the list loads); they stay as they were when that fails.
    func refreshTabCounts() {
        guard shownInboxTab != nil, let ref = selectedMailbox, let login = login(ref.login) else { return }
        Task {
            guard let counts = try? await login.client.unreadCounts(account: ref.account, inbox: ref.mailbox),
                  selectedMailbox == ref else { return }
            tabUnread = counts
        }
    }

    /// Whether a conversation's row can be moved to a tab (Move to Tab in the menu).
    var offersMoveToTab: Bool {
        guard let ref = selectedMailbox, ref != .allInboxes, MailView(id: ref.mailbox) == nil else { return false }
        return login(ref.login)?.accounts.first { $0.id == ref.account }?.has(Feature.categories) == true
    }

    /// Move conversations to a tab, and from now on their sender's mail follows (the server's rule), then load again.
    func moveToTab(_ ids: Set<String>, _ tab: InboxTab) async {
        guard let ref = selectedMailbox, let login = login(ref.login) else { return }
        do {
            try await login.client.moveToTab(tab, threads: Array(ids), account: ref.account)
        } catch {
            login.problem = error.localizedDescription
        }
        await loadList()
    }
}
