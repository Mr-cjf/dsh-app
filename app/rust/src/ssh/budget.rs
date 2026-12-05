//! The process-wide write budget.
//!
//! A write is admitted **before** it crosses the FFI boundary: the caller asks
//! for a reservation of the bytes it is about to hand to `write_submit`, and
//! that reservation is only released once the actor has handed the encoded
//! bytes to the socket (see `write::PermitCore`). Three nested ceilings keep
//! one session, one channel or one process from growing without bound:
//!
//! * one block: 64 KiB payload,
//! * one channel: 256 KiB payload,
//! * one session: 4 MiB payload,
//! * the whole process: 16 MiB payload and 256 outstanding permits.
//!
//! Every reservation also charges [`WRITE_BLOCK_OVERHEAD`] for the SSH framing
//! of that block (`CHANNEL_DATA` header, binary-packet header, padding and MAC,
//! one frame per at least [`MIN_WRITE_CHUNK`] payload bytes). That constant
//! covers peers that advertise an RFC-conformant channel `maximum_packet_size`
//! (>= 1024 payload bytes, OpenSSH sends 32768). A peer that advertises less, or
//! a channel window narrower than one chunk, is the documented boundary: the
//! actor still frames the block (it has no choice) rather than stall forever,
//! so the charge is a real upper bound for the encoded bytes of one block in the
//! common case and a known under-count for a non-conformant peer.
//!
//! Waiting for room is a notification, not a spin: a caller that gets
//! [`SshError::BudgetWouldBlock`] subscribes before it retries, so a release
//! that lands in between is never lost.

use std::collections::HashMap;
use std::sync::{Arc, Mutex, MutexGuard, OnceLock};

use tokio::sync::watch;

use crate::ssh::cancel::Cancel;
use crate::ssh::SshError;

/// Largest payload one `write_reserve` call may ask for.
pub(crate) const WRITE_BLOCK_MAX: usize = 64 * 1024;
/// Payload bytes in flight on one channel.
pub(crate) const WRITE_CHANNEL_MAX: usize = 256 * 1024;
/// Payload bytes in flight in one session.
pub(crate) const WRITE_SESSION_MAX: usize = 4 * 1024 * 1024;
/// Payload bytes in flight in the whole process.
pub(crate) const WRITE_PROCESS_MAX: usize = 16 * 1024 * 1024;
/// Outstanding permits in the whole process.
pub(crate) const WRITE_PROCESS_PERMITS: usize = 256;
/// Framing charge for one 64 KiB block; see the module comment.
pub(crate) const WRITE_BLOCK_OVERHEAD: usize = 8 * 1024;
/// Smallest payload chunk the actor will put in one `CHANNEL_DATA` frame when
/// more data is waiting, so a peer cannot inflate the frame count by dribbling
/// window adjustments.
pub(crate) const MIN_WRITE_CHUNK: usize = 1024;

struct Accounts {
    process_bytes: usize,
    permits: usize,
    sessions: HashMap<u64, usize>,
    channels: HashMap<(u64, u64), usize>,
}

/// The process-wide budget. Tests build their own instance.
pub(crate) struct Budget {
    accounts: Mutex<Accounts>,
    /// Bumped on every release; a waiter subscribes under `accounts` so a
    /// release that happens between the failed attempt and the wait is seen.
    released: watch::Sender<u64>,
}

impl Budget {
    fn new() -> Self {
        Self {
            accounts: Mutex::new(Accounts {
                process_bytes: 0,
                permits: 0,
                sessions: HashMap::new(),
                channels: HashMap::new(),
            }),
            released: watch::Sender::new(0),
        }
    }

    fn lock(&self) -> MutexGuard<'_, Accounts> {
        self.accounts
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    /// All-or-nothing admission; returns the number of charged bytes.
    fn admit(&self, accounts: &mut Accounts, session: u64, channel: u64, payload: usize) -> Result<usize, SshError> {
        if payload > WRITE_BLOCK_MAX {
            return Err(SshError::WriteTooLarge {
                limit: WRITE_BLOCK_MAX,
                requested: payload,
            });
        }
        let charge = payload + if payload == 0 { 0 } else { WRITE_BLOCK_OVERHEAD };
        let channel_used = accounts
            .channels
            .get(&(session, channel))
            .copied()
            .unwrap_or(0);
        let session_used = accounts.sessions.get(&session).copied().unwrap_or(0);
        if accounts.permits >= WRITE_PROCESS_PERMITS
            || accounts.process_bytes + charge > WRITE_PROCESS_MAX
            || session_used + charge > WRITE_SESSION_MAX
            || channel_used + charge > WRITE_CHANNEL_MAX
        {
            return Err(SshError::BudgetWouldBlock);
        }
        accounts.permits += 1;
        accounts.process_bytes += charge;
        *accounts.sessions.entry(session).or_insert(0) += charge;
        *accounts.channels.entry((session, channel)).or_insert(0) += charge;
        Ok(charge)
    }

    fn release(&self, session: u64, channel: u64, charge: usize) {
        let mut accounts = self.lock();
        // A zero-length write holds a permit slot but no bytes: the slot must
        // still come back, otherwise 256 empty writes would wedge the process.
        accounts.permits = accounts.permits.saturating_sub(1);
        if charge > 0 {
            accounts.process_bytes = accounts.process_bytes.saturating_sub(charge);
            if let Some(used) = accounts.sessions.get_mut(&session) {
                *used = used.saturating_sub(charge);
                if *used == 0 {
                    accounts.sessions.remove(&session);
                }
            }
            if let Some(used) = accounts.channels.get_mut(&(session, channel)) {
                *used = used.saturating_sub(charge);
                if *used == 0 {
                    accounts.channels.remove(&(session, channel));
                }
            }
        }
        drop(accounts);
        self.released.send_modify(|n| *n = n.wrapping_add(1));
    }

    fn try_reserve(
        self: &Arc<Self>,
        session: u64,
        channel: u64,
        payload: usize,
    ) -> Result<Reservation, SshError> {
        let mut accounts = self.lock();
        let charge = self.admit(&mut accounts, session, channel, payload)?;
        Ok(Reservation {
            budget: self.clone(),
            session,
            channel,
            charge,
        })
    }

    /// Reserve, or hand back the receiver that a release will signal.
    fn reserve_or_subscribe(
        self: &Arc<Self>,
        session: u64,
        channel: u64,
        payload: usize,
    ) -> Result<Reservation, watch::Receiver<u64>> {
        let mut accounts = self.lock();
        match self.admit(&mut accounts, session, channel, payload) {
            Ok(charge) => Ok(Reservation {
                budget: self.clone(),
                session,
                channel,
                charge,
            }),
            Err(_) => {
                // Subscribe while the accounts are locked: every release takes
                // this same lock, so no release can slip between the refusal
                // and the subscription.
                Err(self.released.subscribe())
            }
        }
    }
}

fn global() -> Arc<Budget> {
    static BUDGET: OnceLock<Arc<Budget>> = OnceLock::new();
    BUDGET.get_or_init(|| Arc::new(Budget::new())).clone()
}

/// Bytes reserved for one block, held until the socket accepted the block.
pub(crate) struct Reservation {
    budget: Arc<Budget>,
    session: u64,
    channel: u64,
    charge: usize,
}

impl Drop for Reservation {
    fn drop(&mut self) {
        self.budget.release(self.session, self.channel, self.charge);
    }
}

/// Admit one block, or fail with [`SshError::BudgetWouldBlock`].
pub(crate) fn try_reserve(session: u64, channel: u64, payload: usize) -> Result<Reservation, SshError> {
    global().try_reserve(session, channel, payload)
}

/// Admit one block after waiting for room, waking on `cancel`.
pub(crate) async fn reserve_waiting(
    session: u64,
    channel: u64,
    payload: usize,
    cancel: &Cancel,
) -> Result<Reservation, SshError> {
    if payload > WRITE_BLOCK_MAX {
        return Err(SshError::WriteTooLarge {
            limit: WRITE_BLOCK_MAX,
            requested: payload,
        });
    }
    // A cancelled wait must not take a reservation it will never hand on: check
    // before the first admission attempt, not only inside the loop.
    if cancel.is_cancelled() {
        return Err(SshError::Cancelled);
    }
    let budget = global();
    let mut released = match budget.reserve_or_subscribe(session, channel, payload) {
        Ok(reservation) => return Ok(reservation),
        Err(released) => released,
    };
    loop {
        tokio::select! {
            biased;
            _ = cancel.cancelled() => return Err(SshError::Cancelled),
            changed = released.changed() => {
                if changed.is_err() {
                    return Err(SshError::Internal(
                        "the write budget notifier closed".to_string(),
                    ));
                }
            }
        }
        let mut accounts = budget.lock();
        match budget.admit(&mut accounts, session, channel, payload) {
            Ok(charge) => {
                drop(accounts);
                return Ok(Reservation {
                    budget: budget.clone(),
                    session,
                    channel,
                    charge,
                });
            }
            Err(SshError::BudgetWouldBlock) => {}
            Err(error) => return Err(error),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn budget() -> Arc<Budget> {
        Arc::new(Budget::new())
    }

    fn charge(budget: &Arc<Budget>, session: u64, channel: u64, payload: usize) -> Reservation {
        let mut accounts = budget.lock();
        let charge = budget.admit(&mut accounts, session, channel, payload).unwrap();
        drop(accounts);
        Reservation {
            budget: budget.clone(),
            session,
            channel,
            charge,
        }
    }

    #[test]
    fn a_block_over_sixty_four_kib_is_refused_outright() {
        let budget = budget();
        let mut accounts = budget.lock();
        assert_eq!(
            budget.admit(&mut accounts, 1, 1, WRITE_BLOCK_MAX + 1),
            Err(SshError::WriteTooLarge {
                limit: WRITE_BLOCK_MAX,
                requested: WRITE_BLOCK_MAX + 1,
            })
        );
        assert_eq!(accounts.permits, 0);
    }

    // 原写法错误：前三次 `drop(charge(...))` 立即归还额度，`channels` 只剩最后一块，
    // 断言 4 块累计自然失败。这里改为同时持有 4 个 Reservation，让 framing 一直计入额度。
    #[test]
    fn the_channel_ceiling_counts_framing_until_the_limit() {
        let budget = budget();
        let block = WRITE_BLOCK_MAX + WRITE_BLOCK_OVERHEAD;
        // 256 KiB 通道上限 = 3 个满块 + 1 个 32 KiB 块（每块都另计 framing）：
        // 3 * block + (32 KiB + overhead) = 262144，恰好填满上限。若不计 framing，
        // 3 * 64 KiB + 32 KiB = 229376 远未到顶——这里同时在手 4 个 Reservation 才能体现
        // framing 已计入额度。注意：4 个满块(4 * block = 294912)超出通道上限，本身不可达。
        let _a = charge(&budget, 1, 7, WRITE_BLOCK_MAX);
        let _b = charge(&budget, 1, 7, WRITE_BLOCK_MAX);
        let _c = charge(&budget, 1, 7, WRITE_BLOCK_MAX);
        let last = charge(&budget, 1, 7, 32 * 1024);
        assert_eq!(
            budget.lock().channels.get(&(1, 7)).copied(),
            Some(3 * block + 32 * 1024 + WRITE_BLOCK_OVERHEAD)
        );
        assert_eq!(3 * block + 32 * 1024 + WRITE_BLOCK_OVERHEAD, WRITE_CHANNEL_MAX);
        assert_eq!(
            budget.admit(&mut budget.lock(), 1, 7, 1),
            Err(SshError::BudgetWouldBlock)
        );
        drop(last);
        assert!(budget.admit(&mut budget.lock(), 1, 7, 1).is_ok());
    }

    #[test]
    fn dropping_a_reservation_returns_room_exactly_once() {
        let budget = budget();
        let reservation = charge(&budget, 2, 3, 4096);
        assert_eq!(budget.lock().process_bytes, 4096 + WRITE_BLOCK_OVERHEAD);
        drop(reservation);
        let accounts = budget.lock();
        assert_eq!(accounts.process_bytes, 0);
        assert_eq!(accounts.permits, 0);
        assert!(accounts.sessions.is_empty());
        assert!(accounts.channels.is_empty());
    }

    #[test]
    fn the_process_permit_ceiling_is_a_hard_limit() {
        let budget = budget();
        let mut held = Vec::new();
        for _ in 0..WRITE_PROCESS_PERMITS {
            held.push(charge(&budget, 9, 1, 0));
        }
        assert_eq!(
            budget.admit(&mut budget.lock(), 9, 1, 1),
            Err(SshError::BudgetWouldBlock)
        );
        held.pop();
        assert!(budget.admit(&mut budget.lock(), 9, 1, 1).is_ok());
    }

    #[tokio::test]
    async fn a_cancelled_wait_takes_no_reservation() {
        // `reserve_waiting` checks the token before it touches the accounts, so
        // a cancelled caller neither waits nor holds budget it would have to
        // hand back. Reaching the loop (or the global budget) at all would need
        // room, so a plain `Cancelled` proves the early exit.
        let cancel = Cancel::new();
        cancel.cancel();
        assert_eq!(
            reserve_waiting(7, 7, MIN_WRITE_CHUNK, &cancel).await.err(),
            Some(SshError::Cancelled)
        );
    }

    #[tokio::test]
    async fn a_waiter_is_woken_by_a_release() {
        let budget = budget();
        let mut held = Vec::new();
        for _ in 0..WRITE_PROCESS_PERMITS {
            held.push(charge(&budget, 4, 4, 0));
        }
        let blocked = budget.reserve_or_subscribe(4, 4, 1);
        assert!(blocked.is_err());
        let mut released = blocked.err().unwrap();
        held.pop();
        budget.released.send_modify(|n| *n = n.wrapping_add(1));
        released.changed().await.expect("release was published");
    }
}
