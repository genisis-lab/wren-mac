import SwiftUI
import WrenKit

/// Device-local sends are always available, including when the server can't be reached.
struct OutboxView: View {
    @Environment(MailStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow
    @State private var removing: QueuedSend?
    @State private var problem: String?
    @State private var reload = 0

    private var local: [QueuedSend] {
        store.outbox.waiting.filter { store.login($0.login) != nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Outbox").font(.headline)
                Spacer()
                Button("Refresh", systemImage: "arrow.clockwise") { reload += 1 }
            }
            List {
                if !local.isEmpty || store.outbox.unreadable {
                    Section("On This Mac") {
                        if store.outbox.unreadable {
                            Text("Couldn’t read Outbox on this Mac. Its files have been kept.").foregroundStyle(.red)
                        }
                        ForEach(local) { item in localRow(item) }
                    }
                }
                ForEach(store.logins) { login in
                    ForEach(login.accounts.filter { $0.canSend != false }) { account in
                        Section(account.isPersonal ? login.username : account.name) {
                            if account.has(Feature.outbox) {
                                ServerOutbox(login: login, account: account.id, reload: reload, close: { dismiss() })
                            } else {
                                Text("Update this Wren server to see its queued and failed messages.").foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .listStyle(.inset)
            HStack {
                if let problem { Text(problem).foregroundStyle(.red) }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 580, height: 410)
        .padding(16)
        .confirmationDialog("Remove the copy on this Mac?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible, presenting: removing) { item in
            Button("Remove", role: .destructive) {
                if store.outbox.sending.contains(item.login) || !store.outbox.remove(item.id) {
                    problem = "Couldn’t stop this message. Check Sent before trying again."
                }
            }
            Button("Keep", role: .cancel) {}
        } message: { _ in
            Text("Any copy already saved to Drafts stays there.")
        }
    }

    private func localRow(_ item: QueuedSend) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.draft.subject.isEmpty ? "(No Subject)" : item.draft.subject).bold().lineLimit(1)
                Text(store.login(item.login)?.username ?? "").font(.caption).foregroundStyle(.secondary)
                Text(item.paused == true ? "Paused for editing" : "Waiting for connection").foregroundStyle(.secondary)
                if let at = item.sendAt { Text(at.formatted()).font(.caption) }
                if let error = item.problem { Text(error).foregroundStyle(.red) }
            }
            Spacer()
            if item.paused != true {
                Button("Retry") {
                    if let login = store.login(item.login) { store.sendOutbox(login, only: item.id) }
                }
            }
            // A sealed send may already contain encrypted files or a signature. Don't edit the packet as plain text.
            if item.draft.encrypt != true && item.draft.sign != true {
                Button("Edit") {
                    var paused = item
                    paused.paused = true
                    guard store.outbox.update(paused) else {
                        problem = "Couldn’t pause sending. Check Outbox before trying again."
                        return
                    }
                    dismiss()
                    openWindow(id: "compose", value: paused.draft)
                }
            }
            Button(item.paused == true ? "Remove" : "Cancel") { removing = item }
        }
        .disabled(store.outbox.sending.contains(item.login))
        .padding(.vertical, 4)
    }
}

private struct ServerOutbox: View {
    @Environment(MailStore.self) private var store
    let login: Login
    let account: String
    let reload: Int
    let close: () -> Void
    @State private var items: [OutboxDelivery] = []
    @State private var next: String?
    @State private var working = false
    @State private var loaded = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !loaded && problem == nil {
                ProgressView().controlSize(.small)
            } else if items.isEmpty && problem == nil {
                Text("No pending or failed messages.").foregroundStyle(.secondary)
            }
            ForEach(items) { item in row(item) }
            if let problem { Text(problem).foregroundStyle(.red) }
            if let next {
                Button("Load Older") { Task { await load(before: next) } }.disabled(working)
            }
        }
        .task(id: reload) {
            await load()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
                if !working && items.count <= 50 { await load() }
            }
        }
    }

    private func status(_ item: OutboxDelivery) -> String {
        if item.status == "failed" { return "Not delivered" }
        if item.status == "sending" { return "Sending…" }
        if item.nextAttempt <= .now { return "Queued" }
        let when = item.nextAttempt.formatted(date: .abbreviated, time: .shortened)
        return item.error == nil ? "Scheduled \(when)" : "Retrying \(when)"
    }

    private func row(_ item: OutboxDelivery) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.subject.isEmpty ? "(No Subject)" : item.subject).bold().lineLimit(1)
                Text("\(item.sender) · \(status(item))").foregroundStyle(.secondary).font(.caption)
                if let recurrence = item.recurrence { Text("Repeats \(recurrence) · Editing ends this series").font(.caption) }
                if let error = item.error { Text(error).foregroundStyle(.red).lineLimit(3) }
            }
            Spacer()
            if item.status == "failed" {
                Button("Retry") { change(item, retry: true) }
            } else if item.canStop {
                Button("Edit") { change(item, edit: true) }
                Button(item.recurrence == nil ? "Cancel" : "Stop Repeats") { change(item) }
            }
        }
        .disabled(working)
        .padding(.vertical, 4)
    }

    private func load(before: String? = nil) async {
        guard !working else { return }
        working = true
        defer { working = false }
        do {
            let page = try await login.client.personalOutbox(account: account, before: before)
            guard !Task.isCancelled else { return }
            items = before == nil ? page.list : items + page.list
            next = page.next
            loaded = true
            problem = nil
        } catch {
            if !Task.isCancelled { problem = error.localizedDescription }
        }
    }

    private func change(_ item: OutboxDelivery, retry: Bool = false, edit: Bool = false) {
        guard !working else { return }
        working = true
        Task {
            do {
                if retry {
                    try await login.client.retryDelivery(emailId: item.emailId, account: account)
                    await store.refresh(login)
                } else {
                    try await store.cancelScheduled(item.submission, login: login.id, account: account, edit: edit)
                }
                working = false
                if edit { close() } else { await load() }
            } catch {
                working = false
                problem = error.localizedDescription
            }
        }
    }
}
