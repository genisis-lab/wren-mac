import Foundation
import XCTest
@testable import WrenKit

/// Packages and Subscriptions: the requests, what the server's answers decode to, and the web's words for them.
final class PackagesAndListsTests: XCTestCase {
    private static let utc = TimeZone(identifier: "UTC")!
    private static let us = Locale(identifier: "en_US")
    /// Monday 5 October 2026, 15:00 UTC.
    private static let now = Date(timeIntervalSince1970: ms("2026-10-05T15:00:00Z") / 1000)

    private static func ms(_ iso: String) -> Double {
        (ISO8601DateFormatter().date(from: iso)?.timeIntervalSince1970 ?? 0) * 1000
    }

    private func package(_ status: String?, eta: String? = nil, at: String = "2026-10-03T10:00:00Z") -> Package {
        Package(id: "E1", status: status, statusAt: Self.ms(at), eta: eta.map { Self.ms($0 + "T00:00:00Z") })
    }

    private func headline(_ p: Package) -> String {
        let h = ParcelText.headline(p, now: Self.now, zone: Self.utc, locale: Self.us)
        return [h.title, h.when].compactMap { $0 }.joined(separator: " / ")
    }

    func testEtaSaysTodayTomorrowOrTheDay() {
        func eta(_ day: String) -> String { ParcelText.etaText(Self.ms(day + "T00:00:00Z"), now: Self.now, zone: Self.utc, locale: Self.us) }
        XCTAssertEqual(eta("2026-10-05"), "Today")
        XCTAssertEqual(eta("2026-10-06"), "Tomorrow")
        XCTAssertEqual(eta("2026-10-08"), "Thu, Oct 8")
        XCTAssertEqual(eta("2027-01-08"), "Fri, Jan 8, 2027")
        // Late in the evening in New York it is still the 5th there, though already the 6th in UTC.
        let late = Date(timeIntervalSince1970: Self.ms("2026-10-06T02:00:00Z") / 1000)
        let ny = TimeZone(identifier: "America/New_York")!
        XCTAssertEqual(ParcelText.etaText(Self.ms("2026-10-05T00:00:00Z"), now: late, zone: ny, locale: Self.us), "Today")
    }

    func testHeadlines() {
        XCTAssertEqual(headline(package("delivered")), "Delivered / Sat, Oct 3")
        XCTAssertEqual(headline(package("out_for_delivery")), "Out for delivery / Arriving today")
        XCTAssertEqual(headline(package("in_transit", eta: "2026-10-06")), "Arriving / Tomorrow")
        XCTAssertEqual(headline(package("in_transit")), "On the way / Sat, Oct 3")
        XCTAssertEqual(headline(package("shipped")), "Shipped / Sat, Oct 3")
        XCTAssertEqual(headline(package("delayed", eta: "2026-10-05")), "Delayed / Now arriving today")
        XCTAssertEqual(headline(package("delayed", eta: "2026-10-08")), "Delayed / Now arriving Thu, Oct 8")
        XCTAssertEqual(headline(package("delayed")), "Delayed")
        XCTAssertEqual(headline(package("ordered")), "Ordered / Sat, Oct 3")
        XCTAssertEqual(headline(package(nil)), "Package update / Sat, Oct 3")
        XCTAssertEqual(headline(package("cancelled", at: "2025-12-30T10:00:00Z")), "Cancelled / Tue, Dec 30, 2025")
    }

    func testChipTitleAndTone() {
        func chip(_ p: Package) -> String? { ParcelText.chip(p, now: Self.now, zone: Self.utc, locale: Self.us) }
        XCTAssertEqual(chip(package("in_transit", eta: "2026-10-08")), "Arriving Thu")
        XCTAssertEqual(chip(package("in_transit", eta: "2026-10-06")), "Arriving tomorrow")
        XCTAssertEqual(chip(package("shipped")), "Shipped")
        XCTAssertEqual(chip(package("delivered")), "Delivered")
        XCTAssertNil(chip(package(nil)))
        XCTAssertEqual(ParcelText.tone("delivered"), .ok)
        XCTAssertEqual(ParcelText.tone("delayed"), .warn)
        XCTAssertEqual(ParcelText.tone("cancelled"), .danger)
        XCTAssertEqual(ParcelText.tone("shipped"), .accent)
        XCTAssertEqual(ParcelText.title(Package(id: "a", item: "Socks")), "Socks")
        XCTAssertEqual(ParcelText.title(Package(id: "a", merchant: "Macy’s")), "Your Macy’s order")
        XCTAssertEqual(ParcelText.title(Package(id: "a", carrier: "UPS")), "UPS package")
        XCTAssertEqual(ParcelText.title(Package(id: "a")), "Your package")
        XCTAssertEqual(ParcelText.subtitle(Package(id: "a", merchant: "Macy’s", item: "Socks", items: 6)), "6 items from Macy’s")
        XCTAssertEqual(ParcelText.subtitle(Package(id: "a", merchant: "Macy’s", item: "Socks")), "From Macy’s")
        XCTAssertEqual(ParcelText.details(Package(id: "a", merchant: "Macy’s", carrier: "UPS", tracking: "1Z9", items: 2)), "2 items · from Macy’s · UPS 1Z9")
    }

    func testSectionsAndSubscriptionLines() {
        let list = [
            package("delivered", at: "2026-10-01T10:00:00Z"), package("in_transit", eta: "2026-10-08"), package("ordered"),
            package("in_transit", eta: "2026-10-06"), package("returned"),
        ]
        let sections = ParcelText.sections(list)
        XCTAssertEqual(sections.map(\.title), ["On the way", "Delivered", "Cancelled and returned"])
        XCTAssertEqual(sections[0].packages.map(\.status), ["in_transit", "in_transit", "ordered"])
        XCTAssertEqual(sections[0].packages[0].eta, Self.ms("2026-10-06T00:00:00Z"))
        func line(_ s: ListSubscription) -> String { ParcelText.subscriptionDetail(s, now: Self.now, zone: Self.utc, locale: Self.us) }
        XCTAssertEqual(line(ListSubscription(id: "a@b.test", recent: 1)), "1 email in the last 30 days")
        XCTAssertEqual(line(ListSubscription(id: "a@b.test", recent: 4)), "4 emails in the last 30 days")
        XCTAssertEqual(line(ListSubscription(id: "a@b.test", lastAt: Self.ms("2026-08-09T10:00:00Z"))), "Last email Aug 9")
    }

    private func client() -> JMAPClient {
        JMAPClient(server: URL(string: "https://mail.test")!, username: "ada@wren.test", password: "wren_app", http: Mock.session)
    }

    func testAsksForEverythingAndDecodes() async throws {
        nonisolated(unsafe) var seen: [(String, JSON)] = []
        Mock.handler = { request in
            if request.url?.path == "/jmap/session" {
                return Mock.Reply(status: 200, json: [
                    "apiUrl": "https://mail.test/jmap/api", "downloadUrl": "", "uploadUrl": "", "username": "ada@wren.test",
                    "capabilities": [Capability.core: [:], Capability.mail: [:], Capability.wren: [:]],
                    "accounts": ["u1": ["name": "ada@wren.test", "isPersonal": true, "accountCapabilities": [Capability.mail: [:]]]],
                ])
            }
            let body = try JSONDecoder().decode(JSON.self, from: Mock.body(of: request))
            let call = body["methodCalls"]?.array?[0].array ?? []
            seen.append((call[0].string ?? "", call[1]))
            let list: JSON = call[0].string == "Package/get"
                ? [["id": "E1", "emailId": "E1", "threadId": "T1", "status": "in_transit", "statusAt": "2026-10-03T10:00:00Z", "eta": "2026-10-06T00:00:00Z",
                    "merchant": "Macy’s", "carrier": "UPS", "tracking": "1Z9", "order": "O-1", "item": "Socks", "items": 3, "image": "http://x/i.png",
                    "imageUrl": "https://mail.test/img/1", "orderUrl": "https://shop.test/o", "trackUrl": nil, "emails": 2]]
                : [["id": "news@x.test", "sender": "news@x.test", "name": "News", "recent": 3, "total": 40, "lastAt": "2026-10-04T08:30:00Z", "emailId": "E9", "unsubscribedAt": nil]]
            return Mock.Reply(status: 200, json: ["methodResponses": [[call[0], ["list": list], "0"]]])
        }
        let packages = try await client().packages(account: "u1")
        let subscriptions = try await client().subscriptions(account: "u1")
        XCTAssertEqual(seen.map(\.0), ["Package/get", "Subscription/get"])
        XCTAssertEqual(seen[0].1, ["accountId": "u1", "ids": nil])
        XCTAssertEqual(seen[1].1, ["accountId": "u1", "ids": nil])
        let p = try XCTUnwrap(packages.first)
        XCTAssertEqual(p.threadId, "T1")
        // Times come as UTCDates, as the server sends them.
        XCTAssertEqual(p.statusAt, Self.ms("2026-10-03T10:00:00Z"))
        XCTAssertEqual(p.eta, Self.ms("2026-10-06T00:00:00Z"))
        XCTAssertEqual(p.items, 3)
        XCTAssertEqual(p.imageUrl?.absoluteString, "https://mail.test/img/1")
        XCTAssertNil(p.trackUrl)
        XCTAssertEqual(p.emails, 2)
        let s = try XCTUnwrap(subscriptions.first)
        XCTAssertEqual(s.id, "news@x.test")
        XCTAssertEqual(s.emailId, "E9")
        XCTAssertEqual(s.recent, 3)
        XCTAssertEqual(s.lastAt, Self.ms("2026-10-04T08:30:00Z"))
        XCTAssertNil(s.unsubscribedAt)
    }
}
