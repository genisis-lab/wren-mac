import XCTest
@testable import WrenKit

final class RemotePicturesTests: XCTestCase {
    private let proxy = "https://mail.test/api/img/SIG?u="
    private func map(_ urls: String...) -> [String: String] {
        Dictionary(uniqueKeysWithValues: urls.map { ($0, proxy + $0.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!) })
    }
    private func rewrite(_ html: String, _ images: [String: String]) -> String { RemotePictures.rewrite(html, images: images) }

    func testRemoteContentPrompt() {
        for html in [
            #"<img src="https://example.org/banner">"#,
            #"<img src="&#104;ttps://example.org/banner">"#,
            #"<source srcset="cid:small 1x, //example.org/large 2x">"#,
            #"<td background='//example.org/hero'>"#,
            #"<div style="background: url(&quot;https://example.org/bg&quot;)">"#,
            #"<style>@import 'https://example.org/style';</style>"#,
            #"<link rel="stylesheet" href="https://example.org/stylesheet">"#,
            #"<video poster=https://example.org/preview>"#,
            #"<svg><image xlink:href="https://example.org/picture"/></svg>"#,
        ] {
            XCTAssertTrue(RemotePictures.hasRemoteContent(html), html)
        }
        for html in [
            #"<a href="https://example.org/">Visit</a>"#,
            #"<img src="cid:logo"><img srcset="cid:one 1x, cid:two 2x">"#,
            #"<img src="data:image/png;base64,AAAA">"#,
            #"<img src="https://example.org/pixel" width="1" height="1">"#,
        ] {
            XCTAssertFalse(RemotePictures.hasRemoteContent(Trackers.strip(html).html), html)
        }
    }

    func testQuotingStyles() {
        let images = map("https://a.test/x.png")
        let p = images["https://a.test/x.png"]!
        XCTAssertEqual(rewrite(#"<img src="https://a.test/x.png">"#, images), #"<img src="\#(p)">"#)
        XCTAssertEqual(rewrite("<img src='https://a.test/x.png'>", images), #"<img src="\#(p)">"#)
        XCTAssertEqual(rewrite("<img src=https://a.test/x.png>", images), #"<img src="\#(p)">"#)
        XCTAssertEqual(rewrite(#"<td BACKGROUND = "https://a.test/x.png">"#, images), #"<td BACKGROUND = "\#(p)">"#)
    }

    func testReaderFetchesOnlyThisMessagesProxyPictures() async throws {
        let server = URL(string: "https://mail.test")!
        let original = "https://sender.test/photo"
        var images = map(original, "https://sender.test/pixel")
        images["https://sender.test/a"] = "https://other.test/api/img/a"
        images["https://sender.test/b"] = "https://mail.test/api/unrelated"
        let proxy = RemotePictures.Proxy(images, server: server)
        let clean = Trackers.strip(#"<img src="https://sender.test/photo"><img width="1" height="1" src="https://sender.test/pixel">"#)
        let page = proxy.rewrite(clean.html)
        XCTAssertEqual(clean.removed, 1)
        XCTAssertFalse(page.contains("https://"))
        XCTAssertEqual(proxy.rewrite(#"<img src="https://sender.test/a"><img src="https://sender.test/b">"#), #"<img src=""><img src="">"#)
        let reference = try XCTUnwrap(Trackers.attribute("src", in: page).flatMap(URL.init(string:)))
        XCTAssertEqual(reference.scheme, "wren-image")
        let signed = try XCTUnwrap(images[original])
        Mock.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, signed)
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            return Mock.Reply(status: 200, json: [:], raw: Data([1, 2]), headers: ["Content-Type": "image/png", "Cross-Origin-Resource-Policy": "same-origin"])
        }
        let (data, type) = try await proxy.picture(reference, using: Mock.session)
        XCTAssertEqual(data, Data([1, 2]))
        XCTAssertEqual(type, "image/png")
        let other = RemotePictures.Proxy(nil, server: server)
        do {
            _ = try await other.picture(reference, using: Mock.session)
            XCTFail("Another message could use this message's reference")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .fileDoesNotExist)
        }
    }

    func testEntitiesAreDecodedBeforeLookup() {
        let images = map("https://a.test/x.png?a=1&b=2", "https://a.test/y.png")
        let out = rewrite(#"<img src="https://a.test/x.png?a=1&amp;b=2"><img src="&#104;ttps://a.test/y.png">"#, images)
        XCTAssertTrue(out.contains(#"src="https://mail.test/api/img/SIG?u=https%3A%2F%2Fa%2Etest%2Fx%2Epng%3Fa%3D1%26b%3D2""#), out)
        XCTAssertFalse(out.contains("a.test/y"), out)
        XCTAssertTrue(out.contains("y%2Epng"), out)
    }

    func testProxiedAddressIsEscapedInTheAttribute() {
        let images = ["https://a.test/x.png": "https://mail.test/api/img/S?u=a&b=\"c"]
        XCTAssertEqual(rewrite(#"<img src="https://a.test/x.png">"#, images), #"<img src="https://mail.test/api/img/S?u=a&amp;b=&quot;c">"#)
    }

    func testPictureNotInTheMapIsRemoved() {
        XCTAssertEqual(rewrite(#"<img src="https://evil.test/p.gif" alt="x">"#, [:]), #"<img src="" alt="x">"#)
        XCTAssertEqual(rewrite(#"<img src="https://evil.test/p.gif">"#, map("https://a.test/x.png")), #"<img src="">"#)
        XCTAssertEqual(rewrite(#"<td background="http://evil.test/b.png">"#, [:]), #"<td background="">"#)
    }

    func testProtocolRelativeUsesHttps() {
        let html = #"<img src="//a.test/x.png" srcset="cid:photo 1x, //a.test/b.png 2x"><style>p{background:url(//a.test/c)}</style>"#
        XCTAssertEqual(RemotePictures.rewrite(html, images: nil),
                       #"<img src="https://a.test/x.png" srcset="cid:photo 1x, https://a.test/b.png 2x"><style>p{background:url("https://a.test/c")}</style>"#)
        let images = map("https://a.test/x.png")
        XCTAssertEqual(rewrite(#"<img src=" //a.test/x.png ">"#, images), #"<img src="\#(images["https://a.test/x.png"]!)">"#)
        XCTAssertEqual(rewrite(#"<img src="//b.test/x.png">"#, images), #"<img src="">"#)
    }

    func testSrcset() {
        let images = map("https://a.test/1.png", "https://a.test/2.png")
        let out = rewrite(#"<img srcset="https://a.test/1.png 1x, https://evil.test/z.png 2x, //a.test/2.png 3x, data:image/png;base64,AAA 4x">"#, images)
        XCTAssertEqual(out, #"<img srcset="\#(images["https://a.test/1.png"]!) 1x, \#(images["https://a.test/2.png"]!) 3x, data:image/png;base64,AAA 4x">"#)
        XCTAssertEqual(rewrite(#"<img srcset="https://evil.test/z.png 2x">"#, [:]), #"<img srcset="">"#)
    }

    func testCSSUrlWithAndWithoutQuotes() {
        let images = map("https://a.test/x.png", "https://a.test/y.png", "https://a.test/z.png")
        let p = { (u: String) in images[u]! }
        XCTAssertEqual(
            rewrite(#"<div style="background:url(https://a.test/x.png)">"#, images),
            #"<div style="background:url(&quot;\#(p("https://a.test/x.png"))&quot;)">"#)
        let block = rewrite("<style>a{background:url( 'https://a.test/y.png' )} b{background:url(\"https://a.test/z.png\")} c{background:url(https://evil.test/e.png)} d{background:url(data:image/gif;base64,AA)}</style>", images)
        XCTAssertEqual(block, "<style>a{background:url(\"\(p("https://a.test/y.png"))\")} b{background:url(\"\(p("https://a.test/z.png"))\")} c{background:url(\"\")} d{background:url(data:image/gif;base64,AA)}</style>")
        XCTAssertEqual(rewrite(#"<p style='background:url(//evil.test/e.png)'>"#, [:]), #"<p style="background:url(&quot;&quot;)">"#)
    }

    func testCSSAddressCannotEndItsQuotesEarly() {
        let images = ["https://a.test/x.png": "https://mail.test/i?u=a'b(c)d"]
        XCTAssertEqual(rewrite("<style>a{background:url(https://a.test/x.png)}</style>", images), "<style>a{background:url(\"https://mail.test/i?u=a%27b%28c%29d\")}</style>")
    }

    func testCidDataAndRelativeAreLeftAlone() {
        let html = #"<img src="cid:logo@x"><img src="data:image/png;base64,AAAA"><img src="/local.png"><a href="https://a.test/page">x</a><div style="color:red">"#
        XCTAssertEqual(rewrite(html, map("https://a.test/x.png")), html)
    }

    func testPrepareFindsTheServersOrigin() {
        let images = ["https://a.test/1": "https://mail.test:8443/api/img/S?u=1", "https://a.test/2": "https://mail.test:8443/api/img/T?u=2", "https://a.test/3": "https://other.test/x"]
        let prepared = RemotePictures.prepare(images)
        XCTAssertEqual(prepared?.origin, "https://mail.test:8443")
        XCTAssertEqual(prepared?.images.count, 2)
        XCTAssertNil(RemotePictures.prepare([:]))
        XCTAssertNil(RemotePictures.prepare(nil))
        XCTAssertNil(RemotePictures.prepare(["a": "javascript:1"]))
    }
}
