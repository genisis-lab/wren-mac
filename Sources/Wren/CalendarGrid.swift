import SwiftUI
import WrenKit

/// The month: a row of weekday names and a row of days for each week.
struct CalendarGrid: View {
    let weeks: [[CalendarMonth.Day]]
    let chosen: Date
    let choose: (Date) -> Void
    let open: (CalendarEvent) -> Void

    var body: some View {
        VStack(spacing: 0) {
            weekdays
            ForEach(weeks.indices, id: \.self) { row in
                HStack(spacing: 0) {
                    ForEach(weeks[row]) { day in
                        CalendarDayCell(day: day, chosen: Calendar.current.isDate(day.date, inSameDayAs: chosen), choose: choose, open: open)
                    }
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var weekdays: some View {
        HStack(spacing: 0) {
            ForEach(Array(Self.names.enumerated()), id: \.offset) { _, name in
                Text(name).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity)
            }
        }
        .padding(.vertical, 4)
        .accessibilityHidden(true)
    }

    /// The short weekday names, from the calendar's first weekday.
    private static var names: [String] {
        let calendar = Calendar.current
        let all = calendar.shortWeekdaySymbols
        let first = calendar.firstWeekday - 1
        return Array(all[first...] + all[..<first])
    }
}

/// One day: its number and up to three events, then "N more".
private struct CalendarDayCell: View {
    let day: CalendarMonth.Day
    let chosen: Bool
    let choose: (Date) -> Void
    let open: (CalendarEvent) -> Void

    private static let shown = 3

    private var isToday: Bool { Calendar.current.isDateInToday(day.date) }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            number
            ForEach(day.events.prefix(Self.shown)) { event in
                CalendarChip(event: event, open: open, choose: { choose(day.date) })
            }
            if day.events.count > Self.shown {
                Text("\(day.events.count - Self.shown) more").font(.caption2).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(3)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(fill)
        .overlay(Rectangle().stroke(Color.secondary.opacity(0.2), lineWidth: 0.5))
        .contentShape(Rectangle())
        .onTapGesture { choose(day.date) }
        .opacity(day.inMonth ? 1 : 0.5)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(traits)
    }

    private var fill: Color { chosen ? Color.accentColor.opacity(0.12) : Color.clear }
    private var traits: AccessibilityTraits { chosen ? .isSelected : [] }

    private var number: some View {
        Text(day.date.formatted(.dateTime.day()))
            .font(.callout.weight(isToday ? .bold : .regular))
            .foregroundStyle(isToday ? Color.white : Color.primary)
            .frame(minWidth: 22, minHeight: 22)
            .background(Circle().fill(isToday ? Color.accentColor : Color.clear))
    }
}

/// An event in a day: all-day ones are filled, others begin with their time. Double-click opens it.
private struct CalendarChip: View {
    let event: CalendarEvent
    let open: (CalendarEvent) -> Void
    let choose: () -> Void

    var body: some View {
        HStack(spacing: 3) {
            if !event.allDay { Text(event.start.formatted(date: .omitted, time: .shortened)).foregroundStyle(.secondary) }
            Text(event.displayTitle).lineLimit(1)
        }
        .font(.caption)
        .padding(.horizontal, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(event.allDay ? Color.accentColor.opacity(0.2) : Color.clear, in: RoundedRectangle(cornerRadius: 3))
        .strikethrough(event.invite?.cancelled == true)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { open(event) }
        .onTapGesture { choose() }
    }
}
