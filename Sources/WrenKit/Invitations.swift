import Foundation

/// What an invitation card shows beyond the basics, and the .ics file behind Add to Calendar; both follow the
/// web app (InviteCard.tsx and shared/ics.ts).
extension Invite {
    /// How a guest's row is marked: "Going", "Not going", or nothing.
    public enum Mark: Sendable { case going, notGoing, none }

    /// Who is invited other than you.
    public var otherGuests: [Person] { (attendees ?? []).filter { $0.email != me?.email } }

    /// "3 guests · 2 going" (or "1 guest"), nil when only you are invited.
    public var guestSummary: String? {
        guard !otherGuests.isEmpty else { return nil }
        let all = attendees ?? []
        let going = all.filter { $0.status == "ACCEPTED" }.count
        return "\(all.count) \(all.count == 1 ? "guest" : "guests")" + (going > 0 ? " · \(going) going" : "")
    }

    public func mark(_ guest: Person) -> Mark {
        switch guest.status {
        case "ACCEPTED": .going
        case "DECLINED": .notGoing
        default: .none
        }
    }

    /// A guest's name, or their address when they have none.
    public func label(_ guest: Person) -> String {
        guest.name.flatMap { $0.isEmpty || $0 == guest.email ? nil : $0 } ?? guest.email
    }

    public func isOrganizer(_ guest: Person) -> Bool { guest.email == organizer?.email }

    /// The video-call link, for Join: an https address, and not for a cancelled event.
    public var joinURL: URL? {
        guard !isCancelled, let url, url.lowercased().hasPrefix("https://") else { return nil }
        return URL(string: url)
    }

    /// Whether Add to Calendar is offered: the event has a time and isn't cancelled.
    public var canAddToCalendar: Bool { start != nil && !isCancelled }

    /// The start in the organizer's own time zone, such as "5:00 PM GMT+1 for the organizer (Europe/Berlin)", when
    /// that differs from yours. Nil for all-day events, UTC and zones that aren't known.
    public func organizerTime(here: TimeZone = .current, locale: Locale = .current) -> String? {
        guard allDay != true, let start, let name = timeZone, name != "UTC", name != here.identifier, let zone = TimeZone(identifier: name) else { return nil }
        let format = DateFormatter()
        format.locale = locale
        format.timeZone = zone
        format.setLocalizedDateFormatFromTemplate("jmmzzz")
        return "\(format.string(from: start)) for the organizer (\(name.replacingOccurrences(of: "_", with: " ")))"
    }

    /// The event as a one-event .ics file for Add to Calendar: METHOD:PUBLISH and no ATTENDEE lines, so Calendar
    /// adds it instead of asking to answer it. Lines are folded at 75 octets and end in CRLF.
    public func icsFile(now: Date = Date()) -> String {
        var lines = ["BEGIN:VCALENDAR", "PRODID:-//Wren//Mail//EN", "VERSION:2.0", "METHOD:PUBLISH", "BEGIN:VEVENT"]
        lines.append("UID:\(Self.escape(uid ?? UUID().uuidString))")
        lines.append("DTSTAMP:\(Self.stamp(now))")
        if let start {
            if allDay == true {
                lines.append("DTSTART;VALUE=DATE:\(Self.day(start))")
                if let end { lines.append("DTEND;VALUE=DATE:\(Self.day(end))") }
            } else {
                lines.append("DTSTART:\(Self.stamp(start))")
                if let end { lines.append("DTEND:\(Self.stamp(end))") }
            }
        }
        if let summary, !summary.isEmpty { lines.append("SUMMARY:\(Self.escape(summary))") }
        if let description, !description.isEmpty { lines.append("DESCRIPTION:\(Self.escape(description))") }
        if let location, !location.isEmpty { lines.append("LOCATION:\(Self.escape(location))") }
        if let status, !status.isEmpty { lines.append("STATUS:\(Self.escape(status))") }
        if let url, !url.isEmpty { lines.append("URL:\(Self.escape(url))") }
        if let organizer {
            let name = organizer.name.flatMap { $0.isEmpty ? nil : ";CN=\"\($0.replacingOccurrences(of: "\"", with: "'"))\"" } ?? ""
            lines.append("ORGANIZER\(name):mailto:\(organizer.email)")
        }
        lines += ["END:VEVENT", "END:VCALENDAR"]
        return lines.map(Self.fold).joined(separator: "\r\n") + "\r\n"
    }

    /// Break a line after 75 octets (the next lines start with a space and carry 74), never inside a character.
    public static func fold(_ line: String) -> String {
        guard line.utf8.count > 75 else { return line }
        var parts: [String] = []
        var current = ""
        var size = 0
        for ch in line.unicodeScalars {
            let n = String(ch).utf8.count
            if size + n > (parts.isEmpty ? 75 : 74) {
                parts.append(current)
                current = ""
                size = 0
            }
            current.unicodeScalars.append(ch)
            size += n
        }
        parts.append(current)
        return parts.joined(separator: "\r\n ")
    }

    /// A text value as .ics writes it: backslash, semicolon and comma escaped, line breaks as \n.
    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: ";", with: "\\;")
            .replacingOccurrences(of: ",", with: "\\,")
            .replacingOccurrences(of: "\r\n", with: "\\n")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\n")
    }

    private static func utc(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = format
        return f
    }

    private static func stamp(_ date: Date) -> String { utc("yyyyMMdd'T'HHmmss'Z'").string(from: date) }
    private static func day(_ date: Date) -> String { utc("yyyyMMdd").string(from: date) }
}
