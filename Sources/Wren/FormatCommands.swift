import SwiftUI

/// The message window in front, for the Format menu.
struct ComposeFormat {
    let editor: EditorController
    /// The formatting bar is showing.
    let showsBar: Bool
    /// Text can be formatted (not while the message is being sent or is encrypted).
    let canFormat: Bool
    let toggleBar: () -> Void
}

extension FocusedValues {
    @Entry var composeFormat: ComposeFormat?
}

/// The Format menu: formatting for the message window in front, and Insert Picture….
struct FormatCommands: Commands {
    var body: some Commands {
        CommandMenu("Format") { FormatMenuItems() }
    }
}

struct FormatMenuItems: View {
    @FocusedValue(\.composeFormat) private var format

    private var canFormat: Bool { format?.canFormat ?? false }

    var body: some View {
        Button(format?.showsBar == true ? "Hide Formatting" : "Show Formatting") { format?.toggleBar() }
            .keyboardShortcut("t", modifiers: [.command, .shift])
            .disabled(format == nil)
        Divider()
        // The editor's page has no shortcuts of its own for these, so there's one copy of each.
        Button("Bold") { format?.editor.run("bold") }
            .keyboardShortcut("b", modifiers: .command)
            .disabled(!canFormat)
        Button("Italic") { format?.editor.run("italic") }
            .keyboardShortcut("i", modifiers: .command)
            .disabled(!canFormat)
        Button("Underline") { format?.editor.run("underline") }
            .keyboardShortcut("u", modifiers: .command)
            .disabled(!canFormat)
        Button("Strikethrough") { format?.editor.run("strikeThrough") }
            .disabled(!canFormat)
        Divider()
        Button("Bulleted List") { format?.editor.run("insertUnorderedList") }
            .keyboardShortcut("7", modifiers: [.command, .shift])
            .disabled(!canFormat)
        Button("Numbered List") { format?.editor.run("insertOrderedList") }
            .keyboardShortcut("8", modifiers: [.command, .shift])
            .disabled(!canFormat)
        Button("Quote") { format?.editor.toggleQuote() }
            .keyboardShortcut("'", modifiers: .command)
            .disabled(!canFormat)
        Divider()
        Button("Remove Formatting") { format?.editor.run("removeFormat") }
            .disabled(!canFormat)
        Divider()
        InsertPictureCommand()
    }
}
