import Foundation

// The one-key shortcuts of Wren on the web (its keyboard shortcuts sheet and hotkeys), and the Mac's own, as data:
// the shortcuts sheet shows them and the key handler looks keys up in them.

/// One row of the shortcuts sheet.
public struct ShortcutInfo: Hashable, Sendable {
    public enum Group: String, CaseIterable, Sendable {
        case navigation = "Navigation"
        case actions = "Actions"
        case mac = "Mac Shortcuts"
    }

    /// What the keys do, as the web words it.
    public let title: String
    /// The keys, as separate caps: ["g", "then", "i"]. The words "then" and "or" and the "/" between alternatives are not keys.
    public let keys: [String]
    public let group: Group
    /// The macOS 15 and later only (the search field can't be focused from code before).
    public let needsMacOS15: Bool

    public init(_ title: String, _ keys: [String], _ group: Group, needsMacOS15: Bool = false) {
        self.title = title
        self.keys = keys
        self.group = group
        self.needsMacOS15 = needsMacOS15
    }

    /// The caps to draw (without "then", "or" and "/" between alternatives).
    public var caps: [String] { keys.filter { !Shortcuts.joiners.contains($0) } }
}

public enum Shortcuts {
    public static let joiners: Set<String> = ["then", "or", "/", "+"]

    /// How long "g" waits for the letter after it, in seconds (the web's 1200 ms).
    public static let goTimeout = 1.2

    /// Where "g" then a letter goes: a folder's role or a view's id. Contacts (g then c) wait for contacts on the Mac.
    public static let goTargets: [String: String] = [
        "i": "inbox", "s": MailView.starred.id, "t": "sent", "d": "drafts", "a": MailView.all.id, "b": "snoozed", "!": "junk",
    ]

    /// The web's rows (the Mac has no Contacts, and no "u" or Send here: a conversation opens in its own window).
    public static let web: [ShortcutInfo] = [
        ShortcutInfo("Go to Inbox", ["g", "then", "i"], .navigation),
        ShortcutInfo("Go to Starred", ["g", "then", "s"], .navigation),
        ShortcutInfo("Go to Sent", ["g", "then", "t"], .navigation),
        ShortcutInfo("Go to Drafts", ["g", "then", "d"], .navigation),
        ShortcutInfo("Go to All Mail", ["g", "then", "a"], .navigation),
        ShortcutInfo("Go to Snoozed", ["g", "then", "b"], .navigation),
        ShortcutInfo("Go to Spam", ["g", "then", "!"], .navigation),
        ShortcutInfo("Search", ["/"], .navigation, needsMacOS15: true),
        ShortcutInfo("Older / newer conversation", ["j", "/", "k"], .navigation),
        ShortcutInfo("Open conversation", ["o", "or", "Return"], .navigation),
        ShortcutInfo("Compose", ["c"], .actions),
        ShortcutInfo("Reply", ["r"], .actions),
        ShortcutInfo("Reply all", ["a"], .actions),
        ShortcutInfo("Forward", ["f"], .actions),
        ShortcutInfo("Archive", ["e"], .actions),
        ShortcutInfo("Delete", ["#"], .actions),
        ShortcutInfo("Report spam", ["!"], .actions),
        ShortcutInfo("Star / unstar", ["s"], .actions),
        ShortcutInfo("Select conversation", ["x"], .actions),
        ShortcutInfo("Mark as read", ["Shift", "+", "i"], .actions),
        ShortcutInfo("Mark as unread", ["Shift", "+", "u"], .actions),
        ShortcutInfo("Show shortcuts", ["?"], .actions),
    ]

    /// The Mac's own, from its menus and windows.
    public static let mac: [ShortcutInfo] = [
        ShortcutInfo("New message", ["⌘N"], .mac),
        ShortcutInfo("Open in new window", ["⌘O"], .mac),
        ShortcutInfo("Get new mail", ["⇧⌘N"], .mac),
        ShortcutInfo("Show unread only", ["⌘L"], .mac),
        ShortcutInfo("Reply", ["⌘R"], .mac),
        ShortcutInfo("Reply all", ["⇧⌘R"], .mac),
        ShortcutInfo("Forward", ["⇧⌘F"], .mac),
        ShortcutInfo("Archive", ["⌃⌘A"], .mac),
        ShortcutInfo("Move to Trash", ["⌘⌫"], .mac),
        ShortcutInfo("Move to Junk", ["⇧⌘J"], .mac),
        ShortcutInfo("Mark as unread", ["⇧⌘U"], .mac),
        ShortcutInfo("Add or remove star", ["⇧⌘L"], .mac),
        ShortcutInfo("Find in message", ["⌘F"], .mac),
        ShortcutInfo("Find next / previous", ["⌘G", "/", "⇧⌘G"], .mac),
        ShortcutInfo("Send message", ["⇧⌘D"], .mac),
        ShortcutInfo("Attach files", ["⇧⌘A"], .mac),
    ]

    public static var all: [ShortcutInfo] { web + mac }

    public static func rows(in group: ShortcutInfo.Group) -> [ShortcutInfo] { all.filter { $0.group == group } }

    /// Whether a key typed with these modifiers is the web's one-key kind: no ⌘, ⌃ or ⌥ (Shift only makes the letter).
    public static func isOneKey(command: Bool, control: Bool, option: Bool) -> Bool { !command && !control && !option }
}
