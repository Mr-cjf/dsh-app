//! Wire codec for dsh-go share codes — the part that migrates to Rust.
//!
//! Wire form (mirrors `app/lib/share_code/share_codec.dart`):
//!
//! ```text
//! <base64url(deflate-raw(json))> . <base64url(sha256(json)[0..6])>
//! ```
//!
//! This module owns ONLY the byte-level wire: raw DEFLATE, base64url (no
//! padding), the 6-byte SHA-256 checksum, the size limits and the decode error
//! stages. It never parses JSON, validates a payload, decides `kind`, and it
//! never touches the `.dshgo`/Gist envelope or the `maxInlineLinkChars = 1800`
//! URL threshold — those stay in Dart (`decodeShareJson`, `SharePayload.fromJson`,
//! `readShareEnvelope`, `share_link.dart`).
//!
//! ## Dart boundary
//!
//! - Dart keeps building the JSON bytes (`jsonEncode(payload.toJson())`) and
//!   hands those exact bytes to [`encode`]; Rust must never re-serialize, so no
//!   key-order difference can change the checksum or the decoded body.
//! - **Dart trims.** `decode` takes an already-trimmed `&str`: Dart's
//!   `String.trim()` strips by the Unicode White_Space property *plus* the BOM
//!   (`U+FEFF`), while Rust's `str::trim` does not — a trim here would accept or
//!   reject a different set of inputs, so it is deliberately absent.
//! - [`decode`] returns the checked JSON *bytes*; Dart does `utf8.decode` →
//!   `jsonDecode` → object/kind checks exactly as `decodeShareJson` does.
//! - Decode error strings are byte-identical to the Dart `ShareDecodeException`
//!   reasons, so the FFI layer can map [`CodecError::reason`] straight through.
//!
//! Compression output is NOT required to be byte-for-byte reproducible across
//! implementations (flate2 level 9 vs Dart `ZLibEncoder` will differ); only the
//! round-trip, the checksum over the *uncompressed* body, and the bounded
//! inflation are guaranteed.

use std::io::{Read, Write};

use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use base64::Engine as _;
use sha2::{Digest, Sha256};

/// Decompressed-body and encoded-string caps. These match the Dart constants
/// `maxShareBodyBytes` / `maxShareCodeChars` and the conversation pair.
///
/// They are ceilings only: they must never be raised or dropped here, because
/// they are what stops a small code from expanding into unbounded memory.
#[derive(Debug, Clone, Copy)]
pub struct Limits {
    /// Largest decompressed body accepted (zip-bomb guard).
    pub max_body_bytes: usize,
    /// Largest encoded string accepted (UTF-16 units, as Dart counts them).
    pub max_code_chars: usize,
}

impl Limits {
    /// Plugins and profiles: 1 MiB body / 1 Mi characters.
    pub const SHARE: Limits = Limits {
        max_body_bytes: 1024 * 1024,
        max_code_chars: 1024 * 1024,
    };

    /// Conversations: 16 MiB body / 6 Mi characters.
    pub const CONVERSATION: Limits = Limits {
        max_body_bytes: 16 * 1024 * 1024,
        max_code_chars: 6 * 1024 * 1024,
    };
}

/// A share code that could not be read. The variants are ordered to match the
/// Dart decode pipeline: length → checksum part → base64url → inflate →
/// checksum, so the same input fails at the same stage.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CodecError {
    /// Empty after trim, or longer than `max_code_chars`.
    EmptyOrTooLong,
    /// No dot, a leading dot, or more than one dot.
    NoChecksum,
    /// The data half is not unpadded base64url.
    NotBase64Url,
    /// Inflated body exceeded `max_body_bytes`.
    BodyTooLarge,
    /// The data half is not a valid raw DEFLATE stream.
    NotDeflate,
    /// 6-byte SHA-256 checksum of the inflated body did not match.
    ChecksumMismatch,
}

impl CodecError {
    /// The exact `ShareDecodeException` reason string used by Dart.
    pub fn reason(self) -> &'static str {
        match self {
            CodecError::EmptyOrTooLong => "empty or too long",
            CodecError::NoChecksum => "no checksum",
            CodecError::NotBase64Url => "not base64url",
            CodecError::BodyTooLarge => "body too large",
            CodecError::NotDeflate => "not deflate",
            CodecError::ChecksumMismatch => "checksum mismatch",
        }
    }
}

impl std::fmt::Display for CodecError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(self.reason())
    }
}

impl std::error::Error for CodecError {}

/// 8 base64url characters: the first 6 bytes of SHA-256 over `body`.
///
/// This is what the trailing `.sum` half carries; the size limits do not apply
/// here — it is a pure function of the bytes.
pub fn checksum(body: &[u8]) -> String {
    let digest = Sha256::digest(body);
    URL_SAFE_NO_PAD.encode(&digest[..6])
}

/// Encode already-serialized JSON bytes into `<data>.<sum>`.
///
/// Compression is raw DEFLATE at the best level (matching the Dart `level: 9`
/// intent); the exact compressed bytes are not contract, only the round trip.
pub fn encode(body: &[u8]) -> String {
    let mut encoder =
        flate2::write::DeflateEncoder::new(Vec::new(), flate2::Compression::best());
    encoder
        .write_all(body)
        .expect("in-memory DeflateEncoder writes cannot fail");
    let deflated = encoder
        .finish()
        .expect("in-memory DeflateEncoder finish cannot fail");
    format!("{}.{}", URL_SAFE_NO_PAD.encode(&deflated), checksum(body))
}

/// Decode a share code under the share (plugin/profile) limits.
///
/// `code` must already be trimmed by the caller (Dart `String.trim()`).
pub fn decode(code: &str) -> Result<Vec<u8>, CodecError> {
    decode_with(code, Limits::SHARE)
}

/// Decode an already-trimmed share code under explicit limits; the conversation
/// caller passes [`Limits::CONVERSATION`].
pub fn decode_with(code: &str, limits: Limits) -> Result<Vec<u8>, CodecError> {
    // Dart's `String.length` counts UTF-16 code units (a non-BMP char is 2);
    // count the same way so the cap rejects identical strings at the edge.
    let utf16_len: usize = code.chars().map(|c| c.len_utf16() as usize).sum();
    if code.is_empty() || utf16_len > limits.max_code_chars {
        return Err(CodecError::EmptyOrTooLong);
    }

    // Exactly one dot, not at the start: `<data>.<sum>`.
    let dot = match code.find('.') {
        Some(i) => i,
        None => return Err(CodecError::NoChecksum),
    };
    if dot == 0 || code.rfind('.') != Some(dot) {
        return Err(CodecError::NoChecksum);
    }
    let data = &code[..dot];
    let sum = &code[dot + 1..];

    // base64url without padding; URL_SAFE_NO_PAD rejects '=', whitespace and
    // every character outside `[A-Za-z0-9_-]`, matching the Dart regex.
    let deflated = URL_SAFE_NO_PAD
        .decode(data.as_bytes())
        .map_err(|_| CodecError::NotBase64Url)?;

    // Inflate first (bounded), then verify the checksum — same order as Dart,
    // so a bomb or a bad stream fails as "body too large" / "not deflate"
    // rather than "checksum mismatch".
    let body = inflate(&deflated, limits.max_body_bytes)?;
    if checksum(&body) != sum {
        return Err(CodecError::ChecksumMismatch);
    }
    Ok(body)
}

/// Raw-DEFLATE inflate with a hard output cap. Reads in 64 KiB chunks and
/// refuses the moment the accumulated body would exceed `max_bytes`, so a small
/// code cannot expand into unbounded memory.
fn inflate(data: &[u8], max_bytes: usize) -> Result<Vec<u8>, CodecError> {
    let mut decoder = flate2::read::DeflateDecoder::new(data);
    let mut out = Vec::new();
    let mut buf = [0u8; 64 * 1024];
    loop {
        match decoder.read(&mut buf) {
            Ok(0) => break,
            Ok(n) => {
                if out.len() + n > max_bytes {
                    return Err(CodecError::BodyTooLarge);
                }
                out.extend_from_slice(&buf[..n]);
            }
            Err(e) if e.kind() == std::io::ErrorKind::Interrupted => continue,
            Err(_) => return Err(CodecError::NotDeflate),
        }
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    // A code produced by another implementation (Python zlib + hashlib), copied
    // verbatim from `share_codec_test.dart`. It decodes to a plugin body whose
    // checksum must recompute to the same 8 characters.
    const FOREIGN_CODE: &str = "q1YqU7Iy1FHKzsxLUbJSKsgpTc_MU9KBMayqlfISc1OBMg6Jybmp-inFGbp5-SWpxUAlxfmlRckgqbyCXBC3IDUZU52DoZ6JnhFQuiy1qDgzH2iiEkwkM68kNb0os6QSKFackWhqaKRrYuicmZadbpZqEVKZE1yQUhJSkOoT5ltYFuzkGlYVUlLiUeYa5GJuYqhdkBdl4ehXZmBgYOIb5GNiHOgd4JLjbZnsXuZXYOYXFR4V6pST5B4RWVGRl25rC7StJLMkB-TYF-t3P9m57PmaKS_WbQAKJ5aWZOQXAcUdgc5WeLp96ZO9c56uWwLyT2lubmIRyHHPurqert_5Yv3cZ1O3PJ_Q9qxjArIh7_f0POvpfL56wYuupqd7Jz1buFipthYA.5oqXnV13";

    #[test]
    fn round_trips_utf8_body() {
        let body = "{\"v\":1,\"kind\":\"plugin\",\"title\":\"读书笔记\"}".as_bytes();
        let code = encode(body);
        assert!(code.contains('.'), "code must carry a checksum: {code}");
        let sum = code.rsplit_once('.').unwrap().1;
        assert_eq!(sum.len(), 8, "checksum is 8 base64url chars");
        assert_eq!(decode(&code).unwrap(), body);
    }

    #[test]
    fn decodes_a_foreign_code_and_checksum_matches() {
        let body = decode(FOREIGN_CODE).unwrap();
        assert_eq!(checksum(&body), "5oqXnV13");
        let text = String::from_utf8(body).unwrap();
        assert!(text.contains("@acme/dsh-notes@1.4.2"), "body: {text}");
        assert!(text.contains("读书笔记"), "body: {text}");
    }

    #[test]
    fn compression_is_not_byte_stable_but_round_trip_is() {
        // Same body, two encoders: the compressed halves may differ, the
        // checksum (over the uncompressed body) must not.
        let body = b"{\"v\":1,\"kind\":\"plugin\"}";
        let code = encode(body);
        let body2 = decode(&code).unwrap();
        assert_eq!(body2, body);
        assert_eq!(checksum(&body2), code.rsplit_once('.').unwrap().1);
    }

    #[test]
    fn refuses_damaged_codes_at_the_right_stage() {
        let code = encode(b"{\"v\":1,\"kind\":\"plugin\"}");
        assert_eq!(decode(""), Err(CodecError::EmptyOrTooLong));

        // Single-part and multi-part dot shapes.
        assert_eq!(decode("abc"), Err(CodecError::NoChecksum));
        assert_eq!(decode(".abc"), Err(CodecError::NoChecksum));
        assert_eq!(decode("a.b.c"), Err(CodecError::NoChecksum));

        // Non-base64url data half (CJK is outside the alphabet).
        assert_eq!(decode("不是分享码.AAAAAAAA"), Err(CodecError::NotBase64Url));

        // A dropped checksum half is a shape error, not a checksum error.
        let dot = code.find('.').unwrap();
        assert_eq!(
            decode(&code[..dot]),
            Err(CodecError::NoChecksum),
            "dropping the checksum half is 'no checksum'"
        );

        // A truncated data half is either a bad alphabet shape or a truncated
        // DEFLATE stream depending on the group alignment — what must hold is
        // that it never decodes.
        assert!(dot > 8, "the sample code is long enough to cut: {dot}");
        let cut = format!("{}.{}", &code[..dot - 4], &code[dot + 1..]);
        assert!(decode(&cut).is_err(), "a cut stream must not decode");

        // A flipped payload byte breaks the checksum (or the stream) — it must
        // never decode silently.
        let mut flipped = code.into_bytes();
        let first = flipped[0];
        flipped[0] = if first == b'A' { b'B' } else { b'A' };
        assert!(decode(&String::from_utf8(flipped).unwrap()).is_err());
    }

    #[test]
    fn a_decompression_bomb_stops_at_the_limit() {
        // ~1 MiB of '0's compresses tiny; decoding under SHARE must refuse.
        let mut body = String::from("{\"v\":1,\"kind\":\"plugin\",\"x\":\"");
        body.push_str(&"0".repeat(Limits::SHARE.max_body_bytes + 10));
        body.push_str("\"}");
        let code = encode(body.as_bytes());
        assert!(
            code.len() < 20_000,
            "the bomb stays small: {} chars",
            code.len()
        );
        assert_eq!(decode(&code), Err(CodecError::BodyTooLarge));
    }

    #[test]
    fn conversation_limits_lift_the_body_cap() {
        let body = vec![b'a'; Limits::SHARE.max_body_bytes + 1024];
        let code = encode(&body);
        // Share limits refuse it...
        assert_eq!(decode(&code), Err(CodecError::BodyTooLarge));
        // ...conversation limits accept it and round-trip.
        assert_eq!(decode_with(&code, Limits::CONVERSATION).unwrap(), body);
    }

    #[test]
    fn code_length_cap_is_enforced_before_parsing() {
        // Longer than the cap and no dot would be "empty or too long" first.
        let long = "a".repeat(Limits::SHARE.max_code_chars + 1);
        assert_eq!(decode(&long), Err(CodecError::EmptyOrTooLong));
    }

    #[test]
    fn length_cap_counts_utf16_units_like_dart() {
        // 0x10000+ chars are 2 UTF-16 units in Dart: exactly half the cap of
        // them is 1048576 units, which EQUALS the limit. The gate is a strict
        // `>`, so this passes the length check and only later fails on the
        // dot-less "no checksum" shape.
        let half = Limits::SHARE.max_code_chars / 2;
        let at_cap = "\u{1F600}".repeat(half);
        assert_eq!(decode(&at_cap), Err(CodecError::NoChecksum));
        // One more unit (a trailing BMP char) pushes the count to 1048577 and
        // must be refused by the length gate.
        let over_cap = format!("{}\u{0041}", "\u{1F600}".repeat(half));
        assert_eq!(decode(&over_cap), Err(CodecError::EmptyOrTooLong));
    }

    #[test]
    fn whitespace_trimming_belongs_to_the_caller() {
        // Dart trims with `String.trim()` (Unicode White_Space plus BOM); Rust
        // must not trim with a different notion of whitespace, so an untrimmed
        // code simply fails here and the FFI layer feeds a trimmed string.
        let body = b"{\"v\":1}";
        let code = encode(body);
        let padded = format!(" {code}\n");
        assert!(decode(&padded).is_err());
        assert_eq!(decode(code.trim()).unwrap(), body);
    }
}
