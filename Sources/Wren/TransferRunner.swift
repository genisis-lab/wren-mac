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

    /// The web's summary line.
    var summary: String {
        var parts = ["\(imported) imported", "\(already) already here"]
        if chats > 0 { parts.append("\(chats) chats/drafts skipped") }
        if failed > 0 { parts.append("\(failed) failed") }
        return parts.joined(separator: " · ")
    }

    // MARK: Import

    func startImport(files: [URL], into mailbox: String, login: Login, account: String) {
        begin()
        task = Task {
            await runImport(files: files, mailbox: mailbox, client: login.client, account: account)
            end()
            await MailStore.shared.refresh(login)
        }
    }

    private func runImport(files: [URL], mailbox: String, client: JMAPClient, account: String) async {
        for file in files {
            if Task.isCancelled { return }
            current = file.lastPathComponent
            let read = await Task.detached { () -> [MboxMessage]? in
                guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return nil }
                return Mbox.messages(in: data)
            }.value
            guard let all = read else {
                failed += 1
                errors.append("\(file.lastPathComponent) couldn’t be read.")
                continue
            }
            let messages = all.filter { !$0.skipped }
            chats += all.count - messages.count
            total += messages.count
            if all.isEmpty { problem = "No messages found. Choose an .mbox file (in Google Takeout: “Mail”)." }
            var at = 0
            while at < messages.count {
                if Task.isCancelled { return }
                let batch = Array(messages[at ..< min(at + JMAPClient.importLimit, messages.count)])
                at += batch.count
                do {
                    let result = try await client.importMessages(batch, into: mailbox, account: account)
                    imported += result.imported
                    already += result.skipped
                    failed += result.failed
                    errors.append(contentsOf: result.errors.filter { !errors.contains($0) })
                    done += batch.count
                    if result.overQuota { problem = "Your storage is full: " + (result.errors.last ?? "stopped."); return }
                } catch {
                    problem = error.localizedDescription
                    return
                }
            }
        }
    }

    // MARK: Export

    func startExport(to url: URL, mailbox: Mailbox, login: Login, account: String) {
        begin()
        current = url.lastPathComponent
        task = Task {
            await runExport(to: url, mailbox: mailbox, client: login.client, account: account)
            end()
        }
    }

    private static func folder(_ role: String?) -> String {
        switch role {
        case "inbox": "inbox"
        case "sent": "sent"
        case "junk": "spam"
        case "trash": "trash"
        case "drafts": "drafts"
        default: "archive"
        }
    }

    private func runExport(to url: URL, mailbox: Mailbox, client: JMAPClient, account: String) async {
        guard FileManager.default.createFile(atPath: url.path, contents: nil), let out = try? FileHandle(forWritingTo: url) else {
            problem = "The file couldn’t be saved."
            return
        }
        defer { try? out.close() }
        let folder = Self.folder(mailbox.role)
        let labels = mailbox.role == nil ? [mailbox.name] : []
        var position = 0
        do {
            while !Task.isCancelled {
                let page = try await client.exportPage(mailbox: mailbox.id, account: account, position: position)
                total = page.total
                if page.items.isEmpty { break }
                for item in page.items {
                    if Task.isCancelled { return }
                    let raw = try await client.rawMessage(blobId: item.blobId, account: account)
                    let tagged = Mbox.withWrenHeaders(raw, folder: folder, keywords: item.keywords, labels: labels)
                    try out.write(contentsOf: Mbox.entry(raw: tagged, sender: item.from, date: item.receivedAt))
                    done += 1
                }
                position += page.items.count
                if position >= page.total { break }
            }
        } catch {
            problem = error.localizedDescription
        }
    }
}
