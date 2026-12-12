import Foundation

// What the sidebar and the message list show, worked out the way Wren on the web works it out (its sidebar
// counters and thread summaries), so both read the same.

// MARK: Counts

extension Mailbox {
    /// The number by a mailbox in the sidebar, as on the web: conversations with unread mail in the Inbox, Spam and
    /// labels; every conversation in Snoozed and Scheduled; every message in Drafts; nothing in Sent, Archive, Trash,
    /// Starred, Important and All Mail.
    public var sidebarCount: Int {
        switch role {
        case "drafts": totalEmails
        case "snoozed", "scheduled": totalThreads
        case "waiting", "sent", "archive", "trash", "flagged", "important", "all": 0
        default: unreadThreads
        }
    }

    /// A count as the sidebar writes it: nothing for none, and 9,999+ past that.
    public static func countText(_ count: Int, locale: Locale = .current) -> String? {
        guard count > 0 else { return nil }
        return count > 9999 ? 9999.formatted(.number.locale(locale)) + "+" : count.formatted(.number.locale(locale))
    }
}

// MARK: Rows

/// Someone in a conversation, as a row names them.
public struct Participant: Hashable, Sendable {
    public var name: String
    public var email: String
    /// You: mail you sent, or mail from one of your addresses.
    public var isMe: Bool
    /// They wrote something that's unread in the mailbox shown.
    public var unread: Bool

    public init(name: String, email: String, isMe: Bool = false, unread: Bool = false) {
        self.name = name
        self.email = email
        self.isMe = isMe
        self.unread = unread
    }
}

/// Where a row is shown: the mailbox, and the account around it.
public struct RowContext: Sendable {
    /// The mailbox shown (the row's own folder when searching all mail or in a view).
    public var mailbox: String
    /// The account's folders by id, with their roles (inbox, archive, drafts, sent, junk, trash, snoozed); labels aren't in it.
    public var roles: [String: String]
    /// Your addresses, in lower case.
    public var me: Set<String>
    /// The view shown, when it's one (Starred, Important, All Mail, Scheduled): it says who the row names and whether
    /// it has an Inbox chip, as the web's views do, whatever folder the row's own message is in.
    public var view: MailView?

    public init(mailbox: String, roles: [String: String], me: Set<String>, view: MailView? = nil) {
        self.mailbox = mailbox
        self.roles = roles
        self.me = me
        self.view = view
    }
}

/// What a row shows of a conversation.
public struct RowSummary: Hashable, Sendable {
    /// Everyone who wrote, each where they last wrote (so the newest is last); in Sent and Drafts, who the newest
    /// message is to.
    public var people: [Participant]
    /// `people` are recipients ("To: …"): in Sent and Drafts.
    public var toRecipients: Bool
    /// How many messages (drafts only count in Drafts; Spam and Trash only in themselves).
    public var count: Int
    public var unread: Bool
    public var starred: Bool
    public var important: Bool
    /// One of its messages is a draft (the row says so, outside Drafts).
    public var hasDraft: Bool
    /// One of its messages is in the Inbox and the row isn't (an "Inbox" chip).
    public var inboxChip: Bool
    /// The labels on its messages, but the one shown.
    public var labels: Set<String>

    /// Who the row names: the last three people, "me" for you, by first name when there's more than one.
    public var names: [Participant] {
        let last = people.suffix(3)
        return last.map { p in
            var p = p
            p.name = p.isMe ? "me" : last.count > 1 ? Self.firstName(p.name) : p.name
            return p
        }
    }

    /// "Ada" from "Ada Lovelace", "ada" from "ada@example.com".
    static func firstName(_ name: String) -> String {
        name.split(whereSeparator: { $0.isWhitespace || $0 == "@" }).first.map(String.init) ?? name
    }
}

extension Conversation {
    /// Its messages in a mailbox, oldest first: the ones known, or just the row's own when they aren't.
    public func messages(in mailbox: String?) -> [Email] {
        let known = mailbox.map { box in (members ?? []).filter { $0.mailboxIds[box] == true } } ?? []
        return known.isEmpty ? [email] : known.sorted { ($0.receivedAt ?? .distantPast) < ($1.receivedAt ?? .distantPast) }
    }

    /// The row, as Wren on the web sums up a conversation for its list.
    public func summary(_ context: RowContext) -> RowSummary {
        let box = context.mailbox
        let role = context.roles[box]
        func folder(_ role: String) -> String? { context.roles.first { $0.value == role }?.key }
        func isIn(_ m: Email, _ id: String?) -> Bool { id.map { m.mailboxIds[$0] == true } ?? false }
        let drafts = folder("drafts"), sent = folder("sent"), inbox = folder("inbox")
        // Spam and Trash stay out of other mailboxes' rows.
        let hidden = role == "trash" || role == "junk" ? [] : [folder("trash"), folder("junk")]
        let all = (members?.isEmpty == false ? members ?? [] : [email]).sorted { ($0.receivedAt ?? .distantPast) < ($1.receivedAt ?? .distantPast) }
        let thread = all.filter { m in m.mailboxIds[box] == true || !hidden.contains { isIn(m, $0) } }
        let visible = thread.filter { role == "drafts" || !isIn($0, drafts) }
        let shown = messages(in: box)

        // The web names recipients in Sent, Drafts and Scheduled.
        let toRecipients = context.view.map { $0 == .scheduled || $0 == .waiting } ?? (role == "sent" || role == "drafts")
        var people: [Participant] = []
        if toRecipients {
            people = (email.to ?? []).map { Participant(name: $0.displayName, email: $0.email, isMe: context.me.contains($0.email.lowercased())) }
        } else {
            for m in visible {
                let from = m.from?.first
                let address = from?.email.lowercased() ?? ""
                let me = isIn(m, sent) || isIn(m, drafts) || m.isDraft || context.me.contains(address)
                // Someone with no address can't be told from anyone else.
                if !me && address.isEmpty { continue }
                // Each person once, where they last wrote; you're one person whichever of your addresses you used.
                var p = Participant(name: me ? "me" : from?.displayName ?? address, email: from?.email ?? "", isMe: me)
                if let i = people.firstIndex(where: { me ? $0.isMe : !$0.isMe && $0.email.lowercased() == address }) { p = people.remove(at: i) }
                if m.isUnread && m.mailboxIds[box] == true { p.unread = true }
                people.append(p)
            }
        }
        let labels = Set(thread.flatMap { m in m.mailboxIds.filter { $0.value && context.roles[$0.key] == nil }.keys }).subtracting([box])
        return RowSummary(
            people: people,
            toRecipients: toRecipients,
            count: members == nil ? count : max(visible.count, 1),
            unread: shown.contains(where: \.isUnread),
            starred: shown.contains(where: \.isFlagged),
            important: shown.contains(where: \.isImportant),
            hasDraft: thread.contains { isIn($0, drafts) },
            inboxChip: thread.contains { isIn($0, inbox) } && (context.view.map { $0 != .scheduled } ?? !["inbox", "sent", "drafts", "junk", "trash"].contains(role ?? "")),
            labels: labels
        )
    }

    /// Set or clear a keyword on some of its messages (the row's own too, when it's one of them), to show a change
    /// before the server has made it.
    public mutating func setKeyword(_ keyword: String, _ on: Bool, for ids: Set<String>) {
        if ids.contains(email.id) { email.keywords[keyword] = on ? true : nil }
        guard var list = members else { return }
        for i in list.indices where ids.contains(list[i].id) { list[i].keywords[keyword] = on ? true : nil }
        members = list
    }

    /// Set or clear a keyword the way the list's actions change it: on every message in a mailbox, or with
    /// `newestOnly`, the newest there (marking unread, adding a star).
    public mutating func setKeyword(_ keyword: String, _ on: Bool, in mailbox: String?, newestOnly: Bool = false) {
        let targets = messages(in: mailbox)
        setKeyword(keyword, on, for: Set((newestOnly ? targets.suffix(1) : targets[...]).map(\.id)))
    }

    /// A message that changed on the server, in the messages known: where it is now and its keywords.
    public mutating func update(member changed: Email) {
        guard var list = members else { return }
        if let i = list.firstIndex(where: { $0.id == changed.id }) {
            list[i].mailboxIds = changed.mailboxIds
            list[i].keywords = changed.keywords
        } else if changed.threadId == id {
            list.append(changed)
        }
        members = list
    }
}

// MARK: Dates

/// Dates in the list, as the web writes them.
public enum ListDate {
    /// The time for today's mail, "Oct 26" for this year's, "10/26/25" before that.
    public static func short(_ date: Date?, now: Date = .now, locale: Locale = .current, calendar: Calendar = .current) -> String {
        guard let date else { return "" }
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        if calendar.isDate(date, inSameDayAs: now) { return date.formatted(style.hour().minute()) }
        if calendar.component(.year, from: date) == calendar.component(.year, from: now) { return date.formatted(style.month(.abbreviated).day()) }
        return date.formatted(style.year(.twoDigits).month(.defaultDigits).day())
    }

    /// The day and time in full, for what's more than a month off.
    public static func long(_ date: Date, locale: Locale = .current, calendar: Calendar = .current) -> String {
        date.formatted(Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).weekday(.abbreviated).year().month(.abbreviated).day().hour().minute())
    }

    /// How far off a time is, in the one unit the web says it in: seconds, minutes, hours, or days up to 30
    /// (rounded as the web rounds). Nil past a month, which is said as the date (`long`).
    public static func offset(of date: Date, from now: Date = .now) -> DateComponents? {
        let seconds = date.timeIntervalSince(now)
        // JavaScript's Math.round: halves go up.
        func round(_ x: Double) -> Int { Int((x + 0.5).rounded(.down)) }
        switch abs(seconds) {
        case ..<60: return DateComponents(second: round(seconds))
        case ..<3600: return DateComponents(minute: round(seconds / 60))
        case ..<86400: return DateComponents(hour: round(seconds / 3600))
        case ..<(30 * 86400): return DateComponents(day: round(seconds / 86400))
        default: return nil
        }
    }
}
