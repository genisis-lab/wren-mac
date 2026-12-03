import Foundation
import WrenKit

/// Which sign-ins' own accounts offer one of Wren's newer pages (contacts, calendar and the rest), for the windows
/// and menu items that show only then.
extension MailStore {
    /// The sign-ins whose personal account lists `feature`, in the order they were added.
    func logins(with feature: String) -> [Login] {
        logins.filter { $0.personal?.has(feature) == true }
    }

    /// Whether any sign-in's personal account lists `feature`.
    func anyLogin(has feature: String) -> Bool { !logins(with: feature).isEmpty }
}
