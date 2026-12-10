import Foundation
import XCTest
@testable import WrenKit

final class MboxTests: XCTestCase {
    func testWritingAndSplittingRoundTrip() {
        let one = Data("Subject: a\r\n\r\nHello\r\nFrom here on\r\n>From quoted\r\n".utf8)
        let two = Data("Subject: b\n\nBye\n".utf8)
        let file = Mbox.entry(raw: one, sender: "ada@wren.test", date: Date(timeIntervalSince1970: 0)) + Mbox.entry(raw: two, sender: "", date: Date(timeIntervalSince1970: 60))
        let text = String(decoding: file, as: UTF8.self)
        // As the web's export writes it: asctime in UTC, LF line ends, mboxrd quoting.
        XCTAssertTrue(text.hasPrefix("From ada@wren.test Thu Jan  1 00:00:00 1970\nSubject: a\n\nHello"))
        XCTAssertTrue(text.contains("\nFrom MAILER-DAEMON Thu Jan  1 00:01:00 1970\n"))
        XCTAssertTrue(text.contains("\n>From here on\n"))
        XCTAssertTrue(text.contains("\n>>From quoted\n"))
        XCTAssertFalse(text.contains("\r"))
        XCTAssertEqual(Mbox.split(file), [Data("Subject: a\n\nHello\nFrom here on\n>From quoted\n".utf8), two])
        XCTAssertEqual(Mbox.asctime(Date(timeIntervalSince1970: 1_793_700_000)), "Tue Nov  3 10:00:00 2026")
    }

    func testSplitsLikeTheWeb() {
        // CRLF files lose the blank line before the next "From " too; quoting inside a message is undone.
        let crlf = Data("From a@b Mon Jan  1 00:00:00 2024\r\nSubject: x\r\n\r\n>From me\r\n\r\nFrom c@d Mon Jan  1 00:00:00 2024\r\nSubject: y\r\n\r\nz\r\n".utf8)
        XCTAssertEqual(Mbox.split(crlf), [Data("Subject: x\r\n\r\nFrom me\r\n".utf8), Data("Subject: y\r\n\r\nz\r\n".utf8)])
        // An .eml is one message; a file that is neither has none.
        let eml = Data("Subject: one\n\nbody\nFrom here\n".utf8)
        XCTAssertEqual(Mbox.ranges(in: eml), [0 ..< eml.count])
        XCTAssertEqual(Mbox.ranges(in: Data("%PDF-1.7\n...".utf8)), [])
        XCTAssertEqual(Mbox.ranges(in: Data()), [])
        // Ranges and messages work on a slice of a bigger buffer as well.
        let big = Data("xxFrom a@b x\nm\n".utf8).dropFirst(2)
        XCTAssertEqual(Mbox.split(big), [Data("m\n".utf8)])
    }

    func testHeadersSayFolderLabelsAndFlags() {
        let unread = Mbox.describe(Data("X-Gmail-Labels: Inbox,Unread,\"Work, 2024\",Category Updates,Opened\nDate: Tue, 3 Nov 2026 10:00:00 +0000\n\nx".utf8))
        XCTAssertEqual(unread.keywords, [:])
        XCTAssertEqual(unread.receivedAt, Date(timeIntervalSince1970: 1_793_700_000))
        XCTAssertEqual(unread.folder, "inbox")
        XCTAssertEqual(unread.labels, ["Work, 2024"])
        let starred = Mbox.describe(Data("X-Gmail-Labels: Sent,Starred,Important,Reisen über Land\n\nx".utf8))
        XCTAssertEqual(starred.keywords, ["$seen": true, "$flagged": true, "$important": true])
        XCTAssertEqual(starred.folder, "sent")
        XCTAssertEqual(starred.labels, ["Reisen über Land"])
        XCTAssertEqual(Mbox.describe(Data("X-Gmail-Labels: Trash,Inbox\n\nx".utf8)).folder, "trash")
        XCTAssertEqual(Mbox.describe(Data("X-Gmail-Labels: Archived\n\nx".utf8)).folder, "archive")
        XCTAssertTrue(Mbox.describe(Data("X-Gmail-Labels: Chat\n\nx".utf8)).skipped)
        // Without Gmail's or Wren's headers the file doesn't say where it goes.
        let plain = Mbox.describe(Data("Subject: x\n\nx".utf8))
        XCTAssertEqual(plain.keywords, ["$seen": true])
        XCTAssertNil(plain.folder)
        XCTAssertEqual(plain.labels, [])
        let wren = Mbox.describe(Data("X-Wren-Folder: spam\nX-Wren-Flags: starred\nX-Wren-Labels: Bills, \"Work, 2024\"\n\nx".utf8))
        XCTAssertEqual(wren.keywords, ["$flagged": true])
        XCTAssertEqual(wren.folder, "spam")
        XCTAssertEqual(wren.labels, ["Bills", "Work, 2024"])
        XCTAssertEqual(Mbox.describe(Data("X-Wren-Folder: elsewhere\n\nx".utf8)).folder, "archive")
        XCTAssertTrue(Mbox.describe(Data("X-Wren-Folder: drafts\n\nx".utf8)).skipped)
        XCTAssertEqual(Mbox.splitLabels("Inbox,\"Work, 2024\""), ["Inbox", "Work, 2024"])
    }

    func testCRLFHeadersAreRead() {
        // Google Takeout writes CRLF line ends: each header is its own line, also when the message isn't LF.
        let message = Mbox.describe(Data("X-Gmail-Labels: Inbox,Unread,Bills\r\nDate: Tue, 3 Nov 2026 10:00:00 +0000\r\n\r\nx".utf8))
        XCTAssertEqual(message.folder, "inbox")
        XCTAssertEqual(message.labels, ["Bills"])
        XCTAssertEqual(message.keywords, [:])
        XCTAssertEqual(message.receivedAt, Date(timeIntervalSince1970: 1_793_700_000))
    }

    func testFilesAreReadWithoutLoadingThem() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Mail.mbox")
        let file = Mbox.entry(raw: Data("Subject: a\n\nx\n".utf8), sender: "a@b", date: Date()) + Mbox.entry(raw: Data("Subject: b\n\ny\n".utf8), sender: "a@b", date: Date())
        try file.write(to: url)
        XCTAssertEqual(try Mbox.ranges(ofFile: url), Mbox.ranges(in: file))
        XCTAssertEqual(try Mbox.ranges(ofFile: url).count, 2)
        try Data().write(to: url)
        XCTAssertEqual(try Mbox.ranges(ofFile: url), [])
        XCTAssertThrowsError(try Mbox.ranges(ofFile: folder.appendingPathComponent("missing")))
    }

    func testWrenHeadersReplaceOldOnes() {
        let raw = Data("X-Wren-Folder: inbox\r\nX-Wren-Labels: Old,\r\n Folded\r\nSubject: s\r\nx-wren-flags: seen\r\n\r\nX-Wren-Folder: in the body stays\r\n".utf8)
        let tagged = Mbox.withWrenHeaders(raw, folder: "archive", keywords: ["$seen": true, "$flagged": true], labels: ["A, B", "C"])
        XCTAssertEqual(String(decoding: tagged, as: UTF8.self), "X-Wren-Folder: archive\nX-Wren-Flags: seen starred\nX-Wren-Labels: \"A, B\", C\nSubject: s\r\n\r\nX-Wren-Folder: in the body stays\r\n")
        let back = Mbox.describe(Mbox.split(Mbox.entry(raw: tagged, sender: "a@b", date: Date()))[0])
        XCTAssertEqual(back.folder, "archive")
        XCTAssertEqual(back.labels, ["A, B", "C"])
        XCTAssertEqual(back.keywords, ["$seen": true, "$flagged": true])
    }

    private func client() -> JMAPClient {
        JMAPClient(server: URL(string: "https://mail.test")!, username: "ada@wren.test", password: "wren_app", http: Mock.session)
    }

    private static func session() -> Mock.Reply {
        Mock.Reply(status: 200, json: [
            "apiUrl": "https://mail.test/jmap/api", "downloadUrl": "https://mail.test/jmap/download/{accountId}/{blobId}/{name}",
            "uploadUrl": "https://mail.test/jmap/upload/{accountId}", "username": "ada@wren.test",
            "capabilities": [Capability.core: [:], Capability.mail: [:]], "accounts": ["u1": ["name": "ada@wren.test", "isPersonal": true, "accountCapabilities": [Capability.mail: [:]]]],
        ])
    }

    func testImportRequest() async throws {
        nonisolated(unsafe) var request: JSON = .null
        Mock.handler = { r in
            switch r.url?.path {
            case "/jmap/session":
                return Self.session()
            case "/jmap/upload/u1":
                // Uploads run side by side, so each blob is named after its message's last line.
                let body = String(decoding: Mock.body(of: r), as: UTF8.self)
                return Mock.Reply(status: 200, json: ["blobId": .string("B-" + (body.split(separator: "\n").last.map(String.init) ?? "")), "type": "message/rfc822", "size": 5])
            default:
                request = try JSONDecoder().decode(JSON.self, from: Mock.body(of: r))
                return Mock.Reply(status: 200, json: ["methodResponses": [["Email/import", [
                    "created": ["m0": ["id": "E1"]],
                    "notCreated": ["m1": ["type": "alreadyExists"], "m2": ["type": "overQuota", "description": "Storage full"]],
                ], "0"]]])
            }
        }
        var one = Mbox.describe(Data("Date: Tue, 3 Nov 2026 10:00:00 +0000\n\nx".utf8))
        one.mailboxIds = ["archive"]
        var two = Mbox.describe(Data("X-Gmail-Labels: Inbox,Unread,Work\n\ny".utf8))
        two.mailboxIds = ["inbox", "L7"]
        var three = Mbox.describe(Data("Subject: z\n\nz".utf8))
        three.mailboxIds = ["inbox"]
        let batch = try await client().importMessages([one, two, three], account: "u1")
        XCTAssertEqual(batch, ImportBatch(imported: 1, skipped: 1, failed: 1, errors: ["Storage full"], overQuota: true))
        let call = request["methodCalls"]?.array?[0].array
        XCTAssertEqual(call?[0].string, "Email/import")
        XCTAssertEqual(call?[1]["emails"]?["m0"], ["blobId": "B-x", "mailboxIds": ["archive": true], "keywords": ["$seen": true], "receivedAt": "2026-11-03T10:00:00Z"])
        XCTAssertEqual(call?[1]["emails"]?["m1"], ["blobId": "B-y", "mailboxIds": ["inbox": true, "L7": true], "keywords": [:]])
        XCTAssertEqual(call?[1]["emails"]?["m2"]?["blobId"], "B-z")
    }

    func testExportPagesEverythingWithMailboxes() async throws {
        nonisolated(unsafe) var query: JSON = .null
        Mock.handler = { r in
            switch r.url?.path {
            case "/jmap/session":
                return Self.session()
            case let path? where path.hasPrefix("/jmap/download/u1/"):
                return Mock.Reply(status: 200, json: .null, raw: Data("raw \(path.split(separator: "/")[3])".utf8))
            default:
                query = try JSONDecoder().decode(JSON.self, from: Mock.body(of: r))
                return Mock.Reply(status: 200, json: ["methodResponses": [
                    ["Email/query", ["ids": ["E2", "E1"], "total": 2, "position": 0], "0"],
                    ["Email/get", ["list": [
                        ["id": "E1", "blobId": "R1", "receivedAt": "2026-11-03T10:00:00Z", "keywords": ["$seen": true], "from": [["email": "a@b.test"]], "mailboxIds": ["inbox": true, "L2": true]],
                        ["id": "E2", "blobId": "R2", "receivedAt": "2026-11-01T10:00:00Z", "keywords": [:], "from": nil, "mailboxIds": ["junk": true]],
                    ]], "1"],
                ]])
            }
        }
        let page = try await client().exportPage(mailbox: nil, account: "u1", position: 0)
        let calls = query["methodCalls"]?.array ?? []
        XCTAssertNil(calls.first?.array?[1]["filter"])
        XCTAssertEqual(calls.first?.array?[1]["sort"], [["property": "receivedAt", "isAscending": true]])
        XCTAssertEqual(page.total, 2)
        XCTAssertEqual(page.items.map(\.id), ["E2", "E1"])
        XCTAssertEqual(page.items[1].mailboxIds, ["L2", "inbox"])
        XCTAssertEqual(page.items[1].keywords, ["$seen": true])
        XCTAssertEqual(page.items[1].from, "a@b.test")
        XCTAssertEqual(page.items[1].receivedAt, Date(timeIntervalSince1970: 1_793_700_000))
        _ = try await client().exportPage(mailbox: "trash", account: "u1", position: 50)
        let second = query["methodCalls"]?.array?.first?.array?[1]
        XCTAssertEqual(second?["filter"], ["inMailbox": "trash"])
        XCTAssertEqual(second?["position"], 50)
        let raws = try await client().rawMessages(["R1", "R2", "R3"], account: "u1")
        XCTAssertEqual(raws.map { String(decoding: $0, as: UTF8.self) }, ["raw R1", "raw R2", "raw R3"])
    }
}
