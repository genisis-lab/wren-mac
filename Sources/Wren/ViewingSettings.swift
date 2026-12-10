import SwiftUI
import WrenKit

struct ViewingSettings: View {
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
            Picker("Mark messages as read", selection: $markReadWhen) {
                Text("When opened").tag("open")
                Text("After 3 seconds").tag("delay")
                Text("Never (mark them yourself)").tag("never")
            }
            Toggle("Show the newest message at the top of a conversation", isOn: $newestFirst)
            Toggle("Use dark backgrounds for all messages", isOn: $darkAll)
            note("In Dark Mode, newsletters and receipts are shown dark too.")
            RemoteContentToggle()
            note("Remote images can tell a sender you opened their message. Pictures that only track you are never loaded.")
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
    }
}
