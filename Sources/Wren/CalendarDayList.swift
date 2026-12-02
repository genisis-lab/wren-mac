import SwiftUI
import WrenKit

/// The chosen day's events, in a list below the month.
struct CalendarDayList: View {
    let day: Date
    let month: Date
    let events: [CalendarEvent]
    /// Whether the whole month has nothing in it.
    let empty: Bool
    let open: (CalendarEvent) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(day.formatted(.dateTime.weekday(.wide).month(.wide).day())).font(.headline)
            if events.isEmpty {
                nothing
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(events) { event in CalendarEventRow(event: event, open: open) }
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 150, maxHeight: 220, alignment: .topLeading)
    }

    @ViewBuilder
    private var nothing: some View {
        if empty {
            Text("Nothing on your calendar in \(month.formatted(.dateTime.month(.wide)))").foregroundStyle(.secondary)
            Text("Invitations in your mail show up here. Choose New Event… to add your own event.").font(.callout).foregroundStyle(.secondary)
        } else {
            Text("Nothing on this day").foregroundStyle(.secondary)
        }
    }
}

/// One event in the list: its time, title, place and, for an invitation, where you stand.
private struct CalendarEventRow: View {
    let event: CalendarEvent
    let open: (CalendarEvent) -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: event.invite == nil ? "calendar" : "envelope").foregroundStyle(.tint).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(event.displayTitle).strikethrough(event.invite?.cancelled == true)
                Text(details).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Open") { open(event) }.buttonStyle(.link).help(event.invite == nil ? "Edit this event" : "Show this invitation")
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { open(event) }
    }

    /// "9:00 AM – 10:00 AM · Cafe · You replied: Yes".
    private var details: String {
        let parts: [String?] = [event.daysText ?? event.timeText, event.recurring ? "Repeats" : nil, event.location, event.answerText]
        return parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
