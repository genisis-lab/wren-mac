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
    /// The sender stopped this copy to edit. It stays here until saved to Drafts or sent again.
    var paused: Bool?
}

/// The messages waiting to send, oldest first.
@Observable
final class Outbox {
    private(set) var waiting: [QueuedSend] = []
    private(set) var unreadable = false

    init() {
        do { waiting = try Self.kept.read() }
        catch { unreadable = true }
    }
    /// Sign-ins whose messages are being sent now: one go at a time.
    var sending: Set<String> = []
    /// The next try, after one that found Wren out of reach.
    @ObservationIgnored var retry: Task<Void, Never>?

    func count(_ login: String) -> Int { waiting.filter { $0.login == login && $0.paused != true }.count }

    /// Why Wren wouldn't save a message from this sign-in that's still waiting, if it wouldn't.
    func problem(_ login: String) -> String? { waiting.first { $0.login == login && $0.problem != nil }?.problem }

    private func replace(_ items: [QueuedSend]) -> Bool {
        guard !unreadable, Self.kept.save(items) else { return false }
        waiting = items
        return true
    }

    func add(_ item: QueuedSend) -> Bool {
        let previous = waiting.filter { !($0.paused == true && $0.draft.id == item.draft.id && $0.login == item.login) }
        return replace(previous + [item])
    }

    @discardableResult
    func update(_ item: QueuedSend) -> Bool {
        guard waiting.contains(where: { $0.id == item.id }) else { return false }
        return replace(waiting.map { $0.id == item.id ? item : $0 })
    }

    @discardableResult
    func remove(_ id: UUID) -> Bool { replace(waiting.filter { $0.id != id }) }

    func saved(_ draft: Draft) {
        if let paused = waiting.first(where: { $0.paused == true && $0.draft.id == draft.id }) { remove(paused.id) }
    }

    func savePaused(_ draft: Draft) -> Bool {
        guard var item = waiting.first(where: { $0.paused == true && $0.draft.id == draft.id }) else { return false }
        item.draft = draft
        item.savedAs = nil
        return update(item)
    }

    /// Removing a sign-in takes what it had waiting with it, as signing out does on the web.
    func forget(_ login: String) {
        waiting.removeAll { $0.login == login }
        if !unreadable { Self.kept.save(waiting) }
    }

    /// Kept in Application Support/Wren/Waiting.sqlite; kept in Outbox.json before.
    private static let kept = KeptList<QueuedSend>(
        "outbox", in: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Wren"),
        legacyFile: "Outbox.json"
    )

}

extension MailStore {
    /// Keep a message that couldn't be sent because Wren can't be reached, to send once it can. `savedAs` is its copy
    /// in Drafts when it got that far.
    func queueSend(_ draft: Draft, at date: Date?, savedAs: String?) -> Bool {
        var draft = draft
        // From the same sign-in later, whichever others there are by then.
        guard let login = draft.login == nil ? logins.first : self.login(draft.login) else { return false }
        draft.login = login.id
        guard outbox.add(QueuedSend(login: login.id, draft: draft, sendAt: date, savedAs: savedAs)) else { return false }
        retryOutboxSoon()
        return true
    }

    /// Send the messages waiting from a sign-in, in the background, so a reconnect doesn't cut them off.
    func sendOutbox(_ login: Login, only id: UUID? = nil) {
        guard outbox.count(login.id) > 0, !outbox.sending.contains(login.id) else { return }
        outbox.sending.insert(login.id)
        Task {
            await sendWaiting(login, only: id)
            outbox.sending.remove(login.id)
        }
    }

    /// Oldest first, each saved to Drafts and then sent. One Wren refuses stays in Drafts, with an alert, as on the
    /// web; one it won't even save there keeps waiting, so nothing written is lost.
    private func sendWaiting(_ login: Login, only selected: UUID?) async {
        for var item in outbox.waiting where item.login == login.id && item.paused != true && (selected == nil || selected == item.id) {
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
                    guard outbox.update(item) else {
                        alert = "Couldn’t update Outbox on this Mac. Check Drafts before trying again."
                        return
                    }
                    id = copied.id
                }
                guard self.login(login.id) === login else { return }
                // At Send Later's time when that's still to come; now otherwise.
                try await send(item.draft, savedAs: id, at: item.sendAt.flatMap { $0 > .now ? $0 : nil })
                guard outbox.remove(item.id) else {
                    alert = "Wren accepted the message but couldn’t clear its local copy. Check Sent before trying again."
                    return
                }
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
