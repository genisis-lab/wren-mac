import XCTest
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import WrenKit

final class AvatarTests: XCTestCase {
    private func session(avatar: Bool) -> Mock.Reply {
        Mock.Reply(status: 200, json: [
            "apiUrl": "https://mail.test/jmap/api", "downloadUrl": "", "uploadUrl": "", "username": "ada@wren.test",
            "capabilities": [Capability.core: [:], Capability.mail: [:], Capability.wren: avatar ? ["avatarUrl": "https://mail.test/jmap/avatar/{accountId}/{address}"] : [:]],
            "accounts": ["u1": ["name": "ada@wren.test", "isPersonal": true, "accountCapabilities": [Capability.mail: [:]]]],
        ])
    }

    private func client() -> JMAPClient {
        JMAPClient(server: URL(string: "https://mail.test")!, username: "ada@wren.test", password: "wren_app", http: Mock.session)
    }

    func testAvatarIsFetchedWithTheAppPasswordAndAddressEscaped() async throws {
        nonisolated(unsafe) var asked: URLRequest?
        let picture = Data([1, 2, 3])
        Mock.handler = { request in
            if request.url?.path == "/jmap/session" { return self.session(avatar: true) }
            asked = request
            return Mock.Reply(status: 200, json: .null, raw: picture)
        }
        let data = try await client().avatar(address: "a+b@x.test", account: "u1")
        XCTAssertEqual(data, picture)
        XCTAssertEqual(asked?.url?.absoluteString, "https://mail.test/jmap/avatar/u1/a%2Bb%40x.test")
        XCTAssertTrue(asked?.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Basic ") == true)
    }

    func testNoPictureIsNil() async throws {
        Mock.handler = { request in
            request.url?.path == "/jmap/session" ? self.session(avatar: true) : Mock.Reply(status: 404, json: [:])
        }
        let data = try await client().avatar(address: "nobody@x.test", account: "u1")
        XCTAssertNil(data)
    }

    func testOtherErrorsStillThrow() async throws {
        Mock.handler = { request in
            request.url?.path == "/jmap/session" ? self.session(avatar: true) : Mock.Reply(status: 500, json: [:])
        }
        do {
            _ = try await client().avatar(address: "a@x.test", account: "u1")
            XCTFail("expected an error")
        } catch {}
    }

    func testServerWithoutPicturesIsNil() async throws {
        Mock.handler = { _ in self.session(avatar: false) }
        let data = try await client().avatar(address: "a@x.test", account: "u1")
        XCTAssertNil(data)
    }
}
