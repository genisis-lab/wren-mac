import Foundation

/// A package found in shipping mail, put together by the server from every email about it (Wren's Package/get).
public struct Package: Identifiable, Hashable, Sendable {
    public var id: String
    public var emailId: String
    public var threadId: String
    public var status: String?
    /// When the status was reported (milliseconds since 1970).
    public var statusAt: Double
    /// The expected delivery day, as UTC midnight in milliseconds.
    public var eta: Double?
    public var merchant: String?
    public var carrier: String?
    public var tracking: String?
    public var order: String?
    public var item: String?
    public var items: Int?
    /// The picture through Wren's image proxy, or nil.
    public var imageUrl: URL?
    public var orderUrl: URL?
    public var trackUrl: URL?
    public var emails: Int

    public init(
        id: String, emailId: String = "", threadId: String = "", status: String? = nil, statusAt: Double = 0, eta: Double? = nil,
        merchant: String? = nil, carrier: String? = nil, tracking: String? = nil, order: String? = nil, item: String? = nil,
        items: Int? = nil, imageUrl: URL? = nil, orderUrl: URL? = nil, trackUrl: URL? = nil, emails: Int = 1
    ) {
        self.id = id
        self.emailId = emailId.isEmpty ? id : emailId
        self.threadId = threadId
        self.status = status
        self.statusAt = statusAt
        self.eta = eta
        self.merchant = merchant
        self.carrier = carrier
        self.tracking = tracking
        self.order = order
        self.item = item
        self.items = items
        self.imageUrl = imageUrl
        self.orderUrl = orderUrl
        self.trackUrl = trackUrl
        self.emails = emails
    }

    init?(json: JSON) {
        guard let id = json["id"]?.string else { return nil }
        func text(_ key: String) -> String? { json[key]?.string.flatMap { $0.isEmpty ? nil : $0 } }
        func link(_ key: String) -> URL? { text(key).flatMap { URL(string: $0) } }
        self.init(
            id: id, emailId: text("emailId") ?? id, threadId: text("threadId") ?? "", status: text("status"),
            statusAt: json["statusAt"]?.milliseconds ?? 0, eta: json["eta"]?.milliseconds, merchant: text("merchant"), carrier: text("carrier"),
            tracking: text("tracking"), order: text("order"), item: text("item"), items: json["items"]?.int,
            imageUrl: link("imageUrl"), orderUrl: link("orderUrl"), trackUrl: link("trackUrl"), emails: json["emails"]?.int ?? 1
        )
    }
}

/// A sender of list mail (Wren's Subscription/get).
public struct ListSubscription: Identifiable, Hashable, Sendable {
    /// The sender's address.
    public var id: String
    public var name: String
    /// Emails in the last 30 days.
    public var recent: Int
    public var total: Int
    /// The newest email's date (milliseconds since 1970).
    public var lastAt: Double
    /// The newest email, which `unsubscribe(from:account:)` takes.
    public var emailId: String
    public var unsubscribedAt: Double?

    public init(id: String, name: String = "", recent: Int = 0, total: Int = 0, lastAt: Double = 0, emailId: String = "", unsubscribedAt: Double? = nil) {
        self.id = id
        self.name = name
        self.recent = recent
        self.total = total
        self.lastAt = lastAt
        self.emailId = emailId
        self.unsubscribedAt = unsubscribedAt
    }

    init?(json: JSON) {
        guard let sender = json["sender"]?.string ?? json["id"]?.string else { return nil }
        self.init(
            id: sender, name: json["name"]?.string ?? "", recent: json["recent"]?.int ?? 0, total: json["total"]?.int ?? 0,
            lastAt: json["lastAt"]?.milliseconds ?? 0, emailId: json["emailId"]?.string ?? "", unsubscribedAt: json["unsubscribedAt"]?.milliseconds
        )
    }

    /// The name, or the address when there is none.
    public var who: String { name.isEmpty ? id : name }
}

extension JSON {
    /// A time as milliseconds since 1970: the server sends UTCDates ("2026-10-06T00:00:00Z"); a number is taken as is.
    var milliseconds: Double? {
        switch self {
        case .number(let n): return n
        case .string(let s): return parseUTCDate(s).map { $0.timeIntervalSince1970 * 1000 }
        default: return nil
        }
    }
}

extension JMAPClient {
    /// Every package found in the account's shipping mail. Own account only.
    public func packages(account: String) async throws -> [Package] {
        let r = try await call([("Package/get", ["accountId": .string(account), "ids": .null])])
        return (r[0]["list"]?.array ?? []).compactMap { Package(json: $0) }
    }

    /// The senders of list mail, busiest first as the server lists them. Own account only.
    public func subscriptions(account: String) async throws -> [ListSubscription] {
        let r = try await call([("Subscription/get", ["accountId": .string(account), "ids": .null])])
        return (r[0]["list"]?.array ?? []).compactMap { ListSubscription(json: $0) }
    }
}

/// How a package's status looks, as the web's order card has it.
public enum ParcelTone: Sendable { case ok, warn, danger, accent }

/// One group on the Packages page.
public struct ParcelSection: Identifiable, Sendable {
    public var title: String
    public var packages: [Package]
    public var id: String { title }
}

/// The web's words for a package: the card's headline, the inbox chip, the ETA. Pure, so they take `now` and a time zone.
public enum ParcelText {
    private static let day: Double = 86_400_000

    private static func calendar(_ zone: TimeZone) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        return c
    }

    private static func format(_ date: Date, _ template: String, _ zone: TimeZone, _ locale: Locale) -> String {
        let f = DateFormatter()
        f.locale = locale
        f.timeZone = zone
        f.setLocalizedDateFormatFromTemplate(template)
        return f.string(from: date)
    }

    /// "Thu, Oct 8", with the year when it isn't this year (in `zone`).
    static func dayName(_ date: Date, now: Date, zone: TimeZone, locale: Locale) -> String {
        let cal = calendar(zone)
        let sameYear = cal.component(.year, from: date) == cal.component(.year, from: now)
        return format(date, sameYear ? "EEEMMMd" : "EEEMMMdy", zone, locale)
    }

    /// When the status was reported: "Tue, Oct 6".
    public static func dayText(_ ms: Double, now: Date, zone: TimeZone = .current, locale: Locale = .current) -> String {
        dayName(Date(timeIntervalSince1970: ms / 1000), now: now, zone: zone, locale: locale)
    }

    /// An expected day (UTC midnight): "Today", "Tomorrow", "Thu, Oct 8".
    public static func etaText(_ eta: Double, now: Date, zone: TimeZone = .current, locale: Locale = .current) -> String {
        let cal = calendar(zone)
        let c = cal.dateComponents([.year, .month, .day], from: now)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC") ?? zone
        let today = utc.date(from: DateComponents(year: c.year, month: c.month, day: c.day)) ?? now
        let days = Int(((eta - today.timeIntervalSince1970 * 1000) / day).rounded())
        if days == 0 { return "Today" }
        if days == 1 { return "Tomorrow" }
        let date = Date(timeIntervalSince1970: eta / 1000)
        let sameYear = utc.component(.year, from: date) == c.year
        return format(date, sameYear ? "EEEMMMd" : "EEEMMMdy", utc.timeZone, locale)
    }

    /// "today" and "tomorrow" in the middle of a sentence.
    static func inSentence(_ s: String) -> String { s == "Today" || s == "Tomorrow" ? s.lowercased() : s }

    public static func tone(_ status: String?) -> ParcelTone {
        switch status {
        case "delivered", "ready_for_pickup": .ok
        case "delayed": .warn
        case "cancelled": .danger
        default: .accent
        }
    }

    /// The item's name, or what the package is ("Your Macy's order").
    public static func title(_ p: Package) -> String {
        if let item = p.item { return item }
        if let merchant = p.merchant { return "Your \(merchant) order" }
        if let carrier = p.carrier { return "\(carrier) package" }
        return "Your package"
    }

    /// The big two lines: "Delivered" and "Tue, Oct 6", "Arriving" and "Tomorrow".
    public static func headline(_ p: Package, now: Date, zone: TimeZone = .current, locale: Locale = .current) -> (title: String, when: String?) {
        let arriving = p.eta.map { etaText($0, now: now, zone: zone, locale: locale) }
        let reported = dayText(p.statusAt, now: now, zone: zone, locale: locale)
        switch p.status {
        case "delivered": return ("Delivered", reported)
        case "out_for_delivery": return ("Out for delivery", "Arriving today")
        case "ready_for_pickup": return ("Ready for pickup", reported)
        case "delayed": return ("Delayed", arriving.map { "Now arriving \(inSentence($0))" })
        case "cancelled": return ("Cancelled", reported)
        case "returned": return ("Returned", reported)
        case "shipped", "in_transit":
            if let arriving { return ("Arriving", arriving) }
            return (p.status == "shipped" ? "Shipped" : "On the way", reported)
        case "ordered":
            if let arriving { return ("Arriving", arriving) }
            return ("Ordered", reported)
        default:
            if let arriving { return ("Arriving", arriving) }
            return ("Package update", reported)
        }
    }

    /// Short, for an inbox row: "Delivered", "Arriving Thu".
    public static func chip(_ p: Package, now: Date, zone: TimeZone = .current, locale: Locale = .current) -> String? {
        let soon = p.eta.map { inSentence(etaText($0, now: now, zone: zone, locale: locale)).components(separatedBy: ",")[0] }
        switch p.status {
        case "delivered": return "Delivered"
        case "out_for_delivery": return "Out for delivery"
        case "ready_for_pickup": return "Ready for pickup"
        case "delayed": return "Delayed"
        case "cancelled": return "Cancelled"
        case "returned": return "Returned"
        case "shipped", "in_transit":
            if let soon { return "Arriving \(soon)" }
            return p.status == "shipped" ? "Shipped" : "On the way"
        case "ordered": return soon.map { "Arriving \($0)" } ?? "Ordered"
        default: return soon.map { "Arriving \($0)" }
        }
    }

    /// The card's progress bar: which of Ordered, Shipped, Out for delivery, Delivered the status is at (nil when it isn't one).
    public static let steps = ["Ordered", "Shipped", "Out for delivery", "Delivered"]

    public static func step(_ status: String?) -> Int? {
        switch status {
        case "ordered": 0
        case "shipped", "in_transit", "delayed": 1
        case "out_for_delivery": 2
        case "delivered", "ready_for_pickup": 3
        default: nil
        }
    }

    /// "6 items from Macy's", "From Macy's" (under the item's name), or just the count.
    public static func subtitle(_ p: Package) -> String? {
        let count = (p.items ?? 0) > 1 ? "\(p.items ?? 0) items" : nil
        guard p.item != nil else { return count }
        if let count, let merchant = p.merchant { return "\(count) from \(merchant)" }
        if let count { return count }
        return p.merchant.map { "From \($0)" }
    }

    /// The packages page's grey line: "2 items · from Macy's · UPS 1Z999".
    public static func details(_ p: Package) -> String {
        var parts: [String] = []
        if let n = p.items, n > 1 { parts.append("\(n) items") }
        if let m = p.merchant { parts.append("from \(m)") }
        if let t = p.tracking { parts.append("\(p.carrier ?? "Tracking") \(t)") }
        return parts.joined(separator: " · ")
    }

    /// The packages page's three groups, in the web's order: soonest first, then newest news first.
    public static func sections(_ list: [Package]) -> [ParcelSection] {
        let done: Set<String> = ["delivered", "cancelled", "returned"]
        let coming = list.filter { !done.contains($0.status ?? "") }.sorted {
            let a = $0.eta ?? .infinity, b = $1.eta ?? .infinity
            return a != b ? a < b : $0.statusAt > $1.statusAt
        }
        let delivered = list.filter { $0.status == "delivered" }.sorted { $0.statusAt > $1.statusAt }
        let other = list.filter { $0.status == "cancelled" || $0.status == "returned" }.sorted { $0.statusAt > $1.statusAt }
        let all = [("On the way", coming), ("Delivered", delivered), ("Cancelled and returned", other)]
        return all.filter { !$0.1.isEmpty }.map { ParcelSection(title: $0.0, packages: $0.1) }
    }

    /// The subscriptions page's grey line: "3 emails in the last 30 days" or "Last email Oct 8".
    public static func subscriptionDetail(_ s: ListSubscription, now: Date, zone: TimeZone = .current, locale: Locale = .current) -> String {
        if s.recent > 0 { return "\(s.recent) email\(s.recent == 1 ? "" : "s") in the last 30 days" }
        return "Last email \(shortDate(s.lastAt, now: now, zone: zone, locale: locale))"
    }

    /// "Oct 8", with the year when it isn't this year.
    public static func shortDate(_ ms: Double, now: Date, zone: TimeZone = .current, locale: Locale = .current) -> String {
        let date = Date(timeIntervalSince1970: ms / 1000)
        let cal = calendar(zone)
        let sameYear = cal.component(.year, from: date) == cal.component(.year, from: now)
        return format(date, sameYear ? "MMMd" : "MMMdy", zone, locale)
    }
}
