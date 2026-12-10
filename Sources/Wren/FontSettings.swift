import AppKit
import SwiftUI

/// Settings → Fonts & Colors: the fonts of the message list and of messages, and the colours of quoted text.
/// "" and 0 mean the system's own.
struct FontsSettings: View {
    @AppStorage("listFontName") private var listName = ""
    @AppStorage("listFontSize") private var listSize = 0.0
    @AppStorage("messageFontName") private var messageName = ""
    @AppStorage("messageFontSize") private var messageSize = 0.0
    @AppStorage("fixedFontName") private var fixedName = ""
    @AppStorage("fixedFontSize") private var fixedSize = 0.0
    @AppStorage("plainTextFixedWidth") private var plainFixed = false
    @AppStorage(ReaderTextSize.key) private var textSize = 1.0
    @AppStorage("colorQuotes") private var colorQuotes = true
    @AppStorage("quoteColor1") private var color1 = QuoteColors.defaults[0]
    @AppStorage("quoteColor2") private var color2 = QuoteColors.defaults[1]
    @AppStorage("quoteColor3") private var color3 = QuoteColors.defaults[2]

    var body: some View {
        Form {
            Section("Fonts") {
                FontRow(title: "Message list font", name: $listName, size: $listSize, sizes: Array(11...16), system: true)
                FontRow(title: "Message font", name: $messageName, size: $messageSize, sizes: Array(11...18), system: true)
                FontRow(title: "Fixed-width font", name: $fixedName, size: $fixedSize, sizes: Array(9...18), system: false)
                Toggle("Use fixed-width font for plain text messages", isOn: $plainFixed)
                textSizePicker
            }
            Section("Quoted text") {
                Toggle("Color quoted text", isOn: $colorQuotes)
                colorRows
                Text("Each level of reply is shown in its own color.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                HStack {
                    Spacer()
                    Button("Restore Defaults") { restore() }
                }
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// How big messages are drawn, as View → Bigger (⌘+) and Smaller (⌘−) set it.
    private var textSizePicker: some View {
        Picker("Message text size", selection: Binding(
            get: { ReaderTextSize.sizes.min { abs($0 - textSize) < abs($1 - textSize) } ?? 1 },
            set: { textSize = $0 }
        )) {
            ForEach(ReaderTextSize.sizes, id: \.self) { size in
                Text(size == 1 ? "100% (Actual Size)" : "\(Int((size * 100).rounded()))%").tag(size)
            }
        }
        .help("Also View → Bigger (⌘+) and Smaller (⌘−)")
    }

    private var colorRows: some View {
        Group {
            ColorPicker("First level", selection: QuoteColors.binding($color1))
            ColorPicker("Second level", selection: QuoteColors.binding($color2))
            ColorPicker("Third level", selection: QuoteColors.binding($color3))
        }
        .disabled(!colorQuotes)
    }

    private func restore() {
        for key in ["listFontName", "listFontSize", "messageFontName", "messageFontSize", "fixedFontName", "fixedFontSize",
                    "plainTextFixedWidth", "colorQuotes", "quoteColor1", "quoteColor2", "quoteColor3"] {
            UserDefaults.standard.removeObject(forKey: key)
        }
        listName = ""
        listSize = 0
        messageName = ""
        messageSize = 0
        fixedName = ""
        fixedSize = 0
        plainFixed = false
        colorQuotes = true
        color1 = QuoteColors.defaults[0]
        color2 = QuoteColors.defaults[1]
        color3 = QuoteColors.defaults[2]
    }
}

/// One font: its label, the family and the size.
private struct FontRow: View {
    let title: String
    @Binding var name: String
    @Binding var size: Double
    let sizes: [Int]
    /// Whether "System" is a family choice (the fixed-width font's is Menlo / SF Mono).
    let system: Bool

    private static let families: [String] = NSFontManager.shared.availableFontFamilies

    var body: some View {
        LabeledContent(title) {
            HStack {
                familyPicker
                sizePicker
            }
        }
    }

    private var familyPicker: some View {
        Picker("Family", selection: $name) {
            Text(system ? "System" : "SF Mono").tag("")
            Divider()
            ForEach(Self.families, id: \.self) { family in
                Text(family).tag(family)
            }
        }
        .labelsHidden()
        .frame(width: 190)
    }

    private var sizePicker: some View {
        Picker("Size", selection: $size) {
            Text("Default").tag(0.0)
            Divider()
            ForEach(sizes, id: \.self) { value in
                Text("\(value)").tag(Double(value))
            }
        }
        .labelsHidden()
        .frame(width: 90)
    }
}

/// The fonts the app draws with, from the settings (read each time, so a change shows at once where a view watches them).
enum AppFonts {
    enum ListRole {
        /// Who the message is from.
        case name
        /// The subject, the preview and the date.
        case detail
    }

    private static func string(_ key: String) -> String { UserDefaults.standard.string(forKey: key) ?? "" }
    private static func number(_ key: String) -> Double { UserDefaults.standard.object(forKey: key) as? Double ?? 0 }

    /// A message list row's text: the system's `.body` for names and `.subheadline` for the rest, or the chosen
    /// family (with the chosen size for names, two points smaller for the rest).
    static func list(_ role: ListRole, weight: Font.Weight = .regular) -> Font {
        let family = string("listFontName")
        let size = number("listFontSize")
        if family.isEmpty && size == 0 {
            return (role == .name ? Font.body : Font.subheadline).weight(weight)
        }
        let base = size > 0 ? size : 13
        let points = role == .name ? base : max(base - 2, 9)
        if family.isEmpty { return Font.system(size: points, weight: weight) }
        return Font.custom(family, size: points).weight(weight)
    }

    /// Everything a plain text message's look depends on, to tell when to draw it again.
    static var plainSignature: String { WebFonts.signature + "|\(plainTextFixed)" }

    /// Whether a plain text message is shown in the fixed-width font.
    static var plainTextFixed: Bool { UserDefaults.standard.object(forKey: "plainTextFixedWidth") as? Bool ?? false }

    /// A plain text message's font, at the reader's text size (1 for as set).
    static func plainMessage(scale: Double) -> Font {
        if plainTextFixed {
            let size = number("fixedFontSize") > 0 ? number("fixedFontSize") : 12
            let family = string("fixedFontName")
            if family.isEmpty { return Font.system(size: size * scale, design: .monospaced) }
            return Font.custom(family, size: size * scale)
        }
        let size = number("messageFontSize") > 0 ? number("messageFontSize") : Double(NSFont.systemFontSize)
        let family = string("messageFontName")
        if family.isEmpty { return Font.system(size: size * scale) }
        return Font.custom(family, size: size * scale)
    }
}

/// The three colours of quoted text, kept as "#RRGGBB".
enum QuoteColors {
    static let defaults = ["#2E6FD8", "#2E9E4A", "#C0392B"]

    static var enabled: Bool { UserDefaults.standard.object(forKey: "colorQuotes") as? Bool ?? true }

    /// The colour of a quote level (1, 2, 3 and deeper), as "#RRGGBB".
    static func hex(level: Int) -> String {
        let index = min(max(level, 1), 3)
        let stored = UserDefaults.standard.string(forKey: "quoteColor\(index)") ?? ""
        return isHex(stored) ? stored : defaults[index - 1]
    }

    static func isHex(_ text: String) -> Bool {
        let digits = text.dropFirst()
        return text.hasPrefix("#") && digits.count == 6 && digits.allSatisfy { $0.isHexDigit }
    }

    static func binding(_ hex: Binding<String>) -> Binding<Color> {
        Binding(
            get: { Color(fontHex: hex.wrappedValue) },
            set: { hex.wrappedValue = $0.fontHex }
        )
    }

    /// The depth of a plain text line's quoting: its leading ">" marks, with or without spaces between.
    static func depth(of line: Substring) -> Int {
        var count = 0
        for character in line {
            if character == ">" { count += 1 } else if character != " " { break }
        }
        return count
    }

    /// Colours the quoted lines of a plain text message by how deep they are quoted.
    static func color(_ text: inout AttributedString, from source: String) {
        guard enabled else { return }
        var start = source.startIndex
        while start < source.endIndex {
            let end = source[start...].firstIndex(where: \.isNewline) ?? source.endIndex
            let level = depth(of: source[start..<end])
            if level > 0, let target = Range(NSRange(start..<end, in: source), in: text) {
                text[target][AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] = Color(fontHex: hex(level: level))
            }
            start = end < source.endIndex ? source.index(after: end) : end
        }
    }
}

extension Color {
    /// From "#RRGGBB" (the system's blue when it isn't one).
    init(fontHex hex: String) {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else {
            self = .blue
            return
        }
        self.init(.sRGB, red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255, blue: Double(value & 0xFF) / 255, opacity: 1)
    }

    /// As "#RRGGBB" in sRGB.
    var fontHex: String {
        let converted = NSColor(self).usingColorSpace(.sRGB) ?? NSColor.systemBlue.usingColorSpace(.sRGB) ?? NSColor.blue
        let red = Int((converted.redComponent * 255).rounded())
        let green = Int((converted.greenComponent * 255).rounded())
        let blue = Int((converted.blueComponent * 255).rounded())
        return String(format: "#%02X%02X%02X", red, green, blue)
    }
}

/// What the settings add to an HTML message's page: the default fonts, fixed-width text and quote colours.
enum WebFonts {
    private static func string(_ key: String) -> String { UserDefaults.standard.string(forKey: key) ?? "" }
    private static func number(_ key: String) -> Double { UserDefaults.standard.object(forKey: key) as? Double ?? 0 }

    /// Everything the page's look depends on, to tell when it must be built again.
    static var signature: String {
        [css(), quoteCSS].joined(separator: "|")
    }

    private static func cssName(_ family: String) -> String {
        let clean = family.replacingOccurrences(of: "\\", with: "").replacingOccurrences(of: "\"", with: "")
        return "\"\(clean)\""
    }

    /// The default font of the page (designed mail sets its own and keeps it) and of `pre` and `code`.
    static func css() -> String {
        var rules: [String] = []
        let family = string("messageFontName")
        let size = number("messageFontSize")
        if !family.isEmpty { rules.append("body { font-family: \(cssName(family)), -apple-system, BlinkMacSystemFont, sans-serif; }") }
        if size > 0 { rules.append("body { font-size: \(Int(size))px; }") }
        let fixed = string("fixedFontName")
        let fixedSize = number("fixedFontSize")
        if !fixed.isEmpty || fixedSize > 0 {
            var declarations = "font-family: \(fixed.isEmpty ? "" : cssName(fixed) + ", ")ui-monospace, Menlo, monospace;"
            if fixedSize > 0 { declarations += " font-size: \(Int(fixedSize))px;" }
            rules.append("pre, code, tt, kbd, samp { \(declarations) }")
        }
        return rules.joined(separator: "\n")
    }

    /// The quote colours, to come after the look's own colours; empty when quotes aren't coloured.
    static var quoteCSS: String { quoteCSS(dark: false) }

    /// On a dark page the colours are lightened, so they read there and the page's dark-mode script, which turns
    /// dark text light, leaves them as they are.
    static func quoteCSS(dark: Bool) -> String {
        guard QuoteColors.enabled else { return "" }
        let colours = (1...3).map { level -> String in
            let hex = QuoteColors.hex(level: level)
            return dark ? lightened(hex) : hex
        }
        return """
        blockquote { border-left-color: \(colours[0]); color: \(colours[0]); }
        blockquote blockquote { border-left-color: \(colours[1]); color: \(colours[1]); }
        blockquote blockquote blockquote { border-left-color: \(colours[2]); color: \(colours[2]); }
        """
    }

    /// "#RRGGBB" taken 45% of the way to white.
    private static func lightened(_ hex: String) -> String {
        guard QuoteColors.isHex(hex), let value = UInt32(hex.dropFirst(), radix: 16) else { return hex }
        let channels = [(value >> 16) & 0xFF, (value >> 8) & 0xFF, value & 0xFF].map { channel -> Int in
            let c = Double(channel)
            return Int((c + (255 - c) * 0.45).rounded())
        }
        return String(format: "#%02X%02X%02X", channels[0], channels[1], channels[2])
    }
}
