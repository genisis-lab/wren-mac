import Foundation
import WrenEngine

/// What the message list shows of each conversation.
let listProperties: JSON = ["threadId", "mailboxIds", "keywords", "from", "to", "subject", "receivedAt", "preview", "hasAttachment"]
/// What the list needs of the other messages in each conversation: who wrote them, when, where they are, and whether
/// they're read.
let memberProperties: JSON = ["threadId", "mailboxIds", "keywords", "from", "receivedAt"]
/// The most ids a /get call asks for (RFC 8620's maxObjectsInGet; Wren's is 500).
let idsPerGet = 500
/// The most messages one Email/set changes (RFC 8620's maxObjectsInSet; Wren's is 500 too).
let idsPerSet = 500
/// What the reader needs of each message (and the invitation in it, from a server with Wren's extension).
let fullProperties = [
    "threadId", "mailboxIds", "keywords", "from", "to", "cc", "bcc", "replyTo", "subject", "receivedAt", "preview", "hasAttachment",
    "messageId", "inReplyTo", "references", "textBody", "htmlBody", "attachments", "bodyValues", "blobId",
]

extension JMAPClient {
    /// What a Wren server shares with apps in this account beyond JMAP (none from other servers): see `Feature`.
    func features(_ account: String) async throws -> Set<String> {
        let session = try await currentSession()
        guard session.capabilities[Capability.wren] != nil else { return [] }
        return Set(session.accounts[account]?.accountCapabilities[Capability.wren]?["features"]?.array?.compactMap(\.string) ?? [])
    }

    public func mailboxes(account: String) async throws -> [Mailbox] {
        let colors = try await features(account).contains(Feature.labelColors)
        let properties: [String] = ["name", "role", "sortOrder", "totalEmails", "unreadEmails", "totalThreads", "unreadThreads"] + (colors ? ["color"] : [])
        let r = try await call([("Mailbox/get", ["accountId": .string(account), "properties": .array(properties.map(JSON.string))])])
        return try (r[0]["list"] ?? []).decode([Mailbox].self).sorted { ($0.sortOrder, $0.name) < ($1.sortOrder, $1.name) }
    }

    /// A new label (Wren's mailboxes without a role); returns its id.
    public func createLabel(_ name: String, account: String) async throws -> String {
        let r = try await call([("Mailbox/set", ["accountId": .string(account), "create": ["label": ["name": .string(name)]]])])
        try checkSet(r[0])
        guard let id = r[0]["created"]?["label"]?["id"]?.string else { throw JMAPError.badResponse }
        return id
    }

    public func renameLabel(_ id: String, to name: String, account: String) async throws {
        let r = try await call([("Mailbox/set", ["accountId": .string(account), "update": [id: ["name": .string(name)]]])])
        try checkSet(r[0])
    }

    /// Delete a label. Its mail stays where it is (in its folder); only the label comes off.
    public func deleteLabel(_ id: String, account: String) async throws {
        let r = try await call([("Mailbox/set", ["accountId": .string(account), "destroy": [.string(id)], "onDestroyRemoveEmails": true])])
        try checkSet(r[0])
    }

    public func identities(account: String) async throws -> [Identity] {
        let r = try await call([("Identity/get", ["accountId": .string(account)])])
        return try (r[0]["list"] ?? []).decode([Identity].self)
    }

    /// The newest `limit` conversations in a mailbox, optionally matching a search (a `SearchQuery`'s filter), and
    /// how many there are in all. With `unreadOnly`, just the conversations with unread mail there; with `keyword`,
    /// just the ones with mail that has it (a view: Starred, Important).
    /// With `mailbox` nil, every mailbox but the ones in `excluding` (searching all mail, leaving out Trash and Junk).
    public func conversations(account: String, mailbox: String?, excluding: [String] = [], keyword: String? = nil, search: JSON? = nil, unreadOnly: Bool = false, category: String? = nil, nudged: Bool = false, extra: [JSON] = [], sort: JSON = [["property": "receivedAt", "isAscending": false]], limit: Int) async throws -> (list: [Conversation], total: Int) {
        let filter = Self.listFilter(mailbox: mailbox, excluding: excluding, keyword: keyword, unreadOnly: unreadOnly, search: search, category: category, nudged: nudged, extra: extra)
        // The query can return more ids than a single Email/get accepts. Keep each
        // request inside maxObjectsInGet, even after scrolling past 500 rows.
        var list: [Conversation] = []
        var seen = Set<String>()
        var position = 0
        var total = 0
        repeat {
            try Task.checkCancellation()
            let count = min(idsPerGet, max(0, limit - position))
            let page = try await conversationPage(account: account, filter: filter, sort: sort,
                                                  includeSnippets: search != nil, position: position, limit: count)
            total = page.total
            list += page.list.filter { seen.insert($0.id).inserted }
            position += page.list.count
            if page.list.isEmpty || page.list.count < count { break }
        } while position < min(limit, total)
        return (list, total)
    }

    private func conversationPage(account: String, filter: JSON, sort: JSON, includeSnippets: Bool, position: Int,
                                  limit: Int) async throws -> (list: [Conversation], total: Int) {
        let a = JSON.string(account)
        // When snoozed mail comes back, from a server with the snooze extension (naming a property a server
        // doesn't know fails the request).
        let snooze = try await currentSession().capabilities[Capability.snooze] != nil
        let wren = try await features(account)
        let properties = (listProperties.array ?? []) + (snooze ? ["snoozed"] : []) + Feature.listProperties(wren).map(JSON.string)
        var calls: [(String, JSON)] = [
            ("Email/query", [
                "accountId": a, "filter": filter, "sort": sort,
                "collapseThreads": true, "position": .number(Double(position)), "limit": .number(Double(limit)), "calculateTotal": true,
            ]),
            ("Email/get", ["accountId": a, "#ids": ["resultOf": "0", "name": "Email/query", "path": "/ids"], "properties": .array(properties)]),
            ("Thread/get", ["accountId": a, "#ids": ["resultOf": "1", "name": "Email/get", "path": "/list/*/threadId"]]),
            // Every message of those conversations, for who the rows name. More than one /get takes fails on its
            // own (the calls after it still run), and is asked for again in parts.
            ("Email/get", ["accountId": a, "#ids": ["resultOf": "2", "name": "Thread/get", "path": "/list/*/emailIds"], "properties": memberProperties]),
        ]
        // A search also asks where each message matched, to mark the words in the list (without the marks if that fails).
        if includeSnippets {
            calls.append(("SearchSnippet/get", ["accountId": a, "filter": filter, "#emailIds": ["resultOf": "0", "name": "Email/query", "path": "/ids"]]))
        }
        let r = try await call(calls, mayFail: [3, 4])
        let emails = try (r[1]["list"] ?? []).decode([Email].self)
        var counts: [String: Int] = [:]
        var memberIds: [String] = []
        for t in r[2]["list"]?.array ?? [] {
            if let id = t["id"]?.string { counts[id] = t["emailIds"]?.array?.count }
            memberIds += (t["emailIds"]?.array ?? []).compactMap(\.string)
        }
        // Without them (when even the parts fail) each row names just its newest message's sender.
        var members: [Email]?
        if r.failed(3) {
            members = try? await self.emails(memberIds, account: account, properties: memberProperties)
        } else if let list = r[3]["list"] {
            members = try? list.decode([Email].self)
        }
        let byThread = Dictionary(grouping: members ?? [], by: \.threadId)
        var snippets: [String: SearchSnippet] = [:]
        for s in r[4]["list"]?.array ?? [] {
            if let id = s["emailId"]?.string { snippets[id] = SearchSnippet(subject: s["subject"]?.string, preview: s["preview"]?.string) }
        }
        let list = emails.map { Conversation(email: $0, count: counts[$0.threadId] ?? 1, snippet: snippets[$0.id], members: byThread[$0.threadId]) }
        return (list, r[0]["total"]?.int ?? emails.count)
    }

    /// The Email/query filter for a list: one mailbox's mail, or with `mailbox` nil all mail but what's in the
    /// `excluding` mailboxes; and only mail with `keyword`, only unread mail, only what a search finds (a
    /// `SearchQuery`'s filter), when asked. That's at most four parameters besides the search's (Wren takes 90).
    /// Mail is left out with NOT inMailbox, not inMailboxOtherThan: on Wren a label is a mailbox too, so that would
    /// still match labelled mail in Trash and Spam.
    public static func listFilter(mailbox: String?, excluding: [String] = [], keyword: String? = nil, unreadOnly: Bool = false, search: JSON? = nil, category: String? = nil, nudged: Bool = false, extra: [JSON] = []) -> JSON {
        var condition: [String: JSON] = [:]
        if let mailbox { condition["inMailbox"] = .string(mailbox) }
        if let category { condition["category"] = .string(category) }
        if let keyword { condition["hasKeyword"] = .string(keyword) }
        if unreadOnly { condition["notKeyword"] = "$seen" }
        var rest: [JSON] = []
        // With `nudged` (an Inbox on a server that sends sent mail back when nobody replied) that mail comes too:
        // the list's own condition or a nudged message, so the search stays out of the condition.
        let withNudged = nudged && mailbox != nil
        if let search {
            // A search of one condition joins the list's own, unless they name the same property.
            if !withNudged, let words = search.object, !words.keys.contains("operator"), Set(words.keys).isDisjoint(with: condition.keys) {
                condition.merge(words) { mine, _ in mine }
            } else {
                rest.append(search)
            }
        }
        if mailbox == nil, !excluding.isEmpty {
            let outside: [JSON] = excluding.map { id in JSON.object(["inMailbox": .string(id)]) }
            rest.append(["operator": "NOT", "conditions": .array(outside)])
        }
        // Conditions the list adds (a filter menu's Starred, Sent to Me, Has Attachments) join as their own.
        rest += extra
        var own: [JSON] = condition.isEmpty ? [] : [.object(condition)]
        if withNudged {
            var back: [String: JSON] = ["nudged": true]
            if unreadOnly { back["notKeyword"] = "$seen" }
            own = [["operator": "OR", "conditions": [.object(condition), .object(back)]]]
        }
        return allOf(own + rest) ?? [:]
    }

    /// Every one of these conditions: the one, or an AND of them, with the ANDs among them spliced in so the filter
    /// stays shallow (Wren takes one nested at most six deep). Empty conditions match anything, so they go. Nil
    /// when nothing is left.
    static func allOf(_ conditions: [JSON]) -> JSON? {
        let flat = conditions.flatMap { c -> [JSON] in
            if c["operator"] == "AND", let inner = c["conditions"]?.array { return inner }
            return c == [:] ? [] : [c]
        }
        if flat.count > 1 { return ["operator": "AND", "conditions": .array(flat)] }
        return flat.first
    }

    /// What changed in an account's mail since a state (Email/changes, RFC 8620 5.2), following `hasMoreChanges` to
    /// the end. Throws `cannotCalculateChanges` when the state is too old; then load again from the start.
    public func emailChanges(account: String, since state: String) async throws -> EmailChanges {
        // The pages are followed, and tidied, by the engine (engine/src/sync.rs); the calls are made here.
        let follow = ChangesFollower(since: state)
        while true {
            let r = try await call([("Email/changes", ["accountId": .string(account), "sinceState": .string(follow.since()), "maxChanges": 500])])
            guard let next = r[0]["newState"]?.string else { throw JMAPError.badResponse }
            func ids(_ key: String) -> [String] { (r[0][key]?.array ?? []).compactMap(\.string) }
            switch follow.read(created: ids("created"), updated: ids("updated"), destroyed: ids("destroyed"), newState: next, hasMore: r[0]["hasMoreChanges"]?.bool == true) {
            case .more:
                continue
            case .done(let changes):
                return EmailChanges(created: changes.created, updated: changes.updated, destroyed: changes.destroyed, newState: changes.newState)
            case .tooMany:
                // Far too much changed to follow one by one.
                throw JMAPError.method("cannotCalculateChanges", nil)
            }
        }
    }

    /// Some messages as the list shows them (no bodies).
    public func emails(_ ids: [String], account: String) async throws -> [Email] {
        let wren = try await features(account)
        return try await emails(ids, account: account, properties: .array((listProperties.array ?? []) + Feature.listProperties(wren).map(JSON.string)))
    }

    /// Some messages with just these properties, asked for in parts of as many as one /get takes.
    func emails(_ ids: [String], account: String, properties: JSON) async throws -> [Email] {
        var out: [Email] = []
        for start in stride(from: 0, to: ids.count, by: idsPerGet) {
            let part = ids[start..<min(start + idsPerGet, ids.count)]
            let r = try await call([("Email/get", ["accountId": .string(account), "ids": .array(part.map(JSON.string)), "properties": properties])])
            out += try (r[0]["list"] ?? []).decode([Email].self)
        }
        return out
    }

    /// Every message of a conversation, oldest first, with bodies.
    public func conversation(account: String, threadId: String) async throws -> [Email] {
        let a = JSON.string(account)
        // Asking for a property the server doesn't know fails the request.
        let session = try await currentSession()
        let wren = session.capabilities[Capability.wren] != nil ? session.accounts[account]?.accountCapabilities[Capability.wren] : nil
        let properties = fullProperties + (wren != nil ? ["invite"] : []) + (wren?["unsubscribe"]?.bool == true ? ["canUnsubscribe", "unsubscribed"] : [])
            + Feature.readerProperties(Set(wren?["features"]?.array?.compactMap(\.string) ?? []))
        let r = try await call([
            ("Thread/get", ["accountId": a, "ids": [.string(threadId)]]),
            ("Email/get", [
                "accountId": a, "#ids": ["resultOf": "0", "name": "Thread/get", "path": "/list/0/emailIds"],
                "properties": .array(properties.map(JSON.string)), "fetchAllBodyValues": true,
            ]),
        ])
        return try (r[1]["list"] ?? []).decode([Email].self)
    }

    /// The messages of some conversations, with just what's needed to change them. As many conversations as one
    /// /get takes at a time; more messages than that fail on their own, and are asked for again in parts.
    public func members(account: String, threadIds: [String]) async throws -> [Email] {
        let a = JSON.string(account)
        var out: [Email] = []
        for start in stride(from: 0, to: threadIds.count, by: idsPerGet) {
            let part = threadIds[start..<min(start + idsPerGet, threadIds.count)]
            let r = try await call([
                ("Thread/get", ["accountId": a, "ids": .array(part.map(JSON.string))]),
                ("Email/get", [
                    "accountId": a, "#ids": ["resultOf": "0", "name": "Thread/get", "path": "/list/*/emailIds"],
                    // Who sent each, too: an action on a whole conversation moves only mail you were sent to Spam.
                    "properties": memberProperties,
                ]),
            ], mayFail: [1])
            if r.failed(1) {
                let ids = (r[0]["list"]?.array ?? []).flatMap { ($0["emailIds"]?.array ?? []).compactMap(\.string) }
                out += try await emails(ids, account: account, properties: memberProperties)
            } else {
                out += try (r[1]["list"] ?? []).decode([Email].self)
            }
        }
        return out
    }

    /// The out-of-office reply, for an account with the vacationresponse capability.
    public func vacation(account: String) async throws -> VacationResponse {
        let r = try await call([("VacationResponse/get", ["accountId": .string(account)])])
        guard let reply = r[0]["list"]?.array?.first else { throw JMAPError.badResponse }
        return try reply.decode(VacationResponse.self)
    }

    public func setVacation(_ reply: VacationResponse, was old: VacationResponse, account: String) async throws {
        let r = try await call([("VacationResponse/set", ["accountId": .string(account), "update": ["singleton": reply.patch(from: old)]])])
        try checkSet(r[0])
    }

    /// Storage used and allowed, for an account with the quota capability (nil if the server sets no limit in bytes).
    public func quota(account: String) async throws -> Quota? {
        let r = try await call([("Quota/get", ["accountId": .string(account)])])
        return try (r[0]["list"]?.array ?? []).first { $0["resourceType"]?.string == "octets" }?.decode(Quota.self)
    }

    /// Address book entries matching what's typed (RFC 9610), best first, as addresses.
    public func contacts(matching text: String, account: String) async throws -> [EmailAddress] {
        let a = JSON.string(account)
        let r = try await call([
            ("ContactCard/query", ["accountId": a, "filter": ["text": .string(text)], "limit": 10]),
            ("ContactCard/get", ["accountId": a, "#ids": ["resultOf": "0", "name": "ContactCard/query", "path": "/ids"]]),
        ])
        let order = (r[0]["ids"]?.array ?? []).compactMap(\.string)
        let cards = Dictionary((r[1]["list"]?.array ?? []).compactMap { c in c["id"]?.string.map { ($0, c) } }, uniquingKeysWith: { a, _ in a })
        return order.compactMap { cards[$0] }.flatMap { card -> [EmailAddress] in
            let name = card["name"]?["full"]?.string
            // A card's addresses are keyed by id; sorted so they come out the same way each time.
            return (card["emails"]?.object ?? [:]).sorted { $0.key < $1.key }.compactMap { $0.value["address"]?.string }.map { EmailAddress(name: name, email: $0) }
        }
    }

    /// Apply patches (email id → PatchObject), as many as one Email/set takes at a time; throws if any is refused.
    public func update(account: String, _ patches: [String: JSON]) async throws {
        let all = patches.sorted { $0.key < $1.key }
        for start in stride(from: 0, to: all.count, by: idsPerSet) {
            let part = Dictionary(uniqueKeysWithValues: all[start..<min(start + idsPerSet, all.count)].map { ($0.key, $0.value) })
            let r = try await call([("Email/set", ["accountId": .string(account), "update": .object(part)])])
            try checkSet(r[0])
        }
    }

    /// Delete messages for good, as many as one Email/set takes at a time.
    public func destroy(account: String, ids: [String]) async throws {
        for start in stride(from: 0, to: ids.count, by: idsPerSet) {
            let part = ids[start..<min(start + idsPerSet, ids.count)]
            let r = try await call([("Email/set", ["accountId": .string(account), "destroy": .array(part.map(JSON.string))])])
            try checkSet(r[0])
        }
    }

    /// Mark every unread message in a mailbox as read. Returns how many there were.
    @discardableResult
    public func markAllRead(account: String, mailbox: String) async throws -> Int {
        try await each(["inMailbox": .string(mailbox), "notKeyword": "$seen"], account: account) { ids in
            ["update": .object(Dictionary(ids.map { ($0, Patch.keyword("$seen", true)) }, uniquingKeysWith: { a, _ in a }))]
        }
    }

    /// Delete every message in a mailbox for good (Empty Trash). Returns how many there were.
    @discardableResult
    public func empty(account: String, mailbox: String) async throws -> Int {
        try await each(["inMailbox": .string(mailbox)], account: account) { ids in ["destroy": .array(ids.map(JSON.string))] }
    }

    /// Change every message matching a filter, 500 at a time (the most Wren takes in one Email/set). Each round must
    /// take its messages out of the filter, which is how the next round finds the rest. With `newestOnly`, a round
    /// finds only the newest matching message of each conversation (what a star goes on).
    func each(_ filter: JSON, newestOnly: Bool = false, account: String, _ change: ([String]) -> [String: JSON]) async throws -> Int {
        let a = JSON.string(account)
        var done = 0
        var query: [String: JSON] = ["accountId": a, "filter": filter, "limit": .number(Double(idsPerSet))]
        if newestOnly {
            query["collapseThreads"] = true
            query["sort"] = [["property": "receivedAt", "isAscending": false]]
        }
        // shortcut: stops after 100,000 messages; run it again for a mailbox bigger than that.
        for _ in 0..<200 {
            let found = try await call([("Email/query", .object(query))])
            let ids = (found[0]["ids"]?.array ?? []).compactMap(\.string)
            guard !ids.isEmpty else { break }
            var args = change(ids)
            args["accountId"] = a
            let r = try await call([("Email/set", .object(args))])
            try checkSet(r[0], ignoringMissing: true)
            done += ids.count
        }
        return done
    }

    /// Save a draft into Drafts (replacing the one it was opened from). Wren gives the new draft its own copies of
    /// the files the old one had, and deletes the old one with its copies, so the same request asks for the new
    /// ids: carry on with `Draft.adopt`, or the next save names files that are gone.
    public func save(_ draft: Draft, from identity: Identity, draftsMailbox: String) async throws -> SavedDraft {
        let account = JSON.string(draft.accountId)
        let reminders = try await features(draft.accountId).contains(Feature.waiting)
        let email = try draft.emailObject(from: identity, draftsMailbox: draftsMailbox, supportsReminders: reminders)
        var args: [String: JSON] = ["accountId": account, "create": ["draft": email]]
        if let old = draft.replaces { args["destroy"] = [.string(old)] }
        let r = try await call([
            ("Email/set", .object(args)),
            // "#draft" is the id the new draft gets. A server that can't answer this still saves the draft.
            ("Email/get", ["accountId": account, "ids": ["#draft"], "properties": ["attachments"],
                           "bodyProperties": ["blobId", "name", "type", "size", "disposition", "cid"]]),
        ], mayFail: [1])
        // The draft it replaces may already be gone (sent or deleted elsewhere); that's fine.
        try checkSet(r[0], ignoringMissing: true)
        guard let id = r[0]["created"]?["draft"]?["id"]?.string else { throw JMAPError.badResponse }
        guard let saved = r[1]["list"]?.array?.first(where: { $0["id"]?.string == id }),
              let parts = try? (saved["attachments"] ?? []).decode([BodyPart].self)
        else { return SavedDraft(id: id) }
        return SavedDraft(id: id, blobIds: draft.blobIds(savedAs: parts))
    }

    /// Send a saved draft now, or hold it until `sendAt` (scheduled send), and file it in Sent. With `privateLinkDays`
    /// (1, 7 or 30; Wren's extension) it goes out as a private link that stops working after that many days.
    /// Returns the submission, which can be cancelled while it's held (`undoStatus` "pending"): a scheduled send, or one
    /// held for a few seconds so it can be undone.
    @discardableResult
    public func submit(emailId: String, account: String, identity: Identity, recipients: [EmailAddress], sendAt: Date? = nil, privateLinkDays: Int? = nil, draftsMailbox: String, sentMailbox: String, followUpAt: Date? = nil, recurrence: String? = nil, confirmTeamReply: Bool = false) async throws -> Submission {
        var submission: [String: JSON] = ["identityId": .string(identity.id), "emailId": .string(emailId)]
        if let followUpAt, try await features(account).contains(Feature.waiting) {
            submission["followUpAt"] = .string(utcDate(followUpAt))
        }
        if let recurrence {
            guard try await features(account).contains(Feature.recurringSend) else {
                throw JMAPError.notSaved("unsupported", "The server doesn’t support repeating mail.")
            }
            submission["recurrence"] = ["frequency": .string(recurrence), "timeZone": .string(TimeZone.current.identifier)]
        }
        if confirmTeamReply { submission["confirmTeamReply"] = true }
        if let privateLinkDays { submission["privateLinkDays"] = .number(Double(privateLinkDays)) }
        if let sendAt {
            submission["envelope"] = [
                "mailFrom": ["email": .string(identity.email), "parameters": ["HOLDUNTIL": .string(utcDate(sendAt))]],
                "rcptTo": .array(recipients.map { ["email": .string($0.email)] }),
            ]
        }
        let r = try await call([
            ("EmailSubmission/set", [
                "accountId": .string(account),
                "create": ["send": .object(submission)],
                "onSuccessUpdateEmail": ["#send": .object(["mailboxIds/\(draftsMailbox)": nil, "mailboxIds/\(sentMailbox)": true, "keywords/$draft": nil])],
            ]),
        ])
        try checkSet(r[0])
        guard let created = r[0]["created"]?["send"], let id = created["id"]?.string else { throw JMAPError.badResponse }
        var sent = Submission(id: id, emailId: emailId, sendAt: created["sendAt"]?.string.flatMap(parseUTCDate), undoStatus: created["undoStatus"]?.string ?? "final")
        sent.recurrence = recurrence
        return sent
    }

    /// Messages waiting to be sent: scheduled, or held for undo, soonest first, with who they're to and their subject.
    public func pendingSubmissions(account: String) async throws -> [Submission] {
        let a = JSON.string(account)
        var properties = ["emailId", "threadId", "sendAt", "undoStatus"]
        if try await features(account).contains(Feature.recurringSend) { properties.append("recurrence") }
        let r = try await call([
            ("EmailSubmission/query", ["accountId": a, "filter": ["undoStatus": "pending"]]),
            ("EmailSubmission/get", ["accountId": a, "#ids": ["resultOf": "0", "name": "EmailSubmission/query", "path": "/ids"],
                                     "properties": .array(properties.map(JSON.string))]),
            ("Email/get", ["accountId": a, "#ids": ["resultOf": "1", "name": "EmailSubmission/get", "path": "/list/*/emailId"],
                           "properties": ["subject", "to", "cc", "bcc"]]),
        ])
        var emails: [String: JSON] = [:]
        for e in r[2]["list"]?.array ?? [] { if let id = e["id"]?.string { emails[id] = e } }
        return (r[1]["list"]?.array ?? []).compactMap { s -> Submission? in
            guard let id = s["id"]?.string, let emailId = s["emailId"]?.string else { return nil }
            var sub = Submission(id: id, emailId: emailId, sendAt: s["sendAt"]?.string.flatMap(parseUTCDate), undoStatus: s["undoStatus"]?.string ?? "pending")
            sub.threadId = s["threadId"]?.string
            sub.recurrence = s["recurrence"]?.string
            if let e = emails[emailId] {
                sub.subject = e["subject"]?.string
                sub.to = ["to", "cc", "bcc"].flatMap { (try? (e[$0] ?? []).decode([EmailAddress].self)) ?? [] }
            }
            return sub
        }.sorted { ($0.sendAt ?? .distantFuture) < ($1.sendAt ?? .distantFuture) }
    }

    /// The conversations with messages waiting to be sent (scheduled, or held for Undo Send), soonest first, and the
    /// submissions holding them (to stop one, or open it to change): the Scheduled view.
    public func scheduledConversations(account: String) async throws -> (list: [Conversation], submissions: [Submission]) {
        let submissions = try await pendingSubmissions(account: account)
        guard !submissions.isEmpty else { return ([], []) }
        let emails = try await self.emails(submissions.map(\.emailId), account: account)
        // Without the other messages each row is just its own.
        let members = try? await self.members(account: account, threadIds: Array(Set(emails.map(\.threadId))))
        return (Self.scheduledRows(submissions, emails: emails, members: members), submissions)
    }

    /// One row for each conversation, in the order its first message goes out, showing its newest message waiting to go.
    static func scheduledRows(_ submissions: [Submission], emails: [Email], members: [Email]?) -> [Conversation] {
        let byId = Dictionary(emails.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let byThread = Dictionary(grouping: members ?? [], by: \.threadId)
        var seen: Set<String> = []
        var rows: [Conversation] = []
        for s in submissions.sorted(by: { ($0.sendAt ?? .distantFuture) < ($1.sendAt ?? .distantFuture) }) {
            guard let email = byId[s.emailId], seen.insert(email.threadId).inserted else { continue }
            let waiting = submissions.compactMap { byId[$0.emailId] }.filter { $0.threadId == email.threadId }
            let newest = waiting.max { ($0.receivedAt ?? .distantPast) < ($1.receivedAt ?? .distantPast) } ?? email
            let thread = byThread[email.threadId]
            rows.append(Conversation(email: newest, count: thread?.count ?? waiting.count, members: thread))
        }
        return rows
    }

    /// Stop a held message from going out. It's back in Drafts; returns its id there (taking Wren's domain footer
    /// off makes it a new email). Throws `cannotUnsend` once it has gone.
    public func cancel(submission id: String, account: String) async throws -> String? {
        let a = JSON.string(account)
        let r = try await call([
            ("EmailSubmission/set", ["accountId": a, "update": [id: ["undoStatus": "canceled"]]]),
            ("EmailSubmission/get", ["accountId": a, "ids": [.string(id)], "properties": ["emailId"]]),
        ])
        try checkSet(r[0])
        return r[1]["list"]?.array?.first?["emailId"]?.string
    }
}

/// Messages made, changed and deleted since a state.
public struct EmailChanges: Sendable, Equatable {
    public var created: [String] = []
    public var updated: [String] = []
    public var destroyed: [String] = []
    public var newState: String

    public var isEmpty: Bool { created.isEmpty && updated.isEmpty && destroyed.isEmpty }

    /// Across several pages an id can show up more than once: made then changed is made, anything deleted is deleted.
    func tidied() -> EmailChanges {
        let t = WrenEngine.tidied(changes: EmailChangeSet(created: created, updated: updated, destroyed: destroyed, newState: newState))
        return EmailChanges(created: t.created, updated: t.updated, destroyed: t.destroyed, newState: t.newState)
    }
}

/// A message handed to the server to send (RFC 8621 7). While `undoStatus` is "pending" it can still be cancelled.
public struct Submission: Sendable, Hashable, Identifiable {
    public var id: String
    public var emailId: String
    public var threadId: String?
    public var sendAt: Date?
    public var undoStatus: String
    public var recurrence: String?
    public var subject: String?
    public var to: [EmailAddress] = []

    public init(id: String, emailId: String, sendAt: Date?, undoStatus: String) {
        self.id = id
        self.emailId = emailId
        self.sendAt = sendAt
        self.undoStatus = undoStatus
    }

    public var isPending: Bool { undoStatus == "pending" }
}

// MARK: Wren's extension

extension JMAPClient {
    /// Answer the invitation in an email, as the web app's invite card does. Returns who the answer went to.
    public func answer(invite emailId: String, _ answer: Invite.Answer, comment: String = "", account: String) async throws -> String? {
        var args: [String: JSON] = ["accountId": .string(account), "emailId": .string(emailId), "status": .string(answer.rawValue)]
        let comment = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        if !comment.isEmpty { args["comment"] = .string(comment) }
        let r = try await call([("Invite/reply", .object(args))])
        return r[0]["to"]?.string
    }

    /// Unsubscribe from the mailing list an email came from, as the web app's Unsubscribe button does.
    public func unsubscribe(from emailId: String, account: String) async throws -> Unsubscribed {
        let r = try await call([("MailingList/unsubscribe", ["accountId": .string(account), "emailId": .string(emailId)])])
        guard let method = r[0]["method"]?.string else { throw JMAPError.badResponse }
        return Unsubscribed(method: method, url: r[0]["url"]?.string.flatMap(URL.init(string:)), sender: r[0]["sender"]?.string)
    }

    /// The public keys Wren knows for each address (armored), lower-cased addresses as keys.
    public func pgpKeys(for addresses: [String], account: String) async throws -> [String: [String]] {
        let wanted = Array(Set(addresses.map { $0.lowercased() })).sorted()
        guard !wanted.isEmpty else { return [:] }
        let r = try await call([("PgpKey/lookup", ["accountId": .string(account), "addresses": .array(wanted.map(JSON.string))])])
        return (r[0]["keys"]?.object ?? [:]).mapValues { ($0.array ?? []).compactMap { $0["armored"]?.string } }
    }

    /// The private key backup made in Wren on the web (still passphrase-protected), if there is one. Own account only.
    public func pgpBackup(account: String) async throws -> PgpBackup? {
        let r = try await call([("PgpBackup/get", ["accountId": .string(account), "ids": nil])])
        return try r[0]["list"]?.array?.first?.decode(PgpBackup.self)
    }
}

/// Patches for Email/set. Wren keeps each message in exactly one folder (a mailbox with a role) plus any labels.
public enum Patch {
    public static func keyword(_ keyword: String, _ on: Bool) -> JSON {
        ["keywords/\(keyword)": on ? true : nil]
    }

    public static func label(_ mailbox: String, _ on: Bool) -> JSON {
        ["mailboxIds/\(mailbox)": on ? true : nil]
    }

    /// Move to another folder, keeping the labels.
    public static func move(_ email: Email, to folder: String, folders: Set<String>) -> JSON {
        ["mailboxIds": mailboxIds(email, folder: folder, folders: folders)]
    }

    /// Put back exactly where it was (for undo).
    public static func restore(_ email: Email) -> JSON {
        ["mailboxIds": .object(email.mailboxIds.filter(\.value).mapValues { _ in true })]
    }

    /// Snooze until a time: into the Snoozed mailbox, and back to the Inbox, unread, when it wakes.
    public static func snooze(_ email: Email, until: Date, snoozedMailbox: String, folders: Set<String>) -> JSON {
        ["mailboxIds": mailboxIds(email, folder: snoozedMailbox, folders: folders), "snoozed": ["until": .string(utcDate(until))]]
    }

    private static func mailboxIds(_ email: Email, folder: String, folders: Set<String>) -> JSON {
        var ids: [String: JSON] = [folder: true]
        for (id, on) in email.mailboxIds where on && !folders.contains(id) { ids[id] = true }
        return .object(ids)
    }
}
