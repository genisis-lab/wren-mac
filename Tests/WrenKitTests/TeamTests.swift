import Foundation
import XCTest
@testable import WrenKit

final class TeamTests: XCTestCase {
    private static let session = Mock.Reply(status: 200, json: [
        "apiUrl": "https://mail.test/jmap/api", "downloadUrl": "", "uploadUrl": "", "username": "ada@wren.test",
        "capabilities": [Capability.core: [:], Capability.mail: [:], Capability.wren: [:]],
        "accounts": [
            "u1": ["name": "ada@wren.test", "isPersonal": true, "accountCapabilities": [Capability.mail: [:]]],
            "u2": ["name": "team@wren.test", "isPersonal": false, "accountCapabilities": [Capability.mail: [:], Capability.wren: ["canSend": true, "features": ["team"]]]],
        ],
    ])

    func testTeamRequestsAndNotes() async throws {
        let client = JMAPClient(server: URL(string: "https://mail.test")!, username: "ada@wren.test", password: "wren_app", http: Mock.session)
        let team: JSON = [
            "accountId": "u2", "threadId": "T5C1", "me": 1, "assignedTo": 1, "resolved": false,
            "members": [["id": 1, "name": "Ada", "email": "ada@wren.test"]],
            "notes": [["id": 2, "text": "Handle this", "author": "Ada", "createdAt": 1800000000000]], "olderNotes": false,
        ]
        nonisolated(unsafe) var sent: JSON?
        Mock.handler = { request in
            if request.url?.path == "/jmap/session" { return Self.session }
            let body = try JSONDecoder().decode(JSON.self, from: Mock.body(of: request))
            sent = body["methodCalls"]?.array?.first
            return Mock.Reply(status: 200, json: ["methodResponses": [[sent?.array?[0] ?? .null, team, "0"]]])
        }
        XCTAssertFalse(Feature.listProperties([]).contains("teamLabel"))
        XCTAssertTrue(Feature.listProperties([Feature.team]).contains("teamLabel"))
        let found = try await client.team(thread: "T5C1", account: "u2")
        XCTAssertEqual(sent?.array?[0], .string("Team/get"))
        XCTAssertEqual(found.assignedTo, 1)
        XCTAssertEqual(found.notes.first?.date, Date(timeIntervalSince1970: 1_800_000_000))
        let changes: [(TeamChange, JSON)] = [
            (.assign(1), ["type": "assign", "memberId": 1]),
            (.assign(nil), ["type": "assign", "memberId": .null]),
            (.resolve(true), ["type": "resolve", "resolved": true]),
            (.note("Handle this"), ["type": "note", "text": "Handle this"]),
        ]
        for (change, expected) in changes {
            _ = try await client.team(thread: "T5C1", account: "u2", change: change)
            XCTAssertEqual(sent?.array?[0], .string("Team/update"))
            XCTAssertEqual(sent?.array?[1], ["accountId": "u2", "threadId": "T5C1", "change": expected])
        }
    }

    func testReopenedReplyPreservesParentAndRequiresExplicitConfirmation() async throws {
        let saved = Email(id: "D1", threadId: "T1", mailboxIds: ["drafts": true], keywords: ["$draft": true],
                          inReplyTo: ["parent@wren.test"], references: ["parent@wren.test"])
        let reopened = Draft.editing(saved, account: "u2", identities: [])
        XCTAssertEqual(reopened.inReplyTo, saved.inReplyTo)
        XCTAssertEqual(reopened.references, saved.references)
        let client = JMAPClient(server: URL(string: "https://mail.test")!, username: "ada@wren.test", password: "wren_app", http: Mock.session)
        Mock.handler = { request in
            if request.url?.path == "/jmap/session" { return Self.session }
            let body = try JSONDecoder().decode(JSON.self, from: Mock.body(of: request))
            let args = body["methodCalls"]?.array?.first?.array?[1]
            let confirmed = args?["create"]?["send"]?["confirmTeamReply"]?.bool == true
            let result: JSON = confirmed
                ? ["created": ["send": ["id": "S1"]]]
                : ["notCreated": ["send": ["type": "teamReply", "description": "Bob replied."]]]
            return Mock.Reply(status: 200, json: ["methodResponses": [["EmailSubmission/set", result, "0"]]])
        }
        let identity = Identity(id: "I1", name: "Team", email: "team@wren.test")
        do {
            try await client.submit(emailId: "D1", account: "u2", identity: identity, recipients: [], draftsMailbox: "drafts", sentMailbox: "sent")
            XCTFail("A duplicate reply should need confirmation")
        } catch JMAPError.notSaved("teamReply", let detail) {
            XCTAssertEqual(detail, "Bob replied.")
        }
        let sent = try await client.submit(emailId: "D1", account: "u2", identity: identity, recipients: [], draftsMailbox: "drafts", sentMailbox: "sent", confirmTeamReply: true)
        XCTAssertEqual(sent.id, "S1")
    }
}
