import Foundation

// The web's sidebar views that aren't mailboxes (Starred, Important, All Mail and Scheduled), and which messages
// an action on a whole conversation changes, worked out the way Wren on the web works them out.

/// A view the sidebar shows among an account's folders: mail found by a search, or for Scheduled, the messages
/// waiting to be sent. It isn't a mailbox, so nothing can be moved or dropped into it.
public enum MailView: String, CaseIterable, Sendable {
    case starred, important, all, scheduled, waiting

    /// Its id where a mailbox's would be. It can't be a JMAP id, which has only letters, digits, "-" and "_".
    public var id: String { "view:\(rawValue)" }

    public init?(id: String) {
        guard id.hasPrefix("view:") else { return nil }
        self.init(rawValue: String(id.dropFirst(5)))
    }

    public var name: String {
        switch self {
        case .starred: "Starred"
        case .important: "Important"
        case .all: "All Mail"
        case .waiting: "Waiting for Replies"
        case .scheduled: "Scheduled"
        }
    }

    /// The role its mailbox has (IANA's names for such mailboxes, which Wren's folders don't use), so code that asks
    /// what's shown tells a view from a folder, and never takes it for a label, which has no role.
    public var role: String {
        switch self {
        case .starred: "flagged"
        case .important: "important"
        case .all: "all"
        case .waiting: "waiting"
        case .scheduled: "scheduled"
        }
    }

    /// The view as a mailbox, for the sidebar and the list's title. Only Scheduled has a number: its conversations.
    public func mailbox(scheduledThreads: Int = 0) -> Mailbox {
        Mailbox(
            id: id, name: name, role: role, sortOrder: 0, totalEmails: 0, unreadEmails: 0,
            totalThreads: self == .scheduled ? scheduledThreads : 0, unreadThreads: 0
        )
    }

    /// What the list searches for, as the web picks it: mail with this keyword (any, when nil) outside the folders
    /// with these roles. Starred is starred mail outside Spam and Trash; Important is important mail outside Spam,
    /// Trash and Drafts; All Mail is everything outside those three. Nil for Scheduled, which isn't a search.
    public var search: (keyword: String?, outside: [String])? {
        switch self {
        case .starred: ("$flagged", ["junk", "trash"])
        case .important: ("$important", ["junk", "trash", "drafts"])
        case .all: (nil, ["junk", "trash", "drafts"])
        case .waiting: (nil, [])
        case .scheduled: nil
        }
    }

    /// The mailbox ids `search` leaves out, from an account's folders by id with their roles.
    public func excluded(roles: [String: String]) -> [String] {
        let outside = search?.outside ?? []
        return roles.filter { outside.contains($0.value) }.keys.sorted()
    }

    /// Ask the server to put pins first or sort reminders by due date before it limits the page.
    public static func prioritized(_ order: JSON, pins: Bool, waiting: Bool) -> JSON {
        let comparators = order.array ?? []
        if waiting { return .array([["property": "followUpAt", "isAscending": true]] + comparators) }
        if pins { return .array([["property": "pinned", "isAscending": false]] + comparators) }
        return order
    }

    /// Where folders and views go in the sidebar, as on the web: Inbox, Starred, Snoozed, Important, Sent, Scheduled,
    /// Drafts, All Mail, then Archive (which the web doesn't have), Spam and Trash. Other folders come after.
    static let sidebarOrder = ["inbox", "flagged", "snoozed", "important", "sent", "waiting", "scheduled", "drafts", "all", "archive", "junk", "trash"]

    /// An account's folders with the views among them, in the sidebar's order (labels, which have no role, aren't in
    /// it). The views show once the folders are known; Scheduled only where the account can send.
    public static func sidebar(_ boxes: [Mailbox], scheduledThreads: Int = 0, canSend: Bool = true, showsWaiting: Bool = false) -> [Mailbox] {
        guard boxes.contains(where: { $0.role != nil }) else { return [] }
        let views = allCases.filter { ($0 != .scheduled || canSend) && ($0 != .waiting || showsWaiting) }.map { $0.mailbox(scheduledThreads: scheduledThreads) }
        let rank = { (box: Mailbox) in sidebarOrder.firstIndex(of: box.role ?? "") ?? sidebarOrder.count }
        let entries = Array((boxes.filter { $0.role != nil } + views).enumerated())
        return entries.sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }
}

/// Which messages of a conversation an action changes when it's taken on the whole conversation, as the web does
/// from its views: never a draft, which is only ever sent or deleted.
public enum WholeConversation {
    /// Every message but drafts: what reading, stars, Important and labels change.
    public static func messages(_ all: [Email], roles: [String: String]) -> [Email] {
        all.filter { !$0.isDraft && folder(of: $0, roles) != "drafts" }
    }

    /// The messages a move to the folder with this role takes: to Archive, the ones in the Inbox; to the Inbox, the
    /// ones you were sent that are in Archive, Spam or Trash; to Spam, the ones you were sent that aren't there yet;
    /// to Trash, every one not there yet. `me` is your addresses, in lower case.
    public static func moving(_ all: [Email], to role: String, roles: [String: String], me: Set<String>) -> [Email] {
        let some = messages(all, roles: roles)
        // Mail you sent is in Sent, or from one of your addresses.
        func received(_ m: Email) -> Bool { folder(of: m, roles) != "sent" && !me.contains(m.from?.first?.email.lowercased() ?? "") }
        switch role {
        case "archive": return some.filter { folder(of: $0, roles) == "inbox" }
        case "inbox": return some.filter { ["archive", "junk", "trash"].contains(folder(of: $0, roles) ?? "") && received($0) }
        case "junk": return some.filter { folder(of: $0, roles) != "junk" && received($0) }
        case "trash": return some.filter { folder(of: $0, roles) != "trash" }
        default: return []
        }
    }

    /// The messages snoozing takes, as on the web: the ones in the Inbox or Archive, or snoozed already (for a new
    /// time). Wren's server snoozes nothing else: not mail waiting to be sent, nor drafts.
    public static func snoozing(_ all: [Email], roles: [String: String]) -> [Email] {
        messages(all, roles: roles).filter { ["inbox", "archive", "snoozed"].contains(folder(of: $0, roles) ?? "") }
    }

    /// The role of a message's folder (each message is in one; labels have no role).
    static func folder(of m: Email, _ roles: [String: String]) -> String? {
        m.mailboxIds.filter(\.value).keys.sorted().lazy.compactMap { roles[$0] }.first
    }
}

extension Conversation {
    /// Whether snoozing it would snooze anything (its messages known, or just the row's own when they aren't).
    public func canSnooze(roles: [String: String]) -> Bool {
        !WholeConversation.snoozing(members ?? [email], roles: roles).isEmpty
    }
}

extension Array where Element == Submission {
    /// How many conversations these messages waiting to go out are in: what the sidebar counts in Scheduled.
    public var conversationCount: Int { Set(map { $0.threadId ?? $0.emailId }).count }
}

/// What the list says when there's nothing in it, in the web's words.
public struct EmptyList: Hashable, Sendable {
    public var title: String
    public var message: String?

    public init(_ title: String, _ message: String? = nil) {
        self.title = title
        self.message = message
    }

    /// For a mailbox or view by its role (nil for a label). All Inboxes has its own.
    public static func text(role: String?, allInboxes: Bool = false) -> EmptyList {
        if allInboxes { return EmptyList("Every inbox is empty") }
        switch role {
        case nil: return EmptyList("There are no conversations with this label.")
        case "inbox": return EmptyList("You’re all caught up", "New mail will show up here.")
        case "flagged": return EmptyList("No starred messages", "Stars let you give messages a special status to make them easier to find.")
        case "snoozed": return EmptyList("Nothing snoozed", "Snooze a conversation to have it return to your inbox later.")
        case "important": return EmptyList("No important messages")
        case "sent": return EmptyList("No sent messages", "Messages you send will appear here.")
        // The web says "Schedule send" from its Send button; here it's Send Later, by Send.
        case "waiting": return EmptyList("No pending reminders", "Choose Remind Me If No Reply when you write a message.")
        case "scheduled": return EmptyList("Nothing scheduled", "Use “Send Later” when you write a message.")
        case "drafts": return EmptyList("You don’t have any saved drafts", "Saving a draft allows you to keep a message you aren’t ready to send yet.")
        case "all": return EmptyList("No conversations yet")
        case "junk": return EmptyList("Hooray, no spam here!")
        case "trash": return EmptyList("No conversations in Trash")
        case "archive": return EmptyList("No conversations in Archive")
        default: return EmptyList("No Messages")
        }
    }
}
