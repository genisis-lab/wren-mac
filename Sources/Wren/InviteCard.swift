import AppKit
import SwiftUI
import WrenKit

/// A calendar invitation in a message, as the web app's invite card shows it: what, when, where and who asks,
/// with Accept, Maybe and Decline (and a comment) sent to the organizer from Wren.
struct InviteCard: View {
    let email: Email
    let invite: Invite
    @Environment(MailStore.self) private var store
    @Environment(\.conversationPlace) private var windowPlace
    @State private var comment = ""
    @State private var sending: Invite.Answer?
    /// The answer just sent, and who it went to, until the message is loaded again with it.
    @State private var sent: (answer: Invite.Answer, to: String?)?
    @State private var problem: String?
    @State private var showGuests = false

    private var answer: Invite.Answer? { sent?.answer ?? invite.answer }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: invite.isCancelled ? "calendar.badge.minus" : "calendar")
                    .font(.title2)
                    .foregroundStyle(invite.isCancelled ? AnyShapeStyle(.red) : AnyShapeStyle(.tint))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(invite.summary.flatMap { $0.isEmpty ? nil : $0 } ?? "Invitation")
                        .font(.headline)
                    if invite.isCancelled {
                        Text("This event was canceled.").foregroundStyle(.red)
                    }
                    if let when = invite.when() { Label(when, systemImage: "clock") }
                    if let theirs = invite.organizerTime() { Text(theirs).font(.caption).foregroundStyle(.secondary) }
                    if invite.recurring == true { Label("Repeats", systemImage: "repeat").foregroundStyle(.secondary) }
                    if let place = invite.location, !place.isEmpty { Label(place, systemImage: "mappin.and.ellipse") }
                    if let organizer = invite.organizer {
                        Label("Organized by \(organizer.name.flatMap { $0.isEmpty ? nil : $0 } ?? organizer.email)", systemImage: "person")
                            .help(organizer.email)
                    }
                    guests
                    if let answer {
                        Label(answer.sentence + (sent?.to.map { " Wren let \($0) know." } ?? ""), systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }
                }
                .font(.callout)
                .textSelection(.enabled)
            }
            // Only where it can be answered: not cancelled, sent by its organizer, and from an account that can send.
            if invite.canReply == true, !invite.isCancelled, store.canSend(in: windowPlace) {
                HStack(spacing: 8) {
                    TextField("Add a comment (optional)", text: $comment)
                        .textFieldStyle(.roundedBorder)
                    ForEach(Invite.Answer.allCases, id: \.self) { choice in
                        let chosen = choice == answer
                        Button(choice.button) { reply(choice) }
                            .buttonStyle(.bordered)
                            .tint(chosen ? .accentColor : nil)
                            .fontWeight(chosen ? .semibold : .regular)
                            .accessibilityAddTraits(chosen ? .isSelected : [])
                            .help(chosen ? "Your answer" : "\(choice.button), and let the organizer know")
                    }
                    if sending != nil { ProgressView().controlSize(.small) }
                }
                .disabled(sending != nil)
            }
            if invite.joinURL != nil || invite.canAddToCalendar { actions }
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Invitation")
    }

    /// Who is invited: a line with the count and how many are going, which opens the list.
    @ViewBuilder
    private var guests: some View {
        if let summary = invite.guestSummary {
            Button { showGuests.toggle() } label: {
                Label(summary, systemImage: "person.2")
            }
            .buttonStyle(.plain)
            .accessibilityHint(showGuests ? "Hides who is invited" : "Shows who is invited")
            if showGuests {
                ForEach(invite.attendees ?? [], id: \.email) { guest in guestRow(guest) }
            }
        }
    }

    private func guestRow(_ guest: Invite.Person) -> some View {
        let mark = invite.mark(guest)
        return HStack(spacing: 6) {
            switch mark {
            case .going: Image(systemName: "checkmark").foregroundStyle(.green).accessibilityLabel("Going")
            case .notGoing: Image(systemName: "xmark").foregroundStyle(.red).accessibilityLabel("Not going")
            case .none: Image(systemName: "circle").hidden().accessibilityHidden(true)
            }
            Text(invite.label(guest))
            if invite.isOrganizer(guest) { Text("· organizer").foregroundStyle(.secondary) }
        }
        .padding(.leading, 20)
    }

    /// Join the video call, or put the event in Calendar.
    private var actions: some View {
        HStack(spacing: 8) {
            Spacer()
            if let url = invite.joinURL {
                Button { NSWorkspace.shared.open(url) } label: { Label("Join", systemImage: "video") }
                    .help("Open the meeting link")
            }
            if invite.canAddToCalendar {
                Button { addToCalendar() } label: { Label("Add to Calendar", systemImage: "calendar.badge.plus") }
                    .help("Add this event to Calendar")
            }
        }
        .buttonStyle(.bordered)
    }

    /// Write the event as a calendar file (a copy for Calendar, not an invitation to answer) and open it in Calendar.
    private func addToCalendar() {
        problem = nil
        do {
            let name = (invite.summary.flatMap { $0.isEmpty ? nil : $0 } ?? "Event").replacingOccurrences(of: "/", with: "-") + ".ics"
            let file = try MailStore.temporaryFile(name, Data(invite.icsFile().utf8))
            if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal") {
                NSWorkspace.shared.open([file], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
            } else {
                NSWorkspace.shared.open(file)
            }
        } catch {
            problem = error.localizedDescription
        }
    }

    private func reply(_ choice: Invite.Answer) {
        sending = choice
        problem = nil
        Task {
            do {
                let to = try await store.answer(email, choice, comment: comment, in: windowPlace)
                sent = (choice, to)
                comment = ""
            } catch {
                problem = error.localizedDescription
            }
            sending = nil
        }
    }
}
