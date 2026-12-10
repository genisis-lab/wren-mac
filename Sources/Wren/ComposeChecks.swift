import AppKit
import SwiftUI
import WrenKit

/// The spelling check before sending (Settings → Composing → Check spelling → Before sending).
enum SpellingCheck {
    /// How many words in the text may be misspelled, by the system's spell checker.
    @MainActor
    static func misspelledCount(in text: String) -> Int {
        let checker = NSSpellChecker.shared
        let length = (text as NSString).length
        var count = 0
        var at = 0
        while at < length && count < 500 {
            let found = checker.checkSpelling(of: text, startingAt: at)
            if found.location == NSNotFound || found.length == 0 { break }
            count += 1
            at = found.location + found.length
        }
        return count
    }
}

/// Settings → Composing → "Mark addresses not ending with": which addresses are outside the domain.
@MainActor
enum OutsideAddresses {
    /// The domain to compare with: the one set, or the first sign-in's own.
    static func domain(_ stored: String, logins: [Login]) -> String {
        let set = stored.trimmingCharacters(in: .whitespaces).lowercased()
        if !set.isEmpty { return set.hasPrefix("@") ? String(set.dropFirst()) : set }
        guard let name = logins.first?.username, let at = name.lastIndex(of: "@") else { return "" }
        return String(name[name.index(after: at)...]).lowercased()
    }

    /// The addresses in the draft's To, Cc and Bcc that don't end with the domain.
    static func outside(_ draft: Draft, domain: String) -> [String] {
        guard !domain.isEmpty else { return [] }
        var seen = Set<String>()
        let all: [EmailAddress] = [draft.to, draft.cc, draft.bcc].flatMap { (try? Addresses.parse($0, skippingInvalid: true)) ?? [] }
        return all.map(\.email).filter { email in
            let lower = email.lowercased()
            let inside = lower.hasSuffix("@" + domain) || lower.hasSuffix("." + domain)
            return !inside && seen.insert(lower).inserted
        }
    }
}

/// One orange line under the address rows naming the addresses outside the domain, when Settings says to.
struct OutsideAddressesNote: View {
    @Environment(MailStore.self) private var store
    @AppStorage("markOutsideAddresses") private var marking = false
    @AppStorage("markOutsideDomain") private var storedDomain = ""
    let draft: Draft

    var body: some View {
        let domain = OutsideAddresses.domain(storedDomain, logins: store.logins)
        let outside = marking ? OutsideAddresses.outside(draft, domain: domain) : []
        if !outside.isEmpty {
            Text("Outside \(domain): " + outside.joined(separator: ", "))
                .font(.caption)
                .foregroundStyle(.orange)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
        }
    }
}
