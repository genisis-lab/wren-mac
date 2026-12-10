import SwiftUI
import WrenKit

/// The compose toolbar's Saved Replies menu: each reply inserts its text at the caret; the last two items save
/// what's written as a new reply and open Settings to manage them.
struct SavedRepliesMenu: View {
    @Environment(MailStore.self) private var store
    @Environment(\.openSettings) private var openSettings
    let login: Login
    let editor: EditorController
    /// Asks the compose window to name and save what's written.
    let saveThis: () -> Void

    init(login: Login, editor: EditorController, saveThis: @escaping () -> Void) {
        self.login = login
        self.editor = editor
        self.saveThis = saveThis
    }

    var body: some View {
        Menu {
            ForEach(login.savedReplies ?? []) { reply in
                Button(reply.name) { editor.insertHTML(reply.html) }
            }
            Divider()
            Button("Save This Message as a Reply…") { saveThis() }
            Button("Manage Saved Replies…") { manage() }
        } label: {
            Label("Saved Replies", systemImage: "doc.text")
        }
        .help("Saved Replies")
        .task(id: login.id) { await store.loadSavedReplies(login) }
    }

    private func manage() {
        UserDefaults.standard.set("composing", forKey: "settingsTab")
        openSettings()
    }
}

/// Asks for a name for the reply being saved.
struct NameReplySheet: View {
    let save: (String) async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var busy = false

    init(name: String, save: @escaping (String) async -> Void) {
        self.save = save
        _name = State(initialValue: name)
    }

    private var canSave: Bool { !busy && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Save as a Reply").font(.headline)
            TextField("Name", text: $name, prompt: Text("Thanks, got it"))
                .onSubmit { run() }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { run() }.keyboardShortcut(.defaultAction).disabled(!canSave)
            }
        }
        .padding(20)
        .frame(width: 340)
    }

    private func run() {
        guard canSave else { return }
        busy = true
        Task {
            await save(name.trimmingCharacters(in: .whitespacesAndNewlines))
            dismiss()
        }
    }
}
