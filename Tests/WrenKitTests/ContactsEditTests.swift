import Foundation
import XCTest
@testable import WrenKit

/// Saving contacts and groups, importing and exporting them, as a Wren server takes them.
final class ContactsEditTests: XCTestCase {
    private static let session: Mock.Reply = Mock.Reply(status: 200, json: [
        "apiUrl": "https://mail.test/jmap/api", "downloadUrl": "", "uploadUrl": "", "username": "ada@wren.test",
        "capabilities": [Capability.core: [:], Capability.mail: [:], Capability.contacts: [:], Capability.wren: [:]],
        "accounts": ["u1": ["name": "ada@wren.test", "isPersonal": true, "accountCapabilities": [Capability.mail: [:]]]],
    ])

    /// Runs `body` with a client whose server answers each method call with `answers[name]`, noting the calls it got.
    private func run(_ answers: [String: JSON], _ body: (JMAPClient, @escaping () -> [[JSON]]) async throws -> Void) async throws {
        let client = JMAPClient(server: URL(string: "https://mail.test")!, username: "ada@wren.test", password: "wren_app", http: Mock.session)
        nonisolated(unsafe) var seen: [[JSON]] = []
        Mock.handler = { request in
            if request.url?.path == "/jmap/session" { return Self.session }
            let sent = try JSONDecoder().decode(JSON.self, from: Mock.body(of: request))
            var responses: [JSON] = []
            for call in sent["methodCalls"]?.array ?? [] {
                seen.append(call.array ?? [])
                let name = call.array?[0].string ?? ""
                responses.append([.string(name), answers[name] ?? [:], call.array?[2] ?? "0"])
            }
            return Mock.Reply(status: 200, json: ["methodResponses": .array(responses)])
        }
        _ = try await client.connect()
        try await body(client) { seen }
    }

    func testCreateUpdateAndDeleteAContact() async throws {
        let card: JSON = [
            "id": "K1C1", "addressBookIds": ["contacts": true], "name": ["full": "Grace Hopper"], "emails": ["e1": ["address": "grace@navy.test"]],
            "phones": ["p1": ["number": "555"]], "organizations": ["o1": ["name": "Navy"]], "notes": nil,
        ]
        try await run(["ContactCard/set": ["created": ["new": card], "updated": ["K1C1": nil], "destroyed": ["K1C1"]]]) { client, seen in
            let made = try await client.createContact(
                ContactEntry(name: "Grace Hopper", email: "grace@navy.test", phone: "555", company: "Navy"), account: "u1"
            )
            XCTAssertEqual(made.id, "K1C1")
            XCTAssertEqual(made.company, "Navy")
            XCTAssertEqual(made.notes, "")
            XCTAssertTrue(made.saved)
            var edited = made
            edited.name = "Grace M. Hopper"
            edited.phone = ""
            try await client.updateContact(edited, was: made, account: "u1")
            try await client.updateContact(made, was: made, account: "u1")
            try await client.deleteContacts(ids: ["K1C1"], account: "u1")
            let calls = seen()
            XCTAssertEqual(calls.count, 3)
            XCTAssertEqual(calls[0][1]["create"]?["new"]?["emails"]?["e1"]?["address"]?.string, "grace@navy.test")
            XCTAssertEqual(calls[0][1]["create"]?["new"]?["addressBookIds"]?["contacts"]?.bool, true)
            XCTAssertNil(calls[0][1]["create"]?["new"]?["notes"])
            let patch = calls[1][1]["update"]?["K1C1"]
            XCTAssertEqual(patch?["name/full"]?.string, "Grace M. Hopper")
            XCTAssertEqual(patch?["phones"], .null)
            XCTAssertNil(patch?["emails/e1/address"])
            XCTAssertEqual(calls[2][1]["destroy"]?.array?.compactMap(\.string), ["K1C1"])
        }
    }

    func testSavedContactsListAsKept() async throws {
        let list: JSON = [
            ["id": "K2C1", "addressBookIds": ["contacts": true], "name": ["full": "Zed"], "emails": ["e1": ["address": "z@x.test"]]],
            ["id": "K1C1", "addressBookIds": ["contacts": true], "name": nil, "emails": ["e1": ["address": "ann@x.test"]]],
        ]
        try await run(["ContactCard/query": ["ids": ["K2C1", "K1C1"]], "ContactCard/get": ["list": list]]) { client, seen in
            let all = try await client.savedContacts(account: "u1")
            XCTAssertEqual(all.map(\.title), ["ann@x.test", "Zed"])
            XCTAssertEqual(seen()[0][1]["filter"]?["inAddressBook"]?.string, "contacts")
        }
    }

    func testImportAndExport() async throws {
        try await run([
            "ContactCard/import": ["accountId": "u1", "added": 3, "updated": 1, "skipped": 2],
            "ContactCard/export": ["accountId": "u1", "vcard": "BEGIN:VCARD\r\nEND:VCARD\r\n"],
        ]) { client, seen in
            let result = try await client.importContacts(vcard: "BEGIN:VCARD", account: "u1")
            XCTAssertEqual(result, ContactImportResult(added: 3, updated: 1, skipped: 2))
            XCTAssertEqual(result.summary, "3 added, 1 updated, 2 skipped")
            XCTAssertEqual(ContactImportResult(added: 1, updated: 0, skipped: 0).summary, "1 added, 0 updated")
            let text = try await client.exportContacts(account: "u1")
            XCTAssertTrue(text.hasPrefix("BEGIN:VCARD"))
            XCTAssertEqual(seen()[0][1]["vcard"]?.string, "BEGIN:VCARD")
        }
    }

    func testGroups() async throws {
        let group: JSON = ["id": "G1", "name": "Design", "contactIds": ["K1C1"], "members": [["address": "a@x.test", "name": "A"], ["address": "b@x.test"]]]
        try await run(["ContactGroup/get": ["list": [group]], "ContactGroup/set": ["created": ["new": group], "updated": ["G1": nil], "destroyed": ["G1"]]]) { client, seen in
            let groups = try await client.contactGroups(account: "u1")
            XCTAssertEqual(groups.first?.members, [GroupMember(address: "a@x.test", name: "A"), GroupMember(address: "b@x.test")])
            XCTAssertEqual(groups.first?.contactIds, ["K1C1"])
            let made = try await client.createGroup(name: "Design", members: [GroupMember(address: "a@x.test", name: "A")], account: "u1")
            XCTAssertEqual(made.id, "G1")
            try await client.renameGroup(id: "G1", to: "Team", account: "u1")
            try await client.setGroupMembers(id: "G1", members: [GroupMember(address: "b@x.test")], account: "u1")
            try await client.deleteGroup(id: "G1", account: "u1")
            let calls = seen()
            XCTAssertTrue(calls[0][1]["ids"] == .null)
            XCTAssertEqual(calls[1][1]["create"]?["new"]?["members"]?.array?.first?["name"]?.string, "A")
            XCTAssertNil(calls[1][1]["create"]?["new"]?["contactIds"])
            XCTAssertEqual(calls[2][1]["update"]?["G1"]?["name"]?.string, "Team")
            XCTAssertEqual(calls[3][1]["update"]?["G1"]?["members"]?.array?.count, 1)
            XCTAssertEqual(calls[4][1]["destroy"]?.array?.compactMap(\.string), ["G1"])
        }
    }

    func testARefusalSaysWhy() async throws {
        let refused: JSON = ["notCreated": ["new": ["type": "invalidProperties", "description": "You already have a group with that name"]]]
        try await run(["ContactGroup/set": refused]) { client, _ in
            do {
                _ = try await client.createGroup(name: "Design", members: [GroupMember(address: "a@x.test")], account: "u1")
                XCTFail("should have been refused")
            } catch {
                XCTAssertEqual(error.localizedDescription, "You already have a group with that name")
            }
        }
    }
}
