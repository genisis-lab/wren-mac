import Foundation

/// A saved contact as the Contacts window edits it: the one address, phone, company and note Wren keeps per card.
public struct ContactEntry: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var email: String
    public var phone: String
    public var company: String
    public var notes: String
    /// False for people you've only written to ("recent" cards), which can't be changed or deleted.
    public var saved: Bool

    public init(id: String = "", name: String = "", email: String = "", phone: String = "", company: String = "", notes: String = "", saved: Bool = true) {
        self.id = id
        self.name = name
        self.email = email
        self.phone = phone
        self.company = company
        self.notes = notes
        self.saved = saved
    }

    /// Read a ContactCard as the server answers it.
    init?(card: JSON) {
        guard let id = card["id"]?.string else { return nil }
        func first(_ key: String, _ field: String) -> String {
            (card[key]?.object ?? [:]).sorted { $0.key < $1.key }.compactMap { $0.value[field]?.string }.first ?? ""
        }
        self.init(
            id: id, name: card["name"]?["full"]?.string ?? "", email: first("emails", "address"), phone: first("phones", "number"),
            company: first("organizations", "name"), notes: first("notes", "note"), saved: card["addressBookIds"]?["contacts"]?.bool ?? true
        )
    }

    /// The name shown in lists: the name, else the address.
    public var title: String { name.isEmpty ? email : name }

    /// The card to send when creating this contact.
    func createCard() -> JSON {
        var card: [String: JSON] = ["emails": ["e1": ["address": .string(email)]], "addressBookIds": ["contacts": true]]
        if !name.isEmpty { card["name"] = ["full": .string(name)] }
        if !phone.isEmpty { card["phones"] = ["p1": ["number": .string(phone)]] }
        if !company.isEmpty { card["organizations"] = ["o1": ["name": .string(company)]] }
        if !notes.isEmpty { card["notes"] = ["n1": ["note": .string(notes)]] }
        return .object(card)
    }

    /// Patch paths for what changed from `old`, as ContactCard/set takes them. Nothing for what didn't.
    func patch(from old: ContactEntry) -> [String: JSON] {
        var p: [String: JSON] = [:]
        if name != old.name { p["name/full"] = .string(name) }
        if email != old.email { p["emails/e1/address"] = .string(email) }
        if phone != old.phone { p["phones"] = phone.isEmpty ? .null : ["p1": ["number": .string(phone)]] }
        if company != old.company { p["organizations"] = company.isEmpty ? .null : ["o1": ["name": .string(company)]] }
        if notes != old.notes { p["notes"] = notes.isEmpty ? .null : ["n1": ["note": .string(notes)]] }
        return p
    }
}

/// A person in a group: groups keep addresses, so a member needn't be a saved contact.
public struct GroupMember: Hashable, Sendable {
    public var address: String
    public var name: String?

    public init(address: String, name: String? = nil) {
        self.address = address
        self.name = name
    }
}

public struct ContactGroup: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    /// The members who are saved contacts.
    public var contactIds: [String]
    public var members: [GroupMember]

    public init(id: String = "", name: String, contactIds: [String] = [], members: [GroupMember] = []) {
        self.id = id
        self.name = name
        self.contactIds = contactIds
        self.members = members
    }

    init?(json: JSON) {
        guard let id = json["id"]?.string, let name = json["name"]?.string else { return nil }
        self.init(
            id: id, name: name, contactIds: (json["contactIds"]?.array ?? []).compactMap(\.string),
            members: (json["members"]?.array ?? []).compactMap { m in m["address"]?.string.map { GroupMember(address: $0, name: m["name"]?.string) } }
        )
    }
}

/// What an import did.
public struct ContactImportResult: Equatable, Sendable {
    public var added: Int
    public var updated: Int
    public var skipped: Int

    public init(added: Int, updated: Int, skipped: Int) {
        self.added = added
        self.updated = updated
        self.skipped = skipped
    }

    /// As the web says it: "3 added, 1 updated, 2 skipped" (skipped only when there were some).
    public var summary: String {
        "\(added) added, \(updated) updated" + (skipped > 0 ? ", \(skipped) skipped" : "")
    }
}

extension JMAPClient {
    /// The contacts you saved, by name, as a Wren server lists them (RFC 9610 query, then get).
    public func savedContacts(account: String) async throws -> [ContactEntry] {
        let a = JSON.string(account)
        let r = try await call([
            ("ContactCard/query", ["accountId": a, "filter": ["inAddressBook": "contacts"], "limit": 500]),
            ("ContactCard/get", ["accountId": a, "#ids": ["resultOf": "0", "name": "ContactCard/query", "path": "/ids"]]),
        ])
        let list = (r[1]["list"]?.array ?? []).compactMap { ContactEntry(card: $0) }
        return list.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    /// Save a new contact. Returns the card (an address you already had comes back as that contact, updated).
    public func createContact(_ contact: ContactEntry, account: String) async throws -> ContactEntry {
        let r = try await call([("ContactCard/set", ["accountId": .string(account), "create": ["new": contact.createCard()]])])
        try checkSet(r[0])
        guard let card = r[0]["created"]?["new"], var made = ContactEntry(card: card) else { throw JMAPError.badResponse }
        if made.email.isEmpty { made.email = contact.email }
        return made
    }

    /// Save changes to a contact; `old` is how it was, so only what changed is sent.
    public func updateContact(_ contact: ContactEntry, was old: ContactEntry, account: String) async throws {
        let patch = contact.patch(from: old)
        if patch.isEmpty { return }
        let r = try await call([("ContactCard/set", ["accountId": .string(account), "update": [contact.id: .object(patch)]])])
        try checkSet(r[0])
    }

    public func deleteContacts(ids: [String], account: String) async throws {
        guard !ids.isEmpty else { return }
        let r = try await call([("ContactCard/set", ["accountId": .string(account), "destroy": .array(ids.map(JSON.string))])])
        try checkSet(r[0])
    }

    /// Add a vCard file's people (3.0 or 4.0) to the saved contacts.
    public func importContacts(vcard: String, account: String) async throws -> ContactImportResult {
        let r = try await call([("ContactCard/import", ["accountId": .string(account), "vcard": .string(vcard)])])
        guard let added = r[0]["added"]?.int, let updated = r[0]["updated"]?.int else { throw JMAPError.badResponse }
        return ContactImportResult(added: added, updated: updated, skipped: r[0]["skipped"]?.int ?? 0)
    }

    /// Every saved contact as a vCard 3.0 file's text.
    public func exportContacts(account: String) async throws -> String {
        let r = try await call([("ContactCard/export", ["accountId": .string(account)])])
        guard let text = r[0]["vcard"]?.string else { throw JMAPError.badResponse }
        return text
    }

    public func contactGroups(account: String) async throws -> [ContactGroup] {
        let r = try await call([("ContactGroup/get", ["accountId": .string(account), "ids": .null])])
        let list = (r[0]["list"]?.array ?? []).compactMap { ContactGroup(json: $0) }
        return list.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Make a group of these people (by address).
    public func createGroup(name: String, members: [GroupMember], account: String) async throws -> ContactGroup {
        let body: JSON = ["name": .string(name), "members": .array(members.map(Self.memberJSON))]
        let r = try await call([("ContactGroup/set", ["accountId": .string(account), "create": ["new": body]])])
        try checkSet(r[0])
        guard let made = r[0]["created"]?["new"] else { throw JMAPError.badResponse }
        var group = ContactGroup(json: made) ?? ContactGroup(name: name, members: members)
        if group.id.isEmpty, let id = made["id"]?.string { group.id = id }
        return group
    }

    public func renameGroup(id: String, to name: String, account: String) async throws {
        try await setGroup(update: [id: ["name": .string(name)]], account: account)
    }

    /// Replace a group's people with these (1 to 500).
    public func setGroupMembers(id: String, members: [GroupMember], account: String) async throws {
        try await setGroup(update: [id: ["members": .array(members.map(Self.memberJSON))]], account: account)
    }

    public func deleteGroup(id: String, account: String) async throws {
        let r = try await call([("ContactGroup/set", ["accountId": .string(account), "destroy": [.string(id)]])])
        try checkSet(r[0])
    }

    private func setGroup(update: [String: JSON], account: String) async throws {
        let r = try await call([("ContactGroup/set", ["accountId": .string(account), "update": .object(update)])])
        try checkSet(r[0])
    }

    private static func memberJSON(_ m: GroupMember) -> JSON {
        var o: [String: JSON] = ["address": .string(m.address)]
        if let name = m.name, !name.isEmpty { o["name"] = .string(name) }
        return .object(o)
    }
}
