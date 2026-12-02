import Foundation
import XCTest
@testable import WrenKit

/// Label colours, and the conversation actions' requests.
final class ThreadActionsTests: XCTestCase {
    private func client() -> JMAPClient {
        JMAPClient(server: URL(string: "https://mail.test")!, username: "ada@wren.test", password: "wren_app", http: Mock.session)
    }

    private static let session = Mock.Reply(status: 200, json: [
        "apiUrl": "https://mail.test/jmap/api", "downloadUrl": "", "uploadUrl": "", "username": "ada@wren.test",
        "capabilities": [Capability.core: [:], Capability.mail: [:], Capability.wren: [:]],
        "accounts": ["u1": ["name": "ada@wren.test", "isPersonal": true, "accountCapabilities": [Capability.mail: [:], Capability.wren: ["canSend": true, "features": ["labelColors", "threadActions"]]]]],
    ])

    private func record(method: String) -> () -> JSON? {
        nonisolated(unsafe) var call: JSON?
        Mock.handler = { request in
            if request.url?.path == "/jmap/session" { return Self.session }
            let body = try JSONDecoder().decode(JSON.self, from: Mock.body(of: request))
            call = body["methodCalls"]?.array?.first
            return Mock.Reply(status: 200, json: ["methodResponses": [[.string(method), ["accountId": "u1", "updated": ["L1": .null], "changed": 1], "0"]]])
        }
        return { call }
    }

    func testSetLabelColorSendsMailboxSetUpdate() async throws {
        let call = record(method: "Mailbox/set")
        try await client().setLabelColor("L1", to: "#3b82f6", account: "u1")
        XCTAssertEqual(call()?.array?[0].string, "Mailbox/set")
        XCTAssertEqual(call()?.array?[1]["update"], ["L1": ["color": "#3b82f6"]])
    }

    func testActionsSendThreadAct() async throws {
        let cases: [(ThreadAction, JSON)] = [
            (.mute, ["type": "mute"]), (.unmute, ["type": "unmute"]),
            (.merge, ["type": "merge"]), (.cancelFollowUp, ["type": "cancelFollowUp"]),
            (.followUp(Date(timeIntervalSince1970: 1_800_000_000)), ["type": "followUp", "at": "2027-01-15T08:00:00Z"]),
        ]
        for (action, expected) in cases {
            let call = record(method: "Thread/act")
            try await client().threadAct(action, threads: ["T1", "T2"], account: "u1")
            XCTAssertEqual(call()?.array?[0].string, "Thread/act")
            XCTAssertEqual(call()?.array?[1]["threadIds"], ["T1", "T2"])
            XCTAssertEqual(call()?.array?[1]["action"], expected)
        }
    }

    func testFollowUpChoicesAreAtEightLocal() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let choices = FollowUpTime.choices(now: now, calendar: calendar)
        XCTAssertEqual(choices.map(\.title), ["Tomorrow", "In 3 Days", "In a Week"])
        let first = calendar.dateComponents([.day, .hour, .minute], from: choices[0].date)
        XCTAssertEqual(first.hour, 8)
        XCTAssertEqual(first.minute, 0)
        XCTAssertEqual(calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: choices[2].date).day, 7)
    }

    func testLabelColors() {
        XCTAssertEqual(LabelColor.all.count, 10)
        XCTAssertEqual(LabelColor.all[6].name, "Blue")
        XCTAssertEqual(LabelColor.rgb("#ff0000")?.r, 1)
        XCTAssertNil(LabelColor.rgb("red"))
    }
}
