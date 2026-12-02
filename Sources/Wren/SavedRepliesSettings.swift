import SwiftUI
import WrenKit

/// Settings → Saved Replies: the canned responses in the compose toolbar, for one sign-in at a time.
struct SavedRepliesSettings: View {
    @Environment(MailStore.self) private var store
    @State private var loginId: String?
    @State private var editing: ReplyEdit?
    @State private var deleting: SavedReply?
    /// A short note after a change, shown for a moment.
    @State private var note: String?

    var body: some View {
        let logins = store.savedReplyLogins
        let login = logins.first { $0.id == loginId } ?? logins.first
        Form {
            if logins.isEmpty {
                Text("Saved replies need a newer Wren server.").foregroundStyle(.secondary)
            } else {
                if logins.count > 1 { picker(logins, selected: login) }
                header
                list(login)
            }
        }
        .formStyle(.grouped)
        .frame(minHeight: 320)
        .task(id: login?.id ?? "") { await store.loadSavedReplies(login) }
        .sheet(item: $editing) { edit in
            SavedReplyEditor(edit: edit) { await save(edit, in: login, name: $0, text: $1) }
        }
        .confirmationDialog(deleteTitle, isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("Delete", role: .destructive) { confirmDelete(in: login) }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var deleteTitle: String { "Delete the saved reply “\(deleting?.name ?? "")”?" }

    private func picker(_ logins: [Login], selected: Login?) -> some View {
        Picker("Account", selection: Binding(get: { selected?.id }, set: { loginId = $0 })) {
            ForEach(logins) { Text($0.username).tag(Optional($0.id)) }
        }
    }

    private var header: some View {
        Section {
            Text("Text you send often. Insert one from the compose toolbar (the page icon), or save a message you’re writing as a new one.")
                .foregroundStyle(.secondary)
            Button("New Reply") { editing = ReplyEdit(reply: nil) }
            noteLabel
        } header: {
            Text("Saved replies")
        }
    }

    @ViewBuilder
    private var noteLabel: some View {
        if let note { Label(note, systemImage: "checkmark.circle").foregroundStyle(.secondary) }
    }

    private func show(_ text: String) {
        note = text
        Task {
            try? await Task.sleep(for: .seconds(3))
            if note == text { note = nil }
        }
    }

    @ViewBuilder
    private func list(_ login: Login?) -> some View {
        if let replies = login?.savedReplies {
            if replies.isEmpty {
                Text("No saved replies yet").foregroundStyle(.secondary)
            } else {
                Section {
                    ForEach(replies) { reply in row(reply) }
                }
            }
        } else {
            ProgressView().frame(maxWidth: .infinity)
        }
    }

    private func row(_ reply: SavedReply) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(reply.name)
                Text(Self.preview(reply.html)).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Button("Edit") { editing = ReplyEdit(reply: reply) }
            Button("Delete") { deleting = reply }
        }
    }

    /// The reply's text on one line.
    static func preview(_ html: String) -> String {
        MailStore.replyText(html).replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
    }

    private func confirmDelete(in login: Login?) {
        guard let reply = deleting else { return }
        deleting = nil
        Task {
            if await store.deleteSavedReply(reply, in: login) { show("Saved reply deleted") }
        }
    }

    /// Save from the editor: a new reply, or only what changed in an existing one (so formatting stays when only
    /// the name changed). False keeps the sheet open.
    private func save(_ edit: ReplyEdit, in login: Login?, name: String, text: String) async -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let reply = edit.reply else {
            return await store.createSavedReply(name: name, html: MailStore.replyHTML(fromText: text), in: login)
        }
        let newName = name == reply.name ? nil : name
        let newHTML = text == edit.text ? nil : MailStore.replyHTML(fromText: text)
        if newName == nil && newHTML == nil { return true }
        return await store.updateSavedReply(reply, name: newName, html: newHTML, in: login)
    }
}

/// A reply being made or changed (nil for a new one).
struct ReplyEdit: Identifiable {
    let id = UUID()
    let reply: SavedReply?

    /// Its text without tags, as the editor starts.
    var text: String { reply.map { MailStore.replyText($0.html) } ?? "" }
}

/// The New / Edit saved reply sheet: a name and plain text.
struct SavedReplyEditor: View {
    let edit: ReplyEdit
    let save: (String, String) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var text: String
    @State private var busy = false

    init(edit: ReplyEdit, save: @escaping (String, String) async -> Bool) {
        self.edit = edit
        self.save = save
        _name = State(initialValue: edit.reply?.name ?? "")
        _text = State(initialValue: edit.text)
    }

    private var canSave: Bool {
        !busy && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(edit.reply == nil ? "New saved reply" : "Edit saved reply").font(.headline)
            TextField("Name", text: $name, prompt: Text("Thanks, got it"))
            Text("Text").font(.subheadline)
            TextEditor(text: $text)
                .font(.body)
                .frame(minHeight: 140)
                .overlay(alignment: .topLeading) { placeholder }
            buttons
        }
        .padding(20)
        .frame(width: 420)
    }

    @ViewBuilder
    private var placeholder: some View {
        if text.isEmpty {
            Text("Write the reply…").foregroundStyle(.tertiary).padding(.leading, 5).padding(.top, 1).allowsHitTesting(false)
        }
    }

    private var buttons: some View {
        HStack {
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Save") { run() }.keyboardShortcut(.defaultAction).disabled(!canSave)
        }
    }

    private func run() {
        busy = true
        Task {
            let ok = await save(name, text)
            busy = false
            if ok { dismiss() }
        }
    }
}
