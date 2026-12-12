import AppKit
import SwiftUI
import WrenKit

/// What sits above the list: the Inbox's tabs when it has them, then the "select all" bar.
struct ListHeader: View {
    @Environment(MailStore.self) private var store

    var body: some View {
        VStack(spacing: 0) {
            if store.shownInboxTab != nil { InboxTabBar() }
            ListNotices()
            SaveSearchBar()
            SelectAllBar()
        }
        // What the rows and the sidebar show beside the list: the packages behind the rows' chips and the reader's
        // card (the rows ask again as they show), and the saved searches (the sidebar's section is empty until then).
        .task(id: store.selectedMailbox) {
            await PackageShelf.shared.refreshIfStale(store)
            await SavedSearches.shared.loadIfNeeded(store)
        }
    }
}

extension InboxTab {
    /// An SF Symbol close to the web's icon for the tab (Inbox, BellRing, Megaphone).
    var symbol: String {
        switch self {
        case .primary: "tray"
        case .updates: "bell.badge"
        case .promotions: "megaphone"
        }
    }
}

/// Primary, Updates and Promotions, each with how many conversations have unread mail.
private struct InboxTabBar: View {
    @Environment(MailStore.self) private var store

    var body: some View {
        HStack(spacing: 4) {
            ForEach(InboxTab.allCases) { tab in
                InboxTabButton(tab: tab, selected: store.inboxTab == tab, unread: store.tabUnread[tab] ?? 0)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.bar)
    }
}

private struct InboxTabButton: View {
    let tab: InboxTab
    let selected: Bool
    let unread: Int
    @Environment(MailStore.self) private var store

    var body: some View {
        Button {
            Task { await store.selectInboxTab(tab) }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: tab.symbol)
                Text(tab.title)
                if unread > 0 { Text(unread.formatted()).foregroundStyle(.secondary) }
            }
            .font(.subheadline.weight(selected ? .semibold : .regular))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(selected ? Color.accentColor.opacity(0.15) : Color.clear, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(unread > 0 ? "\(tab.title), \(unread) unread" : tab.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// "No reply · sent 3 days ago": sent mail that came back because nobody answered, in the web's warning tint.
struct NudgeChip: View {
    let sent: Date?

    var body: some View {
        let when = sent.map { " · sent " + snoozedText($0) } ?? ""
        Text("No reply" + when)
            .font(.caption.weight(.medium))
            .foregroundStyle(Color.orange)
            .lineLimit(1)
            .padding(.horizontal, 5)
            .background(Color.orange.opacity(0.16), in: Capsule())
            .help("You asked to be reminded if nobody replied")
    }
}

/// A one-time code found in the message, one click to copy it (the click doesn't open the conversation).
struct CodeChip: View {
    let code: String
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(code, forType: .string)
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(1.6))
                copied = false
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc").imageScale(.small)
                Text(code).font(.caption.monospaced().weight(.semibold))
            }
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 6)
            .background(Color.accentColor.opacity(0.12), in: Capsule())
        }
        .buttonStyle(.plain)
        .help("Copy code")
        .accessibilityLabel("Copy code \(code)")
    }
}

/// The chips a row may carry beyond the subject: "No reply" and a copyable code.
struct RowExtras: View {
    let email: Email

    var body: some View {
        if email.pinned == true {
            Image(systemName: "pin.fill").foregroundStyle(Color.accentColor).help("Pinned")
        }
        if let reminder = email.followUpAt {
            Label(ListDate.short(reminder), systemImage: "alarm")
                .font(.caption).foregroundStyle(Color.accentColor)
                .help("Remind me if no reply by \(reminder.formatted())")
        }
        if let team = email.teamLabel {
            Text(team)
                .font(.caption.weight(.medium))
                .foregroundStyle(Color.accentColor)
                .lineLimit(1)
                .padding(.horizontal, 5)
                .background(Color.accentColor.opacity(0.12), in: Capsule())
                .help(team)
        }
        if email.nudged == true { NudgeChip(sent: email.receivedAt) }
        if let code = email.code, !code.isEmpty { CodeChip(code: code) }
        ParcelChip(threadId: email.threadId)
    }
}

/// What the Inbox says when a tab is empty, in the web's words.
struct EmptyTabView: View {
    let tab: InboxTab

    var body: some View {
        ContentUnavailableView(tab.emptyText, systemImage: tab.symbol)
    }
}

/// "Move to Tab" in the context menu.
struct MoveToTabMenu: View {
    let ids: Set<String>
    @Environment(MailStore.self) private var store

    var body: some View {
        Menu("Move to Tab") {
            ForEach(InboxTab.allCases) { tab in
                Button(tab.title) { Task { await store.moveToTab(ids, tab) } }
            }
        }
    }
}
