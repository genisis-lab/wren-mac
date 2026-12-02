import SwiftUI
import WrenKit

/// What the Calendar window's sheet is showing.
enum CalendarSheet: Identifiable, Hashable {
    case new(Date)
    case edit(CalendarEvent)
    case invitation(CalendarEvent)

    var id: String {
        switch self {
        case .new: "new"
        case .edit(let event), .invitation(let event): event.id
        }
    }
}

/// The Calendar window, like the web's Calendar page: a month with your events and the invitations in your mail,
/// and the chosen day's events below it.
struct CalendarWindow: View {
    @Environment(MailStore.self) private var store
    @State private var loginId = ""
    @State private var month = CalendarMonth.start(of: Date())
    @State private var chosen = Calendar.current.startOfDay(for: Date())
    @State private var events: [CalendarEvent] = []
    @State private var loaded = false
    @State private var problem: String?
    @State private var sheet: CalendarSheet?
    @State private var reload = 0

    private struct LoadKey: Hashable {
        var login: String
        var month: Date
        var reload: Int
    }

    private var logins: [Login] { store.calendarLogins }
    private var current: Login? { logins.first { $0.id == loginId } ?? logins.first }
    private var key: LoadKey { LoadKey(login: current?.id ?? "", month: month, reload: reload) }

    var body: some View {
        VStack(spacing: 0) {
            CalendarBar(logins: logins, loginId: $loginId, month: month, go: go, today: today, newEvent: { sheet = .new(chosen) })
            Divider()
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).padding(8)
            }
            CalendarGrid(weeks: CalendarMonth.weeks(of: month, events: events), chosen: chosen, choose: { chosen = $0 }, open: open)
            Divider()
            CalendarDayList(day: chosen, month: month, events: CalendarMonth.events(on: chosen, in: events), empty: loaded && events.isEmpty, open: open)
        }
        .frame(minWidth: 760, minHeight: 600)
        .navigationTitle("Calendar")
        .onAppear { if loginId.isEmpty { loginId = logins.first?.id ?? "" } }
        .task(id: key) { await load() }
        .sheet(item: $sheet) { item in sheetView(item) }
    }

    @ViewBuilder
    private func sheetView(_ item: CalendarSheet) -> some View {
        if let login = current {
            switch item {
            case .new(let day): CalendarEventSheet(event: nil, day: day, login: login, saved: { reload += 1 })
            case .edit(let event): CalendarEventSheet(event: event, day: chosen, login: login, saved: { reload += 1 })
            case .invitation(let event): CalendarInvitationSheet(event: event, login: login, answered: { reload += 1 })
            }
        }
    }

    private func go(_ months: Int) {
        let next = Calendar.current.date(byAdding: .month, value: months, to: month) ?? month
        show(next)
    }

    private func today() { show(Date()) }

    /// Move to the month of `date`, with today chosen when it's in that month, else the 1st.
    private func show(_ date: Date) {
        month = CalendarMonth.start(of: date)
        let now = Date()
        chosen = Calendar.current.isDate(now, equalTo: month, toGranularity: .month) ? Calendar.current.startOfDay(for: now) : month
    }

    private func open(_ event: CalendarEvent) {
        sheet = event.invite == nil ? .edit(event) : .invitation(event)
    }

    /// Read the month, and again a few times while the server is still reading new invitations.
    private func load() async {
        guard let login = current else { return }
        let range = CalendarMonth.range(of: month)
        for attempt in 0..<5 {
            do {
                let found = try await store.calendarEvents(in: login, after: range.after, before: range.before)
                if Task.isCancelled { return }
                events = found.events
                problem = nil
                loaded = true
                if !found.more { return }
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
                return
            }
            try? await Task.sleep(for: .seconds(3))
            if Task.isCancelled || attempt == 4 { return }
        }
    }
}

/// Previous, Today and Next, the month's name, the account when there are several, and New Event…
private struct CalendarBar: View {
    let logins: [Login]
    @Binding var loginId: String
    let month: Date
    let go: (Int) -> Void
    let today: () -> Void
    let newEvent: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(month.formatted(.dateTime.month(.wide).year())).font(.title2)
            Spacer()
            if logins.count > 1 { picker }
            Button("Previous") { go(-1) }.help("Previous month")
            Button("Today", action: today)
            Button("Next") { go(1) }.help("Next month")
            Button("New Event…", action: newEvent)
        }
        .padding(10)
    }

    private var picker: some View {
        Picker("Account", selection: $loginId) {
            ForEach(logins) { login in Text(login.username).tag(login.id) }
        }
        .labelsHidden()
        .frame(maxWidth: 220)
    }
}
