//! Flutter-Rust-Bridge surface for the Noise IK session core.
//!
//! The protocol engine lives in `crate::noise_ik`; this module only exposes it
//! across the FRB boundary and deliberately carries no key/plaintext data in
//! errors.
//!
//! # Registration
//!
//! Wired in by the shared-file single writer: `app/rust/Cargo.toml` declares
//! `snow = "=0.10.1"` with the suite features listed in `crate::noise_ik`,
//! `app/rust/src/lib.rs` has `mod noise_ik;` and `app/rust/src/api/mod.rs` has
//! `pub mod noise_ik_api;`. The bindings (`app/lib/src/rust/api/noise_ik_api.dart`
//! and the regenerated `frb_generated*` files) come from FRB codegen 2.13.0 via
//! `app/flutter_rust_bridge.yaml`; do not hand-edit them. The App-side wiring
//! onto these bindings is in progress.
//!
//! # Dart mapping (snake_case -> camelCase)
//!
//! The opaque type becomes the Dart class `NoiseIkSession`:
//! `create_initiator` -> `createInitiator`, which also takes the local public
//! key so Rust can reject a key pair that does not match;
//! `write_handshake(payload)` -> `writeHandshake(payload)`; `read_handshake` ->
//! `readHandshake(message)` returning `HandshakeRead` (`message` as read plus
//! the peer `payload`); `is_ready` -> `isReady`, `is_closed` -> `isClosed`,
//! `send_counter` -> `sendCounter`, `receive_counter` -> `receiveCounter`.
//! `encrypt`, `decrypt` and `close` keep their names.
//!
//! `Result<T, NoiseIkError>` surfaces as the generated Dart enum
//! `NoiseIkError` thrown from the call. The `u64` counters map to Dart
//! `BigInt` because the codegen config does not enable large-int conversion;
//! safe integers (including the values used in practice) can be read via
//! `toInt()` after a range check.
//!
//! `is_closed` always returns a `bool`. All other reads return `Destroyed`
//! once the session is closed.

use crate::noise_ik::NoiseIk;

pub use crate::noise_ik::NoiseIkError;

/// One handshake read: the message exactly as read plus the peer's payload.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HandshakeRead {
    /// The handshake message as passed in, unchanged.
    pub message: Vec<u8>,
    /// The payload the peer carried inside that message.
    pub payload: Vec<u8>,
}

/// One initiator-side Noise IK session.
///
/// The session is single-use: `close` (or any protocol failure) is terminal
/// and idempotent, and every later call returns `NoiseIkError::Destroyed`.
#[flutter_rust_bridge::frb(opaque)]
pub struct NoiseIkSession {
    inner: NoiseIk,
}

impl NoiseIkSession {
    /// Creates an initiator session.
    ///
    /// `local_private_key`, `local_public_key` and `remote_public_key` are
    /// 32-byte Curve25519 keys; Rust verifies that the local public key is the
    /// one derived from the local private key and returns `InvalidKey`
    /// otherwise. `prologue` is the byte string produced by Dart
    /// `createNoisePrologue`.
    /// Dart: `NoiseIkSession.createInitiator(...)`.
    #[flutter_rust_bridge::frb(sync)]
    pub fn create_initiator(
        local_private_key: Vec<u8>,
        local_public_key: Vec<u8>,
        remote_public_key: Vec<u8>,
        prologue: Vec<u8>,
    ) -> Result<NoiseIkSession, NoiseIkError> {
        NoiseIk::new_initiator_with_public_key(
            &local_private_key,
            &local_public_key,
            &remote_public_key,
            &prologue,
        )
        .map(|inner| Self { inner })
    }

    /// Writes the next handshake message carrying `payload`: the initiator's
    /// first frame is 96 bytes plus the payload, the responder's reply is 48
    /// bytes plus the payload.
    /// Dart: `writeHandshake(payload)`.
    #[flutter_rust_bridge::frb(sync)]
    pub fn write_handshake(&mut self, payload: Vec<u8>) -> Result<Vec<u8>, NoiseIkError> {
        self.inner.write_handshake_with_payload(&payload)
    }

    /// Reads the next handshake message and returns both the message and the
    /// peer's payload.
    /// Dart: `readHandshake(message)`.
    #[flutter_rust_bridge::frb(sync)]
    pub fn read_handshake(
        &mut self,
        message: Vec<u8>,
    ) -> Result<HandshakeRead, NoiseIkError> {
        let payload = self.inner.read_handshake_with_payload(&message)?;
        Ok(HandshakeRead { message, payload })
    }

    /// Encrypts one transport plaintext (maximum 65519 bytes).
    /// Dart: `encrypt(plaintext)`.
    #[flutter_rust_bridge::frb(sync)]
    pub fn encrypt(&mut self, plaintext: Vec<u8>) -> Result<Vec<u8>, NoiseIkError> {
        self.inner.encrypt(&plaintext)
    }

    /// Decrypts one transport message (maximum 65535 bytes). Any failure is
    /// terminal for the session.
    /// Dart: `decrypt(ciphertext)`.
    #[flutter_rust_bridge::frb(sync)]
    pub fn decrypt(&mut self, ciphertext: Vec<u8>) -> Result<Vec<u8>, NoiseIkError> {
        self.inner.decrypt(&ciphertext)
    }

    /// `true` after the handshake completed; `Destroyed` when closed.
    /// Dart: `isReady()`.
    #[flutter_rust_bridge::frb(sync)]
    pub fn is_ready(&self) -> Result<bool, NoiseIkError> {
        self.inner.is_ready()
    }

    /// Always answers, including after close.
    /// Dart: `isClosed()`.
    #[flutter_rust_bridge::frb(sync)]
    pub fn is_closed(&self) -> bool {
        self.inner.is_closed()
    }

    /// Transport messages sent so far (`BigInt` in Dart).
    /// Dart: `sendCounter()`.
    #[flutter_rust_bridge::frb(sync)]
    pub fn send_counter(&self) -> Result<u64, NoiseIkError> {
        self.inner.send_counter()
    }

    /// Transport messages received so far (`BigInt` in Dart).
    /// Dart: `receiveCounter()`.
    #[flutter_rust_bridge::frb(sync)]
    pub fn receive_counter(&self) -> Result<u64, NoiseIkError> {
        self.inner.receive_counter()
    }

    /// Drops all protocol state. Synchronous and idempotent; later calls
    /// return `Destroyed`. Dart: `close()`.
    #[flutter_rust_bridge::frb(sync)]
    pub fn close(&mut self) {
        self.inner.close();
    }
}

#[cfg(test)]
mod tests {
    use super::{HandshakeRead, NoiseIkError, NoiseIkSession};
    use crate::noise_ik::{derive_public_key, NoiseIk};

    const PROLOGUE: &[u8] = b"dsh-noise-ik-api-test";
    const EMPTY_INITIATOR_MESSAGE_BYTES: usize = 96;
    const EMPTY_RESPONDER_MESSAGE_BYTES: usize = 48;

    fn key_pair(seed: u8) -> (Vec<u8>, Vec<u8>) {
        let private = vec![seed; 32];
        let public = derive_public_key(&private).expect("valid test key").to_vec();
        (private, public)
    }

    fn sessions() -> (NoiseIkSession, NoiseIk) {
        let (initiator_private, initiator_public) = key_pair(1);
        let (responder_private, responder_public) = key_pair(2);
        let initiator = NoiseIkSession::create_initiator(
            initiator_private,
            initiator_public.clone(),
            responder_public.clone(),
            PROLOGUE.to_vec(),
        )
        .expect("initiator session");
        let responder = NoiseIk::new_responder_for_tests(
            &responder_private,
            &responder_public,
            &initiator_public,
            PROLOGUE,
        )
        .expect("responder session");
        (initiator, responder)
    }

    #[test]
    fn create_initiator_rejects_a_local_public_key_not_derived_from_the_private_key() {
        let (local_private, _) = key_pair(1);
        let (_, remote_public) = key_pair(2);
        let error = match NoiseIkSession::create_initiator(
            local_private,
            vec![0xAA; 32],
            remote_public,
            PROLOGUE.to_vec(),
        ) {
            Ok(_) => panic!("mismatched local key pair must be rejected"),
            Err(error) => error,
        };
        assert_eq!(error, NoiseIkError::InvalidKey);
    }

    #[test]
    fn empty_payload_handshake_keeps_the_dart_golden_lengths() {
        let (mut initiator, mut responder) = sessions();

        let message1 = initiator.write_handshake(Vec::new()).expect("message 1");
        assert_eq!(message1.len(), EMPTY_INITIATOR_MESSAGE_BYTES);
        let payload1 = responder
            .read_handshake_with_payload(&message1)
            .expect("responder reads message 1");
        assert!(payload1.is_empty());

        let message2 = responder
            .write_handshake_with_payload(&[])
            .expect("message 2");
        assert_eq!(message2.len(), EMPTY_RESPONDER_MESSAGE_BYTES);
        let read2: HandshakeRead = initiator.read_handshake(message2.clone()).expect("read 2");
        assert_eq!(read2.message, message2);
        assert!(read2.payload.is_empty());
        assert!(initiator.is_ready().expect("initiator ready"));
        assert!(responder.is_ready().expect("responder ready"));
    }

    #[test]
    fn handshake_payloads_round_trip() {
        let (mut initiator, mut responder) = sessions();
        let initiator_payload = b"initiator handshake payload".to_vec();
        let responder_payload = b"responder handshake payload".to_vec();

        let message1 = initiator
            .write_handshake(initiator_payload.clone())
            .expect("message 1");
        assert_eq!(
            message1.len(),
            EMPTY_INITIATOR_MESSAGE_BYTES + initiator_payload.len()
        );
        let payload1 = responder
            .read_handshake_with_payload(&message1)
            .expect("responder reads message 1");
        assert_eq!(payload1, initiator_payload);

        let message2 = responder
            .write_handshake_with_payload(&responder_payload)
            .expect("message 2");
        assert_eq!(
            message2.len(),
            EMPTY_RESPONDER_MESSAGE_BYTES + responder_payload.len()
        );
        let read2 = initiator.read_handshake(message2.clone()).expect("read 2");
        assert_eq!(read2.message, message2);
        assert_eq!(read2.payload, responder_payload);
        assert!(initiator.is_ready().expect("initiator ready"));
        assert!(responder.is_ready().expect("responder ready"));
    }
}
