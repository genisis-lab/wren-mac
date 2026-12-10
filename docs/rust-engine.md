# Moving the mail engine to Rust

The interface stays in SwiftUI. Parts of the engine (`Sources/WrenKit`) move into a Rust crate (`engine/`),
which Swift calls through [UniFFI](https://mozilla.github.io/uniffi-rs/). WrenKit wraps what Rust offers in
its existing Swift API, so the app's own code barely changes as each part moves.

## What's different about Wren

Wren for Mac doesn't speak IMAP or SMTP. It talks JMAP (JSON over HTTPS) to a Wren server
([genisis-lab/mail](https://github.com/genisis-lab/mail)), and the server already does the heavy lifting:
receiving and sending, MIME parsing, threading and the search index. WrenKit is about 6,000 lines of
Foundation-only Swift, and most of it is building JMAP requests and reading the replies.

So Rust isn't here to replace a slow protocol stack. It's worth it for three things:

- **Big local work:** files and caches that can be many gigabytes (an import, the offline store), where
  memory and speed show.
- **Untrusted bytes:** raw mail read on the Mac (imports, Raw Source, decrypted PGP/MIME), in a
  memory-safe language, without a web view.
- **One core for more apps:** the same tested engine for a Windows, Linux or iOS Wren later, and for the
  web app where it can run as WebAssembly.

## Order

1. **Mbox import and export** (done first): finding messages in a file, undoing `>From ` quoting, reading
   Gmail's and Wren's label headers and dates, and writing entries. It's byte-level work on files of many
   gigabytes, and it stands alone. The file is mapped in Rust, so an import doesn't copy it across. Header
   lines ending in CRLF (as in Google Takeout) are now read one by one.
2. **Raw message parsing on the Mac** (done second): the inside of a decrypted PGP/MIME message, and the part
   a PGP/MIME signature signs, are read in Rust with the [`mail-parser`](https://crates.io/crates/mail-parser)
   crate (`engine/src/mime.rs`), and postal-mime has left `pgp.js`. OpenPGP.js still decrypts and checks
   signatures. Raw Source shows the bytes as they arrived, and an `.eml` file is imported by the mbox code,
   so neither needed a parser of its own.
3. **Search words:** `SearchQuery.swift` is a copy of the web's `src/server/mail/search.ts`. One Rust
   parser, also built as WebAssembly for the web, would read every search the same way in both. This one
   needs a change in genisis-lab/mail too.
4. **Offline store and local search:** the cache is JSON files today (`MailCache`). SQLite with a full-text
   index, in Rust, would let search work offline and open big mailboxes faster.
5. **Sync (only for another app):** the JMAP client, `Email/changes`, the push stream and the offline queue
   (`Outbox`, `QueuedChange`). URLSession does this well on the Mac, so it moves only if a Windows, Linux or
   iOS app is planned.

Later, and only as its own decision: PGP itself (OpenPGP.js in a web view today) could move to
[rPGP](https://github.com/rpgp/rpgp). It's the largest and most security-sensitive part.

## What stays in Swift

SwiftUI and AppKit, the Keychain, the reader (WKWebView and its safety rules) and the HTML helpers tied to it
(`Quotes`, `DarkMail`, `Trackers`), notifications, Spotlight, the widget, the Share extension, Shortcuts,
Sparkle updates and the admin panel.

## How it's built

- `engine/` is the crate. Functions Swift can call are marked `#[uniffi::export]`; each module keeps the
  tests of the Swift code it replaced.
- `scripts/build-engine.sh` builds `engine/build/libwren_engine.a` (arm64 and x86_64 on a Mac). Xcode runs it
  before the app links, and so do `bundle.sh` builds through Xcode and CI.
- `scripts/build-engine.sh --bindings` also writes the Swift bindings: `Sources/WrenEngine` (Swift) and
  `Sources/wren_engineFFI` (C). They're committed, so a build needs only Rust, not uniffi-bindgen. CI writes
  them again and fails if they changed, because bindings that don't match the library stop the app at launch.
- `swift test` needs the library's folder: `swift test -Xlinker -L"$PWD/engine/build"`.
