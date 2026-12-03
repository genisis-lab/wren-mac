import Foundation

/// An event on the Calendar page of Wren's web app: your own, or an invitation found in your mail (Wren's
/// CalendarEvent methods). All-day events are dates, kept as UTC midnights, that keep their dates in every zone.
public struct CalendarEvent: Codable, Hashable, Sendable, Identifiable {
    /// The invitation behind an event that came in the mail.
    public struct Invitation: Codable, Hashable, Sendable {
        public struct Person: Codable, Hashable, Sendable {
            public var email: String
            public var name: String?
            /// ACCEPTED, TENTATIVE, DECLINED or NEEDS-ACTION, for an attendee.
            public var status: String?

            /// The name, or the address when there is no name.
            public var label: String { name.flatMap { $0.isEmpty ? nil : $0 } ?? email }
        }

        public var emailId: String
        public var threadId: String
        /// Your answer: "accepted", "tentative", "declined", or nil when you haven't answered.
        public var answer: String?
        public var cancelled: Bool
        public var canReply: Bool
        public var organizer: Person?
        public var attendees: [Person]

        public init(emailId: String, threadId: String, answer: String? = nil, cancelled: Bool = false, canReply: Bool = false, organizer: Person? = nil, attendees: [Person] = []) {
            self.emailId = emailId
            self.threadId = threadId
            self.answer = answer
            self.cancelled = cancelled
            self.canReply = canReply
            self.organizer = organizer
            self.attendees = attendees
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Keys.self)
            emailId = try c.decode(String.self, forKey: .emailId)
            threadId = try c.decode(String.self, forKey: .threadId)
            answer = try c.decodeIfPresent(String.self, forKey: .answer)
            cancelled = try c.decodeIfPresent(Bool.self, forKey: .cancelled) ?? false
            canReply = try c.decodeIfPresent(Bool.self, forKey: .canReply) ?? false
            organizer = try c.decodeIfPresent(Person.self, forKey: .organizer)
            attendees = try c.decodeIfPresent([Person].self, forKey: .attendees) ?? []
        }

        private enum Keys: String, CodingKey { case emailId, threadId, answer, cancelled, canReply, organizer, attendees }

        /// Your answer as the invitation card's choices have it.
        public var yourAnswer: Invite.Answer? { Invite.Answer(status: answer) }
    }

    public var id: String
    public var title: String
    public var start: Date
    public var end: Date
    public var allDay: Bool
    public var location: String?
    public var notes: String?
    public var recurring: Bool
    /// False for invitations: they change in the message, not here.
    public var canEdit: Bool
    public var invite: Invitation?

    public init(id: String, title: String, start: Date, end: Date, allDay: Bool = false, location: String? = nil, notes: String? = nil,
                recurring: Bool = false, canEdit: Bool = true, invite: Invitation? = nil) {
        self.id = id
        self.title = title
        self.start = start
        self.end = end
        self.allDay = allDay
        self.location = location
        self.notes = notes
        self.recurring = recurring
        self.canEdit = canEdit
        self.invite = invite
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        start = try c.decode(Date.self, forKey: .start)
        end = try c.decodeIfPresent(Date.self, forKey: .end) ?? start
        allDay = try c.decodeIfPresent(Bool.self, forKey: .allDay) ?? false
        location = try c.decodeIfPresent(String.self, forKey: .location)
        notes = try c.decodeIfPresent(String.self, forKey: .notes)
        recurring = try c.decodeIfPresent(Bool.self, forKey: .recurring) ?? false
        canEdit = try c.decodeIfPresent(Bool.self, forKey: .canEdit) ?? true
        invite = try c.decodeIfPresent(Invitation.self, forKey: .invite)
    }

    private enum Keys: String, CodingKey { case id, title, start, end, allDay, location, notes, recurring, canEdit, invite }

    /// The title, or "(no title)" as the web shows it.
    public var displayTitle: String { title.isEmpty ? "(no title)" : title }

    /// When the event runs here: all-day events keep their dates (UTC midnights become local midnights), and end
    /// after their last day; others run from their start to their end, at least a moment.
    public func span(calendar: Calendar = .current) -> (start: Date, end: Date) {
        guard allDay else { return (start, max(end, start.addingTimeInterval(1))) }
        func local(_ date: Date) -> Date {
            var utc = Calendar(identifier: .gregorian)
            utc.timeZone = TimeZone(identifier: "UTC")!
            let parts = utc.dateComponents([.year, .month, .day], from: date)
            return calendar.date(from: parts) ?? date
        }
        let first = local(start)
        let after = calendar.date(byAdding: .day, value: 1, to: first) ?? first.addingTimeInterval(86_400)
        return (first, max(local(end), after))
    }

    /// Whether the event touches the local day that starts at `day`.
    public func touches(day: Date, calendar: Calendar = .current) -> Bool {
        let next = calendar.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86_400)
        let span = span(calendar: calendar)
        return span.start < next && span.end > day
    }
}

/// What an event's form sends: the fields of CalendarEvent/set.
public struct CalendarEventFields: Equatable, Sendable {
    public var title = ""
    public var start: Date
    public var end: Date
    public var allDay = false
    public var location = ""
    public var notes = ""

    public init(title: String = "", start: Date, end: Date, allDay: Bool = false, location: String = "", notes: String = "") {
        self.title = title
        self.start = start
        self.end = end
        self.allDay = allDay
        self.location = location
        self.notes = notes
    }

    /// An all-day event from its first day to its last (inclusive), both days as the person sees them here: the server
    /// wants UTC midnights, and the end the midnight after the last day.
    public static func allDay(title: String, first: Date, last: Date, location: String = "", notes: String = "", calendar: Calendar = .current) -> CalendarEventFields {
        let start = utcMidnight(of: first, calendar: calendar)
        let end = utcMidnight(of: max(first, last), calendar: calendar).addingTimeInterval(86_400)
        return CalendarEventFields(title: title, start: start, end: end, allDay: true, location: location, notes: notes)
    }

    /// The UTC midnight that starts the same calendar day as `day` does here.
    public static func utcMidnight(of day: Date, calendar: Calendar = .current) -> Date {
        let parts = calendar.dateComponents([.year, .month, .day], from: day)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        return utc.date(from: parts) ?? day
    }

    var json: JSON {
        ["title": .string(title), "start": .string(utcDate(start)), "end": .string(utcDate(end)), "allDay": .bool(allDay),
         "location": .string(location), "notes": .string(notes)]
    }
}

extension JMAPClient {
    /// The events from `after` to `before` (at most 100 days apart), in time order. `more` is true while the server
    /// is still reading new invitations, so a later read may have more.
    public func calendarEvents(after: Date, before: Date, account: String) async throws -> (events: [CalendarEvent], more: Bool) {
        let a: JSON = .string(account)
        let found = try await call([("CalendarEvent/query", ["accountId": a, "after": .string(utcDate(after)), "before": .string(utcDate(before))])])
        let ids = (found[0]["ids"]?.array ?? []).compactMap(\.string)
        let more = found[0]["more"]?.bool ?? false
        guard !ids.isEmpty else { return ([], more) }
        let events = try await calendarEvents(ids, account: account)
        // The server's order is kept.
        let byId = Dictionary(events.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        return (ids.compactMap { byId[$0] }, more)
    }

    /// Events by id (invitations have ids that start with "i"); ones that are gone are left out.
    public func calendarEvents(_ ids: [String], account: String) async throws -> [CalendarEvent] {
        let r = try await call([("CalendarEvent/get", ["accountId": .string(account), "ids": .array(ids.map(JSON.string))])])
        return try (r[0]["list"]?.array ?? []).map { try $0.decode(CalendarEvent.self) }
    }

    /// Add an event of your own; returns it as saved.
    public func createCalendarEvent(_ fields: CalendarEventFields, account: String) async throws -> CalendarEvent {
        let r = try await call([("CalendarEvent/set", ["accountId": .string(account), "create": ["event": fields.json]])])
        try checkSet(r[0])
        guard let made = r[0]["created"]?["event"], let id = made["id"]?.string else { throw JMAPError.badResponse }
        var event = CalendarEvent(id: id, title: fields.title, start: fields.start, end: fields.end, allDay: fields.allDay, location: fields.location, notes: fields.notes)
        if let full = try? made.decode(CalendarEvent.self) { event = full }
        return event
    }

    /// Change one of your own events.
    public func updateCalendarEvent(_ id: String, _ fields: CalendarEventFields, account: String) async throws {
        let r = try await call([("CalendarEvent/set", ["accountId": .string(account), "update": [id: fields.json]])])
        try checkSet(r[0])
    }

    /// Delete one of your own events.
    public func deleteCalendarEvent(_ id: String, account: String) async throws {
        let r = try await call([("CalendarEvent/set", ["accountId": .string(account), "destroy": [.string(id)]])])
        try checkSet(r[0])
    }
}

/// A month laid out as weeks of days for the Calendar page.
public enum CalendarMonth {
    public struct Day: Hashable, Identifiable, Sendable {
        /// The start of the day here.
        public var date: Date
        /// Whether the day belongs to the month shown (not the days before and after that fill its weeks).
        public var inMonth: Bool
        /// All-day events first, then by start.
        public var events: [CalendarEvent]
        public var id: Date { date }
    }

    /// The first day of the month that holds `date`.
    public static func start(of date: Date, calendar: Calendar = .current) -> Date {
        calendar.date(from: calendar.dateComponents([.year, .month], from: date)) ?? date
    }

    /// The days the weeks of a month cover: from the first day of its first week to the day after its last week.
    public static func range(of month: Date, calendar: Calendar = .current) -> (after: Date, before: Date) {
        let first = start(of: month, calendar: calendar)
        let lead = (calendar.component(.weekday, from: first) - calendar.firstWeekday + 7) % 7
        let after = calendar.date(byAdding: .day, value: -lead, to: first) ?? first
        let days = calendar.range(of: .day, in: .month, for: first)?.count ?? 30
        let weeks = (lead + days + 6) / 7
        return (after, calendar.date(byAdding: .day, value: weeks * 7, to: after) ?? after)
    }

    /// The events on one local day, all-day ones first, then by start.
    public static func events(on day: Date, in events: [CalendarEvent], calendar: Calendar = .current) -> [CalendarEvent] {
        events.filter { $0.touches(day: day, calendar: calendar) }.sorted {
            if $0.allDay != $1.allDay { return $0.allDay }
            return $0.span(calendar: calendar).start < $1.span(calendar: calendar).start
        }
    }

    /// The month as weeks (rows of 7 days, starting on the calendar's first weekday), each day with its events.
    public static func weeks(of month: Date, events: [CalendarEvent], calendar: Calendar = .current) -> [[Day]] {
        let first = start(of: month, calendar: calendar)
        let (after, before) = range(of: month, calendar: calendar)
        var days: [Day] = []
        var date = after
        while date < before {
            let inMonth = calendar.isDate(date, equalTo: first, toGranularity: .month)
            days.append(Day(date: date, inMonth: inMonth, events: Self.events(on: date, in: events, calendar: calendar)))
            date = calendar.date(byAdding: .day, value: 1, to: date) ?? before
        }
        return stride(from: 0, to: days.count, by: 7).map { Array(days[$0..<min($0 + 7, days.count)]) }
    }
}
