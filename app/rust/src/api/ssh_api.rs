//! FFI surface for SSH.
//!
//! Every call that can wait on the network is `async` and awaits the `ssh`
//! layer directly: Dart gets a future the runtime completes, not a thread-pool
//! slot parked on a socket. Only the short, already-synchronous operations
//! ([`SshCancel`], budget reserve/submit/release) are `#[frb(sync)]`.
//!
//! Long waits take the same [`SshCancel`] handle, so cancelling it releases all
//! of them at once — including [`ssh_close`] and [`ssh_channel_release`] while
//! reads are still pending. Callers must not paper over a stuck wait with a
//! Dart-side timeout.
//!
//! Key material crosses the boundary once: [`ssh_prepare_private_key`] parses it
//! before the connection is opened, and [`ssh_authenticate_prepared_public_key`]
//! hands the prepared signer over exactly once.
//!
//! TODO(wave-5): run flutter_rust_bridge codegen for this file.

use std::sync::Mutex;
use std::time::Duration;

use crate::ssh::{
    self, Cancel, ChannelEvent, HostKeyInfo, HostKeyRequest, PreparedPrivateKey, SshError,
    WritePermit,
};

/// Cancellation token shared by every wait of one connection.
///
/// Pass the same handle to each call; cloning on the Dart side is neither
/// needed nor useful. [`cancel`](Self::cancel) is synchronous and idempotent: it
/// only flips the flag, it never waits for the waits it releases.
#[flutter_rust_bridge::frb(opaque)]
pub struct SshCancel {
    inner: Cancel,
}

impl Default for SshCancel {
    fn default() -> Self {
        Self::new()
    }
}

impl SshCancel {
    /// A fresh, uncancelled token.
    #[flutter_rust_bridge::frb(sync)]
    pub fn new() -> Self {
        Self {
            inner: Cancel::new(),
        }
    }

    /// Cancel every wait that uses this token. Idempotent.
    #[flutter_rust_bridge::frb(sync)]
    pub fn cancel(&self) {
        self.inner.cancel();
    }

    /// Whether [`cancel`](Self::cancel) was already called.
    #[flutter_rust_bridge::frb(sync)]
    pub fn is_cancelled(&self) -> bool {
        self.inner.is_cancelled()
    }

    /// The token the `ssh` layer waits on.
    fn token(&self) -> &Cancel {
        &self.inner
    }
}

/// A parsed private key, prepared before the connection is opened.
///
/// Parsing runs off the async runtime (see [`ssh_prepare_private_key`]), so a
/// bad key or passphrase is reported with [`SshError::PrivateKey`] before any
/// TCP connect and the PEM never crosses the boundary a second time. The handle
/// is single-use: a successful handoff to
/// [`ssh_authenticate_prepared_public_key`] takes the signer out, and a repeat
/// call fails with [`SshError::HandshakeOrder`] instead of parsing again.
#[flutter_rust_bridge::frb(opaque)]
pub struct SshPreparedKey {
    inner: Mutex<Option<PreparedPrivateKey>>,
}

impl SshPreparedKey {
    /// Take the signer out of the handle. Succeeds at most once.
    fn take(&self) -> Result<PreparedPrivateKey, SshError> {
        let mut slot = self
            .inner
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        slot.take().ok_or_else(|| {
            SshError::HandshakeOrder("prepared private key was already used".to_owned())
        })
    }
}

/// One reserved write block.
///
/// Single-use: [`ssh_write_submit`] claims it. Dropping it before submit
/// releases the reservation at once, so a caller that gives up does not hold
/// budget until the session ends.
#[flutter_rust_bridge::frb(opaque)]
pub struct SshWritePermit {
    inner: WritePermit,
}

/// How a session ended, as the first terminal cause it observed.
pub struct SshSessionTerminal {
    /// Terminal cause; repeated waits report the same one.
    pub cause: SshError,
}

/// Parse and decrypt a private key for [`ssh_authenticate_prepared_public_key`].
///
/// Plain (neither `async` nor `sync`): flutter_rust_bridge runs it on its worker
/// pool, never on the async runtime, and the parse is bounded CPU work. Await
/// this before opening the connection — the parsed signer is what the later
/// authentication consumes, so the PEM is not parsed behind the socket.
///
/// Fails with [`SshError::PrivateKey`]; the message never contains the key or
/// the passphrase.
pub fn ssh_prepare_private_key(
    private_key_pem: String,
    passphrase: Option<String>,
) -> Result<SshPreparedKey, SshError> {
    let key = ssh::prepare_private_key(&private_key_pem, passphrase.as_deref())?;
    Ok(SshPreparedKey {
        inner: Mutex::new(Some(key)),
    })
}

/// Connect, run version exchange and key exchange, and stop at the server's
/// host key. The returned request must be answered with
/// [`ssh_host_key_decision`]; no authentication message is sent before that.
pub async fn ssh_begin_host_key(
    host: String,
    port: u16,
    connect_timeout_ms: u64,
    handshake_timeout_ms: u64,
    cancel: &SshCancel,
) -> Result<HostKeyRequest, SshError> {
    ssh::begin_host_key(
        &host,
        port,
        Duration::from_millis(connect_timeout_ms),
        Duration::from_millis(handshake_timeout_ms),
        cancel.token(),
    )
    .await
}

/// [`ssh_begin_host_key`] with compression chosen by the caller.
pub async fn ssh_begin_host_key_with(
    host: String,
    port: u16,
    connect_timeout_ms: u64,
    handshake_timeout_ms: u64,
    compress: bool,
    cancel: &SshCancel,
) -> Result<HostKeyRequest, SshError> {
    ssh::begin_host_key_with(
        &host,
        port,
        Duration::from_millis(connect_timeout_ms),
        Duration::from_millis(handshake_timeout_ms),
        compress,
        cancel.token(),
    )
    .await
}

/// Read the server's host key and drop the connection without authenticating.
pub async fn ssh_probe_host_key(
    host: String,
    port: u16,
    connect_timeout_ms: u64,
    handshake_timeout_ms: u64,
    cancel: &SshCancel,
) -> Result<HostKeyInfo, SshError> {
    ssh::probe_host_key(
        &host,
        port,
        Duration::from_millis(connect_timeout_ms),
        Duration::from_millis(handshake_timeout_ms),
        cancel.token(),
    )
    .await
}

/// [`ssh_probe_host_key`] with compression chosen by the caller.
pub async fn ssh_probe_host_key_with(
    host: String,
    port: u16,
    connect_timeout_ms: u64,
    handshake_timeout_ms: u64,
    compress: bool,
    cancel: &SshCancel,
) -> Result<HostKeyInfo, SshError> {
    ssh::probe_host_key_with(
        &host,
        port,
        Duration::from_millis(connect_timeout_ms),
        Duration::from_millis(handshake_timeout_ms),
        compress,
        cancel.token(),
    )
    .await
}

/// Answer the host-key prompt. `allow = false` closes the attempt and fails
/// with [`SshError::HostKeyRejected`]; `allow = true` moves it to the
/// authentication stage.
pub async fn ssh_host_key_decision(
    request_id: u64,
    kex_id: u64,
    allow: bool,
    cancel: &SshCancel,
) -> Result<(), SshError> {
    ssh::host_key_decision(request_id, kex_id, allow, cancel.token()).await
}

/// Authenticate with a password. The server may answer through
/// `keyboard-interactive`; the same password is used for password prompts.
/// Fails with [`SshError::HandshakeOrder`] unless the host key was allowed
/// first, and with [`SshError::Auth`] when the server refuses the credentials.
pub async fn ssh_authenticate_password(
    session_id: u64,
    username: String,
    password: String,
    timeout_ms: u64,
    cancel: &SshCancel,
) -> Result<(), SshError> {
    ssh::authenticate_password(
        session_id,
        &username,
        password,
        Duration::from_millis(timeout_ms),
        cancel.token(),
    )
    .await
}

/// Authenticate with a key prepared by [`ssh_prepare_private_key`].
///
/// The signer is consumed here: a second call with the same handle fails with
/// [`SshError::HandshakeOrder`] and never parses the PEM again.
pub async fn ssh_authenticate_prepared_public_key(
    session_id: u64,
    username: String,
    key: &SshPreparedKey,
    timeout_ms: u64,
    cancel: &SshCancel,
) -> Result<(), SshError> {
    ssh::authenticate_prepared_public_key(
        session_id,
        &username,
        key.take()?,
        Duration::from_millis(timeout_ms),
        cancel.token(),
    )
    .await
}

/// Open an exec channel and send `command`. The open honours `timeout_ms`;
/// the returned id stays valid until [`ssh_channel_release`] or [`ssh_close`].
pub async fn ssh_open_exec(
    session_id: u64,
    command: String,
    timeout_ms: u64,
    cancel: &SshCancel,
) -> Result<u64, SshError> {
    ssh::open_exec(
        session_id,
        &command,
        Duration::from_millis(timeout_ms),
        cancel.token(),
    )
    .await
}

/// Open a direct-tcpip channel. The origin port is reported as 0 (this client
/// does not listen for the forwarded connection). The open honours
/// `timeout_ms`.
pub async fn ssh_open_direct_tcpip(
    session_id: u64,
    target_host: String,
    target_port: u16,
    origin_host: String,
    timeout_ms: u64,
    cancel: &SshCancel,
) -> Result<u64, SshError> {
    ssh::open_direct_tcpip(
        session_id,
        &target_host,
        target_port,
        &origin_host,
        Duration::from_millis(timeout_ms),
        cancel.token(),
    )
    .await
}

/// Take the next event for one channel. `max_bytes` is clamped to `1..=65536`.
///
/// Events arrive in this order: stdout bytes, then stderr bytes, then the exit
/// status, then [`ChannelEvent::Eof`], then [`ChannelEvent::Close`]. A closed
/// channel fails with [`SshError::ChannelClosed`]. The wait has no deadline of
/// its own: only `cancel` (or the session ending) ends it. Cancelling does not
/// consume an event, so the next read still returns the same frame.
pub async fn ssh_channel_read(
    session_id: u64,
    channel_id: u64,
    max_bytes: u32,
    cancel: &SshCancel,
) -> Result<ChannelEvent, SshError> {
    ssh::channel_read(session_id, channel_id, max_bytes, cancel.token()).await
}

/// Reserve write budget for one block. Synchronous: it must run before the
/// payload is copied across the boundary, so an oversized or over-budget write
/// is refused without allocating. `len` must be `<= ssh_max_write_bytes()` and
/// must equal the length later passed to [`ssh_write_submit`].
///
/// Fails with [`SshError::WriteTooLarge`] when the block exceeds the maximum and
/// with [`SshError::BudgetWouldBlock`] when there is no room right now; use
/// [`ssh_write_reserve_wait`] to wait for room instead.
#[flutter_rust_bridge::frb(sync)]
pub fn ssh_write_reserve(
    session_id: u64,
    channel_id: u64,
    len: usize,
) -> Result<SshWritePermit, SshError> {
    let permit = ssh::write_reserve(session_id, channel_id, len)?;
    Ok(SshWritePermit { inner: permit })
}

/// [`ssh_write_reserve`], waiting for budget room on `cancel` instead of
/// failing with [`SshError::BudgetWouldBlock`].
pub async fn ssh_write_reserve_wait(
    session_id: u64,
    channel_id: u64,
    len: usize,
    cancel: &SshCancel,
) -> Result<SshWritePermit, SshError> {
    let permit = ssh::write_reserve_wait(session_id, channel_id, len, cancel.token()).await?;
    Ok(SshWritePermit { inner: permit })
}

/// Submit the reserved block. Synchronous, and it copies `data` at the call:
/// `data.len()` must equal the length the permit was reserved for, so the copy
/// is bounded by [`ssh_max_write_bytes`] and never by what Dart happens to send.
///
/// The permit is claimed here; a second submit with the same permit fails.
///
/// Cancelling [`ssh_write_wait`] only withdraws that wait: bytes the session
/// already accepted are not lost.
#[flutter_rust_bridge::frb(sync)]
pub fn ssh_write_submit(permit: &SshWritePermit, data: Vec<u8>) -> Result<(), SshError> {
    ssh::write_submit(&permit.inner, data)
}

/// Wait until the submitted block was accepted by the server.
pub async fn ssh_write_wait(permit: &SshWritePermit, cancel: &SshCancel) -> Result<(), SshError> {
    ssh::write_wait(&permit.inner, cancel.token()).await
}

/// Send EOF without closing the channel: the remote can still send its
/// remaining output, which [`ssh_channel_read`] keeps returning. Sending EOF
/// twice is harmless.
pub async fn ssh_channel_send_eof(
    session_id: u64,
    channel_id: u64,
    cancel: &SshCancel,
) -> Result<(), SshError> {
    ssh::channel_send_eof(session_id, channel_id, cancel.token()).await
}

/// Close a channel. Closing an already removed channel fails with
/// [`SshError::ChannelClosed`].
pub async fn ssh_channel_close(
    session_id: u64,
    channel_id: u64,
    cancel: &SshCancel,
) -> Result<(), SshError> {
    ssh::channel_close(session_id, channel_id, cancel.token()).await
}

/// Drop a channel from the registry. Synchronous and final: nothing can address
/// the channel afterwards.
#[flutter_rust_bridge::frb(sync)]
pub fn ssh_channel_release(session_id: u64, channel_id: u64) {
    ssh::channel_release(session_id, channel_id);
}

/// Wait for the channel to close and report its exit status, if the server sent
/// one.
///
/// Safe to call after [`ssh_channel_read`] already returned `Close`: the status
/// is kept, not consumed, and a late wait after session teardown still reports
/// it because the queue survives until [`ssh_channel_release`].
pub async fn ssh_channel_wait_closed(
    session_id: u64,
    channel_id: u64,
    cancel: &SshCancel,
) -> Result<Option<u32>, SshError> {
    ssh::channel_wait_closed(session_id, channel_id, cancel.token()).await
}

/// Wait for the session to end and report its first terminal cause.
///
/// The cause is persistent: a second wait returns the same one, and a wait that
/// starts after the session already ended returns at once instead of failing
/// with [`SshError::SessionClosed`].
pub async fn ssh_session_wait_closed(
    session_id: u64,
    cancel: &SshCancel,
) -> Result<SshSessionTerminal, SshError> {
    let terminal = ssh::session_wait_closed(session_id, cancel.token()).await?;
    Ok(SshSessionTerminal {
        cause: terminal.cause,
    })
}

/// Send a keepalive global request and wait for the server's reply. A reply —
/// success, or the failure OpenSSH sends because it does not know the request —
/// proves the connection is alive. `timeout_ms` bounds the wait.
pub async fn ssh_ping(
    session_id: u64,
    timeout_ms: u64,
    cancel: &SshCancel,
) -> Result<(), SshError> {
    ssh::ping(
        session_id,
        Duration::from_millis(timeout_ms),
        cancel.token(),
    )
    .await
}

/// Close a session and stop its actor. Idempotent, and it releases every
/// blocked read, wait and pending reply with one terminal cause. It does not
/// remove the registry entry; call [`ssh_session_release`] for that.
///
/// `cancel` only withdraws this wait — the teardown it triggered still runs.
pub async fn ssh_close(request_id: u64, cancel: &SshCancel) -> Result<(), SshError> {
    ssh::close(request_id, cancel.token()).await
}

/// Remove a session from the registry and stop its actor. Synchronous: this is
/// the only path that frees the id, and nothing can address it afterwards.
#[flutter_rust_bridge::frb(sync)]
pub fn ssh_session_release(session_id: u64) {
    ssh::session_release(session_id);
}

/// Bytes one [`ssh_write_reserve`] may carry. Larger blocks must be split.
#[flutter_rust_bridge::frb(sync)]
pub fn ssh_max_write_bytes() -> u64 {
    ssh::MAX_WRITE_BYTES as u64
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cancel_is_idempotent_and_shared_by_every_wait() {
        let cancel = SshCancel::new();
        assert!(!cancel.is_cancelled());
        cancel.cancel();
        cancel.cancel();
        assert!(cancel.is_cancelled());
        // Every wait holds this one token, so the flip is visible from it.
        assert!(cancel.token().is_cancelled());
    }

    #[test]
    fn prepared_key_handoff_is_single_use() {
        let key = SshPreparedKey {
            inner: Mutex::new(None),
        };
        match key.take() {
            Err(SshError::HandshakeOrder(message)) => {
                assert!(message.contains("already used"), "unexpected text: {message}");
            }
            other => panic!("expected HandshakeOrder, got {other:?}"),
        }
    }
}
