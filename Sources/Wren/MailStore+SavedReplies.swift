import Foundation
import WrenKit

/// Saved replies (canned responses) in a sign-in's personal account, on servers that have them
/// (Feature.savedReplies). They are listed in the compose toolbar and edited in Settings.
extension MailStore {
    /// The sign-ins whose personal account has saved replies.
    var savedReplyLogins: [Login] {
        logins.filter { $0.personal?.has(Feature.savedReplies) == true }
    }

    /// The sign-in a draft is written in, when it has saved replies.
    func savedReplyLogin(for draft: Draft) -> Login? {
        guard let found = login(draft.login) ?? logins.first else { return nil }
        return found.personal?.has(Feature.savedReplies) == true ? found : nil
    }

    /// Fetch the list again (when the compose window or the Settings tab appears, and after each change).
    func loadSavedReplies(_ login: Login?) async {
        guard let login, let account = login.personal, account.has(Feature.savedReplies) else { return }
        do {
            login.savedReplies = try await login.client.savedReplies(account: account.id)
        } catch {
            alert = error.localizedDescription
        }
    }

    /// Save a new reply; false when it wasn't saved (the reason is in `alert`).
    func createSavedReply(name: String, html: String, in login: Login?) async -> Bool {
        await change(login) { client, account in _ = try await client.createSavedReply(name: name, html: html, account: account) }
    }

    /// Change a reply's name, text or both (nil stays as it is).
    func updateSavedReply(_ reply: SavedReply, name: String?, html: String?, in login: Login?) async -> Bool {
        await change(login) { client, account in try await client.updateSavedReply(reply.id, name: name, html: html, account: account) }
    }

    func deleteSavedReply(_ reply: SavedReply, in login: Login?) async -> Bool {
        await change(login) { client, account in try await client.deleteSavedReply(reply.id, account: account) }
    }

    /// Run a change on the personal account, then load the list again.
    private func change(_ login: Login?, _ work: (JMAPClient, String) async throws -> Void) async -> Bool {
        guard let login, let account = login.personal else { return false }
        do {
            try await work(login.client, account.id)
        } catch {
            alert = error.localizedDescription
            return false
        }
        await loadSavedReplies(login)
        return true
    }

    /// What was written in a draft, without the signature and the quoted or forwarded text, as HTML for a reply
    /// ("" when nothing was written).
    nonisolated static func writtenHTML(of draft: Draft) -> String {
        var mine = draft.html ?? Draft.html(fromText: draft.ownText)
        for marker in ["<div class=\"wren-quote\"", "<div class=\"wren-forward\"", "<div class=\"wren-signature\""] {
            if let r = mine.range(of: marker) { mine = String(mine[..<r.lowerBound]) }
        }
        let text = plainText(fromHTML: mine).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty && !mine.contains("<img") ? "" : mine.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A name to start from: the subject without "Re:" or "Fwd:", at most 60 characters.
    nonisolated static func suggestedReplyName(_ subject: String) -> String {
        var name = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        while let r = name.range(of: #"^(re|fwd?)\s*:\s*"#, options: [.regularExpression, .caseInsensitive]) {
            name = String(name[r.upperBound...])
        }
        return String(name.prefix(60)).trimmingCharacters(in: .whitespaces)
    }

    /// A reply's text as the Mac edits it: plain, without tags.
    nonisolated static func replyText(_ html: String) -> String {
        plainText(fromHTML: html).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Plain text as simple HTML: &, < and > escaped, each line a div (an empty line a div with a break).
    nonisolated static func replyHTML(fromText text: String) -> String {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        return lines.map { line in
            let safe = line.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            return safe.isEmpty ? "<div><br></div>" : "<div>\(safe)</div>"
        }.joined()
    }
}
