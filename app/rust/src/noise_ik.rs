//! Noise IK session core (`Noise_IK_25519_ChaChaPoly_SHA256`).
//!
//! This is the Rust engine behind the existing Dart implementation in
//! `packages/dsh_remote/lib/src/crypto/noise_ik.dart`. It speaks the same
//! protocol and produces byte-identical messages; the golden vectors under
//! `packages/dsh_remote/test/fixtures/noise-ik.json` are part of the test
//! module below.
//!
//! # Dependency (declared by the single owner of `app/rust/Cargo.toml`)
//!
//! ```toml
//! snow = { version = "=0.10.1", default-features = false, features = [
//!     "std",
//!     "use-curve25519",
//!     "use-chacha20poly1305",
//!     "use-sha2",
//!     "use-getrandom",
//! ] }
//! ```
//!
//! `snow 0.10.1` declares `rust-version = "1.87"` and depends on `getrandom 0.4`;
//! the crate's pinned `getrandom 0.2` is a separate version and does not conflict.
//! This module never edits the manifest itself.
//!
//! # Boundaries owned by the caller
//!
//! * The prologue is produced by Dart `createNoisePrologue` and passed in as
//!   bytes. This module never encodes it again.
//! * Identity pinning is not implemented here. There is no pin store, no
//!   automatic key update and no key-rotation inference. The caller supplies
//!   `remote_public_key`, which is used as the IK peer static for the
//!   handshake. The responder side additionally compares the static it receives
//!   in message 1 against that caller-supplied value: that is handshake
//!   authentication against the supplied key, not a TOFU/pin database.
//! * Keys and plaintext never cross the FRB boundary inside an error value.
//!
//! # State machine
//!
//! `Handshake -> Transport -> Closed`. `close` is synchronous and idempotent.
//!
//! Once `write_handshake`, `read_handshake`, `encrypt` or `decrypt` has started
//! touching protocol state, every failure drops the snow handshake/transport
//! state and moves the session to `Closed`; every later call returns
//! `Destroyed`. Two rejections happen before protocol state is touched and
//! leave the session usable: `NotReady` (transport operation during the
//! handshake) and a caller-provided plaintext larger than
//! [`MAX_NOISE_PLAINTEXT_BYTES`].
//!
//! # Security checks
//!
//! A custom [`CryptoResolver`] wraps the default Curve25519 `Dh`. After every
//! `dh()` (the `es`, `ss`, `ee` and `se` tokens all use this single method),
//! the full 32-byte shared secret is checked: an all-zero output is rejected
//! with `Error::Dh`, so low-order peer points cannot silently yield a known
//! all-zero secret. The check is on the actual DH output, not merely on the
//! input public key and not only at construction time.

use std::fmt;

use snow::params::{CipherChoice, DHChoice, HashChoice, NoiseParams};
use snow::resolvers::{CryptoResolver, DefaultResolver};
use snow::types::{Cipher, Dh, Hash, Random};
use snow::{Builder, HandshakeState, TransportState};

/// Largest Noise message accepted on the wire, matching
/// `maxNoiseMessageBytes` in the Dart implementation.
pub const MAX_NOISE_MESSAGE_BYTES: usize = 65535;

/// Largest transport plaintext that still fits into one Noise message
/// (65535 - 16-byte AEAD tag).
pub const MAX_NOISE_PLAINTEXT_BYTES: usize = MAX_NOISE_MESSAGE_BYTES - TAG_LEN;

const TAG_LEN: usize = 16;
const DH_LEN: usize = 32;
const NOISE_PROTOCOL: &str = "Noise_IK_25519_ChaChaPoly_SHA256";

// IK message 1: e (32) + encrypted static (32 + 16) + payload tag (16).
const INITIATOR_MESSAGE_OVERHEAD: usize = DH_LEN + DH_LEN + TAG_LEN + TAG_LEN;
// IK message 2: e (32) + payload tag (16).
const RESPONDER_MESSAGE_OVERHEAD: usize = DH_LEN + TAG_LEN;
// Minimum readable message 2 (initiator side): e + payload tag.
const INITIATOR_MIN_READ_BYTES: usize = DH_LEN + TAG_LEN;
// Minimum readable message 1 (responder side): e + encrypted static + payload tag.
const RESPONDER_MIN_READ_BYTES: usize = DH_LEN + DH_LEN + TAG_LEN + TAG_LEN;

/// Stable, data-free failure values crossing the FRB boundary.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum NoiseIkError {
    /// Key material has the wrong length, the local key pair does not match,
    /// or the handshake rejected a low-order Diffie-Hellman output.
    InvalidKey,
    /// A handshake message arrived out of turn.
    HandshakeOrder,
    /// The handshake has already completed and the session is in transport mode.
    AlreadyReady,
    /// A transport operation was attempted before the handshake completed.
    NotReady,
    /// The session was closed (or a previous protocol failure closed it).
    Destroyed,
    /// Message authentication failed (tampered, replayed or wrong keys).
    Authentication,
    /// Message length or encoding is outside the accepted bounds.
    MessageInvalid,
    /// The transport nonce space is exhausted.
    NonceExhausted,
    /// An internal snow failure that carries no actionable public meaning.
    Runtime,
}

impl NoiseIkError {
    /// Stable machine-readable label; never contains key or plaintext bytes.
    pub fn as_str(self) -> &'static str {
        match self {
            Self::InvalidKey => "invalid-key",
            Self::HandshakeOrder => "handshake-order",
            Self::AlreadyReady => "already-ready",
            Self::NotReady => "not-ready",
            Self::Destroyed => "destroyed",
            Self::Authentication => "authentication",
            Self::MessageInvalid => "message-invalid",
            Self::NonceExhausted => "nonce-exhausted",
            Self::Runtime => "runtime",
        }
    }
}

impl fmt::Display for NoiseIkError {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(self.as_str())
    }
}

impl std::error::Error for NoiseIkError {}

/// Curve25519 DH wrapper that rejects an all-zero shared secret.
///
/// snow calls this one `dh()` for every DH token in the pattern, so `es`, `ss`,
/// `ee` and `se` all pass through the check below.
struct RejectZeroDh {
    inner: Box<dyn Dh>,
}

impl Dh for RejectZeroDh {
    fn name(&self) -> &'static str {
        self.inner.name()
    }

    fn pub_len(&self) -> usize {
        self.inner.pub_len()
    }

    fn priv_len(&self) -> usize {
        self.inner.priv_len()
    }

    fn set(&mut self, privkey: &[u8]) {
        self.inner.set(privkey);
    }

    fn generate(&mut self, rng: &mut dyn Random) -> Result<(), snow::Error> {
        self.inner.generate(rng)
    }

    fn pubkey(&self) -> &[u8] {
        self.inner.pubkey()
    }

    fn privkey(&self) -> &[u8] {
        self.inner.privkey()
    }

    fn dh(&self, pubkey: &[u8], out: &mut [u8]) -> Result<(), snow::Error> {
        self.inner.dh(pubkey, out)?;

        // snow hands over a MAXDHLEN-sized buffer but only the first
        // `dh_len()` bytes are the actual shared secret. Check all 32 of them.
        if self.inner.dh_len() != DH_LEN || out.len() < DH_LEN {
            return Err(snow::Error::Dh);
        }
        if out[..DH_LEN].iter().all(|byte| *byte == 0) {
            return Err(snow::Error::Dh);
        }
        Ok(())
    }

    fn dh_len(&self) -> usize {
        self.inner.dh_len()
    }
}

/// Default resolver with the zero-checking Curve25519 DH.
#[derive(Default)]
struct SecureResolver {
    inner: DefaultResolver,
}

impl CryptoResolver for SecureResolver {
    fn resolve_rng(&self) -> Option<Box<dyn Random>> {
        self.inner.resolve_rng()
    }

    fn resolve_dh(&self, choice: &DHChoice) -> Option<Box<dyn Dh>> {
        self.inner
            .resolve_dh(choice)
            .map(|inner| Box::new(RejectZeroDh { inner }) as Box<dyn Dh>)
    }

    fn resolve_hash(&self, choice: &HashChoice) -> Option<Box<dyn Hash>> {
        self.inner.resolve_hash(choice)
    }

    fn resolve_cipher(&self, choice: &CipherChoice) -> Option<Box<dyn Cipher>> {
        self.inner.resolve_cipher(choice)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Role {
    Initiator,
    Responder,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum SessionState {
    Handshake,
    Transport,
    Closed,
}

/// One Noise IK session (initiator side through the FRB boundary).
pub struct NoiseIk {
    role: Role,
    state: SessionState,
    /// Caller-supplied peer static, compared with message 1 on the responder
    /// side. This is handshake input, not a pin store; it is cleared on close.
    expected_remote_static: [u8; DH_LEN],
    handshake: Option<HandshakeState>,
    transport: Option<TransportState>,
}

impl NoiseIk {
    /// Creates an initiator session without a caller-supplied local public key.
    ///
    /// `local_private_key` and `remote_public_key` must be 32 bytes each. The
    /// local public key is derived from the private key by snow. `prologue` is
    /// the byte string produced by Dart `createNoisePrologue`. The FRB boundary
    /// uses [`new_initiator_with_public_key`](Self::new_initiator_with_public_key)
    /// instead, so a mismatched local key pair is rejected there.
    pub fn new_initiator(
        local_private_key: &[u8],
        remote_public_key: &[u8],
        prologue: &[u8],
    ) -> Result<Self, NoiseIkError> {
        Self::build(
            Role::Initiator,
            local_private_key,
            None,
            remote_public_key,
            prologue,
            None,
        )
    }

    /// Creates an initiator session and asserts that `local_public_key` is the
    /// public key derived from `local_private_key` (constant-time compare).
    /// A mismatch returns `InvalidKey` before any protocol state is built.
    pub fn new_initiator_with_public_key(
        local_private_key: &[u8],
        local_public_key: &[u8],
        remote_public_key: &[u8],
        prologue: &[u8],
    ) -> Result<Self, NoiseIkError> {
        Self::build(
            Role::Initiator,
            local_private_key,
            Some(local_public_key),
            remote_public_key,
            prologue,
            None,
        )
    }

    /// Writes the next handshake message carrying `payload`.
    pub fn write_handshake_with_payload(
        &mut self,
        payload: &[u8],
    ) -> Result<Vec<u8>, NoiseIkError> {
        self.write_handshake_message(payload)
    }

    /// Reads the next handshake message and returns the peer's payload.
    pub fn read_handshake_with_payload(
        &mut self,
        message: &[u8],
    ) -> Result<Vec<u8>, NoiseIkError> {
        self.read_handshake_message(message)
    }

    /// Writes the next handshake message with an empty payload (96 bytes for
    /// the initiator's first frame, 48 bytes for the responder's reply).
    pub fn write_handshake(&mut self) -> Result<Vec<u8>, NoiseIkError> {
        self.write_handshake_message(&[])
    }

    /// Reads the next handshake message and discards its payload.
    pub fn read_handshake(&mut self, message: &[u8]) -> Result<(), NoiseIkError> {
        self.read_handshake_message(message).map(|_| ())
    }

    /// Encrypts one transport plaintext. The plaintext limit is
    /// [`MAX_NOISE_PLAINTEXT_BYTES`]; exceeding it returns `MessageInvalid`
    /// without closing the session.
    pub fn encrypt(&mut self, plaintext: &[u8]) -> Result<Vec<u8>, NoiseIkError> {
        self.ensure_live()?;
        if self.state != SessionState::Transport {
            return Err(NoiseIkError::NotReady);
        }
        if plaintext.len() > MAX_NOISE_PLAINTEXT_BYTES {
            return Err(NoiseIkError::MessageInvalid);
        }

        let mut transport = match self.transport.take() {
            Some(transport) => transport,
            None => return Err(self.fail(NoiseIkError::Runtime)),
        };
        let mut message = vec![0u8; plaintext.len() + TAG_LEN];
        match transport.write_message(plaintext, &mut message) {
            Ok(len) => {
                message.truncate(len);
                self.transport = Some(transport);
                Ok(message)
            }
            Err(error) => {
                drop(transport);
                Err(self.fail(map_snow_error(error)))
            }
        }
    }

    /// Decrypts one transport message. Any failure closes the session.
    pub fn decrypt(&mut self, ciphertext: &[u8]) -> Result<Vec<u8>, NoiseIkError> {
        self.ensure_live()?;
        if self.state != SessionState::Transport {
            return Err(NoiseIkError::NotReady);
        }
        if ciphertext.len() > MAX_NOISE_MESSAGE_BYTES {
            return Err(self.fail(NoiseIkError::MessageInvalid));
        }

        let mut transport = match self.transport.take() {
            Some(transport) => transport,
            None => return Err(self.fail(NoiseIkError::Runtime)),
        };
        let mut plaintext = vec![0u8; ciphertext.len().saturating_sub(TAG_LEN)];
        match transport.read_message(ciphertext, &mut plaintext) {
            Ok(len) => {
                plaintext.truncate(len);
                self.transport = Some(transport);
                Ok(plaintext)
            }
            Err(error) => {
                drop(transport);
                Err(self.fail(map_snow_error(error)))
            }
        }
    }

    /// `true` once the handshake has completed. Closed sessions return
    /// `Destroyed` rather than a boolean.
    pub fn is_ready(&self) -> Result<bool, NoiseIkError> {
        match self.state {
            SessionState::Handshake => Ok(false),
            SessionState::Transport => Ok(true),
            SessionState::Closed => Err(NoiseIkError::Destroyed),
        }
    }

    /// Always answers, including after close.
    pub fn is_closed(&self) -> bool {
        self.state == SessionState::Closed
    }

    /// Number of transport messages sent so far (Dart `sendingCounter`).
    pub fn send_counter(&self) -> Result<u64, NoiseIkError> {
        match self.state {
            SessionState::Handshake => Ok(0),
            SessionState::Transport => self
                .transport
                .as_ref()
                .map(|transport| transport.sending_nonce())
                .ok_or(NoiseIkError::Runtime),
            SessionState::Closed => Err(NoiseIkError::Destroyed),
        }
    }

    /// Number of transport messages received so far (Dart `receivingCounter`).
    pub fn receive_counter(&self) -> Result<u64, NoiseIkError> {
        match self.state {
            SessionState::Handshake => Ok(0),
            SessionState::Transport => self
                .transport
                .as_ref()
                .map(|transport| transport.receiving_nonce())
                .ok_or(NoiseIkError::Runtime),
            SessionState::Closed => Err(NoiseIkError::Destroyed),
        }
    }

    /// Drops all protocol state. Idempotent; later calls return `Destroyed`.
    pub fn close(&mut self) {
        self.destroy();
    }

    fn write_handshake_message(&mut self, payload: &[u8]) -> Result<Vec<u8>, NoiseIkError> {
        self.ensure_live()?;
        if self.state == SessionState::Transport {
            return Err(self.fail(NoiseIkError::AlreadyReady));
        }

        let overhead = match self.role {
            Role::Initiator => INITIATOR_MESSAGE_OVERHEAD,
            Role::Responder => RESPONDER_MESSAGE_OVERHEAD,
        };
        if payload.len() + overhead > MAX_NOISE_MESSAGE_BYTES {
            return Err(self.fail(NoiseIkError::MessageInvalid));
        }

        let mut handshake = match self.handshake.take() {
            Some(handshake) => handshake,
            None => return Err(self.fail(NoiseIkError::Runtime)),
        };
        let mut message = vec![0u8; payload.len() + overhead];
        match handshake.write_message(payload, &mut message) {
            Ok(len) => {
                message.truncate(len);
                if handshake.is_handshake_finished() {
                    match handshake.into_transport_mode() {
                        Ok(transport) => {
                            self.transport = Some(transport);
                            self.state = SessionState::Transport;
                        }
                        Err(error) => {
                            return Err(self.fail(map_snow_error(error)));
                        }
                    }
                } else {
                    self.handshake = Some(handshake);
                }
                Ok(message)
            }
            Err(error) => {
                drop(handshake);
                Err(self.fail(map_snow_error(error)))
            }
        }
    }

    fn read_handshake_message(&mut self, message: &[u8]) -> Result<Vec<u8>, NoiseIkError> {
        self.ensure_live()?;
        if self.state == SessionState::Transport {
            return Err(self.fail(NoiseIkError::AlreadyReady));
        }

        let min_len = match self.role {
            Role::Initiator => INITIATOR_MIN_READ_BYTES,
            Role::Responder => RESPONDER_MIN_READ_BYTES,
        };
        if message.len() < min_len || message.len() > MAX_NOISE_MESSAGE_BYTES {
            return Err(self.fail(NoiseIkError::MessageInvalid));
        }

        let mut handshake = match self.handshake.take() {
            Some(handshake) => handshake,
            None => return Err(self.fail(NoiseIkError::Runtime)),
        };
        let mut payload = vec![0u8; message.len()];
        match handshake.read_message(message, &mut payload) {
            Ok(len) => {
                payload.truncate(len);

                // The responder learns the initiator's static from message 1.
                // It must match the key the caller supplied, otherwise the
                // initiator identity is unauthenticated (Noise IK requires it).
                if self.role == Role::Responder {
                    let received = handshake.get_remote_static();
                    let matches = received
                        .map(|static_key| {
                            constant_time_eq(static_key, &self.expected_remote_static)
                        })
                        .unwrap_or(false);
                    if !matches {
                        drop(handshake);
                        return Err(self.fail(NoiseIkError::Authentication));
                    }
                }

                if handshake.is_handshake_finished() {
                    match handshake.into_transport_mode() {
                        Ok(transport) => {
                            self.transport = Some(transport);
                            self.state = SessionState::Transport;
                            Ok(payload)
                        }
                        Err(error) => Err(self.fail(map_snow_error(error))),
                    }
                } else {
                    self.handshake = Some(handshake);
                    Ok(payload)
                }
            }
            Err(error) => {
                drop(handshake);
                Err(self.fail(map_snow_error(error)))
            }
        }
    }

    fn build(
        role: Role,
        local_private_key: &[u8],
        local_public_key: Option<&[u8]>,
        remote_public_key: &[u8],
        prologue: &[u8],
        ephemeral_private_key: Option<&[u8]>,
    ) -> Result<Self, NoiseIkError> {
        if local_private_key.len() != DH_LEN || remote_public_key.len() != DH_LEN {
            return Err(NoiseIkError::InvalidKey);
        }
        if let Some(expected_public_key) = local_public_key {
            if expected_public_key.len() != DH_LEN {
                return Err(NoiseIkError::InvalidKey);
            }
            let derived_public_key = derive_public_key(local_private_key)?;
            if !constant_time_eq(&derived_public_key, expected_public_key) {
                return Err(NoiseIkError::InvalidKey);
            }
        }
        if let Some(ephemeral) = ephemeral_private_key {
            if ephemeral.len() != DH_LEN {
                return Err(NoiseIkError::InvalidKey);
            }
        }

        let params: NoiseParams = NOISE_PROTOCOL
            .parse()
            .map_err(|_| NoiseIkError::Runtime)?;
        let mut builder = Builder::with_resolver(params, Box::new(SecureResolver::default()))
            .local_private_key(local_private_key)
            .map_err(map_build_error)?
            .remote_public_key(remote_public_key)
            .map_err(map_build_error)?
            .prologue(prologue)
            .map_err(map_build_error)?;
        if let Some(ephemeral) = ephemeral_private_key {
            builder = builder.fixed_ephemeral_key_for_testing_only(ephemeral);
        }
        let handshake = match role {
            Role::Initiator => builder.build_initiator(),
            Role::Responder => builder.build_responder(),
        }
        .map_err(map_build_error)?;

        let mut expected_remote_static = [0u8; DH_LEN];
        expected_remote_static.copy_from_slice(remote_public_key);

        Ok(Self {
            role,
            state: SessionState::Handshake,
            expected_remote_static,
            handshake: Some(handshake),
            transport: None,
        })
    }

    fn ensure_live(&self) -> Result<(), NoiseIkError> {
        if self.state == SessionState::Closed {
            Err(NoiseIkError::Destroyed)
        } else {
            Ok(())
        }
    }

    /// Closes the session and returns the error that caused it.
    fn fail(&mut self, error: NoiseIkError) -> NoiseIkError {
        self.destroy();
        error
    }

    fn destroy(&mut self) {
        self.state = SessionState::Closed;
        self.handshake = None;
        self.transport = None;
        self.expected_remote_static = [0u8; DH_LEN];
    }
}

/// Test-only constructors that allow injecting the deterministic ephemeral key
/// from the Dart golden fixture and asserting the local public key matches the
/// private key.
#[cfg(test)]
impl NoiseIk {
    fn initiator_with_options(
        local_private_key: &[u8],
        local_public_key: Option<&[u8]>,
        remote_public_key: &[u8],
        prologue: &[u8],
        ephemeral_private_key: Option<&[u8]>,
    ) -> Result<Self, NoiseIkError> {
        Self::build(
            Role::Initiator,
            local_private_key,
            local_public_key,
            remote_public_key,
            prologue,
            ephemeral_private_key,
        )
    }

    fn responder_with_options(
        local_private_key: &[u8],
        local_public_key: Option<&[u8]>,
        remote_public_key: &[u8],
        prologue: &[u8],
        ephemeral_private_key: Option<&[u8]>,
    ) -> Result<Self, NoiseIkError> {
        Self::build(
            Role::Responder,
            local_private_key,
            local_public_key,
            remote_public_key,
            prologue,
            ephemeral_private_key,
        )
    }

    /// Production-shaped responder constructor for the FRB boundary tests; the
    /// FRB surface itself only creates initiators.
    pub(crate) fn new_responder_for_tests(
        local_private_key: &[u8],
        local_public_key: &[u8],
        remote_public_key: &[u8],
        prologue: &[u8],
    ) -> Result<Self, NoiseIkError> {
        Self::responder_with_options(
            local_private_key,
            Some(local_public_key),
            remote_public_key,
            prologue,
            None,
        )
    }
}

pub(crate) fn derive_public_key(private_key: &[u8]) -> Result<[u8; DH_LEN], NoiseIkError> {
    let resolver = DefaultResolver;
    let mut dh = resolver
        .resolve_dh(&DHChoice::Curve25519)
        .ok_or(NoiseIkError::Runtime)?;
    dh.set(private_key);
    let public_key = dh.pubkey();
    if public_key.len() != DH_LEN {
        return Err(NoiseIkError::Runtime);
    }
    let mut derived = [0u8; DH_LEN];
    derived.copy_from_slice(public_key);
    Ok(derived)
}

fn constant_time_eq(left: &[u8], right: &[u8]) -> bool {
    if left.len() != right.len() {
        return false;
    }
    let mut difference = 0u8;
    for (a, b) in left.iter().zip(right.iter()) {
        difference |= a ^ b;
    }
    difference == 0
}

fn map_build_error(error: snow::Error) -> NoiseIkError {
    use snow::error::{InitStage, StateProblem};
    use snow::Error;

    match error {
        Error::Prereq(_) | Error::Dh => NoiseIkError::InvalidKey,
        Error::State(StateProblem::MissingKeyMaterial) => NoiseIkError::InvalidKey,
        Error::Init(InitStage::ValidateKeyLengths) => NoiseIkError::InvalidKey,
        _ => NoiseIkError::Runtime,
    }
}

fn map_snow_error(error: snow::Error) -> NoiseIkError {
    use snow::error::StateProblem;
    use snow::Error;

    match error {
        Error::Input => NoiseIkError::MessageInvalid,
        Error::Decrypt => NoiseIkError::Authentication,
        Error::Dh => NoiseIkError::InvalidKey,
        Error::State(StateProblem::NotTurnToRead | StateProblem::NotTurnToWrite) => {
            NoiseIkError::HandshakeOrder
        }
        Error::State(StateProblem::HandshakeAlreadyFinished) => NoiseIkError::AlreadyReady,
        Error::State(StateProblem::HandshakeNotFinished) => NoiseIkError::NotReady,
        Error::State(StateProblem::Exhausted) => NoiseIkError::NonceExhausted,
        _ => NoiseIkError::Runtime,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use base64::engine::general_purpose::URL_SAFE_NO_PAD;
    use base64::Engine as _;
    use serde_json::Value;
    use snow::params::DHChoice;
    use snow::resolvers::{CryptoResolver, DefaultResolver};
    use snow::types::Dh;

    // Relative to this source file: app/rust/src -> repository root -> packages/.
    const FIXTURE: &str =
        include_str!("../../../packages/dsh_remote/test/fixtures/noise-ik.json");

    fn fixture_vector() -> Value {
        let root: Value =
            serde_json::from_str(FIXTURE).expect("noise-ik fixture must be valid JSON");
        root["vectors"][0].clone()
    }

    fn b64(value: &Value) -> Vec<u8> {
        URL_SAFE_NO_PAD
            .decode(value.as_str().expect("fixture value must be a base64url string"))
            .expect("fixture value must be valid base64url")
    }

    fn counter(value: &Value) -> u64 {
        match value {
            Value::String(text) => text.parse().expect("counter string must parse"),
            Value::Number(number) => number.as_u64().expect("counter number must fit u64"),
            _ => panic!("counter must be a string or a number"),
        }
    }

    struct Golden {
        initiator_private: Vec<u8>,
        initiator_public: Vec<u8>,
        responder_private: Vec<u8>,
        responder_public: Vec<u8>,
        initiator_ephemeral: Vec<u8>,
        responder_ephemeral: Vec<u8>,
        prologue: Vec<u8>,
        initiator_payload: Vec<u8>,
        responder_payload: Vec<u8>,
        message1: Vec<u8>,
        message2: Vec<u8>,
        vector: Value,
    }

    impl Golden {
        fn load() -> Self {
            let vector = fixture_vector();
            Self {
                initiator_private: b64(&vector["staticKeys"]["initiator"]["privateKey"]),
                initiator_public: b64(&vector["staticKeys"]["initiator"]["publicKey"]),
                responder_private: b64(&vector["staticKeys"]["responder"]["privateKey"]),
                responder_public: b64(&vector["staticKeys"]["responder"]["publicKey"]),
                initiator_ephemeral: b64(&vector["ephemeralPrivateKeys"]["initiator"]),
                responder_ephemeral: b64(&vector["ephemeralPrivateKeys"]["responder"]),
                prologue: b64(&vector["prologue"]["bytes"]),
                initiator_payload: b64(&vector["handshake"]["message1"]["payload"]),
                responder_payload: b64(&vector["handshake"]["message2"]["payload"]),
                message1: b64(&vector["handshake"]["message1"]["message"]),
                message2: b64(&vector["handshake"]["message2"]["message"]),
                vector,
            }
        }

        fn initiator(&self) -> NoiseIk {
            NoiseIk::initiator_with_options(
                &self.initiator_private,
                Some(&self.initiator_public),
                &self.responder_public,
                &self.prologue,
                Some(&self.initiator_ephemeral),
            )
            .expect("golden initiator must build")
        }

        fn responder(&self) -> NoiseIk {
            NoiseIk::responder_with_options(
                &self.responder_private,
                Some(&self.responder_public),
                &self.initiator_public,
                &self.prologue,
                Some(&self.responder_ephemeral),
            )
            .expect("golden responder must build")
        }
    }

    /// Runs the fixture handshake and returns both ready sessions.
    fn golden_pair() -> (Golden, NoiseIk, NoiseIk) {
        let golden = Golden::load();
        let mut initiator = golden.initiator();
        let mut responder = golden.responder();

        assert_eq!(
            initiator
                .write_handshake_message(&golden.initiator_payload)
                .expect("initiator writes message 1"),
            golden.message1
        );
        assert_eq!(
            responder
                .read_handshake_message(&golden.message1)
                .expect("responder reads message 1"),
            golden.initiator_payload
        );
        assert_eq!(
            responder
                .write_handshake_message(&golden.responder_payload)
                .expect("responder writes message 2"),
            golden.message2
        );
        assert_eq!(
            initiator
                .read_handshake_message(&golden.message2)
                .expect("initiator reads message 2"),
            golden.responder_payload
        );

        (golden, initiator, responder)
    }

    fn assert_destroyed(session: &mut NoiseIk) {
        assert!(session.is_closed());
        assert_eq!(session.is_ready(), Err(NoiseIkError::Destroyed));
        assert_eq!(session.send_counter(), Err(NoiseIkError::Destroyed));
        assert_eq!(session.receive_counter(), Err(NoiseIkError::Destroyed));
        assert_eq!(session.write_handshake(), Err(NoiseIkError::Destroyed));
        assert_eq!(
            session.read_handshake(&[0u8; RESPONDER_MIN_READ_BYTES]),
            Err(NoiseIkError::Destroyed)
        );
        assert_eq!(
            session.encrypt(b"after-close"),
            Err(NoiseIkError::Destroyed)
        );
        assert_eq!(
            session.decrypt(&[0u8; TAG_LEN]),
            Err(NoiseIkError::Destroyed)
        );
        session.close();
        assert!(session.is_closed());
    }

    fn hex(bytes: &[u8]) -> String {
        let mut text = String::with_capacity(bytes.len() * 2);
        for byte in bytes {
            text.push_str(&format!("{:02x}", *byte));
        }
        text
    }

    #[test]
    fn matches_dart_golden_vectors() {
        let (golden, mut initiator, mut responder) = golden_pair();

        assert!(initiator.is_ready().expect("initiator ready"));
        assert!(responder.is_ready().expect("responder ready"));
        assert_eq!(initiator.send_counter().unwrap(), 0);
        assert_eq!(initiator.receive_counter().unwrap(), 0);
        assert_eq!(responder.send_counter().unwrap(), 0);
        assert_eq!(responder.receive_counter().unwrap(), 0);

        let steps = golden.vector["transport"]
            .as_array()
            .expect("transport steps");
        for (index, step) in steps.iter().enumerate() {
            let sender = step["sender"].as_str().expect("sender role");
            let plaintext = b64(&step["plaintext"]);
            let expected_ciphertext = b64(&step["ciphertext"]);

            let produced = match sender {
                "initiator" => {
                    let produced = initiator.encrypt(&plaintext).expect("initiator encrypts");
                    assert_eq!(
                        responder.decrypt(&expected_ciphertext).expect("responder decrypts"),
                        plaintext,
                        "transport step {index}"
                    );
                    produced
                }
                "responder" => {
                    let produced = responder.encrypt(&plaintext).expect("responder encrypts");
                    assert_eq!(
                        initiator.decrypt(&expected_ciphertext).expect("initiator decrypts"),
                        plaintext,
                        "transport step {index}"
                    );
                    produced
                }
                other => panic!("unexpected sender {other}"),
            };
            assert_eq!(produced, expected_ciphertext, "transport step {index}");

            let after = &step["countersAfter"];
            assert_eq!(
                initiator.send_counter().unwrap(),
                counter(&after["initiatorSending"])
            );
            assert_eq!(
                initiator.receive_counter().unwrap(),
                counter(&after["initiatorReceiving"])
            );
            assert_eq!(
                responder.send_counter().unwrap(),
                counter(&after["responderSending"])
            );
            assert_eq!(
                responder.receive_counter().unwrap(),
                counter(&after["responderReceiving"])
            );
        }
    }

    #[test]
    fn empty_payload_handshake_matches_dart_lengths() {
        let golden = Golden::load();
        let mut initiator = golden.initiator();
        let mut responder = golden.responder();

        let first = initiator.write_handshake().expect("first message");
        assert_eq!(first.len(), 96);
        responder.read_handshake(&first).expect("responder reads first");

        let second = responder.write_handshake().expect("second message");
        assert_eq!(second.len(), 48);
        initiator.read_handshake(&second).expect("initiator reads second");

        assert!(initiator.is_ready().unwrap());
        assert!(responder.is_ready().unwrap());
        assert_eq!(
            initiator.encrypt(b"ping").unwrap().len(),
            b"ping".len() + TAG_LEN
        );
    }

    #[test]
    fn low_order_remote_static_is_rejected_by_wrapped_dh() {
        let golden = Golden::load();
        let all_zero = [0u8; DH_LEN];
        let mut one = [0u8; DH_LEN];
        one[0] = 1;

        for remote in [&all_zero[..], &one[..]] {
            let mut session = NoiseIk::new_initiator(
                &golden.initiator_private,
                remote,
                &golden.prologue,
            )
            .expect("low-order point is only rejected by the actual DH");
            assert_eq!(
                session.write_handshake(),
                Err(NoiseIkError::InvalidKey),
                "es with a low-order responder static must fail"
            );
            assert_destroyed(&mut session);
        }
    }

    #[test]
    fn non_low_order_remote_static_is_accepted() {
        let golden = Golden::load();
        let mut session = NoiseIk::new_initiator(
            &golden.initiator_private,
            &golden.responder_public,
            &golden.prologue,
        )
        .expect("valid responder static");
        let message = session.write_handshake().expect("first message");
        assert_eq!(message.len(), 96);
        assert!(!session.is_closed());
    }

    #[test]
    fn wrong_remote_static_fails_authentication() {
        let golden = Golden::load();
        let mut initiator = NoiseIk::new_initiator(
            &golden.initiator_private,
            &golden.initiator_public, // wrong peer: not the responder static
            &golden.prologue,
        )
        .unwrap();
        let mut responder = golden.responder();

        let message = initiator.write_handshake().unwrap();
        assert_eq!(
            responder.read_handshake(&message),
            Err(NoiseIkError::Authentication)
        );
        assert_destroyed(&mut responder);
    }

    #[test]
    fn responder_rejects_static_that_does_not_match_caller_key() {
        let golden = Golden::load();
        let mut initiator = golden.initiator();
        let mut responder = NoiseIk::responder_with_options(
            &golden.responder_private,
            Some(&golden.responder_public),
            &golden.responder_public, // wrong expected initiator static
            &golden.prologue,
            Some(&golden.responder_ephemeral),
        )
        .unwrap();

        let message = initiator
            .write_handshake_message(&golden.initiator_payload)
            .unwrap();
        assert_eq!(
            responder.read_handshake(&message),
            Err(NoiseIkError::Authentication)
        );
        assert_destroyed(&mut responder);
    }

    #[test]
    fn rejects_invalid_key_material() {
        let golden = Golden::load();

        assert_eq!(
            NoiseIk::initiator_with_options(
                &golden.initiator_private,
                Some(&golden.responder_public), // does not match the private key
                &golden.responder_public,
                &golden.prologue,
                None,
            )
            .err(),
            Some(NoiseIkError::InvalidKey)
        );
        assert_eq!(
            NoiseIk::new_initiator(
                &golden.initiator_private[..31],
                &golden.responder_public,
                &golden.prologue,
            )
            .err(),
            Some(NoiseIkError::InvalidKey)
        );
        assert_eq!(
            NoiseIk::new_initiator(
                &[&golden.initiator_private[..], &[0u8][..]].concat(),
                &golden.responder_public,
                &golden.prologue,
            )
            .err(),
            Some(NoiseIkError::InvalidKey)
        );
        assert_eq!(
            NoiseIk::new_initiator(
                &golden.initiator_private,
                &golden.responder_public[..31],
                &golden.prologue,
            )
            .err(),
            Some(NoiseIkError::InvalidKey)
        );
        assert_eq!(
            NoiseIk::new_initiator(
                &golden.initiator_private,
                &[&golden.responder_public[..], &[0u8][..]].concat(),
                &golden.prologue,
            )
            .err(),
            Some(NoiseIkError::InvalidKey)
        );
    }

    #[test]
    fn tampered_handshake_message_is_rejected() {
        let golden = Golden::load();
        let mut initiator = golden.initiator();
        let mut responder = golden.responder();

        let mut message = initiator
            .write_handshake_message(&golden.initiator_payload)
            .unwrap();
        let last = message.len() - 1;
        message[last] ^= 0x01;

        assert_eq!(
            responder.read_handshake(&message),
            Err(NoiseIkError::Authentication)
        );
        assert_destroyed(&mut responder);
    }

    #[test]
    fn replay_and_out_of_order_are_rejected() {
        let golden = Golden::load();

        let mut responder = golden.responder();
        assert_eq!(
            responder.write_handshake(),
            Err(NoiseIkError::HandshakeOrder)
        );
        assert_destroyed(&mut responder);

        let mut initiator = golden.initiator();
        assert_eq!(
            initiator.read_handshake(&[0u8; INITIATOR_MIN_READ_BYTES]),
            Err(NoiseIkError::HandshakeOrder)
        );
        assert_destroyed(&mut initiator);

        let (golden, mut initiator, mut responder) = golden_pair();
        assert_eq!(
            responder.read_handshake(&golden.message1),
            Err(NoiseIkError::AlreadyReady),
            "replaying handshake message 1 in transport mode"
        );
        assert_destroyed(&mut responder);

        let ciphertext = initiator.encrypt(b"replay").unwrap();
        assert_eq!(
            responder.decrypt(&ciphertext),
            Err(NoiseIkError::Destroyed)
        );
        assert!(initiator.is_ready().unwrap());
    }

    #[test]
    fn replayed_transport_message_is_rejected() {
        let (_, mut initiator, mut responder) = golden_pair();
        let ciphertext = initiator.encrypt(b"replay me").unwrap();

        assert_eq!(responder.decrypt(&ciphertext).unwrap(), b"replay me");
        assert_eq!(
            responder.decrypt(&ciphertext),
            Err(NoiseIkError::Authentication)
        );
        assert_destroyed(&mut responder);
    }

    #[test]
    fn ready_session_rejects_another_handshake() {
        let (_, mut initiator, _responder) = golden_pair();
        assert_eq!(
            initiator.write_handshake(),
            Err(NoiseIkError::AlreadyReady)
        );
        assert_destroyed(&mut initiator);
    }

    #[test]
    fn transport_operations_during_handshake_are_not_ready() {
        let golden = Golden::load();
        let mut initiator = golden.initiator();

        assert_eq!(initiator.encrypt(b"x"), Err(NoiseIkError::NotReady));
        assert_eq!(
            initiator.decrypt(&[0u8; TAG_LEN]),
            Err(NoiseIkError::NotReady)
        );
        assert!(!initiator.is_closed());
        assert!(!initiator.is_ready().unwrap());
        assert_eq!(initiator.send_counter().unwrap(), 0);
        assert_eq!(initiator.receive_counter().unwrap(), 0);
    }

    #[test]
    fn close_is_idempotent_and_terminal() {
        let golden = Golden::load();
        let mut session = golden.initiator();
        session.close();
        session.close();
        assert!(session.is_closed());
        assert_destroyed(&mut session);
    }

    #[test]
    fn enforces_transport_message_limits() {
        let (_, mut initiator, mut responder) = golden_pair();

        let max_plaintext = vec![0x5au8; MAX_NOISE_PLAINTEXT_BYTES];
        let ciphertext = initiator.encrypt(&max_plaintext).unwrap();
        assert_eq!(ciphertext.len(), MAX_NOISE_MESSAGE_BYTES);
        assert_eq!(responder.decrypt(&ciphertext).unwrap(), max_plaintext);

        let too_large = vec![0u8; MAX_NOISE_PLAINTEXT_BYTES + 1];
        assert_eq!(
            initiator.encrypt(&too_large),
            Err(NoiseIkError::MessageInvalid)
        );
        assert!(!initiator.is_closed(), "oversized plaintext is a caller error");

        let oversized_ciphertext = vec![0u8; MAX_NOISE_MESSAGE_BYTES + 1];
        assert_eq!(
            responder.decrypt(&oversized_ciphertext),
            Err(NoiseIkError::MessageInvalid)
        );
        assert_destroyed(&mut responder);
    }

    #[test]
    fn enforces_handshake_message_limits() {
        let golden = Golden::load();

        let mut responder = golden.responder();
        assert_eq!(
            responder.read_handshake(&vec![0u8; RESPONDER_MIN_READ_BYTES - 1]),
            Err(NoiseIkError::MessageInvalid)
        );
        assert_destroyed(&mut responder);

        let mut initiator = golden.initiator();
        assert_eq!(
            initiator.read_handshake(&vec![0u8; MAX_NOISE_MESSAGE_BYTES + 1]),
            Err(NoiseIkError::MessageInvalid)
        );
        assert_destroyed(&mut initiator);
    }

    #[test]
    fn maps_snow_errors_without_details() {
        use snow::error::{InitStage, Prerequisite, StateProblem};
        use snow::Error as SnowError;

        assert_eq!(
            map_snow_error(SnowError::Decrypt),
            NoiseIkError::Authentication
        );
        assert_eq!(
            map_snow_error(SnowError::Input),
            NoiseIkError::MessageInvalid
        );
        assert_eq!(map_snow_error(SnowError::Dh), NoiseIkError::InvalidKey);
        assert_eq!(
            map_snow_error(SnowError::State(StateProblem::NotTurnToRead)),
            NoiseIkError::HandshakeOrder
        );
        assert_eq!(
            map_snow_error(SnowError::State(StateProblem::NotTurnToWrite)),
            NoiseIkError::HandshakeOrder
        );
        assert_eq!(
            map_snow_error(SnowError::State(StateProblem::HandshakeAlreadyFinished)),
            NoiseIkError::AlreadyReady
        );
        assert_eq!(
            map_snow_error(SnowError::State(StateProblem::HandshakeNotFinished)),
            NoiseIkError::NotReady
        );
        assert_eq!(
            map_snow_error(SnowError::State(StateProblem::Exhausted)),
            NoiseIkError::NonceExhausted
        );
        assert_eq!(
            map_snow_error(SnowError::Init(InitStage::GetRngImpl)),
            NoiseIkError::Runtime
        );

        assert_eq!(
            map_build_error(SnowError::Prereq(Prerequisite::RemotePublicKey)),
            NoiseIkError::InvalidKey
        );
        assert_eq!(
            map_build_error(SnowError::Init(InitStage::ValidateKeyLengths)),
            NoiseIkError::InvalidKey
        );
        assert_eq!(
            map_build_error(SnowError::Init(InitStage::GetRngImpl)),
            NoiseIkError::Runtime
        );
    }

    #[test]
    fn dh_wrapper_checks_the_actual_shared_secret() {
        let golden = Golden::load();
        let mut dh = DefaultResolver
            .resolve_dh(&DHChoice::Curve25519)
            .expect("curve25519 resolver");
        dh.set(&golden.initiator_ephemeral);
        let mut wrapped = RejectZeroDh { inner: dh };

        let all_zero = [0u8; DH_LEN];
        let mut one = [0u8; DH_LEN];
        one[0] = 1;
        let mut output = [0u8; 128];
        assert_eq!(wrapped.dh(&all_zero, &mut output), Err(snow::Error::Dh));
        assert_eq!(wrapped.dh(&one, &mut output), Err(snow::Error::Dh));

        let mut output = [0u8; 128];
        wrapped
            .dh(&golden.responder_public, &mut output)
            .expect("valid peer point");
        assert!(output[..DH_LEN].iter().any(|byte| *byte != 0));
    }

    #[test]
    fn errors_do_not_carry_keys_or_plaintext() {
        let golden = Golden::load();
        let plaintext = b"super-secret-plaintext";
        let secrets = [
            hex(&golden.initiator_private),
            hex(&golden.responder_private),
            hex(&golden.initiator_ephemeral),
            hex(&golden.responder_ephemeral),
            "super-secret-plaintext".to_string(),
            hex(plaintext),
        ];

        let mut initiator = golden.initiator();
        let not_ready = initiator.encrypt(plaintext).unwrap_err();
        assert_eq!(not_ready, NoiseIkError::NotReady);

        let (_, mut initiator, mut responder) = golden_pair();
        let mut ciphertext = initiator.encrypt(plaintext).unwrap();
        let last = ciphertext.len() - 1;
        ciphertext[last] ^= 0x80;
        let authentication = responder.decrypt(&ciphertext).unwrap_err();
        assert_eq!(authentication, NoiseIkError::Authentication);

        for error in [not_ready, authentication] {
            for text in [format!("{error}"), format!("{error:?}")] {
                for secret in &secrets {
                    assert!(
                        !text.contains(secret.as_str()),
                        "error text {text:?} must not contain key or plaintext material"
                    );
                }
            }
        }
    }
}
