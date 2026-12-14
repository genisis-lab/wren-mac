import Foundation

extension Email {
    /// Old servers and offline lists can carry a guessed code. Only offer to copy a number
    /// that the subject or message identifies as a code. A list has just the preview.
    public var oneTimeCode: String? {
        guard let code, (4...8).contains(code.utf8.count), code.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        let title = subject ?? ""
        let expectsCode = CodeContext.label.matches(title)
        if CodeContext.confirms(code, in: title, expectsCode: expectsCode) { return code }
        // The reader prefers HTML over the plain-text alternative, which can differ.
        let shown = html.map(plainText(fromHTML:)) ?? text
        return CodeContext.confirms(code, in: String(shown.prefix(3000)), expectsCode: expectsCode) ? code : nil
    }
}

private enum CodeContext {
    // As in Wren's mail/otp.ts, require the number itself to belong to the label.
    static let label = expression(#"\b(?:(?:verification|security|confirmation|one[- ]time|sign[- ]?in|log[- ]?in|2fa|two[- ]factor|authentication|access|reset|your|this)[ -]code|pass[- ]?code|one[- ]time password|otp|pin|bestätigungscode|código(?: de verificación)?|code de vérification)\b"#)
    static let before = expression(#"(?:\#(label.pattern)|(?:^|\n)\s*code\b)(?:\s+is)?[\s:–—-]*$"#)
    static let after = expression(#"^\s+is\s+(?:your\s+)?(?:[\w.-]+ ){0,2}\#(label.pattern)"#)
    static let instruction = expression(#"\b(?:enter|use|type)\s+$"#)
    static let purpose = expression(#"^\s+to\s+(?:verify|sign[- ]?in|log[- ]?in|authenticate|reset your password)\b"#)
    static let lineStart = expression(#"(?:^|\n)\s*$"#)
    static let lineEnd = expression(#"^\s*(?:$|\n)"#)
    static let number = expression(#"(?<![\w.,$£€+/#-])(?:[0-9]{3}[ -][0-9]{3}|[0-9]{4,8})(?![\w%/]|[.,:-][0-9]|\s*-\s*[0-9])"#)

    static func confirms(_ code: String, in source: String, expectsCode: Bool) -> Bool {
        let text = source.replacingOccurrences(of: #"(?im)^>.*$|(?<![\w:])(?:[a-f\d]{0,4}:){2,}[a-f\d:.]*(?:%[\w.-]+)?"#, with: "[omitted]", options: .regularExpression)
        for match in number.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text), text[range].filter(\.isNumber) == code else { continue }
            let left = String(text[..<range.lowerBound].suffix(100))
            let right = String(text[range.upperBound...].prefix(100))
            if before.matches(left) { return true }
            if code.count == 4 && (code.hasPrefix("19") || code.hasPrefix("20")) { continue }
            if after.matches(right) || (instruction.matches(left) && (expectsCode || purpose.matches(right))) { return true }
            if expectsCode && lineStart.matches(left) && lineEnd.matches(right) { return true }
        }
        return false
    }

    static func expression(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: .caseInsensitive)
    }
}

private extension NSRegularExpression {
    func matches(_ text: String) -> Bool {
        firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }
}
