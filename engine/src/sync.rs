//! The parts of syncing with a Wren server that aren't network calls, so another app (Windows, Linux, iOS) can use
//! the same ones: following `Email/changes` page by page, and reading the push stream. The calls themselves stay in
//! each app (URLSession on the Mac), with its own checks on where a request may go; Swift drives these and hands
//! them what the server answered. The queues of changes and messages waiting for the connection are in the store
//! (`store::Store::queue_all`, `queue_set`).

use std::collections::{HashMap, HashSet};
use std::sync::Mutex;

/// How many pages of changes to follow before giving up: past that, far too much changed to follow one by one, and
/// the app loads its lists afresh.
pub const MAX_CHANGE_PAGES: u32 = 20;

/// The messages made, changed and deleted since a state, and the state they bring the app to.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct EmailChangeSet {
    pub created: Vec<String>,
    pub updated: Vec<String>,
    pub destroyed: Vec<String>,
    pub new_state: String,
}

/// What to do after a page of changes.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum ChangesStep {
    /// Ask for the next page, from `ChangesFollower::since`.
    More,
    /// That was the last page.
    Done { changes: EmailChangeSet },
    /// Too many pages: load everything afresh.
    TooMany,
}

#[derive(Debug)]
struct Follow {
    since: String,
    pages: u32,
    created: Vec<String>,
    updated: Vec<String>,
    destroyed: Vec<String>,
}

/// Follows `Email/changes` from a state: ask from `since()`, hand each answer to `read`, until it's done.
#[derive(Debug, uniffi::Object)]
pub struct ChangesFollower {
    follow: Mutex<Follow>,
}

#[uniffi::export]
impl ChangesFollower {
    #[uniffi::constructor]
    pub fn new(since: String) -> Self {
        ChangesFollower {
            follow: Mutex::new(Follow { since, pages: 0, created: vec![], updated: vec![], destroyed: vec![] }),
        }
    }

    /// The state to ask for changes since.
    pub fn since(&self) -> String {
        self.follow.lock().unwrap_or_else(|e| e.into_inner()).since.clone()
    }

    /// A page of `Email/changes`: its ids, `newState` and `hasMoreChanges`.
    pub fn read(
        &self,
        created: Vec<String>,
        updated: Vec<String>,
        destroyed: Vec<String>,
        new_state: String,
        has_more: bool,
    ) -> ChangesStep {
        let mut f = self.follow.lock().unwrap_or_else(|e| e.into_inner());
        f.created.extend(created);
        f.updated.extend(updated);
        f.destroyed.extend(destroyed);
        f.since = new_state;
        f.pages += 1;
        if !has_more {
            return ChangesStep::Done {
                changes: tidied(EmailChangeSet {
                    created: f.created.clone(),
                    updated: f.updated.clone(),
                    destroyed: f.destroyed.clone(),
                    new_state: f.since.clone(),
                }),
            };
        }
        if f.pages >= MAX_CHANGE_PAGES {
            ChangesStep::TooMany
        } else {
            ChangesStep::More
        }
    }
}

fn unique(ids: impl IntoIterator<Item = String>) -> Vec<String> {
    let mut seen = HashSet::new();
    ids.into_iter().filter(|id| seen.insert(id.clone())).collect()
}

/// Across several pages an id can show up more than once: made then changed is made, anything deleted is deleted.
#[uniffi::export]
pub fn tidied(changes: EmailChangeSet) -> EmailChangeSet {
    let gone: HashSet<&String> = changes.destroyed.iter().collect();
    let made: HashSet<&String> = changes.created.iter().collect();
    EmailChangeSet {
        created: unique(changes.created.iter().filter(|id| !gone.contains(id)).cloned()),
        updated: unique(changes.updated.iter().filter(|id| !gone.contains(id) && !made.contains(id)).cloned()),
        destroyed: unique(changes.destroyed.iter().cloned()),
        new_state: changes.new_state,
    }
}

/// A push event's data (a JMAP StateChange): for each account that changed, the newest state it names, Email's
/// first, then Thread's, then Mailbox's. Nothing when it can't be read.
#[uniffi::export]
pub fn push_changed_states(data: String) -> HashMap<String, String> {
    let Ok(serde_json::Value::Object(json)) = serde_json::from_str::<serde_json::Value>(&data) else {
        return HashMap::new();
    };
    let Some(serde_json::Value::Object(changed)) = json.get("changed") else { return HashMap::new() };
    changed
        .iter()
        .filter_map(|(account, types)| {
            let state = ["Email", "Thread", "Mailbox"].iter().find_map(|t| types.get(t)?.as_str())?;
            Some((account.clone(), state.to_string()))
        })
        .collect()
}

/// Reads the push stream (server-sent events) a line at a time, as they arrive.
#[derive(Debug, Default, uniffi::Object)]
pub struct PushStream {
    event: Mutex<String>,
}

#[uniffi::export]
impl PushStream {
    #[uniffi::constructor]
    pub fn new() -> Self {
        Self::default()
    }

    /// One line of the stream, without its line end. When it's a state change, the accounts that changed and their
    /// new states.
    pub fn line(&self, line: String) -> Option<HashMap<String, String>> {
        let mut event = self.event.lock().unwrap_or_else(|e| e.into_inner());
        // A blank line ends an event; the next one names its own type.
        if line.is_empty() {
            event.clear();
            return None;
        }
        let (field, value) = line.split_once(':').unwrap_or((line.as_str(), ""));
        let value = value.strip_prefix(' ').unwrap_or(value);
        match field {
            "event" => {
                *event = value.trim().to_string();
                None
            }
            "data" if event.as_str() == "state" => Some(push_changed_states(value.to_string())),
            // Comments (":" first, such as pings), ids and retry times.
            _ => None,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ids(list: &[&str]) -> Vec<String> {
        list.iter().map(|s| s.to_string()).collect()
    }

    #[test]
    fn follows_changes_page_by_page() {
        let follow = ChangesFollower::new("5".into());
        assert_eq!(follow.since(), "5");
        assert_eq!(follow.read(ids(&["a", "b"]), ids(&["c"]), vec![], "6".into(), true), ChangesStep::More);
        assert_eq!(follow.since(), "6");
        assert_eq!(
            follow.read(ids(&["d"]), ids(&["a", "c", "e"]), ids(&["b"]), "7".into(), false),
            ChangesStep::Done {
                changes: EmailChangeSet {
                    created: ids(&["a", "d"]),
                    updated: ids(&["c", "e"]),
                    destroyed: ids(&["b"]),
                    new_state: "7".into()
                }
            }
        );
        let endless = ChangesFollower::new("1".into());
        for n in 1..MAX_CHANGE_PAGES {
            assert_eq!(endless.read(vec![], vec![], vec![], n.to_string(), true), ChangesStep::More);
        }
        assert_eq!(endless.read(vec![], vec![], vec![], "x".into(), true), ChangesStep::TooMany);
    }

    #[test]
    fn reads_push_events() {
        let changed = push_changed_states(
            r#"{"@type":"StateChange","changed":{"u1":{"Email":"7","Mailbox":"7"},"s9":{"Mailbox":"3"},"t":{"Thread":"2"},"x":{"Other":"1"}}}"#
                .into(),
        );
        assert_eq!(
            changed,
            HashMap::from([("u1".into(), "7".into()), ("s9".into(), "3".into()), ("t".into(), "2".into())])
        );
        assert!(push_changed_states("not json".into()).is_empty());
        assert!(push_changed_states("[]".into()).is_empty());

        let stream = PushStream::new();
        assert_eq!(stream.line(": ping".into()), None);
        assert_eq!(stream.line(r#"data: {"changed":{"u1":{"Email":"1"}}}"#.into()), None);
        assert_eq!(stream.line("event: state".into()), None);
        assert_eq!(
            stream.line(r#"data:{"changed":{"u1":{"Email":"2"}}}"#.into()),
            Some(HashMap::from([("u1".into(), "2".into())]))
        );
        assert_eq!(stream.line("".into()), None);
        assert_eq!(stream.line(r#"data: {"changed":{"u1":{"Email":"3"}}}"#.into()), None);
        assert_eq!(stream.line("event: ping".into()), None);
        assert_eq!(stream.line("data: {}".into()), None);
    }
}
