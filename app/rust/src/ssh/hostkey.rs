//! Host-key helpers: algorithm names, fingerprints and verification.
//!
//! `puressh` keeps `host_key_verify_by_name` crate-private, so the dispatch is
//! repeated here over the public verifier types. The set is the one the client
//! can actually negotiate with the algorithms this crate advertises; anything
//! else (certificates, FIDO keys, SHA-1 `ssh-rsa`) is refused explicitly
//! instead of being silently accepted by a permissive fallback.

use puressh::hazmat::format::Reader;
use puressh::hostkey::{
    EcdsaP256HostKey, EcdsaP384HostKey, EcdsaP521HostKey, Ed25519HostKey, HostKeyVerify,
    MlDsa44Ed25519HostKey, RsaSha2_256HostKey, RsaSha2_512HostKey,
};

/// Algorithm name carried in a public-key blob (`string` key-type prefix).
pub(crate) fn algorithm_name(blob: &[u8]) -> Option<&str> {
    if blob.len() < 4 {
        return None;
    }
    let len = u32::from_be_bytes([blob[0], blob[1], blob[2], blob[3]]) as usize;
    let start = 4usize;
    let end = start.checked_add(len)?;
    if end > blob.len() {
        return None;
    }
    std::str::from_utf8(&blob[start..end]).ok()
}

/// `SHA256:<base64>` fingerprint, without `=` padding.
pub(crate) fn fingerprint(blob: &[u8]) -> String {
    puressh::client::host_key_fingerprint(blob)
}

/// Extract `K_S` from a `SSH_MSG_KEX_ECDH_REPLY` payload.
///
/// Layout: `byte msg`, `string server_host_key`, `mpint e`, `string signature`.
/// The reply type may be 31 (`ECDH_REPLY`) or 33 (`DH_GEX_REPLY`); both start
/// with the host key right after the message byte.
pub(crate) fn key_blob_from_kex_reply(reply: &[u8]) -> puressh::Result<&[u8]> {
    let mut reader = Reader::new(reply);
    let _msg = reader.read_u8()?;
    reader.read_string()
}

/// Build a verifier for the negotiated host-key algorithm.
///
/// `name` is the *negotiated* algorithm (`Negotiated::host_key`), not the blob
/// key-type: `rsa-sha2-256` signatures carry an `ssh-rsa` blob.
pub(crate) fn verify_by_name(name: &str, blob: &[u8]) -> puressh::Result<Box<dyn HostKeyVerify>> {
    let verifier: Box<dyn HostKeyVerify> = match name {
        "ssh-ed25519" => Box::new(Ed25519HostKey::from_public_blob(blob)?),
        "ssh-mldsa44-ed25519" => Box::new(MlDsa44Ed25519HostKey::from_public_blob(blob)?),
        "ecdsa-sha2-nistp256" => Box::new(EcdsaP256HostKey::from_public_blob(blob)?),
        "ecdsa-sha2-nistp384" => Box::new(EcdsaP384HostKey::from_public_blob(blob)?),
        "ecdsa-sha2-nistp521" => Box::new(EcdsaP521HostKey::from_public_blob(blob)?),
        "rsa-sha2-256" => Box::new(RsaSha2_256HostKey::from_public_blob(blob)?),
        "rsa-sha2-512" => Box::new(RsaSha2_512HostKey::from_public_blob(blob)?),
        "ssh-rsa" => {
            return Err(puressh::Error::Unsupported(
                "ssh-rsa (SHA-1) host keys are not accepted",
            ))
        }
        _ => {
            return Err(puressh::Error::Unsupported(
                "unsupported host-key algorithm",
            ))
        }
    };
    Ok(verifier)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ed25519_blob() -> Vec<u8> {
        let mut blob = Vec::new();
        blob.extend_from_slice(&11u32.to_be_bytes());
        blob.extend_from_slice(b"ssh-ed25519");
        blob.extend_from_slice(&0u32.to_be_bytes());
        blob
    }

    #[test]
    fn reads_the_algorithm_name() {
        assert_eq!(algorithm_name(&ed25519_blob()), Some("ssh-ed25519"));
    }

    #[test]
    fn truncated_blobs_have_no_name() {
        assert_eq!(algorithm_name(&[]), None);
        assert_eq!(algorithm_name(&[0, 0, 0, 40, b's']), None);
    }

    #[test]
    fn non_utf8_names_have_no_name() {
        let blob = [0u8, 0, 0, 1, 0xff];
        assert_eq!(algorithm_name(&blob), None);
    }

    #[test]
    fn fingerprints_have_the_sha256_prefix_and_no_padding() {
        let value = fingerprint(&ed25519_blob());
        assert!(value.starts_with("SHA256:"), "{value}");
        assert!(!value.contains('='), "{value}");
    }

    #[test]
    fn unknown_algorithms_are_refused() {
        let err = match verify_by_name("ssh-dss", &ed25519_blob()) {
            Ok(_) => panic!("ssh-dss must be refused"),
            Err(error) => error,
        };
        assert!(matches!(err, puressh::Error::Unsupported(_)), "{err:?}");
    }

    #[test]
    fn sha1_rsa_is_refused() {
        let err = match verify_by_name("ssh-rsa", &ed25519_blob()) {
            Ok(_) => panic!("ssh-rsa must be refused"),
            Err(error) => error,
        };
        assert!(matches!(err, puressh::Error::Unsupported(_)), "{err:?}");
    }

    #[test]
    fn kex_reply_yields_the_host_key_blob() {
        let key = ed25519_blob();
        let mut reply = vec![31u8];
        reply.extend_from_slice(&(key.len() as u32).to_be_bytes());
        reply.extend_from_slice(&key);
        assert_eq!(key_blob_from_kex_reply(&reply).unwrap(), key.as_slice());
    }
}
