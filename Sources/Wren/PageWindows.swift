import SwiftUI
import WrenKit

/// The web's other pages, each a window of its own, opened from the Window menu (only for sign-ins that have them).
struct PageWindows: Scene {
    let store: MailStore

    var body: some Scene {
        Window("Contacts", id: "contacts") {
            ContactsWindow()
                .environment(store)
        }
        .defaultSize(width: 860, height: 560)
        .commandsRemoved()
        .handlesExternalEvents(matching: [])

        Window("Calendar", id: "calendar") {
            CalendarWindow()
                .environment(store)
        }
        .defaultSize(width: 900, height: 700)
        .commandsRemoved()
        .handlesExternalEvents(matching: [])

        Window("Packages", id: "packages") {
            PackagesWindow()
                .environment(store)
        }
        .defaultSize(width: 640, height: 600)
        .commandsRemoved()
        .handlesExternalEvents(matching: [])

        Window("Subscriptions", id: "subscriptions") {
            SubscriptionsWindow()
                .environment(store)
        }
        .defaultSize(width: 700, height: 560)
        .commandsRemoved()
        .handlesExternalEvents(matching: [])
    }
}

/// Window → Contacts, Calendar and Wren's other pages, for the sign-ins that have them.
struct PageWindowItems: View {
    let store: MailStore
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let contacts = store.anyLogin(has: Feature.contacts)
        let calendar = store.anyLogin(has: Feature.calendar)
        if contacts {
            Button("Contacts") { openWindow(id: "contacts") }
                .keyboardShortcut("c", modifiers: [.command, .option])
        }
        if calendar {
            Button("Calendar") { openWindow(id: "calendar") }
                .keyboardShortcut("k", modifiers: [.command, .option])
        }
        let packages = store.anyLogin(has: Feature.packages)
        let subscriptions = store.anyLogin(has: Feature.subscriptions)
        if packages {
            Button("Packages") { openWindow(id: "packages") }
        }
        if subscriptions {
            Button("Subscriptions") { openWindow(id: "subscriptions") }
        }
        if contacts || calendar || packages || subscriptions { Divider() }
    }
}
