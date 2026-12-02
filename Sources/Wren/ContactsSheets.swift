import SwiftUI
import WrenKit

/// The sheet over the Contacts window: a contact to add or edit, or a group's name and people.
struct ContactsSheetView: View {
    let model: ContactsModel
    let login: Login
    let which: ContactsSheet
    let close: () -> Void

    var body: some View {
        switch which {
        case .newContact: ContactEditor(model: model, login: login, contact: nil, close: close)
        case .editContact(let c): ContactEditor(model: model, login: login, contact: c, close: close)
        case .newGroup: GroupEditor(model: model, login: login, group: nil, names: true, people: true, close: close)
        case .renameGroup(let g): GroupEditor(model: model, login: login, group: g, names: true, people: false, close: close)
        case .people(let g): GroupEditor(model: model, login: login, group: g, names: false, people: true, close: close)
        }
    }
}

/// Add or edit one contact: name, email, phone, company and notes.
private struct ContactEditor: View {
    let model: ContactsModel
    let login: Login
    let contact: ContactEntry?
    let close: () -> Void
    @State private var form = ContactEntry()
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(contact == nil ? "New Contact" : "Edit Contact").font(.headline)
            fields
            if let problem = model.problem { Text(problem).foregroundStyle(.red).font(.callout) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { close() }.keyboardShortcut(.cancelAction)
                Button("Save") { save() }.keyboardShortcut(.defaultAction).disabled(busy || form.email.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear { start() }
    }

    private var fields: some View {
        Form {
            TextField("Name", text: $form.name)
            TextField("Email", text: $form.email)
            TextField("Phone", text: $form.phone)
            TextField("Company", text: $form.company)
            TextField("Notes", text: $form.notes, axis: .vertical).lineLimit(3...6)
        }
    }

    private func start() {
        model.problem = nil
        form = contact ?? ContactEntry()
    }

    private func save() {
        busy = true
        Task {
            let ok = await model.save(form, was: contact, in: login)
            busy = false
            if ok { close() }
        }
    }
}

/// A group's name and its people, picked from the saved contacts (addresses already in the group but not saved stay).
private struct GroupEditor: View {
    let model: ContactsModel
    let login: Login
    let group: ContactGroup?
    let names: Bool
    let people: Bool
    let close: () -> Void
    @State private var name = ""
    @State private var chosen: Set<String> = []
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            if names { TextField("Group name", text: $name, prompt: Text("Design team")) }
            if people { picker }
            if let problem = model.problem { Text(problem).foregroundStyle(.red).font(.callout) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { close() }.keyboardShortcut(.cancelAction)
                Button("Save") { save() }.keyboardShortcut(.defaultAction).disabled(busy || (names && name.trimmingCharacters(in: .whitespaces).isEmpty))
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear { start() }
    }

    private var title: String {
        if group == nil { return "New Group" }
        return names ? "Rename Group" : "Add or Remove People"
    }

    private var picker: some View {
        List(model.contacts) { c in
            Toggle(isOn: binding(c)) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(c.title).lineLimit(1)
                    if !c.name.isEmpty { Text(c.email).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                }
            }
        }
        .frame(height: 220)
    }

    private func binding(_ c: ContactEntry) -> Binding<Bool> {
        Binding(
            get: { chosen.contains(c.email.lowercased()) },
            set: { on in
                if on { chosen.insert(c.email.lowercased()) } else { chosen.remove(c.email.lowercased()) }
            }
        )
    }

    private func start() {
        model.problem = nil
        name = group?.name ?? ""
        chosen = Set((group?.members ?? []).map { $0.address.lowercased() })
    }

    /// The people to save: the ticked contacts, plus members who aren't saved contacts (so they aren't dropped).
    private func finalMembers() -> [GroupMember] {
        let saved = Set(model.contacts.map { $0.email.lowercased() })
        let kept = (group?.members ?? []).filter { !saved.contains($0.address.lowercased()) && chosen.contains($0.address.lowercased()) }
        let ticked = model.contacts.filter { chosen.contains($0.email.lowercased()) }.map { GroupMember(address: $0.email, name: $0.name.isEmpty ? nil : $0.name) }
        return ticked + kept
    }

    private func save() {
        busy = true
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        Task {
            let ok = await finish(trimmed)
            busy = false
            if ok { close() }
        }
    }

    private func finish(_ trimmed: String) async -> Bool {
        guard let group else { return await model.create(group: trimmed, members: finalMembers(), in: login) }
        return await model.save(group: group, name: names ? trimmed : group.name, members: people ? finalMembers() : nil, in: login)
    }
}
