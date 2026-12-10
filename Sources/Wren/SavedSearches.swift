import Foundation
import Observation
import SwiftUI
import WrenKit

/// The searches kept in the sidebar, in the first sign-in whose account has them (Feature.savedSearches).
/// Loaded the first time a view asks, and again after each change.
@MainActor @Observable
final class SavedSearches {
    static let shared = SavedSearches()

    private(set) var searches: [SavedSearch] = []
    /// The search being renamed (its sheet is open).
    var renaming: SavedSearch?
    private var loaded = false

    /// The sign-in the searches belong to.
    private func login(_ store: MailStore) -> Login? { store.logins(with: Feature.savedSearches).first }

    /// Whether any sign-in keeps saved searches.
    func available(_ store: MailStore) -> Bool { login(store) != nil }

    /// Load the list once; later calls do nothing.
    func loadIfNeeded(_ store: MailStore) async {
        if !loaded { await reload(store) }
    }

    func reload(_ store: MailStore) async {
        guard let login = login(store), let account = login.personal else { return }
        loaded = true
        if let list = try? await login.client.savedSearches(account: account.id) { searches = list }
    }

    /// The saved search for exactly this query, if there is one.
    func saved(query: String) -> SavedSearch? { searches.first { $0.query == query } }

    /// Run a saved search as the web does: look everywhere for its query.
    func run(_ search: SavedSearch, in store: MailStore) {
        store.searchScope = .everywhere
        store.search = search.query
    }

    /// Keep a search; returns the server's words when it refused (limits, the same query twice), else nil.
    func create(name: String, query: String, in store: MailStore) async -> String? {
        await change(store) { client, account in _ = try await client.createSavedSearch(name: name, query: query, account: account) }
    }

    func rename(_ search: SavedSearch, to name: String, in store: MailStore) async -> String? {
        await change(store) { client, account in try await client.renameSavedSearch(search.id, to: name, account: account) }
    }

    func delete(_ search: SavedSearch, in store: MailStore) async {
        if let message = await change(store, { client, account in try await client.deleteSavedSearch(search.id, account: account) }) {
            store.alert = message
        }
    }

    private func change(_ store: MailStore, _ work: (JMAPClient, String) async throws -> Void) async -> String? {
        guard let login = login(store), let account = login.personal else { return nil }
        do {
            try await work(login.client, account.id)
        } catch {
            return error.localizedDescription
        }
        await reload(store)
        return nil
    }
}

/// The sidebar's "Saved Searches" section, under the labels; nothing without Feature.savedSearches or any saved.
struct SavedSearchesSection: View {
    @Environment(MailStore.self) private var store
    private let model = SavedSearches.shared

    var body: some View {
        content
            .task(id: store.logins.count) { await model.loadIfNeeded(store) }
    }

    @ViewBuilder
    private var content: some View {
        if model.available(store) && !model.searches.isEmpty {
            Section(isExpanded: SidebarState.shared.binding("savedSearches")) {
                ForEach(model.searches) { search in SavedSearchRow(search: search) }
            } header: {
                Text("Saved Searches")
            }
        }
    }
}

private struct SavedSearchRow: View {
    let search: SavedSearch
    @Environment(MailStore.self) private var store
    private let model = SavedSearches.shared

    var body: some View {
        Button { model.run(search, in: store) } label: {
            Label(search.name, systemImage: "magnifyingglass")
        }
        .buttonStyle(.plain)
        .help("\(search.name): \(search.query)")
        .contextMenu {
            Button("Rename…") { model.renaming = search }
            Button("Delete", role: .destructive) { Task { await model.delete(search, in: store) } }
        }
        .sheet(isPresented: Binding(get: { model.renaming?.id == search.id }, set: { if !$0 { model.renaming = nil } })) {
            SearchNameSheet(title: "Rename Search", initial: search.name, button: "Rename") { await model.rename(search, to: $0, in: store) }
        }
    }
}

/// "Save Search…" above the list while a search is shown; once saved it says so.
struct SaveSearchBar: View {
    @Environment(MailStore.self) private var store
    @State private var naming = false
    private let model = SavedSearches.shared

    var body: some View {
        content
            .sheet(isPresented: $naming) {
                SearchNameSheet(title: "Save Search", initial: suggestedName, button: "Save") { await model.create(name: $0, query: query, in: store) }
            }
    }

    private var query: String { store.search.trimmingCharacters(in: .whitespaces) }

    private var suggestedName: String { query.count > 40 ? String(query.prefix(40)) + "…" : query }

    @ViewBuilder
    private var content: some View {
        if model.available(store) && !query.isEmpty {
            HStack {
                if let saved = model.saved(query: query) {
                    Text("Saved as “\(saved.name)”").font(.caption).foregroundStyle(.secondary)
                } else {
                    Button("Save Search…") { naming = true }.buttonStyle(.borderless).font(.caption)
                }
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .task { await model.loadIfNeeded(store) }
        }
    }
}

/// Asks for a search's name; the server's refusal stays in the sheet.
struct SearchNameSheet: View {
    let title: String
    let initial: String
    let button: String
    let save: (String) async -> String?
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var problem: String?
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            TextField("Name this search", text: $name).onSubmit { run() }
            if let problem { Text(problem).font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(button) { run() }.keyboardShortcut(.defaultAction).disabled(busy || trimmed.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 360)
        .onAppear { name = initial }
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func run() {
        guard !trimmed.isEmpty, !busy else { return }
        busy = true
        Task {
            problem = await save(trimmed)
            busy = false
            if problem == nil { dismiss() }
        }
    }
}
