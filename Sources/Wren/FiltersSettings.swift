import SwiftUI
import WrenKit

/// Settings → Rules: the web's filters, as a table, for one sign-in at a time.
struct FiltersSettings: View {
    @Environment(MailStore.self) private var store
    @State private var loginId: String?
    @State private var model = FiltersModel()
    @State private var editing: FilterEdit?
    @State private var deleting: MailFilter?
    @State private var selection: String?

    var body: some View {
        let logins = store.filterLogins
        let login = logins.first { $0.id == loginId } ?? logins.first
        Form {
            if let problem = model.problem { Text(problem).foregroundStyle(.red) }
            if logins.count > 1 { picker(logins, selected: login) }
            Section {
                Text("Automatically label, archive, star, forward or delete incoming mail.").foregroundStyle(.secondary)
                rulesTable(login)
                buttons(login)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .task(id: login?.id ?? "") { await model.load(login, store: store) }
        .sheet(item: $editing) { edit in
            FilterEditor(edit: edit, labels: labels(login)) { await save(edit, in: login, filter: $0) }
        }
        .confirmationDialog("Remove this rule?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("Remove", role: .destructive) { confirmDelete(in: login) }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func picker(_ logins: [Login], selected: Login?) -> some View {
        Picker("Account", selection: Binding(get: { selected?.id }, set: { loginId = $0; selection = nil })) {
            ForEach(logins) { Text($0.username).tag(Optional($0.id)) }
        }
    }

    /// The account's labels: mailboxes without a role.
    private func labels(_ login: Login?) -> [Mailbox] {
        guard let login, let account = login.personal else { return [] }
        return (login.mailboxes[account.id] ?? []).filter { $0.role == nil }
    }

    private var selectedFilter: MailFilter? {
        model.filters?.first { $0.id == selection }
    }

    private func rulesTable(_ login: Login?) -> some View {
        Table(model.filters ?? [], selection: $selection) {
            TableColumn("Active") { filter in
                Toggle("Active", isOn: Binding(get: { filter.enabled }, set: { setEnabled(filter, $0, in: login) }))
                    .labelsHidden()
                    .disabled(!filter.canEdit)
            }
            .width(50)
            TableColumn("Description") { filter in
                Text(Self.description(of: filter)).lineLimit(1)
            }
        }
        .contextMenu(forSelectionType: String.self) { _ in
            EmptyView()
        } primaryAction: { ids in
            if let id = ids.first, let filter = model.filters?.first(where: { $0.id == id }), filter.canEdit {
                editing = FilterEdit(filter: filter)
            }
        }
        .frame(height: 260)
        .overlay {
            if model.filters == nil {
                ProgressView()
            } else if model.filters?.isEmpty == true {
                Text("No rules yet.").foregroundStyle(.secondary)
            }
        }
    }

    /// The rule's name, or what it matches when it has none.
    static func description(of filter: MailFilter) -> String {
        let name = filter.name.trimmingCharacters(in: .whitespaces)
        if !name.isEmpty { return name }
        let summary = filter.whenText()
        return summary.isEmpty ? "Untitled rule" : summary
    }

    private func buttons(_ login: Login?) -> some View {
        let filter = selectedFilter
        let usable = filter?.canEdit == true
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button("Add Rule…") { editing = FilterEdit(filter: nil) }
                Button("Edit…") { if let filter { editing = FilterEdit(filter: filter) } }.disabled(!usable)
                Button("Duplicate") { if let filter { duplicate(filter, in: login) } }.disabled(!usable)
                Button("Remove") { deleting = filter }.disabled(!usable)
            }
            if filter != nil && !usable {
                Text("Rules that forward mail are changed on Wren on the web.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func duplicate(_ filter: MailFilter, in login: Login?) {
        var copy = filter
        copy.id = ""
        copy.name = Self.description(of: filter) + " copy"
        Task { _ = await model.act(login, store: store) { client, account in _ = try await client.createFilter(copy, account: account) } }
    }

    private func setEnabled(_ filter: MailFilter, _ on: Bool, in login: Login?) {
        var changed = filter
        changed.enabled = on
        Task { _ = await model.act(login, store: store) { client, account in try await client.updateFilter(changed, was: filter, account: account) } }
    }

    private func confirmDelete(in login: Login?) {
        guard let filter = deleting else { return }
        deleting = nil
        selection = nil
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
