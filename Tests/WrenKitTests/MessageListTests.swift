import Foundation
import XCTest
@testable import WrenKit
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The sidebar's counts and the list's rows, worked out as Wren on the web works them out.
final class MessageListTests: XCTestCase {
    private let en = Locale(identifier: "en_US")
    private let now = Date(timeIntervalSince1970: 1_793_007_000) // Monday 26 October 2026, 09:30 UTC
    /// Wren's folders, by id (as Wren names them), with their roles.
    private let roles = ["inbox": "inbox", "archive": "archive", "drafts": "drafts", "sent": "sent", "junk": "junk", "trash": "trash", "snoozed": "snoozed"]

    private var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    /// A message `minutes` after the first of the conversation.
    private func mail(_ id: String, from: String, name: String? = nil, in boxes: [String], minutes: Int, unread: Bool = false, keywords: [String] = [], to: [String] = []) -> Email {
        var words = Dictionary(uniqueKeysWithValues: keywords.map { ($0, true) })
        if !unread { words["$seen"] = true }
        return Email(
            id: id, threadId: "T1", mailboxIds: Dictionary(uniqueKeysWithValues: boxes.map { ($0, true) }), keywords: words,
            from: [EmailAddress(name: name, email: from)], to: to.map { EmailAddress(email: $0) },
            receivedAt: now.addingTimeInterval(Double(minutes) * 60)
        )
    }

    /// A row shown from `mailbox`, by the newest of `members` there.
    private func row(_ members: [Email], in mailbox: String) -> Conversation {
        let newest = members.filter { $0.mailboxIds[mailbox] == true }.max { $0.receivedAt! < $1.receivedAt! }!
        return Conversation(email: newest, count: members.count, members: members)
    }

    private func summary(_ members: [Email], in mailbox: String, me: Set<String> = ["ada@wren.test"]) -> RowSummary {
        row(members, in: mailbox).summary(RowContext(mailbox: mailbox, roles: roles, me: me))
    }

    // MARK: Counts

    func testSidebarCountsAreTheWebs() {
        func box(_ role: String?) -> Mailbox {
            Mailbox(id: "x", name: "X", role: role, sortOrder: 0, totalEmails: 40, unreadEmails: 9, totalThreads: 20, unreadThreads: 3)
        }
        for role in ["inbox", "junk", nil] { XCTAssertEqual(box(role).sidebarCount, 3, "unread conversations in \(role ?? "a label")") }
        XCTAssertEqual(box("snoozed").sidebarCount, 20)
        XCTAssertEqual(box("drafts").sidebarCount, 40)
        for role in ["sent", "archive", "trash"] { XCTAssertEqual(box(role).sidebarCount, 0, role) }

        XCTAssertNil(Mailbox.countText(0, locale: en))
        XCTAssertEqual(Mailbox.countText(42, locale: en), "42")
        XCTAssertEqual(Mailbox.countText(9999, locale: en), "9,999")
        XCTAssertEqual(Mailbox.countText(10000, locale: en), "9,999+")
    }

    func testMailboxesKeptByEarlierVersionsCountTheirMessages() throws {
        let old = try JSONDecoder().decode(Mailbox.self, from: Data(#"{"id":"inbox","name":"Inbox","role":"inbox","sortOrder":1,"totalEmails":5,"unreadEmails":2}"#.utf8))
        XCTAssertEqual([old.totalThreads, old.unreadThreads], [5, 2])
        let box = Mailbox(id: "inbox", name: "Inbox", role: "inbox", sortOrder: 1, totalEmails: 5, unreadEmails: 2, totalThreads: 3, unreadThreads: 1)
        XCTAssertEqual(try JSONDecoder().decode(Mailbox.self, from: JSONEncoder().encode(box)), box)
    }

    // MARK: Who a row names

    func testSendersInTheOrderTheyLastWroteWithMe() {
        let members = [
            mail("M1", from: "grace@example.com", name: "Grace Hopper", in: ["inbox"], minutes: 0),
            mail("M2", from: "ada@wren.test", name: "Ada", in: ["sent"], minutes: 1),
            mail("M3", from: "alan@example.com", in: ["inbox"], minutes: 2, unread: true),
            mail("M4", from: "Grace@Example.com", name: "G.", in: ["inbox"], minutes: 3, unread: true),
            // From another of your addresses, on mail that came in.
            mail("M5", from: "ada@home.test", in: ["inbox"], minutes: 4),
        ]
        let s = summary(members, in: "inbox", me: ["ada@wren.test", "ada@home.test"])
        XCTAssertEqual(s.people.map(\.name), ["alan@example.com", "Grace Hopper", "me"])
        XCTAssertEqual(s.people.map(\.unread), [true, true, false])
        // Several: first names, and you're "me".
        XCTAssertEqual(s.names.map(\.name), ["alan", "Grace", "me"])
        XCTAssertFalse(s.toRecipients)
        XCTAssertEqual(s.count, 5)
        XCTAssertTrue(s.unread)
    }

    func testTheLastThreeAndOneByFullName() {
        let five = (0..<5).map { mail("M\($0)", from: "p\($0)@example.com", name: "Person \($0)", in: ["inbox"], minutes: $0) }
        XCTAssertEqual(summary(five, in: "inbox").names.map(\.name), ["Person", "Person", "Person"])
        XCTAssertEqual(summary(five, in: "inbox").names.map(\.email), ["p2@example.com", "p3@example.com", "p4@example.com"])
        let one = [mail("M1", from: "grace@example.com", name: "Grace Hopper", in: ["inbox"], minutes: 0)]
        XCTAssertEqual(summary(one, in: "inbox").names.map(\.name), ["Grace Hopper"])
        XCTAssertEqual(RowSummary.firstName("grace@example.com"), "grace")
    }

    func testOnlyMailUnreadInTheMailboxShownIsBold() {
        let members = [
            mail("M1", from: "grace@example.com", in: ["archive"], minutes: 0, unread: true),
            mail("M2", from: "alan@example.com", in: ["inbox"], minutes: 1),
        ]
        let s = summary(members, in: "inbox")
        XCTAssertEqual(s.people.map(\.unread), [false, false])
        XCTAssertFalse(s.unread)
        XCTAssertTrue(summary(members, in: "archive").unread)
    }

    func testDraftsSpamAndTrashStayOutOfOtherRows() {
        let members = [
            mail("M1", from: "grace@example.com", in: ["inbox"], minutes: 0),
            mail("M2", from: "spam@example.com", in: ["junk"], minutes: 1),
            mail("M3", from: "old@example.com", in: ["trash"], minutes: 2),
            mail("M4", from: "ada@wren.test", in: ["drafts"], minutes: 3, keywords: ["$draft"], to: ["grace@example.com"]),
        ]
        let inbox = summary(members, in: "inbox")
        XCTAssertEqual(inbox.people.map(\.email), ["grace@example.com"])
        XCTAssertEqual(inbox.count, 1)
        XCTAssertTrue(inbox.hasDraft)
        // Shown from Trash, Spam and Trash mail count too; drafts still don't.
        let trash = summary(members, in: "trash")
        XCTAssertEqual(trash.people.map(\.email), ["grace@example.com", "spam@example.com", "old@example.com"])
        XCTAssertEqual(trash.count, 3)
    }

    func testSentAndDraftsNameWhoTheNewestIsTo() {
        let members = [
            mail("M1", from: "grace@example.com", in: ["inbox"], minutes: 0),
            mail("M2", from: "ada@wren.test", in: ["sent"], minutes: 1, to: ["grace@example.com", "ada@wren.test", "alan@example.com"]),
        ]
        let s = summary(members, in: "sent")
        XCTAssertTrue(s.toRecipients)
        XCTAssertEqual(s.names.map(\.name), ["grace", "me", "alan"])
        XCTAssertEqual(s.people.map(\.unread), [false, false, false])
        XCTAssertFalse(s.inboxChip)
        let none = [mail("M1", from: "ada@wren.test", in: ["drafts"], minutes: 0, keywords: ["$draft"])]
        XCTAssertEqual(summary(none, in: "drafts").people, [])
    }

    func testWithoutTheOtherMessagesTheRowNamesItsSender() {
        let email = mail("M1", from: "grace@example.com", name: "Grace Hopper", in: ["inbox"], minutes: 0, unread: true)
        let s = Conversation(email: email, count: 4).summary(RowContext(mailbox: "inbox", roles: roles, me: []))
        XCTAssertEqual(s.names, [Participant(name: "Grace Hopper", email: "grace@example.com", unread: true)])
        XCTAssertEqual(s.count, 4)
        XCTAssertTrue(s.unread)
    }

    // MARK: Chips and markers

    func testInboxChipAndLabels() {
        let members = [
            mail("M1", from: "grace@example.com", in: ["inbox", "L1"], minutes: 0),
            mail("M2", from: "alan@example.com", in: ["archive", "L2", "L3"], minutes: 1),
        ]
        let archive = summary(members, in: "archive")
        XCTAssertTrue(archive.inboxChip)
        XCTAssertEqual(archive.labels, ["L1", "L2", "L3"])
        // Shown from a label: the others, and the Inbox chip.
        let label = summary(members, in: "L2")
        XCTAssertTrue(label.inboxChip)
        XCTAssertEqual(label.labels, ["L1", "L3"])
        XCTAssertFalse(summary(members, in: "inbox").inboxChip)
        // Spam and Trash don't say so either.
        let trashed = members + [mail("M3", from: "x@example.com", in: ["trash"], minutes: 2)]
        XCTAssertFalse(summary(trashed, in: "trash").inboxChip)
    }

    func testStarsAndImportantFollowTheMailboxShown() {
        let members = [
            mail("M1", from: "grace@example.com", in: ["archive"], minutes: 0, keywords: ["$flagged", "$important"]),
            mail("M2", from: "alan@example.com", in: ["inbox"], minutes: 1),
        ]
        XCTAssertFalse(summary(members, in: "inbox").starred)
        XCTAssertTrue(summary(members, in: "archive").starred)
        XCTAssertTrue(summary(members, in: "archive").important)
    }

    func testChangesShowOnTheMessagesTheyChange() {
        var c = row([
            mail("M1", from: "grace@example.com", in: ["inbox"], minutes: 0, unread: true),
            mail("M2", from: "alan@example.com", in: ["archive"], minutes: 1, unread: true),
            mail("M3", from: "alan@example.com", in: ["inbox"], minutes: 2, unread: true),
        ], in: "inbox")
        // Marking read reads everything in the mailbox, row and all.
        c.setKeyword("$seen", true, in: "inbox")
        XCTAssertEqual(c.members?.map(\.isUnread), [false, true, false])
        XCTAssertFalse(c.email.isUnread)
        // Marking unread and starring are for the newest there.
        c.setKeyword("$seen", false, in: "inbox", newestOnly: true)
        c.setKeyword("$flagged", true, in: "inbox", newestOnly: true)
        XCTAssertEqual(c.members?.map(\.isUnread), [false, true, true])
        XCTAssertEqual(c.members?.map(\.isFlagged), [false, false, true])
        XCTAssertTrue(c.email.isUnread && c.email.isFlagged)
        // A change from the server.
        var changed = c.members![1]
        changed.keywords["$important"] = true
        changed.mailboxIds = ["inbox": true]
        c.update(member: changed)
        XCTAssertTrue(c.summary(RowContext(mailbox: "inbox", roles: roles, me: [])).important)
    }

    // MARK: Dates

    func testShortDatesAreTheWebs() {
        func short(_ date: Date?) -> String {
            ListDate.short(date, now: now, locale: en, calendar: utc).replacingOccurrences(of: "\u{202F}", with: " ")
        }
        XCTAssertEqual(short(now.addingTimeInterval(-3600)), "8:30 AM")
        XCTAssertEqual(short(now.addingTimeInterval(-86400)), "Oct 25")
        XCTAssertEqual(short(Date(timeIntervalSince1970: 1_761_471_000)), "10/26/25")
        XCTAssertEqual(short(nil), "")
        XCTAssertTrue(ListDate.long(now, locale: en, calendar: utc).contains("Oct 26, 2026"))
    }

    func testRelativeTimesUseTheWebsUnits() {
        func offset(_ seconds: Double) -> DateComponents? { ListDate.offset(of: now.addingTimeInterval(seconds), from: now) }
        XCTAssertEqual(offset(30), DateComponents(second: 30))
        XCTAssertEqual(offset(90), DateComponents(minute: 2))
        XCTAssertEqual(offset(-90), DateComponents(minute: -1))
        XCTAssertEqual(offset(2 * 3600), DateComponents(hour: 2))
        XCTAssertEqual(offset(36 * 3600), DateComponents(day: 2))
        XCTAssertEqual(offset(29 * 86400), DateComponents(day: 29))
        XCTAssertNil(offset(31 * 86400))
    }

    // MARK: Requests

    func testCallsThatMayFailDoNotFailTheRequest() throws {
        let body: JSON = ["methodResponses": [["Thread/get", ["list": []], "0"], ["error", ["type": "requestTooLarge"], "1"]]]
        let r = try Responses(body, allowingErrorsIn: ["1"])
        XCTAssertTrue(r.failed(1))
        XCTAssertFalse(r.failed(0))
        XCTAssertThrowsError(try Responses(body))
    }

    func testOlderConversationsRespectGetLimit() async throws {
        let client = JMAPClient(server: URL(string: "https://mail.test")!, username: "ada@wren.test", password: "wren_app", http: Mock.session)
        nonisolated(unsafe) var positions: [Int] = []
        Mock.handler = { request in
            if request.url?.path == "/jmap/session" {
                return [
                    "apiUrl": "https://mail.test/jmap/api", "downloadUrl": "", "uploadUrl": "", "username": "ada@wren.test",
                    "capabilities": [Capability.core: [:], Capability.mail: [:]],
                    "accounts": ["u1": ["name": "ada@wren.test", "isPersonal": true, "accountCapabilities": [Capability.mail: [:]]]],
                ]
            }
            let body = try JSONDecoder().decode(JSON.self, from: Mock.body(of: request))
            let args = try XCTUnwrap(body["methodCalls"]?.array?.first?.array?[1])
            let start = try XCTUnwrap(args["position"]?.int)
            let count = try XCTUnwrap(args["limit"]?.int)
            positions.append(start)
            XCTAssertLessThanOrEqual(count, 500)
            XCTAssertEqual(args["filter"]?["notKeyword"], "$seen")
            let ids = (start..<(start + count)).map { JSON.string("M\($0)") }
            let emails = (start..<(start + count)).map { i -> JSON in
                ["id": .string("M\(i)"), "threadId": .string("T\(i)"), "mailboxIds": ["inbox": true], "keywords": [:]]
            }
            return ["methodResponses": [
                ["Email/query", ["ids": .array(ids), "total": 510], "0"],
                ["Email/get", ["list": .array(emails)], "1"],
                ["Thread/get", ["list": []], "2"],
                ["Email/get", ["list": []], "3"],
            ]]
        }
        let page = try await client.conversations(account: "u1", mailbox: "inbox", unreadOnly: true, limit: 501)
        XCTAssertEqual(positions, [0, 500])
        XCTAssertEqual(page.total, 510)
        XCTAssertEqual(page.list.count, 501)
        XCTAssertEqual(page.list.last?.id, "T500")
    }

    func testTooManyMessagesAreAskedForInParts() async throws {
        let client = JMAPClient(server: URL(string: "https://mail.test")!, username: "ada@wren.test", password: "wren_app", http: Mock.session)
        let ids = (1...501).map { "M\($0)" }
        nonisolated(unsafe) var parts: [Int] = []
        Mock.handler = { request in
            if request.url?.path == "/jmap/session" {
                return [
                    "apiUrl": "https://mail.test/jmap/api", "downloadUrl": "", "uploadUrl": "", "username": "ada@wren.test",
                    "capabilities": [Capability.core: [:], Capability.mail: [:]],
                    "accounts": ["u1": ["name": "ada@wren.test", "isPersonal": true, "accountCapabilities": [Capability.mail: [:]]]],
                ]
            }
            let body = try JSONDecoder().decode(JSON.self, from: Mock.body(of: request))
            let calls = body["methodCalls"]?.array ?? []
            if calls.count == 1 {
                let asked = (calls[0].array?[1]["ids"]?.array ?? []).compactMap(\.string)
                parts.append(asked.count)
                return ["methodResponses": [["Email/get", ["list": .array(asked.map { id -> JSON in ["id": .string(id), "threadId": "T1", "mailboxIds": ["inbox": true], "keywords": [:]] })], "0"]]]
            }
            // No "snoozed" from a server without the extension.
            XCTAssertEqual(calls[1].array?[1]["properties"]?.array?.contains("snoozed"), false)
            return ["methodResponses": [
                ["Email/query", ["ids": ["M501"], "total": 1], "0"],
                ["Email/get", ["list": [["id": "M501", "threadId": "T1", "mailboxIds": ["inbox": true], "keywords": [:]]]], "1"],
                ["Thread/get", ["list": [["id": "T1", "emailIds": .array(ids.map(JSON.string))]]], "2"],
                ["error", ["type": "requestTooLarge"], "3"],
            ]]
        }
        let page = try await client.conversations(account: "u1", mailbox: "inbox", limit: 50)
        XCTAssertEqual(parts, [500, 1])
        XCTAssertEqual(page.list.first?.members?.count, 501)
        XCTAssertEqual(page.list.first?.count, 501)
    }
}
