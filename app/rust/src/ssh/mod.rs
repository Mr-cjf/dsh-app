//! SSH transport boundary for the Rust core.
//!
//! Wave 1 fixed the vocabulary; Wave 2 puts a real transport behind it. The
//! connection stops as soon as the key exchange has produced the server's
//! host key: nothing in this module sends `SSH_MSG_USERAUTH_REQUEST` until the
//! caller allows the fingerprint. Wave 3 adds password and public-key
//! authentication. Wave 4 opens exec and direct-tcpip channels and streams
//! their bytes; writes use SSH flow-control credit.
//!
//! Two `puressh` 0.2.9 gaps are reported instead of papered over: a
//! `direct-tcpip` refusal loses the server's reason code, and a blocking
//! channel read cannot be given a deadline (only channel opens can). See
//! [`channel`].
//!
//! TODO(wave-5): flutter_rust_bridge codegen for `api/ssh_api.rs`.

mod auth;
// `pub` because the generated `frb_generated.rs` refers to
// `crate::ssh::channel::ChannelEvent` by its defining path; `ssh` itself stays
// crate-private, so nothing leaks outside the crate.
pub mod channel;
mod hostkey;
mod session;
mod transport;

pub use channel::{
    channel_close, channel_read, channel_send_eof, channel_write, open_direct_tcpip, open_exec,
    ChannelEvent,
};
pub use session::{
    authenticate_password, authenticate_public_key, begin_host_key, close, host_key_decision,
    ping, probe_host_key, SshSession,
};

/// How far one SSH connection attempt has progressed.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SshStage {
    /// No connection attempt has started.
    Idle,
    /// The TCP socket is being opened.
    TcpConnecting,
    /// Key exchange is running; the host key is not decided yet.
    Handshake,
    /// Waiting for the user's decision on a [`HostKeyRequest`].
    HostKeyPending,
    /// Credentials are being checked.
    Authenticating,
    /// The session is usable; channels may be opened.
    Ready,
    /// The session ended and cannot be reused.
    Closed,
}

/// Why an SSH operation failed.
///
/// Every variant is a distinct outcome the caller has to handle. None of them
/// is retried automatically.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SshError {
    /// The TCP connection could not be established.
    Tcp(String),
    /// Version exchange or key exchange failed.
    Handshake(String),
    /// An operation ran out of order: authentication before the host key was
    /// allowed, or a channel before the session was ready.
    HandshakeOrder(String),
    /// Authentication was refused.
    Auth(String),
    /// The private key could not be parsed or decrypted. The text never
    /// contains the key material or the passphrase.
    PrivateKey(String),
    /// The server presented a key that differs from the stored one.
    HostKeyMismatch {
        /// Fingerprint stored for this host.
        expected: String,
        /// Fingerprint the server presented now.
        actual: String,
    },
    /// The user rejected the host key.
    HostKeyRejected,
    /// The attempt ended before a host-key decision was made.
    HostKeyUnverified,
    /// The server refused to open the forwarding listener.
    TunnelRefused,
    /// The attempt ran out of its deadline.
    Timeout,
    /// The caller cancelled the attempt.
    Cancelled,
    /// Socket I/O failed after the connection was up.
    Io(String),
    /// The session does not exist or was already closed.
    SessionClosed,
    /// The channel does not exist or was already closed.
    ChannelClosed,
    /// An internal invariant failed: a bug in this crate, or a request that
    /// no longer matches any live session (expired decision, stale id).
    Internal(String),
}

/// A server key waiting for the user's decision.
///
/// The UI answers with both ids. `kex_id` is minted per connection attempt, so
/// a decision made for an old attempt can never be applied to a newer one.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HostKeyRequest {
    /// Identifies this prompt among the requests the UI currently holds. It
    /// is also the session handle for [`host_key_decision`] and [`close`].
    pub request_id: u64,
    /// Identifies the connection attempt the prompt belongs to.
    pub kex_id: u64,
    /// Algorithm name reported by the server, e.g. `ssh-ed25519`.
    pub key_type: String,
    /// SHA256 fingerprint in `SHA256:<base64>` form, without `=` padding.
    pub fingerprint: String,
}

/// The host key a probe collected, without a live session behind it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HostKeyInfo {
    /// Algorithm name reported by the server, e.g. `ssh-ed25519`.
    pub key_type: String,
    /// SHA256 fingerprint in `SHA256:<base64>` form, without `=` padding.
    pub fingerprint: String,
}
