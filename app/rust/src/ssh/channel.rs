//! Per-channel event queues.
//!
//! Every channel owns one bounded queue. `Data` and `ExtendedData` frames go
//! into the same queue in arrival order, distinguished by the `Stdout` /
//! `Stderr` tag, so the reader never has to drain one stream before the other.
//! Window credit is returned only when a consumer takes bytes out of the queue
//! (see [`pop_async`](ChannelQueue::pop_async)), which is what keeps a paused
//! tunnel from buffering without bound: once the queue is full the actor stops
//! reading the socket and TCP back-pressure does the rest.
//!
//! The queue is the one place a reader waits without touching the actor thread:
//! a read subscribes to [`ChannelQueue::ready`] and parks on a Tokio future, so
//! an idle read costs no FFI worker and no actor command. Waking is a plain
//! counter bump, published under the queue lock, so a wakeup that races the
//! subscription is never lost.

use std::collections::VecDeque;
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::sync::{Arc, Mutex};

use tokio::sync::watch;

use crate::ssh::cancel::Cancel;
use crate::ssh::SshError;

/// Bytes held per channel before the socket read is paused.
pub(crate) const DEFAULT_QUEUE_BYTES: usize = 256 * 1024;

/// One item of the channel output stream.
///
/// The variant names and field names are part of the generated FRB bridge and
/// must not change.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ChannelEvent {
    Stdout { data: Vec<u8> },
    Stderr { data: Vec<u8> },
    ExitStatus { status: u32 },
    Eof,
    Close,
}

/// Clamp a caller supplied read size to something the bridge can carry.
pub(crate) fn bounded_len(max_bytes: u32) -> usize {
    max_bytes.clamp(1, 64 * 1024) as usize
}

pub(crate) fn weight(event: &ChannelEvent) -> usize {
    match event {
        ChannelEvent::Stdout { data } | ChannelEvent::Stderr { data } => data.len(),
        ChannelEvent::ExitStatus { .. } | ChannelEvent::Eof | ChannelEvent::Close => 0,
    }
}

/// Wakes the actor thread for work the command queue cannot carry: window
/// credit a reader returned, or a channel closing.
///
/// The flag is coalesced: many reads between two actor turns become one wakeup,
/// so the shutdown path can never queue behind a stream of credit commands.
#[derive(Default)]
pub(crate) struct Wake {
    pending: Mutex<bool>,
    cv: std::sync::Condvar,
}

impl Wake {
    pub(crate) fn notify(&self) {
        let mut pending = self.pending.lock().unwrap_or_else(|p| p.into_inner());
        *pending = true;
        self.cv.notify_all();
    }

    /// Wait up to `timeout`, or return at once if a wakeup is already pending.
    ///
    /// The flag is cleared on return, so the next actor turn re-evaluates its
    /// own state instead of spinning on a stale notification.
    pub(crate) fn wait_timeout(&self, timeout: std::time::Duration) {
        let mut pending = self.pending.lock().unwrap_or_else(|p| p.into_inner());
        if !*pending {
            let (guard, _) = self
                .cv
                .wait_timeout(pending, timeout)
                .unwrap_or_else(|p| p.into_inner());
            pending = guard;
        }
        *pending = false;
    }
}

pub(crate) struct ChannelQueue {
    inner: Mutex<QueueInner>,
    /// Bumped on every push and on close: readers subscribe, then re-check.
    ready: watch::Sender<u64>,
    /// One reader at a time per channel, released on drop or cancellation.
    reader_taken: AtomicBool,
    /// Window credit a consumer took but the actor has not sent yet.
    consumed: AtomicU32,
    /// Present when this queue is wired to an actor thread.
    wake: Option<Arc<Wake>>,
}

struct QueueInner {
    events: VecDeque<ChannelEvent>,
    bytes: usize,
    limit: usize,
    /// No further event will be produced; readers drain what is left and then
    /// get `ChannelClosed`.
    closed: bool,
    /// The terminal `Close` event is enqueued at most once.
    close_pushed: bool,
    /// Last exit status seen, kept after the queue drains so a late
    /// `wait_closed` can still report it.
    exit_status: Option<u32>,
}

impl ChannelQueue {
    pub(crate) fn new() -> Self {
        Self::with_limit(DEFAULT_QUEUE_BYTES)
    }

    pub(crate) fn with_limit(limit: usize) -> Self {
        Self::build(limit, None)
    }

    pub(crate) fn connected(limit: usize, wake: Arc<Wake>) -> Self {
        Self::build(limit, Some(wake))
    }

    fn build(limit: usize, wake: Option<Arc<Wake>>) -> Self {
        Self {
            inner: Mutex::new(QueueInner {
                events: VecDeque::new(),
                bytes: 0,
                limit,
                closed: false,
                close_pushed: false,
                exit_status: None,
            }),
            ready: watch::Sender::new(0),
            reader_taken: AtomicBool::new(false),
            consumed: AtomicU32::new(0),
            wake,
        }
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, QueueInner> {
        self.inner.lock().unwrap_or_else(|p| p.into_inner())
    }

    /// Append one event and report whether the queue still has room *after*
    /// it: `false` means this event filled the queue to its limit.
    pub(crate) fn push(&self, event: ChannelEvent) -> bool {
        let mut inner = self.lock();
        if let ChannelEvent::ExitStatus { status } = event {
            inner.exit_status = Some(status);
        }
        inner.bytes += weight(&event);
        inner.events.push_back(event);
        let room = inner.bytes < inner.limit;
        drop(inner);
        self.ready.send_modify(|n| *n = n.wrapping_add(1));
        room
    }

    /// Mark the channel finished and enqueue the terminal `Close` once.
    pub(crate) fn close(&self) {
        let mut inner = self.lock();
        if inner.closed {
            return;
        }
        inner.closed = true;
        if !inner.close_pushed {
            inner.close_pushed = true;
            inner.events.push_back(ChannelEvent::Close);
        }
        drop(inner);
        self.ready.send_modify(|n| *n = n.wrapping_add(1));
        if let Some(wake) = &self.wake {
            wake.notify();
        }
    }

    /// Try to take the channel's single reader slot.
    fn try_take_reader(self: &Arc<Self>) -> Result<ReadGuard, SshError> {
        if self
            .reader_taken
            .compare_exchange(false, true, Ordering::AcqRel, Ordering::Acquire)
            .is_err()
        {
            return Err(SshError::ChannelBusy);
        }
        Ok(ReadGuard {
            queue: self.clone(),
        })
    }

    /// Take the next event, waiting for it without blocking a thread.
    ///
    /// Only one reader may wait per channel; a second concurrent read fails
    /// with [`SshError::ChannelBusy`] instead of stealing events. Cancelling
    /// drops the wait without consuming anything, and releases the slot.
    pub(crate) async fn pop_async(
        self: &Arc<Self>,
        max_bytes: usize,
        cancel: &Cancel,
    ) -> Result<ChannelEvent, SshError> {
        let _guard = self.try_take_reader()?;
        let mut ready = self.ready.subscribe();
        loop {
            if let Some(event) = self.try_pop(max_bytes) {
                self.add_consumed(weight(&event));
                return Ok(event);
            }
            if self.is_closed() {
                return Err(SshError::ChannelClosed);
            }
            tokio::select! {
                biased;
                _ = cancel.cancelled() => return Err(SshError::Cancelled),
                changed = ready.changed() => {
                    if changed.is_err() {
                        // The sender only dies with the queue itself.
                        return Err(SshError::ChannelClosed);
                    }
                }
            }
        }
    }

    /// Non-blocking pop; `None` when nothing is queued yet.
    pub(crate) fn try_pop(&self, max_bytes: usize) -> Option<ChannelEvent> {
        let mut inner = self.lock();
        let event = inner.events.pop_front()?;
        inner.bytes = inner.bytes.saturating_sub(weight(&event));
        Some(split(event, max_bytes, &mut inner))
    }

    /// Record credit a consumer just freed. Coalesced: the actor sees at most
    /// one wakeup per batch, and the total is sent as one `WINDOW_ADJUST`.
    fn add_consumed(&self, bytes: usize) {
        if bytes == 0 {
            return;
        }
        let bytes = bytes.min(u32::MAX as usize) as u32;
        self.consumed.fetch_add(bytes, Ordering::AcqRel);
        if let Some(wake) = &self.wake {
            wake.notify();
        }
    }

    /// Take the accumulated credit for the actor to send, or `None`.
    pub(crate) fn take_consumed(&self) -> Option<u32> {
        match self.consumed.swap(0, Ordering::AcqRel) {
            0 => None,
            bytes => Some(bytes),
        }
    }

    /// Await the terminal close, then report the persisted exit code.
    pub(crate) async fn wait_closed_async(
        self: &Arc<Self>,
        cancel: &Cancel,
    ) -> Result<Option<u32>, SshError> {
        let mut ready = self.ready.subscribe();
        loop {
            {
                let inner = self.lock();
                if inner.closed {
                    return Ok(inner.exit_status);
                }
            }
            tokio::select! {
                biased;
                _ = cancel.cancelled() => return Err(SshError::Cancelled),
                changed = ready.changed() => {
                    if changed.is_err() {
                        let inner = self.lock();
                        if inner.closed {
                            return Ok(inner.exit_status);
                        }
                        return Err(SshError::ChannelClosed);
                    }
                }
            }
        }
    }

    pub(crate) fn is_full(&self) -> bool {
        let inner = self.lock();
        inner.bytes >= inner.limit
    }

    pub(crate) fn is_closed(&self) -> bool {
        self.lock().closed
    }

    /// Whether the actor has credit waiting to be sent.
    pub(crate) fn has_consumed(&self) -> bool {
        self.consumed.load(Ordering::Acquire) > 0
    }
}

/// Holds the channel's reader slot; dropping it (including when a cancelled
/// read future is dropped) frees it for the next read.
struct ReadGuard {
    queue: Arc<ChannelQueue>,
}

impl Drop for ReadGuard {
    fn drop(&mut self) {
        self.queue.reader_taken.store(false, Ordering::Release);
    }
}

fn split(
    event: ChannelEvent,
    max_bytes: usize,
    inner: &mut QueueInner,
) -> ChannelEvent {
    let (data, stderr) = match event {
        ChannelEvent::Stdout { data } => (data, false),
        ChannelEvent::Stderr { data } => (data, true),
        other => return other,
    };
    if data.len() <= max_bytes {
        return if stderr {
            ChannelEvent::Stderr { data }
        } else {
            ChannelEvent::Stdout { data }
        };
    }
    let rest = data[max_bytes..].to_vec();
    let head = data[..max_bytes].to_vec();
    inner.bytes += rest.len();
    let rest_event = if stderr {
        ChannelEvent::Stderr { data: rest }
    } else {
        ChannelEvent::Stdout { data: rest }
    };
    inner.events.push_front(rest_event);
    if stderr {
        ChannelEvent::Stderr { data: head }
    } else {
        ChannelEvent::Stdout { data: head }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_are_bounded() {
        assert_eq!(bounded_len(0), 1);
        assert_eq!(bounded_len(1024), 1024);
        assert_eq!(bounded_len(u32::MAX), 64 * 1024);
    }

    #[test]
    fn oversized_frames_keep_the_remainder() {
        let queue = ChannelQueue::with_limit(1024);
        queue.push(ChannelEvent::Stdout {
            data: vec![7; 10],
        });
        assert_eq!(
            queue.try_pop(4),
            Some(ChannelEvent::Stdout { data: vec![7; 4] })
        );
        assert_eq!(
            queue.try_pop(64),
            Some(ChannelEvent::Stdout { data: vec![7; 6] })
        );
    }

    #[test]
    fn stdout_and_stderr_are_delivered_in_arrival_order() {
        let queue = ChannelQueue::with_limit(1024);
        queue.push(ChannelEvent::Stdout { data: b"a".to_vec() });
        queue.push(ChannelEvent::Stderr { data: b"b".to_vec() });
        queue.push(ChannelEvent::Stdout { data: b"c".to_vec() });
        assert_eq!(queue.try_pop(64), Some(ChannelEvent::Stdout { data: b"a".to_vec() }));
        assert_eq!(queue.try_pop(64), Some(ChannelEvent::Stderr { data: b"b".to_vec() }));
        assert_eq!(queue.try_pop(64), Some(ChannelEvent::Stdout { data: b"c".to_vec() }));
    }

    #[tokio::test]
    async fn close_is_delivered_once_and_persists_the_exit_status() {
        let queue = Arc::new(ChannelQueue::with_limit(1024));
        queue.push(ChannelEvent::ExitStatus { status: 3 });
        queue.close();
        queue.close();
        let cancel = Cancel::new();
        assert_eq!(queue.pop_async(64, &cancel).await, Ok(ChannelEvent::ExitStatus { status: 3 }));
        assert_eq!(queue.pop_async(64, &cancel).await, Ok(ChannelEvent::Close));
        assert_eq!(
            queue.pop_async(64, &cancel).await,
            Err(SshError::ChannelClosed)
        );
        assert_eq!(queue.wait_closed_async(&cancel).await, Ok(Some(3)));
    }

    #[tokio::test]
    async fn a_cancelled_read_consumes_nothing() {
        let queue = Arc::new(ChannelQueue::with_limit(1024));
        queue.push(ChannelEvent::Stdout { data: b"keep".to_vec() });
        // The first read takes the queued frame, so the credit is pending...
        let cancel = Cancel::new();
        assert_eq!(
            queue.pop_async(64, &cancel).await,
            Ok(ChannelEvent::Stdout { data: b"keep".to_vec() })
        );
        assert_eq!(queue.take_consumed(), Some(4));
        // ...and a read cancelled while the queue is empty leaves it empty.
        let cancel = Cancel::new();
        let waiting = tokio::spawn({
            let queue = queue.clone();
            let cancel = cancel.clone();
            async move { queue.pop_async(64, &cancel).await }
        });
        tokio::task::yield_now().await;
        cancel.cancel();
        assert_eq!(waiting.await.expect("task"), Err(SshError::Cancelled));
        queue.push(ChannelEvent::Stdout { data: b"late".to_vec() });
        // The cancelled read never stole the frame and the slot is free again.
        assert_eq!(
            queue.pop_async(64, &Cancel::new()).await,
            Ok(ChannelEvent::Stdout { data: b"late".to_vec() })
        );
    }

    // 原写法错误：`holder` 先取走唯一事件就立刻返回（`pop_async` 一拿到事件就 return，
    // reader guard 随之 drop），却停在 `gate.acquire()` 上等一个永远不会来的许可；随后
    // 第二个 `pop_async` 面对「空队列 + 未关闭队列」，内部 `ready.changed()` 永不就绪，
    // 单线程测试任务就此自锁。正确做法是让第一个 reader 真的「正在等」时再验证拒绝。
    #[tokio::test]
    async fn a_second_reader_is_refused_and_freed_after_the_first_finishes() {
        let queue = Arc::new(ChannelQueue::with_limit(1024));
        let first = Cancel::new();
        // 第一个 reader 在空队列上挂起：它先取走唯一的 reader 槽，然后阻塞在
        // `ready.changed()` 上，不再有「等一个永远不会来的信号」的外部 gate。
        let holder = tokio::spawn({
            let queue = queue.clone();
            let first = first.clone();
            async move { queue.pop_async(64, &first).await }
        });
        tokio::task::yield_now().await;
        // 槽被占用：第二个并发 reader 被立即拒绝，不会偷事件。
        assert_eq!(
            queue.pop_async(64, &Cancel::new()).await,
            Err(SshError::ChannelBusy)
        );
        // 给第一个 reader 一个事件，让它返回；返回即释放 reader 槽。
        queue.push(ChannelEvent::Stdout { data: b"x".to_vec() });
        assert_eq!(
            holder.await.expect("task"),
            Ok(ChannelEvent::Stdout { data: b"x".to_vec() })
        );
        // 第一个结束后槽已释放：第二个 reader 能读到后续事件。
        queue.push(ChannelEvent::Stdout { data: b"y".to_vec() });
        assert_eq!(
            queue.pop_async(64, &Cancel::new()).await,
            Ok(ChannelEvent::Stdout { data: b"y".to_vec() })
        );
    }

    #[test]
    fn a_full_queue_reports_no_room() {
        let queue = ChannelQueue::with_limit(4);
        // `push` answers "is there room after this event", not "was this event
        // accepted": a frame that exactly fills the queue returns `false`, and
        // `is_full` agrees with that boundary.
        assert!(queue.push(ChannelEvent::Stdout { data: vec![0; 2] }));
        assert!(!queue.push(ChannelEvent::Stdout { data: vec![1; 2] }));
        assert!(queue.is_full());
        // Nothing is dropped past the limit either: the actor stops reading
        // the socket instead of discarding bytes.
        assert!(!queue.push(ChannelEvent::Stdout { data: vec![2; 1] }));
        // Every queued byte comes back intact and in arrival order.
        assert_eq!(queue.try_pop(64), Some(ChannelEvent::Stdout { data: vec![0; 2] }));
        assert_eq!(queue.try_pop(64), Some(ChannelEvent::Stdout { data: vec![1; 2] }));
        assert!(!queue.is_full());
        assert_eq!(queue.try_pop(64), Some(ChannelEvent::Stdout { data: vec![2; 1] }));
        // Fully drained: the room is back and a small frame fits again.
        assert!(!queue.is_full());
        assert!(queue.push(ChannelEvent::Stdout { data: vec![3; 1] }));
    }
}
