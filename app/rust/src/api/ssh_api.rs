//! FFI surface for SSH.
//!
//! Wave 2 starts a connection, stops at the server's host key, answers the
//! decision, probes a fingerprint and closes. Wave 3 authenticates with a
//! password or a private key. Wave 4 opens exec and direct-tcpip channels and
//! streams their bytes.
//!
//! TODO(wave-5): run flutter_rust_bridge codegen.

use std::time::Duration;

use crate::ssh::{self, ChannelEvent, HostKeyInfo, HostKeyRequest, SshError};

pub use crate::ssh::{SshSession, SshStage};

/// Connect, run version exchange and key exchange, and stop at the server's
/// host key. The returned request must be answered with
/// [`ssh_host_key_decision`]; no authentication message is sent before that.
pub fn ssh_begin_host_key(
    host: String,
    port: u16,
    connect_timeout_ms: u64,
    handshake_timeout_ms: u64,
) -> Result<HostKeyRequest, SshError> {
    ssh::begin_host_key(
        &host,
        port,
        Duration::from_millis(connect_timeout_ms),
        Duration::from_millis(handshake_timeout_ms),
    )
}

/// Read the server's host key and drop the connection without authenticating.
pub fn ssh_probe_host_key(
    host: String,
    port: u16,
    connect_timeout_ms: u64,
    handshake_timeout_ms: u64,
) -> Result<HostKeyInfo, SshError> {
    ssh::probe_host_key(
        &host,
        port,
        Duration::from_millis(connect_timeout_ms),
        Duration::from_millis(handshake_timeout_ms),
    )
}

/// Answer the host-key prompt. `allow = false` closes the attempt and fails
/// with [`SshError::HostKeyRejected`]; `allow = true` moves it to the
/// authentication stage.
pub fn ssh_host_key_decision(request_id: u64, kex_id: u64, allow: bool) -> Result<(), SshError> {
    ssh::host_key_decision(request_id, kex_id, allow)
}

/// Authenticate with a password. The server may answer through
/// `keyboard-interactive`; the same password is used for password prompts.
/// Fails with [`SshError::HandshakeOrder`] unless the host key was allowed
/// first, and with [`SshError::Auth`] when the server refuses the credentials.
pub fn ssh_authenticate_password(
    session_id: u64,
    username: String,
    password: String,
    timeout_ms: u64,
) -> Result<(), SshError> {
    ssh::authenticate_password(
        session_id,
        &username,
        password,
        Duration::from_millis(timeout_ms),
    )
}

/// Authenticate with a PEM private key and an optional passphrase.
///
/// The key is parsed and decrypted before any request is sent, so a bad key
/// fails with [`SshError::PrivateKey`] without touching the connection. The
/// error text never contains the key or the passphrase.
pub fn ssh_authenticate_public_key(
    session_id: u64,
    username: String,
    private_key_pem: String,
    passphrase: Option<String>,
    timeout_ms: u64,
) -> Result<(), SshError> {
    ssh::authenticate_public_key(
        session_id,
        &username,
        private_key_pem,
        passphrase,
        Duration::from_millis(timeout_ms),
    )
}

/// Open an exec channel and send `command`. The open honours `timeout_ms`;
/// the returned id stays valid until [`ssh_channel_close`] or [`ssh_close`].
pub fn ssh_open_exec(
    session_id: u64,
    command: String,
    timeout_ms: u64,
) -> Result<u64, SshError> {
    ssh::open_exec(session_id, &command, Duration::from_millis(timeout_ms))
}

/// Read one event from a channel. `max_bytes` is clamped to `1..=65536`.
///
/// Events arrive in this order: stdout bytes, then stderr bytes, then the exit
/// status, then [`ChannelEvent::Eof`], then [`ChannelEvent::Close`]. stderr is
/// drained after stdout ends. A closed channel fails with
/// [`SshError::ChannelClosed`]. The read has no deadline: `puressh` 0.2.9 has
/// no non-blocking channel read, so a silent channel keeps this call waiting.
pub fn ssh_channel_read(
    session_id: u64,
    channel_id: u64,
    max_bytes: u32,
) -> Result<ChannelEvent, SshError> {
    ssh::channel_read(session_id, channel_id, max_bytes)
}

/// Write bytes to a channel, respecting SSH flow-control credit.
pub fn ssh_channel_write(
    session_id: u64,
    channel_id: u64,
    data: Vec<u8>,
) -> Result<(), SshError> {
    ssh::channel_write(session_id, channel_id, &data)
}

/// Send EOF without closing the channel: the remote can still send its
/// remaining output, which [`ssh_channel_read`] keeps returning. Sending EOF
/// twice is harmless.
pub fn ssh_channel_send_eof(session_id: u64, channel_id: u64) -> Result<(), SshError> {
    ssh::channel_send_eof(session_id, channel_id)
}

/// Close a channel. Closing an already removed channel fails with
/// [`SshError::ChannelClosed`].
pub fn ssh_channel_close(session_id: u64, channel_id: u64) -> Result<(), SshError> {
    ssh::channel_close(session_id, channel_id)
}

/// Open a direct-tcpip channel. The origin port is reported as 0 (this client
/// does not listen for the forwarded connection). The open honours
/// `timeout_ms`. A server refusal has no recoverable reason code with
/// `puressh` 0.2.9 (the high-level open discards `SSH_MSG_CHANNEL_OPEN_FAILURE`'s
/// reason), so it is reported as [`SshError::Internal`], not
/// [`SshError::TunnelRefused`].
pub fn ssh_open_direct_tcpip(
    session_id: u64,
    target_host: String,
    target_port: u16,
    origin_host: String,
    timeout_ms: u64,
) -> Result<u64, SshError> {
    ssh::open_direct_tcpip(
        session_id,
        &target_host,
        target_port,
        &origin_host,
        Duration::from_millis(timeout_ms),
    )
}

/// Send a keepalive global request and wait for the server's reply. A reply —
/// success, or the failure OpenSSH sends because it does not know the request —
/// proves the connection is alive. `timeout_ms` bounds the wait.
pub fn ssh_ping(session_id: u64, timeout_ms: u64) -> Result<(), SshError> {
    ssh::ping(session_id, Duration::from_millis(timeout_ms))
}

/// Close a session. Idempotent.
pub fn ssh_close(request_id: u64) -> Result<(), SshError> {
    ssh::close(request_id)
}
