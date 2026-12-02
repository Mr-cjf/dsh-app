//! Credential helpers for Wave 3.
//!
//! Password logins send `password` first and fall back to
//! `keyboard-interactive` with the same password. Only prompts whose text
//! contains "password" (case-insensitive) are answered; anything else (OTP,
//! security questions) gets an empty answer. That covers password-only servers
//! and their PAM wrappers, not general multi-factor dialogs: those need a UI
//! round trip in a later wave.
//!
//! Private-key input is parsed here, before any authentication message is
//! sent. Error texts are fixed strings: neither the key material nor the
//! passphrase is ever copied into an error.

use puressh::auth::KeyboardInteractiveResponder;
use puressh::hostkey::HostKey;
use puressh::key::PrivateKey;

use super::SshError;

/// Answers keyboard-interactive prompts with the login password.
pub(crate) struct PasswordResponder {
    password: String,
}

impl PasswordResponder {
    pub(crate) fn new(password: String) -> Self {
        Self { password }
    }
}

impl KeyboardInteractiveResponder for PasswordResponder {
    fn respond(
        &mut self,
        _name: &str,
        _instruction: &str,
        prompts: &[(String, bool)],
    ) -> Vec<String> {
        prompts
            .iter()
            .map(|(prompt, _echo)| {
                if prompt.to_ascii_lowercase().contains("password") {
                    self.password.clone()
                } else {
                    String::new()
                }
            })
            .collect()
    }
}

/// Parse a private key and turn it into a signer.
///
/// `parse_pem` auto-detects the container, so OpenSSH keys, PKCS#8, PKCS#1 RSA
/// and SEC1 EC keys all work. An empty passphrase means "no passphrase".
pub(crate) fn load_signer(
    pem: &str,
    passphrase: Option<&str>,
) -> Result<Box<dyn HostKey + Send>, SshError> {
    let passphrase = passphrase
        .filter(|value| !value.is_empty())
        .map(str::as_bytes);
    let key = PrivateKey::parse_pem(pem, passphrase).map_err(map_private_key_error)?;
    key.into_host_key().map_err(map_private_key_error)
}

/// Classify a key failure without echoing any of its input.
fn map_private_key_error(error: puressh::Error) -> SshError {
    match error {
        puressh::Error::Crypto(_) => SshError::PrivateKey(
            "private key could not be decrypted; check the passphrase".to_owned(),
        ),
        puressh::Error::Unsupported(_) => {
            SshError::PrivateKey("unsupported private key format or encryption".to_owned())
        }
        _ => SshError::PrivateKey("private key could not be parsed".to_owned()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn password_answers_only_password_prompts() {
        let mut responder = PasswordResponder::new("hunter2".to_owned());
        let prompts = [
            ("Password: ".to_owned(), false),
            ("Verification code: ".to_owned(), false),
        ];
        assert_eq!(
            responder.respond("", "", &prompts),
            vec!["hunter2".to_owned(), String::new()]
        );
    }

    #[test]
    fn private_key_failure_does_not_echo_input() {
        let pem = "-----BEGIN OPENSSH PRIVATE KEY-----\nnot-a-real-key\n-----END OPENSSH PRIVATE KEY-----";
        let error = match load_signer(pem, Some("hunter2")) {
            Ok(_) => panic!("expected the key to be rejected"),
            Err(error) => error,
        };
        let text = format!("{error:?}");
        assert!(matches!(error, SshError::PrivateKey(_)));
        assert!(!text.contains("hunter2"));
        assert!(!text.contains("not-a-real-key"));
    }
}
