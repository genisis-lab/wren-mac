import Foundation
import WrenKit

extension MailStore {
    /// Whether an attachment is someone's public key that this sign-in can save (it needs Wren's PGP keys).
    func canSaveKey(_ part: BodyPart, in place: MailboxRef? = nil) -> Bool {
        guard part.isPublicKeyFile, let place = place ?? threadPlace else { return false }
        return login(place.login)?.personal?.has(Feature.pgpKeys) == true
    }

    /// Save an attached public key for the person to write to and check, as the web's Save Key does.
    /// Answers what to tell them; the server's refusal (not a key, a private key) comes as the error.
    func saveAttachedKey(_ part: BodyPart, in place: MailboxRef? = nil) async throws -> String {
        guard let place = place ?? threadPlace, let login = login(place.login), let account = login.personal?.id else { throw NotConnected() }
        let data = try await download(part, in: place)
        guard let armored = String(data: data, encoding: .utf8) else { throw PGP.Failure("That attachment isn’t an armored (text) key.") }
        let saved = try await login.client.savePgpKey(armored: armored, account: account)
        return saved.replaced ? "You already had this key; it’s up to date now" : "Key saved"
    }
}
