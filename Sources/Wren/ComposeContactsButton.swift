import SwiftUI
import WrenKit

/// The small plus button at the end of the To and Cc rows: a popover of the account's contacts; choosing one adds
/// the address to the field.
struct ContactsButton: View {
    let draft: Draft
    @Binding var text: String
    @Environment(MailStore.self) private var store
    @State private var showing = false
    @State private var contacts: [ContactEntry] = []
    @State private var loaded = false
    @State private var search = ""

    var body: some View {
        Button { showing = true } label: {
            Image(systemName: "plus.circle")
        }
        .buttonStyle(.borderless)
        .help("Add Contacts")
        .accessibilityLabel("Add Contacts")
        .popover(isPresented: $showing, arrowEdge: .bottom) { list }
    }

    private var matches: [ContactEntry] {
        let q = search.trimmingCharacters(in: .whitespaces)
        if q.isEmpty { return contacts }
        return contacts.filter { $0.name.localizedCaseInsensitiveContains(q) || $0.email.localizedCaseInsensitiveContains(q) }
    }

    private var list: some View {
        VStack(spacing: 0) {
            TextField("Search", text: $search)
                .textFieldStyle(.roundedBorder)
                .padding(8)
            Divider()
            if !loaded {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if matches.isEmpty {
                Text(contacts.isEmpty ? "No Contacts" : "No Results")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(matches) { contact in row(contact) }
                    }
                    .padding(4)
                }
            }
        }
        .frame(width: 300, height: 320)
        .task {
            contacts = await store.savedContacts(for: draft)
            loaded = true
        }
    }

    private func row(_ contact: ContactEntry) -> some View {
        Button { add(contact) } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(contact.name.isEmpty ? contact.email : contact.name).lineLimit(1)
                if !contact.name.isEmpty {
                    Text(contact.email).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(contact.email)
    }

    private func add(_ contact: ContactEntry) {
        let address = EmailAddress(name: contact.name.isEmpty ? nil : contact.name, email: contact.email)
        let current = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if current.isEmpty {
            text = address.formatted + ", "
        } else if current.hasSuffix(",") || current.hasSuffix(";") {
            text = current + " " + address.formatted + ", "
        } else {
            text = current + ", " + address.formatted + ", "
        }
    }
}
