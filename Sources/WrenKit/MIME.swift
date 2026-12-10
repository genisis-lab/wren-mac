import Foundation
import WrenEngine

// Reading a whole email on the Mac: the message inside a decrypted PGP/MIME part, and the part a PGP/MIME
// signature signs. The work is done in Rust (engine/src/mime.rs, with the mail-parser crate).

public enum MIME {
    /// A file in a message: anything that isn't its text or HTML, pictures shown inline included.
    public struct File: Sendable, Hashable {
        /// "attachment" when the message gives no name.
        public var name: String
        /// Lowercase type/subtype.
        public var type: String
        public var data: Data
    }

    /// A message as it's shown.
    public struct Message: Sendable, Equatable {
        public var text: String?
        public var html: String?
        public var files: [File]
    }

    /// The text, HTML and files of a message. Bytes that aren't a message read as one with no text and no files.
    public static func read(_ raw: Data) -> Message {
        let m = mimeRead(raw: raw)
        return Message(text: m.text, html: m.html, files: m.files.map { File(name: $0.filename ?? "attachment", type: $0.contentType, data: $0.data) })
    }

    /// RFC 3156: the first part of a multipart/signed message exactly as it was signed, with CRLF line ends;
    /// nil when there isn't one.
    public static func signedPart(of raw: Data) -> Data? {
        mimeSignedPart(raw: raw)
    }
}
