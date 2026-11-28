import Foundation

/// Quoted history (what a reply answers), folded behind "•••" as on the web (MessageBody.tsx). In HTML: the outermost
/// of the containers mail apps put quotes in, the "On … wrote:" line just before one, and the rest of Outlook's quote
/// after its header. In plain text: "> " lines with their "On … wrote:" line, and Outlook's "Original Message" to
/// the end. Nothing folds when nothing would be left to read. Forwarded messages (`.wren-forward`) don't fold.
public enum Quotes {
    /// The attribute on what folds; the reader's style sheet hides it until "•••" is clicked. Wren adds it to start
    /// tags only, and takes it off any tag that already has it, so a message can't hide its own text this way.
    public static let marker = "data-wren-quote"

    /// The HTML with its quoted history marked, and whether anything that shows was. Tags are read as a browser
    /// reads them: `>` inside quoted attribute values, comments, and the text of style, script and title.
    public static func mark(_ html: String) -> (html: String, folds: Bool) {
        let tree = QuoteTree(html)
        let folds = tree.fold() && tree.shows(tree.root, hiding: true)
        return (tree.output(folding: folds), folds)
    }

    /// Plain text without its quoted history, or nil when nothing folds (or nothing else would be left).
    public static func trimmed(_ text: String) -> String? {
        // Any line break, "\r\n" (one Character in Swift) included.
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        func blank(_ i: Int) -> Bool { lines[i].allSatisfy(\.isWhitespace) }
        var fold = [Bool](repeating: false, count: lines.count)
        // Outlook: from its "-----Original Message-----" (or its line of underscores before "From:") to the end.
        for i in lines.indices {
            let line = lines[i].trimmingCharacters(in: .whitespaces)
            let original = line.range(of: #"(?i)^-{3,}\s*original message\s*-{3,}$"#, options: .regularExpression) != nil
            let rule = line.count >= 10 && line.allSatisfy { $0 == "_" }
                && lines[(i + 1)...].first(where: { !$0.allSatisfy(\.isWhitespace) })?.hasPrefix("From:") == true
            if original || rule {
                for j in i..<lines.count { fold[j] = true }
                break
            }
        }
        // Runs of "> " lines, with the "On … wrote:" above them (up to three lines; blank lines may come between).
        var i = 0
        while i < lines.count {
            guard !fold[i], lines[i].hasPrefix(">") else {
                i += 1
                continue
            }
            var end = i
            while end < lines.count, lines[end].hasPrefix(">") { end += 1 }
            var first = i
            var above = i - 1
            while above >= 0, !fold[above], blank(above) { above -= 1 }
            if above >= 0, !fold[above], lines[above].trimmingCharacters(in: .whitespaces).hasSuffix("wrote:") {
                for top in stride(from: above, through: max(0, above - 2), by: -1) {
                    if fold[top] || blank(top) { break }
                    if isAttribution(lines[top...above].joined(separator: "\n")) {
                        first = top
                        break
                    }
                }
            }
            for j in first..<end { fold[j] = true }
            i = end
        }
        guard fold.contains(true) else { return nil }
        // What's left, without the blank lines a fold would leave doubled up.
        var kept: [Substring] = []
        var seam = false
        for j in lines.indices {
            if fold[j] {
                seam = true
                continue
            }
            if seam, blank(j), kept.last?.allSatisfy(\.isWhitespace) ?? true { continue }
            seam = false
            kept.append(lines[j])
        }
        var result = kept.joined(separator: "\n")
        while let last = result.last, last.isWhitespace { result.removeLast() }
        return result.isEmpty ? nil : result
    }

    /// An "On Mon, 1 Jan 2024, Ada <ada@example.com> wrote:" line: one to three lines, starting "On " and ending "wrote:".
    static func isAttribution(_ text: String) -> Bool {
        let lines = text.split(separator: "\n").map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }.filter { !$0.isEmpty }
        guard (1...3).contains(lines.count) else { return false }
        let line = lines.joined(separator: " ")
        return line.count <= 400 && line.hasPrefix("On ") && line.hasSuffix("wrote:")
    }
}

/// An element, text or comment of the message, as far as finding its quotes needs.
private final class QuoteNode {
    enum Kind { case element, text, other }
    let kind: Kind
    /// The element's name in lower case ("" for text).
    let name: String
    /// The attributes quotes are found by (class, id, type, style, hidden), entities decoded; the first of a name wins.
    let attributes: [String: String]
    /// Where it starts in the source, and just after its tag name (where a marker goes).
    let start: Int, afterName: Int
    /// Just after its end tag, or where something else closed it.
    var end: Int
    /// Closed by its own end tag, or empty by nature (<br>), so a <span> can go around it.
    var ended = false
    /// In SVG or MathML.
    var foreign = false
    var children: [QuoteNode] = []
    var folded = false

    init(_ kind: Kind, _ name: String, _ attributes: [String: String], start: Int, afterName: Int, end: Int) {
        self.kind = kind
        self.name = name
        self.attributes = attributes
        self.start = start
        self.afterName = afterName
        self.end = end
    }
}

/// Element names, as the HTML parser groups them.
private enum Names {
    static let void: Set<String> = ["area", "base", "basefont", "bgsound", "br", "col", "embed", "frame", "hr", "img", "input", "keygen", "link", "meta", "param", "source", "track", "wbr"]
    /// Whose content is text up to their end tag, not tags.
    static let rawText: Set<String> = ["script", "style", "xmp", "iframe", "noembed", "noframes", "title", "textarea"]
    static let closesP: Set<String> = ["address", "article", "aside", "blockquote", "center", "details", "dialog", "dir", "div", "dl", "fieldset", "figcaption", "figure", "footer", "header", "hgroup", "main", "menu", "nav", "ol", "p", "search", "section", "summary", "ul", "h1", "h2", "h3", "h4", "h5", "h6", "pre", "listing", "form", "plaintext", "xmp", "table", "hr", "li", "dd", "dt"]
    static let headings: Set<String> = ["h1", "h2", "h3", "h4", "h5", "h6"]
    /// Where looking for an open element to close stops.
    static let scope: Set<String> = ["applet", "caption", "table", "td", "th", "marquee", "object", "template"]
    static let special: Set<String> = ["address", "applet", "area", "article", "aside", "base", "basefont", "bgsound", "blockquote", "body", "br", "button", "caption", "center", "col", "colgroup", "dd", "details", "dir", "div", "dl", "dt", "embed", "fieldset", "figcaption", "figure", "footer", "form", "frame", "frameset", "h1", "h2", "h3", "h4", "h5", "h6", "head", "header", "hgroup", "hr", "html", "iframe", "img", "input", "keygen", "li", "link", "listing", "main", "marquee", "menu", "meta", "nav", "noembed", "noframes", "noscript", "object", "ol", "p", "param", "plaintext", "pre", "script", "search", "section", "select", "source", "style", "summary", "table", "tbody", "td", "template", "textarea", "tfoot", "th", "thead", "title", "tr", "track", "ul", "wbr", "xmp"]
    /// End tags that close the nearest open element of their name in scope, and are ignored otherwise.
    static let scoped: Set<String> = ["address", "article", "aside", "blockquote", "button", "center", "details", "dialog", "dir", "div", "dl", "fieldset", "figcaption", "figure", "footer", "header", "hgroup", "listing", "main", "menu", "nav", "ol", "pre", "search", "section", "summary", "ul", "form", "p", "li", "dd", "dt", "h1", "h2", "h3", "h4", "h5", "h6", "applet", "marquee", "object", "table", "caption", "colgroup", "tbody", "thead", "tfoot", "tr", "td", "th"]
    static let tableParts: Set<String> = ["table", "caption", "colgroup", "tbody", "thead", "tfoot", "tr", "td", "th"]
    /// Start tags that end SVG or MathML.
    static let breakOut: Set<String> = ["b", "big", "blockquote", "body", "br", "center", "code", "dd", "div", "dl", "dt", "em", "embed", "h1", "h2", "h3", "h4", "h5", "h6", "head", "hr", "i", "img", "li", "listing", "menu", "meta", "nobr", "ol", "p", "pre", "ruby", "s", "small", "span", "strong", "strike", "sub", "sup", "table", "tt", "u", "ul", "var"]
    static let inline: Set<String> = ["a", "abbr", "b", "bdi", "bdo", "big", "br", "cite", "code", "data", "dfn", "em", "font", "i", "kbd", "mark", "nobr", "q", "s", "samp", "small", "span", "strike", "strong", "sub", "sup", "time", "tt", "u", "var", "wbr"]
    /// Never shown.
    static let hidden: Set<String> = ["head", "style", "script", "title", "template", "noembed", "noframes", "iframe", "meta", "link", "base"]
    /// Show something of their own, text or not.
    static let replaced: Set<String> = ["img", "svg", "math", "video", "audio", "picture", "canvas", "object", "embed", "input", "textarea", "select", "button", "hr"]
    static let quoteClasses: Set<String> = ["gmail_quote", "wren-quote", "yahoo_quoted", "moz-cite-prefix"]
    /// Attributes worth keeping on a node.
    static let kept: Set<String> = ["class", "id", "type", "style", "hidden"]
}

private let lt = UInt8(ascii: "<"), gt = UInt8(ascii: ">"), slash = UInt8(ascii: "/"), equals = UInt8(ascii: "=")
private let bang = UInt8(ascii: "!"), dash = UInt8(ascii: "-"), question = UInt8(ascii: "?"), amp = UInt8(ascii: "&")
private func isSpace(_ c: UInt8) -> Bool { c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0C || c == 0x0D }
private func isLetter(_ c: UInt8) -> Bool { (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) }
private func lower(_ c: UInt8) -> UInt8 { c >= 0x41 && c <= 0x5A ? c | 0x20 : c }

/// Just enough of the HTML parser (its tokenizer, and the tree builder's common cases) to find quotes as a browser
/// sees them, and the changes that mark them.
private final class QuoteTree {
    struct Tag {
        var name = "", isEnd = false, selfClosing = false
        var attributes: [(name: String, value: String, range: Range<Int>)] = []
        var start = 0, afterName = 0, end = 0
    }

    struct Edit {
        let at: Int, remove: Int, insert: String
    }

    let source: String
    let b: [UInt8]
    let root: QuoteNode
    private var stack: [QuoteNode]
    /// Where the text not yet in the tree starts.
    private var text = 0
    /// Nesting too deep to walk safely: nothing folds.
    private var tooDeep = false
    /// Always made: the mail's own markers off, and any stray </div> that would close Wren's own <div> out.
    private var cleaning: [Edit] = []
    /// Made when the quotes fold.
    private var folding: [Edit] = []
    private var folded: [QuoteNode] = []

    init(_ html: String) {
        let bytes = Array(html.utf8)
        let top = QuoteNode(.element, "#root", [:], start: 0, afterName: 0, end: bytes.count)
        source = html
        b = bytes
        root = top
        stack = [top]
        build()
    }

    // MARK: Reading

    private func build() {
        let n = b.count
        var i = 0
        while i < n {
            guard b[i] == lt, i + 1 < n else {
                i += 1
                continue
            }
            let c = b[i + 1]
            if isLetter(c) || (c == slash && i + 2 < n && isLetter(b[i + 2])) {
                addText(upTo: i)
                // Cut off inside a tag: the browser drops the rest.
                guard let tag = readTag(at: i) else {
                    text = n
                    break
                }
                i = tag.isEnd ? tag.end : startTag(tag)
                if tag.isEnd { endTag(tag) }
            } else if c == slash {
                guard i + 2 < n else { break }
                addText(upTo: i)
                i = b[i + 2] == gt ? i + 3 : after(gt, from: i + 2) // "</>" is nothing; "</3" a comment
            } else if c == bang {
                addText(upTo: i)
                i = i + 3 < n && b[i + 2] == dash && b[i + 3] == dash ? commentEnd(i) : after(gt, from: i + 2)
            } else if c == question {
                addText(upTo: i)
                i = after(gt, from: i + 2)
            } else {
                i += 1
                continue
            }
            text = i
        }
        addText(upTo: n)
        while stack.count > 1 { stack.removeLast().end = n }
    }

    /// A tag at `start` as the tokenizer reads it, or nil when the source ends inside it.
    private func readTag(at start: Int) -> Tag? {
        let n = b.count
        var tag = Tag()
        tag.start = start
        var i = start + 1
        if b[i] == slash {
            tag.isEnd = true
            i += 1
        }
        let nameStart = i
        while i < n, !isSpace(b[i]), b[i] != slash, b[i] != gt { i += 1 }
        tag.name = lowered(nameStart..<i)
        tag.afterName = i
        while true {
            while i < n, isSpace(b[i]) { i += 1 }
            guard i < n else { return nil }
            if b[i] == gt {
                tag.end = i + 1
                return tag
            }
            if b[i] == slash {
                i += 1
                guard i < n else { return nil }
                if b[i] == gt {
                    tag.selfClosing = true
                    tag.end = i + 1
                    return tag
                }
                continue
            }
            let attributeStart = i
            i += 1 // the first character may be "="
            while i < n, !isSpace(b[i]), b[i] != slash, b[i] != gt, b[i] != equals { i += 1 }
            let name = lowered(attributeStart..<i)
            var value: Range<Int> = i..<i
            var j = i
            while j < n, isSpace(b[j]) { j += 1 }
            if j < n, b[j] == equals {
                j += 1
                while j < n, isSpace(b[j]) { j += 1 }
                guard j < n else { return nil }
                if b[j] == UInt8(ascii: "\"") || b[j] == UInt8(ascii: "'") {
                    let quote = b[j]
                    var k = j + 1
                    while k < n, b[k] != quote { k += 1 }
                    guard k < n else { return nil }
                    value = (j + 1)..<k
                    i = k + 1
                } else {
                    var k = j
                    while k < n, !isSpace(b[k]), b[k] != gt { k += 1 }
                    value = j..<k
                    i = k
                }
            }
            let kept = Names.kept.contains(name) ? decodeEntities(String(decoding: b[value], as: UTF8.self)) : ""
            tag.attributes.append((name, kept, attributeStart..<i))
        }
    }

    /// Puts a start tag's element in the tree, closing what it implies; returns where reading goes on (after
    /// the text of a <style> or <script>, say).
    private func startTag(_ tag: Tag) -> Int {
        for a in tag.attributes where a.name == Quotes.marker {
            cleaning.append(Edit(at: a.range.lowerBound, remove: a.range.count, insert: ""))
        }
        let name = tag.name == "image" ? "img" : tag.name
        // <html> and <body> only add attributes to Wren's own; <head> and frames do nothing in a body.
        if ["html", "head", "body", "frameset", "frame"].contains(name) { return tag.end }
        // Nested too deep (nothing folds then): only skip the text of a <style> or <script>, so time stays linear.
        if tooDeep {
            guard Names.rawText.contains(name) || name == "plaintext", stack.last?.foreign != true else { return tag.end }
            return name == "plaintext" ? b.count : rawTextEnd(name, from: tag.end)
        }
        if stack.last?.foreign == true {
            if Names.breakOut.contains(name) {
                while stack.count > 1, stack.last?.foreign == true { stack.removeLast().end = tag.start }
            } else {
                let node = element(tag, name)
                node.foreign = true
                add(node, selfClosing: tag.selfClosing, end: tag.end)
                return tag.end
            }
        }
        impliedEnds(before: name, at: tag.start)
        let node = element(tag, name)
        node.foreign = name == "svg" || name == "math"
        add(node, selfClosing: Names.void.contains(name) || (node.foreign && tag.selfClosing), end: tag.end)
        if node.foreign || stack.last !== node { return tag.end }
        if name == "plaintext" {
            addText(from: tag.end, to: b.count)
            return b.count
        }
        if Names.rawText.contains(name) {
            let close = rawTextEnd(name, from: tag.end)
            addText(from: tag.end, to: close)
            return close
        }
        return tag.end
    }

    private func endTag(_ tag: Tag) {
        guard !tooDeep else { return }
        let name = tag.name
        if ["html", "head", "body", "br", "frameset", "frame"].contains(name) { return }
        if Names.scoped.contains(name) {
            let limit = name == "li" ? Names.scope.union(["ol", "ul"]) : name == "p" ? Names.scope.union(["button"]) : Names.tableParts.contains(name) ? ["table", "template"] : Names.scope
            var k = stack.count - 1
            while k >= 1 {
                let node = stack[k]
                if node.name == name || (Names.headings.contains(name) && Names.headings.contains(node.name)) {
                    popThrough(k, at: tag.start, by: tag)
                    return
                }
                if limit.contains(node.name) || node.foreign { return }
                k -= 1
            }
            // Past the mail's own elements is Wren's <div> around it: a stray </div> would close that, so it goes.
            if name == "div" { cleaning.append(Edit(at: tag.start, remove: tag.end - tag.start, insert: "")) }
            return
        }
        // Any other end tag: the nearest open element of its name, unless something special is in the way.
        var k = stack.count - 1
        while k >= 1 {
            let node = stack[k]
            if node.name == name {
                popThrough(k, at: tag.start, by: tag)
                return
            }
            if Names.special.contains(node.name), !node.foreign { return }
            k -= 1
        }
    }

    /// The ends a start tag implies: a <p> before a block, a <li> before the next, a cell before the next.
    private func impliedEnds(before name: String, at offset: Int) {
        switch name {
        case "li": closeItem(["li"], at: offset)
        case "dd", "dt": closeItem(["dd", "dt"], at: offset)
        case "a":
            // A link in a link: the first one ends.
            if let k = stack.lastIndex(where: { $0.name == "a" }), !stack[(k + 1)...].contains(where: { Names.special.contains($0.name) }) {
                popThrough(k, at: offset)
            }
        case "tr": closeInTable(["tr"], within: ["table", "tbody", "thead", "tfoot"], at: offset)
        case "td", "th": closeInTable(["td", "th"], within: ["tr", "table"], at: offset)
        case "tbody", "thead", "tfoot": closeInTable(["tbody", "thead", "tfoot"], within: ["table"], at: offset)
        default: break
        }
        if Names.closesP.contains(name) {
            var k = stack.count - 1
            while k >= 1, stack[k].name != "p", !Names.scope.contains(stack[k].name), stack[k].name != "button", !stack[k].foreign { k -= 1 }
            if k >= 1, stack[k].name == "p" { popThrough(k, at: offset) }
        }
        if Names.headings.contains(name), let top = stack.last, Names.headings.contains(top.name) { popThrough(stack.count - 1, at: offset) }
    }

    private func closeItem(_ names: Set<String>, at offset: Int) {
        var k = stack.count - 1
        while k >= 1 {
            let name = stack[k].name
            if names.contains(name) { return popThrough(k, at: offset) }
            if Names.special.contains(name), !["address", "div", "p"].contains(name) { return }
            k -= 1
        }
    }

    private func closeInTable(_ names: Set<String>, within: Set<String>, at offset: Int) {
        var k = stack.count - 1
        while k >= 1 {
            if names.contains(stack[k].name) { return popThrough(k, at: offset) }
            if within.contains(stack[k].name) { return }
            k -= 1
        }
    }

    /// Closes the open element at `k` and everything inside it: by its end tag, or where something else began.
    private func popThrough(_ k: Int, at offset: Int, by tag: Tag? = nil) {
        while stack.count > k {
            let node = stack.removeLast()
            if stack.count == k, let tag {
                node.end = tag.end
                node.ended = true
            } else {
                node.end = offset
            }
        }
    }

    private func element(_ tag: Tag, _ name: String) -> QuoteNode {
        var attributes: [String: String] = [:]
        for a in tag.attributes where Names.kept.contains(a.name) && attributes[a.name] == nil { attributes[a.name] = a.value }
        return QuoteNode(.element, name, attributes, start: tag.start, afterName: tag.afterName, end: tag.end)
    }

    private func add(_ node: QuoteNode, selfClosing: Bool, end: Int) {
        stack[stack.count - 1].children.append(node)
        if selfClosing {
            node.ended = true
            node.end = end
        } else {
            stack.append(node)
            if stack.count > 500 { tooDeep = true }
        }
    }

    private func addText(upTo end: Int) {
        addText(from: text, to: end)
        text = end
    }

    private func addText(from start: Int, to end: Int) {
        guard end > start else { return }
        stack[stack.count - 1].children.append(QuoteNode(.text, "", [:], start: start, afterName: start, end: end))
    }

    private func lowered(_ range: Range<Int>) -> String {
        String(decoding: b[range].map(lower), as: UTF8.self)
    }

    /// Just after the next `c` from `start`, or the end.
    private func after(_ c: UInt8, from start: Int) -> Int {
        var i = start
        while i < b.count, b[i] != c { i += 1 }
        return min(i + 1, b.count)
    }

    /// Just after the comment starting at `start` ("<!--"): "<!-->" and "<!--->" end at once, others at "-->" or "--!>".
    private func commentEnd(_ start: Int) -> Int {
        var k = start + 2
        while k + 2 < b.count {
            if b[k] == dash, b[k + 1] == dash {
                if b[k + 2] == gt { return k + 3 }
                if k >= start + 4, k + 3 < b.count, b[k + 2] == bang, b[k + 3] == gt { return k + 4 }
            }
            k += 1
        }
        return b.count
    }

    /// Where the end tag of a <style>, <script> or the like begins (any case), or the end.
    private func rawTextEnd(_ name: String, from start: Int) -> Int {
        let close = Array(("</" + name).utf8)
        var i = start
        while i + close.count <= b.count {
            if b[i] == lt, (1..<close.count).allSatisfy({ lower(b[i + $0]) == close[$0] }) {
                let next = i + close.count
                if next == b.count || isSpace(b[next]) || b[next] == slash || b[next] == gt { return i }
            }
            i += 1
        }
        return b.count
    }

    // MARK: Folding

    /// Marks the quotes; true when what they hide shows anything.
    func fold() -> Bool {
        guard !tooDeep else { return false }
        visit(root)
        return folded.contains { shows($0, hiding: false) }
    }

    private func visit(_ parent: QuoteNode) {
        for (k, node) in parent.children.enumerated() where node.kind == .element && !node.folded {
            guard isQuote(node) else {
                visit(node)
                continue
            }
            hide(node)
            if node.attributes["id"] == "divRplyFwdMsg" || node.attributes["id"] == "appendonsend" {
                foldOutlook(after: k, in: parent)
            } else {
                foldAttribution(before: k, in: parent)
            }
        }
    }

    /// The web's quote containers: .gmail_quote, blockquote[type=cite], .wren-quote, #divRplyFwdMsg, .yahoo_quoted,
    /// #appendonsend and .moz-cite-prefix.
    private func isQuote(_ node: QuoteNode) -> Bool {
        let classes = node.attributes["class"]?.split(whereSeparator: { [" ", "\t", "\n", "\r", "\u{0C}"].contains($0) }) ?? []
        if classes.contains(where: { Names.quoteClasses.contains(String($0)) }) { return true }
        if let id = node.attributes["id"], id == "divRplyFwdMsg" || id == "appendonsend" { return true }
        return node.name == "blockquote" && node.attributes["type"]?.lowercased() == "cite"
    }

    /// Outlook's container holds only its From/Sent header: the quoted message follows it, to the end of the parent.
    private func foldOutlook(after k: Int, in parent: QuoteNode) {
        let kids = parent.children
        // The line Outlook draws above its header goes too.
        if let j = kids[..<k].lastIndex(where: { !isBlankText($0) }), kids[j].name == "hr", !kids[j].folded { hide(kids[j]) }
        var run: [QuoteNode] = []
        for node in kids[(k + 1)...] {
            if node.kind == .element {
                if !run.isEmpty { wrap(run, in: parent) }
                run = []
                if !node.folded { hide(node) }
            } else if node.kind == .text, !isBlankText(node) {
                run.append(node)
            }
        }
        if !run.isEmpty { wrap(run, in: parent) }
    }

    /// The "On … wrote:" line some apps (Fastmail, Proton) put just before the quote rather than in it: an element of
    /// its own, or a line of text (with its links) in the quote's parent. The empty lines and breaks after it go too.
    private func foldAttribution(before k: Int, in parent: QuoteNode) {
        let kids = parent.children
        var j = k - 1
        while j >= 0, !kids[j].folded, isBlank(kids[j]) { j -= 1 }
        guard j >= 0, !kids[j].folded, kids[j].kind != .other else { return }
        if kids[j].kind == .element, !Names.inline.contains(kids[j].name) {
            guard kids[j].end - kids[j].start < 4000, Quotes.isAttribution(lines(kids[j...j])) else { return }
            for node in kids[j..<k] where node.kind == .element { hide(node) }
            return
        }
        // A line of text: from where the text starts or just after a <br>, up to three lines back.
        var starts: [Int] = []
        var m = j
        var breaks = 0
        while m >= 0 {
            let node = kids[m]
            if node.folded || node.kind == .other { break }
            if node.name == "br" {
                starts.append(m + 1)
                breaks += 1
                if breaks == 3 { break }
            } else if node.kind == .element, !Names.inline.contains(node.name) {
                break
            }
            m -= 1
        }
        if breaks < 3 { starts.append(m + 1) }
        for s in starts where s <= j && kids[j].end - kids[s].start < 4000 {
            guard Quotes.isAttribution(lines(kids[s...j])) else { continue }
            // A <span> goes around it, so everything in it must be closed by its own end tag.
            if kids[s..<k].allSatisfy({ $0.kind != .element || $0.ended }) { wrap(Array(kids[s..<k]), in: parent) }
            return
        }
    }

    private func hide(_ node: QuoteNode) {
        node.folded = true
        folded.append(node)
        folding.append(Edit(at: node.afterName, remove: 0, insert: " " + Quotes.marker))
    }

    /// Folds a run of neighbouring nodes with a <span> around them (not where a <span> can't go, in a table's rows).
    private func wrap(_ nodes: [QuoteNode], in parent: QuoteNode) {
        guard let first = nodes.first, let last = nodes.last, !Names.tableParts.contains(parent.name), parent.name != "select", !parent.foreign else { return }
        for node in nodes {
            node.folded = true
            folded.append(node)
        }
        folding.append(Edit(at: first.start, remove: 0, insert: "<span \(Quotes.marker)>"))
        folding.append(Edit(at: last.end, remove: 0, insert: "</span>"))
    }

    /// The text of some nodes, a line for each <br> and block.
    private func lines(_ nodes: ArraySlice<QuoteNode>) -> String {
        var out = ""
        func add(_ node: QuoteNode) {
            switch node.kind {
            case .text: out += String(decodeEntities(String(decoding: b[node.start..<node.end], as: UTF8.self)).map { $0.isNewline || $0 == "\t" ? " " : $0 })
            case .other: break
            case .element:
                if node.name == "br" { return out += "\n" }
                if Names.hidden.contains(node.name) { return }
                let block = !Names.inline.contains(node.name)
                if block { out += "\n" }
                node.children.forEach(add)
                if block { out += "\n" }
            }
        }
        nodes.forEach(add)
        return out
    }

    private func isBlankText(_ node: QuoteNode) -> Bool {
        node.kind == .other || (node.kind == .text && !hasVisibleText(node.start..<node.end))
    }

    /// Nothing to read: spaces, a <br>, an empty paragraph.
    private func isBlank(_ node: QuoteNode) -> Bool {
        node.kind == .other || !shows(node, hiding: false)
    }

    /// Whether a node shows anything: visible text, a picture, a line; with `hiding`, not counting what folds.
    func shows(_ node: QuoteNode, hiding: Bool) -> Bool {
        if hiding, node.folded { return false }
        switch node.kind {
        case .text: return hasVisibleText(node.start..<node.end)
        case .other: return false
        case .element:
            if Names.hidden.contains(node.name) || node.attributes["hidden"] != nil { return false }
            if node.name == "input", node.attributes["type"]?.lowercased() == "hidden" { return false }
            if let style = node.attributes["style"], style.range(of: #"(?i)(^|;)\s*display\s*:\s*none"#, options: .regularExpression) != nil { return false }
            if Names.replaced.contains(node.name) { return true }
            return node.children.contains { shows($0, hiding: hiding) }
        }
    }

    private static let invisible: Set<Unicode.Scalar> = ["\u{00AD}", "\u{034F}", "\u{180E}", "\u{200B}", "\u{200C}", "\u{200D}", "\u{200E}", "\u{200F}", "\u{2060}", "\u{FEFF}"]

    /// Whether text has anything to see: characters other than spaces and invisible ones, references decoded.
    private func hasVisibleText(_ range: Range<Int>) -> Bool {
        let bytes = b[range]
        guard bytes.contains(where: { $0 == amp || $0 >= 0x80 }) else { return bytes.contains { !isSpace($0) } }
        return decodeEntities(String(decoding: bytes, as: UTF8.self)).unicodeScalars.contains {
            !Self.invisible.contains($0) && !CharacterSet.whitespacesAndNewlines.contains($0)
        }
    }

    // MARK: Writing

    /// The source with the cleaning changes, and with `folding`, the markers.
    func output(folding withFolds: Bool) -> String {
        let edits = (cleaning + (withFolds ? folding : [])).enumerated()
            .sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }.map(\.element)
        guard !edits.isEmpty else { return source }
        var out: [UInt8] = []
        out.reserveCapacity(b.count + edits.count * 24)
        var i = 0
        for edit in edits {
            if edit.at > i {
                out.append(contentsOf: b[i..<edit.at])
                i = edit.at
            }
            out.append(contentsOf: edit.insert.utf8)
            i = max(i, edit.at + edit.remove)
        }
        if i < b.count { out.append(contentsOf: b[i...]) }
        return String(decoding: out, as: UTF8.self)
    }
}
