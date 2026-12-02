import Foundation

/// One of the web's label colours.
public struct LabelColor: Hashable, Sendable {
    public let name: String
    /// "#rrggbb", lower case, as the server stores it.
    public let hex: String

    /// The web's ten (LABEL_COLORS), with plain names.
    public static let all: [LabelColor] = [
        LabelColor(name: "Slate", hex: "#64748b"), LabelColor(name: "Red", hex: "#ef4444"),
        LabelColor(name: "Orange", hex: "#f97316"), LabelColor(name: "Yellow", hex: "#eab308"),
        LabelColor(name: "Green", hex: "#22c55e"), LabelColor(name: "Teal", hex: "#14b8a6"),
        LabelColor(name: "Blue", hex: "#3b82f6"), LabelColor(name: "Indigo", hex: "#6366f1"),
        LabelColor(name: "Purple", hex: "#a855f7"), LabelColor(name: "Pink", hex: "#ec4899"),
    ]

    /// Red, green and blue (0 to 1) of "#rrggbb"; nil for anything else.
    public static func rgb(_ hex: String) -> (r: Double, g: Double, b: Double)? {
        guard hex.count == 7, hex.hasPrefix("#"), let n = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        return (Double((n >> 16) & 255) / 255, Double((n >> 8) & 255) / 255, Double(n & 255) / 255)
    }
}

/// A label shown on a row: its name with its colour, so the view needn't look the colour up.
public struct RowLabel: Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var color: String?

    public init(id: String, name: String, color: String? = nil) {
        self.id = id
        self.name = name
        self.color = color
    }
}

extension JMAPClient {
    /// Give a label a colour ("#rrggbb"); needs Feature.labelColors.
    public func setLabelColor(_ id: String, to color: String, account: String) async throws {
        let r = try await call([("Mailbox/set", ["accountId": .string(account), "update": [id: ["color": .string(color)]]])])
        try checkSet(r[0])
    }
}
