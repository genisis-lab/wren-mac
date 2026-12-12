import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WrenKit

/// A message window, as in Mail. Closing it with changes saves it to Drafts; the trash button throws it away.
struct ComposeView: View {
    @Environment(MailStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    /// The window's value, kept up to date so a window restored after quitting comes back as it was.
    @Binding var value: Draft?
    @State private var draft: Draft
    /// The draft as opened or last saved, to tell whether closing should save it.
    @State private var saved: Draft
    @State private var showBcc: Bool
    @State private var busy = false
    @State private var uploading = 0
    @State private var error: String?
    @State private var picking = false
    @State private var pickingReminder = false
    @State private var reminderTime = SnoozeTime.pickStart()
    /// What the file panel is for: pictures to put in the text (Insert Picture…), or files to attach.
    @State private var picturesOnly = false
    @State private var scheduling = false
    @State private var sendAt = Date.now.addingTimeInterval(3600)
    /// Sent or deleted: nothing to save on close.
    @State private var done = false
    /// Addresses for what's being typed in the focused address field, and the one Return picks.
    @State private var suggestions: [EmailAddress] = []
    @State private var suggestion = 0
    @FocusState private var focus: Field?
    @State private var editor = EditorController()
    /// The formatting bar (Aa in the toolbar, Format → Show Formatting).
    @AppStorage("composeShowsFormatBar") private var showsFormatBar = false
    @State private var format = FormatState()
    /// Changed to start the editor over with the draft's text (after an encrypted draft is opened).
    @State private var editorVersion = 0
    /// With Encrypt on: who has no PGP key Wren knows.
    @State private var missingKeys: [String] = []
    @State private var confirmingPlain = false
    /// Asking before sending: no subject, or an attachment that's mentioned but missing. Holds the time to send at.
    @State private var checking: SendCheck?
    @AppStorage("warnBeforeSending") private var warnBeforeSending = true
    @AppStorage("spellCheck") private var spellCheck = "typing"
    @AppStorage("alwaysBccMyself") private var alwaysBccMyself = false
    /// The background saves to Drafts (sending and closing wait for one under way, so the two don't both make a draft).
    @State private var copy = DraftCopy()
    /// What the window says about them, under its title.
    @State private var saveState = SaveState.idle
    /// Naming a reply to save from what's written, and a short note once it's saved.
    @State private var namingReply = false
    @State private var replyName = ""
    @State private var replyNote: String?

    enum Field: Hashable { case to, cc, bcc, subject }

    init(value: Binding<Draft?>) {
        _value = value
        let d = value.wrappedValue ?? Draft(accountId: "")
        _draft = State(initialValue: d)
        _saved = State(initialValue: d)
        _showBcc = State(initialValue: !d.bcc.isEmpty)
    }

    private var identities: [Identity] { store.identities(for: draft) }

    private func address(_ field: Field?) -> Binding<String>? {
        switch field {
        case .to: $draft.to
        case .cc: $draft.cc
        case .bcc: $draft.bcc
        default: nil
        }
    }

    /// The address being typed, in whichever address field has focus.
    private var typing: String {
        address(focus).map { Addresses.typing($0.wrappedValue) } ?? ""
    }

    private var mayWrite: Bool { store.canSend(draft) }

    private var canSend: Bool {
        mayWrite && !busy && uploading == 0 && ((try? draft.recipients.isEmpty) == false) && !(draft.encrypt == true && !missingKeys.isEmpty)
    }

    private var usesPGP: Bool { draft.encrypt == true || draft.sign == true }

    var body: some View {
        VStack(spacing: 0) {
            addressRow("To:", $draft.to, .to)
            Divider()
            addressRow("Cc:", $draft.cc, .cc)
            if showBcc {
                Divider()
                addressRow("Bcc:", $draft.bcc, .bcc)
            }
            OutsideAddressesNote(draft: draft)
            Divider()
            row("Subject:") {
                TextField("", text: $draft.subject)
                    .textFieldStyle(.plain)
                    .labelsHidden()
                    .accessibilityLabel("Subject")
                    .focused($focus, equals: .subject)
            }
            if identities.count > 1 {
                Divider()
                row("From:") {
                    Picker("From", selection: $draft.identityId) {
                        ForEach(identities) { Text($0.address.formatted).tag(Optional($0.id)) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    Spacer()
                }
            }
            notes
            Divider()
            if showsFormatBar {
                FormatBar(state: format, editor: editor)
                    .disabled(usesPGP)
            }
            messageText
            if !draft.files.isEmpty || uploading > 0 {
                Divider()
                files
            }
            if let error {
                Divider()
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        // Files dropped anywhere on the window are attached.
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            attach(.success(files))
            return !files.isEmpty
        }
        .task(id: "\(String(describing: focus)) \(typing)") {
            try? await Task.sleep(for: .milliseconds(150))
            let text = typing
            let found = await store.suggestions(for: text, in: draft)
            guard !Task.isCancelled else { return }
            // Nothing to suggest once the whole address is there.
            suggestions = found.filter { $0.email.caseInsensitiveCompare(text) != .orderedSame && $0.formatted != text }
            suggestion = 0
        }
        .navigationTitle(draft.subject.isEmpty ? "New Message" : draft.subject)
        .navigationSubtitle(saveState.text)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if store.hasWren(draft) { wrenOptions }
                savedReplies
                Button { showsFormatBar.toggle() } label: {
                    Label(showsFormatBar ? "Hide Formatting" : "Show Formatting", systemImage: "textformat")
                }
                .help(showsFormatBar ? "Hide Formatting" : "Show Formatting")
                Button { openFilePanel(pictures: false) } label: { Label("Attach", systemImage: "paperclip") }
                    .help("Attach Files (⇧⌘A)")
                    .keyboardShortcut("a", modifiers: [.command, .shift])
                Button { openFilePanel(pictures: true) } label: { Label("Insert Picture", systemImage: "photo") }
                    .help("Insert Picture")
                Button { discard() } label: { Label("Delete Draft", systemImage: "trash") }
                    .help("Delete Draft")
            }
            // Send Later and Send at the end, each on its own, as Send is in Mail.
            ToolbarItem(placement: .primaryAction) { sendLater }
            ToolbarItem(placement: .primaryAction) { sendButton }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: pickable, allowsMultipleSelection: true) { picked($0) }
        .sheet(isPresented: $scheduling) {
            ScheduleSheet(date: $sendAt, allowRepeat: store.canRepeat(draft) && !usesPGP && draft.privateLinkDays == nil && draft.followUpAt == nil) { recurrence in
                send(at: sendAt, recurrence: recurrence)
            }
        }
        .sheet(isPresented: $pickingReminder) { reminderSheet }
        .sheet(isPresented: $namingReply) {
            NameReplySheet(name: replyName) { await saveReply($0) }
        }
        .disabled(busy)
        .onAppear {
            // A window opened or restored without a message to write starts a new one.
            if draft.accountId.isEmpty, let d = store.newDraft() {
                draft = d
                saved = d
                editorVersion += 1
            }
            if draft.to.isEmpty { focus = .to }
            if draft.encrypt == true { value = nil }
        }
        .task { await openEncryptedDraft() }
        .task(id: "\(draft.encrypt == true) \(draft.to) \(draft.cc) \(draft.bcc)") {
            guard draft.encrypt == true else { return missingKeys = [] }
            try? await Task.sleep(for: .milliseconds(400))
            let missing = await store.missingKeys(draft)
            if !Task.isCancelled { missingKeys = missing }
        }
        .confirmationDialog(checking?.title ?? "", isPresented: Binding(get: { checking != nil }, set: { if !$0 { checking = nil } }), titleVisibility: .visible, presenting: checking) { check in
            Button(check.sendLabel) { send(at: check.date, recurrence: check.recurrence, checked: true) }
            if check.attachment { Button("Attach Files…") { openFilePanel(pictures: false) } }
            Button("Cancel", role: .cancel) {}
        } message: { check in
            Text(check.message)
        }
        .confirmationDialog("Turn off encryption?", isPresented: $confirmingPlain) {
            Button("Send Unencrypted", role: .destructive) { draft.encrypt = false }
        } message: {
            Text("This message, including the text it quotes, will be saved and sent unencrypted.")
        }
        // Kept for restoring the window after Wren quits, which writes it to disk: never an Encrypt-on draft's plain text.
        .onChange(of: draft) { value = draft.encrypt == true ? nil : draft }
        // Another From address brings its own signature.
        .onChange(of: draft.identityId) { old, new in
            guard let old, let new, old != new else { return }
            let list = identities
            // The old From in Bcc (put there by "Automatically Bcc myself") becomes the new one.
            if alwaysBccMyself, let oldEmail = list.first(where: { $0.id == old })?.email, let newEmail = list.first(where: { $0.id == new })?.email {
                draft.replaceBcc(oldEmail, with: newEmail)
            }
            let before = Draft.signatureInner(list.first { $0.id == old })
            let after = Draft.signatureInner(list.first { $0.id == new })
            // A reply or forward started without one (Settings → Signatures) doesn't get one now.
            let html = draft.html ?? ""
            if html.contains("<div class=\"wren-quote\"") || html.contains("<div class=\"wren-forward\""), !html.contains("<div class=\"wren-signature\"") { return }
            if before != after { editor.setSignature(after) }
        }
        .background { autosaving }
        .onDisappear { saveOnClose() }
    }

    /// Saves to Drafts 1.5 seconds after typing stops, and again when Wren can be reached again, as on the web.
    private var autosaving: some View {
        Color.clear
            .task(id: draft) {
                if saveState == .saved, draft != saved { saveState = .idle }
                try? await Task.sleep(for: .seconds(1.5))
                // In a task of its own: the next change waits for a save under way rather than cutting it off.
                if !Task.isCancelled { Task { await autosave() } }
            }
            .onChange(of: store.connections) { Task { await autosave() } }
    }

    private var reminderSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Remind me if no reply by").font(.headline)
            DatePicker("Reminder", selection: $reminderTime, in: SnoozeTime.earliestPick()..., displayedComponents: [.date, .hourAndMinute])
                .datePickerStyle(.graphical)
                .labelsHidden()
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { pickingReminder = false }.keyboardShortcut(.cancelAction)
                Button("Remind Me") { draft.followUpAt = reminderTime; pickingReminder = false }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!SnoozeTime.canPick(reminderTime))
            }
        }
        .padding(20)
        .frame(width: 320)
    }

    private var reminderMenu: some View {
        Menu {
            ForEach(FollowUpTime.choices(), id: \.title) { choice in
                Button(choice.title) { draft.followUpAt = choice.date }
            }
            Button("By…") {
                reminderTime = max(draft.followUpAt ?? SnoozeTime.pickStart(), SnoozeTime.earliestPick())
                pickingReminder = true
            }
            if draft.followUpAt != nil {
                Divider()
                Button("Remove Reminder") { draft.followUpAt = nil }
            }
        } label: {
            Label("Remind Me If No Reply", systemImage: draft.followUpAt == nil ? "alarm" : "alarm.fill")
        }
        .help("Remind me if no reply")
    }

    /// Private link, Encrypt and Sign: Wren's own options, for accounts on a server that has them.
    @ViewBuilder
    private var wrenOptions: some View {
        if store.supportsReminders(draft) { reminderMenu }
        Menu {
            Picker("Send as Private Link", selection: $draft.privateLinkDays) {
                Text("Off").tag(Int?.none)
                ForEach([(7, "1 Week"), (1, "1 Day"), (30, "1 Month")], id: \.0) { Text($0.1).tag(Int?.some($0.0)) }
            }
            .pickerStyle(.inline)
        } label: {
            Label("Private Link", systemImage: draft.privateLinkDays == nil ? "link" : "link.circle.fill")
        }
        .help(usesPGP ? "PGP mail can’t be sent as a private link" : "Send as a private link that stops working after a while")
        .disabled(usesPGP)
        Toggle(isOn: Binding(get: { draft.encrypt == true }, set: { on in
            if !on && saved.encrypt == true { confirmingPlain = true } else { setPGP(encrypt: on) }
        })) {
            Label("Encrypt", systemImage: draft.encrypt == true ? "lock.fill" : "lock.open")
        }
        .toggleStyle(.button)
        .help(draft.privateLinkDays != nil ? "Turn off the private link first: PGP mail can’t be sent as a link" : "Encrypt with PGP")
        .disabled(draft.privateLinkDays != nil)
        Toggle(isOn: Binding(get: { draft.sign == true }, set: { setPGP(sign: $0) })) {
            Label("Sign", systemImage: "signature")
        }
        .toggleStyle(.button)
        .help(draft.privateLinkDays != nil ? "Turn off the private link first: PGP mail can’t be sent as a link" : "Sign with your PGP key")
        .disabled(draft.privateLinkDays != nil)
    }

    /// Encrypt and Sign need your key on this Mac.
    private func setPGP(encrypt: Bool? = nil, sign: Bool? = nil) {
        Task {
            if encrypt == true || sign == true, let login = store.login(draft.login) ?? store.logins.first, await PGP.shared.key(login) == nil {
                error = "To encrypt or sign, restore your PGP key in Settings → Encryption."
                return
            }
            if let encrypt { draft.encrypt = encrypt }
            if let sign { draft.sign = sign }
            if error?.contains("PGP key in Settings") == true { error = nil }
        }
    }

    /// What the options do to this message, said plainly.
    @ViewBuilder
    private var notes: some View {
        if let replyNote { note(replyNote, "doc.text") }
        if !mayWrite {
            note("You can read this shared mailbox, but not send from it.", "lock", .orange)
        }
        if let at = draft.followUpAt, store.supportsReminders(draft) {
            note("Remind me if no reply by \(at.formatted()).", "alarm")
        }
        if let days = draft.privateLinkDays {
            note("Sends as a private link that stops working after \(days == 1 ? "1 day" : "\(days) days").", "link")
        }
        if draft.encrypt == true {
            if missingKeys.isEmpty {
                note("Encrypted for everyone you’re writing to\(draft.sign == true ? " and signed" : ""), as plain text\(picturesNote).", "lock.fill")
            } else {
                note("There’s no PGP key for \(missingKeys.joined(separator: ", ")). Remove them or turn off Encrypt.", "lock.trianglebadge.exclamationmark", .red)
            }
        } else if draft.sign == true {
            note("Signed with your PGP key, as plain text\(picturesNote).", "signature")
        }
    }

    /// The Saved Replies menu, when this draft's sign-in has them.
    @ViewBuilder
    private var savedReplies: some View {
        if let login = store.savedReplyLogin(for: draft) {
            SavedRepliesMenu(login: login, editor: editor) { askReplyName() }
        }
    }

    /// Ask what to call the reply made from what's written (not the signature or the quote).
    private func askReplyName() {
        guard !MailStore.writtenHTML(of: draft).isEmpty else { return showReplyNote("Write something first") }
        replyName = MailStore.suggestedReplyName(draft.subject)
        namingReply = true
    }

    private func saveReply(_ name: String) async {
        let html = MailStore.writtenHTML(of: draft)
        if await store.createSavedReply(name: name, html: html, in: store.savedReplyLogin(for: draft)) {
            showReplyNote("Saved “\(name)”")
        }
    }

    private func showReplyNote(_ text: String) {
        replyNote = text
        Task {
            try? await Task.sleep(for: .seconds(4))
            if replyNote == text { replyNote = nil }
        }
    }

    /// PGP mail is plain text, so pictures in the text go along as attachments (as from the web app).
    private var picturesNote: String {
        draft.picturesInText.isEmpty ? "" : ", with its pictures attached"
    }

    private func note(_ text: String, _ symbol: String, _ color: Color = .secondary) -> some View {
        VStack(spacing: 0) {
            Divider()
            Label(text, systemImage: symbol)
                .font(.callout)
                .foregroundStyle(color)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
        }
    }

    /// An encrypted draft opens decrypted, with Encrypt still on.
    private func openEncryptedDraft() async {
        guard draft.replaces != nil, let armored = PGPKind.armored(in: draft.body), let login = store.login(draft.login) ?? store.logins.first else { return }
        guard await PGP.shared.unlockAsking(login) else {
            error = "This draft is encrypted. Unlock your PGP key to edit it."
            return
        }
        do {
            let text = try await PGP.shared.decrypt(armored, login: login.id, senderKeys: []).text ?? ""
            draft.setHTML(Draft.html(fromText: text))
            draft.encrypt = true
            saved = draft
            editorVersion += 1
        } catch {
            self.error = error.localizedDescription
        }
    }

    private var sendLater: some View {
        Menu {
            ForEach(SnoozeTime.sendLaterChoices(), id: \.title) { choice in
                Button("Send \(choice.title)") { send(at: choice.date) }
            }
            Divider()
            Button("Send Later…") {
                sendAt = max(sendAt, Date.now.addingTimeInterval(3600))
                scheduling = true
            }
        } label: {
            Label("Send Later", systemImage: "clock")
        }
        .help(mayWrite ? "Send Later" : "You can read this shared mailbox, but not send from it")
        .disabled(!canSend)
    }

    private var sendButton: some View {
        Button {
            send(at: nil)
        } label: {
            if busy { ProgressView().controlSize(.small) } else { Label("Send", systemImage: "paperplane.fill") }
        }
        .help(mayWrite ? "Send (⇧⌘D)" : "You can read this shared mailbox, but not send from it")
        .keyboardShortcut("d", modifiers: [.command, .shift])
        .disabled(!canSend)
        .modifier(ProminentSend())
    }

    private func row<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .foregroundStyle(.secondary)
                .frame(width: 60, alignment: .trailing)
                .accessibilityHidden(true)
            content()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }

    private func addressRow(_ label: String, _ text: Binding<String>, _ field: Field) -> some View {
        // Checked once you leave the field, so typing isn't interrupted.
        let problem: String? = focus == field ? nil : {
            do {
                _ = try Addresses.parse(text.wrappedValue)
                return nil
            } catch {
                return error.localizedDescription
            }
        }()
        let suggesting = focus == field && !suggestions.isEmpty
        return row(label) {
            TextField("", text: text)
                .textFieldStyle(.plain)
                .labelsHidden()
                .accessibilityLabel(String(label.dropLast()))
                .focused($focus, equals: field)
                .onKeyPress(.downArrow) { pick(suggestion + 1) }
                .onKeyPress(.upArrow) { pick(suggestion - 1) }
                .onKeyPress(.escape) {
                    guard suggesting else { return .ignored }
                    suggestions = []
                    return .handled
                }
                .onSubmit { if suggesting { accept(suggestions[min(suggestion, suggestions.count - 1)]) } }
            if let problem {
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(.red)
                    .help(problem)
                    .accessibilityLabel(problem)
            }
            if field == .cc && !showBcc {
                Button("Bcc") { showBcc = true; focus = .bcc }
                    .buttonStyle(.borderless)
                    .help("Add a Bcc field")
            }
            if field == .to || field == .cc {
                ContactsButton(draft: draft, text: text)
            }
        }
        // The suggestions hang below the field (lined up with it, past the label), over the rows after it.
        .overlay(alignment: .topLeading) {
            if suggesting {
                GeometryReader { row in
                    suggestionList.fixedSize(horizontal: false, vertical: true).offset(x: 80, y: row.size.height)
                }
            }
        }
        .zIndex(suggesting ? 1 : 0)
    }

    private var suggestionList: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(suggestions.enumerated()), id: \.offset) { i, address in
                let on = i == suggestion
                Button { accept(address) } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(address.displayName).lineLimit(1)
                        if address.name?.isEmpty == false {
                            Text(ContactGroups.shared.caption(for: address) ?? address.email).font(.caption).lineLimit(1).foregroundStyle(on ? AnyShapeStyle(.white.opacity(0.85)) : AnyShapeStyle(.secondary))
                        }
                    }
                    .foregroundStyle(on ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(on ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(address.formatted)
            }
        }
        .padding(5)
        .frame(width: 340)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor)))
        .shadow(color: .black.opacity(0.15), radius: 8, y: 4)
    }

    private func pick(_ index: Int) -> KeyPress.Result {
        guard !suggestions.isEmpty, address(focus) != nil else { return .ignored }
        suggestion = (index + suggestions.count) % suggestions.count
        return .handled
    }

    private func accept(_ choice: EmailAddress) {
        guard let field = address(focus) else { return }
        for person in ContactGroups.shared.members(of: choice) ?? [choice] {
            field.wrappedValue = Addresses.complete(field.wrappedValue, with: person)
        }
        suggestions = []
    }

    private var files: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(draft.files, id: \.blobId) { file in
                    HStack(spacing: 6) {
                        Image(nsImage: NSWorkspace.shared.icon(for: UTType(mimeType: file.type) ?? .data))
                            .resizable()
                            .frame(width: 16, height: 16)
                        Text(file.name).lineLimit(1)
                        Text(Int64(file.size).formatted(.byteCount(style: .file))).foregroundStyle(.secondary)
                        Button {
                            draft.files.removeAll { $0.blobId == file.blobId }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Remove \(file.name)")
                    }
                    .font(.callout)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(.quaternary.opacity(0.6), in: Capsule())
                }
                if uploading > 0 { ProgressView().controlSize(.small) }
            }
            .padding(10)
        }
    }

    /// The text, showing the draft's pictures, and Format → Insert Picture… for this window.
    private var messageText: some View {
        RichEditor(
            html: draft.html ?? Draft.html(fromText: draft.body), startFocused: !draft.to.isEmpty, controller: editor, state: $format,
            onChange: { draft.setHTML($0) }, onFiles: { add($0) }, onPicture: { addPicture($0, type: $1, name: Self.pastedName($1)) },
            pictures: draft.pictures ?? [], picture: { [store, draft] in try await store.download($0, for: draft) }
        )
        .id(editorVersion)
        .focusedSceneValue(\.insertPicture, pictureCommand)
        .focusedSceneValue(\.composeFormat, formatCommand)
    }

    private var formatCommand: ComposeFormat {
        ComposeFormat(editor: editor, showsBar: showsFormatBar, canFormat: !busy && !usesPGP) { showsFormatBar.toggle() }
    }

    private var pictureCommand: InsertPicture? {
        busy ? nil : InsertPicture { openFilePanel(pictures: true) }
    }

    private var pickable: [UTType] { picturesOnly ? [.image] : [.item] }

    /// Opens the file panel: pictures go in the text where you were typing, other files are attached.
    private func openFilePanel(pictures: Bool) {
        if pictures { editor.saveSelection() }
        picturesOnly = pictures
        picking = true
    }

    private func picked(_ result: Result<[URL], Error>) {
        guard picturesOnly else { return attach(result) }
        if case .success(let urls) = result { add(urls) }
    }

    /// Files dropped or pasted on the text, and pictures from Insert Picture…: pictures go in the text, as on the web,
    /// and other files are attached. PGP mail goes as plain text, so with Encrypt or Sign on pictures are attached too.
    private func add(_ urls: [URL]) {
        let pictures = usesPGP ? [] : urls.filter(RichEditor.isPicture)
        attach(.success(urls.filter { !pictures.contains($0) }))
        for url in pictures {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let type = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
                addPicture(try Data(contentsOf: url), type: type, name: url.lastPathComponent)
            } catch {
                self.error = "\(url.lastPathComponent): \(error.localizedDescription)"
            }
        }
    }

    /// A picture into the text where you were typing: shown straight away from this Mac, and uploaded to go with the
    /// message as an inline part, found by its Content-ID. With Encrypt or Sign on, it's attached instead.
    private func addPicture(_ data: Data, type: String, name: String) {
        let cid = usesPGP ? nil : Draft.File.newPictureID()
        if let cid { editor.insertPicture(data, type: type, cid: cid, name: name) }
        uploading += 1
        let target = draft
        Task {
            do {
                var file = try await store.upload(data, name: name, type: type, for: target)
                if let cid {
                    file.cid = cid
                    draft.pictures = (draft.pictures ?? []) + [file]
                } else {
                    draft.files.append(file)
                }
            } catch {
                if let cid { editor.removePicture(cid) }
                self.error = "\(name): \(error.localizedDescription)"
            }
            uploading -= 1
        }
    }

    /// A pasted picture's name, as it's attached or shown when the picture can't be.
    private static func pastedName(_ type: String) -> String {
        "Pasted Picture." + (UTType(mimeType: type)?.preferredFilenameExtension ?? "png")
    }

    private func attach(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result else { return }
        let target = draft
        for url in urls {
            uploading += 1
            Task {
                do {
                    draft.files.append(try await store.upload(url, for: target))
                } catch {
                    self.error = "\(url.lastPathComponent): \(error.localizedDescription)"
                }
                uploading -= 1
            }
        }
    }

    private func confirmDuplicateReply(_ detail: String?) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Send another reply?"
        alert.informativeText = detail ?? "A teammate already replied. Your reply is saved in Drafts."
        alert.addButton(withTitle: "Keep Editing")
        alert.addButton(withTitle: "Send Anyway")
        return alert.runModal() == .alertSecondButtonReturn
    }

    private func send(at date: Date?, recurrence: String? = nil, checked: Bool = false) {
        do {
            guard try !draft.recipients.isEmpty else {
                error = "Add someone to send this to."
                return
            }
        } catch {
            self.error = error.localizedDescription
            return
        }
        if let at = draft.followUpAt, at <= (date ?? .now), store.supportsReminders(draft) {
            error = "Choose a reminder after the message will be sent."
            return
        }
        // Mail's reminders (Settings → General).
        if !checked {
            var check = SendCheck(date: date, recurrence: recurrence)
            if warnBeforeSending {
                check.attachment = draft.forgotAttachment
                check.noSubject = draft.subject.trimmingCharacters(in: .whitespaces).isEmpty
            }
            if spellCheck == "send" { check.misspelled = SpellingCheck.misspelledCount(in: draft.ownText) }
            if check.hasIssue { return checking = check }
        }
        busy = true
        error = nil
        Task {
            while copy.saving { try? await Task.sleep(for: .milliseconds(50)) }
            // What goes, as far as it got, to keep if Wren can't be reached.
            var waiting: Draft?
            var savedAs: String?
            do {
                // With Encrypt or Sign on, what's saved and sent is the PGP text; nil if the passphrase was cancelled.
                guard var outgoing = try await store.sealed(draft, forSending: true) else {
                    busy = false
                    return
                }
                waiting = outgoing
                // Saved first, so a failed send leaves the message in Drafts instead of losing it.
                let copied = try await store.saveCopy(outgoing)
                outgoing.adopt(copied)
                waiting = outgoing
                savedAs = copied.id
                draft.adopt(copied)
                saved = draft
                copy.saved = copied
                copy.latest = draft
                do {
                    try await store.send(outgoing, savedAs: copied.id, at: date, undo: draft, recurrence: recurrence)
                } catch JMAPError.notSaved("teamReply", let detail) {
                    guard confirmDuplicateReply(detail) else {
                        busy = false
                        return
                    }
                    try await store.send(outgoing, savedAs: copied.id, at: date, undo: draft, recurrence: recurrence, confirmTeamReply: true)
                }
                done = true
                dismiss()
            } catch {
                if MailStore.isOffline(error), recurrence != nil {
                    self.error = "Couldn’t confirm the repeating send. Check Scheduled when back online before trying again."
                } else if MailStore.isOffline(error), let waiting {
                    // As on the web: it waits on this Mac and goes as soon as Wren can be reached (the sidebar says so).
                    if store.queueSend(waiting, at: date, savedAs: savedAs) {
                        done = true
                        dismiss()
                    } else {
                        self.error = "Couldn’t save this message in Outbox on this Mac. Keep it open and try again when online."
                    }
                } else if MailStore.isOffline(error) {
                    // Encrypting needs everyone's keys from Wren, so it can't be done offline.
                    self.error = "You’re offline. Encrypted messages can be sent once you’re back online."
                } else {
                    self.error = error.localizedDescription + (draft.replaces == nil ? "" : " The message is in Drafts.")
                }
            }
            busy = false
        }
    }

    private func discard() {
        guard !busy, !done else { return }
        busy = true
        error = nil
        let deletion = Task {
            while copy.saving { try await Task.sleep(for: .milliseconds(50)) }
            try await store.discard(draft)
        }
        copy.deletion = deletion
        Task {
            do {
                try await deletion.value
                store.outbox.saved(draft)
                done = true
                dismiss()
            } catch {
                self.error = "Couldn’t delete draft: \(error.localizedDescription)"
            }
            copy.deletion = nil
            busy = false
        }
    }

    private static func isBlank(_ d: Draft) -> Bool {
        [d.to, d.cc, d.bcc, d.subject, d.body].allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } && d.files.isEmpty
            && d.picturesInText.isEmpty
    }

    /// Changes so far into Drafts, replacing the last copy, sealed as closing seals them: with Encrypt on, encrypted
    /// for you (which needs no passphrase), never as plain text. Offline it's quiet, as on the web: the draft is
    /// saved when the connection is back, or waits to go on Send.
    private func autosave() async {
        guard !copy.saving else { return }
        copy.saving = true
        defer { copy.saving = false }
        while !copy.closed && !done && !busy && uploading == 0 && draft != saved && !Self.isBlank(draft) {
            saveState = .saving
            var snapshot = draft
            do {
                guard let sealed = try await store.sealed(snapshot, forSending: false) else { break }
                let copied = try await store.saveCopy(sealed)
                snapshot.adopt(copied)
                copy.saved = copied
                copy.latest = snapshot
                saved = snapshot
                // Its files have new ids in the new copy: the old ones went with the copy it replaced.
                draft.adopt(copied)
                if error?.hasPrefix(Self.notSaved) == true { error = nil }
                // If the editor changed during this write, the newer version is saved straight after.
                saveState = draft == saved ? .saved : .saving
            } catch {
                saveState = .idle
                if !MailStore.isOffline(error) && !(error is NotConnected) { self.error = Self.notSaved + error.localizedDescription }
                return
            }
        }
        if saveState == .saving { saveState = .idle }
    }

    private static let notSaved = "Your draft couldn’t be saved: "

    private func saveOnClose() {
        copy.closed = true
        let d = draft
        guard !done, d != saved, !Self.isBlank(d) else { return }
        let copy = copy
        let deletion = copy.deletion
        Task {
            if let deletion, (try? await deletion.value) != nil { return }
            // A save still under way made a newer copy; this one replaces that.
            while copy.saving { try? await Task.sleep(for: .milliseconds(50)) }
            var d = d
            if let newest = copy.saved { d.adopt(newest) }
            // That save may have had the last changes already.
            if d == copy.latest { return }
            do {
                // With Encrypt on, a draft is kept encrypted for you, never as plain text.
                guard let toSave = try await store.sealed(d, forSending: false) else { return }
                do {
                    _ = try await store.save(toSave)
                } catch {
                    if !store.outbox.savePaused(toSave) { throw error }
                }
            } catch {
                store.alert = "Your draft couldn’t be saved: \(error.localizedDescription)"
            }
        }
    }
}

/// The Send button stands out: Liquid Glass where there is any.
struct ProminentSend: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content.buttonStyle(.glassProminent)
        } else {
            content.buttonStyle(.borderedProminent)
        }
    }
}

/// Format → Insert Picture…, for the message window in front.
struct InsertPicture {
    let run: () -> Void
}

extension FocusedValues {
    @Entry var insertPicture: InsertPicture?
}

/// Format → Insert Picture…: pictures from a file panel, into the text of the message in front.
struct InsertPictureCommand: View {
    @FocusedValue(\.insertPicture) private var insertPicture

    var body: some View {
        Button("Insert Picture…") { insertPicture?.run() }
            .disabled(insertPicture == nil)
    }
}

/// A question before sending: what the message is missing, or may have wrong.
struct SendCheck {
    var date: Date?
    var recurrence: String?
    var attachment = false
    var noSubject = false
    var misspelled = 0

    var hasIssue: Bool { attachment || noSubject || misspelled > 0 }
    private var count: Int { (attachment ? 1 : 0) + (noSubject ? 1 : 0) + (misspelled > 0 ? 1 : 0) }

    var title: String {
        if count > 1 { return "Send this message anyway?" }
        if attachment { return "Did you mean to attach something?" }
        if noSubject { return "Send without a subject?" }
        return "Send with spelling mistakes?"
    }

    var sendLabel: String {
        if count > 1 { return "Send Anyway" }
        if attachment { return "Send Without Attachment" }
        if noSubject { return "Send Without Subject" }
        return "Send Anyway"
    }

    var message: String {
        var lines: [String] = []
        if attachment { lines.append("Your message mentions an attachment, but nothing is attached.") }
        if noSubject { lines.append("This message has no subject.") }
        if misspelled > 0 { lines.append(misspelled == 1 ? "1 word may be misspelled." : "\(misspelled) words may be misspelled.") }
        return lines.joined(separator: "\n")
    }
}

/// The newest copy of a message in Drafts, from saving in the background. A class, so a save that finishes after
/// the window has closed is still seen by the save on closing.
@MainActor
final class DraftCopy {
    /// Its id, and the ids it gave the files and pictures.
    var saved: SavedDraft?
    /// What it holds, as written (before sealing), with those ids.
    var latest: Draft?
    var saving = false
    /// The window closed: saving in the background stops, and the save on closing does the rest.
    var closed = false
    var deletion: Task<Void, Error>?
}

/// Saving to Drafts, said as on the web: "Saving…", then "Draft saved" until the next change.
enum SaveState {
    case idle, saving, saved

    var text: String {
        switch self {
        case .idle: ""
        case .saving: "Saving…"
        case .saved: "Draft saved"
        }
    }
}

struct ScheduleSheet: View {
    @Binding var date: Date
    let allowRepeat: Bool
    let schedule: (String?) -> Void
    @State private var recurrence = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Send Later").font(.headline)
            DatePicker("Send at", selection: $date, in: Date.now.addingTimeInterval(60)..., displayedComponents: [.date, .hourAndMinute])
                .datePickerStyle(.graphical)
                .labelsHidden()
            if allowRepeat {
                Picker("Repeat", selection: $recurrence) {
                    Text("Never").tag("")
                    Text("Daily").tag("daily")
                    Text("Weekly").tag("weekly")
                    Text("Monthly").tag("monthly")
                }
                if !recurrence.isEmpty {
                    Text("Repeats \(recurrence) at this time (\(TimeZone.current.identifier)) until stopped in Scheduled." + (recurrence == "monthly" ? " Shorter months use the last day." : ""))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Schedule") {
                    dismiss()
                    schedule(allowRepeat && !recurrence.isEmpty ? recurrence : nil)
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 320)
    }
}
