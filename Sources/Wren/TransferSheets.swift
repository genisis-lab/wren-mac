import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WrenKit

/// The sheet for File → Import Mail… and Export All Mail…, or Mailbox → Export Mailbox….
struct TransferSheet: View {
    let transfer: MailTransfer

    var body: some View {
        if transfer.kind == .importing {
            ImportSheet(transfer: transfer)
        } else {
            ExportSheet(transfer: transfer)
        }
    }
}

/// The bar and numbers shared by both sheets.
private struct TransferProgress: View {
    let runner: TransferRunner

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(runner.current).lineLimit(1).truncationMode(.middle)
            ProgressView(value: Double(runner.done), total: Double(max(runner.total, 1)))
            Text(count).foregroundStyle(.secondary).monospacedDigit()
        }
    }

    private var count: String { "\(runner.done) of \(runner.total)" }
}

extension TransferRunner {
    /// Whether it has begun, so the sheet shows progress instead of its choices.
    var started: Bool { running || finished || stopped || problem != nil }
}

struct ImportSheet: View {
    let transfer: MailTransfer
    @Environment(MailStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var runner = TransferRunner()
    @State private var files: [URL] = []
    @State private var folder = ""

    /// Any file (Thunderbird's mbox files have no extension), or an Apple Mail export, which is a folder.
    private static let fileTypes: [UTType] = [.data, .directory]

    private var folders: [Mailbox] {
        let all = store.login(transfer.login)?.mailboxes[transfer.account] ?? []
        return all.filter { $0.role == "inbox" || $0.role == "archive" || $0.role == nil }
    }

    /// The sign-in's address, when there are several to tell apart.
    private var accountName: String? {
        store.logins.count > 1 ? store.login(transfer.login)?.username : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Import Mail").font(.headline)
            Text("Upload an .mbox file (Gmail Takeout, Thunderbird, Apple Mail). Gmail labels, read and starred state come along, and messages you already have are skipped.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let accountName { LabeledContent("Account", value: accountName) }
            if runner.started { progress } else { choices }
            buttons
        }
        .padding(20)
        .frame(width: 460)
        .interactiveDismissDisabled(runner.running)
        .onAppear { folder = folders.first { $0.role == "archive" }?.id ?? folders.first?.id ?? "" }
    }

    @ViewBuilder
    private var choices: some View {
        Picker("Mail from other apps goes to", selection: $folder) {
            ForEach(folders) { Text($0.name).tag($0.id) }
        }
        Text(fileList).foregroundStyle(.secondary).lineLimit(2)
    }

    private var fileList: String {
        files.isEmpty ? "No file chosen." : files.map(\.lastPathComponent).joined(separator: ", ")
    }

    @ViewBuilder
    private var progress: some View {
        TransferProgress(runner: runner)
        Text(status).foregroundStyle(.secondary)
        if let problem = runner.problem { Text(problem).foregroundStyle(.red) }
        if !runner.errors.isEmpty {
            Text(errorList).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var errorList: String { runner.errors.prefix(3).joined(separator: "\n") }

    private var status: String {
        let lead = runner.running ? "" : (runner.stopped ? "Stopped · " : (runner.finished ? "Finished · " : ""))
        return lead + runner.summary
    }

    @ViewBuilder
    private var buttons: some View {
        HStack {
            Spacer()
            if runner.running {
                Button("Stop") { runner.stop() }
            } else if runner.started {
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            } else {
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Choose Files…") { choose() }
                Button("Import") { start() }.keyboardShortcut(.defaultAction).disabled(files.isEmpty || folder.isEmpty)
            }
        }
    }

    private func choose() {
        let open = NSOpenPanel()
        open.allowsMultipleSelection = true
        open.canChooseDirectories = true
        open.allowedContentTypes = Self.fileTypes
        guard open.runModal() == .OK else { return }
        files = open.urls
    }

    private func start() {
        guard let login = store.login(transfer.login) else { return }
        runner.startImport(files: files, otherMail: folder, login: login, account: transfer.account)
    }
}

struct ExportSheet: View {
    let transfer: MailTransfer
    @Environment(MailStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var runner = TransferRunner()

    /// The mailbox being exported; nil for all mail.
    private var box: Mailbox? {
        guard let id = transfer.mailbox else { return nil }
        return store.login(transfer.login)?.mailboxes[transfer.account]?.first { $0.id == id }
    }

    private var everything: Bool { transfer.mailbox == nil }

    private var title: String { everything ? "Export All Mail" : "Export Mailbox" }

    private var explanation: String {
        if everything {
            return "Save all your mail as one .mbox file, which most mail apps can open. Folders, labels and stars are kept, so it imports back into Wren as it was."
        }
        return "Save “\(box?.name ?? "Mailbox")” as an .mbox file. Folders, labels and stars are kept."
    }

    private var accountName: String? {
        store.logins.count > 1 ? store.login(transfer.login)?.username : nil
    }

    private var state: String { runner.finished ? "Finished" : (runner.stopped ? "Stopped" : "") }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.headline)
            Text(explanation).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let accountName { LabeledContent("Account", value: accountName) }
            if runner.started {
                TransferProgress(runner: runner)
                Text(state).foregroundStyle(.secondary)
                if let problem = runner.problem { Text(problem).foregroundStyle(.red) }
            }
            buttons
        }
        .padding(20)
        .frame(width: 460)
        .interactiveDismissDisabled(runner.running)
    }

    @ViewBuilder
    private var buttons: some View {
        HStack {
            Spacer()
            if runner.running {
                Button("Stop") { runner.stop() }
            } else if runner.started {
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            } else {
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save…") { save() }.keyboardShortcut(.defaultAction).disabled(!everything && box == nil)
            }
        }
    }

    private func save() {
        guard let login = store.login(transfer.login), everything || box != nil else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = (box?.name ?? "Wren Mail") + ".mbox"
        panel.allowedContentTypes = [UTType(filenameExtension: "mbox") ?? .data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        runner.startExport(to: url, mailbox: box, login: login, account: transfer.account)
    }
}
