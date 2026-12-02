//! Host-key wire decoding.

/// The algorithm name from an SSH host-key blob (its first wire string).
pub(crate) fn algorithm_name(blob: &[u8]) -> Option<&str> {
    let length = blob.get(..4)?;
    let length = u32::from_be_bytes([length[0], length[1], length[2], length[3]]);
    let end = 4usize.checked_add(length as usize)?;
    std::str::from_utf8(blob.get(4..end)?).ok()
}

/// `SHA256:<unpadded base64>` fingerprint of an SSH host-key blob.
pub(crate) fn fingerprint(blob: &[u8]) -> String {
    puressh::client::host_key_fingerprint(blob)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ssh_string(value: &[u8]) -> Vec<u8> {
        let mut out = (value.len() as u32).to_be_bytes().to_vec();
        out.extend_from_slice(value);
        out
    }

    #[test]
    fn reads_the_leading_algorithm_name() {
        let blob = ssh_string(b"ssh-ed25519");
        assert_eq!(algorithm_name(&blob), Some("ssh-ed25519"));
    }

    #[test]
    fn rejects_truncated_or_non_utf8_blobs() {
        assert_eq!(algorithm_name(&[0, 0, 0]), None);
        assert_eq!(algorithm_name(&[0, 0, 0, 4, b'a']), None);
        assert_eq!(algorithm_name(&[0, 0, 0, 2, 0xff, 0xfe]), None);
    }

    #[test]
    fn fingerprint_keeps_the_ssh_format() {
        let fingerprint = fingerprint(&ssh_string(b"ssh-ed25519"));
        assert!(fingerprint.starts_with("SHA256:"));
        assert!(!fingerprint.contains('='));
    }
}
