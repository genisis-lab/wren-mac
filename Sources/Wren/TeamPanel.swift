import SwiftUI
import WrenKit

/// Both the main reader and detached conversation windows show the same controls.
struct TeamPanel: View {
    @Environment(MailStore.self) private var store
    @Environment(\.conversationPlace) private var windowPlace
    let thread: String

    var body: some View {
        if let place = windowPlace ?? store.threadPlace,
           let login = store.login(place.login),
           login.accounts.first(where: { $0.id == place.account })?.has(Feature.team) == true {
            TeamControls(login: login, account: place.account, thread: thread)
                .id([login.id, place.account, thread])
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
        }
    }
}

private struct TeamControls: View {
    @Environment(MailStore.self) private var store
    let login: Login
    let account: String
    let thread: String
    @State private var team: TeamThread?
    @State private var expanded = false
    @State private var text = ""
    @State private var problem: String?
    @State private var busy = false
    @State private var generation = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let team {
                HStack {
                    Picker("Assign conversation", selection: Binding(
                        get: { team.assignedTo },
                        set: { member in update(.assign(member)) }
                    )) {
                        Text("Unassigned").tag(nil as Int?)
                        ForEach(team.members) { member in
                            let label = member.name.isEmpty ? member.email : member.name
                            Text(label + (member.id == team.me ? " (me)" : "")).tag(Optional(member.id))
                        }
                    }
                    .labelsHidden()
                    .accessibilityLabel("Assign conversation")
                    .lineLimit(1)
                    Button(team.resolved ? "Reopen" : "Resolve") { update(.resolve(!team.resolved)) }
                }
                DisclosureGroup("Internal Notes (\(team.notes.count)\(team.olderNotes ? "+" : ""))", isExpanded: $expanded) {
                    notes(team)
                }
            }
            if let problem {
                Text(problem).foregroundStyle(.secondary).font(.callout)
                Button("Try Again") { Task { await load() } }
            }
        }
        .disabled(busy)
        .padding(10)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
        .task {
            while !Task.isCancelled {
                if !busy { await load() }
                do { try await Task.sleep(for: .seconds(expanded ? 10 : 30)) }
                catch { return }
            }
        }
    }

    private func notes(_ team: TeamThread) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Only mailbox members can see these notes. They’re never included in replies.")
                .font(.caption).foregroundStyle(.secondary)
            if team.olderNotes { Text("Showing the latest 50 notes.").font(.caption) }
            ForEach(team.notes) { note in
                HStack {
                    Text(note.author).bold()
                    Text(note.date.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                }
                Text(note.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            TextField("Leave a note for the team", text: $text, axis: .vertical)
                .lineLimit(2...5)
                .textFieldStyle(.roundedBorder)
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            Button("Add Note") { update(.note(trimmed)) }
                .disabled(trimmed.isEmpty || trimmed.utf16.count > 2000)
            if trimmed.utf16.count > 2000 { Text("Shorten your note to 2,000 characters.").font(.caption) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 6)
    }

    private func update(_ change: TeamChange) {
        busy = true
        Task {
            await load(change)
            busy = false
        }
    }

    private func load(_ change: TeamChange? = nil) async {
        generation += 1
        let request = generation
        do {
            let found = try await login.client.team(thread: thread, account: account, change: change)
            guard request == generation, !Task.isCancelled else { return }
            team = found
            problem = nil
            if let change {
                if case .note = change { text = "" }
                else { await store.loadList() }
            }
        } catch {
            guard request == generation, !Task.isCancelled else { return }
            team = nil
            problem = error.localizedDescription
        }
    }
}
