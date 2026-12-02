import Foundation
import XCTest
@testable import WrenKit

/// Filters, blocked senders, aliases and saved searches: the requests, how answers read, and refusals.
final class FiltersAliasesTests: XCTestCase {
    private static let session: Mock.Reply = [
        "apiUrl": "https://mail.test/jmap/api", "downloadUrl": "", "uploadUrl": "", "username": "ada@wren.test",
        "capabilities": [Capability.core: [:], Capability.mail: [:], Capability.wren: [:]],
        "accounts": ["u1": ["name": "ada@wren.test", "isPersonal": true, "accountCapabilities": [Capability.mail: [:]]]],
    ]

    private func client(_ answer: @escaping (String, JSON) -> JSON, seen: @escaping (String, JSON) -> Void) -> JMAPClient {
        Mock.handler = { request in
            if request.url?.path == "/jmap/session" { return Self.session }
            let body = try JSONDecoder().decode(JSON.self, from: Mock.body(of: request))
            let call = body["methodCalls"]?.array?.first?.array ?? []
            let name = call[0].string ?? ""
            seen(name, call[1])
            return ["methodResponses": [[.string(name), answer(name, call[1]), "0"]]]
        }
        return JMAPClient(server: URL(string: "https://mail.test")!, username: "ada@wren.test", password: "wren_app", http: Mock.session)
    }

    func testFilters() async throws {
        nonisolated(unsafe) var seen: [(String, JSON)] = []
        let c = client({ name, args in
            if name == "Filter/get" {
                return ["list": [["id": "3", "name": "", "enabled": true, "criteria": ["from": "boss@co.com"], "actions": ["star": true, "forwardTo": "x@y.com"], "canEdit": false]]]
            }
            if args["create"] != nil { return ["created": ["filter": ["id": "4"]]] }
            if args["update"] != nil { return ["notUpdated": ["3": ["type": "forbidden", "description": "Filters that forward mail are changed on Wren on the web"]]] }
            return ["destroyed": ["3"]]
        }, seen: { seen.append(($0, $1)) })
        let list = try await c.filters(account: "u1")
        XCTAssertEqual(list[0].criteria.from, "boss@co.com")
        XCTAssertEqual(list[0].actions.forwardTo, "x@y.com")
        XCTAssertFalse(list[0].canEdit)
        XCTAssertEqual(seen[0].1["ids"], .null)

        let new = MailFilter(enabled: true, criteria: .init(subject: " Invoice ", hasAttachment: true), actions: .init(skipInbox: true, star: false, labelId: "mb7"))
        let id = try await c.createFilter(new, account: "u1")
        XCTAssertEqual(id, "4")
        XCTAssertEqual(seen[1].1["create"]?["filter"], ["name": "", "enabled": true, "criteria": ["subject": "Invoice", "hasAttachment": true], "actions": ["skipInbox": true, "labelId": "mb7"]])

        var edited = MailFilter(id: "3", criteria: .init(from: "boss@co.com", subject: "x"), actions: .init(star: false, trash: true))
        let was = MailFilter(id: "3", criteria: .init(from: "boss@co.com"), actions: .init(star: true))
        edited.enabled = false
        do {
            try await c.updateFilter(edited, was: was, account: "u1")
            XCTFail("A refusal is thrown")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Filters that forward mail are changed on Wren on the web")
        }
        XCTAssertEqual(seen[2].1["update"], ["3": ["enabled": false, "criteria/subject": "x", "actions/star": .null, "actions/trash": true]])
        try await c.deleteFilter("3", account: "u1")
        XCTAssertEqual(seen[3].1["destroy"], ["3"])
    }

    func testBlockedSenders() async throws {
        nonisolated(unsafe) var seen: [(String, JSON)] = []
        let c = client({ name, args in
            if name == "BlockedSender/get" {
                return ["list": [["id": "1", "pattern": "a@x.com", "createdAt": "2027-01-20T09:00:00Z"], ["id": "2", "pattern": "@spam.com", "createdAt": "2027-01-21T09:00:00Z"]]]
            }
            if args["create"] != nil { return ["created": ["b": ["id": "5", "pattern": "@x.org", "createdAt": "2027-01-22T09:00:00Z"]]] }
            return ["destroyed": ["1"]]
        }, seen: { seen.append(($0, $1)) })
        let list = try await c.blockedSenders(account: "u1")
        XCTAssertEqual(list.map(\.id), ["2", "1"])
        let made = try await c.blockSender("@X.org", account: "u1")
        XCTAssertEqual(made.pattern, "@x.org")
        XCTAssertEqual(seen[1].1["create"]?["b"], ["pattern": "@X.org"])
        try await c.unblockSender("1", account: "u1")
        XCTAssertEqual(seen[2].1["destroy"], ["1"])
    }

    func testAliases() async throws {
        nonisolated(unsafe) var seen: [(String, JSON)] = []
        let c = client({ name, args in
            if name == "Alias/get" {
                return [
                    "list": [
                        ["id": "m", "address": "ada@wren.test", "name": "Ada", "kind": "mailbox", "own": false, "enabled": true, "throwaway": false, "description": "", "created": "2027-01-01T00:00:00Z", "received": 0, "lastReceived": nil],
                        ["id": "9", "address": "news@wren.test", "name": "News", "kind": "alias", "own": true, "enabled": false, "throwaway": false, "description": "", "created": "2027-01-01T00:00:00Z", "received": 12, "lastReceived": "2027-02-01T10:00:00Z"],
                    ],
                    "domains": ["wren.test", "wren.example"],
                    "policy": ["enabled": true, "limit": 5, "used": 1, "domain": "wren.test", "throwaway": ["enabled": true, "limit": 10, "used": 0]],
                ]
            }
            if args["create"]?["a"]?["throwaway"] != nil { return ["created": ["a": ["id": "10", "address": "shoes-ab12@wren.test", "kind": "alias", "own": true, "throwaway": true]]] }
            if args["create"] != nil { return ["notCreated": ["a": ["type": "overQuota", "description": "You have reached your limit of 5 aliases"]]] }
            return ["updated": ["9": nil]]
        }, seen: { seen.append(($0, $1)) })
        let all = try await c.aliases(account: "u1")
        XCTAssertEqual(all.aliases.count, 2)
        XCTAssertTrue(all.aliases[1].isAlias)
        XCTAssertEqual(all.aliases[1].received, 12)
        XCTAssertNotNil(all.aliases[1].lastReceived)
        XCTAssertNil(all.aliases[0].lastReceived)
        XCTAssertEqual(all.domains, ["wren.test", "wren.example"])
        XCTAssertEqual(all.policy.limit, 5)
        XCTAssertTrue(all.policy.throwaway.enabled)

        let made = try await c.createSignUpAddress(label: "shoes", description: "Newsletter", account: "u1")
        XCTAssertTrue(made.throwaway)
        XCTAssertEqual(seen[1].1["create"]?["a"], ["throwaway": true, "label": "shoes", "description": "Newsletter"])
        do {
            _ = try await c.createAlias(localPart: "news", name: "News", account: "u1")
            XCTFail("A refusal is thrown")
        } catch {
            XCTAssertEqual(error.localizedDescription, "You have reached your limit of 5 aliases")
        }
        XCTAssertEqual(seen[2].1["create"]?["a"], ["localPart": "news", "name": "News"])
        try await c.setAlias("9", enabled: true, account: "u1")
        XCTAssertEqual(seen[3].1["update"], ["9": ["enabled": true]])
    }

    func testSavedSearches() async throws {
        nonisolated(unsafe) var seen: [(String, JSON)] = []
        let c = client({ name, args in
            if name == "SavedSearch/get" {
                return ["list": [["id": "2", "name": "B", "query": "from:b", "position": 1], ["id": "1", "name": "A", "query": "from:a", "position": 0]]]
            }
            if args["create"] != nil { return ["notCreated": ["s": ["type": "invalidProperties", "description": "You already saved that search"]]] }
            return ["updated": ["1": nil], "destroyed": ["1"]]
        }, seen: { seen.append(($0, $1)) })
        let list = try await c.savedSearches(account: "u1")
        XCTAssertEqual(list.map(\.id), ["1", "2"])
        do {
            _ = try await c.createSavedSearch(name: "A", query: "from:a", account: "u1")
            XCTFail("A refusal is thrown")
        } catch {
            XCTAssertEqual(error.localizedDescription, "You already saved that search")
        }
        XCTAssertEqual(seen[1].1["create"]?["s"], ["name": "A", "query": "from:a"])
        try await c.renameSavedSearch("1", to: "Mine", account: "u1")
        XCTAssertEqual(seen[2].1["update"], ["1": ["name": "Mine"]])
        try await c.deleteSavedSearch("1", account: "u1")
        XCTAssertEqual(seen[3].1["destroy"], ["1"])
    }
}
