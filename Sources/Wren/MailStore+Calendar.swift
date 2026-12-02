import Foundation
import WrenKit

/// What the Calendar window asks of a sign-in: its events, saving them, and answering or opening an invitation.
extension MailStore {
    /// The sign-ins that have a calendar.
    var calendarLogins: [Login] { logins(with: Feature.calendar) }

    private func calendarAccount(_ login: Login) throws -> String {
        guard let account = login.personal?.id else { throw NotConnected() }
        return account
    }

    func calendarEvents(in login: Login, after: Date, before: Date) async throws -> (events: [CalendarEvent], more: Bool) {
        try await login.client.calendarEvents(after: after, before: before, account: calendarAccount(login))
    }

    /// Add an event (`id` nil) or change one of your own.
    func saveCalendarEvent(_ id: String?, _ fields: CalendarEventFields, in login: Login) async throws {
        let account = try calendarAccount(login)
        if let id {
            try await login.client.updateCalendarEvent(id, fields, account: account)
        } else {
            _ = try await login.client.createCalendarEvent(fields, account: account)
        }
    }

    func deleteCalendarEvent(_ id: String, in login: Login) async throws {
        try await login.client.deleteCalendarEvent(id, account: calendarAccount(login))
    }

    /// Answer an invitation from the calendar; returns who the answer went to.
    func answerInvitation(_ invite: CalendarEvent.Invitation, _ answer: Invite.Answer, comment: String, in login: Login) async throws -> String? {
        try await login.client.answer(invite: invite.emailId, answer, comment: comment, account: calendarAccount(login))
    }

    /// Show the conversation of an invitation in the main window, as a clicked notification does.
    func openInvitationMessage(_ invite: CalendarEvent.Invitation, in login: Login) {
        guard let account = login.personal?.id, let inbox = login.mailboxes[account]?.first(where: { $0.role == "inbox" }) else { return }
        show(invite.threadId, in: MailboxRef(login: login.id, account: account, mailbox: inbox.id))
    }
}
