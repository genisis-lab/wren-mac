//! Reading a whole email (RFC 5322 and MIME) on the Mac: the message inside a decrypted PGP/MIME part, and the
//! signed part of a PGP/MIME signed message. This took the place of postal-mime in the PGP engine's web view.

use mail_parser::{MessageParser, MessagePart, PartId, PartKind};

/// A file in a message: anything that isn't its text or HTML, pictures shown inline included.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct MimeFile {
    /// The file's name from Content-Disposition or Content-Type; none when the message gives none.
    pub filename: Option<String>,
    /// Lowercase `type/subtype`.
    pub content_type: String,
    pub data: Vec<u8>,
}

/// A message as it's shown: its text, its HTML and its files.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct MimeMessage {
    /// Every text part joined, HTML turned into text where a part has no text version.
    pub text: Option<String>,
    /// Every HTML part joined, text turned into HTML where a part has no HTML version.
    pub html: Option<String>,
    pub files: Vec<MimeFile>,
}

fn joined<'a>(parts: impl Iterator<Item = std::borrow::Cow<'a, str>>) -> Option<String> {
    let parts: Vec<_> = parts.collect();
    (!parts.is_empty()).then(|| parts.join("\n"))
}

fn content_type(part: &MessagePart) -> String {
    match part.content_type() {
        Some(ct) => match ct.subtype() {
            Some(sub) => format!("{}/{}", ct.ctype(), sub).to_ascii_lowercase(),
            None => ct.ctype().to_ascii_lowercase(),
        },
        None if part.is_message() => "message/rfc822".into(),
        None => "text/plain".into(),
    }
}

fn file(part: &MessagePart) -> MimeFile {
    let filename =
        part.attachment_name().map(str::to_owned).or_else(|| part.is_message().then(|| "message.eml".into()));
    MimeFile { filename, content_type: content_type(part), data: part.decoded().into_owned() }
}

/// The text, HTML and files of a message. What isn't a message at all reads as one with no text and no files.
#[uniffi::export]
pub fn mime_read(raw: Vec<u8>) -> MimeMessage {
    let Some(message) = MessageParser::new().parse(&raw) else {
        return MimeMessage { text: None, html: None, files: vec![] };
    };
    // RFC 8621 leaves pictures shown in both bodies out of the attachments; Wren lists them as files too.
    let mut ids: Vec<PartId> = Vec::new();
    let mut files = Vec::new();
    let body = message
        .text_body()
        .chain(message.html_body())
        .filter(|p| matches!(p.kind(), PartKind::Binary | PartKind::InlineBinary));
    for part in body.chain(message.attachments()) {
        if !ids.contains(&part.id()) {
            ids.push(part.id());
            files.push((part.id(), file(&part)));
        }
    }
    files.sort_by_key(|(id, _)| *id);
    MimeMessage {
        text: joined(message.text_bodies()),
        html: joined(message.html_bodies()),
        files: files.into_iter().map(|(_, f)| f).collect(),
    }
}

fn starts_with_ignoring_case(s: &[u8], at: usize, prefix: &[u8]) -> bool {
    s.get(at..at + prefix.len()).is_some_and(|b| b.eq_ignore_ascii_case(prefix))
}

fn find(s: &[u8], from: usize, needle: &[u8]) -> Option<usize> {
    memchr::memmem::find(s.get(from..)?, needle).map(|i| i + from)
}

/// The first `Content-Type: multipart/signed` field at the start of a line: where its parameters start and end
/// (folded lines included).
fn signed_header(s: &[u8]) -> Option<(usize, usize)> {
    let mut line = 0;
    loop {
        if starts_with_ignoring_case(s, line, b"content-type:") {
            let mut i = line + b"content-type:".len();
            while matches!(s.get(i), Some(b' ' | b'\t')) {
                i += 1;
            }
            if starts_with_ignoring_case(s, i, b"multipart/signed") {
                let start = i + b"multipart/signed".len();
                let mut end = start;
                loop {
                    match s.get(end) {
                        Some(b'\r')
                            if s.get(end + 1) == Some(&b'\n') && matches!(s.get(end + 2), Some(b' ' | b'\t')) =>
                        {
                            end += 3
                        }
                        Some(b'\n') if matches!(s.get(end + 1), Some(b' ' | b'\t')) => end += 2,
                        Some(b'\r' | b'\n') | None => return Some((start, end)),
                        Some(_) => end += 1,
                    }
                }
            }
        }
        line = memchr::memchr(b'\n', s.get(line..)?)? + line + 1;
    }
}

/// The boundary parameter: `boundary=` then an optional quote and the value, up to a quote, `;` or line end.
fn boundary(params: &[u8]) -> Option<&[u8]> {
    let mut at = 0;
    while at + b"boundary=".len() <= params.len() {
        if starts_with_ignoring_case(params, at, b"boundary=") {
            let mut i = at + b"boundary=".len();
            if params.get(i) == Some(&b'"') {
                i += 1;
            }
            let len =
                params[i..].iter().position(|b| matches!(b, b'"' | b';' | b'\r' | b'\n')).unwrap_or(params.len() - i);
            if len > 0 {
                return Some(&params[i..i + len]);
            }
        }
        at += 1;
    }
    None
}

/// RFC 3156: what a multipart/signed message signs is its first part exactly as sent, with CRLF line ends.
/// None when the message isn't multipart/signed or the part can't be found.
#[uniffi::export]
pub fn mime_signed_part(raw: Vec<u8>) -> Option<Vec<u8>> {
    let s = raw.as_slice();
    let (params_start, params_end) = signed_header(s)?;
    let mut delimiter = b"--".to_vec();
    delimiter.extend_from_slice(boundary(&s[params_start..params_end])?);
    let first = find(s, params_end, &delimiter)?;
    let start = memchr::memchr(b'\n', &s[first..])? + first + 1;
    let mut closing = b"\n".to_vec();
    closing.extend_from_slice(&delimiter);
    let end = find(s, start, &closing)?;
    let mut part = &s[start..end];
    if part.last() == Some(&b'\r') {
        part = &part[..part.len() - 1];
    }
    let mut out = Vec::with_capacity(part.len() + part.len() / 32);
    for (i, &b) in part.iter().enumerate() {
        if b == b'\n' && (i == 0 || part[i - 1] != b'\r') {
            out.push(b'\r');
        }
        out.push(b);
    }
    Some(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    const SIGNED: &[u8] = b"From: a@example.invalid\n\
Content-Type: multipart/signed; micalg=pgp-sha256;\n\tprotocol=\"application/pgp-signature\"; boundary=\"b1\"\n\
\n\
This is an OpenPGP/MIME signed message.\n\
--b1\n\
Content-Type: text/plain; charset=utf-8\n\
\n\
Signed words\n\
second line\n\
--b1\n\
Content-Type: application/pgp-signature; name=\"signature.asc\"\n\
\n\
-----BEGIN PGP SIGNATURE-----\n\
xyz\n\
-----END PGP SIGNATURE-----\n\
--b1--\n";

    #[test]
    fn signed_part_is_the_first_part_with_crlf() {
        let part = mime_signed_part(SIGNED.to_vec()).unwrap();
        assert_eq!(part, b"Content-Type: text/plain; charset=utf-8\r\n\r\nSigned words\r\nsecond line".to_vec());
        // Already CRLF: kept as it is, with no doubled CR.
        let crlf = String::from_utf8(SIGNED.to_vec()).unwrap().replace('\n', "\r\n");
        assert_eq!(mime_signed_part(crlf.into_bytes()).unwrap(), part);
    }

    #[test]
    fn signed_part_needs_a_signed_message_and_a_boundary() {
        assert_eq!(mime_signed_part(b"Content-Type: text/plain\n\nhi\n".to_vec()), None);
        assert_eq!(mime_signed_part(b"Content-Type: multipart/signed\n\n--x\nhi\n--x--\n".to_vec()), None);
        assert_eq!(mime_signed_part(Vec::new()), None);
        // Unquoted boundary, header in another case.
        let raw = b"CONTENT-TYPE:multipart/SIGNED; Boundary=zz\r\n\r\n--zz\r\nA\r\n--zz\r\nB\r\n--zz--\r\n";
        assert_eq!(mime_signed_part(raw.to_vec()).unwrap(), b"A".to_vec());
    }

    #[test]
    fn reads_text_html_and_files() {
        let raw = b"From: a@example.invalid\r\n\
Content-Type: multipart/mixed; boundary=\"m\"\r\n\
\r\n\
--m\r\n\
Content-Type: multipart/alternative; boundary=\"a\"\r\n\
\r\n\
--a\r\n\
Content-Type: text/plain; charset=iso-8859-1\r\n\
Content-Transfer-Encoding: quoted-printable\r\n\
\r\n\
Caf=E9\r\n\
--a\r\n\
Content-Type: text/html; charset=utf-8\r\n\
\r\n\
<p>Caf\xc3\xa9</p>\r\n\
--a--\r\n\
--m\r\n\
Content-Type: application/PDF; name=\"r.pdf\"\r\n\
Content-Disposition: attachment; filename=\"report.pdf\"\r\n\
Content-Transfer-Encoding: base64\r\n\
\r\n\
JVBERi0=\r\n\
--m--\r\n";
        let m = mime_read(raw.to_vec());
        assert_eq!(m.text.as_deref(), Some("Café"));
        assert_eq!(m.html.as_deref(), Some("<p>Café</p>"));
        assert_eq!(
            m.files,
            vec![MimeFile {
                filename: Some("report.pdf".into()),
                content_type: "application/pdf".into(),
                data: b"%PDF-".to_vec()
            }]
        );
    }

    #[test]
    fn plain_text_gets_html_and_inline_pictures_are_files() {
        let raw = b"Content-Type: multipart/related; boundary=\"r\"\n\
\n\
--r\n\
Content-Type: text/html\n\
\n\
<img src=\"cid:p1\">\n\
--r\n\
Content-Type: image/png\n\
Content-ID: <p1>\n\
Content-Disposition: inline\n\
Content-Transfer-Encoding: base64\n\
\n\
iVBORw==\n\
--r--\n";
        let m = mime_read(raw.to_vec());
        assert_eq!(m.files.len(), 1);
        assert_eq!(m.files[0].content_type, "image/png");
        assert_eq!(m.files[0].filename, None);
        assert_eq!(m.files[0].data, vec![0x89, b'P', b'N', b'G']);

        let plain = mime_read(b"Subject: hi\n\nline one\nline two\n".to_vec());
        assert_eq!(plain.text.as_deref(), Some("line one\nline two\n"));
        assert!(plain.html.unwrap().contains("line one"));
        assert!(plain.files.is_empty());
    }

    #[test]
    fn the_signature_of_a_signed_message_is_a_file() {
        let m = mime_read(SIGNED.to_vec());
        assert_eq!(m.text.as_deref(), Some("Signed words\nsecond line"));
        assert_eq!(m.files.len(), 1);
        assert_eq!(m.files[0].content_type, "application/pgp-signature");
        assert!(String::from_utf8_lossy(&m.files[0].data).contains("BEGIN PGP SIGNATURE"));
    }

    #[test]
    fn attached_messages_are_files() {
        let raw = b"Content-Type: multipart/mixed; boundary=m\n\n--m\nContent-Type: text/plain\n\nSee below\n--m\n\
Content-Type: message/rfc822\nContent-Disposition: attachment\n\nSubject: inner\n\ninner body\n--m--\n";
        let m = mime_read(raw.to_vec());
        assert_eq!(m.text.as_deref(), Some("See below"));
        assert_eq!(m.files.len(), 1);
        assert_eq!(m.files[0].filename.as_deref(), Some("message.eml"));
        assert_eq!(m.files[0].content_type, "message/rfc822");
        assert_eq!(m.files[0].data, b"Subject: inner\n\ninner body".to_vec());
    }
}
