import Foundation
import Observation
import WrenKit

/// Does an import or an export in the background and says how far it got, for the sheets.
@MainActor
@Observable
final class TransferRunner {
    var running = false
    var done = 0
    var total = 0
    /// What is being worked on now (a file's name).
    var current = ""
    var imported = 0
    var already = 0
    var chats = 0
    var failed = 0
    var errors: [String] = []
    var finished = false
    var stopped = false
    var problem: String?
    @ObservationIgnored private var task: Task<Void, Never>?

    func stop() {
        stopped = true
        task?.cancel()
    }

    private func begin() {
        running = true
        finished = false
        stopped = false
        problem = nil
        done = 0
        total = 0
        imported = 0
        already = 0
        chats = 0
        failed = 0
        errors = []
    }

    private func end() {
        running = false
        finished = !stopped && problem == nil
    }

    private func note(_ words: String) {
        if !errors.contains(words) { errors.append(words) }
    }

    /// The web's summary line.
    var summary: String {
        var parts = ["\(imported) imported", "\(already) already here"]
        if chats > 0 { parts.append("\(chats) chats/drafts skipped") }
        if failed > 0 { parts.append("\(failed) failed") }
        return parts.joined(separator: " · ")
    }

    // MARK: Import

    /// Import files into a sign-in's own account. Mail from Gmail or a Wren export goes back to its folder and
    /// labels; mail from other apps goes to `otherMail`.
    func startImport(files: [URL], otherMail: String, login: Login, account: String) {
        begin()
        task = Task {
            await runImport(files: files, otherMail: otherMail, login: login, account: account)
            end()
            await MailStore.shared.refresh(login)
        }
    }

    /// An Apple Mail export is a folder with the mbox file inside.
    nonisolated private static func mboxFile(_ url: URL) -> URL {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), isFolder.boolValue else { return url }
        return url.appendingPathComponent("mbox")
    }

    /// Where a file's messages are, read without loading the whole file.
    nonisolated private static func open(_ url: URL) -> MboxFile? {
        let file = mboxFile(url)
        // The messages are read through the mapped Data; Rust finds where they are in the file itself, so the file
        // doesn't have to be copied across.
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe), let ranges = try? Mbox.ranges(ofFile: file) else { return nil }
        return MboxFile(data: data, ranges: ranges)
    }

    /// The next batch: up to 50 messages, and not much over 32 MB unless one message is bigger.
    private static func batchEnd(_ ranges: [Range<Int>], from start: Int) -> Int {
        var end = start
        var bytes = 0
        while end < ranges.count, end - start < JMAPClient.importLimit, end == start || bytes + ranges[end].count <= 32 << 20 {
            bytes += ranges[end].count
            end += 1
        }
        return end
    }

    private func runImport(files: [URL], otherMail: String, login: Login, account: String) async {
        var places = ImportPlaces(boxes: login.mailboxes[account] ?? [], otherMail: otherMail)
        for url in files {
            if Task.isCancelled { return }
            current = url.lastPathComponent
            let opened = await Task.detached { TransferRunner.open(url) }.value
            guard let file = opened else {
                failed += 1
                note("\(url.lastPathComponent) couldn’t be read.")
                continue
            }
            if file.ranges.isEmpty {
                problem = "No messages found. Choose an .mbox file (in Google Takeout: “Mail”)."
                continue
            }
            total += file.ranges.count
            var at = 0
            while at < file.ranges.count {
                if Task.isCancelled { return }
                let span = at ..< Self.batchEnd(file.ranges, from: at)
                at = span.upperBound
                let messages = await Task.detached { file.messages(span) }.value
                let wanted = messages.filter { !$0.skipped }
                chats += messages.count - wanted.count
                done += messages.count - wanted.count
                if wanted.isEmpty { continue }
                var batch: [MboxMessage] = []
                for var message in wanted {
                    message.mailboxIds = await places.mailboxIds(for: message, client: login.client, account: account) { note($0) }
                    batch.append(message)
                }
                guard await importBatch(batch, client: login.client, account: account) else { return }
            }
        }
    }

    /// Import one batch and count what happened; false when the import has to stop.
    private func importBatch(_ batch: [MboxMessage], client: JMAPClient, account: String) async -> Bool {
        do {
            let result = try await client.importMessages(batch, account: account)
            imported += result.imported
            already += result.skipped
            failed += result.failed
            for words in result.errors { note(words) }
            done += batch.count
            if result.overQuota {
                problem = "Your storage is full: " + (result.errors.last ?? "the import stopped.")
                return false
            }
            return true
        } catch {
            problem = error.localizedDescription
            return false
        }
    }

    // MARK: Export

    /// Export a mailbox, or with `mailbox` nil all of an account's mail, as one .mbox file.
    func startExport(to url: URL, mailbox: Mailbox?, login: Login, account: String) {
        begin()
        current = url.lastPathComponent
        task = Task {
            await runExport(to: url, mailbox: mailbox, login: login, account: account)
            end()
        }
    }

    private func runExport(to url: URL, mailbox: Mailbox?, login: Login, account: String) async {
        guard FileManager.default.createFile(atPath: url.path, contents: nil), let out = try? FileHandle(forWritingTo: url) else {
            problem = "The file couldn’t be saved."
            return
        }
        defer { try? out.close() }
        let places = ExportPlaces(boxes: login.mailboxes[account] ?? [])
        var position = 0
        do {
            while !Task.isCancelled {
                let page = try await login.client.exportPage(mailbox: mailbox?.id, account: account, position: position)
                total = page.total
                if page.items.isEmpty { break }
                let raws = try await login.client.rawMessages(page.items.map(\.blobId), account: account)
                if Task.isCancelled { return }
                try out.write(contentsOf: places.entries(page.items, raws: raws))
                done += page.items.count
                position += page.items.count
                if position >= page.total { break }
            }
        } catch {
            problem = error.localizedDescription
        }
    }
}

/// A file being imported: its bytes (mapped, not read in) and where each message is.
struct MboxFile: Sendable {
    let data: Data
    let ranges: [Range<Int>]

    func messages(_ span: Range<Int>) -> [MboxMessage] {
        ranges[span].map { Mbox.describe(Mbox.message(in: data, at: $0)) }
    }
}

/// Where imported mail goes: the account's folders by role, and its labels by name (made when missing, as the web
/// does).
struct ImportPlaces {
    var folders: [String: String] = [:]
    var labels: [String: String] = [:]
    let otherMail: String

    init(boxes: [Mailbox], otherMail: String) {
        self.otherMail = otherMail
        for box in boxes {
            if let role = box.role {
                folders[role] = box.id
            } else {
                labels[box.name.lowercased()] = box.id
            }
        }
    }

    /// The web's folder names are the JMAP roles, but for Spam.
    private func folder(_ name: String?) -> String? {
        guard let name else { return nil }
        return folders[name == "spam" ? "junk" : name]
    }

    /// A message's own folder (or the one for other mail) and its labels. A label that can't be made is left off,
    /// once, with the server's words.
    @MainActor
    mutating func mailboxIds(for message: MboxMessage, client: JMAPClient, account: String, problem: (String) -> Void) async -> [String] {
        var ids = [folder(message.folder) ?? otherMail]
        for name in message.labels {
            let clean = String(name.trimmingCharacters(in: .whitespaces).prefix(60))
            let key = clean.lowercased()
            if clean.isEmpty { continue }
            if let id = labels[key] {
                if !id.isEmpty, !ids.contains(id) { ids.append(id) }
                continue
            }
            do {
                let id = try await client.createLabel(clean, account: account)
                labels[key] = id
                ids.append(id)
            } catch {
                labels[key] = ""
                problem("Couldn’t make the label “\(clean)”: \(error.localizedDescription)")
            }
        }
        return ids
    }
}

/// Where exported mail was: the web's folder name and the label names, from its mailboxes.
struct ExportPlaces {
    var folders: [String: String] = [:]
    var labels: [String: String] = [:]

    init(boxes: [Mailbox]) {
        for box in boxes {
            if let role = box.role {
                folders[box.id] = Self.folder(role)
            } else {
                labels[box.id] = box.name
            }
        }
    }

    /// The web's name for a folder: Spam's role is junk, and snoozed mail comes back to the Inbox.
    private static func folder(_ role: String) -> String {
        switch role {
        case "junk": return "spam"
        case "snoozed": return "inbox"
        default: return role
        }
    }

    /// Each email as an mbox entry with Wren's headers, as the web's export writes them.
    func entries(_ items: [ExportItem], raws: [Data]) -> Data {
        var out = Data()
        for (item, raw) in zip(items, raws) {
            let folder = item.mailboxIds.compactMap { folders[$0] }.first ?? "archive"
            let names = item.mailboxIds.compactMap { labels[$0] }
            let tagged = Mbox.withWrenHeaders(raw, folder: folder, keywords: item.keywords, labels: names)
            out.append(Mbox.entry(raw: tagged, sender: item.from, date: item.receivedAt))
        }
        return out
    }
}
