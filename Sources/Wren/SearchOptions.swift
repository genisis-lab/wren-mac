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
                TextField("Delivered to", text: $fields.deliveredTo)
                TextField("Attachment filename", text: $fields.filename)
                TextField("Has the words", text: $fields.words)
                TextField("Doesn’t have", text: $fields.without)
                TextField("Other search terms", text: $fields.other)
                Picker("Category", selection: $fields.category) {
                    ForEach(SearchFields.categories, id: \.self) { Text($0.title).tag($0.value) }
                }
                Picker("Date within", selection: $fields.within) {
                    ForEach(SearchFields.spans, id: \.self) { Text($0.title).tag($0.value) }
                }
                Picker("Search", selection: $fields.folder) {
                    ForEach(SearchFields.places, id: \.self) { Text($0.title).tag($0.value) }
                }
                Toggle("Has attachment", isOn: $fields.hasAttachment)
                Toggle("Has package", isOn: $fields.hasPackage)
            }
            .formStyle(.columns)
            HStack {
                if fields.tooManyTerms { Text("Limit your search to 24 terms.").foregroundStyle(.secondary) }
                Button("Search") { search(fields.query) }
                    .disabled(fields.tooManyTerms)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 380)
    }
}
