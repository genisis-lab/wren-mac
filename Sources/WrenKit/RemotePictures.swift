import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Remote pictures shown through Wren's picture proxy, so the sender's server sees Wren fetch them and never the
/// reader's address. The server lists each picture it will fetch (`Email.images`: original address to proxied
/// address); anything else is taken out, so nothing loads from the sender directly.
public enum RemotePictures {
    /// Proxy responses are same-origin only. The reader has an opaque origin, so give WebKit
    /// local picture references and fetch only this message's signed URLs outside the page.
    public struct Proxy: Equatable, Sendable {
        private let references: [String: String]
        private let requests: [String: URL]

        public init(_ images: [String: String]?, server: URL) {
            let origin = RequestOrigin(server: server)
            var references: [String: String] = [:], requests: [String: URL] = [:]
            for (original, signed) in images ?? [:] {
                guard let url = URL(string: signed), origin.allows(url), url.path.hasPrefix("/api/img/") else { continue }
                let reference = "wren-image:" + Data(signed.utf8).base64EncodedString()
                references[original] = reference
                requests[reference] = url
            }
            self.references = references
            self.requests = requests
        }

        public func rewrite(_ html: String) -> String {
            RemotePictures.rewrite(html, images: references)
        }

        private static let session: URLSession = {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpCookieStorage = nil
            configuration.urlCredentialStorage = nil
            return URLSession(configuration: configuration)
        }()

        public func picture(_ reference: URL) async throws -> (Data, String) {
            try await picture(reference, using: Self.session)
        }

        func picture(_ reference: URL, using session: URLSession) async throws -> (Data, String) {
            guard let url = requests[reference.absoluteString] else { throw URLError(.fileDoesNotExist) }
            let (data, response) = try await session.data(for: URLRequest(url: url), delegate: ServerRedirects(server: url))
            guard (response as? HTTPURLResponse)?.statusCode == 200, let type = response.mimeType, type.hasPrefix("image/") else {
                throw URLError(.badServerResponse)
            }
            return (data, type)
        }
    }

    /// A hint for the reader's banner, never the policy that decides what can load.
    /// Check after removing trackers. Normal links and embedded pictures don't need a prompt.
    public static func hasRemoteContent(_ html: String) -> Bool {
        let pattern = #"(?i)(?:(?:\s(?:src|background|poster)|<(?:link|image)\b[^>]*\bhref)\s*=\s*|url\(\s*|@import\s+)["']?\s*(?:https?:)?//|\ssrcset\s*=\s*["']?(?:[^"'>]*[,\s])?(?:https?:)?//"#
        if html.range(of: pattern, options: .regularExpression) != nil { return true }
        guard html.contains("&#") || html.contains("&quot;") || html.contains("&apos;") else { return false }
        return decodeEntities(html).range(of: pattern, options: .regularExpression) != nil
    }

    /// The server's origin (`https://host[:port]`) the proxied addresses live on, and the part of `images` on it.
    /// Nil when there is nothing usable.
    public static func prepare(_ images: [String: String]?) -> (images: [String: String], origin: String)? {
        guard let images, !images.isEmpty else { return nil }
        var byOrigin: [String: [String: String]] = [:]
        for (original, proxied) in images {
            guard let origin = origin(of: proxied) else { continue }
            byOrigin[origin, default: [:]][original] = proxied
        }
        guard let best = byOrigin.max(by: { ($0.value.count, $1.key) < ($1.value.count, $0.key) }) else { return nil }
        return (best.value, best.key)
    }

    /// `scheme://host[:port]` of an http(s) address, or nil.
    static func origin(of address: String) -> String? {
        guard let parts = URLComponents(string: address), let scheme = parts.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = parts.host, !host.isEmpty else { return nil }
        let name = host.contains(":") ? "[\(host)]" : host
        return "\(scheme)://\(name)" + (parts.port.map { ":\($0)" } ?? "")
    }

    /// An image address as the server sees it: trimmed, protocol-relative made https, http(s) only
    /// (image-proxy.ts normalizeImageUrl).
    public static func normalize(_ raw: String) -> String? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let abs = t.hasPrefix("//") ? "https:" + t : t
        let lower = abs.lowercased()
        guard lower.hasPrefix("http://") || lower.hasPrefix("https://"), abs.utf16.count <= 2048 else { return nil }
        let rest = lower.hasPrefix("https://") ? abs.dropFirst(8) : abs.dropFirst(7)
        guard !rest.isEmpty, !abs.unicodeScalars.contains(where: { $0.properties.isWhitespace }) else { return nil }
        return abs
    }

    /// The HTML entities the server decodes before looking for pictures, in its order.
    public static func decodeEntities(_ s: String) -> String {
        var out = s
        out = replace(out, "&#x([0-9a-fA-F]+);") { codePoint(Int($0[1], radix: 16)) }
        out = replace(out, "&#([0-9]+);") { codePoint(Int($0[1])) }
        for (entity, char) in [("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")] {
            out = out.replacingOccurrences(of: entity, with: char)
        }
        return out
    }

    private static func codePoint(_ n: Int?) -> String {
        guard let n, n > 0, n <= 0x10FFFF, let scalar = Unicode.Scalar(UInt32(n)) else { return "\u{FFFD}" }
        return String(Character(scalar))
    }

    /// Apply the proxy's allowlist, or, only on a server without a proxy (nil),
    /// supply https for protocol-relative pictures in the reader's about:blank page.
    public static func rewrite(_ html: String, images: [String: String]?) -> String {
        if images == nil, html.range(of: #"(?<!:)//"#, options: .regularExpression) == nil { return html }
        var out = html
        // Style blocks first: their text is CSS as written (no attribute quoting to undo).
        out = replace(out, #"(<style\b[^>]*>)(.*?)(</style\s*>)"#, dotAll: true) { m in
            m[1] + css(m[2], images) + m[3]
        }
        out = replace(out, #"(\bstyle\s*=\s*)(?:"([^"]*)"|'([^']*)'|([^\s>"']+))"#) { m in
            let value = decodeEntities(m[2] + m[3] + m[4])
            guard value.range(of: "url(", options: .caseInsensitive) != nil else { return m[0] }
            return m[1] + "\"" + escape(css(value, images)) + "\""
        }
        out = replace(out, #"(\b(?:srcset|src|background|poster)\s*=\s*)(?:"([^"]*)"|'([^']*)'|([^\s>"']+))"#) { m in
            let name = m[1].lowercased()
            let value = decodeEntities(m[2] + m[3] + m[4])
            if !name.hasPrefix("srcset"), !isRemote(value) { return m[0] }
            let fixed = name.hasPrefix("srcset") ? srcset(value, images) : address(value, images)
            return m[1] + "\"" + escape(fixed) + "\""
        }
        return out
    }

    private static func isRemote(_ value: String) -> Bool {
        let t = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return t.hasPrefix("//") || t.hasPrefix("http://") || t.hasPrefix("https://")
    }

    /// One address: proxied, emptied when it's remote and not in the map, or as it was.
    private static func address(_ value: String, _ images: [String: String]?) -> String {
        guard isRemote(value) else { return value }
        guard let images else { return normalize(value) ?? value }
        guard let key = normalize(value), let proxied = images[key] else { return "" }
        return proxied
    }

    /// A srcset: candidates (address and descriptor) kept when local or proxied, dropped otherwise.
    private static func srcset(_ value: String, _ images: [String: String]?) -> String {
        var kept: [String] = []
        let chars = Array(value)
        var i = 0
        while i < chars.count {
            while i < chars.count, chars[i].isWhitespace || chars[i] == "," { i += 1 }
            var url = ""
            while i < chars.count, !chars[i].isWhitespace { url.append(chars[i]); i += 1 }
            var descriptor = ""
            if url.hasSuffix(",") {
                while url.hasSuffix(",") { url.removeLast() }
            } else {
                while i < chars.count, chars[i] != "," { descriptor.append(chars[i]); i += 1 }
            }
            if url.isEmpty { continue }
            let fixed = address(url, images)
            if fixed.isEmpty { continue }
            let d = descriptor.trimmingCharacters(in: .whitespacesAndNewlines)
            kept.append(d.isEmpty ? fixed : fixed + " " + d)
        }
        return kept.joined(separator: ", ")
    }

    /// CSS `url(...)`, with or without quotes: a proxied address, `url("")` when remote and unknown.
    private static func css(_ text: String, _ images: [String: String]?) -> String {
        replace(text, #"url\(\s*(['"]?)(.*?)\1\s*\)"#) { m in
            let value = decodeEntities(m[2])
            guard isRemote(value) else { return m[0] }
            return "url(\"\(cssSafe(address(value, images)))\")"
        }
    }

    /// Characters that would end a quoted CSS address early, written as percent escapes.
    private static func cssSafe(_ url: String) -> String {
        var out = ""
        for c in url {
            switch c {
            case "\"": out += "%22"
            case "'": out += "%27"
            case "(": out += "%28"
            case ")": out += "%29"
            case "\\": out += "%5C"
            case "<": out += "%3C"
            case ">": out += "%3E"
            default: if c.isWhitespace || c.isNewline { out += "%20" } else { out.append(c) }
            }
        }
        return out
    }

    /// For a double-quoted attribute value.
    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    /// Regex replace where the closure gets each match's groups (group 0 is the whole match; an unmatched group is "").
    private static func replace(_ text: String, _ pattern: String, dotAll: Bool = false, _ make: ([String]) -> String) -> String {
        var options: NSRegularExpression.Options = [.caseInsensitive]
        if dotAll { options.insert(.dotMatchesLineSeparators) }
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return text }
        let ns = NSString(string: text)
        var out = ""
        var last = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: match.range.location - last))
            var groups: [String] = []
            for g in 0..<match.numberOfRanges {
                let r = match.range(at: g)
                groups.append(r.location == NSNotFound ? "" : ns.substring(with: r))
            }
            out += make(groups)
            last = match.range.location + match.range.length
        }
        return out + ns.substring(from: last)
    }
}
