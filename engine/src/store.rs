//! The offline store: one SQLite file for each sign-in, in place of the JSON files `MailCache` kept. It holds what
//! the app shows before the server answers (the sidebar, the last list of each mailbox, the conversations opened
//! most recently), an index of those lists for searching offline, and the queues of changes and messages waiting
//! for the connection (`sync`). WrenKit's `MailCache` and the app's queues wrap it, so their callers didn't change.
//!
//! The cache is a cache: when something can't be written, the app still works from the server, so those calls
//! don't fail. The queues hold the user's own changes, so theirs do.

use std::sync::{Arc, Mutex};

use rusqlite::{params, params_from_iter, Connection, OptionalExtension, Transaction};

use crate::search::{parse, SearchTerm};
use crate::EngineError;

/// Rows kept for offline search, across every account of a sign-in; the oldest go first.
const MAX_ROWS: i64 = 50_000;

/// A row of a mailbox's list, for searching offline: what the list shows of a conversation, and the row itself (as
/// WrenKit encoded it) to show when it's found.
#[derive(Debug, Clone, uniffi::Record)]
pub struct StoreRow {
    pub thread_id: String,
    /// When its newest message came (milliseconds since 1970).
    pub received_ms: Option<i64>,
    pub subject: String,
    /// Who it's from: names and addresses.
    pub sender: String,
    /// Who it went to: names and addresses.
    pub recipients: String,
    pub preview: String,
    pub mailbox_ids: Vec<String>,
    pub keywords: Vec<String>,
    pub has_attachment: bool,
    pub json: Vec<u8>,
}

/// A mailbox of the account searched, for in: and label:.
#[derive(Debug, Clone, uniffi::Record)]
pub struct StoreMailbox {
    pub id: String,
    pub name: String,
    pub role: Option<String>,
}

/// A search of what's kept, as the list would ask the server.
#[derive(Debug, Clone, uniffi::Record)]
pub struct StoreSearch {
    pub account: String,
    pub text: String,
    pub now_ms: i64,
    pub mailboxes: Vec<StoreMailbox>,
    /// The mailbox shown, or none to search all of the account's mail but `excluding`.
    pub mailbox: Option<String>,
    pub excluding: Vec<String>,
    pub unread_only: bool,
    pub limit: u32,
}

/// What a search of the store found, newest first.
#[derive(Debug, Clone, uniffi::Record)]
pub struct StoreFound {
    /// The rows, as they were saved.
    pub rows: Vec<Vec<u8>>,
    /// How many there are, past `limit` too.
    pub total: u64,
    /// What was typed that can't be searched offline (the lists kept don't have it), as typed.
    pub unsupported: Vec<String>,
}

/// One entry in a queue: its id, and itself (as the app encoded it).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct QueueItem {
    pub id: String,
    pub value: Vec<u8>,
}

/// A SQLite file. Closed by `close`, after which every call does nothing (a signed-out account's late requests
/// can't bring its mail back).
#[derive(uniffi::Object)]
pub struct Store {
    db: Mutex<Option<Connection>>,
}

const SCHEMA: &str = "
    PRAGMA journal_mode = WAL;
    PRAGMA synchronous = NORMAL;
    CREATE TABLE IF NOT EXISTS kv (
        key TEXT PRIMARY KEY,
        grp TEXT NOT NULL DEFAULT '',
        value BLOB NOT NULL,
        used INTEGER NOT NULL
    );
    CREATE INDEX IF NOT EXISTS kv_grp ON kv (grp, used);
    CREATE TABLE IF NOT EXISTS rows (
        id INTEGER PRIMARY KEY,
        account TEXT NOT NULL,
        thread TEXT NOT NULL,
        list TEXT NOT NULL,
        received INTEGER,
        attachment INTEGER NOT NULL,
        keywords TEXT NOT NULL,
        mailboxes TEXT NOT NULL,
        subject TEXT NOT NULL,
        sender TEXT NOT NULL,
        recipients TEXT NOT NULL,
        json BLOB NOT NULL,
        UNIQUE (account, thread)
    );
    CREATE INDEX IF NOT EXISTS rows_list ON rows (account, list);
    CREATE INDEX IF NOT EXISTS rows_received ON rows (account, received);
    CREATE VIRTUAL TABLE IF NOT EXISTS rows_text USING fts5 (
        subject, sender, recipients, preview, tokenize = 'unicode61 remove_diacritics 2'
    );
    CREATE TABLE IF NOT EXISTS queue (
        queue TEXT NOT NULL,
        position INTEGER NOT NULL,
        id TEXT NOT NULL,
        value BLOB NOT NULL,
        PRIMARY KEY (queue, id)
    );
";

impl Store {
    /// Runs `work` on the open database; none once closed or when it fails.
    fn with<T>(&self, work: impl FnOnce(&mut Connection) -> rusqlite::Result<T>) -> Option<T> {
        let mut db = self.db.lock().unwrap_or_else(|e| e.into_inner());
        work(db.as_mut()?).ok()
    }
}

/// Words with spaces around each, so one can be found with `instr(…, ' word ')`.
fn spaced(words: &[String]) -> String {
    let mut out = String::from(" ");
    for word in words {
        out.push_str(word);
        out.push(' ');
    }
    out
}

/// A term for FTS5, quoted so what's typed can't be read as its operators; a single word matches as a prefix.
fn fts_term(text: &str) -> Option<String> {
    let clean = text.replace('"', "\"\"");
    let clean = clean.trim();
    if clean.is_empty() {
        return None;
    }
    let prefix = if clean.contains(char::is_whitespace) { "" } else { "*" };
    Some(format!("\"{clean}\"{prefix}"))
}

/// `%text%` for LIKE, with LIKE's own characters escaped by `\`.
fn like(text: &str) -> String {
    let mut out = String::from("%");
    for c in text.chars() {
        if matches!(c, '\\' | '%' | '_') {
            out.push('\\');
        }
        out.push(c);
    }
    out.push('%');
    out
}

fn remove_row(tx: &Transaction, id: i64) -> rusqlite::Result<()> {
    tx.execute("DELETE FROM rows_text WHERE rowid = ?1", [id])?;
    tx.execute("DELETE FROM rows WHERE id = ?1", [id])?;
    Ok(())
}

#[uniffi::export]
impl Store {
    /// Opens the file at `path`, making it (and its folder) if needed.
    #[uniffi::constructor]
    pub fn open(path: String) -> Result<Arc<Store>, EngineError> {
        if let Some(folder) = std::path::Path::new(&path).parent() {
            std::fs::create_dir_all(folder)?;
        }
        let db = Connection::open(&path).map_err(sql)?;
        db.busy_timeout(std::time::Duration::from_secs(2)).map_err(sql)?;
        db.execute_batch(SCHEMA).map_err(sql)?;
        Ok(Arc::new(Store { db: Mutex::new(Some(db)) }))
    }

    /// Closes the file; nothing can be read or written through this store again.
    pub fn close(&self) {
        let mut db = self.db.lock().unwrap_or_else(|e| e.into_inner());
        *db = None;
    }

    pub fn get(&self, key: String) -> Option<Vec<u8>> {
        self.with(|db| db.query_row("SELECT value FROM kv WHERE key = ?1", [&key], |r| r.get(0)).optional()).flatten()
    }

    pub fn put(&self, key: String, value: Vec<u8>) {
        self.put_kept(String::new(), key, value, 0);
    }

    /// Saves `value` in `group`, and when `keep` isn't 0 forgets the group's entries saved longest ago beyond `keep`.
    pub fn put_kept(&self, group: String, key: String, value: Vec<u8>, keep: u32) {
        self.with(|db| {
            let tx = db.transaction()?;
            tx.execute(
                "INSERT INTO kv (key, grp, value, used) VALUES (?1, ?2, ?3, (SELECT COALESCE(MAX(used), 0) + 1 FROM kv))
                 ON CONFLICT (key) DO UPDATE SET grp = excluded.grp, value = excluded.value, used = excluded.used",
                params![key, group, value],
            )?;
            if keep > 0 {
                tx.execute(
                    "DELETE FROM kv WHERE grp = ?1 AND key NOT IN (SELECT key FROM kv WHERE grp = ?1 ORDER BY used DESC LIMIT ?2)",
                    params![group, keep],
                )?;
            }
            tx.commit()
        });
    }

    /// Keeps a mailbox's list for searching offline: its rows take the place of the ones saved from the same `list`
    /// before (a conversation that has left it goes, unless another list has it since).
    pub fn index(&self, account: String, list: String, rows: Vec<StoreRow>) {
        self.with(|db| {
            let tx = db.transaction()?;
            let threads: std::collections::HashSet<&str> = rows.iter().map(|r| r.thread_id.as_str()).collect();
            let old: Vec<(i64, String)> = {
                let mut q = tx.prepare("SELECT id, thread FROM rows WHERE account = ?1 AND list = ?2")?;
                let found = q.query_map(params![account, list], |r| Ok((r.get(0)?, r.get(1)?)))?;
                found.collect::<rusqlite::Result<_>>()?
            };
            for (id, thread) in old {
                if !threads.contains(thread.as_str()) {
                    remove_row(&tx, id)?;
                }
            }
            for row in &rows {
                let existing: Option<i64> = tx
                    .query_row("SELECT id FROM rows WHERE account = ?1 AND thread = ?2", params![account, row.thread_id], |r| {
                        r.get(0)
                    })
                    .optional()?;
                if let Some(id) = existing {
                    remove_row(&tx, id)?;
                }
                tx.execute(
                    "INSERT INTO rows (account, thread, list, received, attachment, keywords, mailboxes, subject, sender,
                     recipients, json) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)",
                    params![
                        account,
                        row.thread_id,
                        list,
                        row.received_ms,
                        row.has_attachment,
                        spaced(&row.keywords),
                        spaced(&row.mailbox_ids),
                        row.subject,
                        row.sender,
                        row.recipients,
                        row.json,
                    ],
                )?;
                let id = tx.last_insert_rowid();
                tx.execute(
                    "INSERT INTO rows_text (rowid, subject, sender, recipients, preview) VALUES (?1, ?2, ?3, ?4, ?5)",
                    params![id, row.subject, row.sender, row.recipients, row.preview],
                )?;
            }
            // The oldest go once there are too many.
            let extra: Vec<i64> = {
                let mut q = tx.prepare("SELECT id FROM rows ORDER BY received DESC LIMIT -1 OFFSET ?1")?;
                let found = q.query_map([MAX_ROWS], |r| r.get(0))?;
                found.collect::<rusqlite::Result<_>>()?
            };
            for id in extra {
                remove_row(&tx, id)?;
            }
            tx.commit()
        });
    }

    /// Searches the lists kept, read as the server reads a search (the shared parser), newest first. It finds only
    /// what was in a list when it was last shown, and looks for words in subjects, people and previews.
    pub fn search(&self, request: StoreSearch) -> StoreFound {
        let (sql, values, unsupported) = search_sql(&request);
        let found = self.with(|db| {
            let total: i64 = db.query_row(
                &format!("SELECT COUNT(*) FROM rows r WHERE {sql}"),
                params_from_iter(values.iter()),
                |r| r.get(0),
            )?;
            let mut q = db.prepare(&format!(
                "SELECT r.json FROM rows r WHERE {sql} ORDER BY r.received DESC, r.id DESC LIMIT {}",
                request.limit
            ))?;
            let rows = q.query_map(params_from_iter(values.iter()), |r| r.get(0))?.collect::<rusqlite::Result<_>>()?;
            Ok((rows, total as u64))
        });
        let (rows, total) = found.unwrap_or_default();
        StoreFound { rows, total, unsupported }
    }

    /// A queue's entries, in order.
    pub fn queue_all(&self, queue: String) -> Vec<QueueItem> {
        self.with(|db| {
            let mut q = db.prepare("SELECT id, value FROM queue WHERE queue = ?1 ORDER BY position")?;
            let items = q.query_map([&queue], |r| Ok(QueueItem { id: r.get(0)?, value: r.get(1)? }))?;
            items.collect::<rusqlite::Result<Vec<_>>>()
        })
        .unwrap_or_default()
    }

    /// Replaces a queue's entries with `items`, in their order, all at once.
    pub fn queue_set(&self, queue: String, items: Vec<QueueItem>) -> Result<(), EngineError> {
        let mut db = self.db.lock().unwrap_or_else(|e| e.into_inner());
        let db = db.as_mut().ok_or_else(|| EngineError::Io { message: "The store is closed.".into() })?;
        let tx = db.transaction().map_err(sql)?;
        tx.execute("DELETE FROM queue WHERE queue = ?1", [&queue]).map_err(sql)?;
        for (position, item) in items.iter().enumerate() {
            tx.execute(
                "INSERT INTO queue (queue, position, id, value) VALUES (?1, ?2, ?3, ?4)",
                params![queue, position as i64, item.id, item.value],
            )
            .map_err(sql)?;
        }
        tx.commit().map_err(sql)
    }
}

fn sql(error: rusqlite::Error) -> EngineError {
    EngineError::Io { message: error.to_string() }
}

/// The search's WHERE (over `rows r`), its values, and what it couldn't search by.
fn search_sql(request: &StoreSearch) -> (String, Vec<rusqlite::types::Value>, Vec<String>) {
    use rusqlite::types::Value;
    let mut conditions = vec!["r.account = ?".to_string()];
    let mut values: Vec<Value> = vec![request.account.clone().into()];
    let mut unsupported = Vec::new();
    let in_mailbox = "instr(r.mailboxes, ' ' || ? || ' ') > 0";
    if let Some(mailbox) = &request.mailbox {
        conditions.push(in_mailbox.into());
        values.push(mailbox.clone().into());
    }
    for mailbox in &request.excluding {
        conditions.push(format!("NOT ({in_mailbox})"));
        values.push(mailbox.clone().into());
    }
    if request.unread_only {
        conditions.push("instr(r.keywords, ' $seen ') = 0".into());
    }
    let role_id = |role: &str| {
        request
            .mailboxes
            .iter()
            .find(|m| m.role.as_deref() == Some(role))
            .map_or_else(|| role.to_string(), |m| m.id.clone())
    };
    const FOLDERS: [&str; 7] = ["inbox", "archive", "drafts", "sent", "junk", "trash", "snoozed"];
    let mut words = Vec::new();
    for part in parse(&request.text, request.now_ms) {
        let (condition, value): (String, Vec<Value>) = match part.term {
            SearchTerm::Text { value } => {
                let Some(term) = fts_term(&value) else { continue };
                if !part.negate {
                    words.push(term);
                    continue;
                }
                ("r.id IN (SELECT rowid FROM rows_text WHERE rows_text MATCH ?)".into(), vec![term.into()])
            }
            SearchTerm::From { value } => ("r.sender LIKE ? ESCAPE '\\'".into(), vec![like(&value).into()]),
            SearchTerm::To { value } => ("r.recipients LIKE ? ESCAPE '\\'".into(), vec![like(&value).into()]),
            SearchTerm::Subject { value } => ("r.subject LIKE ? ESCAPE '\\'".into(), vec![like(&value).into()]),
            SearchTerm::Label { name } => {
                let label =
                    request.mailboxes.iter().find(|m| m.role.is_none() && m.name.to_lowercase() == name.to_lowercase());
                match label {
                    Some(label) => (in_mailbox.into(), vec![label.id.clone().into()]),
                    None => ("0".into(), vec![]),
                }
            }
            SearchTerm::HasAttachment => ("r.attachment = 1".into(), vec![]),
            SearchTerm::HasLabels => {
                let labels: Vec<&StoreMailbox> = request
                    .mailboxes
                    .iter()
                    .filter(|m| m.role.is_none() && !FOLDERS.contains(&m.id.as_str()))
                    .collect();
                if labels.is_empty() {
                    ("0".into(), vec![])
                } else {
                    let any = vec![in_mailbox; labels.len()].join(" OR ");
                    (format!("({any})"), labels.iter().map(|m| m.id.clone().into()).collect())
                }
            }
            SearchTerm::Unread => ("instr(r.keywords, ' $seen ') = 0".into(), vec![]),
            SearchTerm::Read => ("instr(r.keywords, ' $seen ') > 0".into(), vec![]),
            SearchTerm::Starred => ("instr(r.keywords, ' $flagged ') > 0".into(), vec![]),
            SearchTerm::Important => ("instr(r.keywords, ' $important ') > 0".into(), vec![]),
            SearchTerm::Snoozed => (in_mailbox.into(), vec![role_id("snoozed").into()]),
            SearchTerm::Folder { name } => {
                let role = if name == "spam" { "junk" } else { name.as_str() };
                (in_mailbox.into(), vec![role_id(role).into()])
            }
            SearchTerm::Anywhere => continue,
            SearchTerm::Before { ms } => ("r.received < ?".into(), vec![ms.into()]),
            SearchTerm::After { ms } => ("r.received >= ?".into(), vec![ms.into()]),
            // Not in the lists kept.
            SearchTerm::Cc { .. }
            | SearchTerm::Bcc { .. }
            | SearchTerm::DeliveredTo { .. }
            | SearchTerm::Filename { .. }
            | SearchTerm::Category { .. }
            | SearchTerm::HasPackage
            | SearchTerm::Larger { .. }
            | SearchTerm::Smaller { .. } => {
                unsupported.push(part.typed);
                continue;
            }
        };
        conditions.push(if part.negate { format!("NOT ({condition})") } else { condition });
        values.extend(value);
    }
    if !words.is_empty() {
        conditions.push("r.id IN (SELECT rowid FROM rows_text WHERE rows_text MATCH ?)".into());
        values.push(words.join(" ").into());
    }
    (conditions.join(" AND "), values, unsupported)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn store() -> (Arc<Store>, std::path::PathBuf) {
        let folder =
            std::env::temp_dir().join(format!("wren-store-{}-{:?}", std::process::id(), std::thread::current().id()));
        let _ = std::fs::remove_dir_all(&folder);
        let store = Store::open(folder.join("sub/mail.sqlite").to_string_lossy().into_owned()).unwrap();
        (store, folder)
    }

    fn row(
        thread: &str,
        received: i64,
        subject: &str,
        sender: &str,
        mailboxes: &[&str],
        keywords: &[&str],
    ) -> StoreRow {
        StoreRow {
            thread_id: thread.into(),
            received_ms: Some(received),
            subject: subject.into(),
            sender: sender.into(),
            recipients: "Ada Lovelace ada@wren.test".into(),
            preview: format!("preview of {subject}"),
            mailbox_ids: mailboxes.iter().map(|s| s.to_string()).collect(),
            keywords: keywords.iter().map(|s| s.to_string()).collect(),
            has_attachment: thread == "T2",
            json: thread.as_bytes().to_vec(),
        }
    }

    fn boxes() -> Vec<StoreMailbox> {
        let b = |id: &str, name: &str, role: Option<&str>| StoreMailbox {
            id: id.into(),
            name: name.into(),
            role: role.map(Into::into),
        };
        vec![b("inbox", "Inbox", Some("inbox")), b("junk", "Spam", Some("junk")), b("L3C1", "Work", None)]
    }

    fn find(store: &Store, text: &str, mailbox: Option<&str>) -> (Vec<String>, u64, Vec<String>) {
        let found = store.search(StoreSearch {
            account: "u1".into(),
            text: text.into(),
            now_ms: 1_800_000_000_000,
            mailboxes: boxes(),
            mailbox: mailbox.map(Into::into),
            excluding: vec![],
            unread_only: false,
            limit: 2,
        });
        (found.rows.into_iter().map(|r| String::from_utf8(r).unwrap()).collect(), found.total, found.unsupported)
    }

    #[test]
    fn keeps_values_and_the_newest_of_a_group() {
        let (store, folder) = store();
        assert_eq!(store.get("state".into()), None);
        store.put("state".into(), b"s1".to_vec());
        store.put("state".into(), b"s2".to_vec());
        assert_eq!(store.get("state".into()), Some(b"s2".to_vec()));
        for id in ["T1", "T2", "T3", "T2", "T4"] {
            store.put_kept("thread".into(), format!("thread/{id}"), id.as_bytes().to_vec(), 2);
        }
        assert_eq!(store.get("thread/T1".into()), None);
        assert_eq!(store.get("thread/T3".into()), None);
        assert_eq!(store.get("thread/T2".into()), Some(b"T2".to_vec()));
        assert_eq!(store.get("thread/T4".into()), Some(b"T4".to_vec()));
        // Other groups aren't touched.
        assert_eq!(store.get("state".into()), Some(b"s2".to_vec()));
        store.close();
        assert_eq!(store.get("state".into()), None);
        store.put("late".into(), vec![1]);
        std::fs::remove_dir_all(folder).unwrap();
    }

    #[test]
    fn searches_the_lists_kept() {
        let (store, folder) = store();
        store.index(
            "u1".into(),
            "inbox".into(),
            vec![
                row("T1", 3_000, "Lunch on Friday", "Grace Hopper grace@navy.mil", &["inbox"], &["$seen"]),
                row(
                    "T2",
                    2_000,
                    "Quarterly report",
                    "Charles Babbage cb@engine.test",
                    &["inbox", "L3C1"],
                    &["$flagged"],
                ),
                row("T3", 1_000, "Café plans", "Grace Hopper grace@navy.mil", &["inbox"], &["$seen"]),
            ],
        );
        store.index(
            "u1".into(),
            "junk".into(),
            vec![row("T9", 4_000, "Win a prize", "spam@spam.test", &["junk"], &[])],
        );
        store.index("u2".into(), "inbox".into(), vec![row("T1", 3_000, "Lunch on Friday", "x", &["inbox"], &[])]);

        assert_eq!(find(&store, "lunch", None), (vec!["T1".into()], 1, vec![]));
        // Prefixes, any case and accents; newest first, `limit` of them, with the total.
        assert_eq!(find(&store, "from:grace", None), (vec!["T1".into(), "T3".into()], 2, vec![]));
        assert_eq!(find(&store, "cafe", None).0, vec!["T3".to_string()]);
        assert_eq!(find(&store, "quart", Some("inbox")).0, vec!["T2".to_string()]);
        assert_eq!(find(&store, "-from:grace", Some("inbox")).0, vec!["T2".to_string()]);
        assert_eq!(find(&store, "is:unread", None).0, vec!["T9".to_string(), "T2".to_string()]);
        assert_eq!(find(&store, "is:starred has:attachment label:work", None).0, vec!["T2".to_string()]);
        assert_eq!(find(&store, "has:userlabels", None).0, vec!["T2".to_string()]);
        assert_eq!(find(&store, "label:nope", None).1, 0);
        assert_eq!(find(&store, "in:spam", None).0, vec!["T9".to_string()]);
        assert_eq!(
            find(&store, "after:1970-01-01T00:00:02Z before:1970-01-01T00:00:04Z", None).0,
            vec!["T1".to_string(), "T2".to_string()]
        );
        // What the kept lists don't have is said, and left out.
        assert_eq!(
            find(&store, "larger:1M cc:bob lunch", None),
            (vec!["T1".into()], 1, vec!["larger:1M".into(), "cc:bob".into()])
        );
        // Words FTS5 would read as its own.
        assert_eq!(find(&store, "\"lunch OR\" NEAR( *", None).1, 0);

        // A list saved again replaces its rows; a conversation now in another list stays.
        store.index("u1".into(), "archive".into(), vec![row("T3", 1_000, "Café plans", "Grace", &["archive"], &[])]);
        store.index("u1".into(), "inbox".into(), vec![row("T1", 3_000, "Lunch on Friday", "Grace", &["inbox"], &[])]);
        assert_eq!(find(&store, "", None).0, vec!["T9".to_string(), "T1".to_string()]);
        assert_eq!(find(&store, "", None).1, 3);
        assert_eq!(find(&store, "quarterly", None).1, 0);
        std::fs::remove_dir_all(folder).unwrap();
    }

    #[test]
    fn queues_keep_their_order() {
        let (store, folder) = store();
        let item = |id: &str| QueueItem { id: id.into(), value: id.as_bytes().to_vec() };
        store.queue_set("waiting".into(), vec![item("b"), item("a"), item("c")]).unwrap();
        store.queue_set("outbox".into(), vec![item("x")]).unwrap();
        assert_eq!(store.queue_all("waiting".into()), vec![item("b"), item("a"), item("c")]);
        store.queue_set("waiting".into(), vec![item("c")]).unwrap();
        assert_eq!(store.queue_all("waiting".into()), vec![item("c")]);
        assert_eq!(store.queue_all("outbox".into()), vec![item("x")]);
        store.close();
        assert!(store.queue_set("waiting".into(), vec![]).is_err());
        std::fs::remove_dir_all(folder).unwrap();
    }
}
