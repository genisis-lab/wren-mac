import Foundation
import XCTest
@testable import WrenKit

/// The Inbox's tabs (unread counts, Move to Tab) and the list filter for them and for nudged mail.
final class InboxTabsTests: XCTestCase {
    private func client() -> JMAPClient {
        JMAPClient(server: URL(string: "https://mail.test")!, username: "ada@wren.test", password: "wren_app", http: Mock.session)
    }

    private static let session = Mock.Reply(status: 200, json: [
        "apiUrl": "https://mail.test/jmap/api", "downloadUrl": "", "uploadUrl": "", "username": "ada@wren.test",
        "capabilities": [Capability.core: [:], Capability.mail: [:], Capability.wren: [:]],
        "accounts": ["u1": ["name": "ada@wren.test", "isPersonal": true, "accountCapabilities": [Capability.mail: [:], Capability.wren: ["canSend": true, "features": ["categories", "nudges"]]]]],
    ])

    func testUnreadCountsAskOnceForAllTabs() async throws {
        nonisolated(unsafe) var calls: [JSON] = []
        Mock.handler = { request in
            if request.url?.path == "/jmap/session" { return Self.session }
            let body = try JSONDecoder().decode(JSON.self, from: Mock.body(of: request))
            calls = body["methodCalls"]?.array ?? []
            let totals = [4, 0, 12]
            let responses = calls.enumerated().map { i, c in JSON.array(["Email/query", ["ids": [], "total": .number(Double(totals[i]))], c.array?[2] ?? "0"]) }
            return Mock.Reply(status: 200, json: ["methodResponses": .array(responses)])
        }
        let counts = try await client().unreadCounts(account: "u1", inbox: "inbox1")
        XCTAssertEqual(counts, [.primary: 4, .updates: 0, .promotions: 12])
        XCTAssertEqual(calls.count, 3)
        XCTAssertEqual(calls[1].array?[1]["filter"], ["inMailbox": "inbox1", "category": "updates", "notKeyword": "$seen"])
        XCTAssertEqual(calls[1].array?[1]["limit"]?.int, 0)
        XCTAssertEqual(calls[1].array?[1]["collapseThreads"], true)
    }

    func testMoveToTabSendsThreadAct() async throws {
        nonisolated(unsafe) var call: JSON?
        Mock.handler = { request in
            if request.url?.path == "/jmap/session" { return Self.session }
            let body = try JSONDecoder().decode(JSON.self, from: Mock.body(of: request))
            call = body["methodCalls"]?.array?.first
            return Mock.Reply(status: 200, json: ["methodResponses": [["Thread/act", ["accountId": "u1", "changed": 2], "0"]]])
        }
        try await client().moveToTab(.promotions, threads: ["T1", "T2"], account: "u1")
        XCTAssertEqual(call?.array?[0].string, "Thread/act")
        XCTAssertEqual(call?.array?[1]["threadIds"], ["T1", "T2"])
        XCTAssertEqual(call?.array?[1]["action"], ["type": "category", "category": "promotions"])
    }

    func testListFilterWithATabAndNudges() {
        XCTAssertEqual(JMAPClient.listFilter(mailbox: "i", category: "updates"), ["inMailbox": "i", "category": "updates"])
        XCTAssertEqual(
            JMAPClient.listFilter(mailbox: "i", category: "primary", nudged: true),
            ["operator": "OR", "conditions": [["inMailbox": "i", "category": "primary"], ["nudged": true]]]
        )
        XCTAssertEqual(
            JMAPClient.listFilter(mailbox: "i", unreadOnly: true, nudged: true),
            ["operator": "OR", "conditions": [["inMailbox": "i", "notKeyword": "$seen"], ["nudged": true, "notKeyword": "$seen"]]]
        )
        // Nothing to nudge outside one mailbox.
        XCTAssertEqual(JMAPClient.listFilter(mailbox: nil, nudged: true), [:])
    }
}
