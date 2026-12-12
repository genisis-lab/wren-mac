import Foundation

extension Feature {
    public static let outbox = "outbox"
}

/// An outstanding delivery on the server. Its submission ID addresses the same
/// send as Scheduled, even if an earlier send of this message was undone.
public struct OutboxDelivery: Decodable, Sendable, Identifiable {
    public var id: String
    public var emailId: String
    public var threadId: String
    public var subject: String
    public var sender: String
    public var status: String
    public var error: String?
    public var nextAttempt: Date
    public var recurrence: String?
    public var canStop: Bool

    public var submission: Submission {
        var s = Submission(id: id, emailId: emailId, sendAt: nextAttempt, undoStatus: canStop ? "pending" : "final")
        s.threadId = threadId
        s.recurrence = recurrence
        s.subject = subject
        return s
    }
}

public struct OutboxPage: Decodable, Sendable {
    public var list: [OutboxDelivery]
    public var next: String?
}

extension JMAPClient {
    public func personalOutbox(account: String, before: String? = nil) async throws -> OutboxPage {
        var args: [String: JSON] = ["accountId": .string(account)]
        if let before { args["before"] = .string(before) }
        let r = try await call([("Outbox/get", .object(args))])
        return try r[0].decode(OutboxPage.self)
    }
}
