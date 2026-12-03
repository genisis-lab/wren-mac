import SwiftUI
import WrenKit

/// A sheet to add an event or change one of your own: title, start, end, all day, location and notes.
struct CalendarEventSheet: View {
    let event: CalendarEvent?
    let login: Login
    let saved: () -> Void
    @Environment(MailStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var allDay: Bool
    @State private var starts: Date
    @State private var ends: Date
    @State private var location: String
    @State private var notes: String
    @State private var busy = false
    @State private var problem: String?
    @State private var confirmDelete = false

    init(event: CalendarEvent?, day: Date, login: Login, saved: @escaping () -> Void) {
        self.event = event
        self.login = login
        self.saved = saved
        let times = Self.times(event, day)
        _title = State(initialValue: event?.title ?? "")
        _allDay = State(initialValue: event?.allDay ?? false)
        _starts = State(initialValue: times.start)
        _ends = State(initialValue: times.end)
        _location = State(initialValue: event?.location ?? "")
        _notes = State(initialValue: event?.notes ?? "")
    }

    /// Where the form starts: the event's own times (an all-day event's last day, not the day after it), or 9:00 to
    /// 10:00 on the chosen day.
    private static func times(_ event: CalendarEvent?, _ day: Date) -> (start: Date, end: Date) {
        let calendar = Calendar.current
        if let event {
            let span = event.span()
            guard event.allDay else { return (event.start, event.end) }
            return (span.start, calendar.date(byAdding: .day, value: -1, to: span.end) ?? span.start)
        }
        let nine = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day) ?? day
        return (nine, nine.addingTimeInterval(3600))
    }

    private var deleteQuestion: String { "Delete “" + (title.isEmpty ? "this event" : title) + "”?" }

    private var components: DatePickerComponents { allDay ? [.date] : [.date, .hourAndMinute] }
    private var invalid: String? { ends < starts ? "The event can’t end before it starts" : nil }

    var body: some View {
        VStack(spacing: 0) {
            Text(event == nil ? "New Event" : "Edit Event").font(.headline).padding(.top, 14)
            form
            footer
        }
        .frame(width: 440)
        .confirmationDialog(deleteQuestion, isPresented: $confirmDelete) {
            Button("Delete Event", role: .destructive) { delete() }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var form: some View {
        Form {
            TextField("Title", text: $title)
            Toggle("All day", isOn: $allDay)
            DatePicker("Starts", selection: $starts, displayedComponents: components)
            DatePicker("Ends", selection: $ends, displayedComponents: components)
            TextField("Location", text: $location)
            TextField("Notes", text: $notes, axis: .vertical).lineLimit(3...6)
            if let message = invalid ?? problem {
                Text(message).foregroundStyle(.red).font(.callout)
            }
        }
        .formStyle(.grouped)
    }

    private var footer: some View {
        HStack {
            if let id = event?.id, !id.isEmpty {
                Button("Delete Event", role: .destructive) { confirmDelete = true }
            }
            Spacer()
            if busy { ProgressView().controlSize(.small) }
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Save", action: save).keyboardShortcut(.defaultAction).disabled(invalid != nil || busy)
        }
        .padding(14)
        .disabled(busy)
    }

    private var fields: CalendarEventFields {
        if allDay { return CalendarEventFields.allDay(title: title, first: starts, last: ends, location: location, notes: notes) }
        return CalendarEventFields(title: title, start: starts, end: ends, location: location, notes: notes)
    }

    private func save() {
        run { try await store.saveCalendarEvent(event?.id, fields, in: login) }
    }

    private func delete() {
        guard let id = event?.id else { return }
        run { try await store.deleteCalendarEvent(id, in: login) }
    }

    private func run(_ work: @escaping () async throws -> Void) {
        busy = true
        problem = nil
        Task {
            do {
                try await work()
                saved()
                dismiss()
            } catch {
                problem = error.localizedDescription
            }
            busy = false
        }
    }
}
