import Foundation

/// Internal notes are requested separately, never added to the cached message or its MIME.
public struct TeamThread: Decodable, Sendable {
    public struct Member: Decodable, Identifiable, Sendable {
        public var id: Int
        public var name: String
        public var email: String
    }

    public struct Note: Decodable, Identifiable, Sendable {
        public var id: Int
        public var author: String
        public var text: String
        public var createdAt: Double
        public var date: Date { Date(timeIntervalSince1970: createdAt / 1_000) }
    }

    public var me: Int
    public var members: [Member]
    public var assignedTo: Int?
    public var resolved: Bool
    public var notes: [Note]
    public var olderNotes: Bool
}

public enum TeamChange: Sendable {
    case assign(Int?)
    case resolve(Bool)
    case note(String)

    var json: JSON {
        switch self {
        case .assign(let id): ["type": "assign", "memberId": id.map { JSON.number(Double($0)) } ?? .null]
        case .resolve(let resolved): ["type": "resolve", "resolved": .bool(resolved)]
        case .note(let text): ["type": "note", "text": .string(text)]
        }
    }
}

extension JMAPClient {
    public func team(thread: String, account: String, change: TeamChange? = nil) async throws -> TeamThread {
        var args: [String: JSON] = ["threadId": .string(thread), "accountId": .string(account)]
        if let change { args["change"] = change.json }
        let result = try await call([(change == nil ? "Team/get" : "Team/update", .object(args))])
        return try result[0].decode(TeamThread.self)
    }
}
