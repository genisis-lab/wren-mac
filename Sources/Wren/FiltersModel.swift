import Foundation
import Observation
import WrenKit

/// A sign-in's filters and blocked addresses as the Filters tab shows them, loaded again after each change.
@MainActor @Observable
final class FiltersModel {
    var filters: [MailFilter]?
    var blocked: [BlockedSender]?
    /// The sign-in the lists belong to.
    private(set) var loadedFor = ""

    /// Fetch what the sign-in's account has (each only with its feature). Errors go to the store's alert.
    func load(_ login: Login?, store: MailStore) async {
        guard let login, let account = login.personal else { return }
        if loadedFor != login.id {
            filters = nil
            blocked = nil
            loadedFor = login.id
        }
        do {
            if account.has(Feature.filters) { filters = try await login.client.filters(account: account.id) }
            if account.has(Feature.blocked) { blocked = try await login.client.blockedSenders(account: account.id) }
        } catch {
            store.alert = error.localizedDescription
        }
    }

    /// Run a change, then load again; false when the server refused (its words are in the store's alert).
    func change(_ login: Login?, store: MailStore, _ work: (JMAPClient, String) async throws -> Void) async -> Bool {
        guard let login, let account = login.personal else { return false }
        do {
            try await work(login.client, account.id)
        } catch {
            store.alert = error.localizedDescription
            return false
        }
        await load(login, store: store)
        return true
    }
}

extension MailStore {
    /// The sign-ins whose personal account has filters or blocked addresses.
    var filterLogins: [Login] {
        logins.filter { $0.personal?.has(Feature.filters) == true || $0.personal?.has(Feature.blocked) == true }
    }
}

extension MailFilter {
    /// What the filter matches, in the web's words ("from: boss@co.com · has attachment").
    func whenText() -> String {
        let c = criteria
        var parts: [String] = []
        if let t = c.from, !t.isEmpty { parts.append("from: \(t)") }
        if let t = c.to, !t.isEmpty { parts.append("to: \(t)") }
        if let t = c.subject, !t.isEmpty { parts.append("subject: \(t)") }
        if let t = c.hasWords, !t.isEmpty { parts.append("has: \(t)") }
        if let t = c.doesNotHave, !t.isEmpty { parts.append("-\(t)") }
        if c.hasAttachment == true { parts.append("has attachment") }
        return parts.joined(separator: " · ")
    }

    /// What the filter does, in the web's words ("Skip Inbox, Star it").
    func thenText(labels: [Mailbox]) -> String {
        let a = actions
        var parts: [String] = []
        if a.skipInbox == true { parts.append("Skip Inbox") }
        if a.markRead == true { parts.append("Mark as read") }
        if a.star == true { parts.append("Star it") }
        if a.important == true { parts.append("Mark as important") }
        if let id = a.labelId, !id.isEmpty { parts.append("Apply label “\(labels.first { $0.id == id }?.name ?? "?")”") }
        if let to = a.forwardTo, !to.isEmpty { parts.append("Forward to \(to)") }
        if a.trash == true { parts.append("Delete it") }
        if a.neverSpam == true { parts.append("Never send to Spam") }
        if a.alwaysSpam == true { parts.append("Send to Spam") }
        return parts.joined(separator: ", ")
    }
}
