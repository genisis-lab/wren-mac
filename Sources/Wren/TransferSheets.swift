import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WrenKit

/// The sheet for File → Import Mailbox… or Mailbox → Export Mailbox….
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
            Text("\(runner.done) of \(runner.total)").foregroundStyle(.secondary).monospacedDigit()
        }
    }
}

struct ImportSheet: View {
    let transfer: MailTransfer
    @Environment(MailStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var runner = TransferRunner()
    @State private var files: [URL] = []
    @State private var folder = ""

    private var folders: [Mailbox] {
        let all = store.login(transfer.login)?.mailboxes[transfer.account] ?? []
        return all.filter { $0.role == "inbox" || $0.role == "archive" || $0.role == nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Import Mailbox").font(.headline)
            Text("Upload an .mbox file. Gmail labels, read and starred state come along, and messages you already have are skipped.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            content
            buttons
        }
        .padding(20)
        .frame(width: 440)
        .onAppear { folder = folders.first { $0.role == "archive" }?.id ?? folders.first?.id ?? "" }
    }

    @ViewBuilder
    private var content: some View {
        if runner.running || runner.finished || runner.stopped || runner.problem != nil {
            TransferProgress(runner: runner)
            Text(status).foregroundStyle(.secondary)
            if let problem = runner.problem { Text(problem).foregroundStyle(.red) }
            if !runner.errors.isEmpty {
                Text("Some messages couldn’t be read: " + runner.errors.prefix(3).joined(separator: "; ")).font(.caption).foregroundStyle(.red)
            }
        } else {
            Picker("Import into", selection: $folder) {
                ForEach(folders) { Text($0.name).tag($0.id) }
            }
            Text(files.isEmpty ? "No file chosen." : files.map(\.lastPathComponent).joined(separator: ", ")).foregroundStyle(.secondary).lineLimit(2)
        }
    }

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
            } else if runner.finished || runner.stopped || runner.problem != nil {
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
        open.allowedContentTypes = ["mbox", "eml"].compactMap { UTType(filenameExtension: $0) } + [.plainText]
        guard open.runModal() == .OK else { return }
        files = open.urls
    }

    private func start() {
        guard let login = store.login(transfer.login) else { return }
        runner.startImport(files: files, into: folder, login: login, account: transfer.account)
    }
}

struct ExportSheet: View {
    let transfer: MailTransfer
    @Environment(MailStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var runner = TransferRunner()

    private var box: Mailbox? {
        store.login(transfer.login)?.mailboxes[transfer.account]?.first { $0.id == transfer.mailbox }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Export Mailbox").font(.headline)
            Text("Save “\(box?.name ?? "Mailbox")” as an .mbox file.").foregroundStyle(.secondary)
            if runner.running || runner.finished || runner.stopped || runner.problem != nil {
                TransferProgress(runner: runner)
                Text(runner.finished ? "Finished" : (runner.stopped ? "Stopped" : "")).foregroundStyle(.secondary)
                if let problem = runner.problem { Text(problem).foregroundStyle(.red) }
            }
            buttons
        }
        .padding(20)
        .frame(width: 440)
    }

    @ViewBuilder
    private var buttons: some View {
        HStack {
            Spacer()
            if runner.running {
                Button("Stop") { runner.stop() }
            } else if runner.finished || runner.stopped || runner.problem != nil {
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            } else {
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save…") { save() }.keyboardShortcut(.defaultAction).disabled(box == nil)
            }
        }
    }

    private func save() {
        guard let box, let login = store.login(transfer.login) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = box.name + ".mbox"
        panel.allowedContentTypes = [UTType(filenameExtension: "mbox") ?? .data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        runner.startExport(to: url, mailbox: box, login: login, account: transfer.account)
    }
}
