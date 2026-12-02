import SwiftUI
import WrenKit

/// Settings → Filters: the web's "Filters and blocked", for one sign-in at a time.
struct FiltersSettings: View {
    @Environment(MailStore.self) private var store
    @State private var loginId: String?
    @State private var model = FiltersModel()
    @State private var editing: FilterEdit?
    @State private var deleting: MailFilter?
    @State private var blockText = ""

    var body: some View {
        let logins = store.filterLogins
        let login = logins.first { $0.id == loginId } ?? logins.first
        Form {
            if let problem = model.problem { Text(problem).foregroundStyle(.red) }
            if logins.count > 1 { picker(logins, selected: login) }
            if login?.personal?.has(Feature.filters) == true { filtersSection(login) }
            if login?.personal?.has(Feature.blocked) == true { blockedSection(login) }
        }
        .formStyle(.grouped)
        .frame(minHeight: 360)
        .task(id: login?.id ?? "") { await model.load(login, store: store) }
        .sheet(item: $editing) { edit in
            FilterEditor(edit: edit, labels: labels(login)) { await save(edit, in: login, filter: $0) }
        }
        .confirmationDialog(deleteTitle, isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("Delete", role: .destructive) { confirmDelete(in: login) }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var deleteTitle: String { "Delete this filter?" }

    private func picker(_ logins: [Login], selected: Login?) -> some View {
        Picker("Account", selection: Binding(get: { selected?.id }, set: { loginId = $0 })) {
            ForEach(logins) { Text($0.username).tag(Optional($0.id)) }
        }
    }

    /// The account's labels: mailboxes without a role.
    private func labels(_ login: Login?) -> [Mailbox] {
        guard let login, let account = login.personal else { return [] }
        return (login.mailboxes[account.id] ?? []).filter { $0.role == nil }
    }

    private func filtersSection(_ login: Login?) -> some View {
        Section {
            Text("Automatically label, archive, star, forward or delete incoming mail.").foregroundStyle(.secondary)
            Button("New Filter…") { editing = FilterEdit(filter: nil) }
            filterRows(login)
        } header: {
            Text("Filters")
        }
    }

    @ViewBuilder
    private func filterRows(_ login: Login?) -> some View {
        if let filters = model.filters {
            if filters.isEmpty {
                Text("No filters yet.").foregroundStyle(.secondary)
            } else {
                ForEach(filters) { filter in FilterRow(filter: filter, labels: labels(login), toggle: { setEnabled(filter, $0, in: login) }, edit: { editing = FilterEdit(filter: filter) }, delete: { deleting = filter }) }
            }
        } else {
            ProgressView().frame(maxWidth: .infinity)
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

    private func setEnabled(_ filter: MailFilter, _ on: Bool, in login: Login?) {
        var changed = filter
        changed.enabled = on
        Task { _ = await model.act(login, store: store) { client, account in try await client.updateFilter(changed, was: filter, account: account) } }
    }

    private func confirmDelete(in login: Login?) {
        guard let filter = deleting else { return }
        deleting = nil
        Task { _ = await model.act(login, store: store) { client, account in try await client.deleteFilter(filter.id, account: account) } }
    }

    /// Save from the editor; the server's words keep the sheet open and show in it.
    private func save(_ edit: FilterEdit, in login: Login?, filter: MailFilter) async -> String? {
        await model.change(login, store: store) { client, account in
            if let old = edit.filter {
                try await client.updateFilter(filter, was: old, account: account)
            } else {
                _ = try await client.createFilter(filter, account: account)
            }
        }
    }
}

/// A filter being made or changed (nil for a new one).
struct FilterEdit: Identifiable {
    let id = UUID()
    let filter: MailFilter?
}

/// One filter in the list: what it matches, what it does, and its switch and buttons.
private struct FilterRow: View {
    let filter: MailFilter
    let labels: [Mailbox]
    let toggle: (Bool) -> Void
    let edit: () -> Void
    let delete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top) {
                text
                Spacer()
                Toggle("Enabled", isOn: Binding(get: { filter.enabled }, set: toggle))
                    .labelsHidden().disabled(!filter.canEdit)
                Button("Edit…", action: edit).disabled(!filter.canEdit)
                Button("Delete", action: delete)
            }
            if !filter.canEdit {
                Text("Filters that forward mail are changed on Wren on the web").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var text: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Matches: \(filter.whenText())").lineLimit(2)
            Text("Do this: \(then)").lineLimit(2)
        }
    }

    private var then: String {
        let text = filter.thenText(labels: labels)
        return text.isEmpty ? "—" : text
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

/// The New Filter / Edit Filter sheet: the web's criteria and actions.
struct FilterEditor: View {
    let edit: FilterEdit
    let labels: [Mailbox]
    let save: (MailFilter) async -> String?
    @Environment(\.dismiss) private var dismiss
    @State private var filter: MailFilter
    @State private var busy = false
    @State private var problem: String?

    init(edit: FilterEdit, labels: [Mailbox], save: @escaping (MailFilter) async -> String?) {
        self.edit = edit
        self.labels = labels
        self.save = save
        _filter = State(initialValue: edit.filter ?? MailFilter())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(edit.filter == nil ? "New Filter" : "Edit Filter").font(.headline)
            Form {
                criteriaSection
                actionsSection
                Section { Toggle("Filter enabled", isOn: $filter.enabled) }
            }
            .formStyle(.grouped)
            if let problem { Text(problem).font(.callout).foregroundStyle(.red) }
            buttons
        }
        .padding(20)
        .frame(width: 460, height: 560)
    }

    private var criteriaSection: some View {
        Section("When a message arrives that matches") {
            TextField("From", text: text(\.from), prompt: Text("boss@company.com"))
            TextField("To", text: text(\.to), prompt: Text("team@"))
            TextField("Subject", text: text(\.subject))
            TextField("Has the words", text: text(\.hasWords), prompt: Text("Separate alternatives with OR"))
            TextField("Doesn’t have", text: text(\.doesNotHave))
            Toggle("Has attachment", isOn: attachment)
        }
    }

    private var actionsSection: some View {
        Section("Do this") {
            Toggle("Skip the Inbox (Archive it)", isOn: flag(\.skipInbox))
            Toggle("Mark as read", isOn: flag(\.markRead))
            Toggle("Star it", isOn: flag(\.star))
            Toggle("Always mark it as important", isOn: flag(\.important))
            Toggle("Delete it", isOn: flag(\.trash))
            Toggle("Never send it to Spam", isOn: flag(\.neverSpam))
            Toggle("Always send it to Spam", isOn: flag(\.alwaysSpam))
            labelPicker
        }
    }

    private var labelPicker: some View {
        Picker("Apply the label", selection: labelId) {
            Text("Choose label…").tag("")
            ForEach(labels) { Text($0.name).tag($0.id) }
        }
    }

    private var buttons: some View {
        HStack {
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button(edit.filter == nil ? "Create Filter" : "Update Filter") { run() }
                .keyboardShortcut(.defaultAction).disabled(busy)
        }
    }

    private func text(_ path: WritableKeyPath<MailFilter.Criteria, String?>) -> Binding<String> {
        Binding(get: { filter.criteria[keyPath: path] ?? "" }, set: { filter.criteria[keyPath: path] = $0 })
    }

    private var attachment: Binding<Bool> {
        Binding(get: { filter.criteria.hasAttachment == true }, set: { filter.criteria.hasAttachment = $0 ? true : nil })
    }

    private func flag(_ path: WritableKeyPath<MailFilter.Actions, Bool?>) -> Binding<Bool> {
        Binding(get: { filter.actions[keyPath: path] == true }, set: { filter.actions[keyPath: path] = $0 ? true : nil })
    }

    private var labelId: Binding<String> {
        Binding(get: { filter.actions.labelId ?? "" }, set: { filter.actions.labelId = $0.isEmpty ? nil : $0 })
    }

    private func run() {
        busy = true
        problem = nil
        Task {
            problem = await save(filter)
            busy = false
            if problem == nil { dismiss() }
        }
    }
}
