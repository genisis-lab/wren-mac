import Foundation
import WrenEngine

/// A search typed as on Wren on the web, as a JMAP Email/query filter: plain words, from: to: cc: bcc: subject:
/// label: in: is: has: before: after: older_than: newer_than: larger: smaller:, quotes around words that go together
/// ("Ada Lovelace"), and a leading "-" to leave out what matches. The search is read in Rust (engine/search), by the
/// same code the web's server runs as WebAssembly. Pass each account's advertised features so a server that
/// lacks a condition won't silently return broader results or apply bulk actions to them.
/// Each word adds at most three parameters to the query, and only the first 24 count (as on the web),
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
    public init(_ text: String, mailboxes: [Mailbox], now: Date = .now, features: Set<String> = [Feature.categories, Feature.searchFilters]) {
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
                if value.contains(where: \.isWhitespace) {
                    // JMAP text splits a phrase into words and loses adjacency.
                    guard features.contains(Feature.searchFilters) else { unsupported.append(part.typed); continue }
                    add(["phrase": .string(value)], negate)
                } else if negate {
                    add(["text": .string(value)], true)
                } else {
                    words.append(value)
                }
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
            case .category(let name):
                guard features.contains(Feature.categories) else { unsupported.append(part.typed); continue }
                add(["primary", "updates", "promotions"].contains(name) ? ["category": .string(name)] : Self.nothing, negate)
            case .deliveredTo(let value):
                guard features.contains(Feature.searchFilters) else { unsupported.append(part.typed); continue }
                add(["deliveredTo": .string(value)], negate)
            case .filename(let value):
                guard features.contains(Feature.searchFilters) else { unsupported.append(part.typed); continue }
                add(["filename": .string(value)], negate)
            case .hasPackage:
                guard features.contains(Feature.searchFilters) else { unsupported.append(part.typed); continue }
                add(["hasPackage": true], negate)
            }
        }
        guard unsupported.isEmpty else {
            filter = Self.nothing
            return
        }
        // Wren takes twelve words per JMAP text condition, up to 24 per search.
        for i in stride(from: 0, to: words.count, by: 12) {
            conditions.append(["text": .string(words[i...].prefix(12).joined(separator: " "))])
        }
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
    public var deliveredTo = ""
    public var filename = ""
    public var category = ""
    public var hasPackage = false
    /// Negated operators, repeats, and other terms without their own control.
    public var other = ""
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
        var positive: [String] = [], negative: [String] = [], extra: [String] = []
        for token in SearchQuery.tokens(query) {
            guard let key = token.key else {
                if token.negate { negative.append(String(token.typed.dropFirst())) }
                else { positive.append(token.typed) }
                continue
            }
            guard !token.negate, !token.value.isEmpty else { extra.append(token.typed); continue }
            let lower = token.value.lowercased()
            let place = lower == "all" ? "anywhere" : lower
            switch key {
            case "from" where from.isEmpty: from = token.value
            case "to" where to.isEmpty: to = token.value
            case "subject" where subject.isEmpty: subject = token.value
            case "deliveredto" where deliveredTo.isEmpty: deliveredTo = token.value
            case "filename" where filename.isEmpty: filename = token.value
            case "category" where category.isEmpty && Self.categories.contains(where: { $0.value == lower }): category = lower
            case "in" where folder.isEmpty && Self.places.contains(where: { $0.value == place }): folder = place
            case "newer_than" where within.isEmpty && Self.spans.contains(where: { $0.value == lower }): within = lower
            case "has" where !hasAttachment && ["attachment", "attachments"].contains(lower): hasAttachment = true
            case "has" where !hasPackage && ["package", "packages", "tracking"].contains(lower): hasPackage = true
            default: extra.append(token.typed)
            }
        }
        words = positive.joined(separator: " ")
        without = negative.joined(separator: " ")
        other = extra.joined(separator: " ")
    }

    public var tooManyTerms: Bool { SearchQuery.tokens(query).count > 24 }

    /// The search these fields make, in the web's words.
    public var query: String {
        func quoted(_ v: String) -> String { v.contains(where: \.isWhitespace) ? "\"\(v)\"" : v }
        var parts: [String] = []
        if !from.isEmpty { parts.append("from:\(quoted(from))") }
        if !to.isEmpty { parts.append("to:\(quoted(to))") }
        if !subject.isEmpty { parts.append("subject:\(quoted(subject))") }
        if !deliveredTo.isEmpty { parts.append("deliveredto:\(quoted(deliveredTo))") }
        if !filename.isEmpty { parts.append("filename:\(quoted(filename))") }
        if !category.isEmpty { parts.append("category:\(category)") }
        let has = words.trimmingCharacters(in: .whitespaces)
        if !has.isEmpty { parts.append(has) }
        parts += SearchQuery.tokens(without).map { "-\($0.typed)" }
        if hasAttachment { parts.append("has:attachment") }
        if hasPackage { parts.append("has:package") }
        if !within.isEmpty { parts.append("newer_than:\(within)") }
        if !folder.isEmpty { parts.append("in:\(folder)") }
        if !other.isEmpty { parts.append(other) }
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
    public static let categories = [Choice("Any Category", ""), Choice("Primary", "primary"), Choice("Updates", "updates"), Choice("Promotions", "promotions")]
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
