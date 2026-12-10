//! The cases of the Mac's SearchQueryTests and the web's search tests, plus what both tokenizers did with odd input.

use super::*;

/// 2027-01-15 08:00 UTC, as in the Mac's tests.
const NOW: i64 = 1_800_000_000_000;

fn token(key: Option<&str>, value: &str, negate: bool, typed: &str) -> Token {
    Token { key: key.map(str::to_string), value: value.to_string(), negate, typed: typed.to_string() }
}

fn terms(text: &str) -> Vec<(Term, bool)> {
    parse(text, NOW).into_iter().map(|p| (p.term, p.negate)).collect()
}

fn at(text: &str) -> i64 {
    // An ISO time, read the slow and obvious way, to check `date` against.
    date(text).unwrap()
}

#[test]
fn tokens_as_the_web_read_them() {
    assert_eq!(
        tokens("from:alice \"big deal\" -spam has:attachment"),
        vec![
            token(Some("from"), "alice", false, "from:alice"),
            token(None, "big deal", false, "\"big deal\""),
            token(None, "spam", true, "-spam"),
            token(Some("has"), "attachment", false, "has:attachment"),
        ]
    );
    // Keys are any case, read lowercase; a key with nothing after it is a plain word.
    assert_eq!(tokens("Subject:\"Q3 plan\""), vec![token(Some("subject"), "Q3 plan", false, "Subject:\"Q3 plan\"")]);
    assert_eq!(tokens("from:"), vec![token(None, "from:", false, "from:")]);
    assert_eq!(tokens("from: ada"), vec![token(None, "from:", false, "from:"), token(None, "ada", false, "ada")]);
    // A quote with no end is part of the word.
    assert_eq!(
        tokens("\"open ended"),
        vec![token(None, "\"open", false, "\"open"), token(None, "ended", false, "ended")]
    );
    // "-" alone, and "--x".
    assert_eq!(tokens("- --x"), vec![token(None, "-", false, "-"), token(None, "-x", true, "--x")]);
    // Empty quotes are nothing, but an empty value after a key is kept.
    assert_eq!(tokens("\"\" from:\"\""), vec![token(Some("from"), "", false, "from:\"\"")]);
    // Keys are letters and "_" only; anything else is part of a plain word.
    assert_eq!(
        tokens("older_than:3d x-y:z 3d:x"),
        vec![
            token(Some("older_than"), "3d", false, "older_than:3d"),
            token(None, "x-y:z", false, "x-y:z"),
            token(None, "3d:x", false, "3d:x"),
        ]
    );
    // JavaScript's spaces, no-break space included; Unicode words stay whole.
    assert_eq!(
        tokens("café\u{A0}naïve\u{3000}東京"),
        vec![
            token(None, "café", false, "café"),
            token(None, "naïve", false, "naïve"),
            token(None, "東京", false, "東京"),
        ]
    );
    assert!(tokens("  \t\n ").is_empty());
}

#[test]
fn plain_words_and_phrases() {
    assert_eq!(
        terms("quarterly report"),
        vec![(Term::Text("quarterly".into()), false), (Term::Text("report".into()), false)]
    );
    assert_eq!(terms("\"Ada Lovelace\""), vec![(Term::Text("Ada Lovelace".into()), false)]);
    assert_eq!(terms("\"   \""), vec![]);
    assert_eq!(terms("-lunch"), vec![(Term::Text("lunch".into()), true)]);
    // A key Wren doesn't know is searched as words.
    assert_eq!(terms("foo:bar"), vec![(Term::Text("foo bar".into()), false)]);
}

#[test]
fn people_and_subjects() {
    assert_eq!(
        terms("from:ada to:grace@navy.mil cc:bob bcc:eve subject:\"Q3 plan\" -from:\"Bob Smith\""),
        vec![
            (Term::From("ada".into()), false),
            (Term::To("grace@navy.mil".into()), false),
            (Term::Cc("bob".into()), false),
            (Term::Bcc("eve".into()), false),
            (Term::Subject("Q3 plan".into()), false),
            (Term::From("Bob Smith".into()), true),
        ]
    );
    assert_eq!(
        terms("deliveredto:me@example.com filename:pdf label:\"Travel plans\""),
        vec![
            (Term::DeliveredTo("me@example.com".into()), false),
            (Term::Filename("pdf".into()), false),
            (Term::Label("Travel plans".into()), false),
        ]
    );
}

#[test]
fn categories_as_the_web_names_them() {
    assert_eq!(
        terms("category:Promotions category:social category:forums"),
        vec![
            (Term::Category("promotions".into()), false),
            (Term::Category("updates".into()), false),
            (Term::Category("updates".into()), false),
        ]
    );
}

#[test]
fn has_is_and_in() {
    assert_eq!(
        terms("has:Attachments -has:attachment has:userlabels has:label has:tracking has:drive"),
        vec![
            (Term::HasAttachment, false),
            (Term::HasAttachment, true),
            (Term::HasLabels, false),
            (Term::HasLabels, false),
            (Term::HasPackage, false),
        ]
    );
    assert_eq!(
        terms("is:unread is:READ is:starred is:important is:snoozed is:sparkly"),
        vec![
            (Term::Unread, false),
            (Term::Read, false),
            (Term::Starred, false),
            (Term::Important, false),
            (Term::Snoozed, false),
        ]
    );
    assert_eq!(
        terms("in:Spam -in:trash in:anywhere in:all in:nowhere"),
        vec![
            (Term::In("spam".into()), false),
            (Term::In("trash".into()), true),
            (Term::Anywhere, false),
            (Term::Anywhere, false),
        ]
    );
}

#[test]
fn days() {
    assert_eq!(terms("before:2026/11/05"), vec![(Term::Before(at("2026-11-05T00:00:00Z")), false)]);
    assert_eq!(terms("after:2026-1-5"), vec![(Term::After(at("2026-01-05T00:00:00Z")), false)]);
    assert_eq!(date("2026-11-05T00:00:00Z"), Some(1_793_836_800_000));
    assert_eq!(date("1970-01-01"), Some(0));
    assert_eq!(date("1969-12-31"), Some(-86_400_000));
    assert_eq!(date("2000-02-29"), Some(951_782_400_000));
    // As Gmail reads 11/05/2026: month first.
    assert_eq!(date("11/05/2026"), date("2026/11/05"));
    // Times, with and without a zone (none is UTC), and fractions of a second.
    assert_eq!(date("2026-11-05T09:30:00Z"), Some(1_793_836_800_000 + 34_200_000));
    assert_eq!(date("2026-11-05T09:30"), date("2026-11-05T09:30:00Z"));
    assert_eq!(date("2026-11-05T11:30:00+02:00"), date("2026-11-05T09:30:00Z"));
    assert_eq!(date("2026-11-05T04:30:00-0500"), date("2026-11-05T09:30:00Z"));
    assert_eq!(date("2026-11-05T09:30:00.25Z"), Some(date("2026-11-05T09:30:00Z").unwrap() + 250));
    assert_eq!(date("2026-11-05T09:30:00.123456Z"), Some(date("2026-11-05T09:30:00Z").unwrap() + 123));
    // Not days.
    for text in [
        "someday",
        "2026/02/30",
        "2026/13/01",
        "2026-11",
        "26/11/05",
        "2026/11/05x",
        "11-05-2026",
        "2026-11-05T25:00",
        "2026-11-05T09:30Q",
        "",
    ] {
        assert_eq!(date(text), None, "{text}");
    }
    assert_eq!(terms("before:someday"), vec![]);
}

#[test]
fn spans_back_from_now() {
    assert_eq!(terms("newer_than:7d"), vec![(Term::After(at("2027-01-08T08:00:00Z")), false)]);
    assert_eq!(terms("older_than:2m"), vec![(Term::Before(at("2026-11-16T08:00:00Z")), false)]);
    assert_eq!(terms("older_than:1Y"), vec![(Term::Before(at("2026-01-15T08:00:00Z")), false)]);
    // Never before 1970.
    assert_eq!(terms("newer_than:999999999y"), vec![(Term::After(0), false)]);
    for text in ["newer_than:1.5d", "newer_than:+3d", "newer_than:3w", "newer_than:d", "newer_than:1234567890d"] {
        assert_eq!(terms(text), vec![], "{text}");
    }
}

#[test]
fn sizes_in_1024s() {
    assert_eq!(size("1M"), Some(1_048_576));
    assert_eq!(size("500kb"), Some(512_000));
    assert_eq!(size("2.5k"), Some(2560));
    assert_eq!(size("1024"), Some(1024));
    assert_eq!(size("1GB"), Some(1 << 30));
    assert_eq!(size("12b"), Some(12));
    assert_eq!(size("0.0005k"), Some(1));
    assert_eq!(size("999999999999g"), Some(1_000_000_000_000_000));
    for text in ["inf", "0x10", "1e9", "1.", ".5k", "1kk", "1bb", "1tb", "1234567890123", "1.1234567", "-1", ""] {
        assert_eq!(size(text), None, "{text}");
    }
    assert_eq!(
        terms("larger:1M smaller:500kb"),
        vec![(Term::Larger(1_048_576), false), (Term::Smaller(512_000), false)]
    );
}

#[test]
fn only_the_first_24_words_count() {
    let text: Vec<String> = (1..=30).map(|n| format!("to:p{n}@example.com")).collect();
    let parts = parse(&text.join(" "), NOW);
    assert_eq!(parts.len(), 24);
    assert_eq!(parts[23].typed, "to:p24@example.com");
    // Words that ask for nothing still count toward the 24.
    let text = format!("{} lunch", "is:sparkly ".repeat(24));
    assert!(parse(&text, NOW).is_empty());
}

#[test]
fn json_for_the_web() {
    let parts = parse("from:\"Ada \\\"A\\\" L\" -larger:1k in:inbox has:attachment", NOW);
    assert_eq!(
        parts_json(&parts),
        r#"[{"kind":"from","value":"Ada \\","negate":false,"typed":"from:\"Ada \\\""},{"kind":"text","value":"A\\\"","negate":false,"typed":"A\\\""},{"kind":"text","value":"L\"","negate":false,"typed":"L\""},{"kind":"larger","number":1024,"negate":true,"typed":"-larger:1k"},{"kind":"in","value":"inbox","negate":false,"typed":"in:inbox"},{"kind":"hasAttachment","negate":false,"typed":"has:attachment"}]"#
    );
    assert_eq!(
        parts_json(&parse("before:1969-12-31", NOW)),
        r#"[{"kind":"before","number":-86400000,"negate":false,"typed":"before:1969-12-31"}]"#
    );
    assert_eq!(parts_json(&[]), "[]");
    let mut out = String::new();
    json_string(&mut out, "a\u{1}\u{2028}\n\té");
    assert_eq!(out, r#""a\u0001\u2028\n\té""#);
    assert_eq!(
        tokens_json(&tokens("-x from:y")),
        r#"[{"key":null,"value":"x","negate":true,"typed":"-x"},{"key":"from","value":"y","negate":false,"typed":"from:y"}]"#
    );
}
