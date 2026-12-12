import Foundation
import XCTest
@testable import WrenKit

/// The web's views (Starred, Important, All Mail, Scheduled), the filters they search with, and which messages
/// an action on a whole conversation changes.
final class MailViewTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_793_007_000) // Monday 26 October 2026, 09:30 UTC
    /// Wren's folders, by id (as Wren names them), with their roles.
    private let roles = ["inbox": "inbox", "archive": "archive", "drafts": "drafts", "sent": "sent", "junk": "junk", "trash": "trash", "snoozed": "snoozed"]

    private func mail(_ id: String, from: String, in box: String, minutes: Int = 0, thread: String = "T1", keywords: [String] = []) -> Email {
        var words = Dictionary(uniqueKeysWithValues: keywords.map { ($0, true) })
        words["$seen"] = true
        return Email(
            id: id, threadId: thread, mailboxIds: [box: true], keywords: words,
            from: [EmailAddress(email: from)], to: [EmailAddress(email: "bob@wren.test")],
            receivedAt: now.addingTimeInterval(Double(minutes) * 60)
        )
    }

    // MARK: Views

    func testViewIdsAreNeverJMAPIds() {
        for view in MailView.allCases {
            XCTAssertTrue(view.id.contains(":"), "JMAP ids have no colon")
            XCTAssertEqual(MailView(id: view.id), view)
            XCTAssertNotNil(view.mailbox().role, "a view must never look like a label")
        }
        XCTAssertNil(MailView(id: "inbox"))
        XCTAssertNil(MailView(id: "starred"))
        XCTAssertNil(MailView(id: "view:nothing"))
    }

    func testSidebarHasTheWebsOrder() {
        let boxes = ["inbox", "archive", "drafts", "sent", "junk", "trash", "snoozed"].enumerated().map { i, id in
            Mailbox(id: id, name: id.capitalized, role: id, sortOrder: i, totalEmails: 0, unreadEmails: 0)
        } + [Mailbox(id: "L1C1", name: "Travel", role: nil, sortOrder: 0, totalEmails: 0, unreadEmails: 0)]
        XCTAssertEqual(MailView.sidebar(boxes).map(\.name), [
            "Inbox", "Starred", "Snoozed", "Important", "Sent", "Scheduled", "Drafts", "All Mail", "Archive", "Junk", "Trash",
        ])
        // A shared mailbox you can only read has nothing scheduled.
        XCTAssertFalse(MailView.sidebar(boxes, canSend: false).map(\.name).contains("Scheduled"))
        // Before the folders have loaded there's nothing to show.
        XCTAssertTrue(MailView.sidebar([]).isEmpty)
    }

    func testOnlyScheduledHasACount() {
        XCTAssertEqual(MailView.scheduled.mailbox(scheduledThreads: 3).sidebarCount, 3)
        for view in [MailView.starred, .important, .all] {
            var box = view.mailbox(scheduledThreads: 3)
            box.unreadThreads = 5
            box.totalThreads = 5
            XCTAssertEqual(box.sidebarCount, 0, view.name)
        }
        var submissions = [Submission(id: "S1", emailId: "E1", sendAt: nil, undoStatus: "pending"), Submission(id: "S2", emailId: "E2", sendAt: nil, undoStatus: "pending")]
        submissions[0].threadId = "T1"
        submissions[1].threadId = "T1"
        XCTAssertEqual(submissions.conversationCount, 1)
    }

    func testOnlyServersWithPinsAndWaitingGetTheirPropertiesAndSorts() {
        let inbox = Mailbox(id: "inbox", name: "Inbox", role: "inbox", sortOrder: 0, totalEmails: 0, unreadEmails: 0)
        XCTAssertFalse(MailView.sidebar([inbox]).contains { $0.id == MailView.waiting.id })
        XCTAssertTrue(MailView.sidebar([inbox], showsWaiting: true).contains { $0.id == MailView.waiting.id })
        XCTAssertEqual(Feature.listProperties([Feature.pins]), ["pinned"])
        XCTAssertEqual(Feature.readerProperties([Feature.waiting]), ["draftFollowUpAt"])
        XCTAssertEqual(ThreadAction.pin.json, ["type": "pin"])
        XCTAssertEqual(ThreadAction.unpin.json, ["type": "unpin"])
        let date: JSON = ["property": "receivedAt", "isAscending": false]
        XCTAssertEqual(MailView.prioritized([date], pins: false, waiting: false), [date])
        XCTAssertEqual(MailView.prioritized([date], pins: true, waiting: false), [["property": "pinned", "isAscending": false], date])
        XCTAssertEqual(MailView.prioritized([date], pins: false, waiting: true), [["property": "followUpAt", "isAscending": true], date])
    }

    func testDraftReminderRoundTrip() throws {
        let me = Identity(id: "I1", name: "Ada", email: "ada@wren.test")
        let email = try ([
            "id": "M1", "threadId": "T1", "mailboxIds": ["drafts": true], "keywords": ["$draft": true],
            "draftFollowUpAt": "2030-01-02T03:04:05Z", "pinned": true,
        ] as JSON).decode(Email.self)
        XCTAssertEqual(email.pinned, true)
        var draft = Draft.editing(email, account: "u1", identities: [me])
        XCTAssertNil(try draft.emailObject(from: me, draftsMailbox: "drafts")["draftFollowUpAt"])
        let saved = try draft.emailObject(from: me, draftsMailbox: "drafts", supportsReminders: true)
        XCTAssertEqual(saved["draftFollowUpAt"], "2030-01-02T03:04:05Z")
        draft.followUpAt = nil
        XCTAssertNil(try draft.emailObject(from: me, draftsMailbox: "drafts", supportsReminders: true)["draftFollowUpAt"])
    }

    // MARK: Filters

    func testViewsLeaveFoldersOutWithNot() {
        let starred = MailView.starred
        XCTAssertEqual(starred.excluded(roles: roles), ["junk", "trash"])
        XCTAssertEqual(
            JMAPClient.listFilter(mailbox: nil, excluding: starred.excluded(roles: roles), keyword: starred.search?.keyword),
            ["operator": "AND", "conditions": [
                ["hasKeyword": "$flagged"],
                ["operator": "NOT", "conditions": [["inMailbox": "junk"], ["inMailbox": "trash"]]],
            ]]
        )
        let important = MailView.important
        XCTAssertEqual(
            JMAPClient.listFilter(mailbox: nil, excluding: important.excluded(roles: roles), keyword: important.search?.keyword, unreadOnly: true),
            ["operator": "AND", "conditions": [
                ["hasKeyword": "$important", "notKeyword": "$seen"],
                ["operator": "NOT", "conditions": [["inMailbox": "drafts"], ["inMailbox": "junk"], ["inMailbox": "trash"]]],
            ]]
        )
        // All Mail is only what it leaves out.
        XCTAssertEqual(
            JMAPClient.listFilter(mailbox: nil, excluding: MailView.all.excluded(roles: roles)),
            ["operator": "NOT", "conditions": [["inMailbox": "drafts"], ["inMailbox": "junk"], ["inMailbox": "trash"]]]
        )
        XCTAssertNil(MailView.scheduled.search)
    }

    func testSearchingAllMailLeavesTrashAndSpamOutWithNot() {
        let filter = JMAPClient.listFilter(mailbox: nil, excluding: ["trash", "junk"], search: ["text": "lunch"])
        XCTAssertEqual(filter, ["operator": "AND", "conditions": [
            ["text": "lunch"],
            ["operator": "NOT", "conditions": [["inMailbox": "trash"], ["inMailbox": "junk"]]],
        ]])
        // A mailbox is just that mailbox.
        XCTAssertEqual(JMAPClient.listFilter(mailbox: "inbox", excluding: ["trash"], unreadOnly: true), ["inMailbox": "inbox", "notKeyword": "$seen"])
        XCTAssertEqual(JMAPClient.listFilter(mailbox: nil), [:])
        // A filter menu's conditions join the list's own, even on the same property.
        XCTAssertEqual(
            JMAPClient.listFilter(mailbox: "inbox", keyword: "$flagged", extra: [["hasKeyword": "$flagged"], ["hasAttachment": true]]),
            ["operator": "AND", "conditions": [["inMailbox": "inbox", "hasKeyword": "$flagged"], ["hasKeyword": "$flagged"], ["hasAttachment": true]]]
        )
        XCTAssertEqual(JMAPClient.listFilter(mailbox: nil, extra: [["hasAttachment": true]]), ["hasAttachment": true])
    }

    // MARK: Whole conversations

    private var conversation: [Email] {
        [
            mail("in", from: "bob@wren.test", in: "inbox", minutes: 1),
            mail("old", from: "carol@wren.test", in: "archive", minutes: 2),
            mail("mine", from: "ada@wren.test", in: "sent", minutes: 3),
            mail("draft", from: "ada@wren.test", in: "drafts", minutes: 4, keywords: ["$draft"]),
            mail("binned", from: "bob@wren.test", in: "trash", minutes: 5),
            mail("binnedMine", from: "ada@wren.test", in: "trash", minutes: 6),
            mail("spam", from: "dan@wren.test", in: "junk", minutes: 7),
            mail("later", from: "erin@wren.test", in: "snoozed", minutes: 8),
        ]
    }

    private func ids(_ emails: [Email]) -> Set<String> { Set(emails.map(\.id)) }

    func testMovesTakeWhatTheWebMoves() {
        let me: Set<String> = ["ada@wren.test"]
        let all = conversation
        XCTAssertEqual(ids(WholeConversation.moving(all, to: "archive", roles: roles, me: me)), ["in"])
        XCTAssertEqual(ids(WholeConversation.moving(all, to: "inbox", roles: roles, me: me)), ["old", "binned", "spam"])
        XCTAssertEqual(ids(WholeConversation.moving(all, to: "junk", roles: roles, me: me)), ["in", "old", "binned", "later"])
        XCTAssertEqual(ids(WholeConversation.moving(all, to: "trash", roles: roles, me: me)), ["in", "old", "mine", "spam", "later"])
        XCTAssertTrue(WholeConversation.moving(all, to: "sent", roles: roles, me: me).isEmpty)
        // Reading, stars, Important and labels: everything but the draft.
        XCTAssertEqual(ids(WholeConversation.messages(all, roles: roles)), ids(all).subtracting(["draft"]))
    }

    func testSnoozeTakesTheInboxAndArchiveOnly() {
        XCTAssertEqual(ids(WholeConversation.snoozing(conversation, roles: roles)), ["in", "old", "later"])
        // Sent mail (or mail waiting to go) and drafts can't be snoozed.
        let sentOnly = [mail("mine", from: "ada@wren.test", in: "sent"), mail("draft", from: "ada@wren.test", in: "drafts", keywords: ["$draft"])]
        XCTAssertTrue(WholeConversation.snoozing(sentOnly, roles: roles).isEmpty)
        XCTAssertFalse(Conversation(email: sentOnly[0], count: 2, members: sentOnly).canSnooze(roles: roles))
        XCTAssertTrue(Conversation(email: sentOnly[0], count: 8, members: conversation).canSnooze(roles: roles))
        // Without the other messages, the row's own says.
        XCTAssertTrue(Conversation(email: conversation[0], count: 3).canSnooze(roles: roles))
    }

    func testPickedSnoozeIsAtLeastAMinuteAhead() {
        XCTAssertFalse(SnoozeTime.canPick(now.addingTimeInterval(59), now: now))
        XCTAssertTrue(SnoozeTime.canPick(now.addingTimeInterval(60), now: now))
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        XCTAssertEqual(SnoozeTime.pickStart(now: now, calendar: utc), Date(timeIntervalSince1970: 1_793_088_000)) // Tuesday 08:00
    }

    // MARK: Rows

    func testRowsInViewsNameSendersAndShowTheInboxChip() {
        let thread = [mail("in", from: "bob@wren.test", in: "inbox", minutes: 1), mail("mine", from: "ada@wren.test", in: "sent", minutes: 2, keywords: ["$flagged"])]
        // A starred message you sent: the web's Starred names who wrote, not who it's to.
        let sent = Conversation(email: thread[1], count: 2, members: thread)
        let starred = sent.summary(RowContext(mailbox: "sent", roles: roles, me: ["ada@wren.test"], view: .starred))
        XCTAssertFalse(starred.toRecipients)
        XCTAssertEqual(starred.people.map(\.name), ["bob@wren.test", "me"])
        // In All Mail a conversation with Inbox mail says so, even when its row is that message.
        let inbox = Conversation(email: thread[0], count: 2, members: thread)
        XCTAssertTrue(inbox.summary(RowContext(mailbox: "inbox", roles: roles, me: [], view: .all)).inboxChip)
        XCTAssertFalse(inbox.summary(RowContext(mailbox: "inbox", roles: roles, me: [])).inboxChip)
        // Scheduled names who it's to, and has no chip.
        let scheduled = sent.summary(RowContext(mailbox: "sent", roles: roles, me: [], view: .scheduled))
        XCTAssertTrue(scheduled.toRecipients)
        XCTAssertFalse(scheduled.inboxChip)
    }

    func testScheduledRowsGoInTheOrderTheyreSent() {
        let first = mail("E1", from: "ada@wren.test", in: "sent", minutes: 1, thread: "T1")
        let second = mail("E2", from: "ada@wren.test", in: "sent", minutes: 2, thread: "T2")
        let third = mail("E3", from: "ada@wren.test", in: "sent", minutes: 3, thread: "T1")
        var submissions = [
            Submission(id: "S1", emailId: "E1", sendAt: now.addingTimeInterval(7200), undoStatus: "pending"),
            Submission(id: "S2", emailId: "E2", sendAt: now.addingTimeInterval(3600), undoStatus: "pending"),
            Submission(id: "S3", emailId: "E3", sendAt: now.addingTimeInterval(9000), undoStatus: "pending"),
        ]
        for i in submissions.indices { submissions[i].threadId = ["T1", "T2", "T1"][i] }
        let rows = JMAPClient.scheduledRows(submissions, emails: [first, second, third], members: nil)
        XCTAssertEqual(rows.map(\.id), ["T2", "T1"])
        // The row is the conversation's newest message waiting to go.
        XCTAssertEqual(rows[1].email.id, "E3")
        XCTAssertEqual(rows[1].count, 2)
        let members = [mail("R", from: "bob@wren.test", in: "inbox", thread: "T1"), first, third]
        XCTAssertEqual(JMAPClient.scheduledRows(submissions, emails: [first, second, third], members: members)[1].count, 3)
    }

    func testEmptyListsSayWhatTheWebSays() {
        XCTAssertEqual(EmptyList.text(role: "flagged"), EmptyList("No starred messages", "Stars let you give messages a special status to make them easier to find."))
        XCTAssertEqual(EmptyList.text(role: "important").title, "No important messages")
        XCTAssertEqual(EmptyList.text(role: "all").title, "No conversations yet")
        XCTAssertEqual(EmptyList.text(role: "scheduled").title, "Nothing scheduled")
        XCTAssertEqual(EmptyList.text(role: "inbox"), EmptyList("You’re all caught up", "New mail will show up here."))
        XCTAssertEqual(EmptyList.text(role: "inbox", allInboxes: true).title, "Every inbox is empty")
        XCTAssertEqual(EmptyList.text(role: "junk").title, "Hooray, no spam here!")
        XCTAssertEqual(EmptyList.text(role: nil).title, "There are no conversations with this label.")
    }
}
