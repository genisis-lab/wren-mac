import XCTest
@testable import WrenKit

final class MIMETests: XCTestCase {
    private let signed = Data("""
    From: a@example.invalid
    Content-Type: multipart/signed; micalg=pgp-sha256;
    \tprotocol="application/pgp-signature"; boundary="b1"

    --b1
    Content-Type: multipart/mixed; boundary="m"

    --m
    Content-Type: text/plain; charset=utf-8

    Signed words
    --m
    Content-Type: application/pdf
    Content-Disposition: attachment; filename="report.pdf"
    Content-Transfer-Encoding: base64

    JVBERi0=
    --m--
    --b1
    Content-Type: application/pgp-signature; name="signature.asc"

    -----BEGIN PGP SIGNATURE-----
    -----END PGP SIGNATURE-----
    --b1--

    """.utf8)

    func testTheSignedPartIsFoundWithCRLFLineEnds() throws {
        let part = try XCTUnwrap(MIME.signedPart(of: signed))
        let text = String(decoding: part, as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("Content-Type: multipart/mixed; boundary=\"m\"\r\n\r\n--m\r\n"))
        XCTAssertTrue(text.hasSuffix("--m--"))
        XCTAssertFalse(text.contains("\r\r"))
        XCTAssertNil(MIME.signedPart(of: Data("Subject: plain\n\nhello\n".utf8)))
    }

    func testTheSignedPartReadsAsAMessage() throws {
        let message = MIME.read(try XCTUnwrap(MIME.signedPart(of: signed)))
        XCTAssertEqual(message.text, "Signed words")
        XCTAssertNotNil(message.html)
        XCTAssertEqual(message.files, [MIME.File(name: "report.pdf", type: "application/pdf", data: Data("%PDF-".utf8))])
    }

    func testTheSignatureIsAFileOfTheWholeMessage() {
        let message = MIME.read(signed)
        XCTAssertEqual(message.files.map(\.type), ["application/pdf", "application/pgp-signature"])
        XCTAssertEqual(message.files.last?.name, "signature.asc")
    }

    func testFilesWithoutANameAndNonMessages() {
        let picture = MIME.read(Data("Content-Type: image/png\nContent-Transfer-Encoding: base64\n\niVBORw==\n".utf8))
        XCTAssertEqual(picture.files.first?.name, "attachment")
        XCTAssertEqual(picture.files.first?.data, Data([0x89, 0x50, 0x4E, 0x47]))
        XCTAssertEqual(MIME.read(Data()), MIME.Message(text: nil, html: nil, files: []))
    }
}
