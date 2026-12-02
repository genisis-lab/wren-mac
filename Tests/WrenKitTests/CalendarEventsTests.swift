import Foundation
import XCTest
@testable import WrenKit

/// The calendar: events read and saved over Wren's CalendarEvent methods, and a month laid out in weeks.
final class CalendarEventsTests: XCTestCase {
    private static func client() -> JMAPClient {
        JMAPClient(server: URL(string: "https://mail.test")!, username: "ada@wren.test", password: "wren_app", http: Mock.session)
    }

    private static let session: Mock.Reply = [
        "apiUrl": "https://mail.test/jmap/api", "downloadUrl": "", "uploadUrl": "", "username": "ada@wren.test",
        "capabilities": [Capability.core: [:], Capability.mail: [:], Capability.wren: [:]],
        "accounts": ["u1": ["name": "ada@wren.test", "isPersonal": true, "accountCapabilities": [Capability.mail: [:], Capability.wren: ["features": ["calendar"]]]]],
    ]

    /// Answers each call with `reply(name, arguments)` and records the calls.
    private static func serve(_ calls: Calls, _ reply: @escaping (String, JSON) -> JSON) {
        Mock.handler = { request in
            if request.url?.path == "/jmap/session" { return session }
            let body = try JSONDecoder().decode(JSON.self, from: Mock.body(of: request))
            var responses: [JSON] = []
            for call in body["methodCalls"]?.array ?? [] {
                let name = call.array?[0].string ?? ""
                calls.list.append((name, call.array?[1] ?? .null))
                let answer = reply(name, call.array?[1] ?? .null)
                let type = answer["type"]?.string
                responses.append([.string(type != nil && answer["list"] == nil ? "error" : name), answer, call.array?[2] ?? "0"])
            }
            return Mock.Reply(status: 200, json: ["methodResponses": .array(responses)])
        }
    }

    final class Calls: @unchecked Sendable { var list: [(String, JSON)] = [] }

    private static let own: JSON = ["id": "12", "title": "Lunch", "start": "2027-03-04T12:00:00Z", "end": "2027-03-04T13:00:00Z", "allDay": false,
                                    "location": "Cafe", "notes": "", "recurring": false, "canEdit": true, "invite": nil]
    private static let invitation: JSON = [
        "id": "i77", "title": "Planning", "start": "2027-03-05T00:00:00Z", "end": "2027-03-06T00:00:00Z", "allDay": true, "location": nil,
        "notes": "Agenda", "recurring": true, "canEdit": false,
        "invite": ["emailId": "M7", "threadId": "T7", "answer": "tentative", "cancelled": false, "canReply": true,
                   "organizer": ["email": "grace@wren.test", "name": "Grace"],
                   "attendees": [["email": "grace@wren.test", "name": "Grace", "status": "ACCEPTED"], ["email": "ada@wren.test", "name": nil, "status": "TENTATIVE"]]],
    ]

    func testReadsEventsAndInvitations() async throws {
        let calls = Calls()
        Self.serve(calls) { name, _ in
            name == "CalendarEvent/query" ? ["ids": ["i77", "12"], "total": 2, "more": true] : ["list": [Self.own, Self.invitation], "notFound": []]
        }
        let after = Date(timeIntervalSince1970: 1_803_000_000)
        let found = try await Self.client().calendarEvents(after: after, before: after.addingTimeInterval(42 * 86_400), account: "u1")
        XCTAssertEqual(calls.list.map(\.0), ["CalendarEvent/query", "CalendarEvent/get"])
        XCTAssertEqual(calls.list[0].1["accountId"]?.string, "u1")
        XCTAssertEqual(calls.list[0].1["after"]?.string, utcDate(after))
        XCTAssertEqual(calls.list[0].1["before"]?.string, utcDate(after.addingTimeInterval(42 * 86_400)))
        XCTAssertEqual(calls.list[1].1["ids"], ["i77", "12"])
        XCTAssertTrue(found.more)
        // In the order the server gave.
        XCTAssertEqual(found.events.map(\.id), ["i77", "12"])
        let mine = found.events[1]
        XCTAssertEqual(mine.title, "Lunch")
        XCTAssertEqual(mine.start, Date(timeIntervalSince1970: 1_804_161_600))
        XCTAssertTrue(mine.canEdit)
        XCTAssertNil(mine.invite)
        let invite = try XCTUnwrap(found.events[0].invite)
        XCTAssertFalse(found.events[0].canEdit)
        XCTAssertTrue(found.events[0].recurring)
        XCTAssertEqual(invite.emailId, "M7")
        XCTAssertEqual(invite.threadId, "T7")
        XCTAssertEqual(invite.yourAnswer, .tentative)
        XCTAssertTrue(invite.canReply)
        XCTAssertEqual(invite.organizer?.label, "Grace")
        XCTAssertEqual(invite.attendees.map(\.label), ["Grace", "ada@wren.test"])
    }

    func testAnEmptyRangeAsksNoMore() async throws {
        let calls = Calls()
        Self.serve(calls) { _, _ in ["ids": [], "total": 0, "more": false] }
        let found = try await Self.client().calendarEvents(after: .now, before: .now.addingTimeInterval(86_400), account: "u1")
        XCTAssertEqual(found.events, [])
        XCTAssertEqual(calls.list.count, 1)
    }

    func testSavesAndDeletes() async throws {
        let calls = Calls()
        Self.serve(calls) { name, args in
            if args["create"] != nil { return ["created": ["event": ["id": "13", "canEdit": true]]] }
            return ["updated": ["13": nil], "destroyed": ["13"]]
        }
        let start = Date(timeIntervalSince1970: 1_804_161_600)
        let fields = CalendarEventFields(title: "Call", start: start, end: start.addingTimeInterval(3600), location: "Zoom", notes: "Bring notes")
        let made = try await Self.client().createCalendarEvent(fields, account: "u1")
        XCTAssertEqual(made.id, "13")
        XCTAssertEqual(made.title, "Call")
        let sent = try XCTUnwrap(calls.list[0].1["create"]?["event"])
        XCTAssertEqual(calls.list[0].0, "CalendarEvent/set")
        XCTAssertEqual(sent, ["title": "Call", "start": .string(utcDate(start)), "end": .string(utcDate(start.addingTimeInterval(3600))),
                              "allDay": false, "location": "Zoom", "notes": "Bring notes"])
        try await Self.client().updateCalendarEvent("13", fields, account: "u1")
        XCTAssertEqual(calls.list[1].1["update"]?["13"]?["title"]?.string, "Call")
        try await Self.client().deleteCalendarEvent("13", account: "u1")
        XCTAssertEqual(calls.list[2].1["destroy"], ["13"])
    }

    func testAnInvitationCantBeChanged() async {
        let calls = Calls()
        Self.serve(calls) { _, _ in ["notUpdated": ["i77": ["type": "forbidden", "description": "Invitations change in the message"]]] }
        let fields = CalendarEventFields(title: "x", start: .now, end: .now)
        do {
            try await Self.client().updateCalendarEvent("i77", fields, account: "u1")
            XCTFail("saved")
        } catch {
            XCTAssertEqual(error as? JMAPError, .notSaved("forbidden", "Invitations change in the message"))
        }
    }

    // MARK: The month

    private static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        c.firstWeekday = 2
        return c
    }

    private static func date(_ text: String) -> Date { try! Date(text, strategy: .iso8601) }

    func testAMonthInWeeks() {
        let c = Self.calendar
        let timed = CalendarEvent(id: "1", title: "B", start: Self.date("2027-03-04T15:00:00Z"), end: Self.date("2027-03-04T16:00:00Z"))
        let early = CalendarEvent(id: "2", title: "A", start: Self.date("2027-03-04T09:00:00Z"), end: Self.date("2027-03-04T10:00:00Z"))
        let allDay = CalendarEvent(id: "3", title: "Trip", start: Self.date("2027-03-04T00:00:00Z"), end: Self.date("2027-03-06T00:00:00Z"), allDay: true)
        let weeks = CalendarMonth.weeks(of: Self.date("2027-03-17T10:00:00Z"), events: [timed, early, allDay], calendar: c)
        // March 2027 starts on a Monday and ends on a Wednesday: five weeks.
        XCTAssertEqual(weeks.count, 5)
        XCTAssertTrue(weeks.allSatisfy { $0.count == 7 })
        XCTAssertEqual(weeks[0][0].date, Self.date("2027-03-01T00:00:00Z"))
        XCTAssertTrue(weeks[0][0].inMonth)
        XCTAssertFalse(weeks[4][4].inMonth)
        XCTAssertEqual(weeks[4][6].date, Self.date("2027-04-04T00:00:00Z"))
        let thursday = weeks[0][3]
        XCTAssertEqual(thursday.events.map(\.id), ["3", "2", "1"])
        // The all-day event covers the 4th and 5th, not the 6th.
        XCTAssertEqual(weeks[0][4].events.map(\.id), ["3"])
        XCTAssertEqual(weeks[0][5].events, [])
        // Sunday first, March 2027 needs a week before the 1st.
        var sunday = c
        sunday.firstWeekday = 1
        let other = CalendarMonth.weeks(of: Self.date("2027-03-17T10:00:00Z"), events: [], calendar: sunday)
        XCTAssertEqual(other[0][0].date, Self.date("2027-02-28T00:00:00Z"))
        XCTAssertFalse(other[0][0].inMonth)
        XCTAssertLessThanOrEqual(CalendarMonth.range(of: Self.date("2027-08-01T00:00:00Z"), calendar: c).before.timeIntervalSince(CalendarMonth.range(of: Self.date("2027-08-01T00:00:00Z"), calendar: c).after), 42 * 86_400)
    }

    func testAnAllDayEventKeepsItsDates() {
        var berlin = Self.calendar
        berlin.timeZone = TimeZone(identifier: "Europe/Berlin")!
        let first = berlin.date(from: DateComponents(year: 2027, month: 3, day: 4, hour: 0, minute: 30))!
        let last = berlin.date(from: DateComponents(year: 2027, month: 3, day: 5, hour: 18))!
        let fields = CalendarEventFields.allDay(title: "Trip", first: first, last: last, calendar: berlin)
        XCTAssertEqual(fields.start, Self.date("2027-03-04T00:00:00Z"))
        XCTAssertEqual(fields.end, Self.date("2027-03-06T00:00:00Z"))
        XCTAssertTrue(fields.allDay)
        // Read back here, it runs over the same two days.
        let event = CalendarEvent(id: "1", title: "Trip", start: fields.start, end: fields.end, allDay: true)
        XCTAssertEqual(event.span(calendar: berlin).start, berlin.startOfDay(for: first))
        XCTAssertEqual(event.span(calendar: berlin).end, berlin.startOfDay(for: last).addingTimeInterval(86_400))
    }
}
