import Foundation
import XCTest
@testable import WrenKit

final class MessageSafetyTests: XCTestCase {
    private func email(_ extra: [String: JSON]) throws -> Email {
        var base: [String: JSON] = ["id": "M1", "threadId": "T1", "mailboxIds": ["inbox": true], "keywords": [:]]
        for (k, v) in extra { base[k] = v }
        return try JSON.object(base).decode(Email.self)
    }
    private let mine: Set<String> = ["ada@wren.test"]

    func testCachedCodesNeedEvidenceInTheMessage() throws {
        for (title, preview, code) in [
            ("Order confirmation #981762", "Payment received", "981762"),
            ("Sign-in alert", "Safari on macOS, 2605:a200:3000:5bce::1", "2605"),
            ("Login failed", "Error code: 4821", "4821"),
            ("Your verification code", "Your verification code\nRequest ID: 903482", "903482"),
            ("Your verification code", "Code: 123-456-7890", "123456"),
            ("Your code", "Your verification code is 012345", "12345"),
            ("Re: Sign-in", "> Your code is 123456", "123456"),
            ("Sale", "Use promo code 123456 at checkout", "123456"),
            ("Your code", "Your code is 4821", "not a code"),
        ] {
            let e = try email(["subject": .string(title), "preview": .string(preview), "code": .string(code)])
            XCTAssertNil(e.oneTimeCode, preview)
        }
    }

    func testCodesInSubjectPreviewAndFullContents() throws {
        XCTAssertEqual(try email(["subject": "980708 is your Whop sign-in code", "code": "980708"]).oneTimeCode, "980708")
        XCTAssertEqual(try email(["subject": "Your verification code", "preview": "Enter 4821 to continue.", "code": "4821"]).oneTimeCode, "4821")
        XCTAssertEqual(try email(["preview": "Your one-time passcode is 012 345.", "code": "012345"]).oneTimeCode, "012345")
        var e = try email(["code": "009187", "preview": "Your code is 009187", "htmlBody": [["type": "text/html", "partId": "h", "size": 40]]])
        e.textBody = [BodyPart(partId: "t", size: 19, type: "text/plain")]
        e.bodyValues = ["t": BodyValue(value: "Your code is 009187"), "h": BodyValue(value: "<p>Request number 009187</p>")]
        XCTAssertNil(e.oneTimeCode)
        e.bodyValues = ["h": BodyValue(value: "<p>OTP: <strong>009-187</strong></p>")]
        XCTAssertEqual(e.oneTimeCode, "009187")
    }

    func testBannersAndBadges() throws {
        let e = try email(["spoofWarning": true, "authResults": ["spf": "pass", "dkim": "none", "dmarc": "fail", "reasons": "SPF failed"], "spamScore": 6.5,
                           "deliveredTo": "shop@wren.test", "sentBy": ["name": "", "email": "grace@wren.test"]])
        let s = MessageSafety(e, mine: mine, received: true, inSpam: false)
        XCTAssertTrue(s.spoofed)
        XCTAssertTrue(s.unverified)
        XCTAssertNil(s.spamReason)
        XCTAssertEqual(s.via, "shop@wren.test")
        XCTAssertEqual(s.sentBy, "grace@wren.test")
        XCTAssertEqual(s.badges.map(\.text), ["SPF: pass", "DKIM: none", "DMARC: fail"])
        XCTAssertEqual(s.badges.map(\.tone), [.pass, .neutral, .fail])
        XCTAssertEqual(s.spamScore, "spam score 6.5")
        XCTAssertFalse(s.verified)
        let spam = MessageSafety(e, mine: mine, received: true, inSpam: true)
        XCTAssertFalse(spam.unverified)
        XCTAssertEqual(spam.spamReason, "Spam signals: SPF failed")
    }

    func testViaAndSentMail() throws {
        let own = try email(["deliveredTo": "ADA@wren.test", "authResults": ["spf": "pass", "dkim": "pass"], "spamScore": 2])
        let s = MessageSafety(own, mine: mine, received: true, inSpam: false)
        XCTAssertNil(s.via)
        XCTAssertTrue(s.verified)
        XCTAssertEqual(s.spamScore, "spam score 2")
        XCTAssertNil(MessageSafety(try email(["deliveredTo": "x@y.test"]), mine: mine, received: false, inSpam: false).via)
        let spam = MessageSafety(try email([:]), mine: mine, received: true, inSpam: true)
        XCTAssertEqual(spam.spamReason, "It matched spam filters or a sender you blocked.")
        let none = MessageSafety(try email([:]), mine: mine, received: true, inSpam: false)
        XCTAssertFalse(none.hasDetails)
        XCTAssertFalse(none.spoofed)
    }

    func testPrivateLinkWords() {
        let now = Date(timeIntervalSince1970: 1000)
        let f: (Date) -> String = { _ in "then" }
        XCTAssertEqual(PrivateLinkText.title(PrivateLinkInfo(days: 7, expiresAt: Date(timeIntervalSince1970: 2000)), now: now, format: f), "Private link · expires then")
        XCTAssertEqual(PrivateLinkText.title(PrivateLinkInfo(days: 7, expiresAt: Date(timeIntervalSince1970: 500)), now: now, format: f), "Private link · expired then")
        XCTAssertTrue(PrivateLinkText.title(PrivateLinkInfo(days: 1, expiresAt: nil), now: now, format: f).contains("a day"))
        XCTAssertFalse(PrivateLinkText.isLive(PrivateLinkInfo(days: 1, expiresAt: nil), now: now))
        XCTAssertEqual(SenderAction.blocked("a@b.test", moved: 2), "a@b.test blocked · 2 message(s) moved to Spam")
        XCTAssertEqual(SenderAction.blocked("a@b.test", moved: 0), "a@b.test blocked")
    }

    private func client(_ reply: @escaping (String, JSON) -> JSON) -> (JMAPClient, Box) {
        let box = Box()
        let client = JMAPClient(server: URL(string: "https://mail.test")!, username: "ada@wren.test", password: "wren_app", http: Mock.session)
        Mock.handler = { request in
            if request.url?.path == "/jmap/session" {
                return Mock.Reply(status: 200, json: [
                    "apiUrl": "https://mail.test/jmap/api", "downloadUrl": "", "uploadUrl": "", "username": "ada@wren.test",
                    "capabilities": [Capability.core: [:], Capability.mail: [:], Capability.wren: [:]],
                    "accounts": ["u1": ["name": "ada@wren.test", "isPersonal": true, "accountCapabilities": [Capability.mail: [:], Capability.wren: ["canSend": true]]]],
                ])
            }
            let body = try JSONDecoder().decode(JSON.self, from: Mock.body(of: request))
            let call = body["methodCalls"]!.array![0].array!
            box.using = body["using"]?.array?.compactMap(\.string) ?? []
            box.calls.append((call[0].string!, call[1]))
            return Mock.Reply(status: 200, json: ["methodResponses": [[.string(call[0].string! == "error" ? "error" : (reply(call[0].string!, call[1])["type"] != nil ? "error" : call[0].string!)), reply(call[0].string!, call[1]), "0"]]])
        }
        return (client, box)
    }
    final class Box: @unchecked Sendable {
        var calls: [(String, JSON)] = []
        var using: [String] = []
    }

    func testRequests() async throws {
        let (c, box) = client { _, args in ["accountId": "u1", "moved": 3, "emailId": args["emailId"] ?? .null] }
        try await c.reportPhishing(emailId: "M1", account: "u1")
        let moved = try await c.blockSender(address: "a@b.test", account: "u1")
        try await c.withdrawPrivateLink(emailId: "M2", account: "u1")
        try await c.retryDelivery(emailId: "M3", account: "u1")
        XCTAssertEqual(moved, 3)
        XCTAssertEqual(box.calls.map(\.0), ["Email/reportPhishing", "Sender/block", "PrivateLink/withdraw", "EmailSubmission/retry"])
        XCTAssertEqual(box.calls[0].1, ["accountId": "u1", "emailId": "M1"])
        XCTAssertEqual(box.calls[1].1, ["accountId": "u1", "address": "a@b.test"])
        XCTAssertEqual(box.calls[2].1, ["accountId": "u1", "emailId": "M2"])
        XCTAssertEqual(box.calls[3].1, ["accountId": "u1", "emailId": "M3"])
        XCTAssertTrue(box.using.contains(Capability.wren))
    }

    func testErrorsAreReadable() async throws {
        let (c, _) = client { _, _ in ["type": "invalidArguments", "description": "This message cannot be retried"] }
        do { try await c.retryDelivery(emailId: "M1", account: "u1"); XCTFail("sent") } catch {
            XCTAssertEqual(error.localizedDescription, "This message cannot be retried")
        }
        let (d, _) = client { _, _ in ["type": "forbidden"] }
        do { try await d.withdrawPrivateLink(emailId: "M1", account: "u1"); XCTFail("sent") } catch {
            XCTAssertEqual(error.localizedDescription, "You can’t do this in this mailbox.")
        }
    }
}
