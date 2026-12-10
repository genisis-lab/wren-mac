//! How Wren reads a search, in one place for every app: the Mac app reaches it through `wren-engine` (UniFFI),
//! and the web's server (genisis-lab/mail, `src/server/mail/search.ts`) through WebAssembly (`wasm` below).
//! Each side then turns the terms into what it searches with: a JMAP filter on the Mac, SQL on the server.
//!
//! A search is words, `key:value` pairs and "words in quotes", each maybe with a leading `-` to leave out what
//! matches, as Gmail reads them. Only the first 24 count, so a search stays well under the server's limit of
//! query parameters.
//!
//! No dependencies, so the WebAssembly stays small.

/// How many words of a search count; the rest are left out, as Gmail does with a long search.
pub const MAX_TOKENS: usize = 24;

/// One word of a search as typed, before it's read.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Token {
    /// The key before the colon, lowercase; none for a plain word.
    pub key: Option<String>,
    /// The word, or what was in the quotes (without them).
    pub value: String,
    /// It began with `-`: leave out what matches.
    pub negate: bool,
    /// The whole word as typed, `-` and key included.
    pub typed: String,
}

/// What a word of a search asks for.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Term {
    /// Words to find in the message; a `key:value` with a key Wren doesn't know is searched as "key value".
    Text(String),
    From(String),
    /// Any recipient: To, Cc or Bcc.
    To(String),
    Cc(String),
    Bcc(String),
    Subject(String),
    DeliveredTo(String),
    /// An attachment's file name.
    Filename(String),
    /// A label, by its name.
    Label(String),
    /// An inbox tab: primary, updates or promotions (social and forums are read as updates).
    Category(String),
    HasAttachment,
    /// In any label.
    HasLabels,
    /// Shipping mail.
    HasPackage,
    Unread,
    Read,
    Starred,
    Important,
    Snoozed,
    /// In a folder, by the web's name: inbox, sent, drafts, archive, spam or trash.
    In(String),
    /// in:anywhere or in:all: every folder, Spam and Trash included.
    Anywhere,
    /// Received before this time (milliseconds since 1970, UTC).
    Before(i64),
    /// Received at this time or after it.
    After(i64),
    /// Bigger than this many bytes.
    Larger(i64),
    /// Smaller than this many bytes.
    Smaller(i64),
}

/// A word of a search, read.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Part {
    pub term: Term,
    pub negate: bool,
    /// The word as typed, to say so when an app can't search by it.
    pub typed: String,
}

/// The folders in:… names.
pub const FOLDERS: [&str; 6] = ["inbox", "sent", "drafts", "archive", "spam", "trash"];

/// JavaScript's `\s` (what the web's tokenizer split on), so both read the same words.
fn is_space(c: char) -> bool {
    matches!(
        c,
        '\t' | '\n' | '\u{0B}' | '\u{0C}' | '\r' | ' ' | '\u{A0}' | '\u{1680}' | '\u{2000}'
            ..='\u{200A}' | '\u{2028}' | '\u{2029}' | '\u{202F}' | '\u{205F}' | '\u{3000}' | '\u{FEFF}'
    )
}

/// A value at `at`: "words in quotes" when there's a closing quote, else everything up to the next space.
/// Returns the value and where it ends.
fn value_at(text: &str, at: usize) -> Option<(String, usize)> {
    let rest = &text[at..];
    let first = rest.chars().next()?;
    if is_space(first) {
        return None;
    }
    if first == '"' {
        if let Some(close) = rest[1..].find('"') {
            return Some((rest[1..1 + close].to_string(), at + close + 2));
        }
    }
    let len = rest.find(is_space).unwrap_or(rest.len());
    Some((rest[..len].to_string(), at + len))
}

/// A word without its `-`: maybe a key (letters and `_`, then `:`), then its value. A key with nothing after it
/// is read as a plain word instead.
fn word_at(text: &str, at: usize) -> Option<(Option<String>, String, usize)> {
    let rest = &text[at..];
    let letters = rest.find(|c: char| !(c.is_ascii_alphabetic() || c == '_')).unwrap_or(rest.len());
    if letters > 0 && rest[letters..].starts_with(':') {
        if let Some((value, end)) = value_at(text, at + letters + 1) {
            return Some((Some(rest[..letters].to_ascii_lowercase()), value, end));
        }
    }
    let (value, end) = value_at(text, at)?;
    Some((None, value, end))
}

/// The words of a search, as typed (Gmail's tokenizer, and the one the web and the Mac used before this).
pub fn tokens(text: &str) -> Vec<Token> {
    let mut out = Vec::new();
    let mut at = 0;
    while at < text.len() {
        let Some(c) = text[at..].chars().next() else { break };
        if is_space(c) {
            at += c.len_utf8();
            continue;
        }
        // A leading "-" counts only when a word follows it; "-" alone is a word of its own.
        let (negate, found) = match (c == '-').then(|| word_at(text, at + 1)).flatten() {
            Some(found) => (true, found),
            None => match word_at(text, at) {
                Some(found) => (false, found),
                None => break,
            },
        };
        let (key, value, end) = found;
        let typed = text[at..end].to_string();
        at = end;
        if value.is_empty() && key.is_none() {
            continue;
        }
        out.push(Token { key, value, negate, typed });
    }
    out
}

/// A search read into terms. `now` (milliseconds since 1970) is what older_than: and newer_than: count back
/// from. Words that ask for nothing Wren knows (is:sparkly, in:nowhere, a date that isn't one) are left out.
pub fn parse(text: &str, now: i64) -> Vec<Part> {
    tokens(text)
        .into_iter()
        .take(MAX_TOKENS)
        .filter_map(|token| {
            let term = term(&token, now)?;
            Some(Part { term, negate: token.negate, typed: token.typed })
        })
        .collect()
}

fn term(token: &Token, now: i64) -> Option<Term> {
    let value = token.value.clone();
    let lower = token.value.to_lowercase();
    let Some(key) = token.key.as_deref() else {
        return text(value);
    };
    Some(match key {
        "from" => Term::From(value),
        "to" => Term::To(value),
        "cc" => Term::Cc(value),
        "bcc" => Term::Bcc(value),
        "subject" => Term::Subject(value),
        "deliveredto" => Term::DeliveredTo(value),
        "filename" => Term::Filename(value),
        "label" => Term::Label(value),
        "category" => {
            Term::Category(if lower == "social" || lower == "forums" { "updates".to_string() } else { lower })
        }
        "has" => match lower.as_str() {
            "attachment" | "attachments" => Term::HasAttachment,
            "label" | "labels" | "userlabel" | "userlabels" => Term::HasLabels,
            "package" | "packages" | "tracking" => Term::HasPackage,
            _ => return None,
        },
        "is" => match lower.as_str() {
            "unread" => Term::Unread,
            "read" => Term::Read,
            "starred" => Term::Starred,
            "important" => Term::Important,
            "snoozed" => Term::Snoozed,
            _ => return None,
        },
        "in" => match lower.as_str() {
            "anywhere" | "all" => Term::Anywhere,
            name if FOLDERS.contains(&name) => Term::In(lower),
            _ => return None,
        },
        "before" => Term::Before(date(&value)?),
        "after" => Term::After(date(&value)?),
        "older_than" => Term::Before(back(now, span(&value)?)),
        "newer_than" => Term::After(back(now, span(&value)?)),
        "larger" => Term::Larger(size(&value)?),
        "smaller" => Term::Smaller(size(&value)?),
        _ => return text(format_key(key, &value)),
    })
}

fn format_key(key: &str, value: &str) -> String {
    let mut text = String::with_capacity(key.len() + 1 + value.len());
    text.push_str(key);
    text.push(' ');
    text.push_str(value);
    text
}

fn text(text: String) -> Option<Term> {
    (!text.trim_matches(is_space).is_empty()).then_some(Term::Text(text))
}

/// `now` less a span, never before 1970 (so a huge span still makes a date every server can read).
fn back(now: i64, span: i64) -> i64 {
    now.saturating_sub(span).max(0)
}

const DAY: i64 = 86_400_000;

/// Days from 1970-01-01 to a date, or none when there's no such day.
fn days(year: i64, month: i64, day: i64) -> Option<i64> {
    let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0);
    let length = match month {
        1 | 3 | 5 | 7 | 8 | 10 | 12 => 31,
        4 | 6 | 9 | 11 => 30,
        2 if leap => 29,
        2 => 28,
        _ => return None,
    };
    if day < 1 || day > length {
        return None;
    }
    // Howard Hinnant's days_from_civil.
    let y = if month <= 2 { year - 1 } else { year };
    let era = y.div_euclid(400);
    let yoe = y - era * 400;
    let mp = (month + 9) % 12;
    let doy = (153 * mp + 2) / 5 + day - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    Some(era * 146_097 + doe - 719_468)
}

/// Parses `count` digits at the start of `s` (between `min` and `max` of them); returns the number and the rest.
fn digits(s: &str, min: usize, max: usize) -> Option<(i64, &str)> {
    let len = s.bytes().take(max).take_while(u8::is_ascii_digit).count();
    if len < min {
        return None;
    }
    let mut n = 0i64;
    for b in s[..len].bytes() {
        n = n * 10 + i64::from(b - b'0');
    }
    Some((n, &s[len..]))
}

/// A day or a time, in milliseconds since 1970 (UTC): 2026/11/05 or 2026-11-05 (midnight UTC), 11/05/2026 (as
/// Gmail reads it), or an ISO 8601 time such as 2026-11-05T09:30:00Z (UTC when it gives no zone).
pub fn date(text: &str) -> Option<i64> {
    // 2026/11/05, 2026-11-05 (either separator, as before on both).
    if let Some((year, rest)) = digits(text, 4, 4) {
        if let Some(rest) = rest.strip_prefix(['/', '-']) {
            if let Some((month, rest)) = digits(rest, 1, 2) {
                if let Some(rest) = rest.strip_prefix(['/', '-']) {
                    if let Some((day, rest)) = digits(rest, 1, 2) {
                        let midnight = days(year, month, day)? * DAY;
                        if rest.is_empty() {
                            return Some(midnight);
                        }
                        return time(midnight, rest);
                    }
                }
            }
        }
        return None;
    }
    // 11/05/2026.
    let (month, rest) = digits(text, 1, 2)?;
    let (day, rest) = digits(rest.strip_prefix('/')?, 1, 2)?;
    let (year, rest) = digits(rest.strip_prefix('/')?, 4, 4)?;
    rest.is_empty().then_some(())?;
    Some(days(year, month, day)? * DAY)
}

/// The time after a date (T09:30, T09:30:15.250Z, T09:30:15+02:00).
fn time(midnight: i64, text: &str) -> Option<i64> {
    let rest = text.strip_prefix(['T', 't'])?;
    let (hour, rest) = digits(rest, 2, 2)?;
    let (minute, mut rest) = digits(rest.strip_prefix(':')?, 2, 2)?;
    let (mut second, mut millis) = (0, 0);
    if let Some(after) = rest.strip_prefix(':') {
        let (s, after) = digits(after, 2, 2)?;
        second = s;
        rest = after;
        if let Some(after) = rest.strip_prefix(['.', ',']) {
            let len = after.bytes().take_while(u8::is_ascii_digit).count();
            if len == 0 {
                return None;
            }
            let (ms, _) = digits(&after[..len.min(3)], 1, 3)?;
            millis = ms * [100, 10, 1][len.min(3) - 1];
            rest = &after[len..];
        }
    }
    if hour > 23 || minute > 59 || second > 60 {
        return None;
    }
    let offset = match rest {
        "" | "Z" | "z" => 0,
        _ => {
            let sign = match rest.as_bytes()[0] {
                b'+' => 1,
                b'-' => -1,
                _ => return None,
            };
            let (h, after) = digits(&rest[1..], 2, 2)?;
            let after = after.strip_prefix(':').unwrap_or(after);
            let (m, after) = digits(after, 2, 2)?;
            if !after.is_empty() || h > 23 || m > 59 {
                return None;
            }
            sign * (h * 60 + m) * 60_000
        }
    };
    Some(midnight + ((hour * 60 + minute) * 60 + second) * 1000 + millis - offset)
}

/// A span back from now, in milliseconds: 3d, 2m or 1y (days, 30-day months and 365-day years), with at most nine
/// digits.
pub fn span(text: &str) -> Option<i64> {
    let (n, unit) = digits(text, 1, 9)?;
    let days = match unit {
        "d" | "D" => 1,
        "m" | "M" => 30,
        "y" | "Y" => 365,
        _ => return None,
    };
    Some(n.saturating_mul(days).saturating_mul(DAY))
}

/// A size in bytes: 500k, 2.5M, 1GB or a number of bytes, in 1024s. At most twelve digits, six after the point,
/// and a petabyte, which no message comes near.
pub fn size(text: &str) -> Option<i64> {
    let (whole, rest) = digits(text, 1, 12)?;
    let (fraction, places, rest) = match rest.strip_prefix('.') {
        Some(after) => {
            let (fraction, rest) = digits(after, 1, 6)?;
            (fraction, (after.len() - rest.len()) as u32, rest)
        }
        None => (0, 0, rest),
    };
    let mut chars = rest.chars();
    let mut unit = chars.next();
    let multiplier: i128 = match unit.map(|c| c.to_ascii_lowercase()) {
        Some('k') => 1 << 10,
        Some('m') => 1 << 20,
        Some('g') => 1 << 30,
        _ => 1,
    };
    if multiplier != 1 {
        unit = chars.next();
    }
    if matches!(unit, Some('b' | 'B')) {
        unit = chars.next();
    }
    if unit.is_some() {
        return None;
    }
    // Exactly, then rounded half up: whole.fraction × multiplier.
    let scale = 10i128.pow(places);
    let scaled = (i128::from(whole) * scale + i128::from(fraction)) * multiplier;
    let bytes = (scaled + scale / 2) / scale;
    Some(bytes.min(1_000_000_000_000_000) as i64)
}

/// The terms as JSON, for the web: `[{"kind":"from","value":"ada","negate":false,"typed":"from:ada"}, …]`. Kinds
/// are the terms' names in camelCase; dates and sizes are in `number`.
pub fn parts_json(parts: &[Part]) -> String {
    let mut out = String::from("[");
    for (i, part) in parts.iter().enumerate() {
        if i > 0 {
            out.push(',');
        }
        let (kind, value, number): (&str, Option<&str>, Option<i64>) = match &part.term {
            Term::Text(v) => ("text", Some(v), None),
            Term::From(v) => ("from", Some(v), None),
            Term::To(v) => ("to", Some(v), None),
            Term::Cc(v) => ("cc", Some(v), None),
            Term::Bcc(v) => ("bcc", Some(v), None),
            Term::Subject(v) => ("subject", Some(v), None),
            Term::DeliveredTo(v) => ("deliveredTo", Some(v), None),
            Term::Filename(v) => ("filename", Some(v), None),
            Term::Label(v) => ("label", Some(v), None),
            Term::Category(v) => ("category", Some(v), None),
            Term::HasAttachment => ("hasAttachment", None, None),
            Term::HasLabels => ("hasLabels", None, None),
            Term::HasPackage => ("hasPackage", None, None),
            Term::Unread => ("unread", None, None),
            Term::Read => ("read", None, None),
            Term::Starred => ("starred", None, None),
            Term::Important => ("important", None, None),
            Term::Snoozed => ("snoozed", None, None),
            Term::In(v) => ("in", Some(v), None),
            Term::Anywhere => ("anywhere", None, None),
            Term::Before(n) => ("before", None, Some(*n)),
            Term::After(n) => ("after", None, Some(*n)),
            Term::Larger(n) => ("larger", None, Some(*n)),
            Term::Smaller(n) => ("smaller", None, Some(*n)),
        };
        out.push_str("{\"kind\":\"");
        out.push_str(kind);
        out.push('"');
        if let Some(value) = value {
            out.push_str(",\"value\":");
            json_string(&mut out, value);
        }
        if let Some(number) = number {
            out.push_str(",\"number\":");
            json_number(&mut out, number);
        }
        out.push_str(",\"negate\":");
        out.push_str(if part.negate { "true" } else { "false" });
        out.push_str(",\"typed\":");
        json_string(&mut out, &part.typed);
        out.push('}');
    }
    out.push(']');
    out
}

/// The words as typed, as JSON, for the web: `[{"key":"from","value":"ada","negate":false,"typed":"from:ada"}, …]`.
pub fn tokens_json(tokens: &[Token]) -> String {
    let mut out = String::from("[");
    for (i, token) in tokens.iter().enumerate() {
        if i > 0 {
            out.push(',');
        }
        out.push_str("{\"key\":");
        match &token.key {
            Some(key) => json_string(&mut out, key),
            None => out.push_str("null"),
        }
        out.push_str(",\"value\":");
        json_string(&mut out, &token.value);
        out.push_str(",\"negate\":");
        out.push_str(if token.negate { "true" } else { "false" });
        out.push_str(",\"typed\":");
        json_string(&mut out, &token.typed);
        out.push('}');
    }
    out.push(']');
    out
}

fn json_number(out: &mut String, mut n: i64) {
    if n < 0 {
        out.push('-');
        n = -n;
    }
    let mut buf = [0u8; 20];
    let mut at = buf.len();
    loop {
        at -= 1;
        buf[at] = b'0' + (n % 10) as u8;
        n /= 10;
        if n == 0 {
            break;
        }
    }
    for b in &buf[at..] {
        out.push(*b as char);
    }
}

fn json_string(out: &mut String, s: &str) {
    const HEX: &[u8; 16] = b"0123456789abcdef";
    out.push('"');
    for c in s.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            // Control characters, and the two that JavaScript once couldn't have in a string.
            c if (c as u32) < 0x20 || c == '\u{2028}' || c == '\u{2029}' => {
                let n = c as u32;
                out.push_str("\\u");
                for shift in [12, 8, 4, 0] {
                    out.push(HEX[((n >> shift) & 0xF) as usize] as char);
                }
            }
            c => out.push(c),
        }
    }
    out.push('"');
}

/// The WebAssembly the web's server loads (genisis-lab/mail, `src/server/mail/wren-search.wasm`). JavaScript
/// writes the search as UTF-8 into memory from `wren_alloc`, calls `wren_search_parse` or `wren_search_tokens`
/// (which free it), and reads `wren_out_len()` bytes of JSON at the pointer returned.
#[cfg(target_arch = "wasm32")]
mod wasm {
    use std::cell::RefCell;

    thread_local! {
        static OUT: RefCell<Vec<u8>> = const { RefCell::new(Vec::new()) };
    }

    #[no_mangle]
    pub extern "C" fn wren_alloc(len: usize) -> *mut u8 {
        let mut buf = Vec::<u8>::with_capacity(len.max(1));
        let ptr = buf.as_mut_ptr();
        std::mem::forget(buf);
        ptr
    }

    /// Takes back what `wren_alloc` gave; reads it as text (invalid UTF-8 is replaced).
    unsafe fn take(ptr: *mut u8, len: usize) -> String {
        let bytes = Vec::from_raw_parts(ptr, len, len.max(1));
        String::from_utf8(bytes).unwrap_or_else(|e| String::from_utf8_lossy(e.as_bytes()).into_owned())
    }

    fn put(json: String) -> *const u8 {
        OUT.with(|out| {
            let mut out = out.borrow_mut();
            *out = json.into_bytes();
            out.as_ptr()
        })
    }

    /// # Safety
    /// `ptr` and `len` must be what `wren_alloc` gave, filled; it's freed here.
    #[no_mangle]
    pub unsafe extern "C" fn wren_search_parse(ptr: *mut u8, len: usize, now: f64) -> *const u8 {
        let text = take(ptr, len);
        put(super::parts_json(&super::parse(&text, now as i64)))
    }

    /// # Safety
    /// As `wren_search_parse`.
    #[no_mangle]
    pub unsafe extern "C" fn wren_search_tokens(ptr: *mut u8, len: usize) -> *const u8 {
        let text = take(ptr, len);
        put(super::tokens_json(&super::tokens(&text)))
    }

    /// How many bytes the last answer is.
    #[no_mangle]
    pub extern "C" fn wren_out_len() -> usize {
        OUT.with(|out| out.borrow().len())
    }
}

#[cfg(test)]
mod tests;
