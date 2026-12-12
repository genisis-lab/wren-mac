import Foundation
import XCTest
@testable import WrenKit

final class PersonalOutboxTests: XCTestCase {
    struct Waiting: Codable, Equatable, Identifiable {
        var id: Int
        var subject: String
    }

    func testSaveFailsWhenStorageIsUnavailable() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        // A file instead of a directory blocks both SQLite and the fallback, even when tests run as root.
        try Data().write(to: path)
        defer { try? FileManager.default.removeItem(at: path) }
        let sends = KeptList<Waiting>("outbox", in: path, legacyFile: "Outbox.json")
        XCTAssertFalse(sends.save([Waiting(id: 1, subject: "Keep this draft open")]))
    }

    func testFallbackCannotReplaceANewerQueueOnRestart() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let sends = KeptList<Waiting>("outbox", in: folder, legacyFile: "Outbox.json")
        let file = folder.appendingPathComponent("Outbox.json")
        try JSONEncoder().encode([Waiting(id: 1, subject: "Old")]).write(to: file)
        let current = [Waiting(id: 2, subject: "New")]
        XCTAssertTrue(sends.save(current))
        XCTAssertEqual(try sends.read(), current)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        try Data("damaged".utf8).write(to: file)
        XCTAssertThrowsError(try sends.read())
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }

    func testOutboxJobTargetsItsOwnSubmission() throws {
        let response: JSON = [
            "accountId": "u1", "next": "S22", "list": [[
                "id": "S22", "emailId": "M4T1C88", "threadId": "T1C88", "status": "queued",
                "subject": "Quarterly report", "sender": "me@example.test", "canStop": true,
                "nextAttempt": "2027-02-01T17:30:00Z", "recurrence": "monthly", "error": nil,
            ]],
        ]
        let page = try response.decode(OutboxPage.self)
        XCTAssertEqual(page.next, "S22")
        let item = try XCTUnwrap(page.list.first)
        XCTAssertEqual(item.submission.id, "S22")
        XCTAssertEqual(item.submission.emailId, "M4T1C88")
        XCTAssertEqual(item.submission.threadId, "T1C88")
        XCTAssertEqual(item.submission.recurrence, "monthly")
        XCTAssertTrue(item.submission.isPending)
    }
}
