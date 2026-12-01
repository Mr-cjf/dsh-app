//! The FFI surface of the share-code wire codec (`crate::share_code`).
//!
//! Only bytes cross the boundary. Dart keeps everything the wire codec does not
//! own: the JSON body (`jsonEncode`), the `kind` check, the `.dshgo`/Gist
//! envelope, the `maxInlineLinkChars` URL threshold and the user-facing
//! messages. In particular Dart trims first (its `String.trim()` also strips
//! `U+FEFF`, Rust's does not), so [`share_code_decode`] takes an
//! already-trimmed string and never trims.
//!
//! [`share_code_decode`] reports failure as the exact `ShareDecodeException`
//! reason string rather than throwing, so Dart can rebuild its own exception
//! without depending on any exception's `toString()` text.

use crate::share_code::{self, Limits};

/// The outcome of [`share_code_decode`]: exactly one field is set.
pub struct ShareDecodeOutput {
    /// The checked JSON bytes: inflated and checksum-verified, not yet parsed.
    pub body: Option<Vec<u8>>,
    /// A `ShareDecodeException` reason, byte-identical to Dart's:
    /// `"empty or too long"`, `"no checksum"`, `"not base64url"`,
    /// `"body too large"`, `"not deflate"`, `"checksum mismatch"`.
    pub error: Option<String>,
}

/// `<data>.<sum>` for already-serialized JSON bytes.
///
/// Dart hands over the exact bytes it will also checksum, so no re-serialization
/// here can change key order or the checksum.
pub fn share_code_encode(body: Vec<u8>) -> String {
    share_code::encode(&body)
}

/// Decode an already-trimmed share code into its checked JSON bytes.
///
/// `conversation` selects the existing conversation limits (16 MiB body /
/// 6 Mi characters) instead of the share limits (1 MiB / 1 Mi characters).
/// Those are the only two settings the app uses; nothing here can widen them.
pub fn share_code_decode(code: String, conversation: bool) -> ShareDecodeOutput {
    let limits = if conversation {
        Limits::CONVERSATION
    } else {
        Limits::SHARE
    };
    match share_code::decode_with(&code, limits) {
        Ok(body) => ShareDecodeOutput {
            body: Some(body),
            error: None,
        },
        Err(e) => ShareDecodeOutput {
            body: None,
            error: Some(e.reason().to_owned()),
        },
    }
}
