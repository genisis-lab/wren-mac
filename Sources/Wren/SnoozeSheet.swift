import SwiftUI
import WrenKit

/// A Snooze menu's items: the web's times, then Pick Date & Time… for a time of your own. It takes the store
/// rather than reading it from the environment, so the Message menu can use it too.
struct SnoozeChoices: View {
    let store: MailStore
    let ids: Set<String>

    var body: some View {
        ForEach(SnoozeTime.snoozeChoices(), id: \.title) { choice in
            Button(choice.title) { Task { await store.snooze(ids, until: choice.date) } }
        }
        Divider()
        Button("Pick Date & Time…") { store.pickingSnooze = ids }
    }
}

/// Shows the Snooze until sheet when a Snooze menu's Pick Date & Time… is chosen.
struct SnoozePicker: ViewModifier {
    @Environment(MailStore.self) private var store

    func body(content: Content) -> some View {
        content.sheet(isPresented: Binding(get: { store.pickingSnooze != nil }, set: { if !$0 { store.pickingSnooze = nil } })) {
            SnoozeSheet(ids: store.pickingSnooze ?? [])
        }
    }
}

/// Snoozing until a time you pick, at least a minute ahead, as the web's "Snooze until".
struct SnoozeSheet: View {
    let ids: Set<String>
    @Environment(MailStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var date = SnoozeTime.pickStart()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Snooze until").font(.headline)
            DatePicker("Snooze until", selection: $date, in: SnoozeTime.earliestPick()..., displayedComponents: [.date, .hourAndMinute])
                .datePickerStyle(.graphical)
                .labelsHidden()
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Snooze", action: snooze)
                    .keyboardShortcut(.defaultAction)
                    .disabled(ids.isEmpty || !SnoozeTime.canPick(date))
            }
        }
        .padding(20)
        .frame(width: 320)
    }

    private func snooze() {
        // The sheet may have been open a while: a time no longer a minute ahead moves to the soonest allowed, to check.
        guard SnoozeTime.canPick(date) else {
            date = SnoozeTime.earliestPick()
            return
        }
        let until = date
        dismiss()
        Task { await store.snooze(ids, until: until) }
    }
}
