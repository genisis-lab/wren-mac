import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WrenKit

/// What Settings → Encryption does with keys in Wren (Feature.pgpKeys): saved keys of other people, your published
/// key, the backup, and your own key on this Mac (import one, or make one). The words are the web app's.
@MainActor
enum PgpKeyWork {
    private static func account(_ login: Login) throws -> String {
        guard let id = login.personal?.id else { throw NotConnected() }
        return id
    }

    /// Save someone's public key; what to tell the person.
    static func saveOthersKey(_ armored: String, login: Login) async throws -> String {
        let saved = try await login.client.savePgpKey(armored: armored, account: account(login))
        let who = saved.key.emails.first ?? saved.key.name
        return saved.replaced ? "Updated the key for \(who)" : "Saved the key for \(who)"
    }

    /// Keep a private key on this Mac (checked with its passphrase), then back it up.
    static func importOwn(_ armored: String, passphrase: String, login: Login) async throws -> String {
        let account = try account(login)
        let info = try await PGP.shared.keep(login, armored: armored, passphrase: passphrase)
        do {
            _ = try await login.client.setPgpBackup(armored: armored, account: account)
        } catch {
            return "Key imported on this Mac, but the backup failed. \(error.localizedDescription)"
        }
        return "Key imported: \(info.userIds.first ?? info.groupedFingerprint)"
    }

    /// Make a key, keep it on this Mac, back it up and publish its public key.
    static func create(name: String, email: String, passphrase: String, login: Login) async throws -> String {
        let account = try account(login)
        let made = try await PGP.shared.generate(name: name, email: email, passphrase: passphrase)
        _ = try await PGP.shared.keep(login, armored: made.privateKey, passphrase: passphrase)
        do {
            _ = try await login.client.setPgpBackup(armored: made.privateKey, account: account)
        } catch {
            return "Your key is saved on this Mac, but the backup failed. \(error.localizedDescription)"
        }
        do {
            _ = try await login.client.setPgpPublished(armored: made.publicKey, account: account)
        } catch {
            return "Your key is saved on this Mac, but couldn’t be published: \(error.localizedDescription)"
        }
        return "Your key is ready and your public key is published"
    }
}

/// The key sections of one sign-in in Settings → Encryption.
struct PgpKeySections: View {
    let login: Login
    /// The key kept on this Mac, if any.
    let key: PGP.KeyInfo?
    /// Called with the key on this Mac after the person imports or makes one.
    let onKey: (PGP.KeyInfo?) -> Void

    @State private var saved: [PgpKey] = []
    @State private var published: PgpKey?
    @State private var backup: PgpBackup?
    @State private var loaded = false
    @State private var sheet: PgpKeySheet.Mode?
    @State private var busy = false
    @State private var note: String?
    @State private var problem: String?

    var body: some View {
        Section(ownTitle) { ownRows }
        Section("Other People’s Keys") { savedRows }
        if note != nil || problem != nil { Section { messages } }
    }

    private var ownTitle: String { "Your Key — \(login.username)" }

    // MARK: Rows

    @ViewBuilder private var messages: some View {
        if let note { Label(note, systemImage: "checkmark.circle").foregroundStyle(.secondary) }
        if let problem { Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
    }

    /// The first row also loads the keys and shows the sheets, so they hang off one view (not each section).
    @ViewBuilder private var ownRows: some View {
        LabeledContent("Published", value: publishedText)
            .task(id: login.id) { await reload() }
            .sheet(item: $sheet) { mode in PgpKeySheet(mode: mode, login: login) { finished($0) } }
        LabeledContent("Backup", value: backupText)
        if key == nil { importAndCreate } else { keyFiles }
        HStack {
            Spacer()
            if busy { ProgressView().controlSize(.small) }
            publishButtons
            backupButtons
        }
    }

    private var importAndCreate: some View {
        HStack {
            Spacer()
            Button("Import Your Key…") { sheet = .importOwn }
            Button("Create a Key…") { sheet = .create }
                .disabled(backup != nil)
                .help(createHelp)
        }
        .disabled(busy)
    }

    private var createHelp: String {
        backup == nil ? "Make a new key, back it up to Wren and publish it." : "Restore your backed-up key above, or delete the backup first."
    }

    /// The web's Download and Copy buttons for the key on this Mac.
    private var keyFiles: some View {
        HStack {
            Spacer()
            Button("Copy Public Key") { copyPublicKey() }
            Button("Save Public Key…") { savePublicKey() }
            Button("Save Private Key…") { savePrivateKey() }
        }
    }

    @ViewBuilder private var publishButtons: some View {
        if let key, published?.fingerprint != key.fingerprint {
            Button(publishTitle) { run { try await publish() } }.disabled(busy)
        }
        if published != nil {
            Button("Stop Publishing") { run { try await stopPublishing() } }.disabled(busy)
        }
    }

    private var publishTitle: String { published == nil ? "Publish" : "Publish This Key Instead" }

    @ViewBuilder private var backupButtons: some View {
        if let key, backup?.fingerprint != key.fingerprint {
            Button("Back Up to Wren") { run { try await backUp() } }.disabled(busy)
        }
        if backup != nil {
            ConfirmButton(
                title: "Delete Backup", question: "Delete your encrypted server backup?",
                detail: "Other devices will need a copy of your private key to read encrypted mail.", confirm: "Delete Backup"
            ) { run { try await deleteBackup() } }
            .disabled(busy)
        }
    }

    @ViewBuilder private var savedRows: some View {
        if saved.isEmpty && loaded {
            Text("No saved keys yet").foregroundStyle(.secondary)
        }
        ForEach(saved) { k in savedRow(k) }
        HStack {
            Spacer()
            Button("Add Key…") { sheet = .add }
        }
    }

    private func savedRow(_ k: PgpKey) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(Self.title(k))
                Text(Self.grouped(k.fingerprint))
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                if let added = k.createdAt {
                    Text("Added \(added.formatted(date: .abbreviated, time: .omitted))").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            ConfirmButton(
                title: "Delete", question: "Remove the key for \(Self.who(k))?",
                detail: "You won’t be able to send them encrypted mail or check their signatures until you add it again.", confirm: "Delete"
            ) { run { try await delete(k) } }
        }
    }

    // MARK: Text

    private var publishedText: String {
        guard let published else { return "Not published" }
        if let key, key.fingerprint != published.fingerprint { return "A different key is published" }
        return "Your public key is published"
    }

    private var backupText: String {
        guard let backup else { return "No encrypted backup" }
        if let key, key.fingerprint != backup.fingerprint { return "A different key is backed up" }
        return "Encrypted backup saved"
    }

    private static func who(_ k: PgpKey) -> String { k.emails.first ?? k.name }

    private static func title(_ k: PgpKey) -> String {
        let name = k.name.isEmpty ? (k.emails.first ?? "") : k.name
        if k.name.isEmpty || k.emails.isEmpty { return name }
        return "\(name) <\(k.emails.joined(separator: ">, <"))>"
    }

    private static func grouped(_ fingerprint: String) -> String {
        PGP.KeyInfo(fingerprint: fingerprint, userIds: [], publicKey: "").groupedFingerprint
    }

    // MARK: Actions

    private var account: String? { login.personal?.id }

    private func reload() async {
        guard let account else { return }
        saved = (try? await login.client.pgpSavedKeys(account: account)) ?? saved
        published = try? await login.client.pgpPublished(account: account)
        backup = try? await login.client.pgpBackup(account: account)
        loaded = true
    }

    /// Run a change, show its error, and read the server's state again.
    private func run(_ work: @escaping () async throws -> String) {
        busy = true
        note = nil
        problem = nil
        Task {
            do {
                note = try await work()
            } catch {
                problem = error.localizedDescription
            }
            await reload()
            busy = false
        }
    }

    private func finished(_ text: String?) {
        guard let text else { return }
        note = text
        problem = nil
        Task {
            onKey(await PGP.shared.key(login))
            await reload()
        }
    }

    private func copyPublicKey() {
        guard let key else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(key.publicKey, forType: .string)
        show("Public key copied")
    }

    private func savePublicKey() {
        guard let key else { return }
        save(key.publicKey, as: "\(login.username)-public-key.asc", done: "Public key saved")
    }

    /// The private key as kept on this Mac, still protected by its passphrase; only its owner can read the file.
    private func savePrivateKey() {
        guard let armored = PGP.shared.keptPrivateKey(login) else { return }
        save(armored, as: "\(login.username)-private-key.asc", done: "Keep this file somewhere safe. It’s protected by your passphrase; never share it.", privately: true)
    }

    private func save(_ text: String, as name: String, done: String, privately: Bool = false) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = [UTType(filenameExtension: "asc") ?? .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Data(text.utf8).write(to: url, options: .atomic)
            if privately { try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path) }
            show(done)
        } catch {
            problem = error.localizedDescription
        }
    }

    private func show(_ text: String) {
        note = text
        problem = nil
    }

    private func publish() async throws -> String {
        guard let account, let key else { throw NotConnected() }
        _ = try await login.client.setPgpPublished(armored: key.publicKey, account: account)
        return "Your public key is published"
    }

    private func stopPublishing() async throws -> String {
        guard let account else { throw NotConnected() }
        _ = try await login.client.setPgpPublished(armored: nil, account: account)
        return "Your public key is no longer published"
    }

    private func backUp() async throws -> String {
        guard let account, let armored = PGP.shared.keptPrivateKey(login) else { throw NotConnected() }
        _ = try await login.client.setPgpBackup(armored: armored, account: account)
        return "Encrypted key backed up. Use your PGP passphrase to unlock it on another device."
    }

    private func deleteBackup() async throws -> String {
        guard let account else { throw NotConnected() }
        _ = try await login.client.setPgpBackup(armored: nil, account: account)
        return "Server backup deleted. Local copies are unchanged."
    }

    private func delete(_ k: PgpKey) async throws -> String {
        guard let account else { throw NotConnected() }
        try await login.client.deletePgpKey(id: k.id, account: account)
        return "Key removed"
    }
}

/// A button that asks first, with the web's words.
private struct ConfirmButton: View {
    let title: String
    let question: String
    let detail: String
    let confirm: String
    let perform: () -> Void
    @State private var asking = false

    var body: some View {
        Button(title) { asking = true }
            .confirmationDialog(question, isPresented: $asking, titleVisibility: .visible) {
                Button(confirm, role: .destructive, action: perform)
            } message: {
                Text(detail)
            }
    }
}

/// A sheet to add someone's public key, import your own private key, or create one.
struct PgpKeySheet: View {
    enum Mode: Hashable, Identifiable {
        case add, importOwn, create
        var id: Self { self }
    }

    let mode: Mode
    let login: Login
    /// Called with what to tell the person when it worked, or nil when cancelled.
    let done: (String?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var passphrase = ""
    @State private var confirm = ""
    @State private var name = ""
    @State private var email = ""
    @State private var busy = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            Text(help).font(.callout).foregroundStyle(.secondary)
            if mode != .create { keyField }
            if mode == .create { nameFields }
            if mode != .add { passphraseFields }
            if let problem { Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
            buttons
        }
        .padding(20)
        .frame(width: 460)
        .onAppear { fill() }
    }

    /// The web uses the person's own name and address for a new key.
    private func fill() {
        email = login.username
        name = login.personal.flatMap { login.identities[$0.id]?.first?.name } ?? ""
    }

    private var title: String {
        switch mode {
        case .add: "Add Someone’s Public Key"
        case .importOwn: "Import Your PGP Key"
        case .create: "Create a PGP Key"
        }
    }

    private var help: String {
        switch mode {
        case .add: "Paste it (it starts with -----BEGIN PGP PUBLIC KEY BLOCK-----) or choose a key file."
        case .importOwn: "Paste it (it starts with -----BEGIN PGP PRIVATE KEY BLOCK-----) or choose the file you backed it up to. Its passphrase protects it here and in Wren’s backup, and stays on this device."
        case .create: "Your passphrase-protected private key will be backed up to your account for use on other devices. Its passphrase stays on this device."
        }
    }

    private var keyField: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextEditor(text: $text)
                .font(.system(.caption, design: .monospaced))
                .frame(height: 120)
                .border(Color.secondary.opacity(0.4))
            Button("Choose File…") { choose() }.disabled(busy)
        }
    }

    private var nameFields: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Name", text: $name)
            TextField("Email", text: $email)
        }
    }

    private var passphraseFields: some View {
        VStack(alignment: .leading, spacing: 6) {
            SecureField("Passphrase", text: $passphrase)
            if mode == .create {
                SecureField("Confirm passphrase", text: $confirm)
                if mismatch { Text("Passphrases don’t match").font(.caption).foregroundStyle(.red) }
            }
        }
    }

    private var buttons: some View {
        HStack {
            Spacer()
            if busy { ProgressView().controlSize(.small) }
            Button("Cancel", role: .cancel) { cancel() }
            Button(saveTitle) { save() }
                .keyboardShortcut(.defaultAction)
                .disabled(!ready || busy)
        }
    }

    private var saveTitle: String {
        switch mode {
        case .add: "Save Key"
        case .importOwn: "Import Key"
        case .create: "Create Key"
        }
    }

    private var mismatch: Bool { !confirm.isEmpty && confirm != passphrase }

    private var ready: Bool {
        switch mode {
        case .add: !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .importOwn: !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !passphrase.isEmpty
        case .create: !email.isEmpty && !passphrase.isEmpty && passphrase == confirm
        }
    }

    private func cancel() {
        done(nil)
        dismiss()
    }

    /// Read a key file as text (an armored key, .asc or otherwise).
    private func choose() {
        let open = NSOpenPanel()
        let types = ["asc", "gpg", "txt", "key", "pgp"].compactMap { UTType(filenameExtension: $0) }
        open.allowedContentTypes = types + [UTType.plainText]
        guard open.runModal() == .OK, let url = open.url else { return }
        guard let contents = try? String(contentsOf: url, encoding: .utf8) else {
            problem = "That file isn’t an armored (text) key. Export it as ASCII (.asc) and choose that."
            return
        }
        problem = nil
        text = contents
    }

    private func save() {
        busy = true
        problem = nil
        Task {
            do {
                let note = try await work()
                done(note)
                dismiss()
            } catch {
                problem = error.localizedDescription
                busy = false
            }
        }
    }

    private func work() async throws -> String {
        let armored = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch mode {
        case .add: return try await PgpKeyWork.saveOthersKey(armored, login: login)
        case .importOwn: return try await PgpKeyWork.importOwn(armored, passphrase: passphrase, login: login)
        case .create: return try await PgpKeyWork.create(name: name, email: email, passphrase: passphrase, login: login)
        }
    }
}
