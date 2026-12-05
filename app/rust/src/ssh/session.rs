//! Live SSH sessions.
//!
//! One connection attempt owns one actor thread (see [`super::actor`]). This
//! module is the small registry in front of it: it maps the `request_id` /
//! `session_id` the FFI layer already knows to that actor, and forwards calls
//! without ever holding a lock across socket I/O.
//!
//! `request_id` and `session_id` are the same number: `begin_host_key` hands it
//! back inside `HostKeyRequest`, and every later call uses it.
//!
//! Every waiting entry point here is `async` and takes a [`Cancel`] token, so a
//! caller parked on a handshake, an authentication, an open, a read or a close
//! never occupies an FFI worker and can always withdraw the *wait*. Withdrawing
//! a read never consumes an event; withdrawing a write wait never discards
//! bytes the actor already accepted.
//!
//! A session is removed from the registry only by [`session_release`]. After
//! [`close`] the entry stays, so a late `channel_wait_closed` or
//! [`session_wait_closed`] still reports the first terminal cause instead of
//! `SessionClosed` — the cause outlives the live map on purpose.

use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, OnceLock};
use std::time::Duration;

use super::actor::{ActorHandle, OpenKind};
use super::auth;
use super::budget;
use super::cancel::Cancel;
use super::channel::{bounded_len, ChannelEvent, ChannelQueue};
use super::hub::Hub;
use super::write::{self, WritePermit};
use super::{HostKeyInfo, HostKeyRequest, PreparedPrivateKey, SessionTerminal, SshError, SshStage};

fn sessions() -> &'static Mutex<HashMap<u64, Arc<SshSession>>> {
    static SESSIONS: OnceLock<Mutex<HashMap<u64, Arc<SshSession>>>> = OnceLock::new();
    SESSIONS.get_or_init(|| Mutex::new(HashMap::new()))
}

fn lock_sessions() -> MutexGuard<'static, HashMap<u64, Arc<SshSession>>> {
    sessions()
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

fn next_id() -> u64 {
    static NEXT_ID: AtomicU64 = AtomicU64::new(1);
    NEXT_ID.fetch_add(1, Ordering::Relaxed)
}

/// One connection attempt: an actor thread plus the state it publishes.
///
/// Opaque by design: the FFI layer refers to it by id, so no socket or
/// `puressh` type crosses the boundary.
pub struct SshSession {
    actor: ActorHandle,
    hub: Arc<Hub>,
}

impl SshSession {
    fn stage(&self) -> SshStage {
        self.hub.stage()
    }
}

/// A channel is usable only after authentication finished.
pub(crate) fn ready_check(stage: SshStage, session_id: u64) -> Result<(), SshError> {
    match stage {
        SshStage::Ready => Ok(()),
        SshStage::Closed => Err(SshError::SessionClosed),
        _ => Err(SshError::HandshakeOrder(format!(
            "session {session_id} is not authenticated"
        ))),
    }
}

/// Authentication is only allowed after the caller approved the host key.
pub(crate) fn auth_order_check(stage: SshStage) -> Result<(), SshError> {
    match stage {
        SshStage::Authenticating => Ok(()),
        SshStage::Closed => Err(SshError::SessionClosed),
        _ => Err(SshError::HandshakeOrder(
            "authentication requires an allowed host key".to_string(),
        )),
    }
}

/// Look up a session that finished authentication.
fn session_handle(session_id: u64) -> Result<Arc<SshSession>, SshError> {
    let session = session_any(session_id)?;
    ready_check(session.stage(), session_id)?;
    Ok(session)
}

fn session_any(session_id: u64) -> Result<Arc<SshSession>, SshError> {
    lock_sessions()
        .get(&session_id)
        .cloned()
        .ok_or(SshError::SessionClosed)
}

fn session_for_auth(session_id: u64) -> Result<Arc<SshSession>, SshError> {
    let session = session_any(session_id)?;
    auth_order_check(session.stage())?;
    Ok(session)
}

/// Read-side lookup that still works after the session closed, so the last
/// events and the terminal cause stay reachable until an explicit release.
fn session_for_io(session_id: u64) -> Result<Arc<SshSession>, SshError> {
    let session = session_any(session_id)?;
    if matches!(session.stage(), SshStage::Closed) {
        return Ok(session);
    }
    ready_check(session.stage(), session_id)?;
    Ok(session)
}

fn channel_queue(session: &SshSession, channel_id: u64) -> Result<Arc<ChannelQueue>, SshError> {
    session.hub.channel(channel_id).ok_or(SshError::ChannelClosed)
}

/// Connect, run the key exchange and stop at the server's host key.
///
/// No `ssh-userauth` message is sent on this path: the actor only starts
/// authentication when its command queue receives [`authenticate_password`] or
/// [`authenticate_public_key`], and both refuse unless the host key was
/// approved first.
pub async fn begin_host_key(
    host: &str,
    port: u16,
    connect_timeout: Duration,
    handshake_timeout: Duration,
    cancel: &Cancel,
) -> Result<HostKeyRequest, SshError> {
    begin_host_key_with(
        host,
        port,
        connect_timeout,
        handshake_timeout,
        true,
        cancel,
    )
    .await
}

/// [`begin_host_key`], with compression chosen by the caller.
pub async fn begin_host_key_with(
    host: &str,
    port: u16,
    connect_timeout: Duration,
    handshake_timeout: Duration,
    compress: bool,
    cancel: &Cancel,
) -> Result<HostKeyRequest, SshError> {
    let handshake_timeout = handshake_timeout.max(Duration::from_millis(1));
    let request_id = next_id();
    let kex_id = next_id();
    let actor = ActorHandle::spawn(
        host.to_owned(),
        port,
        kex_id,
        compress,
        connect_timeout,
        handshake_timeout,
        cancel,
    )
    .await;
    let hub = actor.hub();
    let info = match hub.wait_host_key(handshake_timeout, cancel).await {
        Ok(info) => info,
        Err(error) => {
            // Cancelling mid-handshake must not leave a thread behind; the
            // connection has no session id yet, so nothing else can close it.
            // The teardown is triggered by `terminate` and awaited on the
            // caller's token; its own error never replaces `error`.
            actor.terminate(SshError::Cancelled);
            let _ = actor.shutdown(cancel).await;
            return Err(error);
        }
    };
    let session = Arc::new(SshSession { actor, hub });
    lock_sessions().insert(request_id, session);
    Ok(HostKeyRequest {
        request_id,
        kex_id,
        key_type: info.key_type,
        fingerprint: info.fingerprint,
    })
}

/// Read the server's host key and drop the connection: this path exists to
/// collect the fingerprint, never to authenticate.
pub async fn probe_host_key(
    host: &str,
    port: u16,
    connect_timeout: Duration,
    handshake_timeout: Duration,
    cancel: &Cancel,
) -> Result<HostKeyInfo, SshError> {
    probe_host_key_with(
        host,
        port,
        connect_timeout,
        handshake_timeout,
        true,
        cancel,
    )
    .await
}

/// [`probe_host_key`], with compression chosen by the caller.
pub async fn probe_host_key_with(
    host: &str,
    port: u16,
    connect_timeout: Duration,
    handshake_timeout: Duration,
    compress: bool,
    cancel: &Cancel,
) -> Result<HostKeyInfo, SshError> {
    let handshake_timeout = handshake_timeout.max(Duration::from_millis(1));
    let actor = ActorHandle::spawn(
        host.to_owned(),
        port,
        next_id(),
        compress,
        connect_timeout,
        handshake_timeout,
        cancel,
    )
    .await;
    let result = actor.hub().wait_host_key(handshake_timeout, cancel).await;
    if result.is_err() {
        actor.terminate(SshError::Cancelled);
    }
    // Teardown error is never allowed to replace the outcome the caller reads.
    let _ = actor.shutdown(cancel).await;
    result
}

/// Answer a pending [`HostKeyRequest`].
///
/// A decision is only applied to the exact attempt it was made for: an unknown
/// `request_id`, a different `kex_id`, or an attempt that already left the
/// pending stage fails without touching the session. Cancelling the wait ends
/// the attempt, because a half-decided connection cannot be reused.
pub async fn host_key_decision(
    request_id: u64,
    kex_id: u64,
    allow: bool,
    cancel: &Cancel,
) -> Result<(), SshError> {
    let session = match session_any(request_id) {
        Ok(session) => session,
        Err(_) => {
            return Err(SshError::Internal(format!(
                "host-key decision for unknown request {request_id}"
            )))
        }
    };
    session.actor.decide(kex_id, allow, cancel).await
}

/// Authenticate with a password, falling back to keyboard-interactive.
pub async fn authenticate_password(
    session_id: u64,
    username: &str,
    password: String,
    timeout: Duration,
    cancel: &Cancel,
) -> Result<(), SshError> {
    let session = session_for_auth(session_id)?;
    session
        .actor
        .authenticate_password(username, &password, timeout, cancel)
        .await
}

/// Authenticate with an already prepared private key.
///
/// The signer is parsed before this call (see [`prepare_private_key`]) and is
/// consumed here exactly once: the actor hands it to the native signer path and
/// drops it after the credential is used, so the PEM is never parsed a second
/// time behind the socket and no extra algorithm is added.
pub async fn authenticate_prepared_public_key(
    session_id: u64,
    username: &str,
    key: PreparedPrivateKey,
    timeout: Duration,
    cancel: &Cancel,
) -> Result<(), SshError> {
    let session = session_for_auth(session_id)?;
    session
        .actor
        .authenticate_public_key(username, key, timeout, cancel)
        .await
}

/// Authenticate with a private key.
///
/// The PEM is parsed **before** the session is touched, so a bad key fails
/// without any network traffic and the parsed signer is handed to the actor as
/// an opaque value that it drops once the credential is consumed. Kept for the
/// existing FFI shape; a caller that already holds a prepared key should use
/// [`authenticate_prepared_public_key`] instead of parsing again.
pub async fn authenticate_public_key(
    session_id: u64,
    username: &str,
    private_key_pem: String,
    passphrase: Option<String>,
    timeout: Duration,
    cancel: &Cancel,
) -> Result<(), SshError> {
    let key = auth::prepare_private_key(&private_key_pem, passphrase.as_deref())?;
    authenticate_prepared_public_key(session_id, username, key, timeout, cancel).await
}

/// Open an exec channel and run `command`. Returns the channel id.
pub async fn open_exec(
    session_id: u64,
    command: &str,
    timeout: Duration,
    cancel: &Cancel,
) -> Result<u64, SshError> {
    let session = session_handle(session_id)?;
    session
        .actor
        .open(
            OpenKind::Exec {
                command: command.to_owned(),
            },
            timeout,
            cancel,
        )
        .await
}

/// Open a `direct-tcpip` channel to `target_host:target_port`.
pub async fn open_direct_tcpip(
    session_id: u64,
    target_host: &str,
    target_port: u16,
    origin_host: &str,
    timeout: Duration,
    cancel: &Cancel,
) -> Result<u64, SshError> {
    let session = session_handle(session_id)?;
    session
        .actor
        .open(
            OpenKind::DirectTcpip {
                target_host: target_host.to_owned(),
                target_port,
                origin_host: origin_host.to_owned(),
            },
            timeout,
            cancel,
        )
        .await
}

/// Take the next event for one channel.
///
/// Only when bytes leave the queue is the SSH window credit returned, so a
/// consumer that stops reading stops the server too instead of buffering.
/// Cancelling withdraws the wait without consuming an event. At most one read
/// may wait per channel; a second concurrent one fails with
/// [`SshError::ChannelBusy`] instead of splitting the stream between readers.
pub async fn channel_read(
    session_id: u64,
    channel_id: u64,
    max_bytes: u32,
    cancel: &Cancel,
) -> Result<ChannelEvent, SshError> {
    let session = session_for_io(session_id)?;
    let queue = channel_queue(&session, channel_id)?;
    queue.pop_async(bounded_len(max_bytes), cancel).await
}

/// Take the budget for one block. Short and synchronous: it must be called
/// before the payload crosses the FFI boundary, so an oversized or
/// over-budget write is refused without allocating a copy.
pub fn write_reserve(
    session_id: u64,
    channel_id: u64,
    len: usize,
) -> Result<WritePermit, SshError> {
    let session = session_handle(session_id)?;
    if channel_queue(&session, channel_id).is_err() {
        return Err(SshError::ChannelClosed);
    }
    // The permit is bound to the session that reserved it; a clone of the
    // handle keeps that binding and the single-use state.
    write::write_reserve(session_id, channel_id, len)
}

/// Take the budget for one block, waiting for room instead of failing.
///
/// Same permit and same reservation as [`write_reserve`], but a block that does
/// not fit yet waits on the budget's release notification (no spin) on the
/// caller's `cancel`, and never holds a lock across the wait.
pub async fn write_reserve_wait(
    session_id: u64,
    channel_id: u64,
    len: usize,
    cancel: &Cancel,
) -> Result<WritePermit, SshError> {
    let session = session_handle(session_id)?;
    if channel_queue(&session, channel_id).is_err() {
        return Err(SshError::ChannelClosed);
    }
    write::write_reserve_wait(session_id, channel_id, len, cancel).await
}

/// Hand the block to the actor exactly once. The `Vec` is moved, not copied.
pub fn write_submit(permit: &WritePermit, data: Vec<u8>) -> Result<(), SshError> {
    let session = session_any(permit.session())?;
    let channel = permit.channel();
    write::write_submit(permit, data, move |data, sink| {
        session.actor.submit_write(channel, data, sink)
    })
}

/// Await the block's outcome. Cancelling only drops the subscription; bytes the
/// actor accepted are still written and still release their budget.
pub async fn write_wait(permit: &WritePermit, cancel: &Cancel) -> Result<(), SshError> {
    write::write_wait(permit, cancel).await
}

/// Half close the channel: the peer may still send its remaining output.
pub async fn channel_send_eof(
    session_id: u64,
    channel_id: u64,
    cancel: &Cancel,
) -> Result<(), SshError> {
    let session = session_any(session_id)?;
    session.actor.send_eof(channel_id, cancel).await
}

/// Close the channel. The terminal result stays readable until
/// [`channel_release`] is called.
pub async fn channel_close(
    session_id: u64,
    channel_id: u64,
    cancel: &Cancel,
) -> Result<(), SshError> {
    let session = session_any(session_id)?;
    session.actor.close_channel(channel_id, cancel).await
}

/// Drop the channel state once the caller is done with it.
pub fn channel_release(session_id: u64, channel_id: u64) {
    if let Ok(session) = session_any(session_id) {
        session.actor.release_channel(channel_id);
    }
}

/// Wait until the channel finishes, then report the status it exited with.
///
/// Safe to call after `channel_read` already returned `Close`: the status is
/// kept, not consumed, and a late wait after session teardown still reports it
/// because the queue survives until [`channel_release`].
pub async fn channel_wait_closed(
    session_id: u64,
    channel_id: u64,
    cancel: &Cancel,
) -> Result<Option<u32>, SshError> {
    let session = session_any(session_id)?;
    let queue = channel_queue(&session, channel_id)?;
    queue.wait_closed_async(cancel).await
}

/// Wait for the session to end and report its first terminal cause.
///
/// The cause is persistent: a second wait returns the same one, and a wait that
/// starts after the session already ended returns at once instead of failing
/// with `SessionClosed`.
pub async fn session_wait_closed(
    session_id: u64,
    cancel: &Cancel,
) -> Result<SessionTerminal, SshError> {
    let session = session_any(session_id)?;
    session.hub.wait_terminal(cancel).await
}

/// Round trip a keepalive request.
///
/// The call returns only after the server answered it, with either
/// `SSH_MSG_REQUEST_SUCCESS` or `SSH_MSG_REQUEST_FAILURE`; a bare send is not
/// treated as a successful probe. A ping carries no request id, so a timeout or
/// a cancelled wait ends the session: the answer could otherwise be mistaken for
/// the reply to the next keepalive.
pub async fn ping(session_id: u64, timeout: Duration, cancel: &Cancel) -> Result<(), SshError> {
    let session = session_handle(session_id)?;
    session.actor.ping(timeout, cancel).await
}

/// Close a session and stop its actor thread.
///
/// Idempotent, and it never removes the registry entry: every blocked reader,
/// wait and pending reply is released with one terminal cause, and a late
/// [`session_wait_closed`] still reports that cause. Call
/// [`session_release`] to drop the entry itself. `cancel` only withdraws this
/// wait; the teardown the flag triggered still runs.
pub async fn close(request_id: u64, cancel: &Cancel) -> Result<(), SshError> {
    match session_any(request_id) {
        Ok(session) => session.actor.shutdown(cancel).await,
        // Already gone (released or never known): closing is a no-op.
        Err(_) => Ok(()),
    }
}

/// Remove a session from the registry and stop its actor.
///
/// This is the only path that frees the id. It is synchronous: it publishes the
/// terminal cause, wakes every waiter, and drops the entry, so nothing can
/// address it afterwards.
pub fn session_release(session_id: u64) {
    let session = lock_sessions().remove(&session_id);
    if let Some(session) = session {
        session.actor.terminate(SshError::SessionClosed);
    }
}

/// Bytes a channel payload may carry in one `write_reserve`.
pub const MAX_WRITE_BYTES: usize = budget::WRITE_BLOCK_MAX;

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn authentication_requires_the_host_key_to_be_allowed() {
        assert_eq!(
            auth_order_check(SshStage::HostKeyPending),
            Err(SshError::HandshakeOrder(
                "authentication requires an allowed host key".to_string()
            ))
        );
    }

    #[test]
    fn unknown_session_is_closed() {
        assert!(matches!(
            session_handle(u64::MAX),
            Err(SshError::SessionClosed)
        ));
    }

    #[test]
    fn closed_session_is_refused_before_io() {
        assert_eq!(
            auth_order_check(SshStage::Closed),
            Err(SshError::SessionClosed)
        );
    }

    #[test]
    fn channel_work_on_a_non_ready_session_is_refused() {
        assert!(matches!(
            ready_check(SshStage::Authenticating, 7),
            Err(SshError::HandshakeOrder(_))
        ));
    }

    #[test]
    fn the_write_block_limit_is_published_from_the_budget() {
        assert_eq!(MAX_WRITE_BYTES, 64 * 1024);
    }
}
