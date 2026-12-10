import SwiftUI
import WrenKit

/// Settings → Composing, as Mail's: how new messages, replies and sending work.
struct ComposingSettings: View {
    @Environment(MailStore.self) private var store
    @AppStorage("warnBeforeSending") private var warnBeforeSending = true
    /// The sign-in new messages are from while All Inboxes is shown ("" for the first).
    @AppStorage("defaultLogin") private var defaultLogin = ""
    @AppStorage("spellCheck") private var spellCheck = "typing"
    @AppStorage("alwaysBccMyself") private var alwaysBccMyself = false
    @AppStorage("quoteSelection") private var quoteSelection = true
    @AppStorage("signatureAboveQuote") private var signatureAboveQuote = true
    @AppStorage("markOutsideAddresses") private var markOutside = false
    @AppStorage("markOutsideDomain") private var outsideDomain = ""

    var body: some View {
        Form {
            Section("Sending") {
                UndoSendPicker()
                Toggle("Ask before sending without a subject, or without an attachment you mention", isOn: $warnBeforeSending)
            }
            composing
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
            SavedRepliesSection()
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var composing: some View {
        Section("Composing") {
            Picker("Check spelling", selection: $spellCheck) {
                Text("As I type").tag("typing")
                Text("Before sending").tag("send")
                Text("Never").tag("never")
            }
            Toggle("Automatically Bcc myself", isOn: $alwaysBccMyself)
            Picker("When quoting text in replies or forwards", selection: $quoteSelection) {
                Text("Include all of the original message text").tag(false)
                Text("Include selected text, if any; otherwise include all text").tag(true)
            }
            Toggle("Place signature above quoted text", isOn: $signatureAboveQuote)
            outsideRow
        }
    }

    private var outsideRow: some View {
        HStack {
            Toggle("Mark addresses not ending with", isOn: $markOutside)
            TextField("Domain", text: $outsideDomain, prompt: Text(OutsideAddresses.domain("", logins: store.logins)))
                .labelsHidden()
                .frame(width: 170)
                .disabled(!markOutside)
        }
    }
}
