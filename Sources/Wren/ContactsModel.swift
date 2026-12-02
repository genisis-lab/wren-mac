import Foundation
import Observation
import WrenKit

/// What the Contacts window's sidebar has chosen.
enum ContactsPlace: Hashable {
    case all
    case group(String)
}

/// The Contacts window's data for one sign-in: its saved contacts and groups, and the changes made to them.
@MainActor
@Observable
final class ContactsModel {
    var loginId: String?
    var contacts: [ContactEntry] = []
    var groups: [ContactGroup] = []
    var place: ContactsPlace = .all
    var search = ""
    var selection: Set<String> = []
    var loading = false
    var loaded = false
    /// What went wrong, in the server's words, or what just happened ("Contact deleted").
    var problem: String?
    var notice: String?

    /// Prefix of a list row that is a group member without a contact card.
    static let bare = "member:"

    func login(in store: MailStore) -> Login? {
        let all = store.logins(with: Feature.contacts)
        return all.first { $0.id == loginId } ?? all.first
    }

    func reload(_ login: Login) async {
        guard let account = login.personal?.id else { return }
        loading = true
        defer { loading = false }
        do {
            contacts = try await login.client.savedContacts(account: account)
            groups = try await login.client.contactGroups(account: account)
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
        loaded = true
        selection = selection.filter { id in rows.contains { $0.id == id } }
    }

    var group: ContactGroup? {
        if case .group(let id) = place { return groups.first { $0.id == id } }
        return nil
    }

    /// The people the list shows: every contact, or a group's members, narrowed by the search.
    var rows: [ContactEntry] {
        let base = group.map(members(of:)) ?? contacts
        let text = search.trimmingCharacters(in: .whitespaces)
        if text.isEmpty { return base }
        return base.filter { $0.name.localizedCaseInsensitiveContains(text) || $0.email.localizedCaseInsensitiveContains(text) }
    }

    /// A group's people as list rows: the saved contact where there is one, else just the address.
    func members(of group: ContactGroup) -> [ContactEntry] {
        group.members.map { m in
            contacts.first { $0.email.caseInsensitiveCompare(m.address) == .orderedSame }
                ?? ContactEntry(id: Self.bare + m.address, name: m.name ?? "", email: m.address)
        }
    }

    func entries(_ ids: Set<String>) -> [ContactEntry] {
        rows.filter { ids.contains($0.id) }
    }

    // MARK: Contacts

    /// Save a new or changed contact. Returns whether it worked (otherwise `problem` says why).
    func save(_ contact: ContactEntry, was old: ContactEntry?, in login: Login) async -> Bool {
        guard let account = login.personal?.id else { return false }
        do {
            if let old {
                try await login.client.updateContact(contact, was: old, account: account)
            } else {
                _ = try await login.client.createContact(contact, account: account)
            }
            await reload(login)
            return true
        } catch {
            problem = error.localizedDescription
            return false
        }
    }

    func delete(_ ids: [String], in login: Login) async {
        guard let account = login.personal?.id else { return }
        let real = ids.filter { !$0.hasPrefix(Self.bare) }
        do {
            try await login.client.deleteContacts(ids: real, account: account)
            notice = real.count == 1 ? "Contact deleted" : "\(real.count) contacts deleted"
            await reload(login)
        } catch {
            problem = error.localizedDescription
        }
    }

    // MARK: Groups

    private func member(_ c: ContactEntry) -> GroupMember {
        GroupMember(address: c.email, name: c.name.isEmpty ? nil : c.name)
    }

    /// `group`'s people with these added (those already in it stay once).
    func adding(_ people: [ContactEntry], to group: ContactGroup) -> [GroupMember] {
        var seen = Set(group.members.map { $0.address.lowercased() })
        var out = group.members
        for c in people where seen.insert(c.email.lowercased()).inserted { out.append(member(c)) }
        return out
    }

    func addToGroup(_ people: [ContactEntry], _ group: ContactGroup, in login: Login) async {
        await setMembers(adding(people, to: group), of: group, in: login)
    }

    func removeFromGroup(_ people: [ContactEntry], in login: Login) async {
        guard let group else { return }
        let gone = Set(people.map { $0.email.lowercased() })
        await setMembers(group.members.filter { !gone.contains($0.address.lowercased()) }, of: group, in: login)
    }

    func setMembers(_ members: [GroupMember], of group: ContactGroup, in login: Login) async {
        guard let account = login.personal?.id else { return }
        do {
            try await login.client.setGroupMembers(id: group.id, members: members, account: account)
            ContactGroups.shared.forget(login)
            await reload(login)
        } catch {
            problem = error.localizedDescription
        }
    }

    /// Make a group; returns whether it worked.
    func create(group name: String, members: [GroupMember], in login: Login) async -> Bool {
        guard let account = login.personal?.id else { return false }
        do {
            let made = try await login.client.createGroup(name: name, members: members, account: account)
            ContactGroups.shared.forget(login)
            await reload(login)
            place = .group(made.id)
            notice = "Group “\(name)” created. Type its name in To to add everyone."
            return true
        } catch {
            problem = error.localizedDescription
            return false
        }
    }

    /// Change a group's name and, when `members` is given, its people; returns whether it worked.
    func save(group: ContactGroup, name: String, members: [GroupMember]?, in login: Login) async -> Bool {
        guard let account = login.personal?.id else { return false }
        do {
            if name != group.name { try await login.client.renameGroup(id: group.id, to: name, account: account) }
            if let members { try await login.client.setGroupMembers(id: group.id, members: members, account: account) }
            ContactGroups.shared.forget(login)
            await reload(login)
            notice = "Group saved"
            return true
        } catch {
            problem = error.localizedDescription
            return false
        }
    }

    func delete(group: ContactGroup, in login: Login) async {
        guard let account = login.personal?.id else { return }
        do {
            try await login.client.deleteGroup(id: group.id, account: account)
            ContactGroups.shared.forget(login)
            place = .all
            notice = "Group deleted"
            await reload(login)
        } catch {
            problem = error.localizedDescription
        }
    }

    // MARK: Files

    func importFile(_ url: URL, in login: Login) async {
        guard let account = login.personal?.id else { return }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            problem = "That file couldn’t be read as text. Use a vCard (.vcf) file."
            return
        }
        do {
            let result = try await login.client.importContacts(vcard: text, account: account)
            notice = result.summary
            await reload(login)
        } catch {
            problem = error.localizedDescription
        }
    }

    func exportText(from login: Login) async -> String? {
        guard let account = login.personal?.id else { return nil }
        do {
            return try await login.client.exportContacts(account: account)
        } catch {
            problem = error.localizedDescription
            return nil
        }
    }
}

/// Groups for the compose window's To, Cc and Bcc suggestions: a group's name is suggested, and choosing it adds everyone in it.
@MainActor
final class ContactGroups {
    static let shared = ContactGroups()

    private var cache: [String: (at: Date, groups: [ContactGroup])] = [:]
    private var expansions: [String: [EmailAddress]] = [:]
    /// Marks a suggestion as a group rather than a person; no real address starts with it.
    static let marker = "group:"

    func forget(_ login: Login) { cache[login.id] = nil }

    /// Suggestions for the groups whose name has `text` in it.
    func matching(_ text: String, in login: Login) async -> [EmailAddress] {
        guard let account = login.personal?.id, login.personal?.has(Feature.contacts) == true else { return [] }
        if cache[login.id].map({ Date.now.timeIntervalSince($0.at) > 60 }) ?? true {
            let groups = (try? await login.client.contactGroups(account: account)) ?? []
            cache[login.id] = (Date.now, groups)
        }
        let hits = (cache[login.id]?.groups ?? []).filter { $0.name.localizedCaseInsensitiveContains(text) && !$0.members.isEmpty }
        return hits.map { g in
            let key = Self.marker + login.id + ":" + g.id
            expansions[key] = g.members.map { EmailAddress(name: $0.name, email: $0.address) }
            return EmailAddress(name: g.name, email: key)
        }
    }

    /// Everyone in a group suggestion, or nil if it is a person.
    func members(of choice: EmailAddress) -> [EmailAddress]? { expansions[choice.email] }

    /// What the suggestion list says under a group's name.
    func caption(for choice: EmailAddress) -> String? {
        expansions[choice.email].map { $0.count == 1 ? "Group, 1 person" : "Group, \($0.count) people" }
    }
}
