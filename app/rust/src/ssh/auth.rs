//! Credentials and private-key preparation.
//!
//! A private key is parsed *before* the TCP socket is opened: the caller gets a
//! [`PreparedPrivateKey`] whose only job is to be handed to the actor and then
//! dropped. Decryption failures therefore surface while the machine is still
//! offline, and the plaintext PEM never has to cross the actor boundary.
//!
//! The actor owns `ClientAuth`, which is not `Send` (the credential box has no
//! `Send` bound), so credentials are built on the actor thread from these
//! prepared pieces.

use puressh::auth::message::SecretString;
use puressh::auth::{ClientCredential, KeyboardInteractiveResponder};
use puressh::hostkey::HostKey;
use puressh::key::PrivateKey;

use crate::ssh::SshError;

/// A parsed signing key, ready for the actor. Dropping it releases the key
/// material (`puressh` zeroizes on drop).
pub struct PreparedPrivateKey {
    key: Box<dyn HostKey + Send>,
}

impl PreparedPrivateKey {
    /// Algorithm the key signs with, e.g. `ssh-ed25519`.
    pub fn algorithm(&self) -> &'static str {
        self.key.algorithm()
    }

    pub(crate) fn into_key(self) -> Box<dyn HostKey + Send> {
        self.key
    }
}

impl std::fmt::Debug for PreparedPrivateKey {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("PreparedPrivateKey")
            .field("algorithm", &self.algorithm())
            .finish()
    }
}

/// Parse and, if needed, decrypt a PEM private key.
///
/// Call this before [`crate::ssh::begin_host_key`]: nothing here touches the
/// network, and a bad passphrase is reported as [`SshError::PrivateKey`]
/// without the key or the passphrase being echoed back.
pub fn prepare_private_key(
    pem: &str,
    passphrase: Option<&str>,
) -> Result<PreparedPrivateKey, SshError> {
    load_signer(pem, passphrase)
}

/// Password plus keyboard-interactive fallback, in that order.
pub(crate) fn password_credentials(password: &str) -> Vec<ClientCredential> {
    vec![
        ClientCredential::Password(SecretString::from(password)),
        ClientCredential::KeyboardInteractive(Box::new(PasswordResponder::new(password))),
    ]
}

pub(crate) fn public_key_credential(key: Box<dyn HostKey + Send>) -> ClientCredential {
    let key: Box<dyn HostKey> = key;
    ClientCredential::PublicKey(key)
}

pub(crate) fn load_signer(
    pem: &str,
    passphrase: Option<&str>,
) -> Result<PreparedPrivateKey, SshError> {
    let secret = passphrase.map(str::as_bytes);
    let key = PrivateKey::parse_pem(pem, secret).map_err(map_private_key_error)?;
    let key = key.into_host_key().map_err(map_private_key_error)?;
    Ok(PreparedPrivateKey { key })
}

fn map_private_key_error(error: puressh::Error) -> SshError {
    let message = match error {
        puressh::Error::Crypto(_) => {
            "private key could not be decrypted; check the passphrase"
        }
        puressh::Error::Unsupported(_) => "unsupported private key format or encryption",
        _ => "private key could not be parsed",
    };
    SshError::PrivateKey(message.to_string())
}

/// Answers `keyboard-interactive` prompts that ask for a password.
pub(crate) struct PasswordResponder {
    password: String,
}

impl PasswordResponder {
    fn new(password: &str) -> Self {
        Self {
            password: password.to_string(),
        }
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

#[cfg(test)]
mod tests {
    use super::*;

    const PEM: &str = "-----BEGIN OPENSSH PRIVATE KEY-----\nnot-a-key\n-----END OPENSSH PRIVATE KEY-----";
    const PASSPHRASE: &str = "correct horse battery staple";

    #[test]
    fn password_answers_only_password_prompts() {
        let mut responder = PasswordResponder::new("hunter2");
        let prompts = vec![
            ("Password:".to_string(), false),
            ("Verification code:".to_string(), true),
        ];
        assert_eq!(
            responder.respond("auth", "continue", &prompts),
            vec!["hunter2".to_string(), String::new()]
        );
    }

    #[test]
    fn private_key_failure_does_not_echo_input() {
        let error = prepare_private_key(PEM, Some(PASSPHRASE)).unwrap_err();
        let text = format!("{error:?}");
        assert!(!text.contains(PASSPHRASE), "{text}");
        assert!(!text.contains("not-a-key"), "{text}");
        assert!(matches!(error, SshError::PrivateKey(_)), "{text}");
    }

    #[test]
    fn a_prepared_signer_is_handed_over_whole_and_signs_without_reparsing() {
        // What the actor receives is the parsed signer itself, not a PEM: the
        // one-shot hand-over keeps the algorithm and can sign immediately, so
        // the post-TCP path never parses the key again.
        let prepared = PreparedPrivateKey {
            key: Box::new(puressh::hostkey::Ed25519HostKey::from_seed([7u8; 32])),
        };
        assert_eq!(prepared.algorithm(), "ssh-ed25519");
        let signer = prepared.into_key();
        assert_eq!(signer.algorithm(), "ssh-ed25519");
        let signature = signer.sign(b"hand-over").expect("the prepared signer signs");
        assert!(!signature.is_empty());
    }
}
