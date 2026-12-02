import SwiftUI
import WrenKit

/// The toolbar's Search Options button, by the search field: a panel of fields that writes a search in the web's
/// words (from:, to:, subject:, has:attachment, newer_than:, in:), as the web's search options do.
struct SearchOptionsButton: View {
    @Environment(MailStore.self) private var store
    @State private var showing = false

    var body: some View {
        Button {
            showing.toggle()
        } label: {
            Label("Search Options", systemImage: "slider.horizontal.3")
        }
        .help("Search Options")
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            SearchOptionsForm(fields: SearchFields(parsing: store.search)) { query in
                showing = false
                // The panel says where to look itself, so the search starts from all mail, as on the web.
                store.searchScope = .everywhere
                store.search = query
            }
        }
    }
}

/// The panel: started from the search in the field; Search writes its own search back.
private struct SearchOptionsForm: View {
    @State var fields: SearchFields
    let search: (String) -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 16) {
            Form {
                TextField("From", text: $fields.from)
                TextField("To", text: $fields.to)
                TextField("Subject", text: $fields.subject)
                TextField("Has the words", text: $fields.words)
                TextField("Doesn’t have", text: $fields.without)
                Picker("Date within", selection: $fields.within) {
                    ForEach(SearchFields.spans, id: \.self) { Text($0.title).tag($0.value) }
                }
                Picker("Search", selection: $fields.folder) {
                    ForEach(SearchFields.places, id: \.self) { Text($0.title).tag($0.value) }
                }
                Toggle("Has attachment", isOn: $fields.hasAttachment)
            }
            .formStyle(.columns)
            Button("Search") { search(fields.query) }
                .keyboardShortcut(.defaultAction)
        }
        .padding(20)
        .frame(width: 380)
    }
}
