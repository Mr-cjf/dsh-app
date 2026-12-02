//! Live SSH sessions: one per connection attempt that reached KEX.

use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, OnceLock};
use std::time::Duration;

use puressh::auth::{ClientCredential, SecretString};
use puressh::client::Client;
use puressh::shared::SharedClient;

use super::auth;
use super::channel::{channel_from, ChannelHandle};
use super::transport;
use super::{HostKeyInfo, HostKeyRequest, SshError, SshStage};

fn sessions() -> &'static Mutex<HashMap<u64, Arc<Mutex<SshSession>>>> {
    static SESSIONS: OnceLock<Mutex<HashMap<u64, Arc<Mutex<SshSession>>>>> = OnceLock::new();
    SESSIONS.get_or_init(|| Mutex::new(HashMap::new()))
}

fn lock_sessions() -> MutexGuard<'static, HashMap<u64, Arc<Mutex<SshSession>>>> {
    sessions()
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

/// Lock one session. The sessions-map lock is never held while a caller waits
/// for this one, so a slow operation on one session cannot stall another.
pub(crate) fn lock_session(session: &Mutex<SshSession>) -> MutexGuard<'_, SshSession> {
    session
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

fn next_id() -> u64 {
    static NEXT_ID: AtomicU64 = AtomicU64::new(1);
    NEXT_ID.fetch_add(1, Ordering::Relaxed)
}

/// One established transport waiting for its host-key decision, then for
/// credentials, then serving channels.
///
/// Opaque by design: the FFI layer refers to it by the `request_id` it was
/// handed, so no socket or `puressh` type crosses the boundary.
// `host`, `port`, `key_type` and `fingerprint` are kept for diagnostics.
#[allow(dead_code)]
pub struct SshSession {
    stage: SshStage,
    host: String,
    port: u16,
    request_id: u64,
    kex_id: u64,
    key_type: String,
    fingerprint: String,
    /// Socket timeout restored after authentication; channel opens set their
    /// own deadline and restore this one afterwards.
    handshake_timeout: Duration,
    client: Option<Client>,
    /// Set once authentication succeeds; `client` is consumed to build it.
    shared: Option<SharedClient>,
    channels: HashMap<u64, Arc<ChannelHandle>>,
}

impl SshSession {
    pub(crate) fn handshake_timeout(&self) -> Duration {
        self.handshake_timeout
    }

    pub(crate) fn shared(&self) -> Result<SharedClient, SshError> {
        self.shared.clone().ok_or(SshError::SessionClosed)
    }

    pub(crate) fn channel(&self, channel_id: u64) -> Result<Arc<ChannelHandle>, SshError> {
        channel_from(&self.channels, channel_id)
    }

    pub(crate) fn take_channel(
        &mut self,
        channel_id: u64,
    ) -> Result<Arc<ChannelHandle>, SshError> {
        self.channels
            .remove(&channel_id)
            .ok_or(SshError::ChannelClosed)
    }

    /// Register a freshly opened channel. The session may have been closed
    /// while the open was in flight; the caller drops the handle in that case.
    pub(crate) fn insert_channel(&mut self, handle: Arc<ChannelHandle>) -> Result<u64, SshError> {
        if self.stage != SshStage::Ready {
            return Err(SshError::SessionClosed);
        }
        let channel_id = next_id();
        self.channels.insert(channel_id, handle);
        Ok(channel_id)
    }
}

/// Look up a session that finished authentication. The returned handle keeps
/// the session alive even if another call removes it from the map.
pub(crate) fn session_handle(session_id: u64) -> Result<Arc<Mutex<SshSession>>, SshError> {
    let sessions = lock_sessions();
    let session = sessions.get(&session_id).ok_or(SshError::SessionClosed)?;
    let stage = lock_session(session).stage;
    match stage {
        SshStage::Ready => Ok(Arc::clone(session)),
        SshStage::Closed => Err(SshError::SessionClosed),
        _ => Err(SshError::HandshakeOrder(format!(
            "session {session_id} is not authenticated"
        ))),
    }
}

/// Look up a session that is allowed to authenticate.
fn session_for_auth(session_id: u64) -> Result<Arc<Mutex<SshSession>>, SshError> {
    let sessions = lock_sessions();
    let session = sessions.get(&session_id).ok_or(SshError::SessionClosed)?;
    let stage = lock_session(session).stage;
    auth_order_check(stage)?;
    Ok(Arc::clone(session))
}

/// Connect and stop at the server's host key. No authentication message is
/// sent; the caller must answer with [`host_key_decision`].
pub fn begin_host_key(
    host: &str,
    port: u16,
    connect_timeout: Duration,
    handshake_timeout: Duration,
) -> Result<HostKeyRequest, SshError> {
    let handshake = transport::handshake(host, port, connect_timeout, handshake_timeout)?;
    let request_id = next_id();
    let kex_id = next_id();
    let request = HostKeyRequest {
        request_id,
        kex_id,
        key_type: handshake.key_type.clone(),
        fingerprint: handshake.fingerprint.clone(),
    };
    let session = SshSession {
        stage: SshStage::HostKeyPending,
        host: host.to_owned(),
        port,
        request_id,
        kex_id,
        key_type: handshake.key_type,
        fingerprint: handshake.fingerprint,
        handshake_timeout: handshake_timeout.max(Duration::from_millis(1)),
        client: Some(handshake.client),
        shared: None,
        channels: HashMap::new(),
    };
    lock_sessions().insert(request_id, Arc::new(Mutex::new(session)));
    Ok(request)
}

/// Read the server's host key and drop the connection: this path exists to
/// collect the fingerprint, never to authenticate.
pub fn probe_host_key(
    host: &str,
    port: u16,
    connect_timeout: Duration,
    handshake_timeout: Duration,
) -> Result<HostKeyInfo, SshError> {
    let handshake = transport::handshake(host, port, connect_timeout, handshake_timeout)?;
    drop(handshake.client);
    Ok(HostKeyInfo {
        key_type: handshake.key_type,
        fingerprint: handshake.fingerprint,
    })
}

/// Answer a pending [`HostKeyRequest`].
///
/// A decision is only applied to the exact attempt it was made for: an unknown
/// `request_id`, a different `kex_id`, or an attempt that already left the
/// pending stage fails without touching the session. `allow = false` closes
/// the attempt and reports [`SshError::HostKeyRejected`].
pub fn host_key_decision(
    request_id: u64,
    kex_id: u64,
    allow: bool,
) -> Result<(), SshError> {
    let session = {
        let sessions = lock_sessions();
        sessions.get(&request_id).cloned()
    }
    .ok_or_else(|| {
        SshError::Internal(format!("host-key decision for unknown request {request_id}"))
    })?;
    let mut session = lock_session(&session);
    if session.stage != SshStage::HostKeyPending {
        return Err(SshError::Internal(format!(
            "host-key decision for request {request_id} arrived after the attempt left the pending stage"
        )));
    }
    if session.request_id != request_id || session.kex_id != kex_id {
        return Err(SshError::Internal(format!(
            "host-key decision does not match connection attempt {kex_id}"
        )));
    }
    if allow {
        session.stage = SshStage::Authenticating;
        Ok(())
    } else {
        session.stage = SshStage::Closed;
        session.client = None;
        drop(session);
        lock_sessions().remove(&request_id);
        Err(SshError::HostKeyRejected)
    }
}

/// Authenticate with a password.
///
/// Sends `password` first and falls back to `keyboard-interactive` with the
/// same password when the server only offers that method. Only a session that
/// already has an allowed host key may authenticate; anything else fails with
/// [`SshError::HandshakeOrder`] or [`SshError::SessionClosed`].
///
/// On success the session becomes [`SshStage::Ready`]. A server refusal ends
/// the connection: the session is closed and cannot retry.
pub fn authenticate_password(
    session_id: u64,
    username: &str,
    password: String,
    timeout: Duration,
) -> Result<(), SshError> {
    let session = session_for_auth(session_id)?;
    let mut session = lock_session(&session);
    auth_order_check(session.stage)?;
    let responder_password = password.clone();
    let client = session.client.as_mut().ok_or(SshError::SessionClosed)?;
    client
        .set_read_timeout(Some(nonzero(timeout)))
        .map_err(|error| SshError::Io(error.to_string()))?;
    let credentials = vec![
        ClientCredential::Password(SecretString::from(password)),
        ClientCredential::KeyboardInteractive(Box::new(auth::PasswordResponder::new(
            responder_password,
        ))),
    ];
    let result = client
        .authenticate(username, credentials)
        .map_err(transport::map_error);
    finish_authentication(&mut session, result)
}

/// Authenticate with a PEM private key, optionally passphrase-protected.
///
/// The key is parsed and decrypted before any authentication message is sent,
/// so a bad key never touches the connection. Failures carry
/// [`SshError::PrivateKey`] with a fixed text: neither the key nor the
/// passphrase is echoed. An empty passphrase is treated as no passphrase.
pub fn authenticate_public_key(
    session_id: u64,
    username: &str,
    private_key_pem: String,
    passphrase: Option<String>,
    timeout: Duration,
) -> Result<(), SshError> {
    let signer = auth::load_signer(&private_key_pem, passphrase.as_deref())?;
    let session = session_for_auth(session_id)?;
    let mut session = lock_session(&session);
    auth_order_check(session.stage)?;
    let client = session.client.as_mut().ok_or(SshError::SessionClosed)?;
    client
        .set_read_timeout(Some(nonzero(timeout)))
        .map_err(|error| SshError::Io(error.to_string()))?;
    let result = client
        .authenticate_publickey(username, signer)
        .map_err(transport::map_error);
    finish_authentication(&mut session, result)
}

/// Authentication is only legal after [`host_key_decision`] allowed the key.
pub(crate) fn auth_order_check(stage: SshStage) -> Result<(), SshError> {
    match stage {
        SshStage::Authenticating => Ok(()),
        SshStage::Closed => Err(SshError::SessionClosed),
        _ => Err(SshError::HandshakeOrder(
            "authentication requires an allowed host key".to_owned(),
        )),
    }
}

fn finish_authentication(
    session: &mut SshSession,
    result: Result<(), SshError>,
) -> Result<(), SshError> {
    match result {
        Ok(()) => {
            let timeout = session.handshake_timeout;
            let client = session.client.as_mut().ok_or(SshError::SessionClosed)?;
            if let Err(error) = client.set_read_timeout(Some(timeout)) {
                session.stage = SshStage::Closed;
                session.client = None;
                return Err(SshError::Io(error.to_string()));
            }
            let client = session.client.take().ok_or(SshError::SessionClosed)?;
            session.shared = Some(SharedClient::from(client));
            session.stage = SshStage::Ready;
            Ok(())
        }
        Err(error) => {
            session.stage = SshStage::Closed;
            session.client = None;
            Err(error)
        }
    }
}

/// Send a keepalive global request and wait for the server's reply.
///
/// The synchronous `Client` is converted to a [`SharedClient`] once
/// authentication succeeds; the conversion also starts the reader thread that
/// pumps packets, which is what lets a global request complete. OpenSSH
/// answers `keepalive@openssh.com` with a failure because it does not know the
/// request; a reply — success or failure — proves the connection is alive, so
/// both are treated as a successful ping.
pub fn ping(session_id: u64, timeout: Duration) -> Result<(), SshError> {
    let session = session_handle(session_id)?;
    let (shared, handshake_timeout) = {
        let session = lock_session(&session);
        (session.shared()?, session.handshake_timeout())
    };
    shared
        .set_read_timeout(Some(nonzero(timeout)))
        .map_err(map_ping_error)?;
    let result = shared.global_request("keepalive@openssh.com", &[]);
    let restored = shared.set_read_timeout(Some(handshake_timeout));
    match result {
        Ok(_) => {}
        Err(puressh::Error::Protocol(message)) if message == "global request denied" => {}
        Err(error) => return Err(map_ping_error(error)),
    }
    restored.map_err(map_ping_error)?;
    Ok(())
}

fn map_ping_error(error: puressh::Error) -> SshError {
    match error {
        puressh::Error::Io(error)
            if matches!(
                error.kind(),
                std::io::ErrorKind::TimedOut | std::io::ErrorKind::WouldBlock
            ) =>
        {
            SshError::Timeout
        }
        puressh::Error::Io(error) => SshError::Io(error.to_string()),
        other => SshError::Internal(format!("keepalive failed: {other}")),
    }
}

/// Close a session. Closing an unknown or already closed id is `Ok(())`; every
/// later operation on that id fails explicitly because the id is gone.
pub fn close(request_id: u64) -> Result<(), SshError> {
    if let Some(session) = lock_sessions().remove(&request_id) {
        let mut session = lock_session(&session);
        session.stage = SshStage::Closed;
        session.client = None;
        session.shared = None;
        session.channels.clear();
    }
    Ok(())
}

fn nonzero(duration: Duration) -> Duration {
    duration.max(Duration::from_millis(1))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn stored_closed_session(id: u64) -> SshSession {
        SshSession {
            stage: SshStage::Closed,
            host: "example.invalid".to_owned(),
            port: 22,
            request_id: id,
            kex_id: 0,
            key_type: String::new(),
            fingerprint: String::new(),
            handshake_timeout: Duration::from_secs(1),
            client: None,
            shared: None,
            channels: HashMap::new(),
        }
    }

    #[test]
    fn authentication_requires_the_host_key_to_be_allowed() {
        assert!(auth_order_check(SshStage::Authenticating).is_ok());
        assert!(matches!(
            auth_order_check(SshStage::HostKeyPending),
            Err(SshError::HandshakeOrder(_))
        ));
        assert_eq!(
            auth_order_check(SshStage::Closed),
            Err(SshError::SessionClosed)
        );
    }

    #[test]
    fn unknown_session_is_closed() {
        let result = authenticate_password(
            u64::MAX,
            "user",
            "secret".to_owned(),
            Duration::from_millis(50),
        );
        assert_eq!(result, Err(SshError::SessionClosed));
    }

    #[test]
    fn closed_session_is_refused_before_io() {
        let id = next_id();
        lock_sessions().insert(id, Arc::new(Mutex::new(stored_closed_session(id))));
        let result =
            authenticate_password(id, "user", "secret".to_owned(), Duration::from_millis(50));
        lock_sessions().remove(&id);
        assert_eq!(result, Err(SshError::SessionClosed));
    }

    #[test]
    fn channel_work_on_a_non_ready_session_is_refused() {
        let id = next_id();
        lock_sessions().insert(id, Arc::new(Mutex::new(stored_closed_session(id))));
        let result = session_handle(id);
        lock_sessions().remove(&id);
        assert_eq!(result.err(), Some(SshError::SessionClosed));
    }
}
