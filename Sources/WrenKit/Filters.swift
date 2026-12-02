import Foundation

/// A mail filter in the personal account (Wren's Filter methods, Feature.filters): what it matches and what it does.
public struct MailFilter: Codable, Hashable, Sendable, Identifiable {
    public struct Criteria: Codable, Hashable, Sendable {
        public var from: String?
        public var to: String?
        public var subject: String?
        public var hasWords: String?
        public var doesNotHave: String?
        public var hasAttachment: Bool?

        public init(from: String? = nil, to: String? = nil, subject: String? = nil, hasWords: String? = nil, doesNotHave: String? = nil, hasAttachment: Bool? = nil) {
            self.from = from
            self.to = to
            self.subject = subject
            self.hasWords = hasWords
            self.doesNotHave = doesNotHave
            self.hasAttachment = hasAttachment
        }
    }

    public struct Actions: Codable, Hashable, Sendable {
        public var skipInbox: Bool?
        public var markRead: Bool?
        public var star: Bool?
        public var important: Bool?
        /// The JMAP id of the label (mailbox) to apply.
        public var labelId: String?
        public var forwardTo: String?
        public var trash: Bool?
        public var neverSpam: Bool?
        public var alwaysSpam: Bool?

        public init(skipInbox: Bool? = nil, markRead: Bool? = nil, star: Bool? = nil, important: Bool? = nil, labelId: String? = nil, forwardTo: String? = nil, trash: Bool? = nil, neverSpam: Bool? = nil, alwaysSpam: Bool? = nil) {
            self.skipInbox = skipInbox
            self.markRead = markRead
            self.star = star
            self.important = important
            self.labelId = labelId
            self.forwardTo = forwardTo
            self.trash = trash
            self.neverSpam = neverSpam
            self.alwaysSpam = alwaysSpam
        }
    }

    public var id: String
    public var name: String
    public var enabled: Bool
    public var criteria: Criteria
    public var actions: Actions
    /// False for a filter that forwards mail: the server changes those only on the web.
    public var canEdit: Bool

    public init(id: String = "", name: String = "", enabled: Bool = true, criteria: Criteria = Criteria(), actions: Actions = Actions(), canEdit: Bool = true) {
        self.id = id
        self.name = name
        self.enabled = enabled
        self.criteria = criteria
        self.actions = actions
        self.canEdit = canEdit
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        criteria = try c.decodeIfPresent(Criteria.self, forKey: .criteria) ?? Criteria()
        actions = try c.decodeIfPresent(Actions.self, forKey: .actions) ?? Actions()
        canEdit = try c.decodeIfPresent(Bool.self, forKey: .canEdit) ?? true
    }

    private enum Keys: String, CodingKey { case id, name, enabled, criteria, actions, canEdit }

    /// What a new filter sends: only the criteria with text and the actions turned on.
    var createFields: [String: JSON] {
        var criteria: [String: JSON] = [:]
        for (key, value) in criteriaValues(self.criteria) { criteria[key] = value }
        var actions: [String: JSON] = [:]
        for (key, value) in actionValues(self.actions) { actions[key] = value }
        return ["name": .string(name), "enabled": .bool(enabled), "criteria": .object(criteria), "actions": .object(actions)]
    }

    /// The patch that turns `old` into this filter, with the contract's one-level paths ("actions/star"); null deletes.
    func patch(from old: MailFilter) -> [String: JSON] {
        var out: [String: JSON] = [:]
        if name != old.name { out["name"] = .string(name) }
        if enabled != old.enabled { out["enabled"] = .bool(enabled) }
        let newC = criteriaValues(criteria), oldC = criteriaValues(old.criteria)
        for key in Set(newC.keys).union(oldC.keys) where newC[key] != oldC[key] { out["criteria/\(key)"] = newC[key] ?? .null }
        let newA = actionValues(actions), oldA = actionValues(old.actions)
        for key in Set(newA.keys).union(oldA.keys) where newA[key] != oldA[key] { out["actions/\(key)"] = newA[key] ?? .null }
        return out
    }

    private func criteriaValues(_ c: Criteria) -> [String: JSON] {
        var out: [String: JSON] = [:]
        let texts: [(String, String?)] = [("from", c.from), ("to", c.to), ("subject", c.subject), ("hasWords", c.hasWords), ("doesNotHave", c.doesNotHave)]
        for (key, value) in texts {
            let text = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !text.isEmpty { out[key] = .string(text) }
        }
        if c.hasAttachment == true { out["hasAttachment"] = .bool(true) }
        return out
    }

    private func actionValues(_ a: Actions) -> [String: JSON] {
        var out: [String: JSON] = [:]
        let flags: [(String, Bool?)] = [
            ("skipInbox", a.skipInbox), ("markRead", a.markRead), ("star", a.star), ("important", a.important),
            ("trash", a.trash), ("neverSpam", a.neverSpam), ("alwaysSpam", a.alwaysSpam),
        ]
        for (key, value) in flags where value == true { out[key] = .bool(true) }
        if let label = a.labelId, !label.isEmpty { out["labelId"] = .string(label) }
        if let to = a.forwardTo, !to.isEmpty { out["forwardTo"] = .string(to) }
        return out
    }
}

/// An address or domain whose mail goes straight to Spam (Feature.blocked).
public struct BlockedSender: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var pattern: String
    public var createdAt: Date?

    public init(id: String, pattern: String, createdAt: Date? = nil) {
        self.id = id
        self.pattern = pattern
        self.createdAt = createdAt
    }
}

extension JMAPClient {
    /// The account's filters, in the server's order.
    public func filters(account: String) async throws -> [MailFilter] {
        let r = try await call([("Filter/get", ["accountId": .string(account), "ids": nil])])
        return try (r[0]["list"] ?? []).decode([MailFilter].self)
    }

    /// A new filter; returns its id. The server refuses one that forwards mail, in its own words.
    public func createFilter(_ filter: MailFilter, account: String) async throws -> String {
        let r = try await call([("Filter/set", ["accountId": .string(account), "create": ["filter": .object(filter.createFields)]])])
        try checkSet(r[0])
        guard let id = r[0]["created"]?["filter"]?["id"]?.string else { throw JMAPError.badResponse }
        return id
    }

    /// Save a filter's changes (`old` is how it was, so only what changed is sent).
    public func updateFilter(_ filter: MailFilter, was old: MailFilter, account: String) async throws {
        let patch = filter.patch(from: old)
        if patch.isEmpty { return }
        let r = try await call([("Filter/set", ["accountId": .string(account), "update": [filter.id: .object(patch)]])])
        try checkSet(r[0])
    }

    public func deleteFilter(_ id: String, account: String) async throws {
        let r = try await call([("Filter/set", ["accountId": .string(account), "destroy": [.string(id)]])])
        try checkSet(r[0])
    }

    /// The blocked addresses, newest first.
    public func blockedSenders(account: String) async throws -> [BlockedSender] {
        let r = try await call([("BlockedSender/get", ["accountId": .string(account), "ids": nil])])
        let list = try (r[0]["list"] ?? []).decode([BlockedSender].self)
        return list.sorted { ($0.createdAt ?? .distantPast) > ($1.createdAt ?? .distantPast) }
    }

    /// Block an address or a domain ("@example.com"); returns the row (an existing one when it was blocked already).
    public func blockSender(_ pattern: String, account: String) async throws -> BlockedSender {
        let r = try await call([("BlockedSender/set", ["accountId": .string(account), "create": ["b": ["pattern": .string(pattern)]]])])
        try checkSet(r[0])
        guard let made = r[0]["created"]?["b"], let id = made["id"]?.string else { throw JMAPError.badResponse }
        return BlockedSender(id: id, pattern: made["pattern"]?.string ?? pattern)
    }

    public func unblockSender(_ id: String, account: String) async throws {
        let r = try await call([("BlockedSender/set", ["accountId": .string(account), "destroy": [.string(id)]])])
        try checkSet(r[0])
    }
}
