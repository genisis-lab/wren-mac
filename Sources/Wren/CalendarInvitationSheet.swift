import SwiftUI
import WrenKit

/// An invitation in the calendar: who asks, who is going and your answer, with Open Message and, where it can be
/// answered, the same choices as the invitation card in the reader.
struct CalendarInvitationSheet: View {
    let event: CalendarEvent
    let login: Login
    let answered: () -> Void
    @Environment(MailStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var comment = ""
    @State private var sending: Invite.Answer?
    @State private var sent: Invite.Answer?
    @State private var problem: String?

    private var invite: CalendarEvent.Invitation? { event.invite }
    private var yours: Invite.Answer? { sent ?? invite?.yourAnswer }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(event.displayTitle).font(.headline)
            Label(event.daysText ?? event.timeText, systemImage: "clock")
            if event.recurring { Label("Repeats", systemImage: "repeat").foregroundStyle(.secondary) }
            if let place = event.location, !place.isEmpty { Label(place, systemImage: "mappin.and.ellipse") }
            people
            status
            if let notes = event.notes, !notes.isEmpty { Text(notes).font(.callout).foregroundStyle(.secondary).lineLimit(6) }
            answers
            if let problem { Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
            footer
        }
        .textSelection(.enabled)
        .padding(16)
        .frame(width: 460)
    }

    @ViewBuilder
    private var people: some View {
        if let invite {
            if let organizer = invite.organizer {
                Label("Organized by \(organizer.label)", systemImage: "person").help(organizer.email)
            }
            if !invite.attendees.isEmpty {
                ForEach(invite.attendees, id: \.email) { guest in CalendarGuestRow(guest: guest, organizer: invite.organizer?.email) }
            }
        }
    }

    @ViewBuilder
    private var status: some View {
        if invite?.cancelled == true {
            Text("This event was canceled.").foregroundStyle(.red)
        } else if let yours {
            Label(yours.sentence, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        } else {
            Text("Not answered yet").foregroundStyle(.secondary)
        }
    }

    /// The card's choices, for an invitation that can be answered from here.
    @ViewBuilder
    private var answers: some View {
        if let invite, invite.canReply, !invite.cancelled {
            TextField("Add a comment (optional)", text: $comment).textFieldStyle(.roundedBorder)
            HStack {
                ForEach(Invite.Answer.allCases, id: \.self) { choice in
                    Button(choice.button) { reply(choice, invite) }
                        .fontWeight(weight(choice))
                        .help(hint(choice))
                }
                if sending != nil { ProgressView().controlSize(.small) }
            }
            .disabled(sending != nil)
        }
    }

    private var footer: some View {
        HStack {
            if let invite {
                Button("Open Message") {
                    store.openInvitationMessage(invite, in: login)
                    dismiss()
                }
            }
            Spacer()
            Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
        }
    }

    private func weight(_ choice: Invite.Answer) -> Font.Weight { choice == yours ? .semibold : .regular }

    private func hint(_ choice: Invite.Answer) -> String {
        choice == yours ? "Your answer" : choice.button + ", and let the organizer know"
    }

    private func reply(_ choice: Invite.Answer, _ invite: CalendarEvent.Invitation) {
        sending = choice
        problem = nil
        Task {
            do {
                _ = try await store.answerInvitation(invite, choice, comment: comment, in: login)
                sent = choice
                comment = ""
                answered()
            } catch {
                problem = error.localizedDescription
            }
            sending = nil
        }
    }
}

/// One guest: a mark for going or not going, the name, and "organizer" for who asked.
private struct CalendarGuestRow: View {
    let guest: CalendarEvent.Invitation.Person
    let organizer: String?

    private var mark: String {
        switch guest.status {
        case "ACCEPTED": "checkmark"
        case "DECLINED": "xmark"
        default: "circle.dotted"
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: mark).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(guest.label)
            if guest.email == organizer { Text("· organizer").foregroundStyle(.secondary) }
        }
        .padding(.leading, 20)
    }
}
