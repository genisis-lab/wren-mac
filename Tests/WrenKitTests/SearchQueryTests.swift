import Foundation
import XCTest
@testable import WrenKit

/// Searches typed as on Wren on the web, turned into Email/query filters.
final class SearchQueryTests: XCTestCase {
    private static func box(_ id: String, _ name: String, _ role: String?) -> Mailbox {
        Mailbox(id: id, name: name, role: role, sortOrder: 0, totalEmails: 0, unreadEmails: 0)
    }

    private let boxes = [
        box("inbox", "Inbox", "inbox"), box("junk", "Spam", "junk"), box("trash", "Trash", "trash"), box("snoozed", "Snoozed", "snoozed"),
        box("L3C100", "Work", nil), box("L4C100", "Travel plans", nil),
    ]
    /// 2027-01-15 08:00 UTC.
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func filter(_ text: String) -> JSON? {
        SearchQuery(text, mailboxes: boxes, now: now).filter
    }

    func testPlainWordsAreOneTextCondition() {
        XCTAssertEqual(filter("quarterly report"), ["text": "quarterly report"])
        XCTAssertEqual(filter("\"Ada Lovelace\" notes"), ["operator": "AND", "conditions": [["phrase": "Ada Lovelace"], ["text": "notes"]]])
        XCTAssertEqual(filter("-\"new budget\""), ["operator": "NOT", "conditions": [["phrase": "new budget"]]])
        XCTAssertNil(filter("   "))
        XCTAssertNil(filter(""))
    }

    func testOperatorsAndWordsTogether() {
        XCTAssertEqual(filter("from:ada is:unread budget"), ["operator": "AND", "conditions": [["from": "ada"], ["notKeyword": "$seen"], ["text": "budget"]]])
        XCTAssertEqual(filter("Subject:\"Q3 plan\" cc:bob bcc:eve"), ["operator": "AND", "conditions": [["subject": "Q3 plan"], ["cc": "bob"], ["bcc": "eve"]]])
    }

    func testToMatchesAnyRecipientAsOnTheWeb() {
        XCTAssertEqual(filter("to:grace@navy.mil"), ["operator": "OR", "conditions": [["to": "grace@navy.mil"], ["cc": "grace@navy.mil"], ["bcc": "grace@navy.mil"]]])
    }

    func testMinusLeavesOut() {
        XCTAssertEqual(filter("-lunch"), ["operator": "NOT", "conditions": [["text": "lunch"]]])
        XCTAssertEqual(filter("-from:\"Bob Smith\""), ["operator": "NOT", "conditions": [["from": "Bob Smith"]]])
        XCTAssertEqual(filter("-has:attachment"), ["operator": "NOT", "conditions": [["hasAttachment": true]]])
    }

    func testLabelsByName() {
        XCTAssertEqual(filter("label:work"), ["inMailbox": "L3C100"])
        XCTAssertEqual(filter("label:\"Travel plans\""), ["inMailbox": "L4C100"])
        // No such label: nothing matches, as on the web.
        XCTAssertEqual(filter("label:nope"), ["inMailbox": "L0C0"])
        // Any label: in a mailbox other than every folder, whatever the number of labels.
        XCTAssertEqual(filter("has:userlabels"), ["inMailboxOtherThan": ["inbox", "archive", "drafts", "sent", "junk", "trash", "snoozed"]])
    }

    func testIsWords() {
        XCTAssertEqual(filter("is:starred"), ["hasKeyword": "$flagged"])
        XCTAssertEqual(filter("is:important"), ["hasKeyword": "$important"])
        XCTAssertEqual(filter("is:read"), ["hasKeyword": "$seen"])
        XCTAssertEqual(filter("is:snoozed"), ["inMailbox": "snoozed"])
        XCTAssertNil(filter("is:sparkly"))
    }

    func testFoldersScopeTheSearch() {
        let spam = SearchQuery("in:spam invoice", mailboxes: boxes)
        XCTAssertTrue(spam.scoped)
        XCTAssertFalse(spam.everywhere)
        XCTAssertEqual(spam.filter, ["operator": "AND", "conditions": [["inMailbox": "junk"], ["text": "invoice"]]])
        let anywhere = SearchQuery("in:anywhere invoice", mailboxes: boxes)
        XCTAssertTrue(anywhere.scoped)
        XCTAssertTrue(anywhere.everywhere)
        XCTAssertEqual(anywhere.filter, ["text": "invoice"])
        XCTAssertFalse(SearchQuery("invoice", mailboxes: boxes).scoped)
        XCTAssertFalse(SearchQuery("in:nowhere", mailboxes: boxes).scoped)
        // Leaving one folder out still says where to look.
        let notTrash = SearchQuery("-in:trash", mailboxes: boxes)
        XCTAssertTrue(notTrash.scoped)
        XCTAssertEqual(notTrash.filter, ["operator": "NOT", "conditions": [["inMailbox": "trash"]]])
    }

    func testDatesAndSpans() {
        XCTAssertEqual(filter("before:2026/11/05"), ["before": "2026-11-05T00:00:00Z"])
        XCTAssertEqual(filter("after:2026-1-5"), ["after": "2026-01-05T00:00:00Z"])
        XCTAssertNil(filter("before:someday"))
        XCTAssertEqual(filter("newer_than:7d"), ["after": "2027-01-08T08:00:00Z"])
        XCTAssertEqual(filter("older_than:2m"), ["before": "2026-11-16T08:00:00Z"])
        XCTAssertEqual(filter("older_than:1y"), ["before": "2026-01-15T08:00:00Z"])
        XCTAssertEqual(filter("newer_than:999999999y"), ["after": "1970-01-01T00:00:00Z"])
        XCTAssertNil(filter("newer_than:1.5d"))
        XCTAssertNil(filter("newer_than:+3d"))
        XCTAssertNil(filter("newer_than:3w"))
        // As Gmail reads them; a day that doesn't exist isn't one; a time without a zone is UTC.
        XCTAssertEqual(filter("before:11/05/2026"), ["before": "2026-11-05T00:00:00Z"])
        XCTAssertNil(filter("before:2026/02/30"))
        XCTAssertEqual(filter("after:2026-11-05T09:30"), ["after": "2026-11-05T09:30:00Z"])
        XCTAssertEqual(filter("after:2026-11-05T11:30:00+02:00"), ["after": "2026-11-05T09:30:00Z"])
    }

    func testTheSharedParserReadsWordsAsTheWebDoes() {
        // The tokenizer the web's server runs too (engine/search, as WebAssembly there).
        XCTAssertEqual(SearchQuery.tokens("-from:\"Bob Smith\" x-y:z -"), [
            SearchQuery.Token(key: "from", value: "Bob Smith", negate: true, typed: "-from:\"Bob Smith\""),
            SearchQuery.Token(key: nil, value: "x-y:z", negate: false, typed: "x-y:z"),
            SearchQuery.Token(key: nil, value: "-", negate: false, typed: "-"),
        ])
        XCTAssertEqual(filter("caf\u{00e9}\u{00a0}\u{6771}\u{4eac}"), ["text": "caf\u{00e9} \u{6771}\u{4eac}"])
    }

    func testSizesAreThe1024sOfTheWeb() {
        // Bigger than a megabyte; JMAP's minSize counts the size itself.
        XCTAssertEqual(filter("larger:1M"), ["minSize": 1_048_577])
        XCTAssertEqual(filter("smaller:500kb"), ["maxSize": 512_000])
        XCTAssertEqual(filter("larger:2.5k"), ["minSize": 2561])
        XCTAssertEqual(filter("smaller:1024"), ["maxSize": 1024])
        XCTAssertNil(filter("larger:inf"))
        XCTAssertNil(filter("larger:0x10"))
        XCTAssertNil(filter("larger:1e9"))
        XCTAssertEqual(filter("larger:999999999999g"), ["minSize": .number(1e15 + 1)])
    }

    func testWrenSearchFilters() {
        XCTAssertEqual(filter("deliveredto:shop+news@example.org"), ["deliveredTo": "shop+news@example.org"])
        XCTAssertEqual(filter("category:promotions"), ["category": "promotions"])
        XCTAssertEqual(filter("category:forums"), ["category": "updates"])
        XCTAssertEqual(filter("filename:\"Invoice %_.pdf\""), ["filename": "Invoice %_.pdf"])
        XCTAssertEqual(filter("has:package"), ["hasPackage": true])
        XCTAssertEqual(filter("-has:tracking"), ["operator": "NOT", "conditions": [["hasPackage": true]]])
        XCTAssertEqual(filter("-filename:pdf"), ["operator": "NOT", "conditions": [["filename": "pdf"]]])
    }

    func testNoBroaderResultsOnOlderServers() {
        let q = SearchQuery("deliveredto:me@example.com category:promotions has:package filename:pdf report", mailboxes: boxes, features: [])
        XCTAssertEqual(q.unsupported, ["deliveredto:me@example.com", "category:promotions", "has:package", "filename:pdf"])
        XCTAssertEqual(q.filter, SearchQuery.nothing)
        let older = SearchQuery("category:updates -has:package", mailboxes: boxes, features: [Feature.categories])
        XCTAssertEqual(older.unsupported, ["-has:package"])
        XCTAssertEqual(older.filter, SearchQuery.nothing)
        XCTAssertEqual(SearchQuery("category:updates", mailboxes: boxes, features: [Feature.categories]).filter, ["category": "updates"])
        XCTAssertEqual(SearchQuery("\"two words\"", mailboxes: boxes, features: []).unsupported, ["\"two words\""])
    }

    func testEditingOneFieldPreservesTheOthers() {
        let typed = "is:unread newer_than:7d filename:\"May 50%_off.pdf\" -has:attachment -from:\"Bob Smith\" -\"two words\" deliveredto:me+shop category:updates has:package"
        var fields = SearchFields(parsing: typed)
        XCTAssertEqual(fields.without, "\"two words\"")
        XCTAssertFalse(fields.hasAttachment)
        XCTAssertTrue(fields.hasPackage)
        XCTAssertEqual(fields.filename, "May 50%_off.pdf")
        XCTAssertEqual(fields.category, "updates")
        XCTAssertEqual(fields.deliveredTo, "me+shop")
        XCTAssertEqual(fields.other, "is:unread -has:attachment -from:\"Bob Smith\"")
        fields.from = "Grace Hopper"
        XCTAssertEqual(SearchFields(parsing: fields.query), fields)
        XCTAssertTrue(fields.query.contains("-\"two words\""))
        let repeated = SearchFields(parsing: "from:ada from:alan newer_than:3d -in:trash")
        XCTAssertEqual(repeated.other, "from:alan newer_than:3d -in:trash")
        XCTAssertEqual(SearchFields(parsing: repeated.query), repeated)
    }

    func testUnknownKeysAreSearchedAsWords() {
        XCTAssertEqual(filter("foo:bar"), ["phrase": "foo bar"])
    }

    func testLongSearchesAreCutShortLikeOnTheWeb() {
        // Three parameters each at most, so 24 stay well under the server's 90.
        let text = (1...30).map { "to:p\($0)@example.com" }.joined(separator: " ")
        XCTAssertEqual(filter(text)?["conditions"]?.array?.count, 24)
        XCTAssertTrue(SearchFields(parsing: text).tooManyTerms)
        XCTAssertEqual(filter("one two three four five six seven eight nine ten eleven twelve thirteen"),
                       ["operator": "AND", "conditions": [["text": "one two three four five six seven eight nine ten eleven twelve"], ["text": "thirteen"]]])
    }

    func testOptionsPanelReadsAndWritesSearches() {
        var fields = SearchFields()
        fields.from = "Ada Lovelace"
        fields.subject = "notes"
        fields.words = "engine \"analytical machine\""
        fields.without = "draft spam"
        fields.hasAttachment = true
        fields.within = "7d"
        fields.folder = "archive"
        XCTAssertEqual(fields.query, "from:\"Ada Lovelace\" subject:notes engine \"analytical machine\" -draft -spam has:attachment newer_than:7d in:archive")
        XCTAssertEqual(SearchFields(parsing: fields.query), fields)
        // A span the panel doesn't offer stays in the words of the search, not in the panel.
        let other = SearchFields(parsing: "in:anywhere newer_than:3d")
        XCTAssertEqual(other.within, "")
        XCTAssertEqual(other.folder, "anywhere")
        XCTAssertEqual(SearchFields().query, "")
        // in:all is in:anywhere; a place the panel doesn't offer shows as All Mail.
        XCTAssertEqual(SearchFields(parsing: "in:all lunch").folder, "anywhere")
        XCTAssertEqual(SearchFields(parsing: "in:Sent").folder, "sent")
        XCTAssertEqual(SearchFields(parsing: "in:snoozed").folder, "")
        XCTAssertEqual(SearchFields.places.first, SearchFields.Choice("All Mail", ""))
        XCTAssertEqual(SearchFields.spans.map(\.value), ["", "1d", "7d", "1m", "6m", "1y"])
    }

    func testSearchesJoinWhatTheListShows() {
        // One condition joins the list's own; more go alongside it in one AND, so the filter stays shallow.
        XCTAssertEqual(JMAPClient.listFilter(mailbox: "inbox", search: filter("lunch")), ["inMailbox": "inbox", "text": "lunch"])
        XCTAssertEqual(JMAPClient.listFilter(mailbox: "inbox", search: filter("from:ada lunch")), ["operator": "AND", "conditions": [
            ["inMailbox": "inbox"], ["from": "ada"], ["text": "lunch"],
        ]])
        // The same property twice stays two conditions.
        XCTAssertEqual(JMAPClient.listFilter(mailbox: "inbox", unreadOnly: true, search: filter("is:unread")), ["operator": "AND", "conditions": [
            ["inMailbox": "inbox", "notKeyword": "$seen"], ["notKeyword": "$seen"],
        ]])
        // A view's search keeps the view: starred mail outside Spam and Trash.
        XCTAssertEqual(JMAPClient.listFilter(mailbox: nil, excluding: ["junk", "trash"], keyword: "$flagged", search: filter("lunch")), ["operator": "AND", "conditions": [
            ["hasKeyword": "$flagged", "text": "lunch"], ["operator": "NOT", "conditions": [["inMailbox": "junk"], ["inMailbox": "trash"]]],
        ]])
        // Words that say where to look are the whole filter.
        XCTAssertEqual(JMAPClient.listFilter(mailbox: nil, search: filter("in:sent lunch")), ["operator": "AND", "conditions": [["inMailbox": "sent"], ["text": "lunch"]]])
        XCTAssertEqual(JMAPClient.listFilter(mailbox: nil, search: nil), [:])
    }

    func testScheduledIsSearchedBySubjectAndRecipients() {
        let email = Email(id: "M1", threadId: "T1", mailboxIds: ["drafts": true], keywords: [:], to: [EmailAddress(name: "Grace Hopper", email: "grace@example.com")], subject: "Lunch on Friday")
        let row = Conversation(email: email, count: 1)
        XCTAssertTrue(row.matches("lunch GRACE"))
        XCTAssertTrue(row.matches("example.com"))
        XCTAssertTrue(row.matches(" "))
        XCTAssertFalse(row.matches("lunch ada"))
    }
}
