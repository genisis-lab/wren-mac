import Foundation

// The JMAP side of importing and exporting mail files: standard Email/import with blobs uploaded first, and
// Email/query + Email/get + blob downloads for what to export.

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
    /// Its folder and labels, as JMAP mailbox ids.
    public var mailboxIds: [String]
}

extension JMAPClient {
    /// The most emails the server takes in one Email/import.
    public static let importLimit = 50

    /// `work` for each item, a few at a time, with the answers in the items' order.
    static func fewAtATime<T: Sendable, R: Sendable>(_ items: [T], width: Int = 6, _ work: @escaping @Sendable (T) async -> R) async -> [R] {
        await withTaskGroup(of: (Int, R).self) { group in
            var answers = [R?](repeating: nil, count: items.count)
            var next = 0
            while next < min(width, items.count) {
                let i = next
                group.addTask { (i, await work(items[i])) }
                next += 1
            }
            while let (i, answer) = await group.next() {
                answers[i] = answer
                if next < items.count {
                    let j = next
                    group.addTask { (j, await work(items[j])) }
                    next += 1
                }
            }
            return answers.compactMap { $0 }
        }
    }

    /// Import up to 50 raw messages, each into its own `mailboxIds`: they are uploaded a few at a time, then one
    /// Email/import adds them with their keywords and dates.
    public func importMessages(_ messages: [MboxMessage], account: String) async throws -> ImportBatch {
        var result = ImportBatch()
        let batch = Array(messages.prefix(Self.importLimit))
        let blobs = await Self.fewAtATime(batch) { [self] (message: MboxMessage) async -> Result<String, Error> in
            do {
                return .success(try await self.upload(message.raw, type: "message/rfc822", account: account).blobId)
            } catch {
                return .failure(error)
            }
        }
        var emails: [String: JSON] = [:]
        for (i, (message, blob)) in zip(batch, blobs).enumerated() {
            switch blob {
            case .success(let blobId):
                emails["m\(i)"] = Self.importEntry(message, blobId: blobId)
            case .failure(let error):
                result.failed += 1
                Self.note(error.localizedDescription, in: &result)
            }
        }
        if emails.isEmpty { return result }
        let r = try await call([("Email/import", ["accountId": .string(account), "emails": .object(emails)])])
        result.imported += (r[0]["created"]?.object ?? [:]).count
        for (_, error) in (r[0]["notCreated"]?.object ?? [:]).sorted(by: { $0.key < $1.key }) {
            switch error["type"]?.string {
            case "alreadyExists":
                result.skipped += 1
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

    private static func importEntry(_ message: MboxMessage, blobId: String) -> JSON {
        var email: [String: JSON] = [
            "blobId": .string(blobId),
            "mailboxIds": .object(Dictionary(message.mailboxIds.map { ($0, JSON.bool(true)) }, uniquingKeysWith: { first, _ in first })),
            "keywords": .object(message.keywords.mapValues { JSON.bool($0) }),
        ]
        if let date = message.receivedAt { email["receivedAt"] = .string(utcDate(date)) }
        return .object(email)
    }

    private static func note(_ words: String, in result: inout ImportBatch) {
        if !result.errors.contains(words) { result.errors.append(words) }
    }

    /// A page of emails to export, oldest first, with how many there are in all: a mailbox's, or with `mailbox`
    /// nil every email in the account (as the web's export has it).
    public func exportPage(mailbox: String?, account: String, position: Int, limit: Int = 50) async throws -> (items: [ExportItem], total: Int) {
        let a = JSON.string(account)
        var query: [String: JSON] = [
            "accountId": a, "sort": [["property": "receivedAt", "isAscending": true]],
            "position": .number(Double(position)), "limit": .number(Double(limit)), "calculateTotal": true,
        ]
        if let mailbox { query["filter"] = ["inMailbox": .string(mailbox)] }
        let r = try await call([
            ("Email/query", .object(query)),
            ("Email/get", [
                "accountId": a, "#ids": ["resultOf": "0", "name": "Email/query", "path": "/ids"],
                "properties": ["blobId", "receivedAt", "keywords", "from", "mailboxIds"],
            ]),
        ])
        let order = (r[0]["ids"]?.array ?? []).compactMap(\.string)
        var byId: [String: ExportItem] = [:]
        for e in r[1]["list"]?.array ?? [] {
            guard let id = e["id"]?.string, let blob = e["blobId"]?.string else { continue }
            byId[id] = ExportItem(
                id: id,
                blobId: blob,
                receivedAt: e["receivedAt"]?.string.flatMap(parseUTCDate) ?? Date(),
                keywords: (e["keywords"]?.object ?? [:]).mapValues { _ in true },
                from: e["from"]?.array?.first?["email"]?.string ?? "",
                mailboxIds: (e["mailboxIds"]?.object ?? [:]).keys.sorted()
            )
        }
        return (order.compactMap { byId[$0] }, r[0]["total"]?.int ?? order.count)
    }

    /// An email's raw message, to write into an export.
    public func rawMessage(blobId: String, account: String) async throws -> Data {
        try await download(BodyPart(blobId: blobId, size: 0, name: "message.eml", type: "message/rfc822"), account: account)
    }

    /// Several raw messages, a few downloads at a time (each tried twice), in the order asked for.
    public func rawMessages(_ blobIds: [String], account: String) async throws -> [Data] {
        let answers = await Self.fewAtATime(blobIds) { [self] (blobId: String) async -> Result<Data, Error> in
            do {
                return .success(try await self.rawMessage(blobId: blobId, account: account))
            } catch {
                do {
                    return .success(try await self.rawMessage(blobId: blobId, account: account))
                } catch {
                    return .failure(error)
                }
            }
        }
        return try answers.map { try $0.get() }
    }
}
