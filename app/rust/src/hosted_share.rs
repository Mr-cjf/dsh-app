//! Hosted-share sealed blob format (`docs/design/share-links.md`), a pure Rust
//! port of `app/lib/share_hosted/hosted_crypto.dart`.
//!
//! ```text
//! blob = "DSG1" ‖ IV (12 bytes) ‖ AES-256-GCM(gzip(file), no AAD) ‖ tag (16 bytes)
//! ```
//!
//! The key is 32 random bytes, carried as base64url without padding (43
//! characters) after `#k=` in the link. Wire compatibility is exactly the
//! WebCrypto output the share viewer decrypts: no additional authenticated
//! data, tag appended to the ciphertext, raw IV.
//!
//! One deliberate refinement over the Dart layer: it reports every
//! authentication failure as `'key'`, while this module separates a
//! wrong-length key ([`HostedFormatError::Key`]) from a tag mismatch
//! ([`HostedFormatError::Auth`]). The app maps both to the same user-facing
//! "broken link" error, so the distinction is for diagnostics only; the FFI
//! layer (`src/api/hosted_share_api.rs`) folds the first into `Format` and the
//! second into `Authentication`.
//!
//! This module is format-only. It does not own storage, transport, FFI or
//! application policy; callers pass bytes in and get bytes out.
//!
//! # Entropy never panics
//!
//! Drawing a fresh key or IV reports [`HostedSealError::Entropy`] when the OS
//! CSPRNG fails. Nothing here calls `expect` on `getrandom`, so an unavailable
//! entropy source becomes an ordinary failure instead of aborting the process.
//!
//! # Registration status (deliberately not wired yet)
//!
//! Neither this module nor `src/api/hosted_share_api.rs` is declared in
//! `src/lib.rs` / `src/api/mod.rs` yet, so nothing here is compiled and the
//! crate keeps building exactly as before. The assembly wave must add
//! `mod hosted_share;`, `pub mod hosted_share_api;` and the `serde_json`
//! dev-dependency the fixture parsing below needs. No production dependency is
//! added: `aes-gcm =0.11.1`, `flate2`, `base64` and `getrandom 0.2` are already
//! in `Cargo.toml`.

#![forbid(unsafe_code)]

use aes_gcm::aead::{consts::U12, Aead, KeyInit, Payload};
use aes_gcm::{Aes256Gcm, Nonce};
use flate2::read::MultiGzDecoder;
use std::fmt;
use std::io::Read;

/// "DSG1"
pub const MAGIC: [u8; 4] = [0x44, 0x53, 0x47, 0x31];
/// GCM nonce length, as WebCrypto uses it.
pub const IV_LEN: usize = 12;
/// GCM tag length.
pub const TAG_LEN: usize = 16;
/// AES-256 key length.
pub const KEY_LEN: usize = 32;
/// Length of `MAGIC ‖ IV`, the fixed part of the frame.
pub const HEAD_LEN: usize = 4 + IV_LEN;
/// base64url (no padding) length of a 32-byte key.
pub const KEY_TEXT_LEN: usize = 43;

/// Largest file a blob may unpack to (the shared guard against gzip bombs),
/// compared as `>` like the Dart `_CappedSink`: exactly this many bytes pass.
/// The share host's separate 20 MiB cap applies to the sealed blob, not to the
/// plaintext and not here: it belongs to the uploader
/// (`HostedShareClient.maxBlobBytes`), which checks the sealed length.
pub const MAX_PLAIN_BYTES: usize = 64 * 1024 * 1024;

/// Why a blob could not be opened.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum HostedFormatError {
    /// Shorter than `MAGIC ‖ IV ‖ tag`.
    Short,
    /// Doesn't start with `DSG1`.
    Magic,
    /// Key isn't 32 bytes.
    Key,
    /// Wrong key, or the ciphertext/tag was altered.
    Auth,
    /// The plaintext isn't gzip.
    Gzip,
    /// Unpacks to more than [`MAX_PLAIN_BYTES`].
    TooLarge,
}

impl fmt::Display for HostedFormatError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let reason = match self {
            HostedFormatError::Short => "short",
            HostedFormatError::Magic => "magic",
            HostedFormatError::Key => "key",
            HostedFormatError::Auth => "auth",
            HostedFormatError::Gzip => "gzip",
            HostedFormatError::TooLarge => "too large",
        };
        write!(f, "hosted format: {reason}")
    }
}

impl std::error::Error for HostedFormatError {}

/// Why sealing could not produce a blob. The only cause is an unavailable OS
/// entropy source: compression and encryption of in-memory bytes cannot fail.
///
/// Deliberately fieldless and neutral: it carries no OS error text, so the FFI
/// layer can report "runtime failure" without leaking anything.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum HostedSealError {
    /// The OS CSPRNG failed while drawing a key or IV.
    Entropy,
}

impl fmt::Display for HostedSealError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            HostedSealError::Entropy => f.write_str("hosted seal: entropy unavailable"),
        }
    }
}

impl std::error::Error for HostedSealError {}

/// Set by tests to make [`fill_os_random`] fail without touching the OS.
///
/// Thread-local on purpose: `cargo test` runs tests in parallel threads, and a
/// process-wide flag would make every other test's key/IV draw fail while the
/// injection test holds it.
#[cfg(test)]
std::thread_local! {
    static FORCE_ENTROPY_FAILURE: std::cell::Cell<bool> = std::cell::Cell::new(false);
}

/// Make entropy draws on this thread fail (tests only), so the FFI suite can pin
/// the [`HostedSealError::Entropy`] → `Runtime` mapping without an OS fault.
#[cfg(test)]
pub(crate) fn set_entropy_failure(failure: bool) {
    FORCE_ENTROPY_FAILURE.with(|flag| flag.set(failure));
}

/// Fill `buf` from the OS CSPRNG, reporting failure instead of panicking.
fn fill_os_random(buf: &mut [u8]) -> Result<(), HostedSealError> {
    #[cfg(test)]
    if FORCE_ENTROPY_FAILURE.with(|flag| flag.get()) {
        return Err(HostedSealError::Entropy);
    }
    getrandom::getrandom(buf).map_err(|_| HostedSealError::Entropy)
}

/// A fresh 32-byte key from the OS RNG.
///
/// The FFI entry points take the key as bytes (Dart still owns key creation and
/// the link's `#k=` text), so this helper has no production caller in the Rust
/// crate today; it stays as the documented single way to draw one and is used by
/// the suite.
#[allow(dead_code)]
pub fn new_key() -> Result<[u8; KEY_LEN], HostedSealError> {
    let mut key = [0u8; KEY_LEN];
    fill_os_random(&mut key)?;
    Ok(key)
}

/// A fresh 12-byte IV from the OS RNG.
pub fn new_iv() -> Result<[u8; IV_LEN], HostedSealError> {
    let mut iv = [0u8; IV_LEN];
    fill_os_random(&mut iv)?;
    Ok(iv)
}

/// base64url without padding, as a link's `#k=` carries it.
///
/// The link text stays in Dart (`encodeHostedKey` / `decodeHostedKey`), which
/// also owns the canonical trailing-bits check; these two helpers exist so the
/// key's text form has one authoritative definition and the fixture keys are
/// verified against it.
#[allow(dead_code)]
pub fn encode_key(key: &[u8]) -> String {
    use base64::engine::general_purpose::URL_SAFE_NO_PAD;
    use base64::Engine;
    URL_SAFE_NO_PAD.encode(key)
}

/// The key from a link's `#k=`; `None` unless the text is 43 base64url
/// characters decoding to exactly 32 bytes.
#[allow(dead_code)]
pub fn decode_key(text: &str) -> Option<[u8; KEY_LEN]> {
    use base64::engine::general_purpose::URL_SAFE_NO_PAD;
    use base64::Engine;
    if text.len() != KEY_TEXT_LEN {
        return None;
    }
    // UrlSafe alphabet only: reject anything with `+`, `/`, `=` or else.
    if !text
        .bytes()
        .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
    {
        return None;
    }
    let bytes = URL_SAFE_NO_PAD.decode(text).ok()?;
    bytes.try_into().ok()
}

/// `Aes256Gcm` for a 32-byte key. The array type makes the length check
/// unreachable, so this is total rather than fallible.
fn make_cipher(key: &[u8; KEY_LEN]) -> Aes256Gcm {
    Aes256Gcm::new_from_slice(key).expect("a 32-byte key is always valid")
}

/// The `Nonce` type `Aes256Gcm` takes: the 12-byte IV as a `hybrid_array`.
type Nonce12 = Nonce<U12>;

/// A borrowed nonce from a fixed-length IV. `[u8; IV_LEN]` and the array type
/// behind `U12` are the same thing, so this conversion cannot fail.
fn nonce_from_iv(iv: &[u8; IV_LEN]) -> &Nonce12 {
    iv.into()
}

/// AES-256-GCM of `plain` under `key`/`iv`, framed as a blob: the format's
/// definition. [`seal_with_iv`] builds on it, and the suite pins WebCrypto's
/// bytes against it.
///
/// Key and IV lengths are fixed by their array types, so — unlike the Dart
/// `sealHostedRaw`, which throws `ArgumentError` — there is nothing to check
/// and no panic path: a wrong-length key or IV cannot reach this function.
pub fn seal_raw(plain: &[u8], key: &[u8; KEY_LEN], iv: &[u8; IV_LEN]) -> Vec<u8> {
    let cipher = make_cipher(key);
    let nonce = nonce_from_iv(iv);
    let ciphertext = cipher
        .encrypt(nonce, Payload { msg: plain, aad: &[] })
        .expect("AES-GCM seal cannot fail");
    let mut blob = Vec::with_capacity(HEAD_LEN + ciphertext.len());
    blob.extend_from_slice(&MAGIC);
    blob.extend_from_slice(iv);
    blob.extend_from_slice(&ciphertext); // tag is the last TAG_LEN bytes
    blob
}

/// The gzipped plaintext inside `blob` (authenticate, but do not decompress).
pub fn open_raw(blob: &[u8], key: &[u8]) -> Result<Vec<u8>, HostedFormatError> {
    if blob.len() < HEAD_LEN + TAG_LEN {
        return Err(HostedFormatError::Short);
    }
    if !blob.starts_with(&MAGIC[..]) {
        return Err(HostedFormatError::Magic);
    }
    let key: &[u8; KEY_LEN] = key.try_into().map_err(|_| HostedFormatError::Key)?;
    let cipher = make_cipher(key);
    // The frame length was checked above, so this slice is exactly `IV_LEN`
    // bytes; `TryFrom` re-checks it rather than reinterpreting blindly.
    let iv_bytes: &[u8] = &blob[MAGIC.len()..HEAD_LEN];
    let iv: &[u8; IV_LEN] = iv_bytes.try_into().map_err(|_| HostedFormatError::Short)?;
    let nonce = nonce_from_iv(iv);
    // `aes-gcm` expects ciphertext ‖ tag, which is exactly this slice.
    cipher
        .decrypt(nonce, Payload { msg: &blob[HEAD_LEN..], aad: &[] })
        .map_err(|_| HostedFormatError::Auth)
}

/// gzip, then encrypt with a fresh random IV: what goes to the share host.
pub fn seal(file: &[u8], key: &[u8; KEY_LEN]) -> Result<Vec<u8>, HostedSealError> {
    let iv = new_iv()?;
    Ok(seal_with_iv(file, key, &iv))
}

/// [`seal`] with the IV supplied. Only tests pin it; a repeated IV under the
/// same key breaks GCM, so production callers use [`seal`].
pub fn seal_with_iv(file: &[u8], key: &[u8; KEY_LEN], iv: &[u8; IV_LEN]) -> Vec<u8> {
    use flate2::write::GzEncoder;
    use flate2::Compression;
    use std::io::Write;

    let mut encoder = GzEncoder::new(Vec::new(), Compression::default());
    encoder.write_all(file).expect("in-memory gzip cannot fail");
    let packed = encoder.finish().expect("in-memory gzip cannot fail");
    seal_raw(&packed, key, iv)
}

/// The file bytes inside `blob` (decrypt, then gunzip), capped at
/// [`MAX_PLAIN_BYTES`].
pub fn open(blob: &[u8], key: &[u8]) -> Result<Vec<u8>, HostedFormatError> {
    let packed = open_raw(blob, key)?;
    // Only decompress after the tag verified: nothing attacker-chosen reaches
    // the inflater unauthenticated.
    //
    // `MultiGzDecoder`, not `GzDecoder`: the Dart writer concatenates one member
    // per chunk, and `GzDecoder` would stop after the first one and silently
    // drop the rest. Multi-member output is valid, so all members are decoded
    // and appended to the same cap; trailing bytes that are not a gzip header
    // surface as an inflate error and stay `Gzip`.
    let mut out = Vec::new();
    let mut decoder = MultiGzDecoder::new(packed.as_slice());
    let mut buf = [0u8; 64 * 1024];
    loop {
        let read = match decoder.read(&mut buf) {
            Ok(0) => break,
            Ok(n) => n,
            Err(_) => return Err(HostedFormatError::Gzip),
        };
        if out.len() + read > MAX_PLAIN_BYTES {
            return Err(HostedFormatError::TooLarge);
        }
        out.extend_from_slice(&buf[..read]);
    }
    Ok(out)
}

// The suite below covers the DSG1 seal format, mirroring
// `app/test/share_hosted/hosted_crypto_test.dart`.
//
// The fixtures (`webcrypto_vectors.json`) are produced by node's
// `crypto.subtle` (`fixtures/make_vectors.mjs` in the Flutter repo) and are the
// same bytes the web viewer decrypts, so passing them proves wire
// compatibility, not merely self-round-trip.
#[cfg(test)]
mod tests {
    use super::{
        decode_key, encode_key, new_iv, new_key, open, open_raw, seal, seal_raw, seal_with_iv,
        HostedFormatError, HostedSealError, FORCE_ENTROPY_FAILURE, IV_LEN, KEY_LEN, MAGIC,
        MAX_PLAIN_BYTES, TAG_LEN,
    };

    const VECTORS: &str = include_str!("../../test/share_hosted/fixtures/webcrypto_vectors.json");

    /// The real OS RNG, for tests that only need some key. The failure path has
    /// its own test below and never reaches this helper.
    fn fresh_key() -> [u8; KEY_LEN] {
        new_key().expect("os rng")
    }

    fn b64_std(text: &str) -> Vec<u8> {
        use base64::engine::general_purpose::STANDARD;
        use base64::Engine;
        STANDARD.decode(text).expect("fixture base64")
    }

    fn fixture_vectors() -> Vec<serde_json::Value> {
        let json: serde_json::Value = serde_json::from_str(VECTORS).expect("vectors json");
        json["vectors"]
            .as_array()
            .expect("vectors array")
            .iter()
            .cloned()
            .collect()
    }

    fn field<'a>(v: &'a serde_json::Value, key: &str) -> &'a str {
        v[key].as_str().unwrap_or_else(|| panic!("missing {key}"))
    }

    #[test]
    fn webcrypto_interop_seals_the_same_bytes_and_opens() {
        let vectors = fixture_vectors();
        assert_eq!(vectors.len(), 3, "empty, short, conversation");
        for v in &vectors {
            let name = field(v, "name");
            let key = decode_key(field(v, "key")).unwrap_or_else(|| panic!("{name}: key"));
            let iv = b64_std(field(v, "iv"));
            assert_eq!(iv.len(), IV_LEN, "{name}: iv length");
            let iv: [u8; IV_LEN] = iv.try_into().expect("iv length checked");
            let packed = b64_std(field(v, "gzip"));
            let blob = b64_std(field(v, "blob"));
            let text = field(v, "text");

            let sealed = seal_raw(&packed, &key, &iv);
            assert_eq!(sealed, blob, "{name}: sealed bytes differ from WebCrypto");

            assert_eq!(open(&blob, &key).expect("opens"), text.as_bytes(), "{name}");
            // The raw layer stops before decompression.
            assert_eq!(open_raw(&blob, &key).expect("opens raw"), packed, "{name}");
        }
    }

    #[test]
    fn round_trip_with_a_fresh_iv_each_time() {
        let key = fresh_key();
        let file = r#"{"dshgo":2,"kind":"conversation","name":"测试"}"#.as_bytes();
        let a = seal(file, &key).expect("seal");
        let b = seal(file, &key).expect("seal");
        assert_eq!(&a[..MAGIC.len()], &MAGIC[..]);
        assert_ne!(&a[4..16], &b[4..16], "IV must not repeat");
        assert_eq!(open(&a, &key).unwrap(), file);
        assert_eq!(open(&b, &key).unwrap(), file);
    }

    #[test]
    fn pinned_iv_is_deterministic() {
        let key = fresh_key();
        let iv = [7u8; IV_LEN];
        let a = seal_with_iv(b"same", &key, &iv);
        let b = seal_with_iv(b"same", &key, &iv);
        assert_eq!(a, b, "a pinned IV must be deterministic");
        assert_ne!(new_iv().expect("iv"), new_iv().expect("iv"));
    }

    #[test]
    fn refuses_wrong_key_tampering_and_foreign_bytes() {
        let key = fresh_key();
        let blob = seal(b"secret", &key).expect("seal");

        assert_eq!(open(&blob, &fresh_key()), Err(HostedFormatError::Auth));

        let mut tampered = blob.clone();
        tampered[20] ^= 1;
        assert_eq!(open(&tampered, &key), Err(HostedFormatError::Auth));

        let mut foreign = blob.clone();
        foreign[0] = b'{';
        assert_eq!(open(&foreign, &key), Err(HostedFormatError::Magic));

        // MAGIC ‖ IV ‖ tag is the shortest well-formed frame; the Dart test uses a
        // 20-byte blob for the same reason (20 < 32).
        assert_eq!(open(&vec![0u8; 20], &key), Err(HostedFormatError::Short));
        assert_eq!(&blob[..MAGIC.len()], &MAGIC[..]);

        assert_eq!(open(&blob, &[0u8; KEY_LEN - 16]), Err(HostedFormatError::Key));
        assert_eq!(open(&blob, &[]), Err(HostedFormatError::Key));
    }

    #[test]
    fn empty_file_round_trips_and_the_bare_minimum_frame_fails_auth() {
        let key = fresh_key();
        // A gzip member for empty input is ~20 bytes, so an "empty" blob sits just
        // above the absolute minimum frame; check both ends of the length check.
        let blob = seal(b"", &key).expect("seal");
        assert!(blob.len() > 4 + IV_LEN + TAG_LEN);
        assert!(open(&blob, &key).expect("empty file opens").is_empty());

        // The minimum frame itself authenticates nothing and cannot open.
        let mut min = Vec::new();
        min.extend_from_slice(b"DSG1");
        min.extend_from_slice(&[0u8; IV_LEN]);
        min.extend_from_slice(&[0u8; TAG_LEN]);
        assert_eq!(open(&min, &key), Err(HostedFormatError::Auth));
    }

    #[test]
    fn a_frame_one_byte_under_the_minimum_is_short() {
        let key = fresh_key();
        let short = vec![0u8; 4 + IV_LEN + TAG_LEN - 1];
        assert_eq!(open(&short, &key), Err(HostedFormatError::Short));
        // Even a correctly-magic short frame is rejected on length first, matching
        // the Dart side's check order (length, then magic).
        let mut short_magic = b"DSG1".to_vec();
        short_magic.resize(4 + IV_LEN + TAG_LEN - 1, 0);
        assert_eq!(open(&short_magic, &key), Err(HostedFormatError::Short));
    }

    #[test]
    fn a_gzip_bomb_stops_at_the_cap() {
        let key = fresh_key();
        let iv = [0u8; IV_LEN];
        // 65 MiB of zeros gzips to a few tens of KiB.
        let bomb = {
            use flate2::write::GzEncoder;
            use flate2::Compression;
            use std::io::Write;
            let mut enc = GzEncoder::new(Vec::new(), Compression::default());
            let zeros = vec![0u8; 64 * 1024];
            for _ in 0..(MAX_PLAIN_BYTES / zeros.len() + 16) {
                enc.write_all(&zeros).unwrap();
            }
            enc.finish().unwrap()
        };
        assert!(bomb.len() < 1024 * 1024, "bomb should compress small");
        let blob = seal_raw(&bomb, &key, &iv);

        // Authenticated, so the raw layer succeeds; only inflating is capped.
        assert_eq!(open_raw(&blob, &key).unwrap(), bomb);
        assert_eq!(open(&blob, &key), Err(HostedFormatError::TooLarge));
    }

    #[test]
    fn exactly_at_the_cap_is_allowed() {
        let key = fresh_key();
        let bomblike = {
            use flate2::write::GzEncoder;
            use flate2::Compression;
            use std::io::Write;
            let mut enc = GzEncoder::new(Vec::new(), Compression::default());
            let zeros = vec![0u8; 64 * 1024];
            let mut left = MAX_PLAIN_BYTES;
            while left > 0 {
                let n = left.min(zeros.len());
                enc.write_all(&zeros[..n]).unwrap();
                left -= n;
            }
            enc.finish().unwrap()
        };
        let blob = seal_raw(&bomblike, &key, &[1u8; IV_LEN]);
        let out = open(&blob, &key).expect("exactly MAX_PLAIN_BYTES must pass");
        assert_eq!(out.len(), MAX_PLAIN_BYTES);
    }

    #[test]
    fn non_gzip_payload_is_reported_as_gzip() {
        let key = fresh_key();
        let blob = seal_raw(b"definitely not gzip", &key, &[2u8; IV_LEN]);
        assert_eq!(open(&blob, &key), Err(HostedFormatError::Gzip));
    }

    // Authentication runs before inflation. This frame's payload is not gzip and
    // its tag was altered: it must report `Auth`, not `Gzip`. If the inflater ran
    // first, this frame would report the payload problem instead, and an attacker
    // could probe unauthenticated bytes.
    #[test]
    fn authentication_is_checked_before_decompression() {
        let key = [0x2au8; KEY_LEN];
        let mut blob = seal_raw(b"definitely not gzip", &key, &[3u8; IV_LEN]);
        let last = blob.len() - 1;
        blob[last] ^= 1;
        assert_eq!(open(&blob, &key), Err(HostedFormatError::Auth));
    }

    #[test]
    fn keys_are_32_bytes_as_43_base64url_characters() {
        let key = fresh_key();
        let text = encode_key(&key);
        assert_eq!(text.len(), 43);
        assert!(text.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_'));
        assert_eq!(decode_key(&text), Some(key));

        assert_eq!(decode_key(&format!("{text}A")), None, "too long");
        assert_eq!(decode_key(&text[..42]), None, "too short");
        assert_eq!(decode_key(""), None);
        let plus = format!("+{}", &text[1..]);
        assert_eq!(decode_key(&plus), None, "standard base64 alphabet");
        let slash = format!("/{}", &text[1..]);
        assert_eq!(decode_key(&slash), None, "standard base64 alphabet");
        let padded = format!("{text}=");
        assert_eq!(decode_key(&padded), None, "padding must not be accepted");
        // 43 characters, but not all from the URL-safe alphabet.
        assert_eq!(decode_key(&"!".repeat(43)), None);
    }

    #[test]
    fn fixture_keys_round_trip_through_text() {
        for v in fixture_vectors() {
            let text = field(&v, "key");
            let key = decode_key(text).expect("fixture key decodes");
            assert_eq!(encode_key(&key), text);
        }
    }

    fn gzip_member(data: &[u8]) -> Vec<u8> {
        use flate2::write::GzEncoder;
        use flate2::Compression;
        use std::io::Write;
        let mut enc = GzEncoder::new(Vec::new(), Compression::default());
        enc.write_all(data).expect("in-memory gzip cannot fail");
        enc.finish().expect("in-memory gzip cannot fail")
    }

    // The Dart writer emits one gzip member per chunk and concatenates them, so a
    // blob can legitimately hold several members whose plaintext is the join. The
    // read side must decode every member, not just the first.
    #[test]
    fn concatenated_gzip_members_are_joined() {
        let key = [0x2au8; KEY_LEN];
        let iv = [0x5cu8; IV_LEN];
        let mut packed = gzip_member(b"first ");
        packed.extend_from_slice(&gzip_member(b"second"));
        let blob = seal_raw(&packed, &key, &iv);
        assert_eq!(open(&blob, &key).expect("all members decode"), &b"first second"[..]);
    }

    // Trailing bytes that are not a gzip member are rejected: the Dart side also
    // reports `reason=gzip` rather than ignoring what follows the last member.
    #[test]
    fn trailing_text_after_the_last_member_is_rejected() {
        let key = [0x2au8; KEY_LEN];
        let iv = [0x5cu8; IV_LEN];
        let mut packed = gzip_member(b"ok");
        packed.extend_from_slice(b"trailing text");
        let blob = seal_raw(&packed, &key, &iv);
        assert_eq!(open(&blob, &key), Err(HostedFormatError::Gzip));
    }

    // Short zero padding is not a member either: it is too short to be a gzip
    // header, so inflating reports an error instead of stopping early.
    #[test]
    fn trailing_zero_padding_is_rejected() {
        let key = [0x2au8; KEY_LEN];
        let iv = [0x5cu8; IV_LEN];
        let mut packed = gzip_member(b"ok");
        packed.extend_from_slice(&[0u8; 4]);
        let blob = seal_raw(&packed, &key, &iv);
        assert_eq!(open(&blob, &key), Err(HostedFormatError::Gzip));
    }

    // 43 base64url characters carry the 32-byte key. The last character only uses
    // its top 4 bits, so a non-zero value in the low 2 padding bits is not a
    // canonical encoding and must not decode.
    #[test]
    fn non_zero_padding_bits_in_the_last_key_character_are_rejected() {
        const ALPHABET: &[u8] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
        let text = encode_key(&[7u8; KEY_LEN]);
        assert_eq!(text.len(), 43);
        let last = *text.as_bytes().last().expect("non-empty");
        let index = ALPHABET
            .iter()
            .position(|&b| b == last)
            .expect("url-safe character");
        assert_eq!(index & 0b11, 0, "a 32-byte key ends in two zero padding bits");

        let mut mutated = text.into_bytes();
        *mutated.last_mut().expect("non-empty") = ALPHABET[index | 1];
        let mutated = String::from_utf8(mutated).expect("ascii");
        assert_eq!(mutated.len(), 43);
        assert!(mutated
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_'));
        assert_eq!(decode_key(&mutated), None, "non-zero padding bits");
    }

    // An unavailable entropy source is an ordinary failure, not a panic. The
    // injection is thread-local, so it cannot disturb the parallel tests that
    // draw real keys. Sealing a file whose key the caller already holds must fail
    // the same way, because a fresh IV is still required.
    #[test]
    fn entropy_failure_is_reported_not_panicked() {
        let key = fresh_key();
        FORCE_ENTROPY_FAILURE.with(|flag| flag.set(true));

        let key_result = new_key();
        let iv_result = new_iv();
        let seal_result = seal(b"payload", &key);

        FORCE_ENTROPY_FAILURE.with(|flag| flag.set(false));

        assert_eq!(key_result, Err(HostedSealError::Entropy));
        assert_eq!(iv_result, Err(HostedSealError::Entropy));
        assert_eq!(seal_result, Err(HostedSealError::Entropy));
        assert!(!HostedSealError::Entropy.to_string().is_empty());
    }

    // After the injection is cleared, drawing entropy works again: the flag is
    // not a one-way trip that would leave the module broken for the process.
    #[test]
    fn entropy_recovers_after_the_injection_is_cleared() {
        FORCE_ENTROPY_FAILURE.with(|flag| flag.set(true));
        assert_eq!(new_iv(), Err(HostedSealError::Entropy));
        FORCE_ENTROPY_FAILURE.with(|flag| flag.set(false));
        assert!(new_iv().is_ok());
    }
}
