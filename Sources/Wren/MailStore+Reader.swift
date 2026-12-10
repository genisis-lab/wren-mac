import AppKit
import Foundation
import WrenKit

/// What the reader's message headers need: where a message lives, saving its files, and saving its sender.
extension MailStore {
    /// The list mixes mailboxes (All Inboxes, a search of all mail, Starred, Important, All Mail…), so a message says
    /// which one it is in.
    var listMixesFolders: Bool { selectedMailbox == .allInboxes || searchingEverywhere || selectedView != nil }

    /// "Inbox", "Archive" or a label's name, with the account when there are several, for a message in a list that
    /// mixes mailboxes. Nil elsewhere, and in a conversation window.
    func folderLabel(of email: Email, in place: MailboxRef?) -> String? {
        guard place == nil, listMixesFolders, let at = threadPlace, let owner = login(at.login) else { return nil }
        let inside = (owner.mailboxes[at.account] ?? []).filter { email.mailboxIds[$0.id] == true }
        let folders = inside.filter { $0.role != nil }
        let labels = inside.filter { $0.role == nil }
        let names = (folders + labels).prefix(3).map(\.name)
        guard !names.isEmpty else { return nil }
        let label = names.joined(separator: ", ")
        return logins.count > 1 ? label + " — " + owner.username : label
    }

    /// The sign-in and its personal account, when the server keeps contacts.
    private func contactsAccount(in place: MailboxRef?) -> (login: Login, account: String)? {
        guard let at = place ?? threadPlace, let owner = login(at.login),
              let personal = owner.personal, personal.has(Feature.contacts)
        else { return nil }
        return (owner, personal.id)
    }

    /// The sender can be saved: the account has contacts, and the message has a sender address.
    func canAddSender(of email: Email, in place: MailboxRef? = nil) -> Bool {
        guard let address = email.from?.first?.email, !address.isEmpty else { return false }
        return contactsAccount(in: place) != nil
    }

    /// Save the message's sender as a contact, and say what came of it (`saved` is false when it failed).
    func addSenderToContacts(of email: Email, in place: MailboxRef? = nil) async -> (saved: Bool, note: String) {
        guard let sender = email.from?.first, !sender.email.isEmpty, let target = contactsAccount(in: place) else {
            return (false, "This account has no contacts.")
        }
        do {
            let saved = try await target.login.client.savedContacts(account: target.account)
            if saved.contains(where: { $0.email.caseInsensitiveCompare(sender.email) == .orderedSame }) {
                return (true, "\(sender.displayName) is already in your contacts.")
            }
            let name = sender.name ?? ""
            _ = try await target.login.client.createContact(ContactEntry(name: name, email: sender.email), account: target.account)
            return (true, "\(sender.displayName) was added to your contacts.")
        } catch {
            return (false, error.localizedDescription)
        }
    }

    /// For the Message menu: save the sender; what went wrong goes in the alert. True when they're in Contacts.
    func reportAddingSender(of email: Email) async -> Bool {
        let result = await addSenderToContacts(of: email)
        if !result.saved { alert = result.note }
        return result.saved
    }

    /// Ask for a folder, then save every file into it (numbered when a name is taken), as the tiles do one by one.
    func saveAttachments(_ files: [BodyPart], in place: MailboxRef? = nil) {
        guard !files.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Save"
        panel.message = files.count == 1 ? "Choose where to save the attachment." : "Choose where to save the \(files.count) attachments."
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        Task {
            do {
                for file in files {
                    let data = try await download(file, in: place)
                    try writeUnique(data, named: file.name ?? "Attachment", in: folder)
                }
            } catch {
                alert = error.localizedDescription
            }
        }
    }

    private func writeUnique(_ data: Data, named raw: String, in folder: URL) throws {
        var clean = raw.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-").trimmingCharacters(in: .whitespaces)
        if clean.isEmpty { clean = "Attachment" }
        let name = clean as NSString
        var url = folder.appendingPathComponent(clean)
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            let numbered = name.pathExtension.isEmpty ? "\(name) \(n)" : "\(name.deletingPathExtension) \(n).\(name.pathExtension)"
            url = folder.appendingPathComponent(numbered)
            n += 1
        }
        try data.write(to: url, options: .withoutOverwriting)
    }
}
