import AppKit
import QuickLook
import SwiftUI
import WrenKit

/// Quick Look over every file of a message: downloaded to temporary copies first, as the tiles do for one.
@MainActor
@Observable
final class AttachmentPreviewer {
    var urls: [URL] = []
    var current: URL?

    func show(_ files: [BodyPart], store: MailStore, place: MailboxRef?) {
        guard !files.isEmpty else { return }
        Task {
            do {
                var copies: [URL] = []
                for file in files { copies.append(try await store.temporaryFile(file, in: place)) }
                urls = copies
                current = copies.first
            } catch {
                store.alert = error.localizedDescription
            }
        }
    }
}

/// The message in front has files: what File → Save Attachments… and Quick Look Attachments do.
struct AttachmentActions {
    let save: () -> Void
    let quickLook: () -> Void
}

extension FocusedValues {
    @Entry var attachmentActions: AttachmentActions?
}

/// File → Save Attachments… and Quick Look Attachments, for the message the reader shows.
struct AttachmentCommands: View {
    @FocusedValue(\.attachmentActions) private var actions

    var body: some View {
        Button("Save Attachments…") { actions?.save() }
            .disabled(actions == nil)
        Button("Quick Look Attachments") { actions?.quickLook() }
            .disabled(actions == nil)
    }
}

/// Keeps a Quick Look panel for a set of files, and publishes File-menu actions for them when asked to.
struct AttachmentTools: ViewModifier {
    let files: [BodyPart]
    let place: MailboxRef?
    let previewer: AttachmentPreviewer
    let store: MailStore
    var publishes = false

    func body(content: Content) -> some View {
        if publishes {
            previewing(content).focusedSceneValue(\.attachmentActions, files.isEmpty ? nil : actions)
        } else {
            previewing(content)
        }
    }

    private func previewing(_ content: Content) -> some View {
        let selection = Binding<URL?>(get: { previewer.current }, set: { previewer.current = $0 })
        return content.quickLookPreview(selection, in: previewer.urls)
    }

    private var actions: AttachmentActions {
        AttachmentActions(
            save: { store.saveAttachments(files, in: place) },
            quickLook: { previewer.show(files, store: store, place: place) }
        )
    }
}

/// The paperclip in a message's header: how many files it has, and a menu to save, preview or open them.
struct AttachmentsMenu: View {
    let files: [BodyPart]
    let place: MailboxRef?
    let previewer: AttachmentPreviewer
    @Environment(MailStore.self) private var store

    var body: some View {
        Menu {
            Button("Save All…") { store.saveAttachments(files, in: place) }
            Button("Quick Look") { previewer.show(files, store: store, place: place) }
            Divider()
            ForEach(files, id: \.self) { file in
                Button(file.name ?? "Attachment") { Task { await store.openAttachment(file, in: place) } }
            }
        } label: {
            Label("\(files.count)", systemImage: "paperclip")
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(files.count == 1 ? "1 attachment" : "\(files.count) attachments")
        .accessibilityLabel("Attachments")
    }
}

/// The floating capsule of buttons over a message's header when the pointer is on it.
struct HoverActions: View {
    let email: Email
    let place: MailboxRef?
    let attachments: [BodyPart]
    let previewer: AttachmentPreviewer
    let trash: () -> Void
    @Environment(MailStore.self) private var store
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        HStack(spacing: 10) {
            if !attachments.isEmpty { AttachmentsMenu(files: attachments, place: place, previewer: previewer) }
            iconButton("trash", "Move to Trash", trash)
            iconButton("arrowshape.turn.up.left", "Reply") { open(store.replyDraft(to: email, all: false, in: place)) }
            iconButton("arrowshape.turn.up.left.2", "Reply All") { open(store.replyDraft(to: email, all: true, in: place)) }
            iconButton("arrowshape.turn.up.right", "Forward") { open(store.forwardDraft(of: email, in: place)) }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .modifier(CapsuleGlass())
    }

    private func open(_ draft: Draft?) {
        if let draft { openWindow(id: "compose", value: draft) }
    }

    private func iconButton(_ symbol: String, _ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol) }
            .buttonStyle(.borderless)
            .help(title)
            .accessibilityLabel(title)
    }
}

/// Liquid Glass on macOS 26, a material capsule before.
struct CapsuleGlass: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content.glassEffect(.regular, in: Capsule())
        } else {
            content.background(.regularMaterial, in: Capsule())
        }
    }
}
