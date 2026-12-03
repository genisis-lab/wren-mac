import Foundation
import WrenKit

/// Words for an event, as the web's Calendar page has them.
extension CalendarEvent {
    /// "All day", or the start and end times such as "9:00 AM – 10:00 AM".
    var timeText: String {
        if allDay { return "All day" }
        let from = start.formatted(date: .omitted, time: .shortened)
        return end > start ? "\(from) – \(end.formatted(date: .omitted, time: .shortened))" : from
    }

    /// The days of a longer event, such as "Mar 4 – Mar 6", or nil for an event on one day.
    var daysText: String? {
        let days = span()
        let last = Calendar.current.date(byAdding: .day, value: -1, to: days.end) ?? days.end
        guard !Calendar.current.isDate(days.start, inSameDayAs: last), allDay else { return nil }
        return "\(days.start.formatted(.dateTime.month(.abbreviated).day())) – \(last.formatted(.dateTime.month(.abbreviated).day()))"
    }

    /// Where an invitation stands: Canceled, "You replied: Yes", or "Not answered yet"; nil for your own events.
    var answerText: String? {
        guard let invite else { return nil }
        if invite.cancelled { return "Canceled" }
        switch invite.yourAnswer {
        case .accepted?: return "You replied: Yes"
        case .tentative?: return "You replied: Maybe"
        case .declined?: return "You replied: No"
        case nil: return "Not answered yet"
        }
    }
}
