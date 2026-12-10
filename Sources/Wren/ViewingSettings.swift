import SwiftUI
import WrenKit

struct ViewingSettings: View {
    @AppStorage(ReaderTextSize.key) private var textSize = 1.0

    var body: some View {
        Form {
            SyncedSwitches()
            Picker("Message text size", selection: Binding(
                get: { ReaderTextSize.sizes.min { abs($0 - textSize) < abs($1 - textSize) } ?? 1 },
                set: { textSize = $0 }
            )) {
                ForEach(ReaderTextSize.sizes, id: \.self) { size in
                    Text(size == 1 ? "100% (Actual Size)" : "\(Int((size * 100).rounded()))%").tag(size)
                }
            }
            Text("Also View → Bigger (⌘+) and Smaller (⌘−).")
                .font(.caption)
                .foregroundStyle(.secondary)
            RemoteContentToggle()
            Text("Remote images and fonts can tell a sender when you opened their message and roughly where you are. When this is off, each message has a button to load them. Pictures that only track you are never loaded.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }
}
