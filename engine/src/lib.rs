//! Wren for Mac's Rust core. Swift reaches it through UniFFI: scripts/build-engine.sh builds the static library and
//! writes the bindings (Sources/WrenEngine and Sources/wren_engineFFI), and WrenKit wraps them so the app's code
//! doesn't change. docs/rust-engine.md says which parts of the engine move here, and in what order.
//!
//! What's here: reading and writing .mbox files (`mbox`), reading raw mail (`mime`), reading a search (`search`,
//! shared with the web), the offline store and its search (`store`), and the parts of syncing that aren't
//! network calls (`sync`).

uniffi::setup_scaffolding!();

pub mod mbox;
pub mod mime;
pub mod search;
pub mod store;
pub mod sync;

/// What can go wrong in the engine, as Swift sees it (`EngineError`).
#[derive(Debug, uniffi::Error)]
pub enum EngineError {
    /// A file couldn't be opened or read.
    Io { message: String },
}

impl std::fmt::Display for EngineError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            EngineError::Io { message } => f.write_str(message),
        }
    }
}

impl std::error::Error for EngineError {}

impl From<std::io::Error> for EngineError {
    fn from(error: std::io::Error) -> Self {
        EngineError::Io { message: error.to_string() }
    }
}
