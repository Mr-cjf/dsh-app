//! Socket setup and error classification shared by the actor.
//!
//! Resolution and connection both run off the caller's thread: `tokio`'s
//! resolver and socket connect are polled against one shared deadline and the
//! caller's [`Cancel`], so the TCP stage is bounded by `connect_timeout` for
//! **DNS plus every candidate address together** — a second candidate never
//! gets a fresh budget.
//!
//! The [`CONNECT_SLOTS`] gate is held by the *actual* blocking resolver call,
//! not by the future that waits for it. `getaddrinfo` runs on tokio's bounded
//! blocking pool and cannot be interrupted, so after a cancel or timeout the
//! pool task keeps running to completion. The permit is therefore moved into
//! that task and only comes back when the call really finishes (including the
//! time it spends queued in front of it). Releasing the slot with the caller's
//! future would let a burst of slow names free all four slots at once and pile
//! unbounded work behind them; this way at most [`CONNECT_SLOTS`] resolutions
//! — running or queued — exist at any moment.
//!
//! The OS call itself is not preemptible: that is the honest limit. A late
//! answer is dropped with the future that no longer exists, so it never opens a
//! socket or starts an actor, and no thread is spawned per cancellation.
//!
//! A literal IPv4/IPv6 address skips the resolver entirely and connects
//! directly, still under the same slot and deadline.

use std::io;
use std::net::SocketAddr;
use std::sync::OnceLock;
use std::time::Duration;

use tokio::sync::{Semaphore, SemaphorePermit};

use crate::ssh::cancel::Cancel;
use crate::ssh::SshError;

/// How many connection attempts (and therefore blocking resolutions) may be
/// outstanding at once.
///
/// The permit is owned by the blocking `getaddrinfo` task for its whole life,
/// so a cancelled attempt still counts against this cap until the pool task it
/// left behind finishes — the cap is on real work, not on waiting futures.
const CONNECT_SLOTS: usize = 4;

fn connect_slots() -> &'static Semaphore {
    static SLOTS: OnceLock<Semaphore> = OnceLock::new();
    SLOTS.get_or_init(|| Semaphore::new(CONNECT_SLOTS))
}

/// A resolver seam: the only thing tests swap out. Production always uses
/// [`resolve_default`].
type ResolveFn = dyn Fn(&str, u16) -> io::Result<Vec<SocketAddr>> + Send + 'static;

/// Resolve and connect inside one `connect_timeout` budget.
///
/// The deadline is taken once, before the slot wait and DNS; every candidate
/// address and every poll uses that same instant, so N candidates cannot
/// stretch the stage to N × `connect_timeout`. `cancel` aborts the wait at
/// once and the future is dropped, which closes any socket this call had
/// already opened.
pub(crate) async fn connect(
    host: &str,
    port: u16,
    connect_timeout: Duration,
    cancel: &Cancel,
) -> Result<std::net::TcpStream, SshError> {
    connect_with(
        connect_slots(),
        host,
        port,
        connect_timeout,
        cancel,
        Box::new(resolve_default),
    )
    .await
}

async fn connect_with(
    slots: &'static Semaphore,
    host: &str,
    port: u16,
    connect_timeout: Duration,
    cancel: &Cancel,
    resolve: Box<ResolveFn>,
) -> Result<std::net::TcpStream, SshError> {
    let budget = at_least_one_millisecond(connect_timeout);
    let deadline = std::time::Instant::now() + budget;

    // Take a slot under the same absolute deadline and cancellation token as
    // the rest of the stage: the wait in front of the gate is part of the one
    // budget, not a fresh one.
    let permit = tokio::select! {
        biased;
        _ = cancel.cancelled() => return Err(SshError::Cancelled),
        _ = tokio::time::sleep_until(tokio::time::Instant::from_std(deadline)) => {
            return Err(SshError::Timeout)
        }
        slot = slots.acquire() => slot.map_err(|_| SshError::Internal(
            "the connect gate was closed".to_string(),
        ))?,
    };

    let (addrs, _slot): (Vec<SocketAddr>, Option<SemaphorePermit<'static>>) =
        match literal_addr(host, port) {
            // A literal address needs no resolver; the slot stays on this
            // stack until the connect stage is over.
            Some(addr) => (vec![addr], Some(permit)),
            None => {
                // Never spawn a blocking task that is already certain to be
                // abandoned: a cancel or a spent budget leaves no unwanted
                // resolver call behind.
                if cancel.is_cancelled() {
                    return Err(SshError::Cancelled);
                }
                if attempt_budget(deadline, std::time::Instant::now()).is_none() {
                    return Err(SshError::Timeout);
                }
                let owned_host = host.to_string();
                // The permit travels into the blocking closure, so the slot is
                // released only when `getaddrinfo` (or the queue before it) has
                // really finished. Dropping this future only detaches the pool
                // task; it does not free the slot early and it never opens a
                // socket for the answer nobody reads.
                let task = tokio::task::spawn_blocking(move || {
                    let resolved = resolve(&owned_host, port);
                    (resolved, permit)
                });
                tokio::select! {
                    biased;
                    _ = cancel.cancelled() => return Err(SshError::Cancelled),
                    _ = tokio::time::sleep_until(tokio::time::Instant::from_std(deadline)) => {
                        return Err(SshError::Timeout)
                    }
                    joined = task => match joined {
                        Ok((Ok(addrs), permit)) => (addrs, Some(permit)),
                        Ok((Err(error), permit)) => {
                            drop(permit);
                            return Err(SshError::Tcp(format!(
                                "could not resolve {host}: {error}"
                            )));
                        }
                        Err(error) => {
                            return Err(SshError::Tcp(format!(
                                "could not resolve {host}: resolver task failed: {error}"
                            )))
                        }
                    }
                }
            }
        };

    let mut last: Option<io::Error> = None;
    for addr in addrs {
        // A candidate that starts after the shared deadline is never tried:
        // a slow resolve cannot leave the stage running past its budget.
        if attempt_budget(deadline, std::time::Instant::now()).is_none() {
            return Err(SshError::Timeout);
        }
        let attempt = tokio::net::TcpStream::connect(addr);
        tokio::pin!(attempt);
        tokio::select! {
            biased;
            _ = cancel.cancelled() => return Err(SshError::Cancelled),
            _ = tokio::time::sleep_until(tokio::time::Instant::from_std(deadline)) => {
                return Err(SshError::Timeout)
            }
            connected = &mut attempt => match connected {
                Ok(stream) => {
                    let stream = stream.into_std().map_err(map_io)?;
                    let _ = stream.set_nodelay(true);
                    return Ok(stream);
                }
                Err(error) => last = Some(error),
            }
        }
    }
    Err(match last {
        Some(error) if is_timeout(error.kind()) => SshError::Timeout,
        Some(error) => SshError::Tcp(format!("could not connect to {host}:{port}: {error}")),
        None => SshError::Tcp(format!("could not resolve {host}: no addresses")),
    })
}

/// The address a literal IPv4/IPv6 `host` names, without a resolver call.
fn literal_addr(host: &str, port: u16) -> Option<SocketAddr> {
    host.parse::<std::net::IpAddr>()
        .ok()
        .map(|ip| SocketAddr::new(ip, port))
}

/// The production resolver: the blocking `getaddrinfo` call, run off the
/// caller's thread by `spawn_blocking`.
fn resolve_default(host: &str, port: u16) -> io::Result<Vec<SocketAddr>> {
    use std::net::ToSocketAddrs;
    (host, port)
        .to_socket_addrs()
        .map(|addrs| addrs.collect())
}

/// Time left before the stage deadline, or `None` once it has passed.
///
/// One deadline is shared by every candidate address, so this never grows.
fn attempt_budget(deadline: std::time::Instant, now: std::time::Instant) -> Option<Duration> {
    deadline
        .checked_duration_since(now)
        .filter(|left| !left.is_zero())
}

pub(crate) fn at_least_one_millisecond(timeout: Duration) -> Duration {
    timeout.max(Duration::from_millis(1))
}

pub(crate) fn is_timeout(kind: io::ErrorKind) -> bool {
    matches!(kind, io::ErrorKind::TimedOut | io::ErrorKind::WouldBlock)
}

/// Classify an I/O failure without collapsing the recoverable cases.
pub(crate) fn map_io(error: io::Error) -> SshError {
    if is_timeout(error.kind()) {
        SshError::Timeout
    } else {
        SshError::Io(error.to_string())
    }
}

/// Classify a protocol-layer failure from `puressh`.
pub(crate) fn map_error(error: puressh::Error) -> SshError {
    match error {
        puressh::Error::HostKeyRejected => SshError::HostKeyRejected,
        puressh::Error::AuthFailed => SshError::Auth("authentication failed".to_string()),
        puressh::Error::Io(error) if is_timeout(error.kind()) => SshError::Timeout,
        puressh::Error::Io(error) => SshError::Io(error.to_string()),
        puressh::Error::Disconnected { reason, description } => {
            SshError::Internal(format!("disconnected ({reason}): {description}"))
        }
        puressh::Error::Config(message) => SshError::Internal(message.to_string()),
        puressh::Error::Protocol(message) => SshError::Internal(message.to_string()),
        puressh::Error::Format(message) => SshError::Internal(message.to_string()),
        puressh::Error::Unsupported(message) => SshError::Internal(message.to_string()),
        other => SshError::Internal(other.to_string()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
    use std::sync::{Arc, Condvar, Mutex};

    #[test]
    fn timed_out_io_maps_to_timeout() {
        let error = puressh::Error::Io(io::Error::new(io::ErrorKind::TimedOut, "slow"));
        assert_eq!(map_error(error), SshError::Timeout);
    }

    #[test]
    fn other_io_stays_io() {
        let error = puressh::Error::Io(io::Error::new(io::ErrorKind::ConnectionReset, "gone"));
        assert!(matches!(map_error(error), SshError::Io(_)));
    }

    #[test]
    fn host_key_rejection_stays_distinguishable() {
        assert_eq!(
            map_error(puressh::Error::HostKeyRejected),
            SshError::HostKeyRejected
        );
    }

    #[test]
    fn one_deadline_is_shared_by_every_candidate() {
        let base = std::time::Instant::now();
        let deadline = base + Duration::from_secs(12);
        assert_eq!(
            attempt_budget(deadline, base),
            Some(Duration::from_secs(12))
        );
        // A later candidate sees the *remaining* time, never a fresh 12 s.
        assert_eq!(
            attempt_budget(deadline, base + Duration::from_secs(5)),
            Some(Duration::from_secs(7))
        );
    }

    #[test]
    fn a_candidate_that_starts_at_the_deadline_never_connects() {
        let deadline = std::time::Instant::now();
        assert_eq!(attempt_budget(deadline, deadline), None);
        assert_eq!(
            attempt_budget(deadline, deadline + Duration::from_millis(1)),
            None
        );
    }

    #[test]
    fn ip_literals_parse_without_a_resolver() {
        // A literal address (v4 and v6) is turned into a socket address
        // directly, and a name is not mistaken for one.
        assert_eq!(
            literal_addr("127.0.0.1", 22),
            Some("127.0.0.1:22".parse().unwrap())
        );
        assert_eq!(literal_addr("::1", 22), Some("[::1]:22".parse().unwrap()));
        assert_eq!(literal_addr("example.test", 22), None);
    }

    /// A resolver that parks inside the blocking call until the test opens it.
    struct Gate {
        entered: tokio::sync::Semaphore,
        entered_count: AtomicUsize,
        open: Mutex<bool>,
        opened: Condvar,
        finished: tokio::sync::Semaphore,
        finished_count: AtomicUsize,
    }

    impl Gate {
        fn new() -> Self {
            Self {
                entered: tokio::sync::Semaphore::new(0),
                entered_count: AtomicUsize::new(0),
                open: Mutex::new(false),
                opened: Condvar::new(),
                finished: tokio::sync::Semaphore::new(0),
                finished_count: AtomicUsize::new(0),
            }
        }

        /// Called from the blocking resolver thread.
        fn enter(&self) {
            self.entered_count.fetch_add(1, Ordering::SeqCst);
            self.entered.add_permits(1);
        }

        /// Blocked on a condvar, not on a timer: the test decides when it ends.
        fn wait_open(&self) {
            let mut open = self.open.lock().unwrap_or_else(|p| p.into_inner());
            while !*open {
                open = self
                    .opened
                    .wait(open)
                    .unwrap_or_else(|p| p.into_inner());
            }
        }

        fn open_all(&self) {
            *self.open.lock().unwrap_or_else(|p| p.into_inner()) = true;
            self.opened.notify_all();
        }

        fn finish(&self) {
            self.finished_count.fetch_add(1, Ordering::SeqCst);
            self.finished.add_permits(1);
        }

        fn entered(&self) -> usize {
            self.entered_count.load(Ordering::SeqCst)
        }

        fn finished(&self) -> usize {
            self.finished_count.load(Ordering::SeqCst)
        }
    }

    fn gated_resolver(gate: Arc<Gate>) -> Box<ResolveFn> {
        Box::new(move |_host: &str, _port: u16| -> io::Result<Vec<SocketAddr>> {
            gate.enter();
            gate.wait_open();
            gate.finish();
            // Port 1 has no listener on loopback, so the late answer would
            // fail to connect if it were ever used; the tests below only need
            // it to be a concrete address.
            Ok(vec![SocketAddr::from(([127, 0, 0, 1], 1))])
        })
    }

    fn test_slots() -> &'static Semaphore {
        Box::leak(Box::new(Semaphore::new(CONNECT_SLOTS)))
    }

    /// Four slow resolutions fill every slot; a fifth attempt must wait in
    /// front of the gate and never reach the resolver. Cancelling the waiter
    /// ends it at once without freeing a slot that a resolver still owns.
    #[tokio::test]
    async fn a_fifth_attempt_waits_for_a_slot_and_never_reaches_the_resolver() {
        let slots = test_slots();
        let gate = Arc::new(Gate::new());

        let mut workers = Vec::new();
        for _ in 0..CONNECT_SLOTS {
            let caller = Cancel::new();
            let resolver = gated_resolver(gate.clone());
            workers.push(tokio::spawn(async move {
                connect_with(
                    slots,
                    "slow.invalid",
                    22,
                    Duration::from_secs(30),
                    &caller,
                    resolver,
                )
                .await
            }));
        }

        // Wait until all four resolvers are really inside the blocking call.
        for _ in 0..CONNECT_SLOTS {
            gate.entered.acquire().await.unwrap().forget();
        }
        assert_eq!(gate.entered(), CONNECT_SLOTS);
        assert_eq!(slots.available_permits(), 0, "every slot is owned by a resolver");

        let fifth_cancel = Cancel::new();
        let fifth_caller = fifth_cancel.clone();
        let fifth_gate = gate.clone();
        let fifth = tokio::spawn(async move {
            connect_with(
                slots,
                "slow.invalid",
                22,
                Duration::from_secs(30),
                &fifth_caller,
                gated_resolver(fifth_gate),
            )
            .await
        });
        // Give the fifth task one poll so it parks on the gate.
        tokio::task::yield_now().await;
        assert_eq!(
            gate.entered(),
            CONNECT_SLOTS,
            "the fifth attempt must not start a fifth resolution"
        );

        fifth_cancel.cancel();
        // `TcpStream` is not `PartialEq`, so match on the variant instead of
        // comparing the whole `Result`.
        assert!(
            matches!(fifth.await.unwrap(), Err(SshError::Cancelled)),
            "a cancelled waiter ends as Cancelled"
        );
        assert_eq!(gate.entered(), CONNECT_SLOTS);
        assert_eq!(slots.available_permits(), 0, "a cancelled waiter frees no slot");

        // Let the four resolvers finish; the late answers are dropped with the
        // futures that already ended, and every slot comes back.
        gate.open_all();
        for worker in workers {
            let _ = worker.await;
        }
        let mut held = Vec::new();
        for _ in 0..CONNECT_SLOTS {
            held.push(slots.acquire().await.unwrap());
        }
        assert_eq!(gate.finished(), CONNECT_SLOTS);
    }

    /// Cancelling returns immediately, but the slot stays held until the
    /// blocking resolver actually finishes: the quota counts real work.
    #[tokio::test]
    async fn cancelling_a_lookup_returns_at_once_and_keeps_its_slot_until_the_resolver_finishes() {
        let slots = test_slots();
        let gate = Arc::new(Gate::new());

        let cancel = Cancel::new();
        let caller = cancel.clone();
        let resolver = gated_resolver(gate.clone());
        let task = tokio::spawn(async move {
            connect_with(
                slots,
                "slow.invalid",
                22,
                Duration::from_secs(30),
                &caller,
                resolver,
            )
            .await
        });

        gate.entered.acquire().await.unwrap().forget();
        assert_eq!(slots.available_permits(), CONNECT_SLOTS - 1);

        // The caller does not wait for the OS resolver.
        cancel.cancel();
        assert!(
            matches!(task.await.unwrap(), Err(SshError::Cancelled)),
            "a cancelled lookup ends as Cancelled without a socket"
        );
        assert_eq!(gate.finished(), 0, "the resolver is still running");
        assert_eq!(
            slots.available_permits(),
            CONNECT_SLOTS - 1,
            "an unfinished resolver keeps its slot"
        );

        // Only when the resolver really finishes does the slot come back.
        gate.open_all();
        gate.finished.acquire().await.unwrap().forget();
        let mut held = Vec::new();
        for _ in 0..CONNECT_SLOTS {
            held.push(slots.acquire().await.unwrap());
        }
        assert_eq!(gate.finished(), 1);
    }

    /// A literal address is connected without ever touching the resolver.
    #[tokio::test]
    async fn a_literal_address_is_connected_without_calling_the_resolver() {
        let slots = test_slots();

        for literal in ["127.0.0.1", "::1"] {
            let cancel = Cancel::new();
            let called = Arc::new(AtomicBool::new(false));
            let flag = called.clone();
            let resolver: Box<ResolveFn> = Box::new(move |_host: &str, _port: u16| {
                flag.store(true, Ordering::SeqCst);
                Ok(Vec::new())
            });
            // Port 1 on loopback has no listener (or, for a v6-only host, no
            // route), so the attempt fails — but only after a real TCP
            // attempt, never a resolver call.
            let result = connect_with(
                slots,
                literal,
                1,
                Duration::from_millis(200),
                &cancel,
                resolver,
            )
            .await;
            assert!(
                !called.load(Ordering::SeqCst),
                "{literal} must not go through the resolver"
            );
            assert!(
                matches!(result, Err(SshError::Tcp(_)) | Err(SshError::Timeout)),
                "got {result:?}"
            );
        }
    }
}
