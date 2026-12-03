import SwiftUI
import WrenKit

/// Settings → Aliases: the aliases part of the web's "Accounts & forwarding", for one sign-in at a time.
struct AliasesSettings: View {
    @Environment(MailStore.self) private var store
    @State private var loginId: String?
    @State private var model = AliasesModel()
    @State private var deleting: MailAlias?
    @State private var addingSignUp = false
    @State private var note: String?

    var body: some View {
        let logins = store.aliasLogins
        let login = logins.first { $0.id == loginId } ?? logins.first
        Form {
            if let problem = model.problem { Text(problem).foregroundStyle(.red) }
            if logins.count > 1 { picker(logins, selected: login) }
            if let list = model.list {
                addressSection(list, login)
                if list.policy.enabled { AddAliasSection(list: list, login: login, model: model, done: show) }
                if list.policy.throwaway.enabled { signUpSection(list, login) }
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
            noteLabel
        }
        .formStyle(.grouped)
        .frame(minHeight: 480)
        .task(id: login?.id ?? "") { await model.load(login, store: store) }
        .sheet(isPresented: $addingSignUp) {
            SignUpAddressSheet(model: model, login: login, done: show)
        }
        .confirmationDialog(deleteTitle, isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("Delete", role: .destructive) { confirmDelete(in: login) }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var deleteTitle: String { "Remove \(deleting?.address ?? "")? Mail sent to it will bounce." }

    private func picker(_ logins: [Login], selected: Login?) -> some View {
        Picker("Account", selection: Binding(get: { selected?.id }, set: { loginId = $0 })) {
            ForEach(logins) { Text($0.username).tag(Optional($0.id)) }
        }
    }

    @ViewBuilder
    private var noteLabel: some View {
        if let note { Label(note, systemImage: "checkmark.circle").foregroundStyle(.secondary) }
    }

    private func show(_ text: String) {
        note = text
        Task {
            try? await Task.sleep(for: .seconds(4))
            if note == text { note = nil }
        }
    }

    private func addressSection(_ list: AliasList, _ login: Login?) -> some View {
        Section {
            Text(intro(list.policy)).foregroundStyle(.secondary)
            ForEach(list.aliases.filter { !$0.throwaway }) { alias in
                AddressRow(alias: alias, toggle: { setEnabled(alias, $0, in: login) }, delete: { deleting = alias })
            }
        } header: {
            Text("Your addresses")
        }
    }

    private func intro(_ policy: AliasPolicy) -> String {
        if policy.enabled { return "Addresses you receive mail at and can send from. You can add up to \(policy.limit) of your own aliases." }
        return "Addresses you receive mail at and can send from. Administrators manage aliases and groups."
    }

    private func signUpSection(_ list: AliasList, _ login: Login?) -> some View {
        let policy = list.policy.throwaway
        return Section {
            Text("A separate throwaway address for each site you sign up to. If one starts getting spam, you know who leaked it: turn it off and mail sent there bounces.")
                .foregroundStyle(.secondary)
            Button("New Sign-up Address…") { addingSignUp = true }.disabled(policy.used >= policy.limit)
            signUpRows(list, login)
            Text("\(policy.used) of \(policy.limit) used").font(.caption).foregroundStyle(.secondary)
        } header: {
            Text("Sign-up addresses")
        }
    }

    @ViewBuilder
    private func signUpRows(_ list: AliasList, _ login: Login?) -> some View {
        let rows = list.aliases.filter(\.throwaway)
        if rows.isEmpty {
            Text("None yet. Make one the next time a site asks for your email.").foregroundStyle(.secondary)
        } else {
            ForEach(rows) { alias in
                AddressRow(alias: alias, toggle: { setEnabled(alias, $0, in: login) }, delete: { deleting = alias })
            }
        }
    }

    private func setEnabled(_ alias: MailAlias, _ on: Bool, in login: Login?) {
        Task {
            let ok = await model.act(login, store: store) { client, account in try await client.setAlias(alias.id, enabled: on, account: account) }
            if ok { show(on ? "\(alias.address) is on again" : "\(alias.address) is off. Mail sent to it will bounce.") }
        }
    }

    private func confirmDelete(in login: Login?) {
        guard let alias = deleting else { return }
        deleting = nil
        Task {
            let ok = await model.act(login, store: store) { client, account in try await client.deleteAlias(alias.id, account: account) }
            if ok { show("\(alias.address) removed") }
        }
    }
}

/// One address: its name and received line, a switch for an alias, and Delete for one you made.
private struct AddressRow: View {
    let alias: MailAlias
    let toggle: (Bool) -> Void
    let delete: () -> Void

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                title
                detail
            }
            Spacer()
            if alias.isAlias { Toggle("Receive mail at \(alias.address)", isOn: Binding(get: { alias.enabled }, set: toggle)).labelsHidden() }
            if alias.own { Button("Delete", action: delete) }
        }
        .foregroundStyle(alias.enabled ? .primary : .secondary)
    }

    private var title: some View { Text(titleText) }

    /// "Ada <ada@wren.test>" for an address with a name; a sign-up address by itself.
    private var titleText: String {
        if alias.throwaway || alias.name.isEmpty { return alias.throwaway ? alias.address : "<" + alias.address + ">" }
        return alias.name + " <" + alias.address + ">"
    }

    @ViewBuilder
    private var detail: some View {
        if alias.throwaway {
            Text([alias.description, alias.statusText].filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
        } else if alias.isAlias {
            Text(alias.statusText).font(.caption).foregroundStyle(.secondary)
        } else {
            Text("Primary").font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Add Alias: the part before the @, a domain, and a name, with how many are used.
private struct AddAliasSection: View {
    let list: AliasList
    let login: Login?
    let model: AliasesModel
    let done: (String) -> Void
    @Environment(MailStore.self) private var store
    @State private var localPart = ""
    @State private var domain = ""
    @State private var name = ""
    @State private var busy = false

    private var full: Bool { list.policy.used >= list.policy.limit }
    private var chosenDomain: String { domain.isEmpty ? list.policy.domain : domain }

    var body: some View {
        Section {
            TextField("New alias, before the @", text: $localPart, prompt: Text("newsletters")).disabled(full)
            domainPicker
            TextField("Name", text: $name, prompt: Text("Optional")).disabled(full)
            Button("Add Alias") { add() }.disabled(busy || full || localPart.trimmingCharacters(in: .whitespaces).isEmpty)
            Text("\(list.policy.used) of \(list.policy.limit) used").font(.caption).foregroundStyle(.secondary)
        } header: {
            Text("Add an alias")
        }
    }

    @ViewBuilder
    private var domainPicker: some View {
        if list.domains.count > 1 {
            Picker("Domain", selection: Binding(get: { chosenDomain }, set: { domain = $0 })) {
                ForEach(list.domains, id: \.self) { Text("@\($0)").tag($0) }
            }
        } else {
            LabeledContent("Domain", value: "@\(chosenDomain)")
        }
    }

    private func add() {
        let part = localPart.trimmingCharacters(in: .whitespaces).lowercased()
        let other = chosenDomain == list.policy.domain ? nil : chosenDomain
        busy = true
        Task {
            var address = ""
            let ok = await model.act(login, store: store) { client, account in
                address = try await client.createAlias(localPart: part, domain: other, name: name, account: account).address
            }
            busy = false
            if ok { localPart = ""; name = ""; done("\(address) is ready. Mail to it arrives in your inbox.") }
        }
    }
}

/// New Sign-up Address: where it is for, and a note.
private struct SignUpAddressSheet: View {
    let model: AliasesModel
    let login: Login?
    let done: (String) -> Void
    @Environment(MailStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var label = ""
    @State private var note = ""
    @State private var busy = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New sign-up address").font(.headline)
            TextField("Where is it for?", text: $label, prompt: Text("shoe-shop"))
            Text("Becomes the start of the address, followed by four random characters.").font(.caption).foregroundStyle(.secondary)
            TextField("Note (optional)", text: $note, prompt: Text("Signed up for the newsletter"))
            if let problem { Text(problem).font(.callout).foregroundStyle(.red) }
            buttons
        }
        .padding(20)
        .frame(width: 420)
    }

    private var buttons: some View {
        HStack {
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Create") { run() }.keyboardShortcut(.defaultAction)
                .disabled(busy || label.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    private func run() {
        busy = true
        Task {
            var address = ""
            let name = label.trimmingCharacters(in: .whitespaces)
            problem = await model.change(login, store: store) { client, account in
                address = try await client.createSignUpAddress(label: name, description: note, account: account).address
            }
            busy = false
            if problem == nil {
                done("\(address) is ready")
                dismiss()
            }
        }
    }
}
