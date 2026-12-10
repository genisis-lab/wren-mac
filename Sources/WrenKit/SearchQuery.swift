import Foundation
import WrenEngine

/// A search typed as on Wren on the web, as a JMAP Email/query filter: plain words, from: to: cc: bcc: subject:
/// label: in: is: has: before: after: older_than: newer_than: larger: smaller:, quotes around words that go together
/// ("Ada Lovelace"), and a leading "-" to leave out what matches. The search is read in Rust (engine/search), by the
/// same code the web's server runs as WebAssembly, so a search means the same in both. The few words Wren can't
/// search by over JMAP (deliveredto:, category:, filename:, has:package) are listed in `unsupported` instead of being
/// searched for. Each word adds at most three parameters to the query, and only the first 24 count (as on the web),
/// so a search stays under the server's limit of 90.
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
        func date(_ ms: Int64) -> JSON {
            .string(utcDate(Date(timeIntervalSince1970: Double(ms) / 1000)))
        }
        for part in Self.parts(text, now: now) {
            let negate = part.negate
            switch part.term {
            case .text(let value):
                if negate { add(["text": .string(value)], true) } else { words.append(value) }
            case .from(let value): add(["from": .string(value)], negate)
            case .cc(let value): add(["cc": .string(value)], negate)
            case .bcc(let value): add(["bcc": .string(value)], negate)
            case .subject(let value): add(["subject": .string(value)], negate)
            case .to(let value):
                // Any of the recipients, as on the web.
                add(["operator": "OR", "conditions": [["to": .string(value)], ["cc": .string(value)], ["bcc": .string(value)]]], negate)
            case .label(let name):
                let label = mailboxes.first { $0.role == nil && $0.name.lowercased() == name.lowercased() }
                add(label.map { ["inMailbox": .string($0.id)] } ?? Self.nothing, negate)
            case .hasAttachment:
                add(["hasAttachment": true], negate)
            case .hasLabels:
                // In a mailbox other than every folder: so in a label. Two parameters however many labels there are
                // (the server takes at most 90).
                let folders = Self.folderIds + mailboxes.compactMap { $0.role == nil || Self.folderIds.contains($0.id) ? nil : $0.id }
                add(["inMailboxOtherThan": .array(folders.map(JSON.string))], negate)
            case .unread: add(["notKeyword": "$seen"], negate)
            case .read: add(["hasKeyword": "$seen"], negate)
            case .starred: add(["hasKeyword": "$flagged"], negate)
            case .important: add(["hasKeyword": "$important"], negate)
            case .snoozed: add(["inMailbox": folder("snoozed")], negate)
            case .folder(let name):
                scoped = true
                add(["inMailbox": folder(Self.folders[name] ?? name)], negate)
            case .anywhere:
                scoped = true
                everywhere = true
            case .before(let ms): add(["before": date(ms)], negate)
            case .after(let ms): add(["after": date(ms)], negate)
            case .larger(let bytes):
                // The web finds mail bigger than the size; JMAP's minSize is "at least".
                add(["minSize": .number(Double(bytes + 1))], negate)
            case .smaller(let bytes): add(["maxSize": .number(Double(bytes))], negate)
            case .deliveredTo, .filename, .category, .hasPackage:
                unsupported.append(part.typed)
            }
        }
        if !words.isEmpty { conditions.append(["text": .string(words.joined(separator: " "))]) }
        filter = conditions.count > 1 ? ["operator": "AND", "conditions": .array(conditions)] : conditions.first
    }

    /// The web's in: names, as JMAP roles (Wren's Spam is JMAP's junk).
    static let folders = ["inbox": "inbox", "sent": "sent", "drafts": "drafts", "archive": "archive", "spam": "junk", "trash": "trash"]
    /// Wren's folder mailboxes (src/server/jmap/ids.ts); every message is in one of them.
    static let folderIds = ["inbox", "archive", "drafts", "sent", "junk", "trash", "snoozed"]

    /// A search read into terms, by the shared parser (only the first 24 words count; words that ask for nothing
    /// Wren knows, such as is:sparkly, are left out).
    static func parts(_ text: String, now: Date) -> [SearchPart] {
        searchParse(text: text, nowMs: Int64((now.timeIntervalSince1970 * 1000).rounded(.down)))
    }

    struct Token: Equatable {
        var key: String?
        var value: String
        var negate: Bool
        /// As it was typed.
        var typed: String
    }

    /// Words, key:value pairs and "quoted words", each maybe with a leading "-" (the web's tokenizer).
    static func tokens(_ text: String) -> [Token] {
        searchTokens(text: text).map { Token(key: $0.key, value: $0.value, negate: $0.negate, typed: $0.typed) }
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
