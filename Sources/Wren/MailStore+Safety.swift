import Foundation
import WrenKit

/// What the reader knows and does about a message's safety: the details the server sends, Report Phishing, Block,
/// stopping a private link, and trying delivery again.
extension MailStore {
    /// The account's place for a message in the open conversation (or the given window).
    private func safetyPlace(_ place: MailboxRef?) -> (MailboxRef, Login, Account)? {
        guard let place = place ?? threadPlace, let login = login(place.login),
              let account = login.accounts.first(where: { $0.id == place.account }) else { return nil }
        return (place, login, account)
    }

    /// Mail that came to you: not a draft, and not in Sent.
    func isReceived(_ email: Email, in place: MailboxRef?) -> Bool {
        guard let (place, _, _) = safetyPlace(place), !email.isDraft else { return false }
        if let sent = mailbox(role: "sent", in: place)?.id, email.mailboxIds[sent] == true { return false }
        return true
    }

    /// What to say about this message's safety; nil when the account doesn't share the details.
    func safety(of email: Email, in place: MailboxRef?) -> MessageSafety? {
        guard let (place, login, account) = safetyPlace(place), account.has(Feature.safety) else { return nil }
        var mine = Set((login.identities[place.account] ?? []).map { $0.email.lowercased() })
        if account.isPersonal { mine.insert(login.username.lowercased()) }
        let spam = mailbox(role: "junk", in: place)?.id
        return MessageSafety(email, mine: mine, received: isReceived(email, in: place), inSpam: spam.map { email.mailboxIds[$0] == true } ?? false)
    }

    /// Whether Report Phishing and Block apply: received mail on a server that has them.
    func canReport(_ email: Email, in place: MailboxRef?) -> Bool {
        guard let (place, _, account) = safetyPlace(place) else { return false }
        return account.has(Feature.report) && isReceived(email, in: place)
    }

    /// The private-link card is for mail you sent, where the server has private links.
    func showsPrivateLink(_ email: Email, in place: MailboxRef?) -> Bool {
        guard let (_, _, account) = safetyPlace(place) else { return false }
        return account.has(Feature.privateLinks) && email.privateLink != nil
    }

    /// Retry, on servers that have it and in accounts you can send from.
    func canRetry(in place: MailboxRef?) -> Bool {
        guard let (place, _, account) = safetyPlace(place) else { return false }
        return account.has(Feature.retry) && canSend(in: place)
    }

    /// Stop Sharing needs the same: an account you can send from.
    func canStopSharing(in place: MailboxRef?) -> Bool {
        guard let (place, _, _) = safetyPlace(place) else { return false }
        return canSend(in: place)
    }

    /// Report a message as phishing; the server moves it to Spam. Reloads what's showing, and returns what to tell the person.
    @discardableResult
    func reportPhishing(_ email: Email, in place: MailboxRef?) async -> String? {
        guard let (place, login, _) = safetyPlace(place) else { return nil }
        var result: String?
        do {
            try await login.client.reportPhishing(emailId: email.id, account: place.account)
            result = SenderAction.reported
        } catch {
            alert = error.localizedDescription
        }
        await refresh(login)
        return result
    }

    /// Block a sender; the server moves their mail to Spam. Reloads what's showing.
    @discardableResult
    func blockSender(_ address: String, in place: MailboxRef?) async -> String? {
        guard let (place, login, _) = safetyPlace(place) else { return nil }
        var result: String?
        do {
            let moved = try await login.client.blockSender(address: address, account: place.account)
            result = SenderAction.blocked(address, moved: moved)
        } catch {
            alert = error.localizedDescription
        }
        await refresh(login)
        return result
    }

    /// Stop sharing a private-link message now. Reloads what's showing.
    @discardableResult
    func stopSharing(_ email: Email, in place: MailboxRef?) async -> String? {
        guard let (place, login, _) = safetyPlace(place) else { return nil }
        var result: String?
        do {
            try await login.client.withdrawPrivateLink(emailId: email.id, account: place.account)
            result = SenderAction.stopped
        } catch {
            alert = error.localizedDescription
        }
        await refresh(login)
        return result
    }

    /// Try delivering a message again. Returns whether the server took the request.
    func retryDelivery(_ email: Email, in place: MailboxRef?) async -> Bool {
        guard let (place, login, _) = safetyPlace(place) else { return false }
        do {
            try await login.client.retryDelivery(emailId: email.id, account: place.account)
            return true
        } catch {
            alert = error.localizedDescription
            return false
        }
    }
}
