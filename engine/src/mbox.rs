//! Reading and writing .mbox files (Google Takeout, Thunderbird, Apple Mail, Wren's own export), as the web's
//! Settings → Import & export does: "From " lines separate messages, ">From " quoting is undone, and Gmail's
//! X-Gmail-Labels (or Wren's X-Wren-* headers) say which folder and labels a message goes back to, and whether it
//! was read, starred or important.
//!
//! This is the Swift `Mbox` (Sources/WrenKit/Mbox.swift) moved over line by line; Swift keeps the same API and calls
//! these functions. Offsets are byte offsets from the start of the buffer or file.

use std::collections::HashMap;
use std::fs::File;

use crate::EngineError;

/// Where one message is: `start..end`, after its "From " line and without the blank line before the next one.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct MboxRange {
    pub start: u64,
    pub end: u64,
}

/// What a message's headers say about it, as the web's import reads them.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct MboxHeaders {
    /// Its Date: header, in seconds since 1970, or nil when there is none that can be read.
    pub received_at: Option<i64>,
    /// JMAP's $seen, $flagged and $important.
    pub seen: bool,
    pub flagged: bool,
    pub important: bool,
    /// The web's folder for it (inbox, sent, archive, spam or trash), or nil when the file doesn't say.
    pub folder: Option<String>,
    /// Its labels: Gmail's own (not Inbox, Starred, "Category …" and the like), or the ones a Wren export kept.
    pub labels: Vec<String>,
    /// Chats and drafts aren't imported (the web skips them too).
    pub skipped: bool,
}

// MARK: Reading

fn is_from(p: &[u8], i: usize) -> bool {
    p.len() >= 5 && i <= p.len() - 5 && &p[i..i + 5] == b"From "
}

/// Where the "\n" ending the line at `i` is, or the end of the buffer.
fn line_end(p: &[u8], i: usize) -> usize {
    if i >= p.len() {
        return p.len();
    }
    memchr::memchr(b'\n', &p[i..]).map_or(p.len(), |k| i + k)
}

/// Without the blank line mbox puts before the next "From ".
fn trimmed(p: &[u8], start: usize, end: usize) -> (usize, usize) {
    let n = end - start;
    if n >= 2 && p[end - 1] == b'\n' && p[end - 2] == b'\n' {
        (start, end - 1)
    } else if n >= 4 && p[end - 1] == b'\n' && p[end - 2] == b'\r' && p[end - 3] == b'\n' && p[end - 4] == b'\r' {
        (start, end - 2)
    } else {
        (start, end)
    }
}

/// Whether a buffer starts with a "Name: value" header line, as an email does.
fn looks_like_message(p: &[u8]) -> bool {
    for (i, &b) in p.iter().take(1000).enumerate() {
        if b == b':' {
            return i > 0;
        }
        if !(33..=126).contains(&b) {
            return false;
        }
    }
    false
}

/// Where each message is. A buffer that isn't an mbox but starts like an email (an .eml) is one message; anything
/// else has none.
pub fn ranges(p: &[u8]) -> Vec<MboxRange> {
    if p.is_empty() {
        return vec![];
    }
    if !is_from(p, 0) {
        return if looks_like_message(p) { vec![MboxRange { start: 0, end: p.len() as u64 }] } else { vec![] };
    }
    let mut out = Vec::new();
    let mut push = |start: usize, end: usize| {
        let (s, e) = trimmed(p, start, end);
        if e > s {
            out.push(MboxRange { start: s as u64, end: e as u64 });
        }
    };
    let mut start: Option<usize> = None;
    let mut line = 0;
    while line < p.len() {
        let end = line_end(p, line);
        if is_from(p, line) {
            if let Some(s) = start {
                push(s, line);
            }
            start = Some((end + 1).min(p.len()));
        }
        line = end + 1;
    }
    if let Some(s) = start {
        push(s, p.len());
    }
    out
}

/// One message, with ">From " quoting undone: ">From ", ">>From ", … lose one ">".
pub fn unquote(p: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(p.len());
    let mut i = 0;
    while i < p.len() {
        let end = (line_end(p, i) + 1).min(p.len());
        let mut j = i;
        while j < end && p[j] == b'>' {
            j += 1;
        }
        let skip = usize::from(j > i && j + 5 <= end && is_from(p, j));
        out.extend_from_slice(&p[i + skip..end]);
        i = end;
    }
    out
}

/// Labels Gmail adds itself, which say where a message is rather than being labels of the person's own.
const GMAIL_SYSTEM: [&str; 11] =
    ["inbox", "sent", "trash", "spam", "starred", "important", "unread", "opened", "archived", "drafts", "chat"];

/// What a raw message's headers say: its folder and labels, its date, and whether it was read, starred or important.
/// Only the first 64 KB are read.
pub fn describe(raw: &[u8]) -> MboxHeaders {
    let h = headers(raw);
    let mut message = MboxHeaders {
        received_at: h.get("date").and_then(|d| parse_date(d)),
        seen: true,
        flagged: false,
        important: false,
        folder: None,
        labels: vec![],
        skipped: false,
    };
    if let Some(folder) = h.get("x-wren-folder").map(|f| f.to_lowercase()).filter(|f| !f.is_empty()) {
        message.skipped = folder == "drafts";
        message.folder = Some(if ["inbox", "sent", "archive", "spam", "trash"].contains(&folder.as_str()) {
            folder
        } else {
            "archive".into()
        });
        if let Some(flags) = h.get("x-wren-flags") {
            let flags = flags.to_lowercase();
            let set: Vec<&str> = flags.split([' ', ',', '\t']).filter(|s| !s.is_empty()).collect();
            message.seen = set.contains(&"seen");
            message.flagged = set.contains(&"starred");
            message.important = set.contains(&"important");
        }
        message.labels = split_labels(h.get("x-wren-labels").map_or("", String::as_str));
    } else if let Some(gmail) = h.get("x-gmail-labels") {
        let labels = split_labels(gmail);
        let has: Vec<String> = labels.iter().map(|l| l.to_lowercase()).collect();
        let has = |name: &str| has.iter().any(|l| l == name);
        message.skipped = has("chat") || has("drafts");
        message.folder =
            Some(["trash", "spam", "inbox", "sent"].into_iter().find(|f| has(f)).unwrap_or("archive").into());
        message.seen = !has("unread");
        message.flagged = has("starred");
        message.important = has("important");
        message.labels = labels
            .into_iter()
            .filter(|l| {
                let lower = l.to_lowercase();
                !GMAIL_SYSTEM.contains(&lower.as_str()) && !lower.starts_with("category ")
            })
            .collect();
    }
    message
}

/// Spaces and tabs, as Foundation's `.whitespaces` has them.
fn is_space(c: char) -> bool {
    matches!(c, ' ' | '\t' | '\u{a0}' | '\u{1680}' | '\u{2000}'..='\u{200a}' | '\u{202f}' | '\u{205f}' | '\u{3000}')
}

/// Split "Inbox,Important,\"Work, 2024\"" at the commas outside quotes.
pub fn split_labels(header: &str) -> Vec<String> {
    let mut out = Vec::new();
    let mut current = String::new();
    let mut quoted = false;
    for ch in header.chars() {
        match ch {
            '"' => quoted = !quoted,
            ',' if !quoted => out.push(std::mem::take(&mut current)),
            _ => current.push(ch),
        }
    }
    out.push(current);
    out.into_iter().map(|l| l.trim_matches(is_space).to_string()).filter(|l| !l.is_empty()).collect()
}

/// The header lines (unfolded, names in lower case, the first of each). Gmail writes labels in UTF-8. Lines may end
/// in "\n" or "\r\n".
pub fn headers(raw: &[u8]) -> HashMap<String, String> {
    let text = String::from_utf8_lossy(&raw[..raw.len().min(65536)]);
    let mut out: HashMap<String, String> = HashMap::new();
    // The header a folded line belongs to, when it's the first of its name (the one that's kept).
    let mut name: Option<String> = None;
    for line in text.split('\n') {
        let line = line.strip_suffix('\r').unwrap_or(line);
        if line.is_empty() {
            break;
        }
        if line.starts_with([' ', '\t']) {
            if let Some(value) = name.as_ref().and_then(|n| out.get_mut(n)) {
                value.push(' ');
                value.push_str(line.trim_matches(is_space));
            }
            continue;
        }
        let Some(colon) = line.find(':') else {
            name = None;
            continue;
        };
        let key = line[..colon].to_lowercase();
        if out.contains_key(&key) {
            name = None;
        } else {
            out.insert(key.clone(), line[colon + 1..].trim_matches(is_space).to_string());
            name = Some(key);
        }
    }
    out
}

/// A Date: header (RFC 5322), in seconds since 1970, or nil when it can't be read. A comment after the date, as in
/// "+0000 (UTC)", is left out.
pub fn parse_date(value: &str) -> Option<i64> {
    let text = value.split('(').next().unwrap_or("").trim_matches(is_space);
    if text.is_empty() {
        return None;
    }
    chrono::DateTime::parse_from_rfc2822(text).ok().map(|d| d.timestamp())
}

// MARK: Writing

/// "Thu Jan  1 00:00:00 1970", in UTC, as an mbox "From " line has it.
pub fn asctime(seconds: i64) -> String {
    const DAYS: [&str; 7] = ["Thu", "Fri", "Sat", "Sun", "Mon", "Tue", "Wed"];
    const MONTHS: [&str; 12] = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
    let days = seconds.div_euclid(86_400);
    let secs = seconds.rem_euclid(86_400);
    // Howard Hinnant's civil_from_days.
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z.rem_euclid(146_097);
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let day = doy - (153 * mp + 2) / 5 + 1;
    let month = if mp < 10 { mp + 3 } else { mp - 9 };
    let year = yoe + era * 400 + i64::from(month <= 2);
    format!(
        "{} {} {:>2} {:02}:{:02}:{:02} {}",
        DAYS[days.rem_euclid(7) as usize],
        MONTHS[(month - 1) as usize],
        day,
        secs / 3600,
        secs / 60 % 60,
        secs % 60,
        year
    )
}

/// One message as an mbox entry, as the web's export writes it: a "From sender date" line, the message with LF line
/// ends and ">From " quoting, then a blank line.
pub fn entry(raw: &[u8], sender: &str, date: i64) -> Vec<u8> {
    let who = if sender.is_empty() || sender.chars().any(char::is_whitespace) { "MAILER-DAEMON" } else { sender };
    let mut out = format!("From {who} {}\n", asctime(date)).into_bytes();
    out.reserve(raw.len() + 16);
    let mut i = 0;
    while i < raw.len() {
        let end = line_end(raw, i);
        let mut j = i;
        while j < end && raw[j] == b'>' {
            j += 1;
        }
        if j + 5 <= end && is_from(raw, j) {
            out.push(b'>');
        }
        // CRLF becomes LF.
        let stop = if end < raw.len() && end > i && raw[end - 1] == b'\r' { end - 1 } else { end };
        out.extend_from_slice(&raw[i..stop]);
        if end < raw.len() {
            out.push(b'\n');
        }
        i = end + 1;
    }
    if out.last() != Some(&b'\n') {
        out.push(b'\n');
    }
    out.push(b'\n');
    out
}

/// The headers the web's export adds (X-Wren-Folder, -Flags, -Labels), put on top of a message so it imports back as
/// it was (replacing any an earlier export added). `folder` is the web's name for it: inbox, sent, archive, spam,
/// trash or drafts.
pub fn with_wren_headers(
    raw: &[u8],
    folder: &str,
    seen: bool,
    flagged: bool,
    important: bool,
    labels: &[String],
) -> Vec<u8> {
    let flags: Vec<&str> = [(seen, "seen"), (flagged, "starred"), (important, "important")]
        .into_iter()
        .filter_map(|(on, name)| on.then_some(name))
        .collect();
    let mut extra = format!("X-Wren-Folder: {folder}\nX-Wren-Flags: {}\n", flags.join(" "));
    if !labels.is_empty() {
        let names: Vec<String> = labels
            .iter()
            .map(|l| if l.contains(',') { format!("\"{}\"", l.replace('"', "")) } else { l.clone() })
            .collect();
        extra += &format!("X-Wren-Labels: {}\n", names.join(", "));
    }
    let mut out = extra.into_bytes();
    out.extend_from_slice(&without_wren_headers(raw));
    out
}

/// A message without the X-Wren-Folder, -Labels and -Flags headers an earlier export added.
pub fn without_wren_headers(p: &[u8]) -> Vec<u8> {
    let mut kept: Vec<(usize, usize)> = Vec::new();
    let mut dropping = false;
    let mut dropped = false;
    let mut i = 0;
    while i < p.len() {
        if p[i] == b'\n' || (p[i] == b'\r' && i + 1 < p.len() && p[i + 1] == b'\n') {
            break;
        }
        let end = (line_end(p, i) + 1).min(p.len());
        if p[i] != b' ' && p[i] != b'\t' {
            dropping = is_wren_header(p, i);
        }
        if dropping {
            dropped = true;
        } else {
            kept.push((i, end));
        }
        i = end;
    }
    if !dropped {
        return p.to_vec();
    }
    let mut out = Vec::with_capacity(p.len());
    for (s, e) in kept {
        out.extend_from_slice(&p[s..e]);
    }
    out.extend_from_slice(&p[i.min(p.len())..]);
    out
}

fn is_wren_header(p: &[u8], i: usize) -> bool {
    [&b"x-wren-folder:"[..], b"x-wren-labels:", b"x-wren-flags:"]
        .iter()
        .any(|name| p.len() >= i + name.len() && p[i..i + name.len()].eq_ignore_ascii_case(name))
}

// MARK: What Swift calls

/// Where each message is in a buffer.
#[uniffi::export]
pub fn mbox_ranges(data: Vec<u8>) -> Vec<MboxRange> {
    ranges(&data)
}

/// Where each message is in a file, read without loading it: the file is mapped, so a Google Takeout of many
/// gigabytes doesn't have to fit in memory or cross into Swift.
#[uniffi::export]
pub fn mbox_ranges_in_file(path: String) -> Result<Vec<MboxRange>, EngineError> {
    let file = File::open(&path)?;
    if file.metadata()?.len() == 0 {
        return Ok(vec![]);
    }
    // SAFETY: the file is only read. If another app changes it while it's mapped the ranges may be wrong (as with
    // Foundation's mapped Data, which the import reads the messages through), but nothing here writes through them.
    match unsafe { memmap2::Mmap::map(&file) } {
        Ok(map) => Ok(ranges(&map)),
        // Some volumes (network shares) can't be mapped.
        Err(_) => Ok(ranges(&std::fs::read(&path)?)),
    }
}

/// One message out of a file (the bytes of its range), with ">From " quoting undone.
#[uniffi::export]
pub fn mbox_unquote(message: Vec<u8>) -> Vec<u8> {
    unquote(&message)
}

/// What a message's headers say about it. Only the first 64 KB are read, so that's all Swift needs to pass.
#[uniffi::export]
pub fn mbox_describe(raw: Vec<u8>) -> MboxHeaders {
    describe(&raw)
}

#[uniffi::export]
pub fn mbox_split_labels(header: String) -> Vec<String> {
    split_labels(&header)
}

#[uniffi::export]
pub fn mbox_parse_date(value: String) -> Option<i64> {
    parse_date(&value)
}

#[uniffi::export]
pub fn mbox_asctime(seconds: i64) -> String {
    asctime(seconds)
}

#[uniffi::export]
pub fn mbox_entry(raw: Vec<u8>, sender: String, date: i64) -> Vec<u8> {
    entry(&raw, &sender, date)
}

#[uniffi::export]
pub fn mbox_with_wren_headers(
    raw: Vec<u8>,
    folder: String,
    seen: bool,
    flagged: bool,
    important: bool,
    labels: Vec<String>,
) -> Vec<u8> {
    with_wren_headers(&raw, &folder, seen, flagged, important, &labels)
}

#[uniffi::export]
pub fn mbox_without_wren_headers(raw: Vec<u8>) -> Vec<u8> {
    without_wren_headers(&raw)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn split(p: &[u8]) -> Vec<Vec<u8>> {
        ranges(p).iter().map(|r| unquote(&p[r.start as usize..r.end as usize])).collect()
    }

    // The same cases as Tests/WrenKitTests/MboxTests.swift.

    #[test]
    fn writing_and_splitting_round_trip() {
        let one = b"Subject: a\r\n\r\nHello\r\nFrom here on\r\n>From quoted\r\n";
        let two = b"Subject: b\n\nBye\n";
        let mut file = entry(one, "ada@wren.test", 0);
        file.extend(entry(two, "", 60));
        let text = String::from_utf8(file.clone()).unwrap();
        assert!(text.starts_with("From ada@wren.test Thu Jan  1 00:00:00 1970\nSubject: a\n\nHello"));
        assert!(text.contains("\nFrom MAILER-DAEMON Thu Jan  1 00:01:00 1970\n"));
        assert!(text.contains("\n>From here on\n"));
        assert!(text.contains("\n>>From quoted\n"));
        assert!(!text.contains('\r'));
        assert_eq!(split(&file), vec![b"Subject: a\n\nHello\nFrom here on\n>From quoted\n".to_vec(), two.to_vec()]);
        assert_eq!(asctime(1_793_700_000), "Tue Nov  3 10:00:00 2026");
    }

    #[test]
    fn splits_like_the_web() {
        let crlf = b"From a@b Mon Jan  1 00:00:00 2024\r\nSubject: x\r\n\r\n>From me\r\n\r\nFrom c@d Mon Jan  1 00:00:00 2024\r\nSubject: y\r\n\r\nz\r\n";
        assert_eq!(split(crlf), vec![b"Subject: x\r\n\r\nFrom me\r\n".to_vec(), b"Subject: y\r\n\r\nz\r\n".to_vec()]);
        let eml = b"Subject: one\n\nbody\nFrom here\n";
        assert_eq!(ranges(eml), vec![MboxRange { start: 0, end: eml.len() as u64 }]);
        assert_eq!(ranges(b"%PDF-1.7\n..."), vec![]);
        assert_eq!(ranges(b""), vec![]);
        assert_eq!(split(b"From a@b x\nm\n"), vec![b"m\n".to_vec()]);
    }

    #[test]
    fn headers_say_folder_labels_and_flags() {
        let unread = describe("X-Gmail-Labels: Inbox,Unread,\"Work, 2024\",Category Updates,Opened\nDate: Tue, 3 Nov 2026 10:00:00 +0000\n\nx".as_bytes());
        assert!(!unread.seen && !unread.flagged && !unread.important);
        assert_eq!(unread.received_at, Some(1_793_700_000));
        assert_eq!(unread.folder.as_deref(), Some("inbox"));
        assert_eq!(unread.labels, vec!["Work, 2024"]);
        let starred = describe("X-Gmail-Labels: Sent,Starred,Important,Reisen über Land\n\nx".as_bytes());
        assert!(starred.seen && starred.flagged && starred.important);
        assert_eq!(starred.folder.as_deref(), Some("sent"));
        assert_eq!(starred.labels, vec!["Reisen über Land"]);
        assert_eq!(describe(b"X-Gmail-Labels: Trash,Inbox\n\nx").folder.as_deref(), Some("trash"));
        assert_eq!(describe(b"X-Gmail-Labels: Archived\n\nx").folder.as_deref(), Some("archive"));
        assert!(describe(b"X-Gmail-Labels: Chat\n\nx").skipped);
        let plain = describe(b"Subject: x\n\nx");
        assert!(plain.seen && !plain.flagged && !plain.important);
        assert_eq!(plain.folder, None);
        assert!(plain.labels.is_empty());
        let wren = describe(b"X-Wren-Folder: spam\nX-Wren-Flags: starred\nX-Wren-Labels: Bills, \"Work, 2024\"\n\nx");
        assert!(!wren.seen && wren.flagged && !wren.important);
        assert_eq!(wren.folder.as_deref(), Some("spam"));
        assert_eq!(wren.labels, vec!["Bills", "Work, 2024"]);
        assert_eq!(describe(b"X-Wren-Folder: elsewhere\n\nx").folder.as_deref(), Some("archive"));
        assert!(describe(b"X-Wren-Folder: drafts\n\nx").skipped);
        assert_eq!(split_labels("Inbox,\"Work, 2024\""), vec!["Inbox", "Work, 2024"]);
    }

    #[test]
    fn crlf_headers_are_read() {
        // Google Takeout writes CRLF line ends; each header is its own line.
        let m = describe(b"X-Gmail-Labels: Inbox,Unread,Bills\r\nDate: Tue, 3 Nov 2026 10:00:00 +0000\r\n\r\nx");
        assert_eq!(m.folder.as_deref(), Some("inbox"));
        assert_eq!(m.labels, vec!["Bills"]);
        assert!(!m.seen);
        assert_eq!(m.received_at, Some(1_793_700_000));
    }

    #[test]
    fn folded_lines_join_the_header_above() {
        let h = headers(b"Received: one\nX-Gmail-Labels: Inbox,\n Work\nReceived: two\n three\n\nbody");
        assert_eq!(h["x-gmail-labels"], "Inbox, Work");
        assert_eq!(h["received"], "one");
    }

    #[test]
    fn dates() {
        assert_eq!(parse_date("Tue, 3 Nov 2026 10:00:00 +0000 (UTC)"), Some(1_793_700_000));
        assert_eq!(parse_date("3 Nov 2026 05:00:00 -0500"), Some(1_793_700_000));
        assert_eq!(parse_date("Tue, 3 Nov 2026 02:00:00 PST"), Some(1_793_700_000));
        assert_eq!(parse_date("not a date"), None);
        assert_eq!(parse_date(""), None);
        assert_eq!(asctime(0), "Thu Jan  1 00:00:00 1970");
        assert_eq!(asctime(-1), "Wed Dec 31 23:59:59 1969");
        assert_eq!(asctime(951_782_400), "Tue Feb 29 00:00:00 2000");
    }

    #[test]
    fn wren_headers_replace_earlier_ones() {
        let raw = b"X-Wren-Folder: inbox\nX-Wren-Labels: Old,\n Older\nSubject: hi\n\nX-Wren-Folder: in the body\n";
        let out = with_wren_headers(raw, "archive", true, false, true, &["Bills".into(), "Work, 2024".into()]);
        assert_eq!(
            String::from_utf8(out).unwrap(),
            "X-Wren-Folder: archive\nX-Wren-Flags: seen important\nX-Wren-Labels: Bills, \"Work, 2024\"\nSubject: hi\n\nX-Wren-Folder: in the body\n"
        );
        let untouched = b"Subject: hi\r\n\r\nbody";
        assert_eq!(without_wren_headers(untouched), untouched.to_vec());
    }

    #[test]
    fn files_are_read_without_loading_them() {
        let dir = std::env::temp_dir().join(format!("wren-engine-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("test.mbox");
        let mut file = entry(b"Subject: a\n\nx\n", "a@b", 0);
        file.extend(entry(b"Subject: b\n\ny\n", "a@b", 0));
        std::fs::write(&path, &file).unwrap();
        let found = mbox_ranges_in_file(path.to_string_lossy().into()).unwrap();
        assert_eq!(found, ranges(&file));
        assert_eq!(found.len(), 2);
        std::fs::write(&path, b"").unwrap();
        assert_eq!(mbox_ranges_in_file(path.to_string_lossy().into()).unwrap(), vec![]);
        assert!(mbox_ranges_in_file(dir.join("missing").to_string_lossy().into()).is_err());
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
