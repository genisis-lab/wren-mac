import Foundation

/// A search typed as on Wren on the web (src/server/mail/search.ts in genisis-lab/mail), as a JMAP Email/query
/// filter: plain words, from: to: cc: bcc: subject: label: in: is: has: before: after: older_than: newer_than:
/// larger: smaller:, quotes around words that go together ("Ada Lovelace"), and a leading "-" to leave out what
/// matches. The few words Wren can't search by over JMAP (deliveredto:, category:, filename:, has:package) are
/// listed in `unsupported` instead of being searched for. Each word adds at most three parameters to the query, and
/// only the first 24 count (as on the web), so a search stays under the server's limit of 90.
public struct SearchQuery: Sendable, Equatable {
    /// The Email/query filter; nil when there's nothing to search for.
    public var filter: JSON?
    /// The words say where to look (in:…), so the search isn't kept to the mailbox being shown.
    public var scoped = false
    /// in:anywhere: Trash and Spam too.
    public var everywhere = false
    /// What was typed that this app can't search by, as typed.
    public var unsupported: [String] = []

    /// Matches nothing: a label id that can't exist (Wren's server answers no mail for it).
    static let nothing: JSON = ["inMailbox": "L0C0"]

    /// `mailboxes` are the account's (for in: and label:); `now` is what older_than: and newer_than: count back from.
    public init(_ text: String, mailboxes: [Mailbox], now: Date = .now) {
        var conditions: [JSON] = []
        var words: [String] = []
        func add(_ condition: JSON, _ negate: Bool) {
            conditions.append(negate ? ["operator": "NOT", "conditions": [condition]] : condition)
        }
        func folder(_ role: String) -> JSON {
            .string(mailboxes.first { $0.role == role }?.id ?? role)
        }
        // As on the web, a long query is cut short rather than refused.
        for token in Self.tokens(text).prefix(24) {
            let value = token.value
            switch token.key {
            case "from", "cc", "bcc", "subject":
                add([token.key!: .string(value)], token.negate)
            case "to":
                // Any of the recipients, as on the web.
                add(["operator": "OR", "conditions": [["to": .string(value)], ["cc": .string(value)], ["bcc": .string(value)]]], token.negate)
            case "label":
                let label = mailboxes.first { $0.role == nil && $0.name.lowercased() == value.lowercased() }
                add(label.map { ["inMailbox": .string($0.id)] } ?? Self.nothing, token.negate)
            case "has":
                switch value.lowercased() {
                case "attachment", "attachments":
                    add(["hasAttachment": true], token.negate)
                case "label", "labels", "userlabel", "userlabels":
                    // In a mailbox other than every folder: so in a label. Two parameters however many labels there
                    // are (the server takes at most 90).
                    let folders = Self.folderIds + mailboxes.compactMap { $0.role == nil || Self.folderIds.contains($0.id) ? nil : $0.id }
                    add(["inMailboxOtherThan": .array(folders.map(JSON.string))], token.negate)
                case "package", "packages", "tracking":
                    unsupported.append(token.typed)
                default:
                    break // The web ignores what it doesn't know here.
                }
            case "is":
                switch value.lowercased() {
                case "unread": add(["notKeyword": "$seen"], token.negate)
                case "read": add(["hasKeyword": "$seen"], token.negate)
                case "starred": add(["hasKeyword": "$flagged"], token.negate)
                case "important": add(["hasKeyword": "$important"], token.negate)
                case "snoozed": add(["inMailbox": folder("snoozed")], token.negate)
                default: break // The web ignores what it doesn't know here too.
                }
            case "in":
                let name = value.lowercased()
                if name == "anywhere" || name == "all" {
                    scoped = true
                    everywhere = true
                } else if let role = Self.folders[name] {
                    scoped = true
                    add(["inMailbox": folder(role)], token.negate)
                }
            case "before", "after":
                if let date = Self.date(value) { add([token.key!: .string(utcDate(date))], token.negate) }
            case "older_than", "newer_than":
                if let span = Self.span(value) {
                    // Never before 1970, so a huge span still makes a date the server can read.
                    let date = max(now.addingTimeInterval(-span), Date(timeIntervalSince1970: 0))
                    add([token.key == "older_than" ? "before" : "after": .string(utcDate(date))], token.negate)
                }
            case "larger":
                // The web finds mail bigger than the size; JMAP's minSize is "at least".
                if let size = Self.size(value) { add(["minSize": .number(Double(size + 1))], token.negate) }
            case "smaller":
                if let size = Self.size(value) { add(["maxSize": .number(Double(size))], token.negate) }
            case "deliveredto", "category", "filename":
                unsupported.append(token.typed)
            default:
                // Plain words; a "key:value" the web doesn't know is searched as words too.
                let text = token.key.map { "\($0) \(value)" } ?? value
                if text.trimmingCharacters(in: .whitespaces).isEmpty { break }
                if token.negate { add(["text": .string(text)], true) } else { words.append(text) }
            }
        }
        if !words.isEmpty { conditions.append(["text": .string(words.joined(separator: " "))]) }
        filter = conditions.count > 1 ? ["operator": "AND", "conditions": .array(conditions)] : conditions.first
    }

    /// The web's in: names, as JMAP roles (Wren's Spam is JMAP's junk).
    static let folders = ["inbox": "inbox", "sent": "sent", "drafts": "drafts", "archive": "archive", "spam": "junk", "trash": "trash"]
    /// Wren's folder mailboxes (src/server/jmap/ids.ts); every message is in one of them.
    static let folderIds = ["inbox", "archive", "drafts", "sent", "junk", "trash", "snoozed"]

    struct Token: Equatable {
        var key: String?
        var value: String
        var negate: Bool
        /// As it was typed, to say so when it can't be searched by.
        var typed: String
    }

    /// Words, key:value pairs and "quoted words", each maybe with a leading "-" (the web's tokenizer).
    static func tokens(_ text: String) -> [Token] {
        let regex = try! NSRegularExpression(pattern: #"(-)?(?:([a-z_]+):)?(?:"([^"]*)"|(\S+))"#, options: [.caseInsensitive])
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            func group(_ i: Int) -> String? { m.range(at: i).location == NSNotFound ? nil : ns.substring(with: m.range(at: i)) }
            let key = group(2)?.lowercased()
            let value = group(3) ?? group(4) ?? ""
            if value.isEmpty && key == nil { return nil }
            return Token(key: key, value: value, negate: group(1) != nil, typed: ns.substring(with: m.range))
        }
    }

    /// 2026/11/05 or 2026-11-05 (midnight UTC, as on the web), or a full ISO 8601 time.
    static func date(_ text: String) -> Date? {
        let parts = text.split(whereSeparator: { $0 == "/" || $0 == "-" })
        if parts.count == 3, parts[0].count == 4, let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]), (1...12).contains(m), (1...31).contains(d) {
            var utc = Calendar(identifier: .gregorian)
            utc.timeZone = TimeZone(identifier: "UTC")!
            return utc.date(from: DateComponents(year: y, month: m, day: d))
        }
        return parseUTCDate(text)
    }

    /// 3d, 2m or 1y: days, 30-day months and 365-day years, as on the web.
    static func span(_ text: String) -> TimeInterval? {
        let digits = text.dropLast()
        guard let unit = text.last?.lowercased(), !digits.isEmpty, digits.count < 10, digits.allSatisfy({ $0.isASCII && $0.isNumber }),
              let n = Double(digits) else { return nil }
        let day = 86_400.0
        switch unit {
        case "d": return n * day
        case "m": return n * 30 * day
        case "y": return n * 365 * day
        default: return nil
        }
    }

    /// 500k, 2.5M, 1GB or a number of bytes (1024s, as on the web).
    static func size(_ text: String) -> Int? {
        let regex = try! NSRegularExpression(pattern: #"^(\d{1,12}(?:\.\d{1,6})?)([kmg]?)b?$"#, options: [.caseInsensitive])
        let ns = text as NSString
        guard let m = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)), let n = Double(ns.substring(with: m.range(at: 1))) else { return nil }
        let unit = ns.substring(with: m.range(at: 2)).lowercased()
        let units: [String: Double] = ["k": 1024, "m": 1024 * 1024, "g": 1024 * 1024 * 1024]
        let multiplier = units[unit] ?? 1
        // At most a petabyte, which no message comes near.
        return Int(min(n * multiplier, 1e15).rounded())
    }
}

/// The search options panel's fields, read from a search and written back as one (as the web's panel does).
public struct SearchFields: Sendable, Equatable {
    public var from = ""
    public var to = ""
    public var subject = ""
    /// Has the words.
    public var words = ""
    /// Doesn't have: each word is left out.
    public var without = ""
    public var hasAttachment = false
    /// Date within: "", 1d, 7d, 1m, 6m or 1y.
    public var within = ""
    /// Search: "" (All Mail), inbox, sent, drafts, archive, spam, trash or anywhere.
    public var folder = ""

    public init() {}

    /// What a search already says, to start the panel from it.
    public init(parsing query: String) {
        let tokens = SearchQuery.tokens(query)
        func value(_ key: String) -> String {
            tokens.first { $0.key == key && !$0.negate }?.value ?? ""
        }
        from = value("from")
        to = value("to")
        subject = value("subject")
        // in:all is another name for in:anywhere; a place the panel doesn't offer (in:snoozed) shows as All Mail.
        let place = value("in").lowercased()
        let named = place == "all" ? "anywhere" : place
        folder = Self.places.contains(where: { $0.value == named }) ? named : ""
        hasAttachment = tokens.contains { $0.key == "has" && $0.value.lowercased().hasPrefix("attachment") && !$0.negate }
        if let span = tokens.first(where: { $0.key == "newer_than" && !$0.negate })?.value, Self.spans.contains(where: { $0.value == span }) { within = span }
        words = tokens.filter { $0.key == nil && !$0.negate }.map { $0.value.contains(" ") ? "\"\($0.value)\"" : $0.value }.joined(separator: " ")
        without = tokens.filter { $0.key == nil && $0.negate }.map(\.value).joined(separator: " ")
    }

    /// The search these fields make, in the web's words.
    public var query: String {
        func quoted(_ v: String) -> String { v.contains(where: \.isWhitespace) ? "\"\(v)\"" : v }
        var parts: [String] = []
        if !from.isEmpty { parts.append("from:\(quoted(from))") }
        if !to.isEmpty { parts.append("to:\(quoted(to))") }
        if !subject.isEmpty { parts.append("subject:\(quoted(subject))") }
        let has = words.trimmingCharacters(in: .whitespaces)
        if !has.isEmpty { parts.append(has) }
        parts += without.split(whereSeparator: \.isWhitespace).map { "-\($0)" }
        if hasAttachment { parts.append("has:attachment") }
        if !within.isEmpty { parts.append("newer_than:\(within)") }
        if !folder.isEmpty { parts.append("in:\(folder)") }
        return parts.joined(separator: " ")
    }

    /// One of the panel's choices: what it says, and what it puts in the search.
    public struct Choice: Hashable, Sendable {
        public var title: String
        public var value: String

        public init(_ title: String, _ value: String) {
            self.title = title
            self.value = value
        }
    }

    /// The panel's choices, as the web's.
    public static let spans = [Choice("Any Time", ""), Choice("1 Day", "1d"), Choice("1 Week", "7d"), Choice("1 Month", "1m"), Choice("6 Months", "6m"), Choice("1 Year", "1y")]
    public static let places = [
        Choice("All Mail", ""), Choice("Inbox", "inbox"), Choice("Sent", "sent"), Choice("Drafts", "drafts"), Choice("Archive", "archive"),
        Choice("Spam", "spam"), Choice("Trash", "trash"), Choice("Mail, Spam and Trash", "anywhere"),
    ]
}

extension Conversation {
    /// Whether every word typed is in the row's subject or among its recipients: how Scheduled, which isn't a search
    /// on the server, is searched.
    public func matches(_ text: String) -> Bool {
        let recipients = (email.to ?? []) + (email.cc ?? []) + (email.bcc ?? [])
        let places = [email.subject ?? ""] + recipients.flatMap { [$0.name ?? "", $0.email] }
        return text.split(whereSeparator: \.isWhitespace).allSatisfy { word in
            places.contains { $0.range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }
}
