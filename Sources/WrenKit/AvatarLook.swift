import Foundation

/// How a sender's circle looks without a picture, the same as on the web (format.ts initials and colorFor).
public enum AvatarLook {
    /// The web's colours, as 0xRRGGBB.
    public static let colors: [UInt32] = [
        0xb45309, 0xd93025, 0x188038, 0x1a73e8, 0xa142f4, 0xc2185b, 0x0b7285, 0x8d5b00, 0x5f6368, 0xc5221f, 0x137333, 0x7627bb,
    ]

    /// The colour for an address (or name): the same one every time, and the same as on the web.
    public static func color(for key: String) -> UInt32 {
        var h: UInt32 = 0
        for unit in key.lowercased().utf16 { h = h &* 31 &+ UInt32(unit) }
        return colors[Int(h % UInt32(colors.count))]
    }

    /// First letters of the first and last words of a name ("Ada Lovelace" is "AL"); "?" for nothing.
    public static func initials(_ name: String) -> String {
        var cut = name
        if let end = cut.firstIndex(where: { "<>\"@".contains($0) }) { cut = String(cut[..<end]) }
        let parts = cut.split(whereSeparator: { $0.isWhitespace })
        guard let first = parts.first else { return (name.first.map(String.init) ?? "?").uppercased() }
        let last = parts.count > 1 ? parts[parts.count - 1].first.map(String.init) ?? "" : ""
        return ((first.first.map(String.init) ?? "") + last).uppercased()
    }
}
