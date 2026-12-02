import SwiftUI
import UniformTypeIdentifiers
import WrenKit

/// The Contacts window: the people you saved and your groups, as on the web's Contacts page.
struct ContactsWindow: View {
    @Environment(MailStore.self) private var store
    @State private var model = ContactsModel()

    var body: some View {
        if let login = model.login(in: store) {
            ContactsContent(model: model, login: login, logins: store.logins(with: Feature.contacts))
        } else {
            ContentUnavailableView("No Contacts", systemImage: "person.crop.circle", description: Text("None of your accounts keep contacts."))
                .frame(minWidth: 480, minHeight: 320)
        }
    }
}

enum ContactsSheet: Identifiable {
    case newContact
    case editContact(ContactEntry)
    case newGroup
    case renameGroup(ContactGroup)
    case people(ContactGroup)

    var id: String {
        switch self {
        case .newContact: "new"
        case .editContact(let c): "edit " + c.id
        case .newGroup: "newGroup"
        case .renameGroup(let g): "rename " + g.id
        case .people(let g): "people " + g.id
        }
    }
}

private struct ContactsContent: View {
    @Bindable var model: ContactsModel
    let login: Login
    let logins: [Login]
    @State private var sheet: ContactsSheet?
    @State private var deletingGroup = false
    @State private var deletingContacts = false
    @State private var importing = false

    var body: some View {
        NavigationSplitView {
            ContactsSidebar(model: model, login: login, logins: logins, sheet: sheetBinding, deleting: $deletingGroup)
        } detail: {
            ContactsList(model: model, login: login, sheet: sheetBinding, deleting: $deletingContacts)
        }
        .navigationTitle("Contacts")
        .frame(minWidth: 760, minHeight: 440)
        .searchable(text: $model.search, prompt: "Search contacts")
        .toolbar { ContactsToolbar(model: model, login: login, sheet: sheetBinding, importing: $importing) }
        .task(id: login.id) { await model.reload(login) }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.vCard, .plainText]) { picked($0) }
        // A sheet shows its own problem; one left over when it closes isn't shown again.
        .sheet(item: $sheet, onDismiss: { model.problem = nil }) { which in
            ContactsSheetView(model: model, login: login, which: which) { sheet = nil }
        }
        .modifier(ContactsDialogs(model: model, login: login, deletingGroup: $deletingGroup, deletingContacts: $deletingContacts, sheetShown: sheet != nil))
    }

    private var sheetBinding: Binding<ContactsSheet?> { $sheet }

    private func picked(_ result: Result<URL, Error>) {
        guard case .success(let url) = result else { return }
        Task { await model.importFile(url, in: login) }
    }
}

/// The Contacts window's confirmations, and the alert for what the server refused.
private struct ContactsDialogs: ViewModifier {
    let model: ContactsModel
    let login: Login
    @Binding var deletingGroup: Bool
    @Binding var deletingContacts: Bool
    let sheetShown: Bool

    func body(content: Content) -> some View {
        content
            .confirmationDialog(groupTitle, isPresented: $deletingGroup) {
                Button("Delete", role: .destructive) { deleteGroup() }
            } message: {
                Text("The contacts in it stay.")
            }
            .confirmationDialog(contactsTitle, isPresented: $deletingContacts) {
                Button("Delete", role: .destructive) { deleteContacts() }
            }
            .alert("Contacts", isPresented: hasProblem) {
                Button("OK") { model.problem = nil }
            } message: {
                Text(model.problem ?? "")
            }
    }

    private var groupTitle: String { "Delete the group “" + (model.group?.name ?? "") + "”?" }

    private var contactsTitle: String {
        model.selection.count == 1 ? "Delete this contact?" : "Delete \(model.selection.count) contacts?"
    }

    private var hasProblem: Binding<Bool> {
        Binding(get: { model.problem != nil && !sheetShown }, set: { if !$0 { model.problem = nil } })
    }

    private func deleteGroup() {
        guard let group = model.group else { return }
        Task { await model.delete(group: group, in: login) }
    }

    private func deleteContacts() {
        let ids = Array(model.selection)
        Task { await model.delete(ids, in: login) }
    }
}

private struct ContactsSidebar: View {
    @Bindable var model: ContactsModel
    let login: Login
    let logins: [Login]
    @Binding var sheet: ContactsSheet?
    @Binding var deleting: Bool

    var body: some View {
        List(selection: placeBinding) {
            if logins.count > 1 { accountPicker }
            Label("All Contacts", systemImage: "person.2").tag(ContactsPlace.all)
            Section("Groups") {
                ForEach(model.groups) { group in
                    Label(group.name, systemImage: "person.3")
                        .tag(ContactsPlace.group(group.id))
                        .contextMenu { menu(group) }
                }
            }
        }
        .navigationSplitViewColumnWidth(min: 170, ideal: 200)
        .safeAreaInset(edge: .bottom) { newGroup }
    }

    private var placeBinding: Binding<ContactsPlace?> {
        Binding(get: { model.place }, set: { if let place = $0 { model.place = place } })
    }

    private var accountPicker: some View {
        Picker("Account", selection: Binding(get: { login.id }, set: { model.loginId = $0; model.place = .all; model.loaded = false })) {
            ForEach(logins) { Text($0.username).tag($0.id) }
        }
        .labelsHidden()
    }

    private var newGroup: some View {
        Button("New Group") { sheet = .newGroup }
            .buttonStyle(.borderless)
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func menu(_ group: ContactGroup) -> some View {
        Button("Rename…") { sheet = .renameGroup(group) }
        Button("Add or Remove People…") { sheet = .people(group) }
        Divider()
        Button("Delete Group…") {
            model.place = .group(group.id)
            deleting = true
        }
    }
}

private struct ContactsList: View {
    @Bindable var model: ContactsModel
    let login: Login
    @Binding var sheet: ContactsSheet?
    @Binding var deleting: Bool

    var body: some View {
        Group {
            if model.rows.isEmpty { empty } else { table }
        }
        .safeAreaInset(edge: .bottom) { status }
    }

    private var table: some View {
        List(model.rows, selection: $model.selection) { row in
            ContactRow(contact: row)
                .tag(row.id)
                .contextMenu { menu(row) }
        }
        .onKeyPress(.return) { editSelected() }
    }

    private var empty: some View {
        let title = model.search.isEmpty ? (model.group == nil ? "No contacts yet" : "No one in this group yet") : "No matches"
        let note = model.group == nil
            ? "People you add here are trusted by the spam filter and can be used for vacation replies."
            : "Use Add or Remove People… to fill it."
        return ContentUnavailableView(title, systemImage: "person.2", description: Text(model.loaded ? note : ""))
    }

    @ViewBuilder
    private var status: some View {
        if let notice = model.notice {
            Text(notice)
                .font(.callout)
                .padding(8)
                .frame(maxWidth: .infinity)
                .background(.bar)
                .task(id: notice) {
                    try? await Task.sleep(for: .seconds(4))
                    if model.notice == notice { model.notice = nil }
                }
        }
    }

    @ViewBuilder
    private func menu(_ row: ContactEntry) -> some View {
        let people = pickedPeople(including: row)
        Button("Edit…") { sheet = .editContact(row) }
            .disabled(!row.saved || row.id.hasPrefix(ContactsModel.bare))
        Menu("Add to Group") {
            ForEach(model.groups) { g in
                Button(g.name) { Task { await model.addToGroup(people, g, in: login) } }
            }
        }
        .disabled(model.groups.isEmpty)
        if model.group != nil {
            Button("Remove from Group") { Task { await model.removeFromGroup(people, in: login) } }
        }
        Divider()
        Button("Delete…") {
            model.selection = Set(people.map(\.id))
            deleting = true
        }
        .disabled(people.contains { $0.id.hasPrefix(ContactsModel.bare) })
    }

    /// The selected rows when the one clicked is among them, else just that one.
    private func pickedPeople(including row: ContactEntry) -> [ContactEntry] {
        model.selection.contains(row.id) ? model.entries(model.selection) : [row]
    }

    private func editSelected() -> KeyPress.Result {
        guard model.selection.count == 1, let row = model.entries(model.selection).first, !row.id.hasPrefix(ContactsModel.bare) else { return .ignored }
        sheet = .editContact(row)
        return .handled
    }
}

private struct ContactRow: View {
    let contact: ContactEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(contact.title).lineLimit(1)
            if !contact.name.isEmpty { Text(contact.email).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
        }
    }
}

private struct ContactsToolbar: ToolbarContent {
    @Bindable var model: ContactsModel
    let login: Login
    @Binding var sheet: ContactsSheet?
    @Binding var importing: Bool

    var body: some ToolbarContent {
        ToolbarItemGroup {
            Button { sheet = .newContact } label: { Label("New Contact", systemImage: "person.badge.plus") }
            Button { sheet = .newGroup } label: { Label("New Group", systemImage: "person.3") }
            Menu {
                addMenu
                if model.group != nil {
                    Button("Remove from Group") { Task { await model.removeFromGroup(model.entries(model.selection), in: login) } }
                        .disabled(model.selection.isEmpty)
                }
            } label: {
                Label("Groups", systemImage: "ellipsis.circle")
            }
            Menu {
                Button("Import…") { importing = true }
                Button("Export…") { export() }
            } label: {
                Label("Import or Export", systemImage: "square.and.arrow.up.on.square")
            }
        }
    }

    @ViewBuilder
    private var addMenu: some View {
        Menu("Add Selected to Group") {
            ForEach(model.groups) { g in
                Button(g.name) { Task { await model.addToGroup(model.entries(model.selection), g, in: login) } }
            }
        }
        .disabled(model.selection.isEmpty || model.groups.isEmpty)
    }

    private func export() {
        Task {
            guard let text = await model.exportText(from: login) else { return }
            let save = NSSavePanel()
            save.nameFieldStringValue = "Contacts.vcf"
            save.allowedContentTypes = [.vCard]
            save.canCreateDirectories = true
            guard save.runModal() == .OK, let url = save.url else { return }
            do {
                try text.write(to: url, atomically: true, encoding: .utf8)
                model.notice = "Saved \(url.lastPathComponent)"
            } catch {
                model.problem = error.localizedDescription
            }
        }
    }
}
