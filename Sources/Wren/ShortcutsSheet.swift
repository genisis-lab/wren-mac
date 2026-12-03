import SwiftUI
import WrenKit

/// Help → Keyboard Shortcuts…: the web's one-key shortcuts and the Mac's own, from the list the key handler uses.
struct ShortcutsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("keyboardShortcuts") private var on = true

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Keyboard Shortcuts").font(.title2.weight(.semibold))
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    HStack(alignment: .top, spacing: 32) {
                        ShortcutGroup(group: .navigation)
                        ShortcutGroup(group: .actions)
                    }
                    ShortcutGroup(group: .mac)
                    if !on {
                        Text("The one-key shortcuts are off. Turn them on in Settings, General.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 640, height: 520)
    }
}

private struct ShortcutGroup: View {
    let group: ShortcutInfo.Group

    private var rows: [ShortcutInfo] {
        // "/" needs macOS 15 to reach the search field.
        Shortcuts.rows(in: group).filter { row in
            if #available(macOS 15, *) { return true } else { return !row.needsMacOS15 }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(group.rawValue.uppercased())
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            ForEach(rows, id: \.self) { row in
                HStack(spacing: 8) {
                    Text(row.title)
                    Spacer(minLength: 8)
                    ForEach(Array(row.keys.enumerated()), id: \.offset) { _, key in
                        if Shortcuts.joiners.contains(key) {
                            Text(key).font(.caption).foregroundStyle(.tertiary)
                        } else {
                            Text(key)
                                .font(.system(.caption, design: .monospaced))
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
                        }
                    }
                }
                .font(.callout)
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
