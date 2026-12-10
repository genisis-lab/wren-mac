import Foundation
import WrenKit

/// A change to some conversations made while the server couldn't be reached: kept on this Mac (so it survives
/// quitting) and sent when the connection is back. What it does is worked out again then, from the server's mail.
struct QueuedChange: Codable, Equatable, Identifiable {
    /// `flag` is a star ($flagged), `important` is $important.
    enum Kind: String, Codable { case move, read, flag, label, snooze, important }

    var id = UUID()
    var kind: Kind
    /// Where the conversations were when the change was made.
    var place: MailboxRef
    var threadIds: [String]
    /// The folder to move to (a role: inbox, archive, junk, trash).
    var role: String?
    /// Read, starred, important or labelled (or not).
    var on: Bool?
    var label: String?
    var until: Date?
    /// Made in a view (Starred, Important, All Mail): it changes each whole conversation, as the web does (see
    /// WholeConversation), not just the messages in `place`. Optional, so changes saved before it still load.
    var whole: Bool?
    var made = Date.now

    init(_ kind: Kind, in place: MailboxRef, ids: Set<String>, role: String? = nil, on: Bool? = nil, label: String? = nil, until: Date? = nil, whole: Bool = false) {
        self.kind = kind
        self.place = place
        threadIds = ids.sorted()
        self.role = role
        self.on = on
        self.label = label
        self.until = until
        self.whole = whole ? true : nil
    }

    /// Kept with the messages waiting to send (Application Support/Wren/Waiting.sqlite); kept in Waiting.json before.
    private static let kept = KeptList<QueuedChange>(
        "changes", in: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Wren"),
        legacyFile: "Waiting.json"
    )

    static func load() -> [QueuedChange] {
        kept.load()
    }

    static func save(_ list: [QueuedChange]) {
        kept.save(list)
    }
}
