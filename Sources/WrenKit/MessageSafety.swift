import Foundation

/// What the reader says about one message's safety, decided the way the web app's message view does, so the views
/// only draw it. Everything is empty or false for a server that sends none of these details.
public struct MessageSafety: Equatable, Sendable {
    /// One of the SPF, DKIM or DMARC results, with how to colour it.
    public struct Badge: Equatable, Sendable {
        public enum Tone: Equatable, Sendable { case pass, fail, neutral }
        public var name: String
        public var result: String
        public var tone: Tone
        /// "SPF: pass", as the web writes it.
        public var text: String { "\(name): \(result)" }
    }

    /// Shown as "Be careful with this message": it claims to be from your own domain but isn't.
    public var spoofed: Bool
    /// Incoming mail whose sender couldn't be verified (DMARC failed), outside Spam.
    public var unverified: Bool
    /// In Spam: the text of the "Why is this message in spam?" box.
    public var spamReason: String?
    /// The address a message came to when it isn't one of yours ("via …").
    public var via: String?
    /// Who sent it from a shared mailbox ("sent by …").
    public var sentBy: String?
    public var badges: [Badge]
    /// "spam score 6.5", when the server gave one.
    public var spamScore: String?
    /// Signed and verified: SPF and DKIM both passed on received mail.
    public var verified: Bool

    public static let spoofTitle = "Be careful with this message"
    public static let spamTitle = "Why is this message in spam?"
    public static let unverifiedText = "Be careful with this message — the sender couldn’t be verified."

    /// What the spoof banner says about the sender's address.
    public static func spoofText(address: String) -> String {
        "It says it’s from \(address), an address on your own domain, but it didn’t come from this server and failed the checks that prove who sent it. Don’t click links, open attachments or reply with personal details."
    }

    /// `mine`: your addresses, lower case. `received`: mail that came to you (not one you sent or a draft).
    public init(_ email: Email, mine: Set<String>, received: Bool, inSpam: Bool) {
        let auth = email.authResults ?? [:]
        spoofed = email.spoofWarning == true
        unverified = received && !inSpam && auth["dmarc"] == "fail"
        if inSpam {
            let reasons = auth["reasons"] ?? ""
            spamReason = reasons.isEmpty ? "It matched spam filters or a sender you blocked." : "Spam signals: \(reasons)"
        }
        if received, let to = email.deliveredTo, !to.isEmpty, !mine.contains(to.lowercased()) { via = to } else { via = nil }
        if let by = email.sentBy { sentBy = by.name.flatMap { $0.isEmpty ? nil : $0 } ?? by.email }
        badges = ["spf", "dkim", "dmarc"].compactMap { key in
            guard let result = auth[key], !result.isEmpty else { return nil }
            return Badge(name: key.uppercased(), result: result, tone: result == "pass" ? .pass : result == "fail" ? .fail : .neutral)
        }
        if let score = email.spamScore, email.authResults != nil {
            spamScore = "spam score " + (score == score.rounded() ? String(Int(score)) : String(score))
        }
        verified = received && auth["dkim"] == "pass" && auth["spf"] == "pass"
    }

    /// Whether the header offers a Details disclosure.
    public var hasDetails: Bool { !badges.isEmpty || spamScore != nil }
}

/// What the web asks before reporting or blocking, and how it words the result.
public enum SenderAction {
    public static let reportQuestion = "Report this message as phishing?"
    public static let reportDetail = "It moves to Spam and your administrator is told about it."
    public static let reported = "Reported as phishing and moved to Spam. Thanks for flagging it."
    public static func blockQuestion(_ address: String) -> String { "Block \(address)?" }
    public static let blockDetail = "Future messages go to Spam."
    public static func blocked(_ address: String, moved: Int) -> String {
        "\(address) blocked" + (moved > 0 ? " · \(moved) message(s) moved to Spam" : "")
    }
    public static let stopQuestion = "Stop sharing this message?"
    public static let stopDetail = "The link stops working right away and the message is deleted from the server."
    public static let stopped = "Stopped sharing. The link no longer works."
}

/// The words for a private-link message, from the web's card.
public enum PrivateLinkText {
    /// "Private link · expires …", "Private link · expired …", or what recipients get when no time is known.
    public static func title(_ link: PrivateLinkInfo, now: Date = Date(), format: (Date) -> String) -> String {
        guard let expires = link.expiresAt else {
            let period = [1: "a day", 7: "a week", 30: "a month"][link.days] ?? "\(link.days) days"
            return "Private link · recipients get a link that stops working \(period) after it’s sent"
        }
        return expires > now ? "Private link · expires \(format(expires))" : "Private link · expired \(format(expires))"
    }
    /// Whether the link still works (so it can be stopped).
    public static func isLive(_ link: PrivateLinkInfo, now: Date = Date()) -> Bool {
        (link.expiresAt ?? .distantPast) > now
    }
}

extension JMAPClient {
    /// Report an incoming message as phishing (Wren's extension); the server moves it to Spam.
    public func reportPhishing(emailId: String, account: String) async throws {
        try await safetyCall("Email/reportPhishing", ["accountId": .string(account), "emailId": .string(emailId)])
    }

    /// Block a sender; the server moves their mail to Spam. Returns how many messages moved.
    @discardableResult
    public func blockSender(address: String, account: String) async throws -> Int {
        let r = try await safetyCall("Sender/block", ["accountId": .string(account), "address": .string(address)])
        return r["moved"]?.int ?? 0
    }

    /// Stop sharing a private-link message now.
    public func withdrawPrivateLink(emailId: String, account: String) async throws {
        try await safetyCall("PrivateLink/withdraw", ["accountId": .string(account), "emailId": .string(emailId)])
    }

    /// Try delivering a failed message again.
    public func retryDelivery(emailId: String, account: String) async throws {
        try await safetyCall("EmailSubmission/retry", ["accountId": .string(account), "emailId": .string(emailId)])
    }

    @discardableResult
    private func safetyCall(_ method: String, _ arguments: [String: JSON]) async throws -> JSON {
        do {
            return try await call([(method, .object(arguments))])[0]
        } catch JMAPError.method(let type, let detail) where type == "forbidden" || type == "invalidArguments" {
            let fallback = type == "forbidden" ? "You can’t do this in this mailbox." : "The server couldn’t do this."
            throw JMAPError.method(type, detail ?? fallback)
        }
    }
}
