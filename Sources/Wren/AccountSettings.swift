import AppKit
import SwiftUI
import WrenKit

/// Each Wren sign-in, with its storage and shared mailboxes; add another or remove one.
struct AccountSettings: View {

    @Environment(MailStore.self) private var store
    @State private var adding = false
    @State private var removing: Login?
    @State private var selection: String?

    private var selected: Login? {
        store.logins.first { $0.id == selection } ?? store.logins.first
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            sidebar
            detail
        }
        .padding(16)
        .frame(height: 420)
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

    private var sidebar: some View {
        VStack(spacing: 6) {
            List(selection: Binding(get: { selected?.id }, set: { selection = $0 })) {
                ForEach(store.logins) { login in
                    AccountRow(login: login).tag(login.id)
                }
            }
            .listStyle(.bordered)
            HStack(spacing: 0) {
                Button { adding = true } label: { Image(systemName: "plus").frame(width: 24, height: 20) }
                    .help("Add an account")
                Divider().frame(height: 14)
                Button { removing = selected } label: { Image(systemName: "minus").frame(width: 24, height: 20) }
                    .disabled(selected == nil)
                    .help("Remove the selected account")
                Spacer()
            }
            .buttonStyle(.borderless)
        }
        .frame(width: 200)
    }

    @ViewBuilder
    private var detail: some View {
        if let login = selected {
            AccountDetail(login: login)
                .id(login.id)
        } else {
            Text("No accounts").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// One sign-in in the list: its username, and its server small beneath.
private struct AccountRow: View {
    let login: Login

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(login.username).lineLimit(1)
            Text(login.client.server.host ?? login.client.server.absoluteString)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.vertical, 2)
    }
}

/// The selected sign-in's details.
private struct AccountDetail: View {
    let login: Login
    @Environment(\.openWindow) private var openWindow

    private func openWeb(_ tab: String) {
        if let url = ServerAddress.settingsURL(server: login.client.server, tab: tab) { NSWorkspace.shared.open(url) }
    }

    var body: some View {
        Form {
            Section(login.username) {
                LabeledContent("Server", value: login.client.server.absoluteString)
                storage
                shared
                admin
                webMenu
                if let to = login.preferences?.forwardingTo, !to.isEmpty { ForwardingLine(address: to) }
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private var storage: some View {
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
    }

    @ViewBuilder
    private var shared: some View {
        let others = login.accounts.filter { !$0.isPersonal }
        if !others.isEmpty {
            LabeledContent("Shared mailboxes") {
                Text(others.map(\.name).joined(separator: "\n"))
                    .multilineTextAlignment(.trailing)
            }
        }
    }

    @ViewBuilder
    private var admin: some View {
        if let role = login.adminRole {
            LabeledContent("Administration") {
                Button(role == "helpdesk" ? "Open Helpdesk…" : "Open Admin Panel…") {
                    AdminPanel.shared.show(login)
                    openWindow(id: "admin")
                }
            }
        }
    }

    private var webMenu: some View {
        LabeledContent("On the Web") {
            Menu("Security & Forwarding…") {
                Button("Password, 2-Step Sign-In, Passkeys and Sessions…") { openWeb("security") }
                Button("Forwarding and Account Deletion…") { openWeb("accounts") }
            }
            .help("These stay on the web: your password, 2-step sign-in, passkeys, sessions, mail apps, forwarding and deleting your account")
        }
    }
}
