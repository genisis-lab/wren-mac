import Foundation
import Observation
import WrenKit

/// A sign-in's addresses (aliases and sign-up addresses) and the limits, loaded again after each change.
@MainActor @Observable
final class AliasesModel {
    var list: AliasList?
    /// What the server refused last, in its words, shown at the top of the tab (Settings is a window of its own).
    var problem: String?
    private(set) var loadedFor = ""

    func load(_ login: Login?, store: MailStore) async {
        guard let login, let account = login.personal, account.has(Feature.aliases) else { return }
        if loadedFor != login.id {
            list = nil
            loadedFor = login.id
        }
        do {
            list = try await login.client.aliases(account: account.id)
        } catch {
            problem = error.localizedDescription
        }
    }

    /// Run a change, then load again; the server's words when it refused, else nil.
    func change(_ login: Login?, store: MailStore, _ work: (JMAPClient, String) async throws -> Void) async -> String? {
        guard let login, let account = login.personal else { return nil }
        do {
            try await work(login.client, account.id)
        } catch {
            return error.localizedDescription
        }
        problem = nil
        await load(login, store: store)
        return nil
    }

    /// A change made from the tab itself, whose refusal shows at the top of the tab.
    func act(_ login: Login?, store: MailStore, _ work: (JMAPClient, String) async throws -> Void) async -> Bool {
        let refused = await change(login, store: store, work)
        if let refused { problem = refused }
        return refused == nil
    }
}

extension MailStore {
    /// The sign-ins whose personal account has aliases.
    var aliasLogins: [Login] { logins(with: Feature.aliases) }
}

extension MailAlias {
    /// How much it received, in the web's words.
    var receivedText: String {
        guard received > 0 else { return "nothing received yet" }
        let count = "\(received.formatted()) received"
        guard let last = lastReceived else { return count }
        return "\(count) · last \(last.formatted(.relative(presentation: .named)))"
    }

    /// The line under the address: what it received, or that it is off.
    var statusText: String {
        enabled ? receivedText : "Off: mail sent here bounces"
    }
}
