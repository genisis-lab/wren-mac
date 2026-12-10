import AppKit
import SwiftUI
import WrenKit

struct SettingsView: View {
    /// Opens on the tab last used, as Mac apps do (and lets the screenshot run pick one).
    @AppStorage("settingsTab") private var tab = "general"
    @Environment(MailStore.self) private var store

    var body: some View {
        // Mail's order: General, Accounts, Junk, Viewing, Composing, Signatures, Rules, then Wren's own.
        TabView(selection: $tab) {
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag("general")
            AccountSettings()
                .tabItem { Label("Accounts", systemImage: "person.crop.circle") }
                .tag("account")
            if !store.blockedLogins.isEmpty {
                JunkSettings()
                    .tabItem { Label("Junk", systemImage: "xmark.bin") }
                    .tag("junk")
            }
            FontsSettings()
                .tabItem { Label("Fonts & Colors", systemImage: "textformat") }
                .tag("fonts")
            ViewingSettings()
                .tabItem { Label("Viewing", systemImage: "eyeglasses") }
                .tag("viewing")
            ComposingSettings()
                .tabItem { Label("Composing", systemImage: "square.and.pencil") }
                .tag("composing")
            SignatureSettings()
                .tabItem { Label("Signatures", systemImage: "signature") }
                .tag("signatures")
            if !store.filterLogins.isEmpty {
                FiltersSettings()
                    .tabItem { Label("Rules", systemImage: "line.3.horizontal.decrease.circle") }
                    .tag("filters")
            }
            if !store.aliasLogins.isEmpty {
                AliasesSettings()
                    .tabItem { Label("Aliases", systemImage: "at") }
                    .tag("aliases")
            }
            OutOfOfficeSettings()
                .tabItem { Label("Out of Office", systemImage: "airplane") }
                .tag("vacation")
            EncryptionSettings()
                .tabItem { Label("Encryption", systemImage: "lock") }
                .tag("encryption")
        }
        // Wide enough for every tab's button, so none hides behind the toolbar's ».
        .frame(width: 860)
    }
}

struct GeneralSettings: View {
    @Environment(MailStore.self) private var store
    @State private var current = GeneralSettings.defaultApp
    @AppStorage("notifyNewMail") private var notifyNewMail = true
    @AppStorage("notifyScope") private var notifyScope = "inbox"
    @AppStorage("newMailSound") private var newMailSound = MailStore.newMailSound
    @AppStorage("dockBadgeScope") private var dockBadgeScope = "inboxes"
    @AppStorage("keyboardShortcuts") private var keyboardShortcuts = true
    private let updates = Updates.shared

    /// The app that opens mailto: links now.
    private static var defaultApp: URL? {
        URL(string: "mailto:").flatMap { NSWorkspace.shared.urlForApplication(toOpen: $0) }
    }

    private var isWren: Bool { current?.standardizedFileURL == Bundle.main.bundleURL.standardizedFileURL }

    var body: some View {
        Form {
            LabeledContent("Default email app") {
                if isWren {
                    Text("Wren")
                } else {
                    VStack(alignment: .trailing, spacing: 6) {
                        if let current { Text(FileManager.default.displayName(atPath: current.path)).foregroundStyle(.secondary) }
                        Button("Make Wren the Default") { makeDefault() }
                    }
                }
            }
            Text("Email links in other apps and on the web open a new message in your default email app.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Section("Notifications") {
                Toggle("Show a notification when new mail arrives", isOn: $notifyNewMail)
                notifyScopePicker
                soundPicker
                HStack {
                    Text("macOS also asks whether Wren may show notifications.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Notification Settings…") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") { NSWorkspace.shared.open(url) }
                    }
                }
            }
            Section("Dock") {
                dockPicker
            }
            Section("Updates") {
                Toggle("Automatically check for updates", isOn: Binding(
                    get: { updates.automaticallyChecks },
                    set: { updates.setAutomaticallyChecks($0) }
                ))
                .disabled(!updates.isConfigured)
                Text("Checks GitHub hourly while Wren is running. You choose when to install an update.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Check for Updates…") { updates.check() }
                    .disabled(!updates.canCheck)
            }
            Section("Keyboard") {
                Toggle("Keyboard shortcuts", isOn: $keyboardShortcuts)
                Text("One-key shortcuts in the main window, such as j and k, e to archive and c to write. Press ? for the list.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var notifyScopePicker: some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker("New message notifications", selection: $notifyScope) {
                Text("Inbox").tag("inbox")
                Text("Primary tab only").tag("primary")
                Text("People in my Contacts").tag("contacts")
            }
            .disabled(!notifyNewMail)
            Text("Primary tab only applies when Inbox tabs are on.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var soundPicker: some View {
        Picker("New messages sound", selection: soundChoice) {
            Text("None").tag("none")
            Text("Default").tag("default")
            Divider()
            ForEach(GeneralSettings.systemSounds, id: \.self) { name in
                Text(name).tag(name)
            }
        }
        .disabled(!notifyNewMail)
    }

    /// Choosing a sound plays it.
    private var soundChoice: Binding<String> {
        Binding(
            get: { newMailSound },
            set: { choice in
                newMailSound = choice
                if choice != "none", choice != "default" { NSSound(named: NSSound.Name(choice))?.play() }
            }
        )
    }

    private var dockPicker: some View {
        Picker("Dock unread count", selection: dockChoice) {
            Text("Inboxes").tag("inboxes")
            Text("None").tag("none")
        }
    }

    private var dockChoice: Binding<String> {
        Binding(
            get: { dockBadgeScope },
            set: { choice in
                dockBadgeScope = choice
                UserDefaults.standard.set(choice, forKey: "dockBadgeScope")
                store.updateDockBadge()
            }
        )
    }

    private static let systemSounds: [String] = [
        "Basso", "Blow", "Bottle", "Frog", "Funk", "Glass", "Hero",
        "Morse", "Ping", "Pop", "Purr", "Sosumi", "Submarine", "Tink",
    ]

    private func makeDefault() {
        Task {
            // macOS asks the person to confirm.
            try? await NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpenURLsWithScheme: "mailto")
            current = GeneralSettings.defaultApp
        }
    }
}

/// The automatic reply Wren sends while you're away, for one sign-in at a time.
struct OutOfOfficeSettings: View {
    @Environment(MailStore.self) private var store
    @State private var loginId: String?
    /// As on the server, to tell what changed.
    @State private var saved: VacationResponse?
    @State private var reply = VacationResponse()
    @State private var unavailable = false
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        let login = store.login(loginId) ?? store.logins.first
        Form {
            if store.logins.count > 1 {
                Picker("Account", selection: Binding(get: { login?.id }, set: { loginId = $0 })) {
                    ForEach(store.logins) { Text($0.username).tag(Optional($0.id)) }
                }
            }
            if unavailable {
                Text("Your Wren server doesn’t offer automatic replies to mail apps.").foregroundStyle(.secondary)
            } else {
                Toggle("Send an automatic reply", isOn: $reply.isEnabled)
                Section {
                    if login?.personal?.has(Feature.vacationContactsOnly) == true { ContactsOnlyToggle(reply: $reply) }
                    dateRow("First Day", \.fromDate)
                    dateRow("Last Day", \.toDate, endOfDay: true)
                    TextField("Subject", text: Binding(get: { reply.subject ?? "" }, set: { reply.subject = $0 }), prompt: Text("Out of office"))
                    TextEditor(text: Binding(get: { reply.textBody ?? "" }, set: { reply.textBody = $0 }))
                        .font(.body)
                        .frame(height: 110)
                        .accessibilityLabel("Message")
                }
                .disabled(!reply.isEnabled)
                HStack {
                    if let error {
                        Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                    }
                    Spacer()
                    Button("Save") { save() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(busy || saved == nil || reply == saved)
                }
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .disabled(busy)
        .task(id: "\(login?.id ?? "") \(login?.personal?.id ?? "")") { await load(login) }
    }

    /// A date that's optional: off means "from now" or "until I turn it off".
    private func dateRow(_ title: String, _ key: WritableKeyPath<VacationResponse, Date?>, endOfDay: Bool = false) -> some View {
        // Whole days, as on the web: the first day starts at 00:00, the last day runs to 23:59:59.
        let day: (Date) -> Date = { endOfDay ? VacationResponse.endOfDay($0) : Calendar.current.startOfDay(for: $0) }
        return HStack {
            Toggle(title, isOn: Binding(get: { reply[keyPath: key] != nil }, set: { reply[keyPath: key] = $0 ? day(.now) : nil }))
                .toggleStyle(.checkbox)
            Spacer()
            if let date = reply[keyPath: key] {
                DatePicker(title, selection: Binding(get: { date }, set: { reply[keyPath: key] = day($0) }), displayedComponents: [.date])
                    .labelsHidden()
            }
        }
    }

    private func load(_ login: Login?) async {
        saved = nil
        reply = VacationResponse()
        error = nil
        guard let login, let personal = login.personal else { return }
        unavailable = !personal.capabilities.contains(Capability.vacation)
        do {
            guard let current = try await store.vacation(login) else { return }
            saved = current
            reply = current
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func save() {
        guard let old = saved, let login = store.login(loginId) ?? store.logins.first else { return }
        busy = true
        Task {
            do {
                try await store.saveVacation(reply, was: old, in: login)
                saved = reply
                error = nil
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }
}

/// Each sign-in's PGP key, restored from the backup made in Wren on the web, as the web app keeps it: protected by
/// its passphrase in the keychain, and unlocked only until Wren quits.
struct EncryptionSettings: View {
    @Environment(MailStore.self) private var store
    @State private var keys: [String: PGP.KeyInfo] = [:]
    @State private var busy: String?
    @State private var problem: String?

    var body: some View {
        Form {
            ForEach(store.logins) { login in
                Section(login.username) {
                    if let key = keys[login.id] {
                        let open = PGP.shared.unlocked.contains(login.id)
                        LabeledContent("Key", value: key.userIds.joined(separator: ", "))
                        LabeledContent("Fingerprint") {
                            Text(key.groupedFingerprint)
                                .font(.system(.callout, design: .monospaced))
                                .multilineTextAlignment(.trailing)
                                .textSelection(.enabled)
                        }
                        LabeledContent("Status", value: open ? "Unlocked until you quit Wren" : "Locked")
                        HStack {
                            Spacer()
                            if open {
                                Button("Lock") { store.lockPGP(login) }
                            } else {
                                Button("Unlock…") { Task { _ = await PGP.shared.unlockAsking(login) } }
                            }
                            Button("Remove from This Mac") {
                                PGP.shared.forget(login)
                                store.decrypted = [:]
                                keys[login.id] = nil
                            }
                            .help("The backup in Wren stays, so you can restore it again.")
                        }
                    } else if login.personal?.hasWren == true {
                        Text("Restore the PGP key you backed up in Wren on the web, to read encrypted mail and to encrypt and sign what you send. Your passphrase unlocks it on this Mac and is never saved.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        HStack {
                            Spacer()
                            if busy == login.id { ProgressView().controlSize(.small) }
                            Button("Restore from Wren…") { restore(login) }
                                .disabled(busy != nil)
                        }
                    } else {
                        Text("This server doesn’t offer PGP keys to mail apps.").foregroundStyle(.secondary)
                    }
                }
                if login.personal?.has(Feature.pgpKeys) == true { PgpKeySections(login: login, key: keys[login.id]) { keys[login.id] = $0 } }
            }
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
            }
        }
        .formStyle(.grouped)
        .frame(minHeight: 480)
        .task(id: store.logins.map(\.id)) {
            for login in store.logins { keys[login.id] = await PGP.shared.key(login) }
        }
    }

    private func restore(_ login: Login) {
        guard let passphrase = PGP.askPassphrase(
            title: "Restore Your PGP Key", message: "Enter the passphrase you chose when you backed up your key in Wren.", button: "Restore"
        ) else { return }
        busy = login.id
        problem = nil
        Task {
            do {
                keys[login.id] = try await PGP.shared.restore(login, passphrase: passphrase)
            } catch {
                problem = error.localizedDescription
            }
            busy = nil
        }
    }
}
