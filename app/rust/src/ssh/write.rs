//! Two-phase, bounded writes.
//!
//! The budget is taken **before** the FFI call and released only when the
//! socket has accepted the last byte of that block:
//!
//! 1. [`write_reserve`] synchronously takes a [`budget::Reservation`] for
//!    `len` payload bytes. It never blocks, so it is safe to call from a
//!    request handler.
//! 2. [`write_submit`] moves the `Vec<u8>` into the actor's bounded command
//!    queue exactly once. A cloned handle shares that single-use state.
//! 3. [`write_wait`] awaits the outcome. Cancelling the wait only drops the
//!    subscription: the bytes already accepted by `submit` are still delivered,
//!    and the budget is still released when they reach the socket.
//!
//! A permit dropped before `submit` releases its reservation at once; a permit
//! that was submitted is kept alive by the actor (it holds a [`PermitSink`]) so
//! the reservation can never be released while the socket still owns bytes.
//! On close, failure or socket error every outstanding permit settles with one
//! typed error, and its reservation is released at the same moment.

use std::sync::{Arc, Mutex};

use tokio::sync::watch;

use crate::ssh::budget::{self, Reservation};
use crate::ssh::cancel::Cancel;
use crate::ssh::SshError;

enum State {
    Reserved,
    Queued,
    Done(Result<(), SshError>),
}

struct Inner {
    session: u64,
    channel: u64,
    len: usize,
    state: Mutex<State>,
    /// Held until the block's last byte left for the socket, or until the
    /// permit is dropped without ever being submitted.
    reservation: Mutex<Option<Reservation>>,
    changed: watch::Sender<u64>,
}

impl Inner {
    fn outcome(&self) -> Option<Result<(), SshError>> {
        match &*self.state.lock().unwrap_or_else(|p| p.into_inner()) {
            State::Done(outcome) => Some(outcome.clone()),
            _ => None,
        }
    }

    fn settle(&self, outcome: Result<(), SshError>) {
        let mut state = self.state.lock().unwrap_or_else(|p| p.into_inner());
        if matches!(*state, State::Done(_)) {
            return;
        }
        *state = State::Done(outcome);
        drop(state);
        // The bytes are no longer ours: the socket accepted them, or the
        // connection is going away.
        if let Some(reservation) = self
            .reservation
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .take()
        {
            drop(reservation);
        }
        self.changed.send_modify(|n| *n = n.wrapping_add(1));
    }
}

impl Drop for Inner {
    fn drop(&mut self) {
        // Safety net: an actor that goes away without settling must not strand
        // the reservation for the rest of the process.
        self.reservation
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .take();
    }
}

/// The caller's handle. Cloneable; all clones share one single-use permit.
#[derive(Clone)]
pub struct WritePermit {
    inner: Arc<Inner>,
}

/// What the actor keeps for a submitted block.
#[derive(Clone)]
pub(crate) struct PermitSink {
    inner: Arc<Inner>,
}

impl PermitSink {
    pub(crate) fn channel(&self) -> u64 {
        self.inner.channel
    }

    pub(crate) fn len(&self) -> usize {
        self.inner.len
    }

    pub(crate) fn settle_ok(&self) {
        self.inner.settle(Ok(()));
    }

    pub(crate) fn settle_err(&self, error: SshError) {
        self.inner.settle(Err(error));
    }
}

impl WritePermit {
    pub(crate) fn session(&self) -> u64 {
        self.inner.session
    }

    pub(crate) fn channel(&self) -> u64 {
        self.inner.channel
    }

    pub(crate) fn len(&self) -> usize {
        self.inner.len
    }

    fn sink(&self) -> PermitSink {
        PermitSink {
            inner: self.inner.clone(),
        }
    }

    /// Mark this permit as handed to the actor. `true` on the first call only.
    fn claim(&self) -> bool {
        let mut state = self
            .inner
            .state
            .lock()
            .unwrap_or_else(|p| p.into_inner());
        match *state {
            State::Reserved => {
                *state = State::Queued;
                true
            }
            _ => false,
        }
    }

    fn release_unsubmitted(&self) {
        let mut state = self
            .inner
            .state
            .lock()
            .unwrap_or_else(|p| p.into_inner());
        if matches!(*state, State::Reserved) {
            *state = State::Done(Err(SshError::Cancelled));
            drop(state);
            self.inner
                .reservation
                .lock()
                .unwrap_or_else(|p| p.into_inner())
                .take();
            self.inner.changed.send_modify(|n| *n = n.wrapping_add(1));
        }
    }
}

/// Take the budget for one block. Short and synchronous.
pub(crate) fn write_reserve(session: u64, channel: u64, len: usize) -> Result<WritePermit, SshError> {
    let reservation = budget::try_reserve(session, channel, len)?;
    Ok(from_reservation(session, channel, len, reservation))
}

/// Take the budget for one block, waiting until it fits.
///
/// The wait uses the same [`budget::Reservation`] as [`write_reserve`]: it
/// subscribes before re-checking (`budget::reserve_waiting`), so a release that
/// lands between the failed attempt and the wait still wakes it, and it never
/// holds the budget lock across an `await`. Cancelling — or the controller
/// reaching a terminal state — ends the wait at once with one typed error and
/// no busy retry; a cancelled wait holds no reservation, so no budget is spent.
pub async fn write_reserve_wait(
    session: u64,
    channel: u64,
    len: usize,
    cancel: &Cancel,
) -> Result<WritePermit, SshError> {
    let reservation = budget::reserve_waiting(session, channel, len, cancel).await?;
    Ok(from_reservation(session, channel, len, reservation))
}

fn from_reservation(session: u64, channel: u64, len: usize, reservation: Reservation) -> WritePermit {
    WritePermit {
        inner: Arc::new(Inner {
            session,
            channel,
            len,
            state: Mutex::new(State::Reserved),
            reservation: Mutex::new(Some(reservation)),
            changed: watch::Sender::new(0),
        }),
    }
}

/// Hand the block to the actor exactly once. The `Vec` is moved, never copied.
///
/// `enqueue` is the bounded command queue. If it refuses the block, the permit
/// settles with that error and its budget is released, so a caller can reserve
/// again.
pub(crate) fn write_submit(
    permit: &WritePermit,
    data: Vec<u8>,
    enqueue: impl FnOnce(Vec<u8>, PermitSink) -> Result<(), SshError>,
) -> Result<(), SshError> {
    if data.len() != permit.inner.len {
        let error = SshError::Internal(format!(
            "write permit is for {} bytes but {} were submitted",
            permit.inner.len,
            data.len()
        ));
        permit.sink().settle_err(error.clone());
        return Err(error);
    }
    if !permit.claim() {
        return Err(SshError::Internal(
            "write permit was already submitted".to_string(),
        ));
    }
    if data.is_empty() {
        permit.sink().settle_ok();
        return Ok(());
    }
    let sink = permit.sink();
    match enqueue(data, sink.clone()) {
        Ok(()) => Ok(()),
        Err(error) => {
            sink.settle_err(error.clone());
            Err(error)
        }
    }
}

/// Await the outcome of a submitted block. Cancelling only drops this wait.
pub(crate) async fn write_wait(permit: &WritePermit, cancel: &Cancel) -> Result<(), SshError> {
    let mut rx = permit.inner.changed.subscribe();
    loop {
        // Subscribe first, then check: a settle that lands in between bumps the
        // counter and the loop sees it on the next pass instead of sleeping.
        if let Some(outcome) = permit.inner.outcome() {
            return outcome;
        }
        tokio::select! {
            biased;
            _ = cancel.cancelled() => return Err(SshError::Cancelled),
            changed = rx.changed() => {
                if changed.is_err() {
                    return permit
                        .inner
                        .outcome()
                        .unwrap_or(Err(SshError::SessionClosed));
                }
            }
        }
    }
}

/// Drop a permit without submitting it: the budget comes back immediately.
pub(crate) fn write_cancel(permit: &WritePermit) {
    permit.release_unsubmitted();
}

#[cfg(test)]
mod tests {
    use super::*;

    fn permit(len: usize) -> WritePermit {
        write_reserve(1, 2, len).expect("budget admits a small block")
    }

    #[test]
    fn a_cloned_handle_shares_one_single_use_permit() {
        let permit = permit(4);
        let clone = permit.clone();
        assert!(write_submit(&permit, vec![1, 2, 3, 4], |_, _| Ok(())).is_ok());
        assert!(matches!(
            write_submit(&clone, vec![1, 2, 3, 4], |_, _| Ok(())),
            Err(SshError::Internal(_))
        ));
    }

    #[test]
    fn a_dropped_unsubmitted_permit_returns_the_budget() {
        let permit = permit(4);
        write_cancel(&permit);
        assert_eq!(
            write_wait_blocking(&permit),
            Some(Err(SshError::Cancelled))
        );
    }

    #[test]
    fn the_queue_refusal_is_reported_to_both_caller_and_waiter() {
        let permit = permit(2);
        let error = write_submit(&permit, vec![1, 2], |_, _| {
            Err(SshError::Internal("queue full".to_string()))
        })
        .expect_err("submit fails");
        assert_eq!(write_wait_blocking(&permit), Some(Err(error)));
    }

    #[test]
    fn a_submitted_block_settles_once() {
        let permit = permit(2);
        let mut sink = None;
        write_submit(&permit, vec![1, 2], |_, s| {
            sink = Some(s);
            Ok(())
        })
        .expect("submit");
        let sink = sink.expect("sink captured");
        assert_eq!(sink.len(), 2);
        sink.settle_ok();
        assert_eq!(write_wait_blocking(&permit), Some(Ok(())));
        // A second settle (e.g. a close racing the socket) does not change it.
        sink.settle_err(SshError::SessionClosed);
        assert_eq!(write_wait_blocking(&permit), Some(Ok(())));
    }

    fn write_wait_blocking(permit: &WritePermit) -> Option<Result<(), SshError>> {
        permit.inner.outcome()
    }
}
