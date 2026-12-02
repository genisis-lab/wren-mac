import Foundation

// Selecting in the message list as on Wren on the web: the Select menu's choices, and changes made to every
// conversation a list finds, not only the ones loaded ("Select all N conversations").

/// The Select menu's choices: which loaded rows to select.
public enum RowChoice: String, CaseIterable, Sendable {
    case all, none, read, unread, starred, unstarred

    /// As the menu says it.
    public var title: String { rawValue.capitalized }

    /// Whether a row with unread mail or a star (or neither) is one to select.
    public func picks(unread: Bool, starred: Bool) -> Bool {
        switch self {
        case .all: true
        case .none: false
        case .read: !unread
        case .unread: unread
        case .starred: starred
        case .unstarred: !starred
        }
    }
}

/// A change made to every conversation a list finds, on the server, in rounds: each finds up to 500 messages the
/// change hasn't reached yet and changes them, which takes them out of what the next round finds (see `filter`).
/// It's the list's filter that says what's changed, never a list of every id.
public enum BulkChange: Sendable, Equatable {
    case read(Bool)
    case star(Bool)
    case important(Bool)
    /// A label (a mailbox without a role) on or off.
    case label(String, Bool)
    /// To the folder with this role.
    case move(String)
    /// Deleted for good.
    case destroy

    /// One round's Email/query filter: what the list's filter (`list`) finds that this change hasn't reached yet.
    /// `roles` are the account's folders by id; `whole` is a view's list, whose actions take whole conversations as
    /// on the web, but never drafts (see WholeConversation). Nil when there's nothing to do (a move to a folder the
    /// account hasn't got). It adds at most five parameters to the list's own (Wren takes 90).
    public func filter(_ list: JSON, roles: [String: String], whole: Bool) -> JSON? {
        func inside(_ role: String) -> JSON? {
            roles.filter { $0.value == role }.keys.sorted().first.map { ["inMailbox": .string($0)] }
        }
        func not(_ condition: JSON) -> JSON { ["operator": "NOT", "conditions": [condition]] }
        var conditions = [list]
        switch self {
        case .read(let on):
            // Marking unread marks only the newest message of a conversation that's all read, as on the web.
            conditions.append(on ? ["notKeyword": "$seen"] : ["allInThreadHaveKeyword": "$seen"])
        case .star(let on):
            // A star goes on the newest message of a conversation without one; taking stars off takes them all off.
            conditions.append(on ? ["noneInThreadHaveKeyword": "$flagged"] : ["hasKeyword": "$flagged"])
        case .important(let on):
            conditions.append(on ? ["notKeyword": "$important"] : ["hasKeyword": "$important"])
        case .label(let label, let on):
            let labelled: JSON = ["inMailbox": .string(label)]
            conditions.append(on ? not(labelled) : labelled)
        case .move(let role):
            guard let target = inside(role) else { return nil }
            conditions.append(not(target))
            // A draft only ever goes to the Trash (Wren refuses other moves).
            if role != "trash", !whole, let drafts = inside("drafts") { conditions.append(not(drafts)) }
            if whole {
                // From a view, as on the web: to Archive, what's in the Inbox; to the Inbox, what's in Archive, Spam
                // or Trash; to Spam, what wasn't sent by you.
                let from: [JSON]
                switch role {
                case "archive": from = [inside("inbox")].compactMap { $0 }
                case "inbox": from = ["archive", "junk", "trash"].compactMap(inside)
                default: from = []
                }
                if ["archive", "inbox"].contains(role) {
                    // Nothing there to move (the account has no such folder): nothing to do.
                    guard !from.isEmpty else { return nil }
                    conditions.append(from.count == 1 ? from[0] : ["operator": "OR", "conditions": .array(from)])
                }
                if role == "junk", let sent = inside("sent") { conditions.append(not(sent)) }
            }
        case .destroy:
            // Only what's in the Trash or Spam, as on the web.
            let bins = ["trash", "junk"].compactMap(inside)
            guard !bins.isEmpty else { return nil }
            conditions.append(bins.count == 1 ? bins[0] : ["operator": "OR", "conditions": .array(bins)])
        }
        if whole, let drafts = inside("drafts") { conditions.append(not(drafts)) }
        return JMAPClient.allOf(conditions) ?? [:]
    }

    /// Whether a round takes only the newest message of each conversation it finds (see `filter`).
    public var newestOnly: Bool { self == .star(true) || self == .read(false) }

    /// The Email/set arguments that make this change to some messages. `roles` as for `filter`.
    public func set(_ ids: [String], roles: [String: String]) -> [String: JSON] {
        let patch: JSON
        switch self {
        case .destroy: return ["destroy": .array(ids.map(JSON.string))]
        case .read(let on): patch = Patch.keyword("$seen", on)
        case .star(let on): patch = Patch.keyword("$flagged", on)
        case .important(let on): patch = Patch.keyword("$important", on)
        case .label(let label, let on): patch = Patch.label(label, on)
        case .move(let role):
            // Out of whichever folder each is in (every message is in one) and into this one, keeping its labels,
            // without asking what those are first.
            var paths: [String: JSON] = [:]
            for (id, folder) in roles { paths["mailboxIds/\(id)"] = folder == role ? true : JSON.null }
            patch = .object(paths)
        }
        return ["update": .object(Dictionary(ids.map { ($0, patch) }, uniquingKeysWith: { a, _ in a }))]
    }
}

extension JMAPClient {
    /// Make a change to every message a list's filter finds that it hasn't reached yet, 500 at a time (see
    /// BulkChange). Returns how many messages it changed.
    @discardableResult
    public func changeAll(_ change: BulkChange, matching list: JSON, roles: [String: String], whole: Bool, account: String) async throws -> Int {
        guard let filter = change.filter(list, roles: roles, whole: whole) else { return 0 }
        return try await each(filter, newestOnly: change.newestOnly, account: account) { change.set($0, roles: roles) }
    }
}
