//! SSH transport boundary for the Rust core.
//!
//! One connection attempt is one actor thread (see [`actor`]). The actor owns
//! the socket, the sans-IO `puressh::driver::ClientDriver`, the SSH connection
//! state and the authentication state machine; every other thread only sends
//! commands and reads what the actor publishes. No call in this module holds a
//! lock across socket I/O.
//!
//! The connection stops as soon as the key exchange has produced the server's
//! host key: nothing here sends `SSH_MSG_USERAUTH_REQUEST` until the caller
//! allows the fingerprint, and every later key exchange re-checks that the
//! server presents the same key.
//!
//! Channel bytes are delivered through one bounded queue per channel, in
//! arrival order and with stdout/stderr kept apart by tag. The SSH window
//! credit is only returned when the consumer takes a frame off that queue, so a
//! paused tunnel stops the server rather than buffering without limit.
//!
//! Two `puressh` 0.2.9 gaps remain upstream and are reported, not papered over:
//! `hostkey::host_key_verify_by_name` is crate-private (this crate dispatches
//! on the algorithm name itself) and the mio-backed client loop needs the `mio`
//! feature, which is not enabled (the actor drives the socket itself).
//!
//! TODO(wave-5): flutter_rust_bridge codegen for `api/ssh_api.rs`.

mod actor;
mod auth;
pub(crate) mod budget;
pub(crate) mod cancel;
// `pub` because the generated `frb_generated.rs` refers to
// `crate::ssh::channel::ChannelEvent` by its defining path; `ssh` itself stays
// crate-private, so nothing leaks outside the crate.
pub mod channel;
pub mod contract;
mod hostkey;
mod hub;
mod session;
mod transport;
mod write;

pub use auth::{prepare_private_key, PreparedPrivateKey};
pub use cancel::Cancel;
pub use channel::ChannelEvent;
pub use write::WritePermit;
pub use session::{
    authenticate_password, authenticate_prepared_public_key, begin_host_key, begin_host_key_with,
    channel_close, channel_read, channel_release, channel_send_eof, channel_wait_closed, close,
    host_key_decision, open_direct_tcpip, open_exec, ping, probe_host_key, probe_host_key_with,
    session_release, session_wait_closed, write_reserve, write_reserve_wait, write_submit,
    write_wait, MAX_WRITE_BYTES,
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
    /// Another read already holds this channel. At most one reader may wait on
    /// a channel at a time so frames are never handed out twice.
    ChannelBusy,
    /// A write block was larger than [`budget::WRITE_BLOCK_MAX`].
    WriteTooLarge {
        /// Largest accepted block, in bytes.
        limit: usize,
        /// Size the caller asked for, in bytes.
        requested: usize,
    },
    /// The bounded write budget has no room for this block right now. Wait for
    /// [`crate::ssh::write_wait`] to report readiness instead of retrying in a
    /// loop.
    BudgetWouldBlock,
    /// An internal invariant failed: a bug in this crate, or a request that
    /// no longer matches any live session (expired decision, stale id).
    Internal(String),
}

/// How a session ended, kept after the live handle is gone.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SessionTerminal {
    /// First cause that ended the session. Later failures never replace it.
    pub cause: SshError,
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
