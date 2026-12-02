import Foundation

// Reading and writing .mbox files (Google Takeout, Thunderbird, Apple Mail, Wren's own export), as the web's
// Settings → Import & export does: "From " lines separate messages, ">From " quoting is undone, and Gmail's
// X-Gmail-Labels (or Wren's X-Wren-* headers) say what was read and starred.

/// One message out of a file, with what the headers say about it.
public struct MboxMessage: Sendable, Equatable {
    public var raw: Data
    public var receivedAt: Date?
    /// JMAP keywords: "$seen", "$flagged", "$important".
    public var keywords: [String: Bool]
    /// Chats and drafts aren't imported (the web skips them too).
    public var skipped: Bool
}

public enum Mbox {
    private static func isFrom(_ b: [UInt8], _ i: Int) -> Bool {
        i + 5 <= b.count && b[i] == 0x46 && b[i + 1] == 0x72 && b[i + 2] == 0x6f && b[i + 3] == 0x6d && b[i + 4] == 0x20
    }

    /// Split an mbox file into its messages, without the "From " line and with ">From " quoting undone.
    public static func split(_ data: Data) -> [Data] {
        let b = [UInt8](data)
        var starts: [Int] = []
        var i = 0
        while i < b.count {
            if isFrom(b, i) { starts.append(i) }
            guard let nl = b[i...].firstIndex(of: 10) else { break }
            i = nl + 1
        }
        var out: [Data] = []
        for (n, s) in starts.enumerated() {
            let limit = n + 1 < starts.count ? starts[n + 1] : b.count
            guard let nl = b[s..<limit].firstIndex(of: 10) else { continue }
            out.append(unquoted(b, from: nl + 1, to: limit))
        }
        return out
    }

    private static func unquoted(_ b: [UInt8], from start: Int, to limit: Int) -> Data {
        var end = limit
        // The blank line mbox puts before the next "From ".
        if end - start >= 2, b[end - 1] == 10, b[end - 2] == 10 { end -= 1 }
        else if end - start >= 4, b[end - 1] == 10, b[end - 2] == 13, b[end - 3] == 10, b[end - 4] == 13 { end -= 2 }
        var out: [UInt8] = []
        out.reserveCapacity(max(0, end - start))
        var lineStart = true
        var i = start
        while i < end {
            if lineStart, b[i] == 0x3e {
                var j = i
                while j < end, b[j] == 0x3e { j += 1 }
                if isFrom(b, j) {
                    lineStart = false
                    i += 1
                    continue
                }
            }
            out.append(b[i])
            lineStart = b[i] == 10
            i += 1
        }
        return Data(out)
    }

    /// The messages in a chosen file: an mbox has several; any other file (an .eml) is one message.
    public static func messages(in data: Data) -> [MboxMessage] {
        let b = [UInt8](data.prefix(5))
        let parts = isFrom(b, 0) ? split(data) : (data.isEmpty ? [] : [data])
        return parts.filter { !$0.isEmpty }.map(describe)
    }

    /// What a raw message's headers say: its date, and whether it was read, starred or important.
    public static func describe(_ raw: Data) -> MboxMessage {
        let h = headers(raw)
        var read = true, starred = false, important = false, skipped = false
        if let folder = h["x-wren-folder"] {
            skipped = folder.lowercased() == "drafts"
            if let flags = h["x-wren-flags"] {
                let set = Set(flags.lowercased().split(whereSeparator: { $0 == " " || $0 == "," || $0 == "\t" }).map(String.init))
                read = set.contains("seen")
                starred = set.contains("starred")
                important = set.contains("important")
            }
        } else {
            let labels = splitLabels(h["x-gmail-labels"] ?? "").map { $0.lowercased() }
            skipped = labels.contains("chat") || labels.contains("drafts")
            read = !labels.contains("unread")
            starred = labels.contains("starred")
            important = labels.contains("important")
        }
        var keywords: [String: Bool] = [:]
        if read { keywords["$seen"] = true }
        if starred { keywords["$flagged"] = true }
        if important { keywords["$important"] = true }
        return MboxMessage(raw: raw, receivedAt: h["date"].flatMap(parseDate), keywords: keywords, skipped: skipped)
    }

    /// Split "Inbox,Important,\"Work, 2024\"" at the commas outside quotes.
    public static func splitLabels(_ header: String) -> [String] {
        var out: [String] = []
        var current = ""
        var quoted = false
        for ch in header {
            if ch == "\"" { quoted.toggle() }
            else if ch == ",", !quoted {
                out.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else { current.append(ch) }
        }
        out.append(current.trimmingCharacters(in: .whitespaces))
        return out.filter { !$0.isEmpty }
    }

    /// The header lines (unfolded, names in lower case, the first of each).
    static func headers(_ raw: Data) -> [String: String] {
        let text = String(data: raw.prefix(65536), encoding: .isoLatin1) ?? ""
        var out: [String: String] = [:]
        var name: String?
        for var line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasSuffix("\r") { line = line.dropLast() }
            if line.isEmpty { break }
            if line.first == " " || line.first == "\t" {
                if let name, let old = out[name] { out[name] = old + " " + line.trimmingCharacters(in: .whitespaces) }
                continue
            }
            guard let colon = line.firstIndex(of: ":") else { name = nil; continue }
            let key = line[..<colon].lowercased()
            name = key
            if out[key] == nil { out[key] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces) }
        }
        return out
    }

    /// A Date: header (RFC 5322), or nil when it can't be read.
    static func parseDate(_ value: String) -> Date? {
        var text = value
        if let open = text.firstIndex(of: "(") { text = String(text[..<open]) }
        text = text.trimmingCharacters(in: .whitespaces)
        for format in ["EEE, d MMM yyyy HH:mm:ss Z", "d MMM yyyy HH:mm:ss Z", "EEE, d MMM yyyy HH:mm Z", "EEE, d MMM yyyy HH:mm:ss zzz", "d MMM yyyy HH:mm:ss zzz"] {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = format
            if let date = f.date(from: text) { return date }
        }
        return nil
    }

    // MARK: Writing

    /// One message as an mbox entry: its "From sender date" line, the message with ">From " quoting, a blank line.
    public static func entry(raw: Data, sender: String, date: Date) -> Data {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "EEE MMM d HH:mm:ss yyyy"
        let who = sender.isEmpty || sender.contains(" ") ? "MAILER-DAEMON" : sender
        var out = Data("From \(who) \(f.string(from: date))\n".utf8)
        let b = [UInt8](raw)
        var body: [UInt8] = []
        body.reserveCapacity(b.count + 16)
        var lineStart = true
        for (i, byte) in b.enumerated() {
            if lineStart {
                var j = i
                while j < b.count, b[j] == 0x3e { j += 1 }
                if isFrom(b, j) { body.append(0x3e) }
            }
            body.append(byte)
            lineStart = byte == 10
        }
        if body.last != 10 { body.append(10) }
        body.append(10)
        out.append(Data(body))
        return out
    }

    /// The headers the web's export adds (X-Wren-Folder, -Flags, -Labels), put on top of a message so the web
    /// imports it back as it was. `folder` is the web's name for it: inbox, sent, archive, spam or trash.
    public static func withWrenHeaders(_ raw: Data, folder: String, keywords: [String: Bool], labels: [String]) -> Data {
        var flags: [String] = []
        if keywords["$seen"] == true { flags.append("seen") }
        if keywords["$flagged"] == true { flags.append("starred") }
        if keywords["$important"] == true { flags.append("important") }
        var extra = "X-Wren-Folder: \(folder)\nX-Wren-Flags: \(flags.joined(separator: " "))\n"
        if !labels.isEmpty {
            extra += "X-Wren-Labels: " + labels.map { $0.contains(",") ? "\"\($0.replacingOccurrences(of: "\"", with: ""))\"" : $0 }.joined(separator: ", ") + "\n"
        }
        return Data(extra.utf8) + raw
    }
}
