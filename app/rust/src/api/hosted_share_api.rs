//! The FFI surface of the hosted-share sealed blob format
//! (`crate::hosted_share`), a byte-for-byte port of
//! `app/lib/share_hosted/hosted_crypto.dart`.
//!
//! ```text
//! blob = "DSG1" ‖ IV (12) ‖ AES-256-GCM(gzip(file), no AAD) ‖ tag (16)
//! ```
//!
//! Only bytes cross the boundary. Dart keeps everything this layer does not own:
//! the link's `#k=` text (the 43-character base64url form, including its
//! canonical trailing-bits check), the 20 MiB sealed-blob upload cap
//! (`HostedShareClient.maxBlobBytes`), HTTP transport, and every user-facing
//! message. Because the key arrives here as raw bytes, the base64url *text*
//! check stays in Dart; this layer only enforces the 32-byte length.
//!
//! # Asynchronous by default, on purpose
//!
//! Neither function is `#[frb(sync)]`, so flutter_rust_bridge runs each on its
//! worker pool and Dart awaits a `Future`. Sealing and opening a multi-megabyte
//! conversation must not block the UI isolate.
//!
//! # Error contract (why nothing here throws)
//!
//! Failures come back as [`HostedShareFailure`] in [`HostedShareOutput`], the
//! same shape `backup_store_api` and `share_code_api` use, so no `toString()` of
//! a Rust error, no key, no plaintext and no OS/crypto message can reach a log or
//! a dialog. The variant alone is the contract; Dart supplies the text.
//!
//! [`HostedShareFailure::Authentication`] is deliberately separate from
//! [`HostedShareFailure::Format`]: a wrong key or altered tag is the normal
//! "this link is broken / not for you" case, while `Format` covers bytes that are
//! not a DSG1 frame at all, an unusable key length, a non-gzip payload, or a
//! plaintext over the 64 MiB decompression cap. Both map to the same user-facing
//! error in Dart; the split is for diagnostics.
//!
//! [`HostedShareFailure::Runtime`] is the neutral "this device could not do it"
//! failure: today that is only an unavailable OS entropy source while drawing an
//! IV. It carries no detail on purpose.

use crate::hosted_share::{self, HostedFormatError, KEY_LEN};

/// Why a hosted-share call failed. Fieldless: the payload of the Rust error never
/// crosses the boundary.
pub enum HostedShareFailure {
    /// Not a DSG1 frame (short, wrong magic), the key was not 32 bytes, the
    /// payload was not gzip, or the plaintext exceeded the 64 MiB cap.
    Format,
    /// AES-GCM tag verification failed: wrong key, or the bytes were altered.
    Authentication,
    /// A neutral runtime failure (unavailable OS entropy). Nothing to act on but
    /// retry or report; no key or plaintext detail is attached.
    Runtime,
}

/// The outcome of a seal or open call: exactly one field is set.
pub struct HostedShareOutput {
    /// The result bytes: the sealed blob from a seal, the file from an open.
    pub data: Option<Vec<u8>>,
    /// Why the call failed; `None` on success.
    pub failure: Option<HostedShareFailure>,
}

/// Map a format error to its boundary variant. Both `Key` (wrong length) and
/// `Auth` are possible here; `Key` is a format problem, not an authentication
/// verdict, so it stays `Format`.
fn failure_of(error: HostedFormatError) -> HostedShareFailure {
    match error {
        HostedFormatError::Auth => HostedShareFailure::Authentication,
        HostedFormatError::Short
        | HostedFormatError::Magic
        | HostedFormatError::Key
        | HostedFormatError::Gzip
        | HostedFormatError::TooLarge => HostedShareFailure::Format,
    }
}

fn success(data: Vec<u8>) -> HostedShareOutput {
    HostedShareOutput {
        data: Some(data),
        failure: None,
    }
}

fn failed(failure: HostedShareFailure) -> HostedShareOutput {
    HostedShareOutput {
        data: None,
        failure: Some(failure),
    }
}

/// gzip `file`, then seal it under `key` (32 bytes) with a fresh random IV.
///
/// `data` is the DSG1 blob to upload. A key that is not 32 bytes is
/// [`HostedShareFailure::Format`]; an unavailable OS entropy source is
/// [`HostedShareFailure::Runtime`].
pub fn hosted_share_seal(file: Vec<u8>, key: Vec<u8>) -> HostedShareOutput {
    let key: &[u8; KEY_LEN] = match key.as_slice().try_into() {
        Ok(key) => key,
        Err(_) => return failed(HostedShareFailure::Format),
    };
    match hosted_share::seal(&file, key) {
        Ok(blob) => success(blob),
        Err(_) => failed(HostedShareFailure::Runtime),
    }
}

/// Authenticate `blob`, then gunzip it, capped at 64 MiB of plaintext.
///
/// `data` is the original file bytes. Authentication runs before any
/// decompression, so attacker-chosen bytes never reach the inflater; multiple
/// gzip members are joined, and trailing bytes that are not a gzip member are
/// rejected as [`HostedShareFailure::Format`].
pub fn hosted_share_open(blob: Vec<u8>, key: Vec<u8>) -> HostedShareOutput {
    match hosted_share::open(&blob, &key) {
        Ok(file) => success(file),
        Err(error) => failed(failure_of(error)),
    }
}

// The mapping above is the whole point of this file, so it is pinned here: each
// Rust error variant must land on the documented boundary variant, and no
// success may carry a failure (or the reverse).
#[cfg(test)]
mod tests {
    use super::{hosted_share_open, hosted_share_seal, HostedShareFailure, HostedShareOutput};
    use crate::hosted_share::{self, IV_LEN, KEY_LEN};

    fn key() -> Vec<u8> {
        vec![0x11u8; KEY_LEN]
    }

    fn expect_data(output: HostedShareOutput) -> Vec<u8> {
        assert!(output.failure.is_none(), "unexpected failure");
        output.data.expect("data on success")
    }

    fn expect_failure(output: HostedShareOutput) -> HostedShareFailure {
        assert!(output.data.is_none(), "no data on failure");
        output.failure.expect("failure")
    }

    #[test]
    fn seal_then_open_returns_the_file() {
        let file = b"round trip through the boundary".to_vec();
        let blob = expect_data(hosted_share_seal(file.clone(), key()));
        assert_eq!(expect_data(hosted_share_open(blob, key())), file);
    }

    #[test]
    fn a_key_that_is_not_32_bytes_is_a_format_failure() {
        let short = expect_failure(hosted_share_seal(b"x".to_vec(), vec![0u8; KEY_LEN - 1]));
        assert!(matches!(short, HostedShareFailure::Format));
        let blob = expect_data(hosted_share_seal(b"x".to_vec(), key()));
        let opened = expect_failure(hosted_share_open(blob, vec![0u8; KEY_LEN + 1]));
        assert!(matches!(opened, HostedShareFailure::Format));
    }

    #[test]
    fn a_wrong_key_or_a_bad_tag_is_authentication() {
        let blob = expect_data(hosted_share_seal(b"secret".to_vec(), key()));
        let wrong = expect_failure(hosted_share_open(blob.clone(), vec![0x22u8; KEY_LEN]));
        assert!(matches!(wrong, HostedShareFailure::Authentication));

        let mut tampered = blob;
        let last = tampered.len() - 1;
        tampered[last] ^= 1;
        let altered = expect_failure(hosted_share_open(tampered, key()));
        assert!(matches!(altered, HostedShareFailure::Authentication));
    }

    #[test]
    fn a_non_dsg1_frame_is_a_format_failure() {
        let mut blob = expect_data(hosted_share_seal(b"x".to_vec(), key()));
        blob[0] = b'{';
        assert!(matches!(
            expect_failure(hosted_share_open(blob, key())),
            HostedShareFailure::Format
        ));
        assert!(matches!(
            expect_failure(hosted_share_open(vec![0u8; 8], key())),
            HostedShareFailure::Format
        ));
    }

    // A payload that authenticates but is not gzip, and one over the cap, are
    // both `Format`: they are about the bytes, not about the key.
    #[test]
    fn a_non_gzip_payload_is_a_format_failure() {
        let blob = hosted_share::seal_raw(b"not gzip", &[0x11u8; KEY_LEN], &[0x33u8; IV_LEN]);
        assert!(matches!(
            expect_failure(hosted_share_open(blob, key())),
            HostedShareFailure::Format
        ));
    }

    // The whole table, including the cap and key-length variants that a crafted
    // frame would otherwise need to exercise through the entry points.
    #[test]
    fn every_format_problem_is_a_format_failure() {
        use crate::hosted_share::HostedFormatError;
        for error in [
            HostedFormatError::Short,
            HostedFormatError::Magic,
            HostedFormatError::Key,
            HostedFormatError::Gzip,
            HostedFormatError::TooLarge,
        ] {
            assert!(matches!(super::failure_of(error), HostedShareFailure::Format));
        }
        assert!(matches!(
            super::failure_of(HostedFormatError::Auth),
            HostedShareFailure::Authentication
        ));
    }

    // An unavailable entropy source is an ordinary typed failure, not a panic and
    // not a string: the module's test-only hook makes the IV draw fail.
    #[test]
    fn an_unavailable_entropy_source_is_a_runtime_failure() {
        crate::hosted_share::set_entropy_failure(true);
        let sealed = hosted_share_seal(b"secret".to_vec(), key());
        crate::hosted_share::set_entropy_failure(false);

        assert!(sealed.data.is_none());
        assert!(matches!(sealed.failure, Some(HostedShareFailure::Runtime)));
    }
}
