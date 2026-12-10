import SwiftUI
import WrenKit

/// Undo Send: the account's value when the server keeps one (saved to every such sign-in too), else this Mac's.
struct UndoSendPicker: View {
    @Environment(MailStore.self) private var store
    @AppStorage("undoSendSeconds") private var own = 5

    private var seconds: Binding<Int> {
        Binding(get: { store.syncedPreferences?.undoSendSeconds ?? own }, set: { choose($0) })
    }

    private func choose(_ value: Int) {
        own = value
        Task { await store.saveSynced { $0.undoSendSeconds = value } }
    }

    var body: some View {
        Picker("Undo Send", selection: seconds) {
            Text("Off").tag(0)
            ForEach([5, 10, 20, 30], id: \.self) { Text("\($0) seconds").tag($0) }
        }
        Text("After you click Send, the message waits this long, so Edit → Undo Send (⌘Z) can stop it.")
            .font(.caption)
            .foregroundStyle(.secondary)
    }
}

/// Load remote content: the account's choice when the server keeps one (saved to every such sign-in too).
struct RemoteContentToggle: View {
    @Environment(MailStore.self) private var store
    @AppStorage("loadRemoteContent") private var own = false

    private var isOn: Binding<Bool> {
        Binding(
            get: { store.syncedPreferences?.showImages.map { $0 == "always" } ?? own },
            set: { choose($0) }
        )
    }

    private func choose(_ on: Bool) {
        own = on
        let value = on ? "always" : "ask"
        Task { await store.saveSynced { $0.showImages = value } }
    }

    var body: some View {
        Toggle("Load remote content in messages", isOn: isOn)
    }
}

/// Inbox tabs and Sender pictures, shown when a sign-in's server keeps settings.
struct SyncedSwitches: View {
    @Environment(MailStore.self) private var store

    private var tabs: Binding<Bool> {
        Binding(get: { store.syncedPreferences?.inboxTabs ?? false }, set: { on in Task { await store.saveInboxTabs(on) } })
    }

    private var pictures: Binding<Bool> {
        Binding(get: { store.syncedPreferences?.senderPictures ?? false }, set: { on in Task { await store.saveSenderPictures(on) } })
    }

    var body: some View {
        if store.syncedPreferences != nil {
            Section("Inbox") {
                Toggle("Split the inbox into Primary, Updates and Promotions", isOn: tabs)
                note("Receipts, alerts and newsletters wait in their own tabs. Mail from people stays in Primary.")
                Toggle("Look up sender pictures", isOn: pictures)
                note("Wren looks up the Gravatar people set up, and the verified logo companies publish for their mail (what Gmail and Yahoo show). The server asks, not your device. People here always show their own picture.")
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
    }
}

/// Out of Office: reply only to people in your Contacts, on servers that have it.
struct ContactsOnlyToggle: View {
    @Binding var reply: VacationResponse

    var body: some View {
        Toggle("Only send a response to people in my Contacts", isOn: Binding(get: { reply.contactsOnly ?? false }, set: { reply.contactsOnly = $0 }))
            .toggleStyle(.checkbox)
    }
}

/// Where a sign-in's mail is forwarded, read only (changed on the web).
struct ForwardingLine: View {
    let address: String

    var body: some View {
        Text("Incoming mail is forwarded to \(address).")
            .font(.caption)
            .foregroundStyle(.secondary)
    }
}
