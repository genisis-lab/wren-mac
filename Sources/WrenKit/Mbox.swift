import Foundation
import WrenEngine

// Reading and writing .mbox files (Google Takeout, Thunderbird, Apple Mail, Wren's own export), as the web's
// Settings → Import & export does: "From " lines separate messages, ">From " quoting is undone, and Gmail's
// X-Gmail-Labels (or Wren's X-Wren-* headers) say which folder and labels a message goes back to, and whether it
// was read, starred or important.
//
// The work is done in Rust (engine/src/mbox.rs); this keeps the Swift API the app and the tests use.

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
    private static func range(_ r: MboxRange) -> Range<Int> {
        Int(r.start) ..< Int(r.end)
    }

    /// Where each message is in a file: after its "From " line, without the blank line before the next one. A big
    /// file is read a few messages at a time from these. A file that isn't an mbox but starts like an email (an .eml)
    /// is one message; anything else has none. Offsets count from the start of `data`, also when it's a slice.
    public static func ranges(in data: Data) -> [Range<Int>] {
        mboxRanges(data: data).map(range)
    }

    /// The same for a file on disk, read without loading it (a Google Takeout can be many gigabytes).
    public static func ranges(ofFile url: URL) throws -> [Range<Int>] {
        try mboxRangesInFile(path: url.path).map(range)
    }

    /// One message out of a file, with ">From " quoting undone.
    public static func message(in data: Data, at range: Range<Int>) -> Data {
        guard !range.isEmpty, range.lowerBound >= 0, range.upperBound <= data.count else { return Data() }
        let start = data.startIndex + range.lowerBound
        return mboxUnquote(message: data.subdata(in: start ..< start + range.count))
    }

    /// Split a whole mbox file into its messages, without the "From " lines and with ">From " quoting undone.
    public static func split(_ data: Data) -> [Data] {
        ranges(in: data).map { message(in: data, at: $0) }
    }

    /// The messages in a file, with what their headers say.
    public static func messages(in data: Data) -> [MboxMessage] {
        split(data).filter { !$0.isEmpty }.map(describe)
    }

    /// What a raw message's headers say, as the web's import reads them: its folder and labels, its date, and
    /// whether it was read, starred or important. Chats and drafts are skipped.
    public static func describe(_ raw: Data) -> MboxMessage {
        // Only the headers are read (the first 64 KB), so only they cross into Rust.
        let h = mboxDescribe(raw: raw.prefix(65536))
        var keywords: [String: Bool] = [:]
        if h.seen { keywords["$seen"] = true }
        if h.flagged { keywords["$flagged"] = true }
        if h.important { keywords["$important"] = true }
        return MboxMessage(
            raw: raw, receivedAt: h.receivedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) }, keywords: keywords,
            folder: h.folder, labels: h.labels, skipped: h.skipped)
    }

    /// Split "Inbox,Important,\"Work, 2024\"" at the commas outside quotes.
    public static func splitLabels(_ header: String) -> [String] {
        mboxSplitLabels(header: header)
    }

    /// A Date: header (RFC 5322), or nil when it can't be read.
    static func parseDate(_ value: String) -> Date? {
        mboxParseDate(value: value).map { Date(timeIntervalSince1970: TimeInterval($0)) }
    }

    // MARK: Writing

    /// Whole seconds since 1970, rounded down (as the calendar reads a date).
    private static func seconds(_ date: Date) -> Int64 {
        Int64(date.timeIntervalSince1970.rounded(.down))
    }

    /// "Thu Jan  1 00:00:00 1970", in UTC, as an mbox "From " line has it.
    static func asctime(_ date: Date) -> String {
        mboxAsctime(seconds: seconds(date))
    }

    /// One message as an mbox entry, as the web's export writes it: a "From sender date" line, the message with
    /// LF line ends and ">From " quoting, then a blank line.
    public static func entry(raw: Data, sender: String, date: Date) -> Data {
        mboxEntry(raw: raw, sender: sender, date: seconds(date))
    }

    /// The headers the web's export adds (X-Wren-Folder, -Flags, -Labels), put on top of a message so it imports
    /// back as it was (replacing any an earlier export added). `folder` is the web's name for it: inbox, sent,
    /// archive, spam, trash or drafts.
    public static func withWrenHeaders(_ raw: Data, folder: String, keywords: [String: Bool], labels: [String]) -> Data {
        mboxWithWrenHeaders(
            raw: raw, folder: folder, seen: keywords["$seen"] == true, flagged: keywords["$flagged"] == true,
            important: keywords["$important"] == true, labels: labels)
    }

    /// A message without the X-Wren-Folder, -Labels and -Flags headers an earlier export added.
    static func withoutWrenHeaders(_ raw: Data) -> Data {
        mboxWithoutWrenHeaders(raw: raw)
    }
}
