import Foundation
import XCTest
@testable import WrenKit

/// What a newer Wren shares with apps beyond JMAP (its extension's `features`), and the Mac asking only for what it has.
final class WrenFeaturesTests: XCTestCase {
    private static let everything: JSON = .array([
        "images", "avatars", "categories", "labelColors", "threadActions", "safety", "codes", "privateLinks", "nudges", "report", "sendNow",
        "retry", "savedReplies", "settings", "vacationContactsOnly",
    ])

    private static func session(features: JSON?) -> Mock.Reply {
        var wren: [String: JSON] = ["canSend": true, "preferences": true]
        if let features { wren["features"] = features }
        return Mock.Reply(status: 200, json: [
            "apiUrl": "https://mail.test/jmap/api", "downloadUrl": "", "uploadUrl": "", "username": "ada@wren.test",
            "capabilities": [Capability.core: [:], Capability.mail: [:], Capability.wren: features == nil ? [:] : ["avatarUrl": "https://mail.test/jmap/avatar/{accountId}/{address}"]],
            "accounts": [
                "u1": ["name": "ada@wren.test", "isPersonal": true, "accountCapabilities": [Capability.mail: [:], Capability.wren: .object(wren)]],
                "u2": ["name": "team@wren.test", "isPersonal": false, "accountCapabilities": [Capability.mail: [:], Capability.wren: ["canSend": true]]],
            ],
        ])
    }

    func testFeaturesComeFromTheSession() async throws {
        let client = JMAPClient(server: URL(string: "https://mail.test")!, username: "ada@wren.test", password: "wren_app", http: Mock.session)
        Mock.handler = { _ in Self.session(features: Self.everything) }
        let session = try await client.connect()
        XCTAssertTrue(session.mailAccounts[0].has(Feature.images))
        XCTAssertTrue(session.mailAccounts[0].has(Feature.savedReplies))
        XCTAssertEqual(session.mailAccounts[1].features, [])
        XCTAssertEqual(session.avatarUrl, "https://mail.test/jmap/avatar/{accountId}/{address}")
        // Accounts kept on disk by earlier versions have none until the server is asked again.
        let old = try JSONDecoder().decode(Account.self, from: Data(#"{"id":"u1","name":"ada@wren.test","isPersonal":true,"capabilities":[]}"#.utf8))
        XCTAssertEqual(old.features, [])
        let kept = try JSONDecoder().decode(Account.self, from: JSONEncoder().encode(session.mailAccounts[0]))
        XCTAssertEqual(kept.features, session.mailAccounts[0].features)
    }

    func testWhatEachPartAsksFor() {
        XCTAssertEqual(Feature.listProperties([]), [])
        XCTAssertEqual(Feature.readerProperties([]), [])
        let all = Set(Self.everything.array!.compactMap(\.string))
        XCTAssertEqual(Feature.listProperties(all), ["category", "muted", "followUpAt", "nudged", "code"])
        XCTAssertEqual(
            Feature.readerProperties(all),
            ["category", "muted", "followUpAt", "nudged", "code", "images", "spoofWarning", "authResults", "spamScore", "deliveredTo", "sentBy", "privateLink"]
        )
        // A self-hosted Wren loads pictures directly, so it doesn't list "images".
        XCTAssertFalse(Feature.readerProperties(all.subtracting([Feature.images])).contains("images"))
    }

    /// Naming a property an older server doesn't know fails the whole request, so the new ones are asked for only
    /// where the account lists them.
    func testOnlyAsksAServerForWhatItHas() async throws {
        for features in [Self.everything, nil] {
            let client = JMAPClient(server: URL(string: "https://mail.test")!, username: "ada@wren.test", password: "wren_app", http: Mock.session)
            nonisolated(unsafe) var asked: [String: [String]] = [:]
            Mock.handler = { request in
                if request.url?.path == "/jmap/session" { return Self.session(features: features) }
                let body = try JSONDecoder().decode(JSON.self, from: Mock.body(of: request))
                var responses: [JSON] = []
                for call in body["methodCalls"]?.array ?? [] {
                    let name = call.array?[0].string ?? ""
                    asked[name] = call.array?[1]["properties"]?.array?.compactMap(\.string)
                    responses.append([.string(name), ["list": [], "ids": [], "total": 0, "notFound": []], call.array?[2] ?? "0"])
                }
                return Mock.Reply(status: 200, json: ["methodResponses": .array(responses)])
            }
            _ = try await client.mailboxes(account: "u1")
            XCTAssertEqual(asked["Mailbox/get"]?.contains("color"), features != nil)
            _ = try await client.conversation(account: "u1", threadId: "T1")
            XCTAssertEqual(asked["Email/get"]?.contains("spoofWarning"), features != nil)
            XCTAssertEqual(asked["Email/get"]?.contains("images"), features != nil)
            _ = try await client.emails(["M1"], account: "u1")
            XCTAssertEqual(asked["Email/get"]?.contains("category"), features != nil)
            XCTAssertEqual(asked["Email/get"]?.contains("images"), false)
        }
    }

    func testTheNewDetailsRead() throws {
        let email = try ([
            "id": "M1", "threadId": "T1", "mailboxIds": ["inbox": true], "keywords": [:],
            "images": ["https://example.com/a.png": "https://mail.test/api/img/abc?u=https%3A%2F%2Fexample.com%2Fa.png"],
            "category": "updates", "muted": true, "followUpAt": "2027-01-20T09:00:00Z", "nudged": false, "code": "482913",
            "spoofWarning": true, "authResults": ["spf": "fail", "dkim": "none", "dmarc": "fail", "reasons": "SPF failed"], "spamScore": 6.5,
            "deliveredTo": "shop@wren.test", "sentBy": ["name": "Grace", "email": "grace@wren.test"],
            "privateLink": ["days": 7, "expiresAt": "2027-01-22T09:00:00Z"],
        ] as JSON).decode(Email.self)
        XCTAssertEqual(email.images?.count, 1)
        XCTAssertEqual(email.category, "updates")
        XCTAssertEqual(email.muted, true)
        XCTAssertEqual(email.followUpAt, Date(timeIntervalSince1970: 1_800_435_600))
        XCTAssertEqual(email.code, "482913")
        XCTAssertEqual(email.authResults?["dmarc"], "fail")
        XCTAssertEqual(email.spamScore, 6.5)
        XCTAssertEqual(email.sentBy, EmailAddress(name: "Grace", email: "grace@wren.test"))
        XCTAssertEqual(email.privateLink?.days, 7)
        // From a server without them: all nil, as before.
        let plain = try (["id": "M2", "threadId": "T1", "mailboxIds": ["inbox": true], "keywords": [:], "privateLink": nil] as JSON).decode(Email.self)
        XCTAssertNil(plain.category)
        XCTAssertNil(plain.privateLink)

        let label = try (["id": "L1C1", "name": "Work", "role": nil, "sortOrder": 0, "totalEmails": 1, "unreadEmails": 0, "color": "#0a7ea4"] as JSON).decode(Mailbox.self)
        XCTAssertEqual(label.color, "#0a7ea4")
        let kept = try JSONDecoder().decode(Mailbox.self, from: JSONEncoder().encode(label))
        XCTAssertEqual(kept.color, "#0a7ea4")
    }

    func testSettingsThatFollowTheAccount() throws {
        let json: JSON = [
            "id": "singleton", "defaultFrom": "", "signature": "", "signatures": [:], "signatureOnReplies": true,
            "undoSendSeconds": 10, "showImages": "ask", "inboxTabs": true, "senderPictures": false,
            "forwardingTo": "ada@elsewhere.example", "sendingPaused": false, "retention": ["trashDays": 30, "spamDays": 14],
        ]
        let prefs = try json.decode(Preferences.self)
        XCTAssertEqual(prefs.undoSendSeconds, 10)
        XCTAssertEqual(prefs.inboxTabs, true)
        XCTAssertEqual(prefs.forwardingTo, "ada@elsewhere.example")
        XCTAssertEqual(prefs.retention, Preferences.Retention(trashDays: 30, spamDays: 14))
        var changed = prefs
        changed.undoSendSeconds = 45
        changed.showImages = "always"
        changed.forwardingTo = nil
        // Only what changed, and never what's changed on the web only.
        XCTAssertEqual(changed.patch(from: prefs), ["undoSendSeconds": 30, "showImages": "always"])
        // An older server has none of them: nothing to send, and the Mac's own settings stand in.
        let old = try (["defaultFrom": "", "signature": ""] as JSON).decode(Preferences.self)
        XCTAssertNil(old.undoSendSeconds)
        XCTAssertNil(old.inboxTabs)
        XCTAssertEqual(old.patch(from: old), [:])
    }
}
