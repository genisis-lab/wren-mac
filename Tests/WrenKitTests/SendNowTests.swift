import Foundation
import XCTest
@testable import WrenKit

/// Send Now during Undo Send, and the Out of Office "contacts only" choice.
final class SendNowTests: XCTestCase {
    private func client() -> JMAPClient {
        JMAPClient(server: URL(string: "https://mail.test")!, username: "ada@wren.test", password: "wren_app", http: Mock.session)
    }

    private static let session = Mock.Reply(status: 200, json: [
        "apiUrl": "https://mail.test/jmap/api", "downloadUrl": "", "uploadUrl": "", "username": "ada@wren.test",
        "capabilities": [Capability.core: [:], Capability.mail: [:], Capability.wren: [:]],
        "accounts": ["u1": ["name": "ada@wren.test", "isPersonal": true, "accountCapabilities": [Capability.mail: [:]]]],
    ])

    func testSendNowAsksTheServer() async throws {
        nonisolated(unsafe) var seen: JSON = .null
        Mock.handler = { request in
            if request.url?.path == "/jmap/session" { return Self.session }
            let body = try JSONDecoder().decode(JSON.self, from: Mock.body(of: request))
            seen = body["methodCalls"]?.array?.first ?? .null
            return Mock.Reply(status: 200, json: ["methodResponses": [["EmailSubmission/sendNow", ["accountId": "u1", "emailId": "M1"], "0"]]])
        }
        try await client().sendNow(emailId: "M1", account: "u1")
        XCTAssertEqual(seen.array?[0].string, "EmailSubmission/sendNow")
        XCTAssertEqual(seen.array?[1]["accountId"]?.string, "u1")
        XCTAssertEqual(seen.array?[1]["emailId"]?.string, "M1")
    }

    func testSendNowErrorSaysWhatTheServerSaid() async throws {
        Mock.handler = { request in
            if request.url?.path == "/jmap/session" { return Self.session }
            return Mock.Reply(status: 200, json: ["methodResponses": [["error", ["type": "invalidArguments", "description": "This message is no longer waiting to send"], "0"]]])
        }
        do {
            try await client().sendNow(emailId: "M1", account: "u1")
            XCTFail("should throw")
        } catch {
            XCTAssertEqual(error.localizedDescription, "This message is no longer waiting to send")
        }
    }

    func testContactsOnlyReadsAndPatches() throws {
        let newer = try (["isEnabled": true, "contactsOnly": true] as JSON).decode(VacationResponse.self)
        XCTAssertEqual(newer.contactsOnly, true)
        let older = try (["isEnabled": true] as JSON).decode(VacationResponse.self)
        XCTAssertNil(older.contactsOnly)
        var changed = older
        changed.contactsOnly = true
        XCTAssertEqual(changed.patch(from: older)["contactsOnly"], .bool(true))
        XCTAssertNil(changed.patch(from: changed)["contactsOnly"])
        XCTAssertNil(older.patch(from: newer)["contactsOnly"])
    }
}
