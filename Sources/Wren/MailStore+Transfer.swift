import Foundation
import WrenKit

/// An import or an export waiting in its sheet (File → Import Mailbox…, Mailbox → Export Mailbox…).
struct MailTransfer: Identifiable {
    enum Kind { case importing, exporting }
    let id = UUID()
    var kind: Kind
    var login: String
    var account: String
    /// The mailbox to export; for an import, the one to start with in the folder list.
    var mailbox: String?
}

extension MailStore {
    /// The sign-in and account an import goes to: the selected mailbox's, else the first Inbox's.
    func beginImport() {
        let ref = selectedMailbox.flatMap { $0 == .allInboxes ? nil : $0 } ?? inboxes.first
        guard let ref else { return }
        mailTransfer = MailTransfer(kind: .importing, login: ref.login, account: ref.account)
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
