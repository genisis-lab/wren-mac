import Foundation
import XCTest
@testable import WrenKit

/// Reading mail as on the web: quoted history folded behind "•••", dark mode for ordinary mail, and links whose
/// text names another site.
final class ReadingTests: XCTestCase {
    private let m = Quotes.marker

    // MARK: Quotes in HTML

    func testGmailFoldsOnlyTheOutermostQuote() {
        let html = #"<div dir="ltr">Thanks!</div><div class="gmail_quote gmail_quote_container"><div class="gmail_attr">On Mon, Jan 1, 2024 at 10:00 AM Ada &lt;ada@x.test&gt; wrote:<br></div><blockquote class="gmail_quote" type="cite">Old</blockquote></div>"#
        let r = Quotes.mark(html)
        XCTAssertTrue(r.folds)
        XCTAssertEqual(r.html, html.replacingOccurrences(of: #"<div class="gmail_quote "#, with: #"<div \#(m) class="gmail_quote "#))
    }

    func testAppleMailAndThunderbirdQuotesFold() {
        let apple = Quotes.mark(#"<div>Sure.</div><div><br><blockquote type="CITE"><div>On 1 Jan 2024, at 10:00, Ada wrote:</div><div>Old</div></blockquote></div>"#)
        XCTAssertTrue(apple.html.contains("<blockquote \(m) type=\"CITE\">"))
        let thunderbird = Quotes.mark(#"<p>Sure.</p><div class="moz-cite-prefix">On 1/1/24 10:00, Ada wrote:<br></div><blockquote type="cite" cite="mid:1@x">Old</blockquote>"#)
        XCTAssertTrue(thunderbird.folds)
        XCTAssertTrue(thunderbird.html.contains("<div \(m) class=\"moz-cite-prefix\">"))
        XCTAssertTrue(thunderbird.html.contains("<blockquote \(m) type=\"cite\""))
    }

    func testTheWroteLineJustBeforeAQuoteFoldsWithIt() {
        // Fastmail: the line is an element of its own.
        let fastmail = Quotes.mark(#"<div>Sure.</div><div><br></div><div>On Mon, 1 Jan 2024, at 10:00, Ada wrote:</div><blockquote type="cite" id="qt">Old</blockquote>"#)
        XCTAssertTrue(fastmail.html.contains("<div \(m)>On Mon"))
        XCTAssertTrue(fastmail.html.hasPrefix("<div>Sure.</div><div><br></div>"))
        // Proton: a line of text, with a link, in the quote's parent.
        let proton = Quotes.mark(#"<div>Sure.</div><div class="protonmail_quote">On Monday, January 1st, 2024 at 10:00, Ada <a href="mailto:ada@x.test">ada@x.test</a> wrote:<br><blockquote class="protonmail_quote" type="cite">Old</blockquote></div>"#)
        XCTAssertTrue(proton.folds)
        XCTAssertTrue(proton.html.contains(#"<div class="protonmail_quote"><span \#(m)>On Monday"#))
        XCTAssertTrue(proton.html.contains("wrote:<br></span><blockquote \(m) class="))
        // Only the line just before: the reply above it stays.
        let lines = Quotes.mark("<div>Thanks!<br>On Mon, Jan 1, 2024 at 10:00 AM<br>Ada wrote:<br><blockquote type=cite>Old</blockquote></div>")
        XCTAssertTrue(lines.html.hasPrefix("<div>Thanks!<br><span \(m)>On Mon"), lines.html)
        // A <blockquote> closes an open <p>, so there the whole paragraph is the line before it, and it isn't one.
        XCTAssertFalse(Quotes.mark("<p>Thanks!<br>On Mon, Ada wrote:<blockquote type=cite>Old</blockquote>").html.contains("<span"))
        // A sentence that merely mentions writing isn't it.
        XCTAssertFalse(Quotes.mark("<p>Hi</p><div>Here is what Ada wrote:</div><blockquote type=cite>Old</blockquote>").html.contains("<div \(m)>"))
    }

    func testOutlookFoldsItsHeaderAndEverythingAfterIt() {
        let html = #"<div>Sure.</div><div id="appendonsend"></div><hr style="display:inline-block;width:98%"><div id="divRplyFwdMsg" dir="ltr"><b>From:</b> Ada<br><b>Sent:</b> Monday</div><div>Old message</div>and some text"#
        let r = Quotes.mark(html)
        XCTAssertTrue(r.folds)
        XCTAssertEqual(r.html, #"<div>Sure.</div><div \#(m) id="appendonsend"></div><hr \#(m) style="display:inline-block;width:98%"><div \#(m) id="divRplyFwdMsg" dir="ltr"><b>From:</b> Ada<br><b>Sent:</b> Monday</div><div \#(m)>Old message</div><span \#(m)>and some text</span>"#)
    }

    func testForwardsDontFoldButWrenQuotesDo() {
        let forward = #"<p><br></p><div class="wren-forward">Begin forwarded message:<br>From: Ada<br><br>Body</div>"#
        XCTAssertEqual(Quotes.mark("<p>See below</p>" + forward).folds, false)
        XCTAssertEqual(Quotes.mark("<p>See below</p>" + forward).html, "<p>See below</p>" + forward)
        let reply = Quotes.mark(#"<div>Yes</div><br><br><div class="wren-quote"><div>On 1 Jan, Ada wrote:</div><blockquote type="cite">Old</blockquote></div>"#)
        XCTAssertTrue(reply.html.contains("<div \(m) class=\"wren-quote\">"))
        XCTAssertFalse(reply.html.contains("<blockquote \(m)"))
    }

    func testNothingFoldsWhenNothingElseWouldShow() {
        for html in [
            #"<blockquote type="cite">Only a quote</blockquote>"#,
            "<div>On Mon, Ada wrote:</div><blockquote type=cite>Old</blockquote>",
            "<p>&nbsp;</p>\n<div style=\"display:none\">Preview</div><div class=gmail_quote>Old</div>",
            "<div id=appendonsend></div><p>New message, with Outlook's empty marker</p>",
        ] {
            let r = Quotes.mark(html)
            XCTAssertFalse(r.folds, html)
            XCTAssertEqual(r.html, html)
        }
        // A picture is something to see.
        XCTAssertTrue(Quotes.mark(#"<img src="cid:a"><blockquote type="cite">Old</blockquote>"#).folds)
    }

    func testMarkersInTheMailItselfComeOff() {
        let r = Quotes.mark(#"<body DATA-Wren-Quote><p data-wren-quote>Hidden?</p><P title="x"DATA-WREN-QUOTE=yes>Also</P><div/data-wren-quote>Too</div></body>"#)
        XCTAssertFalse(r.folds)
        XCTAssertFalse(r.html.lowercased().contains("data-wren-quote"), r.html)
        XCTAssertTrue(r.html.contains("<p >Hidden?</p>"))
        // Theirs comes off, ours goes on.
        let both = Quotes.mark(#"<p>Hi</p><blockquote type="cite" data-wren-quote="no">Old</blockquote>"#)
        XCTAssertEqual(both.html, #"<p>Hi</p><blockquote \#(m) type="cite" >Old</blockquote>"#)
    }

    func testTagsAreReadAsABrowserReadsThem() {
        // ">" inside a quoted attribute value doesn't end the tag.
        let attribute = Quotes.mark(#"<p>Hi</p><div title="a > b" class='x gmail_quote'>Old</div>"#)
        XCTAssertTrue(attribute.html.contains(#"<div \#(m) title="a > b" class='x gmail_quote'>"#))
        // A quote written inside an attribute, a comment, a style, a script or a title is only text.
        for html in [
            #"<p title='<div class="gmail_quote">'>Hi</p>"#,
            #"<p>Hi</p><!-- <div class="gmail_quote">Old</div> -->"#,
            #"<p>Hi</p><style>.x{content:"<div class=gmail_quote>"}</style><script><blockquote type="cite">x</blockquote></script><title><div class="gmail_quote"></title>"#,
            #"<p>Hi</p><textarea><blockquote type=cite>x</blockquote></textarea>"#,
        ] {
            XCTAssertFalse(Quotes.mark(html).folds, html)
        }
        // "<!-->" is a whole (empty) comment, so what follows it is real.
        XCTAssertTrue(Quotes.mark(#"<p>Hi</p><!--><div class="gmail_quote">Old</div>"#).folds)
        // "--!>" ends a comment too.
        XCTAssertTrue(Quotes.mark(#"<p>Hi</p><!-- x --!><div class="gmail_quote">Old</div>"#).folds)
        // A tag cut off at the end is dropped, not text.
        XCTAssertFalse(Quotes.mark(#"<blockquote type=cite>Old</blockquote><a href="x"#).folds)
    }

    func testHostileNestingStaysQuick() {
        let started = Date()
        let open = String(repeating: "<b>", count: 60_000) + String(repeating: "</i>", count: 60_000)
        XCTAssertFalse(Quotes.mark("<p>Hi</p>" + open + "<blockquote type=cite>Old</blockquote>").folds)
        let deep = String(repeating: "<blockquote type=cite>", count: 3_000) + "Old"
        XCTAssertFalse(Quotes.mark("<p>Hi</p><div data-wren-quote>x</div>" + deep).html.contains("<div data-wren-quote"))
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }

    func testAStrayEndTagCantCloseWrensOwnDiv() {
        XCTAssertEqual(Quotes.mark("<p>Hi</p></div></DIV ><p>After</p>").html, "<p>Hi</p><p>After</p>")
        // One that closes the mail's own <div> stays.
        XCTAssertEqual(Quotes.mark("<div><p>Hi</p></div>").html, "<div><p>Hi</p></div>")
        // In a table, the browser ignores it anyway.
        XCTAssertEqual(Quotes.mark("<table><tr><td></div>x</td></tr></table>").html, "<table><tr><td></div>x</td></tr></table>")
    }

    // MARK: Quotes in plain text

    func testPlainTextFoldsQuotedLinesAndTheirWroteLine() {
        XCTAssertEqual(Quotes.trimmed("Thanks!\n\nOn Mon, Jan 1, 2024 at 10:00 AM Ada <ada@x.test> wrote:\n\n> Old\n> text\n"), "Thanks!")
        XCTAssertEqual(Quotes.trimmed("Thanks!\r\n\r\nOn Mon, Jan 1, 2024 at 10:00 AM Ada Lovelace\r\n<ada@x.test> wrote:\r\n> Old"), "Thanks!")
        // Replies between the quoted lines stay.
        XCTAssertEqual(Quotes.trimmed("> Question one?\nAnswer one.\n> Question two?\nAnswer two."), "Answer one.\nAnswer two.")
        // A quote at the top (replies below it).
        XCTAssertEqual(Quotes.trimmed("On Mon, Ada wrote:\n> Old\n\nMy answer.\n\n-- \nBea"), "My answer.\n\n-- \nBea")
    }

    func testPlainTextFoldsOutlooksOriginalMessage() {
        XCTAssertEqual(Quotes.trimmed("Thanks!\n\n-----Original Message-----\nFrom: Ada\nSent: Monday\n\nOld"), "Thanks!")
        XCTAssertEqual(Quotes.trimmed("Thanks!\n\n________________________________\nFrom: Ada <ada@x.test>\nSent: Monday"), "Thanks!")
        // Underscores alone are just a line.
        XCTAssertNil(Quotes.trimmed("Thanks!\n________________________________\nBea"))
    }

    func testPlainTextDoesntFoldWhenNothingWouldBeLeft() {
        XCTAssertNil(Quotes.trimmed("> just a quote\n> and more"))
        XCTAssertNil(Quotes.trimmed("On Mon, Ada wrote:\n\n> Old"))
        XCTAssertNil(Quotes.trimmed("Hello\nthere"))
        XCTAssertNil(Quotes.trimmed("Ada wrote:\nnothing quoted here"))
    }

    // MARK: Dark mode

    func testDesignedMailKeepsItsPaper() {
        for html in [
            "<table bgcolor=\"#f4f4f4\"><tr><td>Sale</td></tr></table>",
            "<div style=\"background-color: #003366\">Hi</div>",
            "<div style=\"background:url(cid:hero)\">Hi</div>",
            "<div style=\"background-image: linear-gradient(red, blue)\">Hi</div>",
            "<table width=\"600\"><tr><td>News</td></tr></table>",
            "<div style=\"max-width:640px\">News</div>",
        ] {
            XCTAssertTrue(DarkMail.looksDesigned(html), html)
        }
        for html in [
            "<div style=\"color:#333\">Hi</div><blockquote style=\"border-left:1px solid #ccc\">Old</blockquote>",
            "<body style=\"background-color:#ffffff\"><p style=\"background: white !important\">Hi</p></body>",
            "<span style=\"background-color: rgba(255, 255, 255, 0.5)\">x</span><td bgcolor=\"#FFF\">y</td>",
            "<div style=\"width:100px\"><table width=\"80\"><tr><td>Hi</td></tr></table></div>",
        ] {
            XCTAssertFalse(DarkMail.looksDesigned(html), html)
        }
    }

    // MARK: Links

    func testALinkWhoseTextNamesAnotherSiteIsCaught() {
        XCTAssertEqual(LinkCheck.mismatch(text: "paypal.com", href: "https://evil.example/login"), "paypal.com")
        XCTAssertEqual(LinkCheck.mismatch(text: " https://www.PayPal.com/signin. ", href: "https://evil.example/"), "paypal.com")
        XCTAssertNil(LinkCheck.mismatch(text: "www.paypal.com", href: "https://paypal.com/x"))
        XCTAssertNil(LinkCheck.mismatch(text: "paypal.com", href: "https://www.paypal.com:443/"))
        // Subdomains either way are the same site.
        XCTAssertNil(LinkCheck.mismatch(text: "google.com", href: "https://accounts.google.com/"))
        XCTAssertNil(LinkCheck.mismatch(text: "mail.google.com/mail", href: "https://google.com"))
        // Not an address: words, or a link that isn't to the web.
        XCTAssertNil(LinkCheck.mismatch(text: "Click here", href: "https://evil.example"))
        XCTAssertNil(LinkCheck.mismatch(text: "paypal.com", href: "mailto:help@evil.example"))
    }

    func testFileNamesArentSites() {
        XCTAssertNil(LinkCheck.mismatch(text: "invoice.pdf", href: "https://files.example/x"))
        XCTAssertNil(LinkCheck.mismatch(text: "Node.js", href: "https://nodejs.org/"))
        XCTAssertNil(LinkCheck.mismatch(text: "README.md", href: "https://github.com/x"))
        // Written as a web address, it is one.
        XCTAssertEqual(LinkCheck.mismatch(text: "www.invoice.pdf", href: "https://files.example/x"), "invoice.pdf")
    }

    func testDisguisedTextIsDecodedFirst() {
        XCTAssertEqual(LinkCheck.mismatch(text: "&#112;aypal.com", href: "https://evil.example"), "paypal.com")
        XCTAssertEqual(LinkCheck.mismatch(text: "pay&#x70;al&#46com", href: "https://evil.example"), "paypal.com")
        XCTAssertEqual(LinkCheck.mismatch(text: "pay\u{00AD}pal\u{200B}.com", href: "https://evil.example"), "paypal.com")
    }

    func testInternationalNamesCompareAsTheyRead() {
        // Browsers give links in punycode; people write the letters.
        XCTAssertNil(LinkCheck.mismatch(text: "bücher.de", href: "https://xn--bcher-kva.de/"))
        XCTAssertNil(LinkCheck.mismatch(text: "München.de", href: "http://www.xn--mnchen-3ya.de"))
        XCTAssertEqual(LinkCheck.site("xn--bcher-kva.example"), "bücher.example")
        // A look-alike letter is another site.
        XCTAssertEqual(LinkCheck.mismatch(text: "paypal.com", href: "https://xn--pypal-4ve.com/"), "paypal.com")
        XCTAssertNil(LinkCheck.punycode("abc-!"))
    }
}
