import Foundation

/// The JMAP capabilities Wren speaks.
public enum Capability {
    public static let core = "urn:ietf:params:jmap:core"
    public static let mail = "urn:ietf:params:jmap:mail"
    public static let submission = "urn:ietf:params:jmap:submission"
    /// Fastmail's mail extension, which Wren uses for snooze.
    public static let snooze = "https://cyrusimap.org/ns/jmap/mail"
    public static let quota = "urn:ietf:params:jmap:quota"
    public static let vacation = "urn:ietf:params:jmap:vacationresponse"
    public static let contacts = "urn:ietf:params:jmap:contacts"
    /// Wren's own extension: calendar invitations, private links, PGP keys, preferences and the admin unlock
    /// (docs/jmap.md in genisis-lab/mail).
    public static let wren = "https://github.com/genisis-lab/mail/jmap"
}

public struct Session: Decodable, Sendable {
    public struct AccountInfo: Decodable, Sendable {
        public var name: String
        public var isPersonal: Bool
        public var accountCapabilities: [String: JSON]
    }

    public var apiUrl: String
    /// Where senders' pictures come from (Wren's extension, newer servers): `{accountId}` and `{address}` filled in.
    public var avatarUrl: String? { capabilities[Capability.wren]?["avatarUrl"]?.string }
    public var downloadUrl: String
    public var uploadUrl: String
    public var eventSourceUrl: String?
    public var username: String
    public var accounts: [String: AccountInfo]
    public var capabilities: [String: JSON]

    /// The accounts with mail: the person's own first, then each shared mailbox they belong to.
    public var mailAccounts: [Account] {
        accounts.filter { $0.value.accountCapabilities[Capability.mail] != nil }
            .map { id, info in
                let wren = info.accountCapabilities[Capability.wren]
                return Account(
                    id: id, name: info.name, isPersonal: info.isPersonal, capabilities: Set(info.accountCapabilities.keys),
                    canSend: wren?["canSend"]?.bool, canUnsubscribe: wren?["unsubscribe"]?.bool,
                    hasPreferences: wren?["preferences"]?.bool, adminRole: wren?["adminRole"]?.string,
                    features: Set(wren?["features"]?.array?.compactMap(\.string) ?? [])
                )
            }
            .sorted { ($0.isPersonal ? 0 : 1, $0.name) < ($1.isPersonal ? 0 : 1, $1.name) }
    }
}

public struct Account: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var isPersonal: Bool
    public var capabilities: Set<String>
    /// Whether you can send from it (false in a shared mailbox you can only read); nil when the server doesn't say.
    public var canSend: Bool?
    /// Whether the server can unsubscribe from mailing lists for you (Wren's extension, newer servers).
    public var canUnsubscribe: Bool?
    /// Whether Wren's Preferences (default From, signatures) can be read and changed here (own account, newer servers).
    public var hasPreferences: Bool?
    /// "owner", "admin" or "helpdesk" when this person may unlock the admin panel in the app (own account only).
    public var adminRole: String?
    /// What else Wren shares with apps here (its extension's `features`, newer servers): see `Feature`.
    public var features: Set<String>

    public init(
        id: String, name: String, isPersonal: Bool, capabilities: Set<String>, canSend: Bool? = nil, canUnsubscribe: Bool? = nil,
        hasPreferences: Bool? = nil, adminRole: String? = nil, features: Set<String> = []
    ) {
        self.id = id
        self.name = name
        self.isPersonal = isPersonal
        self.capabilities = capabilities
        self.canSend = canSend
        self.canUnsubscribe = canUnsubscribe
        self.hasPreferences = hasPreferences
        self.features = features
        self.adminRole = adminRole
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        isPersonal = try c.decode(Bool.self, forKey: .isPersonal)
        capabilities = try c.decode(Set<String>.self, forKey: .capabilities)
        canSend = try c.decodeIfPresent(Bool.self, forKey: .canSend)
        canUnsubscribe = try c.decodeIfPresent(Bool.self, forKey: .canUnsubscribe)
        hasPreferences = try c.decodeIfPresent(Bool.self, forKey: .hasPreferences)
        adminRole = try c.decodeIfPresent(String.self, forKey: .adminRole)
        // Accounts kept on this Mac by an earlier version have none until the server is asked again.
        features = try c.decodeIfPresent(Set<String>.self, forKey: .features) ?? []
    }

    /// Whether the server shares this with apps here (see `Feature`).
    public func has(_ feature: String) -> Bool { features.contains(feature) }

    public var canSnooze: Bool { capabilities.contains(Capability.snooze) }
    /// Invitations, private links and PGP keys.
    public var hasWren: Bool { capabilities.contains(Capability.wren) }
}

public struct EmailAddress: Codable, Hashable, Sendable {
    public var name: String?
    public var email: String

    public init(name: String? = nil, email: String) {
        self.name = name
        self.email = email
    }

    public var displayName: String {
        if let name, !name.isEmpty { return name }
        return email
    }

    /// As typed in an address field: `Name <email>`, quoting names that hold separators.
    public var formatted: String {
        guard let name, !name.isEmpty else { return email }
        let safe = name.contains(where: { ",;<>\"".contains($0) }) ? "\"\(name.replacingOccurrences(of: "\"", with: ""))\"" : name
        return "\(safe) <\(email)>"
    }
}

public struct Mailbox: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    /// Folders have a role (inbox, archive, drafts, sent, junk, trash, snoozed); labels don't.
    public var role: String?
    public var sortOrder: Int
    public var totalEmails: Int
    public var unreadEmails: Int
    /// Conversations in it, and conversations with unread mail in it (what the sidebar counts, as on the web).
    public var totalThreads: Int
    public var unreadThreads: Int
    /// A label's colour, "#rrggbb" (Wren's extension, newer servers); nil for folders.
    public var color: String?

    public init(
        id: String, name: String, role: String?, sortOrder: Int, totalEmails: Int, unreadEmails: Int, totalThreads: Int = 0, unreadThreads: Int = 0,
        color: String? = nil
    ) {
        self.id = id
        self.name = name
        self.role = role
        self.sortOrder = sortOrder
        self.totalEmails = totalEmails
        self.unreadEmails = unreadEmails
        self.totalThreads = totalThreads
        self.unreadThreads = unreadThreads
        self.color = color
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        role = try c.decodeIfPresent(String.self, forKey: .role)
        sortOrder = try c.decode(Int.self, forKey: .sortOrder)
        totalEmails = try c.decode(Int.self, forKey: .totalEmails)
        unreadEmails = try c.decode(Int.self, forKey: .unreadEmails)
        // Mailboxes kept on this Mac by an earlier version have only the message counts: those stand in until
        // the server is asked again.
        totalThreads = try c.decodeIfPresent(Int.self, forKey: .totalThreads) ?? totalEmails
        unreadThreads = try c.decodeIfPresent(Int.self, forKey: .unreadThreads) ?? unreadEmails
        color = try c.decodeIfPresent(String.self, forKey: .color)
    }
}

public struct Identity: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var email: String
    public var textSignature: String?
    /// The signature as set in Wren on the web, with its formatting and links (Wren keeps it as HTML).
    public var htmlSignature: String? = nil

    public var address: EmailAddress { EmailAddress(name: name, email: email) }
}

public struct BodyPart: Codable, Hashable, Sendable {
    public var partId: String?
    public var blobId: String?
    public var size: Int
    public var name: String?
    public var type: String
    public var disposition: String?
    public var cid: String?

    public init(partId: String? = nil, blobId: String? = nil, size: Int, name: String? = nil, type: String, disposition: String? = nil, cid: String? = nil) {
        self.partId = partId
        self.blobId = blobId
        self.size = size
        self.name = name
        self.type = type
        self.disposition = disposition
        self.cid = cid
    }
}

public struct BodyValue: Codable, Hashable, Sendable {
    public var value: String

    public init(value: String) {
        self.value = value
    }
}

public struct Email: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var threadId: String
    public var mailboxIds: [String: Bool]
    public var keywords: [String: Bool]
    public var from: [EmailAddress]?
    public var to: [EmailAddress]?
    public var cc: [EmailAddress]?
    public var bcc: [EmailAddress]?
    public var replyTo: [EmailAddress]?
    public var subject: String?
    public var receivedAt: Date?
    public var preview: String?
    public var hasAttachment: Bool?
    public var messageId: [String]?
    public var inReplyTo: [String]?
    public var references: [String]?
    public var textBody: [BodyPart]?
    public var htmlBody: [BodyPart]?
    public var attachments: [BodyPart]?
    public var bodyValues: [String: BodyValue]?
    /// The raw message, which a PGP/MIME signature is checked against.
    public var blobId: String?
    /// The calendar invitation in the message (Wren's extension), if any.
    public var invite: Invite?
    /// List mail with an unsubscribe link Wren can use, and whether you've already unsubscribed from its sender
    /// (Wren's extension).
    public var canUnsubscribe: Bool?
    public var unsubscribed: Bool?

    // Wren's extension, newer servers (each with a `Feature`; nil from a server without it).
    /// Its remote pictures' addresses through Wren's picture proxy: original address → proxied address.
    public var images: [String: String]?
    /// The inbox tab it's in: "primary", "updates" or "promotions".
    public var category: String?
    /// Its conversation is muted; "remind me if no reply" is set on it (for when).
    public var pinned: Bool?
    public var draftFollowUpAt: Date?
    public var muted: Bool?
    public var followUpAt: Date?
    /// Mail you sent, back in the Inbox because nobody replied.
    public var nudged: Bool?
    /// A one-time code found in incoming mail.
    public var code: String?
    /// What Wren knows about where it came from: a sender that may not be who they say, the SPF, DKIM and DMARC
    /// results ("spf": "pass", …, and "reasons" for Spam), the spam score, the address it came to, and who on the
    /// team sent it from a shared mailbox.
    public var spoofWarning: Bool?
    public var authResults: [String: String]?
    public var spamScore: Double?
    public var deliveredTo: String?
    public var sentBy: EmailAddress?
    /// Shared conversation assignment or resolution. Notes never enter the mail cache.
    public var teamLabel: String?
    /// Sent as a private link: for how many days, and until when.
    public var privateLink: PrivateLinkInfo?

    /// When a snoozed message comes back (Fastmail's mail extension), in the lists that ask for it.
    public var snoozed: Snoozed?

    public var isUnread: Bool { keywords["$seen"] != true }
    /// Starred, as Wren calls it on the web and here ($flagged).
    public var isFlagged: Bool { keywords["$flagged"] == true }
    /// Marked as important ($important).
    public var isImportant: Bool { keywords["$important"] == true }
    public var isDraft: Bool { keywords["$draft"] == true }

    /// The HTML body, when the message has one.
    public var html: String? {
        htmlBody?.first(where: { $0.type == "text/html" }).flatMap { $0.partId.flatMap { bodyValues?[$0]?.value } }
    }

    /// The message as plain text (from its text part, or its HTML with the tags taken out).
    public var text: String {
        if let part = textBody?.first(where: { $0.type == "text/plain" }), let id = part.partId, let value = bodyValues?[id]?.value { return value }
        return html.map(plainText(fromHTML:)) ?? preview ?? ""
    }

    /// Files to show under the message (inline images used by the HTML are left out).
    public var files: [BodyPart] {
        let html = self.html ?? ""
        return (attachments ?? []).filter { part in
            guard part.disposition == "inline", let cid = part.cid else { return true }
            return !html.contains("cid:\(cid)")
        }
    }
}

/// Email's "snoozed" property: when the message wakes up again.
public struct Snoozed: Codable, Hashable, Sendable {
    public var until: Date?
}

/// A message sent as a private link (Email's "privateLink", Wren's extension).
public struct PrivateLinkInfo: Codable, Hashable, Sendable {
    public var days: Int
    public var expiresAt: Date?

    public init(days: Int, expiresAt: Date?) {
        self.days = days
        self.expiresAt = expiresAt
    }
}

/// What a Wren server shares with apps beyond JMAP (its extension's `features`).
public enum Feature {
    public static let recurringSend = "recurringSend"
    public static let images = "images"
    public static let avatars = "avatars"
    public static let categories = "categories"
    public static let searchFilters = "searchFilters"
    public static let labelColors = "labelColors"
    public static let threadActions = "threadActions"
    public static let team = "team"
    public static let safety = "safety"
    public static let codes = "codes"
    public static let privateLinks = "privateLinks"
    public static let nudges = "nudges"
    public static let pins = "pins"
    public static let waiting = "waiting"
    public static let report = "report"
    public static let sendNow = "sendNow"
    public static let retry = "retry"
    public static let savedReplies = "savedReplies"
    public static let settings = "settings"
    public static let vacationContactsOnly = "vacationContactsOnly"
    // The web pages the Mac has its own windows for (your own account only).
    public static let contacts = "contacts"
    public static let calendar = "calendar"
    public static let packages = "packages"
    public static let subscriptions = "subscriptions"
    public static let filters = "filters"
    public static let blocked = "blocked"
    public static let pgpKeys = "pgpKeys"
    public static let aliases = "aliases"
    public static let savedSearches = "savedSearches"

    /// What the list asks for of each message, beyond `listProperties`.
    public static func listProperties(_ features: Set<String>) -> [String] {
        var properties = (features.contains(categories) ? ["category"] : [])
            + (features.contains(threadActions) ? ["muted", "followUpAt"] : [])
            + (features.contains(nudges) ? ["nudged"] : [])
            + (features.contains(codes) ? ["code"] : [])
        if features.contains(pins) { properties.append("pinned") }
        return properties
            + (features.contains(team) ? ["teamLabel"] : [])
    }

    /// What the reader asks for of each message, beyond `fullProperties`.
    public static func readerProperties(_ features: Set<String>) -> [String] {
        listProperties(features)
            + (features.contains(images) ? ["images"] : [])
            + (features.contains(safety) ? ["spoofWarning", "authResults", "spamScore", "deliveredTo", "sentBy"] : [])
            + (features.contains(privateLinks) ? ["privateLink"] : [])
            + (features.contains(waiting) ? ["draftFollowUpAt"] : [])
    }
}

/// A calendar invitation, as Wren's web app shows it (Email's "invite" property).
public struct Invite: Codable, Hashable, Sendable {
    public struct Person: Codable, Hashable, Sendable {
        public var email: String
        public var name: String?
        /// ACCEPTED, TENTATIVE, DECLINED or NEEDS-ACTION, as the invitation has it.
        public var status: String?
    }

    public enum Answer: String, CaseIterable, Sendable {
        case accepted, tentative, declined

        /// From the invitation's own spelling (ACCEPTED, TENTATIVE, DECLINED).
        public init?(status: String?) {
            guard let answer = status.flatMap({ Answer(rawValue: $0.lowercased()) }) else { return nil }
            self = answer
        }

        public var button: String {
            switch self {
            case .accepted: "Accept"
            case .tentative: "Maybe"
            case .declined: "Decline"
            }
        }

        public var sentence: String {
            switch self {
            case .accepted: "You’re going."
            case .tentative: "You might go."
            case .declined: "You declined."
            }
        }
    }

    /// REQUEST, CANCEL, REPLY…
    public var method: String?
    public var summary: String?
    public var location: String?
    public var start: Date?
    public var end: Date?
    public var allDay: Bool?
    /// CONFIRMED, TENTATIVE or CANCELLED.
    public var status: String?
    public var organizer: Person?
    public var me: Person?
    /// The answer already sent from Wren.
    public var rsvp: String?
    /// Whether it can be answered (sent by its organizer, not cancelled, and addressed to you).
    public var canReply: Bool?
    /// The event's id, its notes, its video-call link (https), the organizer's time zone (such as "Europe/Berlin"),
    /// everyone invited, and whether it repeats; as Wren's server reads them from the invitation.
    public var uid: String?
    public var description: String?
    public var url: String?
    public var timeZone: String?
    public var attendees: [Person]?
    public var recurring: Bool?

    public var isCancelled: Bool { method == "CANCEL" || status == "CANCELLED" }
    /// The answer sent from Wren, or else the one the invitation lists for you.
    public var answer: Answer? { Answer(status: rsvp) ?? Answer(status: me?.status) }

    /// When, as one line: "Wed, Dec 16, 5:00 – 5:30 PM", or the days of an all-day event.
    public func when(calendar: Calendar = .current) -> String? {
        guard let start else { return nil }
        if allDay == true {
            // An all-day event ends at the start of the day after its last.
            let last = end.map { $0.addingTimeInterval(-1) } ?? start
            let days = calendar.isDate(start, inSameDayAs: last) ? nil : last
            return days.map { (start..<max($0, start)).formatted(.interval.weekday().month().day()) } ?? start.formatted(.dateTime.weekday().month().day().year())
        }
        guard let end, end > start else { return start.formatted(.dateTime.weekday().month().day().hour().minute()) }
        return (start..<end).formatted(.interval.weekday().month().day().hour().minute())
    }
}

/// What unsubscribing from a mailing list did: Wren asked the list ("one-click"), sent the list's unsubscribe
/// email ("email"), or has a page for you to finish on ("link", with its address).
public struct Unsubscribed: Hashable, Sendable {
    public var method: String
    public var url: URL?
    public var sender: String?
}

/// The person's private key as backed up in Wren on the web: still encrypted with their passphrase.
public struct PgpBackup: Codable, Hashable, Sendable {
    public var fingerprint: String
    public var armored: String
    public var updatedAt: Date?
}

/// A row of the message list: a conversation, shown by its newest message in the mailbox.
public struct Conversation: Codable, Hashable, Sendable, Identifiable {
    public var email: Email
    public var count: Int
    /// Where a search matched, when the list is a search.
    public var snippet: SearchSnippet?
    /// Every message of the conversation, with just who sent it, when, where it is and its keywords (for who the
    /// row names, and which of them wrote something unread). Nil when they couldn't be loaded.
    public var members: [Email]?
    public var id: String { email.threadId }
}

/// A search match in a message's subject and text, with the matching words marked (`<mark>…</mark>`, HTML-escaped).
public struct SearchSnippet: Codable, Hashable, Sendable {
    public var subject: String?
    public var preview: String?

    /// Snippet markup as pieces of plain text, and whether each is a match.
    public static func pieces(_ markup: String) -> [(text: String, isMatch: Bool)] {
        var out: [(String, Bool)] = []
        var rest = Substring(markup)
        while !rest.isEmpty {
            let open = rest.range(of: "<mark>")
            let before = open.map { rest[..<$0.lowerBound] } ?? rest
            if !before.isEmpty { out.append((unescape(before), false)) }
            guard let open else { break }
            rest = rest[open.upperBound...]
            let close = rest.range(of: "</mark>")
            let match = close.map { rest[..<$0.lowerBound] } ?? rest
            if !match.isEmpty { out.append((unescape(match), true)) }
            rest = close.map { rest[$0.upperBound...] } ?? ""
        }
        return out
    }

    /// One line of text, as the list shows it.
    private static func unescape(_ s: Substring) -> String {
        var s = s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        for (entity, ch) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&")] {
            s = s.replacingOccurrences(of: entity, with: ch)
        }
        return s
    }
}

/// The out-of-office reply (RFC 8621 section 8). Wren keeps one per person.
public struct VacationResponse: Codable, Hashable, Sendable {
    public var isEnabled = false
    public var fromDate: Date?
    public var toDate: Date?

    /// The "last day" you pick runs to the end of that day, 23:59:59 local time, as on the web.
    public static func endOfDay(_ date: Date, calendar: Calendar = .current) -> Date {
        calendar.date(bySettingHour: 23, minute: 59, second: 59, of: date) ?? date
    }
    public var subject: String?
    public var textBody: String?
    /// Reply only to people in your Contacts (nil: a server that doesn't offer it).
    public var contactsOnly: Bool?

    public init() {}

    /// The VacationResponse/set patch that turns `old` into this one: only what changed, so a reply written
    /// with formatting on the web keeps it unless its text is edited here.
    public func patch(from old: VacationResponse) -> JSON {
        var p: [String: JSON] = [:]
        if isEnabled != old.isEnabled { p["isEnabled"] = .bool(isEnabled) }
        if fromDate != old.fromDate { p["fromDate"] = fromDate.map { .string(utcDate($0)) } ?? .null }
        if toDate != old.toDate { p["toDate"] = toDate.map { .string(utcDate($0)) } ?? .null }
        if let contactsOnly, contactsOnly != old.contactsOnly { p["contactsOnly"] = .bool(contactsOnly) }
        if (subject ?? "") != (old.subject ?? "") { p["subject"] = .string(subject ?? "") }
        if (textBody ?? "") != (old.textBody ?? "") {
            p["textBody"] = .string(textBody ?? "")
            p["htmlBody"] = .null
        }
        return .object(p)
    }
}

/// Storage used and allowed (RFC 9425), in bytes.
public struct Quota: Codable, Hashable, Sendable {
    public var used: Int
    public var hardLimit: Int

    /// How full, from 0 to 1 (0 when there's no limit).
    public var fraction: Double { hardLimit > 0 ? min(1, Double(used) / Double(hardLimit)) : 0 }
}

public struct UploadedBlob: Codable, Hashable, Sendable {
    public var blobId: String
    public var type: String
    public var size: Int
}

extension JSONDecoder {
    /// JMAP dates are RFC 3339 (UTCDate), with or without fractions of a second.
    static let jmap: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            if let date = try? Date(text, strategy: .iso8601) { return date }
            if let date = try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Not a date: \(text)"))
        }
        return d
    }()
}

/// A UTCDate for JMAP, such as 2026-10-26T09:00:00Z.
func utcDate(_ date: Date) -> String {
    date.formatted(.iso8601)
}

/// A UTCDate from JMAP, with or without fractions of a second.
func parseUTCDate(_ text: String) -> Date? {
    (try? Date(text, strategy: .iso8601)) ?? (try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
}
