import Foundation
import XCTest
@testable import WrenKit

/// Writing mail as on the web: pictures in the text (inline parts found by Content-ID), and the formatting.
final class WritingTests: XCTestCase {
    private let me = Identity(id: "I1", name: "Ada", email: "ada@wren.test")

    func testPicturesGoWithTheHTMLInMultipartRelated() throws {
        var d = Draft(accountId: "u1", identityId: "I1")
        d.setHTML("<div>Look:</div><img src=\"cid:img-1@inline\" alt=\"shot.png\" style=\"max-width:100%\">")
        d.pictures = [
            .init(blobId: "A7", name: "shot.png", type: "image/png", size: 10, cid: "img-1@inline"),
            // Taken out of the text: not sent.
            .init(blobId: "A8", name: "old.png", type: "image/png", size: 10, cid: "img-2@inline"),
        ]
        d.files = [.init(blobId: "A3", name: "plan.pdf", type: "application/pdf", size: 2)]
        let o = try d.emailObject(from: me, draftsMailbox: "drafts")
        // bodyStructure says it all, so the shorthand properties must not be there too.
        XCTAssertNil(o["textBody"])
        XCTAssertNil(o["htmlBody"])
        XCTAssertNil(o["attachments"])
        let picture: JSON = ["blobId": "A7", "name": "shot.png", "type": "image/png", "disposition": "inline", "cid": "img-1@inline"]
        let related: JSON = ["type": "multipart/related", "subParts": [["partId": "html", "type": "text/html"], picture]]
        let alternative: JSON = ["type": "multipart/alternative", "subParts": [["partId": "body", "type": "text/plain"], related]]
        let file: JSON = ["blobId": "A3", "name": "plan.pdf", "type": "application/pdf", "disposition": "attachment"]
        XCTAssertEqual(o["bodyStructure"], ["type": "multipart/mixed", "subParts": [alternative, file]])
        XCTAssertEqual(o["bodyValues"]?["html"]?["value"]?.string, d.html)
        XCTAssertEqual(o["bodyValues"]?["body"]?["value"], "Look:")

        // Without files, the alternative is the whole message; without pictures in the text, nothing changes.
        d.files = []
        XCTAssertEqual(try d.emailObject(from: me, draftsMailbox: "drafts")["bodyStructure"], alternative)
        d.setHTML("<div>Look:</div>")
        let plain = try d.emailObject(from: me, draftsMailbox: "drafts")
        XCTAssertNil(plain["bodyStructure"])
        XCTAssertEqual(plain["htmlBody"], [["partId": "html", "type": "text/html"]])
        XCTAssertEqual(plain["attachments"], [])
    }

    func testForwardsRepliesAndDraftsKeepTheirPicturesInTheText() throws {
        var email = Email(id: "M1", threadId: "T1", mailboxIds: [:], keywords: [:])
        email.from = [EmailAddress(name: "Grace", email: "grace@example.com")]
        email.messageId = ["m1@example.com"]
        email.htmlBody = [BodyPart(partId: "h", size: 1, type: "text/html")]
        email.bodyValues = ["h": BodyValue(value: "<p>Our logo:</p><img src=\"cid:logo@x\">")]
        email.attachments = [
            BodyPart(partId: "a1", blobId: "A1", size: 5, name: "logo.png", type: "image/png", disposition: "inline", cid: "logo@x"),
            BodyPart(partId: "a2", blobId: "A2", size: 9, name: "plan.pdf", type: "application/pdf", disposition: "attachment"),
            // Inline but not in the text: a file like any other.
            BodyPart(partId: "a3", blobId: "A3", size: 4, name: "extra.png", type: "image/png", disposition: "inline", cid: "extra@x"),
        ]
        let logo = Draft.File(blobId: "A1", name: "logo.png", type: "image/png", size: 5, cid: "logo@x")
        let files = [Draft.File(blobId: "A2", name: "plan.pdf", type: "application/pdf", size: 9), Draft.File(blobId: "A3", name: "extra.png", type: "image/png", size: 4)]

        var forward = Draft.forward(email, account: "u1", identities: [me])
        XCTAssertEqual(forward.pictures, [logo])
        XCTAssertEqual(forward.files, files)
        forward.to = "kim@example.com"
        let o = try forward.emailObject(from: me, draftsMailbox: "drafts")
        let related = o["bodyStructure"]?["subParts"]?.array?.first?["subParts"]?.array?.last
        XCTAssertEqual(related?["type"], "multipart/related")
        XCTAssertEqual(related?["subParts"]?.array?.last, ["blobId": "A1", "name": "logo.png", "type": "image/png", "disposition": "inline", "cid": "logo@x"])

        let reply = Draft.reply(to: email, all: false, account: "u1", identities: [me])
        XCTAssertEqual(reply.pictures, [logo])
        XCTAssertEqual(reply.files, [])
        XCTAssertEqual(reply.picturesInText, [logo])

        let reopened = Draft.editing(email, account: "u1", identities: [me])
        XCTAssertEqual(reopened.pictures, [logo])
        XCTAssertEqual(reopened.files, files)

        // A message without pictures in its text leaves the draft without any.
        email.bodyValues = ["h": BodyValue(value: "<p>No pictures</p>")]
        XCTAssertNil(Draft.reply(to: email, all: false, account: "u1", identities: [me]).pictures)
    }

    func testPGPMailAttachesItsPicturesInstead() throws {
        var d = Draft(accountId: "u1", identityId: "I1")
        d.setHTML("<div>Look:</div><img src=\"cid:img-1@inline\">")
        d.pictures = [
            .init(blobId: "A7", name: "shot.png", type: "image/png", size: 10, cid: "img-1@inline"),
            .init(blobId: "A8", name: "old.png", type: "image/png", size: 10, cid: "img-2@inline"),
        ]
        d.files = [.init(blobId: "A3", name: "plan.pdf", type: "application/pdf", size: 2)]
        d.attachPictures()
        d.html = nil
        XCTAssertNil(d.pictures)
        XCTAssertEqual(d.files.map(\.blobId), ["A3", "A7"])
        let o = try d.emailObject(from: me, draftsMailbox: "drafts")
        XCTAssertNil(o["bodyStructure"])
        XCTAssertEqual(o["attachments"]?.array?.last, ["blobId": "A7", "name": "shot.png", "type": "image/png", "disposition": "attachment"])
    }

    func testAPictureYouPutInCountsForTheAttachmentReminder() {
        let shot = Draft.File(blobId: "A7", name: "shot.png", type: "image/png", size: 10, cid: "img-1@inline")
        var d = Draft(accountId: "u1")
        d.pictures = [shot]
        d.setHTML("Screenshot attached:<br><img src=\"cid:img-1@inline\">")
        XCTAssertFalse(d.forgotAttachment)
        // A picture in the quote you're answering isn't yours.
        d.setHTML("I attached it.<br><br><div class=\"wren-quote\"><blockquote><img src=\"cid:img-1@inline\"></blockquote></div>")
        XCTAssertTrue(d.forgotAttachment)
    }

    func testDraftsKeptByOlderVersionsStillOpen() throws {
        var d = Draft(accountId: "u1")
        d.files = [.init(blobId: "A3", name: "plan.pdf", type: "application/pdf", size: 2)]
        let saved = try JSONEncoder().encode(d)
        let text = try XCTUnwrap(String(data: saved, encoding: .utf8))
        XCTAssertFalse(text.contains("pictures") || text.contains("cid"))
        XCTAssertEqual(try JSONDecoder().decode(Draft.self, from: saved), d)
    }

    func testNewPicturesGetTheirOwnContentID() {
        let a = Draft.File.newPictureID()
        XCTAssertNotEqual(a, Draft.File.newPictureID())
        XCTAssertNotNil(a.range(of: "^img-[0-9a-f]{16}@inline$", options: .regularExpression))
    }

    func testHeadingsCodeAndStrikethroughReadWellAsText() {
        XCTAssertEqual(plainText(fromHTML: "<h2>Plan</h2><pre>let x = 1\nlet y = 2</pre><div><strike>old</strike> new</div>"), "Plan\nlet x = 1\nlet y = 2\nold new")
    }

    /// Wren gives a new draft its own copy of each file the draft it replaces had, and deletes that one with its
    /// copies. So saving asks for the new ids in the same request, and the next save names those (a third save of a
    /// draft with a file used to fail with "upload the file first").
    func testSavingADraftGivesItsFilesAndPicturesTheirNewIDs() async throws {
        let client = JMAPClient(server: URL(string: "https://mail.test")!, username: "ada@wren.test", password: "wren_app", http: Mock.session)
        nonisolated(unsafe) var calls: [JSON] = []
        nonisolated(unsafe) var getFails = false
        Mock.handler = { request in
            if request.url?.path == "/jmap/session" {
                return [
                    "apiUrl": "https://mail.test/jmap/api", "downloadUrl": "", "uploadUrl": "", "username": "ada@wren.test",
                    "capabilities": [Capability.core: [:], Capability.mail: [:]],
                    "accounts": ["u1": ["name": "ada@wren.test", "isPersonal": true, "accountCapabilities": [Capability.mail: [:]]]],
                ]
            }
            calls = try JSONDecoder().decode(JSON.self, from: Mock.body(of: request))["methodCalls"]?.array ?? []
            let set: JSON = ["Email/set", ["created": ["draft": ["id": "M9", "threadId": "T9"]], "destroyed": ["M8"]], "0"]
            if getFails { return ["methodResponses": [set, ["error", ["type": "invalidArguments"], "1"]]] }
            // In Wren's order, by id: the file uploaded since the last save (still its own) before the new copies.
            let attachments: JSON = [
                ["blobId": "A20", "name": "notes.txt", "type": "text/plain", "size": 5, "disposition": "attachment"],
                ["blobId": "A31", "name": "plan.pdf", "type": "application/pdf", "size": 2, "disposition": "attachment"],
                ["blobId": "A32", "name": "shot.png", "type": "image/png", "size": 10, "disposition": "inline", "cid": "img-1@inline"],
            ]
            return ["methodResponses": [set, ["Email/get", ["list": [["id": "M9", "attachments": attachments]], "notFound": []], "1"]]]
        }
        var d = Draft(accountId: "u1", identityId: "I1")
        d.replaces = "M8"
        d.setHTML("<div>Look:</div><img src=\"cid:img-1@inline\">")
        d.pictures = [.init(blobId: "A7", name: "shot.png", type: "image/png", size: 10, cid: "img-1@inline")]
        d.files = [.init(blobId: "A3", name: "plan.pdf", type: "application/pdf", size: 2), .init(blobId: "A20", name: "notes.txt", type: "text/plain", size: 5)]
        let saved = try await client.save(d, from: me, draftsMailbox: "drafts")
        XCTAssertEqual(saved, SavedDraft(id: "M9", blobIds: ["A3": "A31", "A20": "A20", "A7": "A32"]))
        // One request: the new draft made and the old one deleted, then the new one's files.
        XCTAssertEqual(calls.compactMap { $0.array?.first?.string }, ["Email/set", "Email/get"])
        XCTAssertEqual(calls.first?.array?[1]["destroy"], ["M8"])
        XCTAssertEqual(calls.last?.array?[1]["ids"], ["#draft"])
        XCTAssertEqual(calls.last?.array?[1]["properties"], ["attachments"])

        d.adopt(saved)
        XCTAssertEqual(d.replaces, "M9")
        XCTAssertEqual(d.files.map(\.blobId), ["A31", "A20"])
        XCTAssertEqual(d.pictures?.map(\.blobId), ["A32"])
        let o = try d.emailObject(from: me, draftsMailbox: "drafts")
        let mixed = o["bodyStructure"]?["subParts"]?.array ?? []
        XCTAssertEqual(mixed.dropFirst().compactMap { $0["blobId"]?.string }, ["A31", "A20"])
        XCTAssertEqual(mixed.first?["subParts"]?.array?.last?["subParts"]?.array?.last?["blobId"], "A32")

        // A server that can't say still saves the draft; its files keep their ids.
        getFails = true
        let plain = try await client.save(d, from: me, draftsMailbox: "drafts")
        XCTAssertEqual(plain, SavedDraft(id: "M9"))
    }

    func testSavedFilesArePairedByIDThenNameAndSizeThenPosition() {
        var d = Draft(accountId: "u1")
        d.files = [
            .init(blobId: "A1", name: "a.txt", type: "text/plain", size: 1),
            .init(blobId: "A2", name: "a.txt", type: "text/plain", size: 1),
            .init(blobId: "A9", name: String(repeating: "n", count: 300), type: "text/plain", size: 9),
        ]
        // A2 was uploaded since the last save, so it's still A2, listed (by id) before A1's copy. A9's name was
        // shortened, so it goes by position.
        let a = { (id: String) in BodyPart(blobId: id, size: 1, name: "a.txt", type: "text/plain") }
        let shortened = BodyPart(blobId: "B8", size: 9, name: String(repeating: "n", count: 255), type: "text/plain")
        XCTAssertEqual(d.blobIds(savedAs: [a("A2"), a("B5"), shortened]), ["A1": "B5", "A2": "A2", "A9": "B8"])
        // One that doesn't pair up keeps its id rather than taking another file's.
        let picture = BodyPart(blobId: "B4", size: 4, name: "shot.png", type: "image/png", disposition: "inline", cid: "img-9@inline")
        XCTAssertEqual(d.blobIds(savedAs: [a("A2"), a("B5"), shortened, picture]), ["A1": "B5", "A2": "A2"])
    }
}
