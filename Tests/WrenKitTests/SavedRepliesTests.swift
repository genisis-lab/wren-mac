import Foundation
import XCTest
@testable import WrenKit

/// Saved replies: the requests the Mac sends, how the list reads, and a refusal.
final class SavedRepliesTests: XCTestCase {
    func testRequestsAndDecoding() async throws {
        let client = JMAPClient(server: URL(string: "https://mail.test")!, username: "ada@wren.test", password: "wren_app", http: Mock.session)
        nonisolated(unsafe) var seen: [(String, JSON)] = []
        nonisolated(unsafe) var using: JSON = nil
        Mock.handler = { request in
            if request.url?.path == "/jmap/session" {
                return [
                    "apiUrl": "https://mail.test/jmap/api", "downloadUrl": "", "uploadUrl": "", "username": "ada@wren.test",
                    "capabilities": [Capability.core: [:], Capability.mail: [:], Capability.wren: [:]],
                    "accounts": ["u1": ["name": "ada@wren.test", "isPersonal": true, "accountCapabilities": [Capability.mail: [:]]]],
                ]
            }
            let body = try JSONDecoder().decode(JSON.self, from: Mock.body(of: request))
            using = body["using"] ?? nil
            let call = body["methodCalls"]?.array?.first?.array ?? []
            let name = call[0].string ?? ""
            seen.append((name, call[1]))
            if name == "SavedReply/get" {
                return ["methodResponses": [[.string(name), [
                    "accountId": "u1", "state": "s1", "notFound": [],
                    "list": [
                        ["id": "R2", "name": "thanks", "html": "<div>Thanks</div>", "updated": "2027-01-20T09:00:00Z"],
                        ["id": "R1", "name": "Agenda", "html": "<div>Agenda</div>", "updated": "2027-01-21T09:00:00.500Z"],
                    ],
                ], "0"]]]
            }
            if call[1]["create"] != nil { return ["methodResponses": [[.string(name), ["created": ["reply": ["id": "R3"]]], "0"]]] }
            if call[1]["update"] != nil {
                return ["methodResponses": [[.string(name), ["notUpdated": ["R1": ["type": "invalidProperties", "description": "Name is too long"]]], "0"]]]
            }
            return ["methodResponses": [[.string(name), ["destroyed": ["R1"]], "0"]]]
        }
        let list = try await client.savedReplies(account: "u1")
        XCTAssertEqual(list.map(\.id), ["R1", "R2"])
        XCTAssertEqual(list[1].updated, Date(timeIntervalSince1970: 1_800_435_600))
        XCTAssertNotNil(list[0].updated)
        XCTAssertTrue(using.array?.contains(.string(Capability.wren)) == true)
        XCTAssertEqual(seen[0].1["ids"], .null)

        let id = try await client.createSavedReply(name: "Hi", html: "<div>Hi</div>", account: "u1")
        XCTAssertEqual(id, "R3")
        XCTAssertEqual(seen[1].1["create"]?["reply"], ["name": "Hi", "html": "<div>Hi</div>"])

        do {
            try await client.updateSavedReply("R1", name: "New", account: "u1")
            XCTFail("A refusal is thrown")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Name is too long")
        }
        XCTAssertEqual(seen[2].1["update"], ["R1": ["name": "New"]])

        try await client.deleteSavedReply("R1", account: "u1")
        XCTAssertEqual(seen[3].0, "SavedReply/set")
        XCTAssertEqual(seen[3].1["destroy"], ["R1"])
    }
}
