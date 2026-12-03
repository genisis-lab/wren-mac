import Foundation
#if canImport(Glibc)
import Glibc
#endif

// Reading and writing .mbox files (Google Takeout, Thunderbird, Apple Mail, Wren's own export), as the web's
// Settings → Import & export does: "From " lines separate messages, ">From " quoting is undone, and Gmail's
// X-Gmail-Labels (or Wren's X-Wren-* headers) say which folder and labels a message goes back to, and whether it
// was read, starred or important.

/// One message out of a file, with what its headers say about it.
public struct MboxMessage: Sendable, Equatable {
    public var raw: Data
    public var receivedAt: Date?
    /// JMAP keywords: "$seen", "$flagged", "$important".
    public var keywords: [String: Bool]
    /// The web's folder for it (inbox, sent, archive, spam or trash), or nil when the file doesn't say.
    public var folder: String?
    /// Its labels: Gmail's own (not Inbox, Starred, "Category …" and the like), or the ones a Wren export kept.
    public var labels: [String]
    /// Chats and drafts aren't imported (the web skips them too).
    public var skipped: Bool
    /// The JMAP mailboxes it goes in (one folder and any labels), filled in before it is imported.
    public var mailboxIds: [String] = []
}

public enum Mbox {
    private static func isFrom(_ p: UnsafeRawBufferPointer, _ i: Int) -> Bool {
        i + 5 <= p.count && p[i] == 0x46 && p[i + 1] == 0x72 && p[i + 2] == 0x6f && p[i + 3] == 0x6d && p[i + 4] == 0x20
    }

    /// Where the "\n" ending the line at `i` is, or the end of the buffer.
    private static func lineEnd(_ p: UnsafeRawBufferPointer, from i: Int) -> Int {
        guard i < p.count, let base = p.baseAddress, let hit = memchr(base + i, 10, p.count - i) else { return p.count }
        return base.distance(to: UnsafeRawPointer(hit))
    }

    /// Where each message is in a file: after its "From " line, without the blank line before the next one. A big
    /// file is read a few messages at a time from these. A file that isn't an mbox but starts like an email (an .eml)
    /// is one message; anything else has none.
    public static func ranges(in data: Data) -> [Range<Int>] {
        data.withUnsafeBytes { p -> [Range<Int>] in
            guard p.count > 0 else { return [] }
            guard isFrom(p, 0) else { return looksLikeMessage(p) ? [0 ..< p.count] : [] }
            var out: [Range<Int>] = []
            var start = -1
            var line = 0
            while line < p.count {
                let end = lineEnd(p, from: line)
                if isFrom(p, line) {
                    if start >= 0 { out.append(trimmed(p, start ..< line)) }
                    start = min(end + 1, p.count)
                }
                line = end + 1
            }
            if start >= 0 { out.append(trimmed(p, start ..< p.count)) }
            return out.filter { !$0.isEmpty }
        }
    }

    /// Without the blank line mbox puts before the next "From ".
    private static func trimmed(_ p: UnsafeRawBufferPointer, _ r: Range<Int>) -> Range<Int> {
        var end = r.upperBound
        let n = r.count
        if n >= 2, p[end - 1] == 10, p[end - 2] == 10 {
            end -= 1
        } else if n >= 4, p[end - 1] == 10, p[end - 2] == 13, p[end - 3] == 10, p[end - 4] == 13 {
            end -= 2
        }
        return r.lowerBound ..< end
    }

    /// Whether a file starts with a "Name: value" header line, as an email does.
    private static func looksLikeMessage(_ p: UnsafeRawBufferPointer) -> Bool {
        var i = 0
        while i < min(p.count, 1000) {
            let b = p[i]
            if b == 0x3a { return i > 0 }
            if b < 33 || b > 126 { return false }
            i += 1
        }
        return false
    }

    /// One message out of a file, with ">From " quoting undone.
    public static func message(in data: Data, at range: Range<Int>) -> Data {
        data.withUnsafeBytes { p -> Data in
            guard let base = p.baseAddress?.assumingMemoryBound(to: UInt8.self), !range.isEmpty, range.upperBound <= p.count else { return Data() }
            var out = Data(capacity: range.count)
            var i = range.lowerBound
            while i < range.upperBound {
                let end = min(lineEnd(p, from: i) + 1, range.upperBound)
                var j = i
                while j < end, p[j] == 0x3e { j += 1 }
                // ">From ", ">>From ", …: one ">" goes.
                let skip = j > i && j + 5 <= end && isFrom(p, j) ? 1 : 0
                out.append(base + i + skip, count: end - i - skip)
                i = end
            }
            return out
        }
    }

    /// Split a whole mbox file into its messages, without the "From " lines and with ">From " quoting undone.
    public static func split(_ data: Data) -> [Data] {
        ranges(in: data).map { message(in: data, at: $0) }
    }

    /// The messages in a file, with what their headers say.
    public static func messages(in data: Data) -> [MboxMessage] {
        split(data).filter { !$0.isEmpty }.map(describe)
    }

    /// Labels Gmail adds itself, which say where a message is rather than being labels of the person's own.
    private static let gmailSystem: Set<String> = ["inbox", "sent", "trash", "spam", "starred", "important", "unread", "opened", "archived", "drafts", "chat"]

    /// What a raw message's headers say, as the web's import reads them: its folder and labels, its date, and
    /// whether it was read, starred or important. Chats and drafts are skipped.
    public static func describe(_ raw: Data) -> MboxMessage {
        let h = headers(raw)
        var message = MboxMessage(raw: raw, receivedAt: h["date"].flatMap(parseDate), keywords: [:], folder: nil, labels: [], skipped: false)
        var read = true, starred = false, important = false
        if let folder = h["x-wren-folder"]?.lowercased(), !folder.isEmpty {
            message.skipped = folder == "drafts"
            message.folder = ["inbox", "sent", "archive", "spam", "trash"].contains(folder) ? folder : "archive"
            if let flags = h["x-wren-flags"] {
                let set = Set(flags.lowercased().split(whereSeparator: { $0 == " " || $0 == "," || $0 == "\t" }).map(String.init))
                read = set.contains("seen")
                starred = set.contains("starred")
                important = set.contains("important")
            }
            message.labels = splitLabels(h["x-wren-labels"] ?? "")
        } else if let gmail = h["x-gmail-labels"] {
            let labels = splitLabels(gmail)
            let has = Set(labels.map { $0.lowercased() })
            message.skipped = has.contains("chat") || has.contains("drafts")
            message.folder = gmailFolder(has)
            read = !has.contains("unread")
            starred = has.contains("starred")
            important = has.contains("important")
            message.labels = labels.filter { !gmailSystem.contains($0.lowercased()) && !$0.lowercased().hasPrefix("category ") }
        }
        if read { message.keywords["$seen"] = true }
        if starred { message.keywords["$flagged"] = true }
        if important { message.keywords["$important"] = true }
        return message
    }

    /// The folder Gmail's labels put a message in: Trash, Spam, Inbox, Sent, else Archive.
    private static func gmailFolder(_ has: Set<String>) -> String {
        for folder in ["trash", "spam", "inbox", "sent"] where has.contains(folder) { return folder }
        return "archive"
    }

    /// Split "Inbox,Important,\"Work, 2024\"" at the commas outside quotes.
    public static func splitLabels(_ header: String) -> [String] {
        var out: [String] = []
        var current = ""
        var quoted = false
        for ch in header {
            if ch == "\"" {
                quoted.toggle()
            } else if ch == ",", !quoted {
                out.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(ch)
            }
        }
        out.append(current.trimmingCharacters(in: .whitespaces))
        return out.filter { !$0.isEmpty }
    }

    /// The header lines (unfolded, names in lower case, the first of each). Gmail writes labels in UTF-8.
    static func headers(_ raw: Data) -> [String: String] {
        let text = String(decoding: raw.prefix(65536), as: UTF8.self)
        var out: [String: String] = [:]
        var name: String?
        for var line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasSuffix("\r") { line = line.dropLast() }
            if line.isEmpty { break }
            if line.first == " " || line.first == "\t" {
                if let name, let old = out[name] { out[name] = old + " " + line.trimmingCharacters(in: .whitespaces) }
                continue
            }
            guard let colon = line.firstIndex(of: ":") else {
                name = nil
                continue
            }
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

    /// "Thu Jan  1 00:00:00 1970", in UTC, as an mbox "From " line has it.
    static func asctime(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let c = calendar.dateComponents([.weekday, .month, .day, .hour, .minute, .second, .year], from: date)
        let days = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
        let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        func two(_ n: Int?) -> String { (n ?? 0) < 10 ? "0\(n ?? 0)" : "\(n ?? 0)" }
        let day = c.day ?? 1
        let weekday = days[max(0, min(6, (c.weekday ?? 1) - 1))]
        let month = months[max(0, min(11, (c.month ?? 1) - 1))]
        return "\(weekday) \(month) \(day < 10 ? " " : "")\(day) \(two(c.hour)):\(two(c.minute)):\(two(c.second)) \(c.year ?? 1970)"
    }

    /// One message as an mbox entry, as the web's export writes it: a "From sender date" line, the message with
    /// LF line ends and ">From " quoting, then a blank line.
    public static func entry(raw: Data, sender: String, date: Date) -> Data {
        let who = sender.isEmpty || sender.contains(where: \.isWhitespace) ? "MAILER-DAEMON" : sender
        var out = Data("From \(who) \(asctime(date))\n".utf8)
        out.reserveCapacity(out.count + raw.count + 16)
        raw.withUnsafeBytes { p in
            guard let base = p.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            var i = 0
            while i < p.count {
                let end = lineEnd(p, from: i)
                var j = i
                while j < end, p[j] == 0x3e { j += 1 }
                if j + 5 <= end, isFrom(p, j) { out.append(0x3e) }
                // CRLF becomes LF.
                let stop = end < p.count && end > i && p[end - 1] == 13 ? end - 1 : end
                out.append(base + i, count: stop - i)
                if end < p.count { out.append(10) }
                i = end + 1
            }
        }
        if out.last != 10 { out.append(10) }
        out.append(10)
        return out
    }

    /// The headers the web's export adds (X-Wren-Folder, -Flags, -Labels), put on top of a message so it imports
    /// back as it was (replacing any an earlier export added). `folder` is the web's name for it: inbox, sent,
    /// archive, spam, trash or drafts.
    public static func withWrenHeaders(_ raw: Data, folder: String, keywords: [String: Bool], labels: [String]) -> Data {
        var flags: [String] = []
        if keywords["$seen"] == true { flags.append("seen") }
        if keywords["$flagged"] == true { flags.append("starred") }
        if keywords["$important"] == true { flags.append("important") }
        var extra = "X-Wren-Folder: \(folder)\nX-Wren-Flags: \(flags.joined(separator: " "))\n"
        if !labels.isEmpty {
            extra += "X-Wren-Labels: " + labels.map { $0.contains(",") ? "\"\($0.replacingOccurrences(of: "\"", with: ""))\"" : $0 }.joined(separator: ", ") + "\n"
        }
        return Data(extra.utf8) + withoutWrenHeaders(raw)
    }

    /// A message without the X-Wren-Folder, -Labels and -Flags headers an earlier export added.
    static func withoutWrenHeaders(_ raw: Data) -> Data {
        raw.withUnsafeBytes { p -> Data in
            guard let base = p.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return raw }
            var kept: [Range<Int>] = []
            var dropping = false
            var dropped = false
            var i = 0
            while i < p.count {
                if p[i] == 10 || (p[i] == 13 && i + 1 < p.count && p[i + 1] == 10) { break }
                let end = min(lineEnd(p, from: i) + 1, p.count)
                if p[i] != 32 && p[i] != 9 { dropping = isWrenHeader(p, at: i) }
                if dropping { dropped = true } else { kept.append(i ..< end) }
                i = end
            }
            guard dropped else { return raw }
            var out = Data(capacity: p.count)
            for r in kept { out.append(base + r.lowerBound, count: r.count) }
            if i < p.count { out.append(base + i, count: p.count - i) }
            return out
        }
    }

    private static let wrenHeaders = ["x-wren-folder:", "x-wren-labels:", "x-wren-flags:"].map { Array($0.utf8) }

    private static func isWrenHeader(_ p: UnsafeRawBufferPointer, at i: Int) -> Bool {
        wrenHeaders.contains { name in
            i + name.count <= p.count && name.indices.allSatisfy { k in
                let b = p[i + k]
                return (b >= 65 && b <= 90 ? b + 32 : b) == name[k]
            }
        }
    }
}
