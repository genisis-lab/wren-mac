//! How a search is read (`from:ada is:unread "Q3 plan"`), for Swift: the `wren-search` crate (engine/search),
//! which the web's server runs as WebAssembly, so a search means the same in both. WrenKit's `SearchQuery` turns
//! the terms into a JMAP filter, and the offline store (`store`) searches its own copy of the mail with them.

/// A word of a search as typed.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SearchToken {
    /// The key before the colon, lowercase; none for a plain word.
    pub key: Option<String>,
    /// The word, or what was in the quotes.
    pub value: String,
    /// It began with "-": leave out what matches.
    pub negate: bool,
    /// The whole word as typed.
    pub typed: String,
}

/// What a word of a search asks for.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum SearchTerm {
    /// Words to find; a `key:value` with a key Wren doesn't know is searched as "key value".
    Text {
        value: String,
    },
    From {
        value: String,
    },
    /// Any recipient: To, Cc or Bcc.
    To {
        value: String,
    },
    Cc {
        value: String,
    },
    Bcc {
        value: String,
    },
    Subject {
        value: String,
    },
    DeliveredTo {
        value: String,
    },
    Filename {
        value: String,
    },
    /// A label, by name.
    Label {
        name: String,
    },
    /// An inbox tab: primary, updates or promotions.
    Category {
        name: String,
    },
    HasAttachment,
    HasLabels,
    HasPackage,
    Unread,
    Read,
    Starred,
    Important,
    Snoozed,
    /// in:…, by the web's name: inbox, sent, drafts, archive, spam or trash.
    Folder {
        name: String,
    },
    /// in:anywhere: Spam and Trash too.
    Anywhere,
    /// Received before this time (milliseconds since 1970).
    Before {
        ms: i64,
    },
    /// Received at this time or after.
    After {
        ms: i64,
    },
    /// Bigger than this many bytes.
    Larger {
        bytes: i64,
    },
    /// Smaller than this many bytes.
    Smaller {
        bytes: i64,
    },
}

/// A word of a search, read.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SearchPart {
    pub term: SearchTerm,
    pub negate: bool,
    /// As typed, to say so when it can't be searched by.
    pub typed: String,
}

impl From<wren_search::Term> for SearchTerm {
    fn from(term: wren_search::Term) -> Self {
        use wren_search::Term as T;
        match term {
            T::Text(value) => SearchTerm::Text { value },
            T::From(value) => SearchTerm::From { value },
            T::To(value) => SearchTerm::To { value },
            T::Cc(value) => SearchTerm::Cc { value },
            T::Bcc(value) => SearchTerm::Bcc { value },
            T::Subject(value) => SearchTerm::Subject { value },
            T::DeliveredTo(value) => SearchTerm::DeliveredTo { value },
            T::Filename(value) => SearchTerm::Filename { value },
            T::Label(name) => SearchTerm::Label { name },
            T::Category(name) => SearchTerm::Category { name },
            T::HasAttachment => SearchTerm::HasAttachment,
            T::HasLabels => SearchTerm::HasLabels,
            T::HasPackage => SearchTerm::HasPackage,
            T::Unread => SearchTerm::Unread,
            T::Read => SearchTerm::Read,
            T::Starred => SearchTerm::Starred,
            T::Important => SearchTerm::Important,
            T::Snoozed => SearchTerm::Snoozed,
            T::In(name) => SearchTerm::Folder { name },
            T::Anywhere => SearchTerm::Anywhere,
            T::Before(ms) => SearchTerm::Before { ms },
            T::After(ms) => SearchTerm::After { ms },
            T::Larger(bytes) => SearchTerm::Larger { bytes },
            T::Smaller(bytes) => SearchTerm::Smaller { bytes },
        }
    }
}

/// The words of a search, as typed.
#[uniffi::export]
pub fn search_tokens(text: String) -> Vec<SearchToken> {
    wren_search::tokens(&text)
        .into_iter()
        .map(|t| SearchToken { key: t.key, value: t.value, negate: t.negate, typed: t.typed })
        .collect()
}

/// A search read into terms (only the first 24 words count). `now_ms` is what older_than: and newer_than: count
/// back from.
#[uniffi::export]
pub fn search_parse(text: String, now_ms: i64) -> Vec<SearchPart> {
    parse(&text, now_ms)
}

pub(crate) fn parse(text: &str, now_ms: i64) -> Vec<SearchPart> {
    wren_search::parse(text, now_ms)
        .into_iter()
        .map(|p| SearchPart { term: p.term.into(), negate: p.negate, typed: p.typed })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn swift_sees_the_shared_parser() {
        assert_eq!(
            search_parse("-in:Spam from:ada".into(), 0),
            vec![
                SearchPart { term: SearchTerm::Folder { name: "spam".into() }, negate: true, typed: "-in:Spam".into() },
                SearchPart { term: SearchTerm::From { value: "ada".into() }, negate: false, typed: "from:ada".into() },
            ]
        );
        assert_eq!(search_tokens("x".into())[0].typed, "x");
    }
}
