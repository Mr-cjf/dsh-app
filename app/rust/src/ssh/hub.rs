//! State one connection attempt publishes while its actor thread runs.
//!
//! Everything here is written by the actor and read by the FFI side; no lock is
//! ever held across socket I/O. Waiters use a `watch` channel: they subscribe
//! *before* inspecting the state, so a change that lands between the check and
//! the wait can never be lost.
//!
//! The terminal cause is written once. Later failures never replace it, so a
//! caller that arrives after the session died still learns the first reason.

use std::collections::HashMap;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use tokio::sync::watch;

use crate::ssh::cancel::Cancel;
use crate::ssh::channel::ChannelQueue;
use crate::ssh::{HostKeyInfo, SessionTerminal, SshError, SshStage};

struct HubInner {
    kex_id: u64,
    stage: SshStage,
    host_key: Option<HostKeyInfo>,
    channels: HashMap<u64, Arc<ChannelQueue>>,
    terminal: Option<SshError>,
}

/// State visible to the FFI thread while the actor runs.
pub(crate) struct Hub {
    inner: Mutex<HubInner>,
    changed: watch::Sender<u64>,
}

impl Hub {
    pub(crate) fn new(kex_id: u64) -> Self {
        Self {
            inner: Mutex::new(HubInner {
                kex_id,
                stage: SshStage::TcpConnecting,
                host_key: None,
                channels: HashMap::new(),
                terminal: None,
            }),
            changed: watch::Sender::new(0),
        }
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, HubInner> {
        self.inner
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    fn bump(&self) {
        // `send_modify` never fails, and it updates the value even when nobody
        // is subscribed yet, so a later subscriber still sees the new value.
        self.changed.send_modify(|generation| {
            *generation = generation.wrapping_add(1);
        });
    }

    pub(crate) fn kex_id(&self) -> u64 {
        self.lock().kex_id
    }

    pub(crate) fn stage(&self) -> SshStage {
        self.lock().stage
    }

    pub(crate) fn host_key(&self) -> Option<HostKeyInfo> {
        self.lock().host_key.clone()
    }

    pub(crate) fn terminal(&self) -> Option<SshError> {
        self.lock().terminal.clone()
    }

    pub(crate) fn set_stage(&self, stage: SshStage) {
        self.lock().stage = stage;
        self.bump();
    }

    pub(crate) fn set_host_key(&self, key_type: String, fingerprint: String) {
        {
            let mut inner = self.lock();
            inner.host_key = Some(HostKeyInfo {
                key_type,
                fingerprint,
            });
            inner.stage = SshStage::HostKeyPending;
        }
        self.bump();
    }

    /// Record the first cause that ended this session.
    ///
    /// The first writer wins: a later teardown step that runs after a real
    /// failure must not overwrite it with a generic `SessionClosed`. The stage
    /// still becomes `Closed` on every call so waiters always wake.
    pub(crate) fn finish(&self, error: SshError) {
        {
            let mut inner = self.lock();
            if inner.terminal.is_none() {
                inner.terminal = Some(error);
            }
            inner.stage = SshStage::Closed;
        }
        self.bump();
    }

    pub(crate) fn add_channel(&self, id: u32, queue: Arc<ChannelQueue>) {
        self.lock().channels.insert(id as u64, queue);
    }

    pub(crate) fn channel(&self, id: u64) -> Option<Arc<ChannelQueue>> {
        self.lock().channels.get(&id).cloned()
    }

    pub(crate) fn remove_channel(&self, id: u64) {
        self.lock().channels.remove(&id);
    }

    /// Close every published queue so blocked readers wake up.
    pub(crate) fn close_all(&self) {
        let queues: Vec<Arc<ChannelQueue>> = self.lock().channels.values().cloned().collect();
        for queue in queues {
            queue.close();
        }
    }

    /// Wait until the key exchange produced a host key, the attempt failed, or
    /// the deadline passed.
    ///
    /// `cancel` only withdraws this wait; it never touches the attempt, which
    /// keeps running until the caller decides or `close` ends it.
    pub(crate) async fn wait_host_key(
        &self,
        timeout: Duration,
        cancel: &Cancel,
    ) -> Result<HostKeyInfo, SshError> {
        let mut changed = self.changed.subscribe();
        let deadline = tokio::time::Instant::now() + timeout;
        loop {
            {
                let inner = self.lock();
                if let Some(info) = inner.host_key.clone() {
                    return Ok(info);
                }
                if let Some(error) = inner.terminal.clone() {
                    return Err(error);
                }
                if matches!(inner.stage, SshStage::Closed) {
                    return Err(SshError::SessionClosed);
                }
            }
            tokio::select! {
                biased;
                _ = cancel.cancelled() => return Err(SshError::Cancelled),
                _ = tokio::time::sleep_until(deadline) => return Err(SshError::Timeout),
                result = changed.changed() => {
                    if result.is_err() {
                        return Err(SshError::SessionClosed);
                    }
                }
            }
        }
    }

    /// Wait until the session reached its terminal cause.
    ///
    /// A late caller still learns the first cause after the live handle was
    /// closed; only an explicit `session_release` removes that record.
    pub(crate) async fn wait_terminal(&self, cancel: &Cancel) -> Result<SessionTerminal, SshError> {
        let mut changed = self.changed.subscribe();
        loop {
            {
                let inner = self.lock();
                if let Some(error) = inner.terminal.clone() {
                    return Ok(SessionTerminal { cause: error });
                }
            }
            tokio::select! {
                biased;
                _ = cancel.cancelled() => return Err(SshError::Cancelled),
                result = changed.changed() => {
                    if result.is_err() {
                        return Err(SshError::SessionClosed);
                    }
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_first_terminal_cause_wins() {
        let hub = Hub::new(1);
        hub.finish(SshError::Timeout);
        hub.finish(SshError::SessionClosed);
        assert_eq!(hub.terminal(), Some(SshError::Timeout));
        assert_eq!(hub.stage(), SshStage::Closed);
    }

    #[test]
    fn a_host_key_moves_the_stage_to_pending() {
        let hub = Hub::new(1);
        hub.set_host_key("ssh-ed25519".to_string(), "SHA256:abc".to_string());
        assert_eq!(hub.stage(), SshStage::HostKeyPending);
        assert_eq!(
            hub.host_key(),
            Some(HostKeyInfo {
                key_type: "ssh-ed25519".to_string(),
                fingerprint: "SHA256:abc".to_string(),
            })
        );
    }

    #[tokio::test]
    async fn a_terminal_wait_takes_the_published_cause() {
        let hub = Arc::new(Hub::new(1));
        let cancel = Cancel::new();
        {
            let hub = hub.clone();
            tokio::spawn(async move {
                tokio::task::yield_now().await;
                hub.finish(SshError::Auth("denied".to_string()));
            });
        }
        let terminal = hub.wait_terminal(&cancel).await.expect("terminal cause");
        assert_eq!(terminal.cause, SshError::Auth("denied".to_string()));
    }

    #[tokio::test]
    async fn a_cancelled_terminal_wait_leaves_the_session_running() {
        let hub = Hub::new(1);
        let cancel = Cancel::new();
        cancel.cancel();
        assert_eq!(hub.wait_terminal(&cancel).await, Err(SshError::Cancelled));
        // The session itself is untouched: cancelling a wait never ends it.
        assert_eq!(hub.stage(), SshStage::TcpConnecting);
    }
}
