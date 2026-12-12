import Foundation
import WrenKit

/// Mute, merge and "remind me if no reply" on conversations, and label colours, on servers that have them
/// (Feature.threadActions, Feature.labelColors).
extension MailStore {
    /// The rows among `ids` that are in the list.
    func rows(_ ids: Set<String>) -> [Conversation] { conversations.filter { ids.contains($0.id) } }

    /// Whether the account that holds a conversation lists a feature.
    private func has(_ feature: String, at place: MailboxRef?) -> Bool {
        guard let place, let login = login(place.login) else { return false }
        return login.accounts.first { $0.id == place.account }?.has(feature) == true
    }

    /// Whether the conversation actions are offered for these rows: every one is in an account that has them.
    func offersThreadActions(_ ids: Set<String>) -> Bool {
        let rows = rows(ids)
        return !rows.isEmpty && rows.allSatisfy { has(Feature.threadActions, at: place(of: $0.id)) }
    }

    func offersPin(_ ids: Set<String>) -> Bool {
        guard !ids.isEmpty, !(selectsAll && ids == selectedThreads) else { return false }
        return ids.allSatisfy { has(Feature.pins, at: place(of: $0)) }
    }

    /// Whether the selection can be merged: two or more conversations, not "select all".
    func canMerge(_ ids: Set<String>) -> Bool { ids.count >= 2 && !(selectsAll && ids == selectedThreads) }

    /// Every one of these is muted (so the menu says Unmute).
    func allMuted(_ ids: Set<String>) -> Bool {
        let rows = rows(ids)
        return !rows.isEmpty && rows.allSatisfy { $0.email.muted == true }
    }

    /// The one conversation's reminder: when mail it has that you sent is waiting for a reply, nil when it has
    /// none; `offered` says whether to offer one (a single conversation with mail you sent).
    func followUp(of ids: Set<String>) -> (offered: Bool, at: Date?) {
        guard ids.count == 1, let c = rows(ids).first, let place = place(of: c.id),
              let sent = mailbox(role: "sent", in: place) else { return (false, nil) }
        let mine = (c.members ?? [c.email]).contains { $0.mailboxIds[sent.id] == true && !$0.isDraft }
        return (mine, c.email.followUpAt)
    }

    /// Run a conversation action, then load the list again (Mute moves mail out of the Inbox).
    func act(_ action: ThreadAction, on ids: Set<String>) async {
        var groups: [MailboxRef: [String]] = [:]
        for id in ids { if let place = place(of: id) { groups[place, default: []].append(id) } }
        for (place, threads) in groups {
            guard let login = login(place.login) else { continue }
            do {
                try await login.client.threadAct(action, threads: threads, account: place.account)
            } catch {
                login.problem = error.localizedDescription
            }
        }
        await loadList()
    }

    /// Whether a label's colour can be changed: its account has colours.
    func offersLabelColor(_ ref: MailboxRef) -> Bool { has(Feature.labelColors, at: ref) }

    /// Give a label a colour, then load the mailboxes again.
    func setLabelColor(_ ref: MailboxRef, to hex: String) async {
        guard let login = login(ref.login) else { return }
        do {
            try await login.client.setLabelColor(ref.mailbox, to: hex, account: ref.account)
        } catch {
            login.problem = error.localizedDescription
        }
        await refresh(login)
    }
}
