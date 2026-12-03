import SwiftUI
import WrenKit

/// What the Packages window shows for one sign-in.
@MainActor
@Observable
final class PackagesModel {
    var loginId: String?
    var packages: [Package] = []
    var loading = false
    var loaded = false
    var problem: String?

    func login(in store: MailStore) -> Login? {
        let all = store.logins(with: Feature.packages)
        return all.first { $0.id == loginId } ?? all.first
    }

    func reload(_ login: Login) async {
        guard let account = login.personal?.id else { return }
        loading = true
        defer { loading = false }
        do {
            packages = try await login.client.packages(account: account)
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
        loaded = true
    }
}

/// The Packages window: everything on its way, and what arrived lately, as the web's Packages page.
struct PackagesWindow: View {
    @Environment(MailStore.self) private var store
    @State private var model = PackagesModel()

    var body: some View {
        if let login = model.login(in: store) {
            PackagesContent(model: model, login: login, logins: store.logins(with: Feature.packages))
        } else {
            ContentUnavailableView("No Packages", systemImage: "shippingbox", description: Text("None of your accounts find packages."))
                .frame(minWidth: 480, minHeight: 320)
        }
    }
}

private struct PackagesContent: View {
    @Bindable var model: PackagesModel
    let login: Login
    let logins: [Login]

    var body: some View {
        VStack(spacing: 0) {
            if logins.count > 1 { picker }
            PackagesList(model: model, login: login)
        }
        .navigationTitle("Packages")
        .frame(minWidth: 520, minHeight: 420)
        .task(id: login.id) { await model.reload(login) }
    }

    private var picker: some View {
        Picker("Account", selection: Binding(get: { login.id }, set: { model.loginId = $0; model.loaded = false })) {
            ForEach(logins) { Text($0.username).tag($0.id) }
        }
        .labelsHidden()
        .padding(10)
    }
}

private struct PackagesList: View {
    let model: PackagesModel
    let login: Login

    var body: some View {
        let sections = ParcelText.sections(model.packages)
        if let problem = model.problem {
            ContentUnavailableView("Couldn’t Load Packages", systemImage: "exclamationmark.triangle", description: Text(problem))
        } else if !model.loaded {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if sections.isEmpty {
            ContentUnavailableView("No packages yet", systemImage: "shippingbox", description: Text("Shipping emails with a tracking number show up here, with where each package is."))
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(sections) { section in
                        PackageSection(title: section.title, packages: section.packages, login: login)
                    }
                    Text("Every shipping email: has:package").font(.caption).foregroundStyle(.secondary)
                }
                .padding(16)
            }
        }
    }
}

private struct PackageSection: View {
    let title: String
    let packages: [Package]
    let login: Login

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(title) · \(packages.count)").font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            ForEach(packages) { PackageRow(package: $0, login: login) }
        }
    }
}

private struct PackageRow: View {
    let package: Package
    let login: Login
    @Environment(MailStore.self) private var store

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ParcelPicture(url: package.imageUrl, size: 56)
            VStack(alignment: .leading, spacing: 4) {
                PackageRowHead(package: package)
                Text(ParcelText.title(package)).lineLimit(2)
                let details = ParcelText.details(package)
                if !details.isEmpty { Text(details).font(.callout).foregroundStyle(.secondary).lineLimit(1) }
                ParcelNumbers(package: package)
                buttons
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
    }

    private var buttons: some View {
        HStack {
            ParcelLinkButtons(package: package)
            Button("Open Message") { open() }
        }
        .padding(.top, 4)
    }

    /// Show the conversation in the main window.
    private func open() {
        let place = MailboxRef(login: login.id, account: login.personal?.id ?? "", mailbox: "")
        Task { await store.showFound(Spotlight.id(package.threadId, in: place)) }
    }
}

private struct PackageRowHead: View {
    let package: Package

    var body: some View {
        let head = ParcelText.headline(package, now: Date())
        let tone = ParcelText.tone(package.status)
        HStack(spacing: 4) {
            Text(head.title).font(.headline).foregroundStyle(tone == .accent ? Color.accentColor : tone.color)
            if let when = head.when { Text("· \(when)") }
        }
    }
}
