import Foundation

/// The Inbox's tabs, as the web has them (Feature.categories). The raw value is what the server calls the category.
public enum InboxTab: String, CaseIterable, Sendable, Identifiable {
    case primary, updates, promotions

    public var id: String { rawValue }

    /// The tab's name, as the web labels it.
    public var title: String {
        switch self {
        case .primary: "Primary"
        case .updates: "Updates"
        case .promotions: "Promotions"
        }
    }

    /// What the tab says when it has nothing in it, as the web does.
    public var emptyText: String {
        switch self {
        case .primary: "You’re all caught up"
        case .updates: "No updates: receipts, alerts and notifications go here"
        case .promotions: "No promotions: newsletters and offers go here"
        }
    }
}

extension JMAPClient {
    /// How many conversations with unread mail each tab has: one Email/query for each, in one request.
    public func unreadCounts(account: String, inbox: String) async throws -> [InboxTab: Int] {
        let a = JSON.string(account)
        let calls: [(String, JSON)] = InboxTab.allCases.map { tab in
            ("Email/query", [
                "accountId": a,
                "filter": ["inMailbox": .string(inbox), "category": .string(tab.rawValue), "notKeyword": "$seen"],
                "collapseThreads": true, "calculateTotal": true, "limit": 0,
            ])
        }
        let r = try await call(calls)
        var out: [InboxTab: Int] = [:]
        for (i, tab) in InboxTab.allCases.enumerated() { out[tab] = r[i]["total"]?.int ?? 0 }
        return out
    }

    /// Move conversations to an inbox tab (Thread/act "category"); future mail from the same sender follows.
    public func moveToTab(_ tab: InboxTab, threads: [String], account: String) async throws {
        guard !threads.isEmpty else { return }
        _ = try await call([("Thread/act", [
            "accountId": .string(account), "threadIds": .array(threads.map(JSON.string)),
            "action": ["type": "category", "category": .string(tab.rawValue)],
        ])])
    }
}
