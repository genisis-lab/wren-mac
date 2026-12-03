import Foundation
import Observation
import WrenKit

/// A message sent while Wren couldn't be reached. It waits on this Mac, so it survives quitting, and goes out once
/// the connection is back, as on the web. It's kept as it would have gone: with Encrypt on, only the encrypted text.
/// Its files and pictures are on Wren already, named by id, and stay there while it's unsent.
struct QueuedSend: Codable, Equatable, Identifiable {
    var id = UUID()
    /// The sign-in it goes from.
    var login: String
    /// The message; `replaces` is its copy in Drafts.
    var draft: Draft
    /// Send Later's time, or nil to send straight away.
    var sendAt: Date?
    /// Its copy in Drafts, once saved there on an earlier try: only sending it is left, so a try after one whose
    /// answer was lost can't send it twice.
    var savedAs: String?
    /// Why Wren wouldn't save it last time (said once).
    var problem: String?
    var queued = Date.now
}

/// The messages waiting to send, oldest first.
@Observable
final class Outbox {
    private(set) var waiting: [QueuedSend] = Outbox.load()
    /// Sign-ins whose messages are being sent now: one go at a time.
    @ObservationIgnored var sending: Set<String> = []
    /// The next try, after one that found Wren out of reach.
    @ObservationIgnored var retry: Task<Void, Never>?

    func count(_ login: String) -> Int { waiting.filter { $0.login == login }.count }

    /// Why Wren wouldn't save a message from this sign-in that's still waiting, if it wouldn't.
    func problem(_ login: String) -> String? { waiting.first { $0.login == login && $0.problem != nil }?.problem }

    func add(_ item: QueuedSend) {
        waiting.append(item)
        save()
    }

    func update(_ item: QueuedSend) {
        guard let i = waiting.firstIndex(where: { $0.id == item.id }) else { return }
        waiting[i] = item
        save()
    }

    func remove(_ id: UUID) {
        waiting.removeAll { $0.id == id }
        save()
    }

    /// Removing a sign-in takes what it had waiting with it, as signing out does on the web.
    func forget(_ login: String) {
        waiting.removeAll { $0.login == login }
        save()
    }

    private static var file: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Wren/Outbox.json")
    }

    private static func load() -> [QueuedSend] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        return (try? JSONDecoder().decode([QueuedSend].self, from: data)) ?? []
    }

    private func save() {
        let file = Self.file
        if waiting.isEmpty {
            try? FileManager.default.removeItem(at: file)
            return
        }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(waiting).write(to: file, options: .atomic)
    }
}

extension MailStore {
    /// Keep a message that couldn't be sent because Wren can't be reached, to send once it can. `savedAs` is its copy
    /// in Drafts when it got that far.
    func queueSend(_ draft: Draft, at date: Date?, savedAs: String?) {
        var draft = draft
        // From the same sign-in later, whichever others there are by then.
        draft.login = (self.login(draft.login) ?? logins.first)?.id ?? draft.login
        outbox.add(QueuedSend(login: draft.login ?? "", draft: draft, sendAt: date, savedAs: savedAs))
        retryOutboxSoon()
    }

    /// Send the messages waiting from a sign-in, in the background, so a reconnect doesn't cut them off.
    func sendOutbox(_ login: Login) {
        guard outbox.count(login.id) > 0, !outbox.sending.contains(login.id) else { return }
        outbox.sending.insert(login.id)
        Task {
            await sendWaiting(login)
            outbox.sending.remove(login.id)
        }
    }

    /// Oldest first, each saved to Drafts and then sent. One Wren refuses stays in Drafts, with an alert, as on the
    /// web; one it won't even save there keeps waiting, so nothing written is lost.
    private func sendWaiting(_ login: Login) async {
        for var item in outbox.waiting where item.login == login.id {
            guard self.login(login.id) === login else { return }
            do {
                let id: String
                if let savedAs = item.savedAs {
                    id = savedAs
                } else {
                    let copied = try await saveCopy(item.draft)
                    item.draft.adopt(copied)
                    item.savedAs = copied.id
                    item.problem = nil
                    outbox.update(item)
                    id = copied.id
                }
                guard self.login(login.id) === login else { return }
                // At Send Later's time when that's still to come; now otherwise.
                try await send(item.draft, savedAs: id, at: item.sendAt.flatMap { $0 > .now ? $0 : nil })
                outbox.remove(item.id)
            } catch JMAPError.unauthorized(_) {
                // The app password was turned down: it waits for signing in again.
                return
            } catch {
                if Self.isOffline(error) || (error as? URLError)?.code == .cancelled {
                    retryOutboxSoon()
                    return
                }
                let subject = item.draft.subject.isEmpty ? "No Subject" : item.draft.subject
                let reason = error.localizedDescription.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
                if item.savedAs != nil {
                    outbox.remove(item.id)
                    alert = "Couldn’t send “\(subject)”: \(reason). It’s in Drafts."
                } else if item.problem == nil {
                    item.problem = error.localizedDescription
                    outbox.update(item)
                    alert = "Couldn’t send “\(subject)” or save it in Drafts: \(reason). It’s still waiting to send."
                }
            }
        }
    }

    /// Try again in 30 seconds too, as the web does: the connection can come back before Wren's stream notices.
    private func retryOutboxSoon() {
        guard outbox.retry == nil else { return }
        outbox.retry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard let self else { return }
            outbox.retry = nil
            for login in logins { sendOutbox(login) }
        }
    }
}
