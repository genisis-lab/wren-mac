import Foundation
import XCTest
@testable import WrenKit

/// Selecting as on Wren on the web: the Select menu, and changes made to every conversation a list finds.
final class SelectionTests: XCTestCase {
    /// An account's folders by id, with their roles (Wren's ids are its roles' names).
    private let roles = ["inbox": "inbox", "archive": "archive", "drafts": "drafts", "sent": "sent", "junk": "junk", "trash": "trash", "snoozed": "snoozed"]
    private let inbox: JSON = ["inMailbox": "inbox"]

    private static func not(_ ids: String...) -> JSON {
        ["operator": "NOT", "conditions": .array(ids.map { ["inMailbox": .string($0)] })]
    }

    func testSelectMenuPicksRowsAsOnTheWeb() {
        XCTAssertEqual(RowChoice.allCases.map(\.title), ["All", "None", "Read", "Unread", "Starred", "Unstarred"])
        let rows = [(unread: true, starred: false), (unread: false, starred: true), (unread: false, starred: false)]
        func picked(_ choice: RowChoice) -> [Int] { rows.indices.filter { choice.picks(unread: rows[$0].unread, starred: rows[$0].starred) } }
        XCTAssertEqual(picked(.all), [0, 1, 2])
        XCTAssertEqual(picked(.none), [])
        XCTAssertEqual(picked(.read), [1, 2])
        XCTAssertEqual(picked(.unread), [0])
        XCTAssertEqual(picked(.starred), [1])
        XCTAssertEqual(picked(.unstarred), [0, 2])
    }

    func testEachRoundFindsWhatTheChangeHasntReached() {
        func pending(_ change: BulkChange, _ list: JSON? = nil, whole: Bool = false) -> JSON? {
            change.filter(list ?? inbox, roles: roles, whole: whole)
        }
        func and(_ conditions: JSON...) -> JSON { ["operator": "AND", "conditions": .array(conditions)] }
        XCTAssertEqual(pending(.read(true)), and(inbox, ["notKeyword": "$seen"]))
        // Unread and a star go on the newest message of each conversation, so a round takes one of each.
        XCTAssertEqual(pending(.read(false)), and(inbox, ["allInThreadHaveKeyword": "$seen"]))
        XCTAssertEqual(pending(.star(true)), and(inbox, ["noneInThreadHaveKeyword": "$flagged"]))
        XCTAssertEqual(pending(.star(false)), and(inbox, ["hasKeyword": "$flagged"]))
        XCTAssertEqual(BulkChange.allCasesForTest.filter(\.newestOnly), [.read(false), .star(true)])
        XCTAssertEqual(pending(.important(false)), and(inbox, ["hasKeyword": "$important"]))
        XCTAssertEqual(pending(.label("L1", true)), and(inbox, Self.not("L1")))
        XCTAssertEqual(pending(.label("L1", false)), and(inbox, ["inMailbox": "L1"]))
        // A search's conditions sit beside the change's, not inside another AND.
        let search = JMAPClient.listFilter(mailbox: "inbox", search: SearchQuery("from:ada lunch", mailboxes: []).filter)
        XCTAssertEqual(pending(.read(true), search), and(["inMailbox": "inbox"], ["from": "ada"], ["text": "lunch"], ["notKeyword": "$seen"]))
        // Moves leave drafts be (only the Trash takes them).
        XCTAssertEqual(pending(.move("archive")), and(inbox, Self.not("archive"), Self.not("drafts")))
        XCTAssertEqual(pending(.move("trash")), and(inbox, Self.not("trash")))
        XCTAssertNil(BulkChange.move("archive").filter(inbox, roles: ["inbox": "inbox"], whole: false))
        // Deleting for good takes only what's in the Trash or Spam.
        let trash: JSON = ["inMailbox": "trash"]
        XCTAssertEqual(pending(.destroy, trash), and(trash, ["operator": "OR", "conditions": [["inMailbox": "trash"], ["inMailbox": "junk"]]]))
        XCTAssertNil(BulkChange.destroy.filter(trash, roles: ["inbox": "inbox"], whole: false))
    }

    func testViewsChangeWholeConversationsButDrafts() {
        let all = Self.not("drafts", "junk", "trash")
        func and(_ conditions: JSON...) -> JSON { ["operator": "AND", "conditions": .array(conditions)] }
        func pending(_ change: BulkChange) -> JSON? { change.filter(all, roles: roles, whole: true) }
        XCTAssertEqual(pending(.move("archive")), and(all, Self.not("archive"), ["inMailbox": "inbox"], Self.not("drafts")))
        XCTAssertEqual(pending(.move("inbox")), and(all, Self.not("inbox"), ["operator": "OR", "conditions": [
            ["inMailbox": "archive"], ["inMailbox": "junk"], ["inMailbox": "trash"],
        ]], Self.not("drafts")))
        XCTAssertEqual(pending(.move("junk")), and(all, Self.not("junk"), Self.not("sent"), Self.not("drafts")))
        XCTAssertEqual(pending(.star(false)), and(all, ["hasKeyword": "$flagged"], Self.not("drafts")))
    }

    func testChangesNeedNoIdsButTheRoundsOwn() {
        let moved = BulkChange.move("archive").set(["M1", "M1"], roles: ["inbox": "inbox", "archive": "archive", "snoozed": "snoozed"])
        XCTAssertEqual(moved, ["update": ["M1": ["mailboxIds/inbox": nil, "mailboxIds/archive": true, "mailboxIds/snoozed": nil]]])
        XCTAssertEqual(BulkChange.read(false).set(["M2"], roles: roles), ["update": ["M2": ["keywords/$seen": nil]]])
        XCTAssertEqual(BulkChange.label("L1", true).set(["M3"], roles: roles), ["update": ["M3": ["mailboxIds/L1": true]]])
        XCTAssertEqual(BulkChange.destroy.set(["M4", "M5"], roles: roles), ["destroy": ["M4", "M5"]])
    }

    func testEveryConversationChangesInRoundsOf500() async throws {
        let client = JMAPClient(server: URL(string: "https://mail.test")!, username: "ada@wren.test", password: "wren_app", http: Mock.session)
        nonisolated(unsafe) var unstarred = (1...501).map { "M\($0)" }
        nonisolated(unsafe) var queries: [JSON] = []
        nonisolated(unsafe) var sets: [JSON] = []
        Mock.handler = { request in
            if request.url?.path == "/jmap/session" { return Self.session }
            let body = try JSONDecoder().decode(JSON.self, from: Mock.body(of: request))
            let call = body["methodCalls"]?.array?.first?.array ?? []
            let args = call.count > 1 ? call[1] : [:]
            if call.first == "Email/query" {
                queries.append(args)
                return ["methodResponses": [["Email/query", ["ids": .array(unstarred.prefix(500).map(JSON.string))], "0"]]]
            }
            XCTAssertEqual(call.first, "Email/set")
            sets.append(args)
            unstarred.removeFirst(min(unstarred.count, args["update"]?.object?.count ?? 0))
            return ["methodResponses": [["Email/set", [:], "0"]]]
        }
        _ = try await client.connect()
        let list = JMAPClient.listFilter(mailbox: "inbox", search: ["text": "lunch"])
        let starred = try await client.changeAll(.star(true), matching: list, roles: roles, whole: false, account: "u1")
        XCTAssertEqual(starred, 501)
        // 500, then 1, then none left.
        XCTAssertEqual(queries.count, 3)
        XCTAssertEqual(queries[0]["collapseThreads"], true)
        XCTAssertEqual(queries[0]["limit"], 500)
        XCTAssertEqual(queries[0]["filter"], ["operator": "AND", "conditions": [["inMailbox": "inbox", "text": "lunch"], ["noneInThreadHaveKeyword": "$flagged"]]])
        XCTAssertEqual(sets.map { $0["update"]?.object?.count }, [500, 1])
        XCTAssertEqual(sets[1]["update"]?["M501"], ["keywords/$flagged": true])
        // Nowhere to move to: no rounds at all.
        queries = []
        let moved = try await client.changeAll(.move("archive"), matching: list, roles: ["inbox": "inbox"], whole: false, account: "u1")
        XCTAssertEqual(moved, 0)
        XCTAssertEqual(queries, [])
    }

    func testBigChangesGoInPartsOneCallTakes() async throws {
        let client = JMAPClient(server: URL(string: "https://mail.test")!, username: "ada@wren.test", password: "wren_app", http: Mock.session)
        nonisolated(unsafe) var sets: [JSON] = []
        nonisolated(unsafe) var gets: [JSON] = []
        Mock.handler = { request in
            if request.url?.path == "/jmap/session" { return Self.session }
            let body = try JSONDecoder().decode(JSON.self, from: Mock.body(of: request))
            let call = body["methodCalls"]?.array?.first?.array ?? []
            let args = call.count > 1 ? call[1] : [:]
            switch call.first?.string {
            case "Thread/get":
                // More messages than one Email/get takes: that call fails on its own.
                return ["methodResponses": [
                    ["Thread/get", ["list": [["id": "T1", "emailIds": ["M1", "M2"]]]], "0"],
                    ["error", ["type": "requestTooLarge"], "1"],
                ]]
            case "Email/get":
                gets.append(args)
                let ids = (args["ids"]?.array ?? []).compactMap(\.string)
                return ["methodResponses": [["Email/get", ["list": .array(ids.map { ["id": .string($0), "threadId": "T1", "mailboxIds": ["inbox": true], "keywords": [:]] })], "0"]]]
            default:
                sets.append(args)
                return ["methodResponses": [["Email/set", [:], "0"]]]
            }
        }
        _ = try await client.connect()
        let members = try await client.members(account: "u1", threadIds: ["T1"])
        XCTAssertEqual(members.map(\.id), ["M1", "M2"])
        XCTAssertEqual(gets.first?["ids"], ["M1", "M2"])
        try await client.update(account: "u1", Dictionary(uniqueKeysWithValues: (1...501).map { ("M\($0)", Patch.keyword("$seen", true)) }))
        XCTAssertEqual(sets.map { $0["update"]?.object?.count }, [500, 1])
        sets = []
        try await client.destroy(account: "u1", ids: (1...501).map { "M\($0)" })
        XCTAssertEqual(sets.map { $0["destroy"]?.array?.count }, [500, 1])
    }

    private static let session: Mock.Reply = [
        "apiUrl": "https://mail.test/jmap/api", "downloadUrl": "", "uploadUrl": "", "username": "ada@wren.test",
        "capabilities": [Capability.core: [:], Capability.mail: [:]],
        "accounts": ["u1": ["name": "ada@wren.test", "isPersonal": true, "accountCapabilities": [Capability.mail: [:]]]],
    ]
}

private extension BulkChange {
    /// One of each kind, for what doesn't depend on the label.
    static let allCasesForTest: [BulkChange] = [
        .read(true), .read(false), .star(true), .star(false), .important(true), .important(false),
        .label("L1", true), .label("L1", false), .move("archive"), .destroy,
    ]
}
