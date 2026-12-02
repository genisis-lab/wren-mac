import Foundation
import Observation
import WrenKit

/// A sign-in's addresses (aliases and sign-up addresses) and the limits, loaded again after each change.
@MainActor @Observable
final class AliasesModel {
    var list: AliasList?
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
