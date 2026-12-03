import AppKit
import SwiftUI
import WrenKit

/// Senders' pictures fetched from the server, kept in memory for this run. A sender with no picture is
/// remembered too, so a 404 isn't asked again each time a message opens.
@MainActor
final class SenderPictures {
    static let shared = SenderPictures()

    private enum Entry {
        case picture(NSImage)
        /// The server has no picture for them.
        case absent
        /// The server couldn't be asked just now; try again after this time.
        case failed(until: Date)
    }

    private var entries: [String: Entry] = [:]
    private var inFlight: [String: Task<NSImage?, Never>] = [:]

    /// Forget every picture, so the next look asks the server again (after the Sender pictures setting changes).
    func clear() {
        entries = [:]
        inFlight = [:]
    }

    /// The picture for an address in an account, or nil when there is none (or it can't be fetched now).
    func picture(for address: String, in place: MailboxRef?, store: MailStore) async -> NSImage? {
        guard let source = store.fileSource(in: place) else { return nil }
        let key = "\(place?.login ?? store.threadPlace?.login ?? "")|\(source.account)|\(address.lowercased())"
        switch entries[key] {
        case .picture(let image): return image
        case .absent: return nil
        case .failed(let until) where until > Date(): return nil
        default: break
        }
        if let running = inFlight[key] { return await running.value }
        let task = Task { [client = source.client, account = source.account] () -> NSImage? in
            do {
                guard let data = try await client.avatar(address: address, account: account) else {
                    entries[key] = .absent
                    return nil
                }
                guard let image = NSImage(data: data) else {
                    entries[key] = .absent
                    return nil
                }
                entries[key] = .picture(image)
                return image
            } catch {
                entries[key] = .failed(until: Date().addingTimeInterval(60))
                return nil
            }
        }
        inFlight[key] = task
        let image = await task.value
        inFlight[key] = nil
        return image
    }
}

extension MailStore {
    /// The account a conversation window (or the open conversation) belongs to.
    func account(in place: MailboxRef?) -> Account? {
        guard let place = place ?? threadPlace, let login = login(place.login) else { return nil }
        return login.accounts.first { $0.id == place.account }
    }
}

/// The round picture before a sender's name: their picture when the server has one and the message passed the
/// sender checks, otherwise their initials on a colour, as on the web.
struct SenderAvatar: View {
    let email: Email
    @Environment(MailStore.self) private var store
    @Environment(\.conversationPlace) private var windowPlace
    @State private var image: NSImage?

    private var sender: EmailAddress? { email.from?.first }
    /// As on the web: mail that failed the sender checks doesn't wear someone's face or logo.
    private var trusted: Bool { email.spoofWarning != true && email.authResults?["dmarc"] != "fail" }
    private var wanted: Bool {
        store.account(in: windowPlace)?.has(Feature.avatars) == true && trusted && sender?.email.contains("@") == true
    }

    var body: some View {
        Avatar(address: sender, image: wanted ? image : nil)
            .task(id: wanted ? sender?.email.lowercased() : nil) {
                image = nil
                guard wanted, let address = sender?.email else { return }
                image = await SenderPictures.shared.picture(for: address, in: windowPlace, store: store)
            }
    }
}
