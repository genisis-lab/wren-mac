import AppKit
import SwiftUI
import WrenKit

/// Each Wren sign-in, with its storage and shared mailboxes; add another or remove one.
struct AccountSettings: View {
    private func openWeb(_ login: Login, _ tab: String) {
        if let url = ServerAddress.settingsURL(server: login.client.server, tab: tab) { NSWorkspace.shared.open(url) }
    }

    @Environment(MailStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    @State private var adding = false
    @State private var removing: Login?

    var body: some View {
        Form {
            ForEach(store.logins) { login in
                Section(login.username) {
                    LabeledContent("Server", value: login.client.server.absoluteString)
                    if let quota = login.quota {
                        LabeledContent("Storage") {
                            VStack(alignment: .trailing, spacing: 4) {
                                if quota.hardLimit > 0 {
                                    ProgressView(value: quota.fraction)
                                        .tint(quota.fraction >= 0.9 ? .red : nil)
                                        .frame(width: 160)
                                }
                                Text(storageText(quota)).foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityValue(storageText(quota))
                    }
                    let shared = login.accounts.filter { !$0.isPersonal }
                    if !shared.isEmpty {
                        LabeledContent("Shared mailboxes") {
                            Text(shared.map(\.name).joined(separator: "\n"))
                                .multilineTextAlignment(.trailing)
                        }
                    }
                    if let role = login.adminRole {
                        LabeledContent("Administration") {
                            Button(role == "helpdesk" ? "Open Helpdesk…" : "Open Admin Panel…") {
                                AdminPanel.shared.show(login)
                                openWindow(id: "admin")
                            }
                        }
                    }
                    LabeledContent("On the Web") {
                        Menu("Security & Forwarding…") {
                            Button("Password, 2-Step Sign-In, Passkeys and Sessions…") { openWeb(login, "security") }
                            Button("Forwarding and Account Deletion…") { openWeb(login, "accounts") }
                        }
                        .help("These stay on the web: your password, 2-step sign-in, passkeys, sessions, mail apps, forwarding and deleting your account")
                    }
                    if let to = login.preferences?.forwardingTo, !to.isEmpty { ForwardingLine(address: to) }
                    Button("Remove Account…", role: .destructive) { removing = login }
                }
            }
            Button("Add Account…") { adding = true }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .sheet(isPresented: $adding) {
            SignInView { adding = false }
                .frame(width: 500, height: 520)
        }
        .confirmationDialog(
            "Remove \(removing?.username ?? "this account")?",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            presenting: removing
        ) { login in
            Button("Remove", role: .destructive) { store.remove(login) }
        } message: { _ in
            Text("Its app password and the mail kept on this Mac are removed. The mail stays on the server; drafts you haven’t saved are lost.")
        }
    }
}
