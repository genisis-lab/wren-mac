import SwiftUI
import WrenKit

/// Notes above the list: Trash and Spam's automatic emptying, and a paused sending account.
struct ListNotices: View {
    @Environment(MailStore.self) private var store

    var body: some View {
        VStack(spacing: 0) {
            if let ref = store.retentionNoticeRef {
                RetentionNotice(ref: ref)
            }
            if store.listHasPausedSending {
                PausedSendingBar()
            }
        }
    }
}

extension MailStore {
    /// The Trash or Spam shown on its own, with something in it and the server's days known.
    var retentionNoticeRef: MailboxRef? {
        guard let ref = selectedMailbox, ref != .allInboxes, MailView(id: ref.mailbox) == nil, !conversations.isEmpty,
              let role = mailbox(ref)?.role, role == "trash" || role == "junk",
              login(ref.login)?.preferences?.retention != nil else { return nil }
        return ref
    }

    /// Whether the list shows a sign-in whose sending is paused (any sign-in, in All Inboxes).
    var listHasPausedSending: Bool {
        guard let ref = selectedMailbox else { return false }
        if ref == .allInboxes { return logins.contains { $0.preferences?.sendingPaused == true } }
        return login(ref.login)?.preferences?.sendingPaused == true
    }
}

private struct RetentionNotice: View {
    let ref: MailboxRef
    @Environment(MailStore.self) private var store

    private var isTrash: Bool { store.mailbox(ref)?.role == "trash" }

    private var text: String {
        let days = store.login(ref.login)?.preferences?.retention.map { isTrash ? $0.trashDays : $0.spamDays } ?? 0
        return "Messages that have been in \(isTrash ? "Trash" : "Spam") more than \(days) days will be deleted automatically."
    }

    var body: some View {
        HStack(spacing: 6) {
            Text(text)
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Button(isTrash ? "Empty Trash Now" : "Delete All Spam Messages Now") { store.confirmingEmpty = ref }
                .buttonStyle(.link)
        }
        .font(.caption)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.bar)
    }
}

private struct PausedSendingBar: View {
    var body: some View {
        Label("Sending is paused for your account because of unusual activity. You can still read and receive mail. Contact your administrator to turn sending back on.", systemImage: "exclamationmark.triangle.fill")
            .font(.caption)
            .foregroundStyle(.red)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.red.opacity(0.12))
    }
}
