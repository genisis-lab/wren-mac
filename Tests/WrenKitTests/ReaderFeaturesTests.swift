import XCTest
@testable import WrenKit

final class ReaderFeaturesTests: XCTestCase {
    private func invite(_ extra: [String: JSON] = [:]) throws -> Invite {
        var base: [String: JSON] = [
            "method": "REQUEST", "summary": "Planning, weekly", "start": "2026-12-16T17:00:00Z", "end": "2026-12-16T17:30:00Z",
            "allDay": false, "status": "CONFIRMED", "uid": "u1", "url": "https://meet.example.com/x",
            "organizer": ["email": "maya@example.com", "name": "Maya Chen"],
            "attendees": [
                ["email": "maya@example.com", "name": "Maya Chen", "status": "ACCEPTED"],
                ["email": "ada@wren.test", "name": nil, "status": "NEEDS-ACTION"],
                ["email": "bo@example.com", "name": "bo@example.com", "status": "DECLINED"],
            ],
            "me": ["email": "ada@wren.test", "status": "NEEDS-ACTION"],
        ]
        for (k, v) in extra { base[k] = v }
        return try JSON.object(base).decode(Invite.self)
    }

    func testGuestSummaryAndMarks() throws {
        let i = try invite()
        XCTAssertEqual(i.guestSummary, "3 guests · 1 going")
        XCTAssertEqual(i.otherGuests.count, 2)
        XCTAssertEqual(i.mark(i.otherGuests[0]), .going)
        XCTAssertEqual(i.mark(i.otherGuests[1]), .notGoing)
        XCTAssertTrue(i.isOrganizer(i.otherGuests[0]))
        XCTAssertEqual(i.label(i.otherGuests[1]), "bo@example.com")
        XCTAssertNil(try invite(["attendees": [["email": "ada@wren.test", "name": nil, "status": nil]]]).guestSummary)
    }

    func testJoinAndCalendarOffers() throws {
        XCTAssertNotNil(try invite().joinURL)
        XCTAssertNil(try invite(["method": "CANCEL"]).joinURL)
        XCTAssertNil(try invite(["url": "http://insecure.example.com"]).joinURL)
        XCTAssertTrue(try invite().canAddToCalendar)
        XCTAssertFalse(try invite(["status": "CANCELLED"]).canAddToCalendar)
        XCTAssertFalse(try invite(["start": nil]).canAddToCalendar)
    }

    func testIcsIsPublishWithoutAttendees() throws {
        let ics = try invite().icsFile(now: Date(timeIntervalSince1970: 0))
        XCTAssertTrue(ics.hasPrefix("BEGIN:VCALENDAR\r\nPRODID:-//Wren//Mail//EN\r\nVERSION:2.0\r\nMETHOD:PUBLISH\r\n"))
        XCTAssertTrue(ics.hasSuffix("END:VEVENT\r\nEND:VCALENDAR\r\n"))
        XCTAssertFalse(ics.contains("ATTENDEE"))
        XCTAssertTrue(ics.contains("DTSTART:20261216T170000Z\r\n"))
        XCTAssertTrue(ics.contains("SUMMARY:Planning\\, weekly\r\n"))
        XCTAssertTrue(ics.contains("ORGANIZER;CN=\"Maya Chen\":mailto:maya@example.com\r\n"))
    }

    func testIcsAllDayUsesDates() throws {
        let ics = try invite(["allDay": true, "start": "2026-12-16T00:00:00Z", "end": "2026-12-17T00:00:00Z"]).icsFile()
        XCTAssertTrue(ics.contains("DTSTART;VALUE=DATE:20261216\r\n"))
        XCTAssertTrue(ics.contains("DTEND;VALUE=DATE:20261217\r\n"))
    }

    func testFoldingKeepsLinesWithin75OctetsAndCharactersWhole() {
        let long = "DESCRIPTION:" + String(repeating: "é", count: 80)
        let folded = Invite.fold(long)
        let lines = folded.components(separatedBy: "\r\n")
        XCTAssertGreaterThan(lines.count, 1)
        for line in lines { XCTAssertLessThanOrEqual(line.utf8.count, 75) }
        XCTAssertEqual(lines.dropFirst().allSatisfy { $0.hasPrefix(" ") }, true)
        XCTAssertEqual(lines.enumerated().map { $0.offset == 0 ? $0.element : String($0.element.dropFirst()) }.joined(), long)
        XCTAssertEqual(Invite.fold("short"), "short")
    }

    func testOrganizerTimeOnlyWhenZoneDiffers() throws {
        let here = TimeZone(identifier: "America/Los_Angeles")!
        let berlin = try invite(["timeZone": "Europe/Berlin"])
        let text = try XCTUnwrap(berlin.organizerTime(here: here, locale: Locale(identifier: "en_US")))
        XCTAssertTrue(text.hasSuffix("for the organizer (Europe/Berlin)"), text)
        XCTAssertNil(try invite(["timeZone": "America/Los_Angeles"]).organizerTime(here: here))
        XCTAssertNil(try invite(["timeZone": "UTC"]).organizerTime(here: here))
        XCTAssertNil(try invite(["timeZone": "Europe/Berlin", "allDay": true]).organizerTime(here: here))
        XCTAssertTrue(try XCTUnwrap(try invite(["timeZone": "America/New_York"]).organizerTime(here: TimeZone(identifier: "UTC")!, locale: Locale(identifier: "en_US"))).contains("(America/New York)"))
    }

    // MARK: Send status

    private func sub(_ id: String, _ email: String, undo: String = "final", at: String = "2026-12-02T10:00:00Z", reply: String = "250 2.0.0 Accepted", delivered: String = "unknown") -> JSON {
        ["id": .string(id), "emailId": .string(email), "undoStatus": .string(undo), "sendAt": .string(at),
         "deliveryStatus": ["a@example.com": ["smtpReply": .string(reply), "delivered": .string(delivered)]]]
    }

    func testSendStatusKinds() {
        let now = ISO8601DateFormatter().date(from: "2026-12-02T10:00:00Z")!
        let r = SendStatus.statuses(from: [
            sub("S1", "E1", reply: "550 5.0.0 Mailbox full", delivered: "no"),
            sub("S2", "E2", undo: "pending", at: "2026-12-03T09:00:00Z", reply: "250 2.0.0 Queued", delivered: "queued"),
            sub("S3", "E3", undo: "pending", at: "2026-12-02T10:00:05Z", reply: "250 2.0.0 Queued", delivered: "queued"),
            sub("S4", "E4", reply: "250 2.0.0 Queued", delivered: "queued"),
            sub("S5", "E5"),
        ], now: now)
        XCTAssertEqual(r["E1"], .failed(reply: "550 5.0.0 Mailbox full"))
        if case .scheduled(let s)? = r["E2"] { XCTAssertEqual(s.id, "S2") } else { XCTFail("E2 should be scheduled") }
        XCTAssertEqual(r["E3"], .sending)
        XCTAssertEqual(r["E4"], .sending)
        XCTAssertNil(r["E5"])
    }

    func testSendStatusSkipsCancelledAndTakesNewest() {
        let now = ISO8601DateFormatter().date(from: "2026-12-02T10:00:00Z")!
        // Newest first: a cancelled one is ignored, and an older one doesn't override the newer.
        let r = SendStatus.statuses(from: [
            sub("S3", "E1", undo: "canceled", delivered: "queued"),
            sub("S2", "E1", delivered: "no"),
            sub("S1", "E1"),
            sub("S4", "E2"),
            sub("S0", "E2", delivered: "no"),
        ], now: now)
        XCTAssertEqual(r["E1"], .failed(reply: "250 2.0.0 Accepted"))
        XCTAssertNil(r["E2"])
    }
}
