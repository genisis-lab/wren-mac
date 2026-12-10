import SwiftUI
import WrenKit

struct ViewingSettings: View {
    @AppStorage(ReaderTextSize.key) private var textSize = 1.0
    @AppStorage(ListPrefs.showPicturesKey) private var showPictures = ListPrefs.showPicturesDefault
    @AppStorage(ListPrefs.previewLinesKey) private var previewLines = ListPrefs.previewLinesDefault
    @AppStorage(ListPrefs.compactKey) private var compact = ListPrefs.compactDefault
    @AppStorage(ListPrefs.unreadBoldKey) private var unreadBold = ListPrefs.unreadBoldDefault
    @AppStorage("selectNextAfterRemove") private var selectNext = true
    @AppStorage("deleteGoesTo") private var deleteGoesTo = "trash"
    @AppStorage("markReadWhen") private var markReadWhen = "open"
    @AppStorage("conversationNewestFirst") private var newestFirst = false
    @AppStorage("darkAllMessages") private var darkAll = false

    var body: some View {
        Form {
            SyncedSwitches()
            listSection
            readingSection
            messagesSection
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var listSection: some View {
        Section("Message List") {
            Toggle("Show sender pictures", isOn: $showPictures)
            Picker("List Preview", selection: $previewLines) {
                Text("None").tag(0)
                Text("1 Line").tag(1)
                ForEach(2...ListPrefs.previewLinesRange.upperBound, id: \.self) { Text("\($0) Lines").tag($0) }
            }
            Toggle("Compact rows", isOn: $compact)
            Toggle("Show unread messages in bold", isOn: $unreadBold)
        }
    }

    private var readingSection: some View {
        Section("Reading") {
            Toggle("Select the next message after archiving or deleting", isOn: $selectNext)
            Picker("Delete moves messages to", selection: $deleteGoesTo) {
                Text("Trash").tag("trash")
                Text("Archive").tag("archive")
            }
            note("Messages already in the Archive still go to the Trash.")
            Picker("Mark messages as read", selection: $markReadWhen) {
                Text("When opened").tag("open")
                Text("After 3 seconds").tag("delay")
                Text("Never (mark them yourself)").tag("never")
            }
            Toggle("Show the newest message at the top of a conversation", isOn: $newestFirst)
            Toggle("Use dark backgrounds for all messages", isOn: $darkAll)
            note("In Dark Mode, designed mail (newsletters, receipts) is shown dark too. Each message still has its own switch.")
        }
    }

    private var messagesSection: some View {
        Section("Messages") {
            Picker("Message text size", selection: Binding(
                get: { ReaderTextSize.sizes.min { abs($0 - textSize) < abs($1 - textSize) } ?? 1 },
                set: { textSize = $0 }
            )) {
                ForEach(ReaderTextSize.sizes, id: \.self) { size in
                    Text(size == 1 ? "100% (Actual Size)" : "\(Int((size * 100).rounded()))%").tag(size)
                }
            }
            note("Also View → Bigger (⌘+) and Smaller (⌘−).")
            RemoteContentToggle()
            note("Remote images and fonts can tell a sender when you opened their message and roughly where you are. When this is off, each message has a button to load them. Pictures that only track you are never loaded.")
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
    }
}
