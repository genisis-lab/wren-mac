import Foundation
import Observation
import WrenKit

/// The latest Package/get answer of each sign-in that has packages, by conversation, for the chip on an inbox row and
/// the card above a conversation. Asked again at most once a minute.
@MainActor
@Observable
final class PackageShelf {
    static let shared = PackageShelf()

    /// The package of each conversation (the newest news when a conversation has several). Conversation ids are
    /// the server's, so two sign-ins could share one; the newest wins then.
    private(set) var byThread: [String: Package] = [:]
    @ObservationIgnored private var asked: Date?
    @ObservationIgnored private var asking = false

    func package(for threadId: String) -> Package? { byThread[threadId] }

    /// Read the packages of every sign-in that has them, unless that was done in the last minute.
    func refreshIfStale(_ store: MailStore) async {
        if asking { return }
        if let asked, Date().timeIntervalSince(asked) < 60 { return }
        let logins = store.logins(with: Feature.packages)
        if logins.isEmpty { return }
        asking = true
        asked = Date()
        defer { asking = false }
        var found: [Package] = []
        for login in logins {
            guard let account = login.personal?.id else { continue }
            if let list = try? await login.client.packages(account: account) { found += list }
        }
        byThread = Self.latest(found)
    }

    /// One package per conversation: the one reported last.
    static func latest(_ list: [Package]) -> [String: Package] {
        var out: [String: Package] = [:]
        for p in list where !p.threadId.isEmpty {
            if let have = out[p.threadId], have.statusAt >= p.statusAt { continue }
            out[p.threadId] = p
        }
        return out
    }
}
