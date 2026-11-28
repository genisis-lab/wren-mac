import Foundation

/// Dark mode for message bodies, as on the web (src/web/lib/dark-mail.ts). Ordinary mail (replies, notes, most
/// personal mail) takes the app's dark colours; designed mail (newsletters, receipts: their own backgrounds or
/// layout) keeps a white "paper", since darkening it breaks logos and brand colours.
public enum DarkMail {
    /// Body text, quotes and links on the dark background: the web's colours.
    public static let text = "#e3e3e3", muted = "#b0b2b5", link = "#a6c4f2"

    /// A background that sets no look of its own.
    static let plainBackground = #"(?i)^(#fff(fff)?|white|transparent|none|inherit|initial|unset|rgba?\(\s*255\s*,\s*255\s*,\s*255\s*(,\s*[\d.]+\s*)?\))\s*(!important)?\s*$"#

    /// True for mail that sets its own look: coloured or image backgrounds, or a fixed-width layout.
    public static func looksDesigned(_ html: String) -> Bool {
        guard let background = try? NSRegularExpression(pattern: #"(?:\bbgcolor\s*=\s*["']?|background(?:-color)?\s*:\s*)([^;"'>]+)"#, options: .caseInsensitive) else { return false }
        var designed = false
        background.enumerateMatches(in: html, range: NSRange(html.startIndex..., in: html)) { match, _, stop in
            guard let match, let r = Range(match.range(at: 1), in: html) else { return }
            if html[r].trimmingCharacters(in: .whitespacesAndNewlines).range(of: plainBackground, options: .regularExpression) == nil {
                designed = true
                stop.pointee = true
            }
        }
        if designed { return true }
        if html.range(of: #"(?i)background-image\s*:|background\s*:[^;"']*url\("#, options: .regularExpression) != nil { return true }
        // Newsletter layouts: fixed-width tables or containers.
        return html.range(of: #"(?i)<table[^>]*\bwidth\s*=\s*["']?\d{3}"#, options: .regularExpression) != nil
            || html.range(of: #"(?i)\b(?:max-)?width\s*:\s*[4-9]\d\dpx"#, options: .regularExpression) != nil
    }
}

/// Links whose text names one site while they go to another (the classic phishing trick), as on the web
/// (linkMismatch in src/web/lib/sanitize.ts): such a link asks before it opens.
public enum LinkCheck {
    /// Common file extensions, which make link text like "deck.pptx" look like a domain.
    static let fileName = #"(?i)\.(pdf|docx?|xlsx?|pptx?|od[tsp]|rtf|csv|txt|md|js|ts|json|xml|html?|css|zip|rar|gz|png|jpe?g|gif|webp|heic|svg|ics|vcf|eml)$"#

    /// The site a link's text names, when the text is a web address or domain and the link (`href`, already
    /// cleaned of trackers) goes to a different site; otherwise nil. Subdomains either way count as the same site.
    /// Character references in the text are decoded first, so "&#112;aypal.com" can't slip past.
    public static func mismatch(text: String, href: String) -> String? {
        let invisible: Set<Unicode.Scalar> = ["\u{00AD}", "\u{200B}", "\u{200C}", "\u{200D}", "\u{2060}", "\u{FEFF}"]
        var shown = String(decodeEntities(text).unicodeScalars.filter { !invisible.contains($0) })
        shown = shown.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = shown.last, ".,;:!?)".contains(last) { shown.removeLast() }
        guard shown.range(of: #"(?i)^(https?://)?([\p{L}\p{N}-]+\.)+\p{L}{2,}(:\d+)?([/?#]\S*)?$"#, options: .regularExpression) != nil else { return nil }
        var host = shown.replacingOccurrences(of: #"(?i)^https?://"#, with: "", options: .regularExpression)
        if let end = host.firstIndex(where: { ":/?#".contains($0) }) { host = String(host[..<end]) }
        let claimed = site(host)
        // "invoice.pdf", "Node.js", "README.md": a file or product name, unless written as a web address.
        if shown.range(of: #"(?i)^(https?://|www\.)"#, options: .regularExpression) == nil, claimed.range(of: fileName, options: .regularExpression) != nil { return nil }
        guard let realHost = Trackers.webURL(href)?.host, !realHost.isEmpty else { return nil }
        let real = site(realHost)
        if real == claimed || real.hasSuffix("." + claimed) || claimed.hasSuffix("." + real) { return nil }
        return claimed
    }

    /// A host as it's compared: lower case, in Unicode rather than punycode (browsers give links as punycode,
    /// people write the letters), and without "www.".
    static func site(_ host: String) -> String {
        let labels = host.lowercased().split(separator: ".", omittingEmptySubsequences: false).map { label in
            label.hasPrefix("xn--") ? punycode(label.dropFirst(4)) ?? String(label) : String(label)
        }
        let name = labels.joined(separator: ".")
        return name.hasPrefix("www.") ? String(name.dropFirst(4)) : name
    }

    /// Decodes one punycode label (RFC 3492), or nil when it isn't valid.
    static func punycode(_ label: Substring) -> String? {
        let base = 36, tMin = 1, tMax = 26
        func adapt(_ delta: Int, _ points: Int, _ first: Bool) -> Int {
            var delta = first ? delta / 700 : delta / 2
            delta += delta / points
            var k = 0
            while delta > ((base - tMin) * tMax) / 2 {
                delta /= base - tMin
                k += base
            }
            return k + (base - tMin + 1) * delta / (delta + 38)
        }
        var output: [Unicode.Scalar] = []
        var rest = Array(label.utf8)
        if let dash = rest.lastIndex(of: UInt8(ascii: "-")) {
            output = rest[..<dash].map { Unicode.Scalar($0) }
            rest = Array(rest[(dash + 1)...])
        }
        var n = 128, i = 0, bias = 72, p = 0
        while p < rest.count {
            let old = i
            var w = 1, k = base
            while true {
                guard p < rest.count else { return nil }
                let c = rest[p]
                p += 1
                let digit: Int
                switch c {
                case 0x61...0x7A: digit = Int(c - 0x61) // a–z
                case 0x41...0x5A: digit = Int(c - 0x41) // A–Z
                case 0x30...0x39: digit = Int(c - 0x30) + 26 // 0–9
                default: return nil
                }
                guard digit <= (Int.max - i) / w else { return nil }
                i += digit * w
                let t = k <= bias ? tMin : k >= bias + tMax ? tMax : k - bias
                if digit < t { break }
                guard w <= Int.max / (base - t) else { return nil }
                w *= base - t
                k += base
            }
            bias = adapt(i - old, output.count + 1, old == 0)
            n += i / (output.count + 1)
            i %= output.count + 1
            guard n <= 0x10FFFF, let scalar = Unicode.Scalar(UInt32(n)) else { return nil }
            output.insert(scalar, at: i)
            i += 1
        }
        return String(String.UnicodeScalarView(output))
    }
}

/// Text with its character references decoded: numeric ones (with or without the closing ";", as browsers take
/// them) and the few named ones mail is full of. Other named references stay as written.
func decodeEntities(_ text: String) -> String {
    guard text.contains("&") else { return text }
    let named: [String: String] = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}", "shy": "\u{00AD}", "zwnj": "\u{200C}", "zwj": "\u{200D}"]
    var out = String.UnicodeScalarView()
    let s = Array(text.unicodeScalars)
    var i = 0
    while i < s.count {
        guard s[i] == "&", i + 1 < s.count else {
            out.append(s[i])
            i += 1
            continue
        }
        if s[i + 1] == "#" {
            var j = i + 2
            let hex = j < s.count && (s[j] == "x" || s[j] == "X")
            if hex { j += 1 }
            var value: UInt32 = 0
            let digits = j
            while j < s.count, let d = digit(s[j], hex: hex) {
                value = min(value &* (hex ? 16 : 10) &+ d, 0x110000)
                j += 1
            }
            if j > digits {
                if j < s.count, s[j] == ";" { j += 1 }
                out.append(value == 0 || value > 0x10FFFF ? "\u{FFFD}" : Unicode.Scalar(value) ?? "\u{FFFD}")
                i = j
                continue
            }
        } else {
            var j = i + 1
            while j < s.count, j - i <= 8, s[j].isASCII, CharacterSet.letters.contains(s[j]) { j += 1 }
            if j < s.count, s[j] == ";", let ch = named[String(String.UnicodeScalarView(s[(i + 1)..<j]))] {
                out.append(contentsOf: ch.unicodeScalars)
                i = j + 1
                continue
            }
        }
        out.append(s[i])
        i += 1
    }
    return String(out)
}

/// The value of a decimal (or, in hexadecimal, a hex) digit, or nil.
private func digit(_ c: Unicode.Scalar, hex: Bool) -> UInt32? {
    switch c.value {
    case 0x30...0x39: return c.value - 0x30
    case 0x41...0x46 where hex: return c.value - 0x41 + 10
    case 0x61...0x66 where hex: return c.value - 0x61 + 10
    default: return nil
    }
}
