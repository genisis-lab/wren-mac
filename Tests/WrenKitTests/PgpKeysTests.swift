import Foundation
import XCTest
@testable import WrenKit

/// Other people's keys, the key backup and the published key, over Wren's PgpKey, PgpBackup and PgpPublished methods.
final class PgpKeysTests: XCTestCase {
    private static let session: Mock.Reply = [
        "apiUrl": "https://mail.test/jmap/api", "downloadUrl": "", "uploadUrl": "", "username": "ada@wren.test",
        "capabilities": [Capability.core: [:], Capability.mail: [:], Capability.wren: [:]],
        "accounts": ["u1": ["name": "ada@wren.test", "isPersonal": true, "accountCapabilities": [Capability.mail: [:], Capability.wren: ["features": ["pgpKeys"]]]]],
    ]

    final class Calls: @unchecked Sendable { var list: [(String, JSON)] = [] }

    /// Answers each call with `reply(name, arguments)` (a "type" and no "list" is a method error) and records the calls.
    private static func serve(_ calls: Calls, _ reply: @escaping (String, JSON) -> JSON) -> JMAPClient {
        Mock.handler = { request in
            if request.url?.path == "/jmap/session" { return session }
            let body = try JSONDecoder().decode(JSON.self, from: Mock.body(of: request))
            var responses: [JSON] = []
            for call in body["methodCalls"]?.array ?? [] {
                let name = call.array?[0].string ?? ""
                calls.list.append((name, call.array?[1] ?? .null))
                let answer = reply(name, call.array?[1] ?? .null)
                let isError = answer["type"]?.string != nil && answer["list"] == nil
                responses.append([.string(isError ? "error" : name), answer, call.array?[2] ?? "0"])
            }
            return Mock.Reply(status: 200, json: ["methodResponses": .array(responses)])
        }
        return JMAPClient(server: URL(string: "https://mail.test")!, username: "ada@wren.test", password: "wren_app", http: Mock.session)
    }

    private static let key = key(id: "4")

    private static func key(id: String, updated: Bool? = nil) -> JSON {
        var fields: [String: JSON] = [
        "id": .string(id), "fingerprint": "ABCD1234ABCD1234ABCD1234ABCD1234ABCD1234", "name": "Grace", "emails": ["grace@wren.test"],
        "armored": "-----BEGIN PGP PUBLIC KEY BLOCK-----", "createdAt": "2027-03-04T12:00:00Z",
        ]
        if let updated { fields["updated"] = .bool(updated) }
        return .object(fields)
    }

    func testReadsSavedKeys() async throws {
        let calls = Calls()
        let client = Self.serve(calls) { _, _ in ["list": [Self.key], "notFound": []] }
        let keys = try await client.pgpSavedKeys(account: "u1")
        XCTAssertEqual(calls.list[0].0, "PgpKey/get")
        XCTAssertEqual(calls.list[0].1["accountId"]?.string, "u1")
        XCTAssertEqual(calls.list[0].1["ids"], .null)
        XCTAssertEqual(keys.map(\.name), ["Grace"])
        XCTAssertEqual(keys[0].emails, ["grace@wren.test"])
        XCTAssertEqual(keys[0].createdAt, Date(timeIntervalSince1970: 1_804_161_600))
    }

    func testSavesAndDeletesAKey() async throws {
        let calls = Calls()
        let client = Self.serve(calls) { _, args in
            if args["destroy"] != nil { return ["destroyed": ["4"]] }
            return ["created": ["key": Self.key(id: "4", updated: true)]]
        }
        let saved = try await client.savePgpKey(armored: "ARMOR", account: "u1")
        XCTAssertEqual(calls.list[0].0, "PgpKey/set")
        XCTAssertEqual(calls.list[0].1["create"]?["key"]?["armored"]?.string, "ARMOR")
        XCTAssertEqual(saved.key.id, "4")
        XCTAssertTrue(saved.replaced)
        try await client.deletePgpKey(id: "4", account: "u1")
        XCTAssertEqual(calls.list[1].1["destroy"], ["4"])
    }

    func testRefusesAPrivateKeyAsSomeonesPublicKey() async throws {
        let calls = Calls()
        let client = Self.serve(calls) { _, _ in
            ["notCreated": ["key": ["type": "invalidProperties", "description": "That is a private key. Paste a public key."]]]
        }
        do {
            _ = try await client.savePgpKey(armored: "-----BEGIN PGP PRIVATE KEY BLOCK-----", account: "u1")
            XCTFail("expected a refusal")
        } catch {
            XCTAssertEqual(error as? JMAPError, .notSaved("invalidProperties", "That is a private key. Paste a public key."))
        }
    }

    func testBackupAndPublishedKey() async throws {
        let calls = Calls()
        let client = Self.serve(calls) { name, args in
            switch name {
            case "PgpBackup/set":
                return args["armored"] == .null ? ["backup": .null] : ["backup": ["fingerprint": "ABCD", "updatedAt": "2027-03-04T12:00:00Z"]]
            case "PgpPublished/get":
                return ["list": [], "notFound": []]
            default:
                return args["armored"] == .null ? ["published": .null] : ["published": Self.key(id: "singleton")]
            }
        }
        let backup = try await client.setPgpBackup(armored: "SECRET", account: "u1")
        XCTAssertEqual(calls.list[0].1["armored"]?.string, "SECRET")
        XCTAssertEqual(backup?.fingerprint, "ABCD")
        let none = try await client.setPgpBackup(armored: nil, account: "u1")
        XCTAssertNil(none)
        XCTAssertEqual(calls.list[1].1["armored"], .null)

        let nothing = try await client.pgpPublished(account: "u1")
        XCTAssertNil(nothing)
        XCTAssertEqual(calls.list[2].0, "PgpPublished/get")
        let published = try await client.setPgpPublished(armored: "PUBLIC", account: "u1")
        XCTAssertEqual(published?.id, "singleton")
        XCTAssertEqual(calls.list[3].0, "PgpPublished/set")
        XCTAssertEqual(calls.list[3].1["armored"]?.string, "PUBLIC")
        let stopped = try await client.setPgpPublished(armored: nil, account: "u1")
        XCTAssertNil(stopped)
    }

    func testBackupRefusedForADifferentKey() async throws {
        let client = Self.serve(Calls()) { _, _ in ["type": "forbidden", "description": "A different key is already backed up"] }
        do {
            _ = try await client.setPgpBackup(armored: "SECRET", account: "u1")
            XCTFail("expected a refusal")
        } catch {
            XCTAssertEqual(error as? JMAPError, .method("forbidden", "A different key is already backed up"))
        }
    }

    func testWhichAttachmentsAreKeys() {
        func part(_ name: String, _ type: String) -> BodyPart { BodyPart(size: 10, name: name, type: type) }
        XCTAssertTrue(part("grace.bin", "application/pgp-keys").isPublicKeyFile)
        XCTAssertTrue(part("Grace.ASC", "text/plain").isPublicKeyFile)
        XCTAssertFalse(part("signature.asc", "text/plain").isPublicKeyFile)
        XCTAssertFalse(part("encrypted.asc", "application/octet-stream").isPublicKeyFile)
        XCTAssertFalse(part("x.asc", "application/pgp-signature").isPublicKeyFile)
        XCTAssertFalse(part("photo.png", "image/png").isPublicKeyFile)
    }
}
