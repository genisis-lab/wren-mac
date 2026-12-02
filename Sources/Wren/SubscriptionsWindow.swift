import SwiftUI
import WrenKit

/// What the Subscriptions window shows for one sign-in.
@MainActor
@Observable
final class SubscriptionsModel {
    var loginId: String?
    var list: [WrenKit.Subscription] = []
    var loaded = false
    var problem: String?
    var search = ""
    /// What each sender's unsubscribe did, by address, and the one in progress.
    var notes: [String: String] = [:]
    var working: Set<String> = []

    func login(in store: MailStore) -> Login? {
        let all = store.logins(with: Feature.subscriptions)
        return all.first { $0.id == loginId } ?? all.first
    }

    func reload(_ login: Login) async {
        guard let account = login.personal?.id else { return }
        do {
            list = try await login.client.subscriptions(account: account)
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
        loaded = true
    }

    /// The senders the search leaves.
    var shown: [WrenKit.Subscription] {
        let text = search.trimmingCharacters(in: .whitespaces)
        if text.isEmpty { return list }
        return list.filter { $0.id.localizedCaseInsensitiveContains(text) || $0.name.localizedCaseInsensitiveContains(text) }
    }

    /// Ask the sender's list to stop, in the web's words for each way it can go.
    func unsubscribe(_ s: WrenKit.Subscription, in login: Login) async {
        guard let account = login.personal?.id, !s.emailId.isEmpty else { return }
        working.insert(s.id)
        defer { working.remove(s.id) }
        do {
            let done = try await login.client.unsubscribe(from: s.emailId, account: account)
            switch done.method {
            case "link":
                if let url = done.url { openParcelLink(url) }
                notes[s.id] = "\(s.who)’s unsubscribe page opened in your browser"
            case "email": notes[s.id] = "Unsubscribe request sent to \(s.who)"
            default: notes[s.id] = "Unsubscribed from \(s.who)"
            }
            await reload(login)
        } catch {
            notes[s.id] = error.localizedDescription
        }
    }
}

/// The Subscriptions window: who sends you list mail, how much, and Unsubscribe, as the web's page.
struct SubscriptionsWindow: View {
    @Environment(MailStore.self) private var store
    @State private var model = SubscriptionsModel()

    var body: some View {
        if let login = model.login(in: store) {
            SubscriptionsContent(model: model, login: login, logins: store.logins(with: Feature.subscriptions))
        } else {
            ContentUnavailableView("No Subscriptions", systemImage: "envelope.badge", description: Text("None of your accounts list subscriptions."))
                .frame(minWidth: 480, minHeight: 320)
        }
    }
}

private struct SubscriptionsContent: View {
    @Bindable var model: SubscriptionsModel
    let login: Login
    let logins: [Login]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if logins.count > 1 { picker }
            Text("Newsletters and other list mail from the last six months, the busiest senders first.")
                .font(.callout).foregroundStyle(.secondary).padding(.horizontal, 16).padding(.vertical, 8)
            SubscriptionsList(model: model, login: login)
        }
        .navigationTitle("Manage Subscriptions")
        .frame(minWidth: 520, minHeight: 420)
        .searchable(text: $model.search, prompt: "Search Senders")
        .task(id: login.id) { await model.reload(login) }
    }

    private var picker: some View {
        Picker("Account", selection: Binding(get: { login.id }, set: { model.loginId = $0; model.loaded = false; model.list = [] })) {
            ForEach(logins) { Text($0.username).tag($0.id) }
        }
        .labelsHidden()
        .padding(10)
    }
}

private struct SubscriptionsList: View {
    let model: SubscriptionsModel
    let login: Login

    var body: some View {
        if let problem = model.problem {
            ContentUnavailableView("Couldn’t Load Subscriptions", systemImage: "exclamationmark.triangle", description: Text(problem))
        } else if !model.loaded {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.shown.isEmpty {
            empty
        } else {
            List(model.shown) { SubscriptionRow(model: model, login: login, subscription: $0) }
        }
    }

    private var empty: some View {
        let searching = !model.search.trimmingCharacters(in: .whitespaces).isEmpty
        return ContentUnavailableView(
            searching ? "No matching senders" : "No subscriptions", systemImage: "envelope.badge",
            description: Text(searching ? "Try another name or address." : "Mail you get from lists with an unsubscribe link shows up here.")
        )
    }
}

private struct SubscriptionRow: View {
    let model: SubscriptionsModel
    let login: Login
    let subscription: WrenKit.Subscription

    var body: some View {
        HStack(spacing: 12) {
            SubscriptionInitial(text: subscription.who)
            VStack(alignment: .leading, spacing: 2) {
                Text(subscription.who).fontWeight(.medium).lineLimit(1)
                Text(detail).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                if let note = model.notes[subscription.id] { Text(note).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 8)
            SubscriptionAction(model: model, login: login, subscription: subscription)
        }
        .padding(.vertical, 4)
    }

    private var detail: String {
        ParcelText.subscriptionDetail(subscription, now: Date()) + " · " + subscription.id
    }
}

private struct SubscriptionAction: View {
    let model: SubscriptionsModel
    let login: Login
    let subscription: WrenKit.Subscription

    var body: some View {
        if let at = subscription.unsubscribedAt {
            Label("Unsubscribed", systemImage: "checkmark.circle")
                .foregroundStyle(.secondary)
                .help("Unsubscribed \(ParcelText.shortDate(at, now: Date()))")
        } else {
            Button("Unsubscribe") { Task { await model.unsubscribe(subscription, in: login) } }
                .disabled(model.working.contains(subscription.id) || subscription.emailId.isEmpty)
        }
    }
}

/// The sender's first letter in a circle.
private struct SubscriptionInitial: View {
    let text: String

    var body: some View {
        Text(String(text.prefix(1)).uppercased())
            .font(.headline)
            .foregroundStyle(.white)
            .frame(width: 36, height: 36)
            .background(Color.accentColor.opacity(0.7), in: Circle())
            .accessibilityHidden(true)
    }
}
