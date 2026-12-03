import Foundation
import WrenKit

/// Settings that follow the account on servers that keep them (Feature.settings): what a sign-in's own value
/// is, and saving a change to every such sign-in. Without a value, the Mac's own setting stands.
extension MailStore {
    /// How long a message waits before it goes: the sign-in's own choice, else this Mac's.
    func holdSeconds(for login: Login) -> Int {
        login.preferences?.undoSendSeconds ?? Self.undoSendSeconds
    }

    /// Whether Send Now is offered for a held message: its account has it.
    func canSendNow(_ pending: PendingSend) -> Bool {
        guard let login = login(pending.login) else { return false }
        return login.accounts.first { $0.id == pending.account }?.has(Feature.sendNow) == true
    }

    /// Whether remote pictures load without asking in a message of this place: the sign-in's choice when it has
    /// one, else `own` (this Mac's setting).
    func loadsRemoteContent(in place: MailboxRef?, own: Bool) -> Bool {
        guard let shown = login(place?.login ?? threadPlace?.login)?.preferences?.showImages else { return own }
        return shown == "always"
    }

    /// The sign-ins whose personal account keeps settings and whose values are loaded.
    var syncedLogins: [Login] {
        logins.filter { $0.personal?.has(Feature.settings) == true && $0.preferences != nil }
    }

    /// The first such sign-in's settings, which Settings shows.
    var syncedPreferences: Preferences? {
        syncedLogins.first?.preferences
    }

    /// Apply a change to every such sign-in's settings. A refusal is shown.
    func saveSynced(_ change: (inout Preferences) -> Void) async {
        for login in syncedLogins {
            guard let personal = login.personal, let old = login.preferences else { continue }
            var new = old
            change(&new)
            do {
                try await login.client.setPreferences(new, was: old, account: personal.id)
                login.preferences = try await login.client.preferences(account: personal.id)
            } catch {
                alert = error.localizedDescription
            }
        }
    }

    /// Turn the Inbox's tabs on or off for every such sign-in, then load the list again.
    func saveInboxTabs(_ on: Bool) async {
        await saveSynced { $0.inboxTabs = on }
        await loadList()
    }

    /// Turn sender pictures on or off for every such sign-in; the pictures kept are dropped.
    func saveSenderPictures(_ on: Bool) async {
        await saveSynced { $0.senderPictures = on }
        SenderPictures.shared.clear()
    }
}
