import SwiftUI
import WrenKit

/// Settings → Junk: the web's blocked addresses, for one sign-in at a time.
struct JunkSettings: View {
    @Environment(MailStore.self) private var store
    @State private var loginId: String?
    @State private var model = FiltersModel()
    @State private var blockText = ""

    var body: some View {
        let logins = store.blockedLogins
        let login = logins.first { $0.id == loginId } ?? logins.first
        Form {
            if let problem = model.problem { Text(problem).foregroundStyle(.red) }
            if logins.count > 1 { picker(logins, selected: login) }
            blockedSection(login)
        }
        .formStyle(.grouped)
        .frame(minHeight: 320)
        .task(id: login?.id ?? "") { await model.load(login, store: store) }
    }

    private func picker(_ logins: [Login], selected: Login?) -> some View {
        Picker("Account", selection: Binding(get: { selected?.id }, set: { loginId = $0 })) {
            ForEach(logins) { Text($0.username).tag(Optional($0.id)) }
        }
    }

    private func blockedSection(_ login: Login?) -> some View {
        Section {
            Text("Messages from these addresses or domains go straight to Spam.").foregroundStyle(.secondary)
            HStack {
                TextField("Address", text: $blockText, prompt: Text("spammer@example.com or @example.com"))
                    .onSubmit { block(in: login) }
                Button("Block") { block(in: login) }.disabled(blockText.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            blockedRows(login)
        } header: {
            Text("Blocked addresses")
        }
    }

    @ViewBuilder
    private func blockedRows(_ login: Login?) -> some View {
        if let blocked = model.blocked {
            if blocked.isEmpty {
                Text("You haven’t blocked anyone.").foregroundStyle(.secondary)
            } else {
                ForEach(blocked) { sender in BlockedRow(sender: sender, remove: { unblock(sender, in: login) }) }
            }
        }
    }

    private func block(in login: Login?) {
        let text = blockText.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        Task {
            let ok = await model.act(login, store: store) { client, account in _ = try await client.blockSender(text, account: account) }
            if ok { blockText = "" }
        }
    }

    private func unblock(_ sender: BlockedSender, in login: Login?) {
        Task { _ = await model.act(login, store: store) { client, account in try await client.unblockSender(sender.id, account: account) } }
    }
}

private struct BlockedRow: View {
    let sender: BlockedSender
    let remove: () -> Void

    var body: some View {
        HStack {
            Text(sender.pattern)
            Spacer()
            Button("Remove", action: remove)
        }
    }
}
