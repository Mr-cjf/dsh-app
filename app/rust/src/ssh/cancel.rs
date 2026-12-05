//! Cooperative cancellation for operations that wait across the FFI boundary.
//!
//! A [`Cancel`] is a cloneable, idempotent token. Clones share one flag, so
//! cancelling any clone wakes every waiter holding any other clone. Cancelling
//! only withdraws *waiting*: an operation that already handed bytes to the
//! actor keeps its effects (see `write::WritePermit` and `channel::ChannelQueue`).

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

use tokio::sync::watch;

/// A cloneable, idempotent cancellation token.
#[derive(Clone)]
pub struct Cancel {
    inner: Arc<Inner>,
}

struct Inner {
    cancelled: AtomicBool,
    tx: watch::Sender<bool>,
}

impl Default for Cancel {
    fn default() -> Self {
        Self::new()
    }
}

impl Cancel {
    pub fn new() -> Self {
        Self {
            inner: Arc::new(Inner {
                cancelled: AtomicBool::new(false),
                tx: watch::Sender::new(false),
            }),
        }
    }

    /// Mark the token cancelled. Idempotent and safe from any thread.
    pub fn cancel(&self) {
        if !self.inner.cancelled.swap(true, Ordering::SeqCst) {
            self.inner.tx.send_replace(true);
        }
    }

    pub fn is_cancelled(&self) -> bool {
        self.inner.cancelled.load(Ordering::SeqCst)
    }

    /// Resolve once the token is cancelled.
    ///
    /// Subscribing before the second check is what keeps this free of lost
    /// wakeups: a `cancel()` that lands between the two reads is either visible
    /// in the flag or delivered by the subscription.
    pub async fn cancelled(&self) {
        if self.is_cancelled() {
            return;
        }
        let mut rx = self.inner.tx.subscribe();
        if self.is_cancelled() {
            return;
        }
        loop {
            if *rx.borrow_and_update() {
                return;
            }
            if rx.changed().await.is_err() {
                // The sender lives in `self`, so this cannot happen while some
                // `Cancel` clone is alive; fall back to the flag and re-arm.
                if self.is_cancelled() {
                    return;
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn clones_share_one_flag_and_cancel_is_idempotent() {
        let first = Cancel::new();
        let second = first.clone();
        assert!(!first.is_cancelled());
        second.cancel();
        assert!(first.is_cancelled());
        first.cancel();
        assert!(second.is_cancelled());
    }

    #[tokio::test]
    async fn waiting_on_a_cancelled_token_returns_at_once() {
        let cancel = Cancel::new();
        cancel.cancel();
        cancel.cancelled().await;
    }

    #[tokio::test]
    async fn cancel_wakes_a_waiter_that_subscribed_first() {
        let cancel = Cancel::new();
        let waiter = cancel.clone();
        let task = tokio::spawn(async move { waiter.cancelled().await });
        // No sleep: give the spawned task one poll so it subscribes first, then
        // cancel. If it has not subscribed yet the flag fast path still fires.
        tokio::task::yield_now().await;
        cancel.cancel();
        task.await.expect("waiter finished");
    }
}
