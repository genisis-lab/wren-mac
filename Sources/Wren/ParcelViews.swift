import AppKit
import SwiftUI
import WrenKit

extension ParcelTone {
    /// The colour the web gives each tone.
    var color: Color {
        switch self {
        case .ok: .green
        case .warn: .orange
        case .danger: .red
        case .accent: .accentColor
        }
    }
}

/// Open a link from a shipping email in the browser (web links only).
@MainActor func openParcelLink(_ url: URL) {
    if ["http", "https"].contains(url.scheme?.lowercased() ?? "") { NSWorkspace.shared.open(url) }
}

/// The item's picture, or a box when there is none or it can't be loaded. Pictures come through Wren's image proxy.
struct ParcelPicture: View {
    let url: URL?
    let size: CGFloat

    var body: some View {
        ZStack {
            Rectangle().fill(Color.secondary.opacity(0.15))
            if let url {
                AsyncImage(url: url) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() } else { placeholder }
                }
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .accessibilityHidden(true)
    }

    private var placeholder: some View {
        Image(systemName: "shippingbox").font(.title2).foregroundStyle(.secondary)
    }
}

/// An order or tracking number with a button that copies it.
struct ParcelCopyValue: View {
    let label: String
    let value: String
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption.weight(.semibold))
            HStack(spacing: 6) {
                Text(value).textSelection(.enabled).foregroundStyle(.secondary)
                Button { copy() } label: { Image(systemName: copied ? "checkmark" : "doc.on.doc") }
                    .buttonStyle(.borderless)
                    .help("Copy \(label.lowercased())")
                    .accessibilityLabel("Copy \(label.lowercased())")
            }
        }
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            copied = false
        }
    }
}

/// "Order Number" and "UPS Tracking", each with its copy button.
struct ParcelNumbers: View {
    let package: Package

    var body: some View {
        HStack(alignment: .top, spacing: 24) {
            if let order = package.order { ParcelCopyValue(label: "Order Number", value: order) }
            if let tracking = package.tracking {
                ParcelCopyValue(label: package.carrier.map { "\($0) Tracking" } ?? "Tracking Number", value: tracking)
            }
        }
    }
}

/// View Order and Track Package: the shop's page first; without one, tracking is the main action.
struct ParcelLinkButtons: View {
    let package: Package

    var body: some View {
        HStack {
            if let url = package.orderUrl {
                Button("View Order") { openParcelLink(url) }
                    .buttonStyle(.borderedProminent)
            }
            if let url = package.trackUrl {
                if package.orderUrl == nil {
                    Button("Track Package") { openParcelLink(url) }.buttonStyle(.borderedProminent)
                } else {
                    Button("Track Package") { openParcelLink(url) }.buttonStyle(.bordered)
                }
            }
        }
        .controlSize(.regular)
    }
}

/// The Ordered, Shipped, Out for delivery, Delivered bar.
struct ParcelSteps: View {
    let status: String?
    let tone: ParcelTone

    var body: some View {
        if let step = ParcelText.step(status) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    ForEach(0..<ParcelText.steps.count, id: \.self) { i in
                        Capsule().fill(i <= step ? tone.color : Color.secondary.opacity(0.25)).frame(height: 6)
                    }
                }
                Text(ParcelText.steps[step]).font(.caption).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(ParcelText.steps[step]): step \(step + 1) of \(ParcelText.steps.count)")
        }
    }
}

/// A package above its conversation: where it is, the numbers, and View Order and Track Package.
struct ParcelCard: View {
    let package: Package
    /// The item's picture, as the web shows it: only where remote pictures load without asking.
    var showsPicture = true

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ParcelCardTop(package: package, showsPicture: showsPicture)
            ParcelCardHeadline(package: package)
            ParcelSteps(status: package.status, tone: ParcelText.tone(package.status))
            ParcelNumbers(package: package)
            ParcelLinkButtons(package: package)
            if package.emails > 1 {
                Text("Based on \(package.emails) emails").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(maxWidth: 560, alignment: .leading)
        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .contain)
    }
}

private struct ParcelCardTop: View {
    let package: Package
    let showsPicture: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(ParcelText.title(package)).font(.headline).lineLimit(2)
                if let sub = ParcelText.subtitle(package) { Text(sub).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 0)
            ParcelPicture(url: showsPicture ? package.imageUrl : nil, size: 64)
        }
    }
}

private struct ParcelCardHeadline: View {
    let package: Package

    var body: some View {
        let head = ParcelText.headline(package, now: Date())
        VStack(alignment: .leading, spacing: 0) {
            Text(head.title).foregroundStyle(ParcelText.tone(package.status) == .accent ? Color.primary : ParcelText.tone(package.status).color)
            if let when = head.when { Text(when) }
        }
        .font(.system(size: 26))
    }
}

/// On an inbox row: where the package is ("Arriving Thu").
struct ParcelChip: View {
    let threadId: String
    @Environment(MailStore.self) private var store

    var body: some View {
        Group {
            if let package = PackageShelf.shared.package(for: threadId), let text = ParcelText.chip(package, now: Date()) {
                ParcelChipLabel(text: text, tone: ParcelText.tone(package.status))
            }
        }
        .task { await PackageShelf.shared.refreshIfStale(store) }
    }
}

private struct ParcelChipLabel: View {
    let text: String
    let tone: ParcelTone

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "shippingbox").imageScale(.small)
            Text(text).font(.caption.weight(.medium)).lineLimit(1)
        }
        .foregroundStyle(tone.color)
        .padding(.horizontal, 6)
        .background(tone.color.opacity(0.14), in: Capsule())
        .help("Package")
    }
}

/// The card above a conversation's messages (not in Spam).
struct ParcelCardRow: View {
    let threadId: String
    @Environment(MailStore.self) private var store
    @Environment(\.conversationPlace) private var place
    @AppStorage("loadRemoteContent") private var loadRemoteAlways = false

    var body: some View {
        Group {
            if let package = shown { card(package) }
        }
        .task { await PackageShelf.shared.refreshIfStale(store) }
    }

    private func card(_ package: Package) -> some View {
        ParcelCard(package: package, showsPicture: store.loadsRemoteContent(in: place, own: loadRemoteAlways))
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
    }

    private var shown: Package? {
        if store.mailbox(place ?? store.selectedMailbox)?.role == "junk" { return nil }
        return PackageShelf.shared.package(for: threadId)
    }
}
