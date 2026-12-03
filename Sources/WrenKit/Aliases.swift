import Foundation

/// An address that reaches the account: its mailbox address, an alias, or a sign-up (throwaway) address
/// (Wren's Alias methods, Feature.aliases).
public struct MailAlias: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var address: String
    public var name: String
    /// "mailbox" for the account's own address, else "alias".
    public var kind: String
    /// Whether you made it, so you can delete it.
    public var own: Bool
    public var enabled: Bool
    public var throwaway: Bool
    public var description: String
    public var received: Int
    public var lastReceived: Date?

    public var isAlias: Bool { kind == "alias" }

    public init(id: String, address: String, name: String = "", kind: String = "alias", own: Bool = true, enabled: Bool = true, throwaway: Bool = false, description: String = "", received: Int = 0, lastReceived: Date? = nil) {
        self.id = id
        self.address = address
        self.name = name
        self.kind = kind
        self.own = own
        self.enabled = enabled
        self.throwaway = throwaway
        self.description = description
        self.received = received
        self.lastReceived = lastReceived
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        id = try c.decode(String.self, forKey: .id)
        address = try c.decode(String.self, forKey: .address)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "alias"
        own = try c.decodeIfPresent(Bool.self, forKey: .own) ?? false
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        throwaway = try c.decodeIfPresent(Bool.self, forKey: .throwaway) ?? false
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        received = try c.decodeIfPresent(Int.self, forKey: .received) ?? 0
        lastReceived = (try? c.decodeIfPresent(Date.self, forKey: .lastReceived)) ?? nil
    }

    private enum Keys: String, CodingKey { case id, address, name, kind, own, enabled, throwaway, description, received, lastReceived }
}

/// What the server lets this person do with aliases (the Alias/get answer's `policy`).
public struct AliasPolicy: Codable, Hashable, Sendable {
    public struct Throwaway: Codable, Hashable, Sendable {
        public var enabled: Bool
        public var limit: Int
        public var used: Int
        public init(enabled: Bool = false, limit: Int = 0, used: Int = 0) {
            self.enabled = enabled
            self.limit = limit
            self.used = used
        }
    }

    public var enabled: Bool
    public var limit: Int
    public var used: Int
    public var domain: String
    public var throwaway: Throwaway

    public init(enabled: Bool = false, limit: Int = 0, used: Int = 0, domain: String = "", throwaway: Throwaway = Throwaway()) {
        self.enabled = enabled
        self.limit = limit
        self.used = used
        self.domain = domain
        self.throwaway = throwaway
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        limit = try c.decodeIfPresent(Int.self, forKey: .limit) ?? 0
        used = try c.decodeIfPresent(Int.self, forKey: .used) ?? 0
        domain = try c.decodeIfPresent(String.self, forKey: .domain) ?? ""
        throwaway = try c.decodeIfPresent(Throwaway.self, forKey: .throwaway) ?? Throwaway()
    }

    private enum Keys: String, CodingKey { case enabled, limit, used, domain, throwaway }
}

/// The addresses, the domains an alias can be made on, and the limits.
public struct AliasList: Sendable {
    public var aliases: [MailAlias]
    public var domains: [String]
    public var policy: AliasPolicy
}

extension JMAPClient {
    public func aliases(account: String) async throws -> AliasList {
        let r = try await call([("Alias/get", ["accountId": .string(account), "ids": nil])])
        let list = try (r[0]["list"] ?? []).decode([MailAlias].self)
        let domains = (r[0]["domains"]?.array ?? []).compactMap(\.string)
        let policy = try (r[0]["policy"] ?? [:]).decode(AliasPolicy.self)
        return AliasList(aliases: list, domains: domains, policy: policy)
    }

    /// A new alias, `localPart@domain` (`domain` only when it isn't the server's main one); returns it.
    public func createAlias(localPart: String, domain: String? = nil, name: String, account: String) async throws -> MailAlias {
        var fields: [String: JSON] = ["localPart": .string(localPart), "name": .string(name)]
        if let domain, !domain.isEmpty { fields["domain"] = .string(domain) }
        return try await createAddress(.object(fields), account: account)
    }

    /// A new sign-up address for one site.
    public func createSignUpAddress(label: String, description: String, account: String) async throws -> MailAlias {
        let fields: JSON = ["throwaway": true, "label": .string(label), "description": .string(description)]
        return try await createAddress(fields, account: account)
    }

    private func createAddress(_ fields: JSON, account: String) async throws -> MailAlias {
        let r = try await call([("Alias/set", ["accountId": .string(account), "create": ["a": fields]])])
        try checkSet(r[0])
        guard let made = r[0]["created"]?["a"] else { throw JMAPError.badResponse }
        return try made.decode(MailAlias.self)
    }

    /// Turn an alias on or off (off: mail sent to it bounces).
    public func setAlias(_ id: String, enabled: Bool, account: String) async throws {
        let r = try await call([("Alias/set", ["accountId": .string(account), "update": [id: ["enabled": .bool(enabled)]]])])
        try checkSet(r[0])
    }

    public func deleteAlias(_ id: String, account: String) async throws {
        let r = try await call([("Alias/set", ["accountId": .string(account), "destroy": [.string(id)]])])
        try checkSet(r[0])
    }
}

/// A search kept in the sidebar (Wren's SavedSearch methods, Feature.savedSearches).
public struct SavedSearch: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var query: String
    public var position: Int

    public init(id: String, name: String, query: String, position: Int = 0) {
        self.id = id
        self.name = name
        self.query = query
        self.position = position
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        query = try c.decode(String.self, forKey: .query)
        position = try c.decodeIfPresent(Int.self, forKey: .position) ?? 0
    }

    private enum Keys: String, CodingKey { case id, name, query, position }
}

extension JMAPClient {
    /// The saved searches in the order the sidebar shows them.
    public func savedSearches(account: String) async throws -> [SavedSearch] {
        let r = try await call([("SavedSearch/get", ["accountId": .string(account), "ids": nil])])
        let list = try (r[0]["list"] ?? []).decode([SavedSearch].self)
        return list.sorted { $0.position < $1.position }
    }

    /// Keep a search; returns it. The server refuses the same query twice and more than 50, in its own words.
    public func createSavedSearch(name: String, query: String, account: String) async throws -> SavedSearch {
        let r = try await call([("SavedSearch/set", ["accountId": .string(account), "create": ["s": ["name": .string(name), "query": .string(query)]]])])
        try checkSet(r[0])
        guard let made = r[0]["created"]?["s"], let id = made["id"]?.string else { throw JMAPError.badResponse }
        return SavedSearch(id: id, name: name, query: query)
    }

    public func renameSavedSearch(_ id: String, to name: String, account: String) async throws {
        let r = try await call([("SavedSearch/set", ["accountId": .string(account), "update": [id: ["name": .string(name)]]])])
        try checkSet(r[0])
    }

    public func deleteSavedSearch(_ id: String, account: String) async throws {
        let r = try await call([("SavedSearch/set", ["accountId": .string(account), "destroy": [.string(id)]])])
        try checkSet(r[0])
    }
}
