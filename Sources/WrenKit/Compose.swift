import Foundation

/// A message being written. Codable so a compose window can be restored.
public struct Draft: Codable, Hashable, Sendable, Identifiable {
    public struct File: Codable, Hashable, Sendable {
        public var blobId: String
        public var name: String
        public var type: String
        public var size: Int
        /// A picture in the text has a Content-ID, which the text shows it by (`<img src="cid:…">`).
        public var cid: String?

        public init(blobId: String, name: String, type: String, size: Int, cid: String? = nil) {
            self.blobId = blobId
            self.name = name
            self.type = type
            self.size = size
            self.cid = cid
        }

        static func list(_ parts: [BodyPart]?) -> [File] {
            (parts ?? []).compactMap { p in p.blobId.map { File(blobId: $0, name: p.name ?? "attachment", type: p.type, size: p.size) } }
        }

        /// A message's parts as a draft keeps them: the pictures its HTML shows stay in the text (by Content-ID), and
        /// the rest are files, as the reader lists them.
        static func split(_ email: Email) -> (pictures: [File]?, files: [File]) {
            let files = email.files
            let pictures = (email.attachments ?? []).filter { !files.contains($0) }.compactMap { p in
                p.blobId.map { File(blobId: $0, name: p.name ?? "picture", type: p.type, size: p.size, cid: p.cid) }
            }
            return (pictures.isEmpty ? nil : pictures, list(files))
        }

        /// A new picture's Content-ID: unique, and plain enough for any mail app (as the web app makes them).
        public static func newPictureID() -> String {
            "img-" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16).lowercased() + "@inline"
        }

        /// The file as a part of the message: attached, or (with a Content-ID) shown in the text.
        var part: JSON {
            var p: [String: JSON] = ["blobId": .string(blobId), "name": .string(name), "type": .string(type), "disposition": cid == nil ? "attachment" : "inline"]
            if let cid { p["cid"] = .string(cid) }
            return .object(p)
        }
    }

    public var id = UUID()
    /// Which of the app's sign-ins the draft belongs to (the app sets it; the engine doesn't use it).
    public var login: String?
    public var accountId: String
    public var identityId: String?
    public var to = ""
    public var cc = ""
    public var bcc = ""
    public var subject = ""
    /// The message as plain text: the whole message, or the alternative to `html`.
    public var body = ""
    /// The message with formatting, when it has any (set it with `setHTML`, which keeps `body` in step).
    public var html: String?
    public var files: [File] = []
    /// Pictures in the text, sent with it as inline parts (multipart/related). Optional so drafts kept by older
    /// versions still open.
    public var pictures: [File]?
    /// Send as a private link that stops working after 1, 7 or 30 days (Wren's extension).
    public var privateLinkDays: Int?
    /// A reminder requested while writing this message. It starts only once the message goes out.
    public var followUpAt: Date?
    /// Encrypt or sign with PGP when sent. Optional so drafts kept by older versions still open.
    public var encrypt: Bool?
    public var sign: Bool?
    public var inReplyTo: [String]?
    public var references: [String]?
    /// The saved draft this one was opened from, deleted when it's saved again or sent.
    public var replaces: String?

    public init(accountId: String, identityId: String? = nil) {
        self.accountId = accountId
        self.identityId = identityId
    }

    public var recipients: [EmailAddress] {
        get throws { try Addresses.parse(to) + Addresses.parse(cc) + Addresses.parse(bcc) }
    }

    /// Adds an address to Bcc unless it's already in To, Cc or Bcc.
    public mutating func addBccIfNew(_ email: String) {
        let lower = email.lowercased()
        let known: [String]
        if let all = try? recipients { known = all.map { $0.email.lowercased() } } else { known = [to, cc, bcc].map { $0.lowercased() } }
        if known.contains(lower) || (try? recipients) == nil && known.contains(where: { $0.contains(lower) }) { return }
        bcc = bcc.trimmingCharacters(in: .whitespaces).isEmpty ? email : bcc + ", " + email
    }

    /// Swaps one address in Bcc for another (the From address changed). The old one is only taken out if it's there.
    public mutating func replaceBcc(_ old: String, with new: String) {
        guard let list = try? Addresses.parse(bcc), list.contains(where: { $0.email.lowercased() == old.lowercased() }) else { return }
        bcc = list.filter { $0.email.lowercased() != old.lowercased() }.map(\.formatted).joined(separator: ", ")
        addBccIfNew(new)
    }

    /// What the editor wrote, with the plain-text alternative made from it.
    public mutating func setHTML(_ html: String) {
        self.html = html
        body = plainText(fromHTML: html)
    }

    /// The pictures still in the text: one taken out isn't sent (while writing, Undo can still bring it back).
    public var picturesInText: [File] {
        guard let html else { return [] }
        var seen = Set<String>()
        return (pictures ?? []).filter { file in file.cid.map { html.contains("cid:\($0)") && seen.insert($0).inserted } ?? false }
    }

    /// PGP mail goes as plain text, without the HTML that shows its pictures, so the pictures in the text are
    /// attached instead (as the web app sends them).
    public mutating func attachPictures() {
        files += picturesInText.map { File(blobId: $0.blobId, name: $0.name, type: $0.type, size: $0.size) }
        pictures = nil
    }

    /// The Email/set create object for this draft. Addresses that don't parse yet are left out rather than
    /// losing the draft (sending checks `recipients` first).
    public func emailObject(from identity: Identity, draftsMailbox: String, supportsReminders: Bool = false) throws -> JSON {
        var o: [String: JSON] = [
            "mailboxIds": [draftsMailbox: true],
            "keywords": ["$draft": true, "$seen": true],
            "from": [try JSON(encoding: identity.address)],
            "to": try JSON(encoding: Addresses.parse(to, skippingInvalid: true)),
            "cc": try JSON(encoding: Addresses.parse(cc, skippingInvalid: true)),
            "bcc": try JSON(encoding: Addresses.parse(bcc, skippingInvalid: true)),
            "subject": .string(subject),
            "textBody": [["partId": "body", "type": "text/plain"]],
            "bodyValues": ["body": ["value": .string(body)]],
            "attachments": .array(files.map(\.part)),
        ]
        // Text and HTML both, so the server sends multipart/alternative; plain text alone without formatting.
        if let html {
            o["htmlBody"] = [["partId": "html", "type": "text/html"]]
            o["bodyValues"] = ["body": ["value": .string(body)], "html": ["value": .string(html)]]
            // Pictures in the text go with the HTML in multipart/related, each found by its Content-ID. The whole
            // structure is spelled out then, in place of textBody, htmlBody and attachments.
            let shown = picturesInText
            if !shown.isEmpty {
                let text: JSON = ["partId": "body", "type": "text/plain"]
                let rich: JSON = ["partId": "html", "type": "text/html"]
                let related: JSON = ["type": "multipart/related", "subParts": .array([rich] + shown.map(\.part))]
                let alternative: JSON = ["type": "multipart/alternative", "subParts": .array([text, related])]
                let mixed: JSON = ["type": "multipart/mixed", "subParts": .array([alternative] + files.map(\.part))]
                o["bodyStructure"] = files.isEmpty ? alternative : mixed
                for key in ["textBody", "htmlBody", "attachments"] { o.removeValue(forKey: key) }
            }
        }
        if supportsReminders, let followUpAt { o["draftFollowUpAt"] = .string(utcDate(followUpAt)) }
        if let inReplyTo { o["inReplyTo"] = .array(inReplyTo.map(JSON.string)) }
        if let references { o["references"] = .array(references.map(JSON.string)) }
        return .object(o)
    }

    /// A new message, with the signature below where you type.
    public static func new(account: String, identity: Identity?, to: String = "") -> Draft {
        var d = Draft(accountId: account, identityId: identity?.id)
        d.to = to
        d.body = signatureBlock(identity)
        let signature = signatureHTML(identity)
        if !signature.isEmpty { d.html = signature }
        return d
    }

    /// A new message from a `mailto:` link (RFC 6068): its addresses, subject and body. Anything else a link
    /// asks for (such as attaching files) is ignored.
    public static func mailto(_ url: URL, account: String, identity: Identity?) -> Draft {
        var d = Draft.new(account: account, identity: identity)
        let link = url.absoluteString
        guard link.lowercased().hasPrefix("mailto:") else { return d }
        let parts = link.dropFirst(7).split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let decode = { (s: Substring) in (s.removingPercentEncoding ?? String(s)).replacingOccurrences(of: "\r\n", with: "\n") }
        var to = [decode(parts[0])]
        for field in parts.count > 1 ? parts[1].split(separator: "&") : [] {
            let pair = field.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let value = pair.count > 1 ? decode(pair[1]) : ""
            switch decode(pair[0]).lowercased() {
            case "to": to.append(value)
            case "cc": d.cc = value
            case "bcc": d.bcc = value
            case "subject": d.subject = value
            case "body":
                d.body = value + d.body
                d.html = d.html.map { html(fromText: value) + $0 }
            default: break
            }
        }
        d.to = to.flatMap(Addresses.pieces).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: ", ")
        return d
    }

    /// A reply to `email`, or a reply to everyone on it, from the identity it was sent to. `signature`: whether
    /// replies get one (Wren's "Insert signature in replies and forwards").
    public static func reply(to email: Email, all: Bool, account: String, identities: [Identity], signature: Bool = true, defaultFrom: String? = nil, quoting selection: String? = nil, signatureAbove: Bool = true) -> Draft {
        let mine = Set(identities.map { $0.email.lowercased() })
        let identity = Identity.best(for: email, among: identities, defaultFrom: defaultFrom)
        var d = Draft(accountId: account, identityId: identity?.id)
        let fromMe = email.from?.contains { mine.contains($0.email.lowercased()) } ?? false
        // Replying to your own message goes to the people you sent it to.
        // An empty Reply-To is no Reply-To.
        let replyTo = email.replyTo.flatMap { $0.isEmpty ? nil : $0 }
        let primary = fromMe ? (email.to ?? []) : (replyTo ?? email.from ?? [])
        d.to = primary.map(\.formatted).joined(separator: ", ")
        if all {
            var seen = mine.union(primary.map { $0.email.lowercased() })
            let others = ((fromMe ? [] : email.to ?? []) + (email.cc ?? [])).filter { seen.insert($0.email.lowercased()).inserted }
            d.cc = others.map(\.formatted).joined(separator: ", ")
        }
        d.subject = prefixed("Re:", email.subject)
        d.inReplyTo = email.messageId
        d.references = email.messageId.map { (email.references ?? []) + $0 }
        let who = email.from?.first?.displayName ?? "someone"
        let when = email.receivedAt.map { "On \($0.formatted(date: .abbreviated, time: .shortened)), " } ?? ""
        let sigIdentity = signature ? identity : nil
        let picked = selection.flatMap(selectedText)
        let textPart = "\n\n\(when)\(who) wrote:\n\n" + quote(picked ?? email.text)
        let htmlPart = quoted(email, intro: "\(when)\(who) wrote:", selection: picked)
        d.body = signatureAbove ? signatureBlock(sigIdentity) + textPart : textPart + signatureBlock(sigIdentity)
        d.html = signatureAbove ? signatureHTML(sigIdentity) + htmlPart : htmlPart + signatureHTML(sigIdentity)
        // The quote keeps its pictures (Wren copies them into the draft, as it does a forward's files).
        d.pictures = File.split(email).pictures
        return d
    }

    public static func forward(_ email: Email, account: String, identities: [Identity], signature: Bool = true, defaultFrom: String? = nil, quoting selection: String? = nil, signatureAbove: Bool = true) -> Draft {
        let identity = Identity.best(for: email, among: identities, defaultFrom: defaultFrom)
        var d = Draft(accountId: account, identityId: identity?.id)
        d.subject = prefixed("Fwd:", email.subject)
        let header = forwardHeader(email)
        let sigIdentity = signature ? identity : nil
        let picked = selection.flatMap(selectedText)
        let textPart = "\n\n" + header.joined(separator: "\n") + "\n\n" + (picked ?? email.text)
        let htmlPart = "<br><br>" + forwardedHTML(email, header: header, selection: picked)
        d.body = signatureAbove ? signatureBlock(sigIdentity) + textPart : textPart + signatureBlock(sigIdentity)
        d.html = signatureAbove ? signatureHTML(sigIdentity) + htmlPart : htmlPart + signatureHTML(sigIdentity)
        // Wren copies another message's attachments into the draft, so they're sent along without downloading them.
        // Pictures the message shows stay in its text.
        (d.pictures, d.files) = File.split(email)
        return d
    }

    /// Forwarding a message as an attachment: an empty message (your signature only); the app adds the original as
    /// a .eml (message/rfc822), uploaded, since Wren attaches only uploaded files.
    public static func forwardAttached(_ email: Email, account: String, identities: [Identity], signature: Bool = true, defaultFrom: String? = nil) -> Draft {
        let identity = Identity.best(for: email, among: identities, defaultFrom: defaultFrom)
        var d = Draft(accountId: account, identityId: identity?.id)
        d.subject = prefixed("Fwd:", email.subject)
        let sigIdentity = signature ? identity : nil
        d.body = signatureBlock(sigIdentity)
        let signatureMarkup = signatureHTML(sigIdentity)
        d.html = signatureMarkup.isEmpty ? nil : signatureMarkup
        return d
    }

    /// The attached message's file name: its subject, made safe for a file name.
    public static func attachedMessageName(_ email: Email) -> String {
        var name = (email.subject ?? "").replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { name = "Message" }
        return name + ".eml"
    }

    /// Opening a saved draft to keep writing it.
    public static func editing(_ email: Email, account: String, identities: [Identity]) -> Draft {
        var d = Draft(accountId: account, identityId: Identity.best(for: email, among: identities)?.id)
        d.to = (email.to ?? []).map(\.formatted).joined(separator: ", ")
        d.cc = (email.cc ?? []).map(\.formatted).joined(separator: ", ")
        d.bcc = (email.bcc ?? []).map(\.formatted).joined(separator: ", ")
        d.subject = email.subject ?? ""
        d.body = email.text
        d.html = email.html
        (d.pictures, d.files) = File.split(email)
        d.inReplyTo = email.inReplyTo
        d.references = email.references
        d.followUpAt = email.draftFollowUpAt
        d.replaces = email.id
        return d
    }

    private static func signatureBlock(_ identity: Identity?) -> String {
        guard let sig = identity?.textSignature?.trimmingCharacters(in: .whitespacesAndNewlines), !sig.isEmpty else { return "" }
        return "\n\n-- \n" + sig
    }

    /// The signature for the editor, below where you type: Wren's HTML one (links and formatting kept), or the plain
    /// one. It sits in its own element so choosing another From address can swap it (`signatureInner`).
    public static func signatureHTML(_ identity: Identity?) -> String {
        let inner = signatureInner(identity)
        return inner.isEmpty ? "" : "<br><br><div class=\"wren-signature\">\(inner)</div>"
    }

    /// What goes inside the signature element ("" for none), tracking pictures taken out as from any mail.
    /// It starts with the "-- " line that sets a signature apart, as on the web.
    public static func signatureInner(_ identity: Identity?) -> String {
        let content = signatureContent(identity)
        return content.isEmpty ? "" : "-- <br>" + content
    }

    private static func signatureContent(_ identity: Identity?) -> String {
        if let rich = identity?.htmlSignature?.trimmingCharacters(in: .whitespacesAndNewlines), !rich.isEmpty, !plainText(fromHTML: rich).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || rich.contains("<img") {
            return Trackers.strip(rich).html
        }
        guard let sig = identity?.textSignature?.trimmingCharacters(in: .whitespacesAndNewlines), !sig.isEmpty else { return "" }
        return html(fromText: sig)
    }

    /// What you wrote yourself: the message without the quote it answers or forwards, and without the signature.
    public var ownText: String {
        if let mine = ownHTML { return plainText(fromHTML: mine) }
        // Plain text: up to the quote's "wrote:" line or the forward header, leaving out quoted lines.
        var lines: [Substring] = []
        for line in body.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix(Self.forwardMarker) || (line.hasSuffix("wrote:") && line.hasPrefix("On ")) { break }
            if !line.hasPrefix(">") { lines.append(line) }
        }
        return lines.joined(separator: "\n")
    }

    /// The HTML of what you wrote yourself, without the quote and the signature (nil for plain text).
    private var ownHTML: String? {
        guard var mine = html else { return nil }
        for marker in ["<div class=\"wren-quote\"", "<div class=\"wren-forward\"", "<div class=\"wren-signature\""] {
            if let r = mine.range(of: marker) { mine = String(mine[..<r.lowerBound]) }
        }
        return mine
    }

    /// Whether what you wrote talks about an attachment ("attached", "see attachment", "enclosed") while nothing is
    /// attached, nor a picture put in what you wrote: the reminder Mail gives before sending.
    public var forgotAttachment: Bool {
        let mine = ownHTML ?? ""
        let picture = picturesInText.contains { $0.cid.map { mine.contains("cid:\($0)") } ?? false }
        return files.isEmpty && !picture && ownText.range(of: #"(?i)\b(attach(ed|ing|ment|ments)?|enclosed|pfa)\b"#, options: .regularExpression) != nil
    }

    /// Plain text as editor HTML: escaped, with line breaks kept.
    public static func html(fromText text: String) -> String {
        escapeHTML(text).replacingOccurrences(of: "\n", with: "<br>")
    }

    static let forwardMarker = "---------- Forwarded message ---------"

    /// The forward's header lines, as the web writes them.
    static func forwardHeader(_ email: Email) -> [String] {
        var header = [forwardMarker]
        if let from = email.from, !from.isEmpty { header.append("From: " + from.map(\.formatted).joined(separator: ", ")) }
        if let date = email.receivedAt { header.append("Date: " + date.formatted(date: .long, time: .shortened)) }
        header.append("Subject: " + (email.subject ?? ""))
        if let to = email.to, !to.isEmpty { header.append("To: " + to.map(\.formatted).joined(separator: ", ")) }
        if let cc = email.cc, !cc.isEmpty { header.append("Cc: " + cc.map(\.email).joined(separator: ", ")) }
        return header
    }

    /// The forwarded message under its header, in a `wren-forward` block (not folded away like a quote).
    static func forwardedHTML(_ email: Email, header: [String], selection: String? = nil) -> String {
        "<div class=\"wren-forward\">\(header.map(escapeHTML).joined(separator: "<br>"))<br><br>\(quoteBody(email, selection: selection))</div>"
    }

    /// Text picked in the reader, if there is any (not just white space).
    static func selectedText(_ text: String) -> String? {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
    }

    private static func quoteBody(_ email: Email, selection: String? = nil) -> String {
        if let selection {
            return "<pre style=\"white-space:pre-wrap;font-family:inherit\">\(escapeHTML(selection.trimmingCharacters(in: .whitespacesAndNewlines)))</pre>"
        }
        return email.html.map { Trackers.strip($0).html } ?? "<pre style=\"white-space:pre-wrap;font-family:inherit\">\(escapeHTML(email.text))</pre>"
    }

    /// The message being answered, in a blockquote as the web app quotes it, trackers taken out.
    static func quoted(_ email: Email, intro: String?, selection: String? = nil) -> String {
        let body = quoteBody(email, selection: selection)
        let lead = intro.map { "<div>\(escapeHTML($0))</div>" } ?? ""
        return "<br><br><div class=\"wren-quote\">\(lead)<blockquote type=\"cite\" style=\"margin:0 0 0 .8ex;border-left:1px solid #ccc;padding-left:1ex\">\(body)</blockquote></div>"
    }

    static func prefixed(_ prefix: String, _ subject: String?) -> String {
        let s = (subject ?? "").trimmingCharacters(in: .whitespaces)
        return s.lowercased().hasPrefix(prefix.lowercased()) ? s : "\(prefix) \(s)"
    }

    static func quote(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.hasPrefix(">") ? ">\($0)" : "> \($0)" }.joined(separator: "\n")
    }
}

/// A draft as Wren saved it: its id, and the ids its files and pictures have there.
public struct SavedDraft: Codable, Hashable, Sendable {
    public var id: String
    /// Each file's and picture's id in the saved draft, by the id it had before. Wren gives a draft its own copy of
    /// a file another message has, such as the draft it replaces, which is deleted with its copies.
    public var blobIds: [String: String]

    public init(id: String, blobIds: [String: String] = [:]) {
        self.id = id
        self.blobIds = blobIds
    }
}

extension Draft {
    /// Carry on from the copy just saved: the next save replaces it, and names its files by the ids they have in it
    /// (the old ones went with the draft it replaced).
    public mutating func adopt(_ saved: SavedDraft) {
        replaces = saved.id
        func moved(_ file: File) -> File {
            var file = file
            file.blobId = saved.blobIds[file.blobId] ?? file.blobId
            return file
        }
        files = files.map(moved)
        pictures = pictures?.map(moved)
    }

    /// Which of a saved copy's attachments (`parts`) each of this draft's files and pictures became. One uploaded
    /// since the last save is still its own, with the same id; copies have new ids, found for pictures by Content-ID
    /// and for files by name and size, in order, then by position when what's left still pairs up.
    func blobIds(savedAs parts: [BodyPart]) -> [String: String] {
        var left = parts.filter { $0.blobId != nil }
        var ids: [String: String] = [:]
        // Pairs a file with the first part left that matches, if there is one.
        func paired(_ file: File, _ matches: (BodyPart) -> Bool) -> Bool {
            guard let i = left.firstIndex(where: matches) else { return false }
            ids[file.blobId] = left.remove(at: i).blobId
            return true
        }
        func bare(_ cid: String?) -> String? { cid?.trimmingCharacters(in: CharacterSet(charactersIn: "<>")) }
        var pictures = picturesInText.filter { p in !paired(p, { $0.blobId == p.blobId }) }
        var files = self.files.filter { f in !paired(f, { $0.blobId == f.blobId }) }
        pictures = pictures.filter { p in !paired(p, { bare($0.cid) == bare(p.cid) }) }
        files = files.filter { f in !paired(f, { $0.name == f.name && $0.size == f.size }) }
        // A name Wren shortened, say.
        if pictures.isEmpty, files.count == left.count {
            for (file, part) in zip(files, left) { ids[file.blobId] = part.blobId }
        }
        return ids
    }
}

extension Identity {
    /// The identity a message was sent to, so a reply goes out from the same address; otherwise the first.
    /// The identity a message was sent to, else your Default From (Preferences), else the first.
    public static func best(for email: Email, among identities: [Identity], defaultFrom: String? = nil) -> Identity? {
        let addressed = Set(((email.to ?? []) + (email.cc ?? []) + (email.from ?? [])).map { $0.email.lowercased() })
        return identities.first { addressed.contains($0.email.lowercased()) } ?? preferred(defaultFrom, among: identities)
    }
}

public enum Addresses {
    public struct Invalid: Error, LocalizedError, Equatable {
        public var text: String
        public var errorDescription: String? { "“\(text)” isn’t an email address." }
    }

    /// The addresses in a To field as typed, split at commas, semicolons and new lines outside quotes and <>.
    static func pieces(_ text: String) -> [String] {
        var pieces: [String] = []
        var current = ""
        var quoted = false
        var angled = false
        for ch in text {
            if ch == "\"" { quoted.toggle() }
            else if !quoted && ch == "<" { angled = true }
            else if !quoted && ch == ">" { angled = false }
            else if !quoted && !angled && (ch == "," || ch == ";" || ch == "\n") {
                pieces.append(current)
                current = ""
                continue
            }
            current.append(ch)
        }
        pieces.append(current)
        return pieces
    }

    /// The address being typed: the last one in the field.
    public static func typing(_ text: String) -> String {
        pieces(text).last?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    /// The field with the address being typed replaced by a suggestion, ready for the next one.
    public static func complete(_ text: String, with address: EmailAddress) -> String {
        let done = pieces(text).dropLast().map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return (done + [address.formatted]).joined(separator: ", ") + ", "
    }

    /// Addresses as typed into a To field: `Ada <ada@example.com>, bob@example.com; "Hopper, Grace" <grace@example.com>`.
    public static func parse(_ text: String, skippingInvalid: Bool = false) throws -> [EmailAddress] {
        try pieces(text).compactMap { piece -> EmailAddress? in
            let piece = piece.trimmingCharacters(in: .whitespacesAndNewlines)
            if piece.isEmpty { return nil }
            var name: String?
            var email = piece
            if let open = piece.lastIndex(of: "<"), let close = piece.lastIndex(of: ">"), open < close {
                email = String(piece[piece.index(after: open)..<close]).trimmingCharacters(in: .whitespaces)
                let n = piece[..<open].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                name = n.isEmpty ? nil : n
            }
            guard isEmail(email) else {
                if skippingInvalid { return nil }
                throw Invalid(text: piece)
            }
            return EmailAddress(name: name, email: email)
        }
    }

    static func isEmail(_ s: String) -> Bool {
        let parts = s.split(separator: "@", omittingEmptySubsequences: false)
        let bad = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "<>\"(),;:[]\\"))
        return parts.count == 2 && !parts[0].isEmpty && parts[1].contains(".") && !parts[1].hasPrefix(".") && !parts[1].hasSuffix(".")
            && s.unicodeScalars.allSatisfy { !bad.contains($0) }
    }
}

func escapeHTML(_ text: String) -> String {
    text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
}

/// How a message uses PGP, as the web app tells: encrypted or signed, inline in the text or as PGP/MIME (RFC 3156).
public enum PGPKind: Sendable, Equatable {
    case encrypted, encryptedMIME, signed, signedMIME

    private static let message = #"(?m)^[ \t]*-----BEGIN PGP MESSAGE-----[\s\S]*?^[ \t]*-----END PGP MESSAGE-----"#
    private static let clearsigned = #"(?m)^[ \t]*-----BEGIN PGP SIGNED MESSAGE-----[\s\S]*?^[ \t]*-----END PGP SIGNATURE-----"#

    public init?(_ email: Email) {
        let types = Set((email.attachments ?? []).map { $0.type.lowercased() })
        let text = email.text
        if types.contains("application/pgp-encrypted") { self = .encryptedMIME }
        else if Self.isMessage(text) { self = .encrypted }
        else if types.contains("application/pgp-signature") { self = .signedMIME }
        else if text.range(of: Self.clearsigned, options: .regularExpression) != nil { self = .signed }
        else { return nil }
    }

    public var isEncrypted: Bool { self == .encrypted || self == .encryptedMIME }

    /// Whether text holds an encrypted PGP message (an encrypted draft, say).
    public static func isMessage(_ text: String) -> Bool {
        text.range(of: message, options: .regularExpression) != nil
    }

    /// The armored block of an inline message: the encrypted one, or with `signed` the cleartext-signed one.
    public static func armored(in text: String, signed: Bool = false) -> String? {
        text.range(of: signed ? clearsigned : message, options: .regularExpression).map {
            String(text[$0]).replacingOccurrences(of: "(?m)^[ \t]+", with: "", options: .regularExpression)
        }
    }

    /// The part of a PGP/MIME message to read: the encrypted data, or the detached signature.
    public func part(of email: Email) -> BodyPart? {
        let list = email.attachments ?? []
        switch self {
        case .encryptedMIME: return list.first { $0.type.lowercased() != "application/pgp-encrypted" }
        case .signedMIME: return list.first { $0.type.lowercased() == "application/pgp-signature" }
        default: return nil
        }
    }
}

/// HTML as readable plain text, for quoting a reply and for messages without a text part.
public func plainText(fromHTML html: String) -> String {
    var s = html.replacingOccurrences(of: "(?is)<(head|style|script|title)\\b.*?</\\1\\s*>|<!--.*?-->", with: "", options: .regularExpression)
    // Quotes, innermost first, become "> " lines: what an encrypted reply (plain text only) has to show them by.
    // Escaped again, so the steps below leave them as they are. Past 100 deep, quotes lose their marks.
    for _ in 0..<100 {
        guard let quote = s.range(of: "(?is)<blockquote\\b[^>]*>(?:(?!<blockquote\\b).)*?</blockquote\\s*>", options: .regularExpression) else { break }
        let inner = s[quote].replacingOccurrences(of: "(?is)^<blockquote\\b[^>]*>|</blockquote\\s*>$", with: "", options: .regularExpression)
        let lines = plainText(fromHTML: inner).split(separator: "\n", omittingEmptySubsequences: false)
        s.replaceSubrange(quote, with: "<br>" + escapeHTML(lines.map { $0.isEmpty ? ">" : "> \($0)" }.joined(separator: "\n")) + "<br>")
    }
    for (pattern, replacement) in [
        ("(?i)<br\\s*/?>", "\n"),
        ("(?i)</(p|div|tr|li|h[1-6]|blockquote|table|pre)\\s*>", "\n"),
        ("(?i)<li\\b[^>]*>", "• "),
        ("(?s)<[^>]+>", ""),
    ] {
        s = s.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
    }
    for (entity, ch) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&amp;", "&")] {
        s = s.replacingOccurrences(of: entity, with: ch)
    }
    s = s.replacingOccurrences(of: "[ \\t]+\\n", with: "\n", options: .regularExpression)
    s = s.replacingOccurrences(of: "\\n{3,}", with: "\n\n", options: .regularExpression)
    return s.trimmingCharacters(in: .whitespacesAndNewlines)
}

/// The times the menus offer, as Wren on the web offers them: for snoozing, and for sending later. Each menu adds
/// its own "Pick Date & Time…".
public struct SnoozeTime: Sendable {
    public var title: String
    public var date: Date

    /// Snoozing: Later Today (three hours on, on the hour; not after 6 PM, nor when that's tomorrow already), Tomorrow
    /// and This Weekend and Next Week at 8 AM (the coming Saturday and Monday, a week on when it's that day today).
    public static func snoozeChoices(now: Date = .now, calendar: Calendar = .current) -> [SnoozeTime] {
        let hour = calendar.component(.hour, from: now)
        let laterToday = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: now)!.addingTimeInterval(3 * 3600)
        var list: [SnoozeTime] = []
        if hour < 18, calendar.isDate(laterToday, inSameDayAs: now) {
            list.append(SnoozeTime(title: "Later Today (\(laterToday.formatted(date: .omitted, time: .shortened)))", date: laterToday))
        }
        let tomorrow = at(8, daysAhead: 1, from: now, calendar: calendar)
        let weekend = at(8, daysAhead: daysUntil(7, from: now, calendar: calendar), from: now, calendar: calendar)
        let monday = at(8, daysAhead: daysUntil(2, from: now, calendar: calendar), from: now, calendar: calendar)
        list.append(SnoozeTime(title: "Tomorrow (\(short(tomorrow)))", date: tomorrow))
        list.append(SnoozeTime(title: "This Weekend (\(short(weekend)))", date: weekend))
        list.append(SnoozeTime(title: "Next Week (\(short(monday)))", date: monday))
        return list
    }

    /// Sending later: Tomorrow Morning (8 AM), Tomorrow Afternoon (1 PM) and Monday Morning (the coming Monday at 8 AM,
    /// a week on when it's Monday today).
    public static func sendLaterChoices(now: Date = .now, calendar: Calendar = .current) -> [SnoozeTime] {
        let morning = at(8, daysAhead: 1, from: now, calendar: calendar)
        let afternoon = at(13, daysAhead: 1, from: now, calendar: calendar)
        let monday = at(8, daysAhead: daysUntil(2, from: now, calendar: calendar), from: now, calendar: calendar)
        return [
            SnoozeTime(title: "Tomorrow Morning (\(short(morning)))", date: morning),
            SnoozeTime(title: "Tomorrow Afternoon (\(short(afternoon)))", date: afternoon),
            SnoozeTime(title: "Monday Morning (\(monday.formatted(.dateTime.month(.abbreviated).day().hour().minute())))", date: monday),
        ]
    }

    /// The soonest "Pick Date & Time…" snoozes until: a minute from now.
    public static func earliestPick(now: Date = .now) -> Date { now.addingTimeInterval(60) }

    /// Where "Pick Date & Time…" starts: tomorrow at 8 AM, as Tomorrow in the menu.
    public static func pickStart(now: Date = .now, calendar: Calendar = .current) -> Date {
        at(8, daysAhead: 1, from: now, calendar: calendar)
    }

    /// Whether a picked time can be snoozed until: at least a minute ahead.
    public static func canPick(_ date: Date, now: Date = .now) -> Bool { date >= earliestPick(now: now) }

    private static func at(_ hour: Int, daysAhead: Int, from now: Date, calendar: Calendar) -> Date {
        let day = calendar.date(byAdding: .day, value: daysAhead, to: calendar.startOfDay(for: now))!
        return calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day)!
    }

    /// Days until the next given weekday (1 is Sunday), a whole week when it's that day today.
    private static func daysUntil(_ weekday: Int, from now: Date, calendar: Calendar) -> Int {
        let days = (weekday - calendar.component(.weekday, from: now) + 7) % 7
        return days == 0 ? 7 : days
    }

    private static func short(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }
}
