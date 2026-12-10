import Foundation
import WrenKit

/// What the message list looks like and how it's ordered: the @AppStorage keys and their defaults, shared by the
/// list, the View menu (ListViewCommands) and Settings → Viewing.
enum ListPrefs {
    /// A picture before each row (View → Show Sender Pictures).
    static let showPicturesKey = "listShowPictures"
    static let showPicturesDefault = true
    /// How many lines of each message's text a row shows, 0 to 5.
    static let previewLinesKey = "listPreviewLines"
    static let previewLinesDefault = 2
    static let previewLinesRange = 0...5
    /// Tighter rows.
    static let compactKey = "listCompactRows"
    static let compactDefault = false
    /// Unread senders and subjects in bold.
    static let unreadBoldKey = "listUnreadBold"
    static let unreadBoldDefault = true
    /// The property the list is sorted by (a ListSort raw value), and whether the newest or biggest comes first.
    static let sortKey = "listSort"
    static let sortDefault = ListSort.date.rawValue
    static let newestFirstKey = "listNewestFirst"
    static let newestFirstDefault = true

    /// The sort as saved.
    static var sort: ListSort {
        ListSort(rawValue: UserDefaults.standard.string(forKey: sortKey) ?? "") ?? .date
    }

    static var newestFirst: Bool {
        UserDefaults.standard.object(forKey: newestFirstKey) as? Bool ?? newestFirstDefault
    }
}

/// What the list is sorted by: the properties the Wren server's Email/query takes (receivedAt, from, subject, size).
enum ListSort: String, CaseIterable, Identifiable {
    case date, from, subject, size

    var id: String { rawValue }

    var title: String {
        switch self {
        case .date: "Date"
        case .from: "From"
        case .subject: "Subject"
        case .size: "Size"
        }
    }

    var property: String {
        switch self {
        case .date: "receivedAt"
        case .from: "from"
        case .subject: "subject"
        case .size: "size"
        }
    }

    /// Whether the usual order (the saved "newest first") is A to Z: names and subjects read from A; dates and
    /// sizes start from the newest and biggest.
    var usualIsAscending: Bool { self == .from || self == .subject }

    /// The menu's words for the usual order and the other one.
    var orderTitles: (usual: String, other: String) {
        switch self {
        case .date: ("Newest First", "Oldest First")
        case .from, .subject: ("A to Z", "Z to A")
        case .size: ("Largest First", "Smallest First")
        }
    }

    /// The Email/query sort, in the usual order or the other one; the newest of equal ones come first either way.
    func comparators(newestFirst: Bool) -> JSON {
        let ascending = usualIsAscending ? newestFirst : !newestFirst
        var list: [JSON] = [["property": .string(property), "isAscending": .bool(ascending)]]
        if self != .date { list.append(["property": "receivedAt", "isAscending": false]) }
        return .array(list)
    }
}

/// One condition the list can be narrowed to, as Mail's filter button does: at most one at a time.
enum ListFilter: String, CaseIterable, Identifiable {
    case none, unread, starred, sentToMe, attachments

    var id: String { rawValue }

    /// The menu's words (None is "Clear Filter").
    var title: String {
        switch self {
        case .none: "Clear Filter"
        case .unread: "Unread"
        case .starred: "Starred"
        case .sentToMe: "Sent to Me"
        case .attachments: "Has Attachments"
        }
    }

    /// The words under the list's title: "3 unread conversations", "1 conversation sent to you".
    func subtitle(total: Int) -> String {
        let one = total == 1
        let n = one ? "1" : total.formatted()
        let c = one ? "conversation" : "conversations"
        switch self {
        case .none: return "\(n) \(c)"
        case .unread: return "\(n) unread \(c)"
        case .starred: return "\(n) starred \(c)"
        case .sentToMe: return "\(n) \(c) sent to you"
        case .attachments: return "\(n) \(c) with attachments"
        }
    }

    /// What the empty list says.
    var emptyTitle: String {
        switch self {
        case .none: "No Messages"
        case .unread: "No Unread Messages"
        case .starred: "No Starred Messages"
        case .sentToMe: "No Messages Sent to You"
        case .attachments: "No Messages with Attachments"
        }
    }

    /// The Email/query conditions beyond the unread one, which the list's own filter has. `addresses` are the
    /// account's own, for Sent to Me.
    func conditions(addresses: [String]) -> [JSON] {
        switch self {
        case .none, .unread:
            return []
        case .starred:
            return [["hasKeyword": "$flagged"]]
        case .attachments:
            return [["hasAttachment": true]]
        case .sentToMe:
            let own: [JSON] = addresses.filter { !$0.isEmpty }.map { JSON.object(["to": .string($0)]) }
            if own.isEmpty { return [] }
            if own.count == 1 { return own }
            return [["operator": "OR", "conditions": .array(own)]]
        }
    }
}
