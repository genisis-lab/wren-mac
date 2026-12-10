import SwiftUI
import WrenKit

/// Settings → Composing, as Mail's: how new messages, replies and sending work.
struct ComposingSettings: View {
    @Environment(MailStore.self) private var store
    @AppStorage("warnBeforeSending") private var warnBeforeSending = true
    /// The sign-in new messages are from while All Inboxes is shown ("" for the first).
    @AppStorage("defaultLogin") private var defaultLogin = ""

    var body: some View {
        Form {
            Section("Sending") {
                UndoSendPicker()
                Toggle("Ask before sending without a subject, or without an attachment you mention", isOn: $warnBeforeSending)
            }
            if store.logins.count > 1 {
                Section("Addressing") {
                    Picker("Send new messages from", selection: Binding(
                        get: { store.login(defaultLogin)?.id ?? store.logins.first?.id ?? "" },
                        set: { defaultLogin = $0 }
                    )) {
                        ForEach(store.logins) { Text($0.username).tag($0.id) }
                    }
                    Text("When you’re looking at All Inboxes. In one account’s mailboxes, new messages are from that account.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }
}
