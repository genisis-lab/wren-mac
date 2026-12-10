import SwiftUI

/// View → Show Sender Pictures, List Preview, Compact Rows and Sort By, as in Mail.
struct ListViewCommands: Commands {
    let store: MailStore
    @AppStorage(ListPrefs.showPicturesKey) private var showPictures = ListPrefs.showPicturesDefault
    @AppStorage(ListPrefs.previewLinesKey) private var previewLines = ListPrefs.previewLinesDefault
    @AppStorage(ListPrefs.compactKey) private var compact = ListPrefs.compactDefault
    @AppStorage(ListPrefs.sortKey) private var sortName = ListPrefs.sortDefault
    @AppStorage(ListPrefs.newestFirstKey) private var newestFirst = ListPrefs.newestFirstDefault

    private var signedIn: Bool { store.phase == .signedIn }
    private var sort: ListSort { ListSort(rawValue: sortName) ?? .date }

    var body: some Commands {
        CommandGroup(after: .sidebar) {
            Divider()
            Menu("Sort By") {
                Picker("Sort By", selection: sortBinding) {
                    ForEach(ListSort.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
                Divider()
                Picker("Order", selection: orderBinding) {
                    Text(newestLabel).tag(true)
                    Text(oldestLabel).tag(false)
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
            .disabled(!signedIn)
            Toggle("Show Sender Pictures", isOn: $showPictures)
            Menu("List Preview") {
                Picker("List Preview", selection: $previewLines) {
                    Text("None").tag(0)
                    Text("1 Line").tag(1)
                    ForEach(2...5, id: \.self) { Text("\($0) Lines").tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
            Toggle("Compact Rows", isOn: $compact)
            Divider()
        }
    }

    /// "Newest First" for dates, "A to Z" for names and subjects, "Largest First" for sizes.
    private var newestLabel: String { sort.orderTitles.usual }
    private var oldestLabel: String { sort.orderTitles.other }

    private var sortBinding: Binding<ListSort> {
        Binding(get: { sort }, set: { chosen in
            sortName = chosen.rawValue
            Task { await store.setListSort(chosen, newestFirst: newestFirst) }
        })
    }

    private var orderBinding: Binding<Bool> {
        Binding(get: { newestFirst }, set: { newest in
            newestFirst = newest
            Task { await store.setListSort(sort, newestFirst: newest) }
        })
    }
}
