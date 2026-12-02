import Foundation
import WrenKit

/// An import or an export waiting in its sheet (File → Import Mail… and Export All Mail…, Mailbox → Export Mailbox…).
struct MailTransfer: Identifiable {
    enum Kind { case importing, exporting }
    let id = UUID()
    var kind: Kind
    var login: String
    var account: String
    /// The mailbox to export; nil exports all of the account's mail.
    var mailbox: String?
}

extension MailStore {
    /// The sign-in an import or a whole export is for: the selected mailbox's, else the first Inbox's.
    private var transferLogin: Login? {
        let ref = selectedMailbox.flatMap { $0 == .allInboxes ? nil : $0 } ?? inboxes.first
        return ref.flatMap { login($0.login) }
    }

    /// Import into that sign-in's own account.
    func beginImport() {
        guard let login = transferLogin, let account = login.personal?.id else { return }
        mailTransfer = MailTransfer(kind: .importing, login: login.id, account: account)
    }

    /// Export all of that sign-in's own mail, as the web's export does.
    func beginExportAll() {
        guard let login = transferLogin, let account = login.personal?.id else { return }
        mailTransfer = MailTransfer(kind: .exporting, login: login.id, account: account)
    }

    /// Whether a mailbox can be exported: a folder or label, not All Inboxes or a view such as Starred.
    func canExport(_ ref: MailboxRef?) -> Bool {
        guard let ref, ref != .allInboxes, MailView(id: ref.mailbox) == nil else { return false }
        return mailbox(ref) != nil
    }

    func beginExport(_ ref: MailboxRef? = nil) {
        guard let ref = ref ?? selectedMailbox, canExport(ref) else { return }
        mailTransfer = MailTransfer(kind: .exporting, login: ref.login, account: ref.account, mailbox: ref.mailbox)
    }
}
