# Wren for Mac

A native Mac mail app for [Wren](https://github.com/genisis-lab/mail), written in SwiftUI.
It signs in with an app password and talks to your Wren server over JMAP
([docs/jmap.md](https://github.com/genisis-lab/mail/blob/claude/wren-mail/docs/jmap.md)), so
mail apps have to be turned on in Wren (Admin → Settings & policies → Security).

- Several Wren accounts (Settings → Accounts). Filter All Inboxes by account or
  unread mail, search across inboxes and retry an account that failed to load
- Pin conversations in the inbox, set a follow-up when composing and check
  Waiting for replies for upcoming and overdue reminders
- Assign shared conversations, add internal notes and resolve them until the next
  reply. Wren warns you when a teammate has already replied to the same message
- Use Outbox to review pending and failed sends, stop eligible messages to edit
  them, or retry delivery. Messages queued offline stay on this Mac
- Schedule a personal message to repeat daily, weekly or monthly in your time zone.
  Cancel the next copy in Scheduled to stop the series. These new server features
  require Wren webmail 0.6.0 or later
- Mailboxes, labels and shared mailboxes in the sidebar, with the web's views among each account's folders
  including Inbox, Starred, Snoozed, Important, Sent, Scheduled, Drafts, All Mail, Archive,
  Spam and Trash. Counted as on the web (conversations with unread mail, every conversation in Snoozed and
  Scheduled, every message in Drafts), with a Dock badge of unread conversations. In Starred, Important
  and All Mail an action takes the whole conversation, as on the web, and archived mail stays in the view
- Opens with your mail showing, and shows what you've looked at when you're offline: the last list
  of each mailbox and the 150 conversations you opened most recently are kept on your Mac, and a search
  made offline looks through the lists kept there. What you
  move, read, star, mark as important, label or snooze offline is sent when Wren can be reached again
  (even after quitting). So is a message you send offline, as on the web: the sidebar says how many are
  waiting, and one Wren then refuses is left in Drafts with a note. Encrypting needs everyone's keys from
  Wren, so offline the message window asks you to send an encrypted message once you're back online
- Conversations, and a reader that folds older messages. Search as you type with the matching words
  marked, in the web's words (from:, to:, subject:, label:, in:, is:, has:attachment, before:, after:,
  older_than:, newer_than:, larger:, smaller:, "quoted words", and -word to leave a word out): all mail
  but Trash and Spam (in:anywhere looks there too), or just the mailbox you're looking at. Search
  Options (the sliders by the search field) writes a search for you
- Select from the Mailbox menu: All, None, Read, Unread, Starred or Unstarred. With every loaded
  conversation selected, the bar above the list selects every one in the mailbox or search, and actions
  then change them all on the server (Delete Forever still asks first)
- Rows as on the web: the last three people in the conversation ("me" for you, bold when they wrote
  something unread), stars and Important, "Draft", the Inbox and up to three labels, the account in All
  Inboxes and when snoozed mail comes back; in dark mode unread rows sit on a lighter band
- Double-click a conversation (or ⌘O) to open it in a window of its own; Print (⌘P); find words in a
  conversation (⌘F, then ⌘G); Raw Source (⌥⌘U) shows a message exactly as it arrived; View → Bigger
  and Smaller (⌘+, ⌘-) change the size of message text
- Show only unread mail (⌘L, or the filter button above the list)
- Messages read as on the web: quoted history folds behind "•••" (it shows while you Find); in dark mode
  ordinary mail goes dark while designed mail (newsletters, receipts) keeps its white page, and Dark
  Background or Original Colours switches a message; wide newsletters shrink to fit, or scroll sideways
- Archive, Trash, Junk, Move to Inbox (and Move to), stars (⇧⌘L), Important, read/unread, labels and
  snooze, from the toolbar, the Message menu, swipes, right-click and VoiceOver's actions; moves can be
  undone with ⌘Z. Drag conversations onto a mailbox or label in the sidebar. Snooze works everywhere but
  Trash, Spam and Scheduled, as on the web, until one of the web's times or one you pick (Pick Date & Time…)
- Right-click a mailbox to mark everything in it as read, or to empty the Trash or Junk; make, rename
  and delete labels there too
- Compose in its own window: reply, reply all, forward (with attachments), attach files (or drop
  them on the window), put pictures in the text (paste, drop or Edit → Insert Picture…), send now or
  later. Drafts are saved as you write, as on the web: 1.5 seconds after you stop typing (the window
  says “Saving…”, then “Draft saved”), when Wren can be reached again, and when the window closes. With
  Encrypt on they're saved encrypted. Your signature from Wren keeps its formatting and changes with the
  From address
- Undo Send: a sent message waits 5 seconds by default (Settings → General) so ⌘Z or the Undo bar can stop it.
  Scheduled in the sidebar (or Mailbox → Scheduled Messages) shows everything waiting to go out; right-click
  to Stop Sending or Edit
- A reminder before sending without a subject, or without an attachment you mention
- Formatting as you write, as on the web: headings, bold, italic, underline (⌘B, ⌘I, ⌘U), strikethrough,
  links (⌘K), bulleted and numbered lists, quotes, code and Remove Formatting. It's sent as HTML with a
  plain-text copy, with pictures inline; replies, forwards and reopened drafts keep the HTML and its
  pictures. PGP mail is plain text, so with Encrypt or Sign on pictures go as attachments, as on the web
- Calendar invitations show a card with what, when, where and who's asking, and Accept, Maybe and
  Decline (with a comment) send your answer to the organizer. The card also says who is going, when it
  repeats and the organizer's time zone, and has Join (for a meeting link) and Add to Calendar
- Each message in a conversation has its own menu: Add Star, Mark Unread from Here, Delete This Message
  (Delete Forever in the Trash); the header shows Bcc and Reply-To when there are any
- Mail you sent says how it went, as on the web: "Not delivered." with the server's reply, "Sending…", or
  "Scheduled to send" with Cancel
- Mailing-list mail has an Unsubscribe button: Wren asks the list or writes to it for you, as on the web
  (with a Wren server that has it)
- Send as a private link that stops working after 1 day, 1 week or 1 month, as on the web
- PGP, the same as Wren on the web (Settings → Encryption): restore your key from the backup you made
  in Wren, read encrypted mail (inline and PGP/MIME) and check signatures, and encrypt and sign what
  you send when Wren knows a key for everyone you write to
- Address suggestions as you type, from your Wren contacts and the mail you've loaded
- Attachments: click to select, Space for Quick Look, double-click to open, drag to the Finder
- Wren can be your default email app (Settings → General), so `mailto:` links open a new message
- Out-of-office reply (Settings → Out of Office) and storage used (Settings → Account), with a
  warning in the sidebar when your mailbox is nearly full
- Your name, signatures (one for all your addresses, or one for each, with formatting), which address
  new mail is from, and whether replies and forwards get the signature (Settings → Signatures). These
  are Wren's own settings, the same as in Settings on the web, so a change shows up in both
- Settings → General: which account new mail is from when All Inboxes is showing, and whether new mail
  shows a notification and plays a sound. Settings → Viewing: the size of message text
- Administrators and helpdesk staff can open the admin panel from Settings → Accounts → Administration,
  Wren → Admin Panel… or ⌥⌘A. It includes every page of the web admin panel.
  - Overview: alerts (fix, dismiss, check again), the setup checklist, today's numbers, the last weeks
    of mail and sign-ins to look at
  - Users: search, add one or import a CSV (with a dry run first), export a CSV, change several people
    at once, and for each person their storage, sending limit, password and sign-in links, 2-step
    sign-in, passkeys, sessions, roles, address changes, automatic reply and forwarding, legal hold,
    mail exports and deleting them (with their mail kept for someone else if you like). Invitations
  - Domains with their DNS records and checks, sending provider, DKIM, footer, catch-all and Cloudflare
    setup; aliases and groups; shared mailboxes; providers (connect, check, send a test, the inbound
    URL); DMARC reports
  - The mail queue, delivery logs (outgoing, incoming and suppressed addresses, with each message's
    timeline and headers) and the audit log
  - Settings & policies (general, registration, security and the admin IP allowlist, limits, spam and
    attachments, alerts, retention) and System & backup (backups, exports, restores, the encryption key,
    announcements)

  Helpdesk staff see Users and Invitations only, as on the web
- Live updates over Wren's push stream, fetching only what changed, and reconnecting as soon as the Mac
  wakes or the network is back; a notification for new mail in your Inbox that opens
  the conversation when you click it, with Reply (type it right in the notification), Archive and
  Mark as Read buttons; a notification goes away once its mail is read or filed, here or anywhere else
- Conversations you've looked at show up in Spotlight (sender, subject and preview) and open in Wren
- Share → Wren from any app: files become a new message with them attached (as when you drop them
  on Wren's Dock icon), links and text a new message with them in it
- A widget with the unread mail in each Inbox (small and medium; it needs a team, see Building)
- Shortcuts: Send Email (opened to check, or sent straight away), Get Unread Count and Open Mailbox,
  also from Spotlight and Siri
- Updates itself (Wren → Check for Updates…, and hourly automatic checks), from this
  repository's releases
- The web's one-key shortcuts (j, k, e, c, g then i, ...; Help → Keyboard Shortcuts…, off in Settings) and Mail's keyboard shortcuts (⌘N, ⌘R, ⇧⌘R, ⇧⌘F, ⇧⌘D, ⌃⌘A, ⇧⌘U, ⇧⌘L, ⇧⌘J, ⇧⌘N)

## Privacy and security

- Each account's app password is kept in your login keychain. The server address must be `https`
  (plain `http` only works for `localhost`).
- The mail kept for offline use is in `~/Library/Application Support/Wren/Cache`, one folder per
  account with a SQLite file (`Mail.sqlite`), and is deleted when you remove the account.
- The Inbox and reader offer a code to copy only when the subject or message identifies the
  number as a code. The Mac checks saved codes too, using the preview until you open the message.
- HTML mail is shown with JavaScript off, no cookies or storage, and a Content-Security-Policy
  that blocks everything from the web by default. Choose **Load All Remote Content** in the banner
  or the message’s **…** menu to load it for this message only. Settings → Viewing controls the default.
  On servers with a picture proxy, only pictures signed by Wren can load from the web.
  Links open in your browser. Hovering one shows where it really goes, and one
  whose text names another site (the classic phishing trick) asks before it opens.
- Tracking pictures (tiny or hidden images, and known open trackers) are taken out of every
  message, even with remote content on, and the reader says how many. Links lose their tracking
  parameters (`utm_*`, `fbclid` and the like) and known redirect wrappers before they open. These
  are the same rules as Wren on the web.
- Attachments you open are saved with the quarantine flag, so Gatekeeper checks them.
- The editor is a web page with its scripts off, so nothing in a quoted message runs, and nothing loads
  from the web while you write.
- PGP uses OpenPGP.js 6.3.2, the same as Wren on the web, built into the app (`Resources/pgp.js`, made
  from `pgp/` with `npm ci && npm run build`); it's never downloaded. It runs in a hidden web page that
  can't reach the network. Your private key is kept in your login keychain still protected by its
  passphrase; the passphrase unlocks it in memory until you quit or choose Lock, and is never saved.
  The MIME message inside a PGP/MIME one is read in Rust (`engine/src/mime.rs`), outside the web page.
  Encrypted mail is shown without remote pictures, and drafts written with Encrypt on are saved encrypted.
- Spotlight's index of your conversations stays on your Mac, and each account's entries are deleted
  when you remove the account.
- The admin panel isn't opened by the app password. Unlocking it takes your account password (the one
  for Wren on the web) and one second step: a code from your authenticator app, approving on the web by
  typing the number the Mac shows (only from a browser signed in with 2-step sign-in or a passkey), or a
  code emailed to your confirmed recovery address (never to the Wren mailbox, which this Mac can read).
  The unlock is a token kept only in memory, usable only with this Mac's app password, and it ends after
  15 minutes without use or an hour in all, when you close the window or choose Lock, and when the Mac
  sleeps, its screen locks, Wren quits or the app password is revoked. Everything done there is in Wren's
  audit log, marked as done from an app, and changes that can't be undone ask first (the biggest, such as
  a restore or deleting several people, have you type a word to confirm). Wren's admin IP allowlist and
  helpdesk limits apply as on the web, and the owner's own steps stay theirs: seeing the encryption key
  takes their password (and 2-step code) again, and only the owner can restore. A restore signs everyone
  out, this panel included.

## Building

You need macOS 14 (Sonoma) or later, Xcode 16 or later, and [Rust](https://rustup.rs) 1.98 or later: part of the
mail engine is in Rust (`engine/`, see [docs/rust-engine.md](docs/rust-engine.md)), and Xcode and
`bundle.sh` build it with `scripts/build-engine.sh`.

**To try it:** open `Wren.xcodeproj` in Xcode, pick the **Wren** scheme and **My Mac**, and
press ⌘R.

**To use it:** run `./bundle.sh`. It builds `build/Wren.app`, signed for your own Mac; drag
it into Applications. The version it shows is `MARKETING_VERSION` in `project.yml`.

The project is made from `project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen): after
changing that file (or adding a source file), run `xcodegen generate`. CI does too, and commits the
project when it changed. The mail engine (`Sources/WrenKit`) is a Swift package of its own, which the
project uses. The app icon is drawn in `Design/AppIcon.svg` (Wren's web icon on the macOS icon grid);
the PNGs in `Sources/Wren/Assets.xcassets` are made from it.

**The widget needs your team ID.** The app hands the widget its unread counts through an App Group,
and on the Mac an App Group's name starts with the team ID it's signed with. Signed for this Mac only
(no team), there's no group, so the widget only says to open Wren. Sign with your team from a free or
paid Apple Developer account, in Xcode (Signing & Capabilities, for each of the three targets) or with

```sh
TEAM=ABCDE12345 SIGN_IDENTITY="Apple Development" ./bundle.sh
```

The team is also written into the app and the widget (`WrenTeam` in their Info.plist), which is how
they find the group.

**To share it** with other people, sign it with a Developer ID certificate (from a paid
Apple Developer account) and have Apple notarize it, or Gatekeeper will refuse to open it:

```sh
TEAM=ABCDE12345 SIGN_IDENTITY="Developer ID Application" ./bundle.sh
ditto -c -k --keepParent build/Wren.app build/Wren.zip
xcrun notarytool submit build/Wren.zip --keychain-profile <profile> --wait
xcrun stapler staple build/Wren.app
```

(`xcrun notarytool store-credentials` creates the keychain profile once.) Releases do all of this for you,
see below. The app isn't sandboxed, so it can't go on the Mac App Store as it is.

## Releases and in-app updates

The **Release** workflow tests and builds every push to `main`, each numeric version tag (`v0.2.0`),
and manual runs on `main`. A successful run publishes a universal Apple Silicon / Intel app and a signed
`appcast.xml` on GitHub Releases. Failed tests, builds, or signature checks prevent publication.
Build numbers use the GitHub run ID; a retry of an older run cannot replace a newer release as latest.
For main builds, the displayed version comes from `MARKETING_VERSION` in `project.yml`.

No paid Apple Developer membership is needed. The app is ad-hoc signed, **not notarized by Apple**.
People installing the first download may need to approve it in System Settings → Privacy & Security →
Open Anyway. Managed Macs can prohibit this. A system administrator password can be requested when
replacing an app requires additional permissions; Wren never collects that password.
The widget's shared unread counts still require Apple team signing.

Wren → **Check for Updates…** checks immediately. Release builds also check hourly while Wren is running,
and offer an Install Update choice. Settings → General allows automatic checks to be turned off.
Debug builds do not check. Update archives are verified before extraction, and feeds are signed too.
An existing local build with no update key needs one manual replacement with an updater-enabled build.

### Signing configuration

The public key is committed in `project.yml`. The matching **private** key belongs only in the maintainer's
Keychain and the `SPARKLE_PRIVATE_KEY` GitHub Actions secret. Never commit or log the private key.
This repository uses the Sparkle Keychain account `io.github.genisis-lab.wren`.
The tools are in the Sparkle distribution's `bin` directory (also supplied by its Swift package).

For a new fork, generate your own key with `generate_keys --account <your-app-id>`, embed its public key,
and securely transfer its exported private key into your own repository's Actions secret.
Keep a secure backup: losing this key prevents existing installations from trusting future updates.
Do not replace a deployed key as part of a routine release.

The release workflow verifies both signatures and confirms that the built app embeds the matching public
key before publishing. It uses the Sparkle version pinned by the Xcode project.

## Tests

The mail engine (`Sources/WrenKit`: the JMAP client, models and compose helpers) uses only
Foundation and its Rust part (`engine/`), so its tests run on macOS and Linux. Build the Rust part
first, and tell the linker where it is:

```sh
cargo test --manifest-path engine/Cargo.toml
cargo test --manifest-path engine/search/Cargo.toml
scripts/build-engine.sh
swift test -Xlinker -L"$PWD/engine/build"
```

After changing what the Rust part shares with Swift (anything marked `#[uniffi::export]`), run
`scripts/build-engine.sh --bindings` to write its Swift bindings again, and commit them.

`LiveServerTests` also runs everything the app does against a real Wren server, when you
give it one with mail in its inbox. Use a test server (such as Wren run locally from its own
repo): it sends, snoozes and deletes.

```sh
WREN_SERVER=http://localhost:8787 WREN_USER=you@example.com WREN_APP_PASSWORD=wren_… swift test -Xlinker -L"$PWD/engine/build"
```

## Screenshots

The **Screenshots** workflow (Actions → Screenshots → Run workflow, or the `screenshots` label on a
pull request) runs a debug build against Wren with sample mail on a Mac runner and saves each
screen, light and dark. They're attached to the run, and pushed to a `screens/<run id>` branch
(only the newest run's branch is kept). The driver is `Sources/Wren/Demo.swift`, which is only in
debug builds and only runs when `WREN_DEMO_OUT` is set.

## Not yet

Files you add with Encrypt on are encrypted when the message is sent, not as you add them (the web app
does both).
