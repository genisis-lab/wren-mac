import SwiftUI
import WrenKit

/// The conversation actions' menu items, shared by the row menu, the Message menu and the reader's menu so they
/// stay the same: Mute or Unmute, Merge Conversations…, and Remind Me If No Reply.
struct ThreadActionItems: View {
    let store: MailStore
    let ids: Set<String>

    var body: some View {
        if store.offersThreadActions(ids) {
            if store.offersPin(ids) {
                let pinned = store.rows(ids).allSatisfy { $0.email.pinned == true }
                Button(pinned ? "Unpin from Inbox" : "Pin to Top of Inbox") {
                    Task { await store.act(pinned ? .unpin : .pin, on: ids) }
                }
            }
            let muted = store.allMuted(ids)
            Button(muted ? "Unmute" : "Mute") { Task { await store.act(muted ? .unmute : .mute, on: ids) } }
            if store.canMerge(ids) {
                Button("Merge Conversations…") { store.confirmingMerge = ids }
            }
            FollowUpItems(store: store, ids: ids)
        }
    }
}

/// Remind Me If No Reply: when to, or Cancel Reminder when one is set.
private struct FollowUpItems: View {
    let store: MailStore
    let ids: Set<String>

    var body: some View {
        let state = store.followUp(of: ids)
        if state.offered {
            if store.rows(ids).first?.email.nudged == true {
                Button("Mark Follow-Up Done") { Task { await store.act(.cancelFollowUp, on: ids) } }
            }
            if let at = state.at {
                Button("Cancel Reminder (\(ListDate.short(at)))") { Task { await store.act(.cancelFollowUp, on: ids) } }
            } else {
                Menu("Remind Me If No Reply") {
                    ForEach(FollowUpTime.choices(), id: \.title) { choice in
                        Button(choice.title) { Task { await store.act(.followUp(choice.date), on: ids) } }
                    }
                    Divider()
                    Button("By…") { store.pickingFollowUp = ids }
                }
            }
        }
    }
}

/// Shows Merge's confirmation and the By… date sheet.
struct ThreadActionSheets: ViewModifier {
    @Environment(MailStore.self) private var store

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: Binding(get: { store.pickingFollowUp != nil }, set: { if !$0 { store.pickingFollowUp = nil } })) {
                FollowUpSheet(ids: store.pickingFollowUp ?? [])
            }
            .alert(mergeTitle, isPresented: Binding(get: { store.confirmingMerge != nil }, set: { if !$0 { store.confirmingMerge = nil } })) {
                Button("Cancel", role: .cancel) {}
                Button("Merge") {
                    let ids = store.confirmingMerge ?? []
                    Task { await store.act(.merge, on: ids) }
                }
            }
    }

    private var mergeTitle: String { "Merge these \(store.confirmingMerge?.count ?? 0) conversations into one?" }
}

/// Reminding you if there's no reply by a time you pick, at least a minute ahead.
struct FollowUpSheet: View {
    let ids: Set<String>
    @Environment(MailStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var date = SnoozeTime.pickStart()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Remind me if no reply by").font(.headline)
            DatePicker("Remind me if no reply by", selection: $date, in: SnoozeTime.earliestPick()..., displayedComponents: [.date, .hourAndMinute])
                .datePickerStyle(.graphical)
                .labelsHidden()
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Remind Me", action: remind)
                    .keyboardShortcut(.defaultAction)
                    .disabled(ids.isEmpty || !SnoozeTime.canPick(date))
            }
        }
        .padding(20)
        .frame(width: 320)
    }

    private func remind() {
        guard SnoozeTime.canPick(date) else {
            date = SnoozeTime.earliestPick()
            return
        }
        let at = date
        dismiss()
        Task { await store.act(.followUp(at), on: ids) }
    }
}

/// Label Color's menu: the web's ten colours, each with a dot, and a checkmark on the label's own.
struct LabelColorMenu: View {
    let ref: MailboxRef
    let current: String?
    @Environment(MailStore.self) private var store

    var body: some View {
        Menu("Label Color") {
            ForEach(LabelColor.all, id: \.hex) { color in
                Toggle(isOn: Binding(
                    get: { current?.lowercased() == color.hex },
                    set: { _ in Task { await store.setLabelColor(ref, to: color.hex) } }
                )) {
                    Label { Text(color.name) } icon: { Image(nsImage: Self.dot(color.hex)) }
                }
            }
        }
    }

    /// A filled circle in the colour; not a template image, so the menu keeps its colour.
    static func dot(_ hex: String) -> NSImage {
        let rgb = LabelColor.rgb(hex) ?? (r: 0.5, g: 0.5, b: 0.5)
        let fill = NSColor(red: rgb.r, green: rgb.g, blue: rgb.b, alpha: 1)
        let image = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            fill.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
        image.isTemplate = false
        return image
    }
}
