import Foundation

/// A canned response: a name and the HTML it inserts. Needs Feature.savedReplies.
public struct SavedReply: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var html: String
    public var updated: Date?

    public init(id: String, name: String, html: String, updated: Date? = nil) {
        self.id = id
        self.name = name
        self.html = html
        self.updated = updated
    }
}

extension JMAPClient {
    /// The account's saved replies, by name as the web lists them.
    public func savedReplies(account: String) async throws -> [SavedReply] {
        let r = try await call([("SavedReply/get", ["accountId": .string(account), "ids": nil])])
        let list = try (r[0]["list"] ?? []).decode([SavedReply].self)
        return list.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// A new saved reply; returns its id.
    public func createSavedReply(name: String, html: String, account: String) async throws -> String {
        let fields: JSON = ["name": .string(name), "html": .string(html)]
        let r = try await call([("SavedReply/set", ["accountId": .string(account), "create": ["reply": fields]])])
        try checkSet(r[0])
        guard let id = r[0]["created"]?["reply"]?["id"]?.string else { throw JMAPError.badResponse }
        return id
    }

    /// Change a saved reply's name, text or both; a nil field stays as it is.
    public func updateSavedReply(_ id: String, name: String? = nil, html: String? = nil, account: String) async throws {
        var fields: [String: JSON] = [:]
        if let name { fields["name"] = .string(name) }
        if let html { fields["html"] = .string(html) }
        let r = try await call([("SavedReply/set", ["accountId": .string(account), "update": [id: .object(fields)]])])
        try checkSet(r[0])
    }

    public func deleteSavedReply(_ id: String, account: String) async throws {
        let r = try await call([("SavedReply/set", ["accountId": .string(account), "destroy": [.string(id)]])])
        try checkSet(r[0])
    }
}
