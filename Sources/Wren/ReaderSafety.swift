import SwiftUI
import WrenKit

/// A coloured notice above a message: the spoof warning, the spam explanation, the unverified-sender warning.
private struct SafetyNotice: View {
    let title: String?
    let text: String
    let color: Color

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.shield").foregroundStyle(color)
            VStack(alignment: .leading, spacing: 2) {
                if let title { Text(title).fontWeight(.medium) }
                Text(text).foregroundStyle(title == nil ? Color.primary : Color.secondary)
            }
            .textSelection(.enabled)
        }
        .font(.callout)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// The banners the web shows above a message body, from `MessageSafety` (nil on a server without those details),
/// and the one-time code found in the message, in the web's order.
struct SafetyBanners: View {
    let safety: MessageSafety?
    let address: String
    let code: String?

    var body: some View {
        if safety?.spoofed == true {
            SafetyNotice(title: MessageSafety.spoofTitle, text: MessageSafety.spoofText(address: address), color: .red)
        }
        if let code, !code.isEmpty {
            HStack(spacing: 6) {
                Text("Code in this message:").font(.callout).foregroundStyle(.secondary)
                CodeChip(code: code)
            }
        }
        if let reason = safety?.spamReason {
            SafetyNotice(title: MessageSafety.spamTitle, text: reason, color: .orange)
        }
        if safety?.unverified == true {
            SafetyNotice(title: nil, text: MessageSafety.unverifiedText, color: .orange)
        }
    }
}

/// "via …" and "sent by …" beside the sender, and the Details button that opens the checks.
struct SafetyHeaderLine: View {
    let safety: MessageSafety
    @Binding var showDetails: Bool

    var body: some View {
        HStack(spacing: 8) {
            if let via = safety.via {
                Text("via \(via)").font(.subheadline).foregroundStyle(.secondary)
            }
            if let by = safety.sentBy {
                Text("sent by \(by)")
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 6)
                    .background(Color.accentColor.opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
            }
            if safety.hasDetails {
                Button(showDetails ? "Hide Details" : "Details") { showDetails.toggle() }
                    .buttonStyle(.link)
                    .font(.subheadline)
            }
        }
    }
}

/// SPF, DKIM and DMARC as small coloured badges, and the spam score.
struct SafetyDetails: View {
    let safety: MessageSafety

    var body: some View {
        HStack(spacing: 6) {
            Text("security:").font(.caption).foregroundStyle(.secondary)
            ForEach(safety.badges, id: \.name) { badge in
                SafetyBadge(text: badge.text, color: color(badge.tone))
            }
            if let score = safety.spamScore {
                SafetyBadge(text: score, color: .gray)
            }
            if safety.verified {
                Label("Signed and verified", systemImage: "checkmark.shield").font(.caption).foregroundStyle(.green)
            }
        }
    }

    private func color(_ tone: MessageSafety.Badge.Tone) -> Color {
        switch tone {
        case .pass: .green
        case .fail: .red
        case .neutral: .gray
        }
    }
}

private struct SafetyBadge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(color.opacity(0.15), in: Capsule())
    }
}

/// What Report Phishing, Block and Stop Sharing Now ask before they act.
enum SenderChoice: Identifiable, Equatable {
    case report
    case block(String)
    case stopSharing

    var id: String {
        switch self {
        case .report: "report"
        case .block(let address): "block \(address)"
        case .stopSharing: "stop"
        }
    }

    var title: String {
        switch self {
        case .report: SenderAction.reportQuestion
        case .block(let address): SenderAction.blockQuestion(address)
        case .stopSharing: SenderAction.stopQuestion
        }
    }

    var detail: String {
        switch self {
        case .report: SenderAction.reportDetail
        case .block: SenderAction.blockDetail
        case .stopSharing: SenderAction.stopDetail
        }
    }

    var button: String {
        switch self {
        case .report: "Report Phishing"
        case .block: "Block"
        case .stopSharing: "Stop Sharing Now"
        }
    }
}

/// Asks first, then does it and says how it went.
struct SenderChoiceAlert: ViewModifier {
    @Binding var choice: SenderChoice?
    @Binding var note: String?
    let email: Email
    let place: MailboxRef?
    @Environment(MailStore.self) private var store

    func body(content: Content) -> some View {
        content
            .alert(choice?.title ?? "", isPresented: shown, presenting: choice) { picked in
                Button(picked.button, role: .destructive) { run(picked) }
                Button("Cancel", role: .cancel) {}
            } message: { picked in
                Text(picked.detail)
            }
    }

    private var shown: Binding<Bool> {
        Binding(get: { choice != nil }, set: { if !$0 { choice = nil } })
    }

    private func run(_ picked: SenderChoice) {
        Task {
            note = await perform(picked)
        }
    }

    private func perform(_ picked: SenderChoice) async -> String? {
        switch picked {
        case .report: return await store.reportPhishing(email, in: place)
        case .block(let address): return await store.blockSender(address, in: place)
        case .stopSharing: return await store.stopSharing(email, in: place)
        }
    }
}

/// The card on a message you sent as a private link: what the recipient gets, until when, and Stop Sharing Now.
struct PrivateLinkCard: View {
    let email: Email
    let link: PrivateLinkInfo
    @Binding var choice: SenderChoice?
    @Environment(MailStore.self) private var store
    @Environment(\.conversationPlace) private var place

    var body: some View {
        let live = PrivateLinkText.isLive(link)
        HStack {
            Label(title, systemImage: "lock").font(.callout)
            Spacer()
            if live, store.canStopSharing(in: place) {
                Button("Stop Sharing Now") { choice = .stopSharing }
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
    }

    private var title: String {
        PrivateLinkText.title(link) { $0.formatted(date: .complete, time: .shortened) }
    }
}
