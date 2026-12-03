import Foundation

/// How sending a message you wrote went, as the web app's thread view says it: not delivered (with the server's
/// reply), waiting for its time (scheduled), or on its way. Nothing is shown for mail that went out fine.
public enum SendStatus: Hashable, Sendable {
    /// Delivery failed; the server's reply, such as "550 5.0.0 Mailbox full".
    case failed(reply: String)
    /// Going out now, or held for a few seconds so it can be undone.
    case sending
    /// Held until its time; the submission is what Cancel stops.
    case scheduled(Submission)

    /// A message held longer than this is "scheduled"; a shorter hold is just the Undo Send delay.
    public static let scheduledAfter: TimeInterval = 30

    /// The status of each email from the server's submissions, which come newest first: the newest one of an email
    /// counts, and cancelled ones are skipped (a cancelled send went back to Drafts).
    public static func statuses(from submissions: [JSON], now: Date = Date()) -> [String: SendStatus] {
        var result: [String: SendStatus] = [:]
        var seen: Set<String> = []
        for s in submissions {
            guard let id = s["id"]?.string, let emailId = s["emailId"]?.string, s["undoStatus"]?.string != "canceled", seen.insert(emailId).inserted else { continue }
            let undo = s["undoStatus"]?.string ?? "final"
            let sendAt = s["sendAt"]?.string.flatMap(parseUTCDate)
            let deliveries = (s["deliveryStatus"]?.object ?? [:]).values
            if let failed = deliveries.first(where: { $0["delivered"]?.string == "no" }) {
                result[emailId] = .failed(reply: failed["smtpReply"]?.string ?? "Delivery failed")
            } else if undo == "pending", let sendAt, sendAt > now.addingTimeInterval(scheduledAfter) {
                result[emailId] = .scheduled(Submission(id: id, emailId: emailId, sendAt: sendAt, undoStatus: undo))
            } else if undo == "pending" || deliveries.contains(where: { $0["delivered"]?.string == "queued" }) {
                result[emailId] = .sending
            }
        }
        return result
    }
}

extension JMAPClient {
    /// How sending went for these messages (only those with something to say are in the answer).
    public func sendStatuses(account: String, emailIds: [String]) async throws -> [String: SendStatus] {
        guard !emailIds.isEmpty else { return [:] }
        let a = JSON.string(account)
        let r = try await call([
            ("EmailSubmission/query", ["accountId": a, "filter": ["emailIds": .array(emailIds.map(JSON.string))]]),
            ("EmailSubmission/get", ["accountId": a, "#ids": ["resultOf": "0", "name": "EmailSubmission/query", "path": "/ids"],
                                     "properties": ["emailId", "sendAt", "undoStatus", "deliveryStatus"]]),
        ])
        return SendStatus.statuses(from: r[1]["list"]?.array ?? [])
    }
}
