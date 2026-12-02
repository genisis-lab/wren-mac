import Foundation

// The JMAP side of importing and exporting mail files: standard Email/import with blobs uploaded first, and
// Email/query + Email/get for what to export.

/// What one Email/import call did.
public struct ImportBatch: Sendable, Equatable {
    public var imported = 0
    /// Already in the mailbox (the server's `alreadyExists`), which the web counts as "already here".
    public var skipped = 0
    public var failed = 0
    /// The server's words for what failed, once each.
    public var errors: [String] = []
    /// The server said `overQuota`: the import should stop.
    public var overQuota = false
}

/// An email to export: where its raw message is, and what to keep of it.
public struct ExportItem: Sendable, Equatable {
    public var id: String
    public var blobId: String
    public var receivedAt: Date
    public var keywords: [String: Bool]
    public var from: String
}

extension JMAPClient {
    /// The most emails the server takes in one Email/import.
    public static let importLimit = 50

    /// Import up to 50 raw messages into a mailbox: each is uploaded, then one Email/import adds them with
    /// their keywords and dates.
    public func importMessages(_ messages: [MboxMessage], into mailbox: String, account: String) async throws -> ImportBatch {
        var result = ImportBatch()
        var emails: [String: JSON] = [:]
        for (i, message) in messages.prefix(Self.importLimit).enumerated() {
            do {
                let blob = try await upload(message.raw, type: "message/rfc822", account: account)
                var email: [String: JSON] = [
                    "blobId": .string(blob.blobId),
                    "mailboxIds": [mailbox: true],
                    "keywords": .object(message.keywords.mapValues { JSON.bool($0) }),
                ]
                if let date = message.receivedAt { email["receivedAt"] = .string(Self.utc(date)) }
                emails["m\(i)"] = .object(email)
            } catch {
                result.failed += 1
                Self.note(error.localizedDescription, in: &result)
            }
        }
        if emails.isEmpty { return result }
        let r = try await call([("Email/import", ["accountId": .string(account), "emails": .object(emails)])])
        let created = r[0]["created"]?.object ?? [:]
        result.imported += created.count
        for (_, error) in (r[0]["notCreated"]?.object ?? [:]).sorted(by: { $0.key < $1.key }) {
            switch error["type"]?.string {
            case "alreadyExists": result.skipped += 1
            case "overQuota":
                result.failed += 1
                result.overQuota = true
                Self.note(error["description"]?.string ?? "Your storage is full.", in: &result)
            default:
                result.failed += 1
                Self.note(error["description"]?.string ?? error["type"]?.string ?? "Couldn’t import", in: &result)
            }
        }
        return result
    }

    private static func note(_ words: String, in result: inout ImportBatch) {
        if !result.errors.contains(words) { result.errors.append(words) }
    }

    static func utc(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        return f.string(from: date)
    }

    private static func parseUTC(_ text: String) -> Date? {
        if let date = try? Date(text, strategy: .iso8601) { return date }
        return try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    /// A page of a mailbox's emails, oldest first, with the total in it: for an export.
    public func exportPage(mailbox: String, account: String, position: Int, limit: Int = 50) async throws -> (items: [ExportItem], total: Int) {
        let a = JSON.string(account)
        let r = try await call([
            ("Email/query", [
                "accountId": a, "filter": ["inMailbox": .string(mailbox)], "sort": [["property": "receivedAt", "isAscending": true]],
                "position": .number(Double(position)), "limit": .number(Double(limit)), "calculateTotal": true,
            ]),
            ("Email/get", [
                "accountId": a, "#ids": ["resultOf": "0", "name": "Email/query", "path": "/ids"],
                "properties": ["blobId", "receivedAt", "keywords", "from"],
            ]),
        ])
        let order = (r[0]["ids"]?.array ?? []).compactMap(\.string)
        var byId: [String: ExportItem] = [:]
        for e in r[1]["list"]?.array ?? [] {
            guard let id = e["id"]?.string, let blob = e["blobId"]?.string else { continue }
            let date = e["receivedAt"]?.string.flatMap(Self.parseUTC) ?? Date()
            var keywords: [String: Bool] = [:]
            for (k, v) in e["keywords"]?.object ?? [:] { keywords[k] = true; _ = v }
            let from = e["from"]?.array?.first?["email"]?.string ?? ""
            byId[id] = ExportItem(id: id, blobId: blob, receivedAt: date, keywords: keywords, from: from)
        }
        return (order.compactMap { byId[$0] }, r[0]["total"]?.int ?? order.count)
    }

    /// An email's raw message, to write into an export.
    public func rawMessage(blobId: String, account: String) async throws -> Data {
        try await download(BodyPart(blobId: blobId, size: 0, name: "message.eml", type: "message/rfc822"), account: account)
    }
}
