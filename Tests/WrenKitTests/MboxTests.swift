import Foundation
import XCTest
@testable import WrenKit

final class MboxTests: XCTestCase {
    func testWritingAndSplittingRoundTrip() {
        let one = Data("Subject: a\r\n\r\nHello\r\nFrom here on\r\n>From quoted\r\n".utf8)
        let two = Data("Subject: b\n\nBye\n".utf8)
        let file = Mbox.entry(raw: one, sender: "ada@wren.test", date: Date(timeIntervalSince1970: 0)) + Mbox.entry(raw: two, sender: "", date: Date(timeIntervalSince1970: 60))
        let text = String(decoding: file, as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("From ada@wren.test Thu Jan 1 00:00:00 1970\n"))
        XCTAssertTrue(text.contains(">From here on"))
        XCTAssertTrue(text.contains(">>From quoted"))
        XCTAssertEqual(Mbox.split(file), [one, two])
    }

    func testLabelsBecomeKeywords() {
        let unread = Mbox.describe(Data("X-Gmail-Labels: Inbox,Unread,\"Work, 2024\"\nDate: Tue, 3 Nov 2026 10:00:00 +0000\n\nx".utf8))
        XCTAssertEqual(unread.keywords, [:])
        XCTAssertEqual(unread.receivedAt, Date(timeIntervalSince1970: 1_793_700_000))
        let starred = Mbox.describe(Data("X-Gmail-Labels: Inbox,Starred,Important\n\nx".utf8))
        XCTAssertEqual(starred.keywords, ["$seen": true, "$flagged": true, "$important": true])
        XCTAssertTrue(Mbox.describe(Data("X-Gmail-Labels: Chat\n\nx".utf8)).skipped)
        XCTAssertEqual(Mbox.describe(Data("Subject: x\n\nx".utf8)).keywords, ["$seen": true])
        let wren = Mbox.describe(Data("X-Wren-Folder: inbox\nX-Wren-Flags: starred\n\nx".utf8))
        XCTAssertEqual(wren.keywords, ["$flagged": true])
        XCTAssertEqual(Mbox.splitLabels("Inbox,\"Work, 2024\""), ["Inbox", "Work, 2024"])
    }

    func testImportRequest() async throws {
        let client = JMAPClient(server: URL(string: "https://mail.test")!, username: "ada@wren.test", password: "wren_app", http: Mock.session)
        nonisolated(unsafe) var request: JSON = .null
        nonisolated(unsafe) var uploads = 0
        Mock.handler = { r in
            switch r.url?.path {
            case "/jmap/session":
                return Mock.Reply(status: 200, json: [
                    "apiUrl": "https://mail.test/jmap/api", "downloadUrl": "", "uploadUrl": "https://mail.test/jmap/upload/{accountId}", "username": "ada@wren.test",
                    "capabilities": [Capability.core: [:], Capability.mail: [:]], "accounts": ["u1": ["name": "ada@wren.test", "isPersonal": true, "accountCapabilities": [Capability.mail: [:]]]],
                ])
            case "/jmap/upload/u1":
                uploads += 1
                return Mock.Reply(status: 200, json: ["blobId": .string("B\(uploads)"), "type": "message/rfc822", "size": 5])
            default:
                request = try JSONDecoder().decode(JSON.self, from: Mock.body(of: r))
                return Mock.Reply(status: 200, json: ["methodResponses": [["Email/import", [
                    "created": ["m0": ["id": "E1"]],
                    "notCreated": ["m1": ["type": "alreadyExists"], "m2": ["type": "overQuota", "description": "Storage full"]],
                ], "0"]]])
            }
        }
        let one = Mbox.describe(Data("Date: Tue, 3 Nov 2026 10:00:00 +0000\n\nx".utf8))
        let two = Mbox.describe(Data("X-Gmail-Labels: Unread\n\ny".utf8))
        let batch = try await client.importMessages([one, two, two], into: "archive", account: "u1")
        XCTAssertEqual(batch, ImportBatch(imported: 1, skipped: 1, failed: 1, errors: ["Storage full"], overQuota: true))
        let call = request["methodCalls"]?.array?[0].array
        XCTAssertEqual(call?[0].string, "Email/import")
        XCTAssertEqual(call?[1]["emails"]?["m0"], ["blobId": "B1", "mailboxIds": ["archive": true], "keywords": ["$seen": true], "receivedAt": "2026-11-03T10:00:00Z"])
        XCTAssertEqual(call?[1]["emails"]?["m1"], ["blobId": "B2", "mailboxIds": ["archive": true], "keywords": [:]])
    }
}
