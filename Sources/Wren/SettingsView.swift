import AppKit
import SwiftUI
import WrenKit

struct SettingsView: View {
    /// Opens on the tab last used, as Mac apps do (and lets the screenshot run pick one).
    @AppStorage("settingsTab") private var tab = "general"
    @Environment(MailStore.self) private var store

    var body: some View {
        TabView(selection: $tab) {
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag("general")
            AccountSettings()
                .tabItem { Label("Accounts", systemImage: "person.crop.circle") }
                .tag("account")
            SignatureSettings()
                .tabItem { Label("Signatures", systemImage: "signature") }
                .tag("signatures")
            SavedRepliesSettings()
                .tabItem { Label("Saved Replies", systemImage: "doc.text") }
                .tag("replies")
            if !store.filterLogins.isEmpty {
                FiltersSettings()
                    .tabItem { Label("Filters", systemImage: "line.3.horizontal.decrease.circle") }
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
            ViewingSettings()
                .tabItem { Label("Viewing", systemImage: "eye") }
                .tag("viewing")
            EncryptionSettings()
                .tabItem { Label("Encryption", systemImage: "lock") }
                .tag("encryption")
        }
        // Wide enough for every tab's button, so none hides behind the toolbar's ».
        .frame(width: 660)
    }
}

struct GeneralSettings: View {
    @Environment(MailStore.self) private var store
    @State private var current = GeneralSettings.defaultApp
    @AppStorage("warnBeforeSending") private var warnBeforeSending = true
    @AppStorage("notifyNewMail") private var notifyNewMail = true
    @AppStorage("notificationSound") private var notificationSound = true
    @AppStorage("keyboardShortcuts") private var keyboardShortcuts = true
    /// The sign-in new messages are from while All Inboxes is shown ("" for the first).
    @AppStorage("defaultLogin") private var defaultLogin = ""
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
            Section("Writing") {
                UndoSendPicker()
                Toggle("Ask before sending without a subject, or without an attachment you mention", isOn: $warnBeforeSending)
                if store.logins.count > 1 {
                    Picker("Default Account for New Messages", selection: Binding(
                        get: { store.login(defaultLogin)?.id ?? store.logins.first?.id ?? "" },
                        set: { defaultLogin = $0 }
                    )) {
                        ForEach(store.logins) { Text($0.username).tag($0.id) }
                    }
                    Text("When you’re looking at All Inboxes. In one account’s mailboxes, new messages are from that account.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            SyncedSwitches()
            Section("Notifications") {
                Toggle("Show a notification when new mail arrives", isOn: $notifyNewMail)
                Toggle("Play a sound", isOn: $notificationSound)
                    .disabled(!notifyNewMail)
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

    private func makeDefault() {
        Task {
            // macOS asks the person to confirm.
            try? await NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpenURLsWithScheme: "mailto")
            current = GeneralSettings.defaultApp
        }
    }
}

/// Each Wren sign-in, with its storage and shared mailboxes; add another or remove one.
struct AccountSettings: View {
    private func openWeb(_ login: Login, _ tab: String) {
        if let url = ServerAddress.settingsURL(server: login.client.server, tab: tab) { NSWorkspace.shared.open(url) }
    }

    @Environment(MailStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    @State private var adding = false
    @State private var removing: Login?

    var body: some View {
        Form {
            ForEach(store.logins) { login in
                Section(login.username) {
                    LabeledContent("Server", value: login.client.server.absoluteString)
                    if let quota = login.quota {
                        LabeledContent("Storage") {
                            VStack(alignment: .trailing, spacing: 4) {
                                if quota.hardLimit > 0 {
                                    ProgressView(value: quota.fraction)
                                        .tint(quota.fraction >= 0.9 ? .red : nil)
                                        .frame(width: 160)
                                }
                                Text(storageText(quota)).foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityValue(storageText(quota))
                    }
                    let shared = login.accounts.filter { !$0.isPersonal }
                    if !shared.isEmpty {
                        LabeledContent("Shared mailboxes") {
                            Text(shared.map(\.name).joined(separator: "\n"))
                                .multilineTextAlignment(.trailing)
                        }
                    }
                    if let role = login.adminRole {
                        LabeledContent("Administration") {
                            Button(role == "helpdesk" ? "Open Helpdesk…" : "Open Admin Panel…") {
                                AdminPanel.shared.show(login)
                                openWindow(id: "admin")
                            }
                        }
                    }
                    LabeledContent("On the Web") {
                        Menu("Security & Forwarding…") {
                            Button("Password, 2-Step Sign-In, Passkeys and Sessions…") { openWeb(login, "security") }
                            Button("Forwarding and Account Deletion…") { openWeb(login, "accounts") }
                        }
                        .help("These stay on the web: your password, 2-step sign-in, passkeys, sessions, mail apps, forwarding and deleting your account")
                    }
                    if let to = login.preferences?.forwardingTo, !to.isEmpty { ForwardingLine(address: to) }
                    Button("Remove Account…", role: .destructive) { removing = login }
                }
            }
            Button("Add Account…") { adding = true }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .sheet(isPresented: $adding) {
            SignInView { adding = false }
                .frame(width: 500, height: 520)
        }
        .confirmationDialog(
            "Remove \(removing?.username ?? "this account")?",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            presenting: removing
        ) { login in
            Button("Remove", role: .destructive) { store.remove(login) }
        } message: { _ in
            Text("Its app password and the mail kept on this Mac are removed. The mail stays on the server; drafts you haven’t saved are lost.")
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

struct ViewingSettings: View {
    @AppStorage(ReaderTextSize.key) private var textSize = 1.0

    var body: some View {
        Form {
            Picker("Message text size", selection: Binding(
                get: { ReaderTextSize.sizes.min { abs($0 - textSize) < abs($1 - textSize) } ?? 1 },
                set: { textSize = $0 }
            )) {
                ForEach(ReaderTextSize.sizes, id: \.self) { size in
                    Text(size == 1 ? "100% (Actual Size)" : "\(Int((size * 100).rounded()))%").tag(size)
                }
            }
            Text("Also View → Bigger (⌘+) and Smaller (⌘−).")
                .font(.caption)
                .foregroundStyle(.secondary)
            RemoteContentToggle()
            Text("Remote images and fonts can tell a sender when you opened their message and roughly where you are. When this is off, each message has a button to load them. Pictures that only track you are never loaded.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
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
