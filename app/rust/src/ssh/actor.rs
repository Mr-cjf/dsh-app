//! One thread per connection owns the socket and the puressh driver.
//!
//! Every public wait in this module is asynchronous: the actor thread itself
//! never blocks on a caller, and callers never block an FFI worker. Completion
//! is delivered through `tokio::sync::oneshot` replies or through the hub's
//! `watch` channel, always subscribing before checking state so a wakeup cannot
//! be lost.
//!
//! Commands are bounded. Data commands (writes, opens, authentication) share a
//! fixed number of slots that matches the write-budget permit ceiling, and
//! control commands (shutdown, abandoned opens, forced termination) travel in a
//! separate queue that is always polled first, so a busy data path can never
//! delay teardown.

use std::collections::{HashMap, VecDeque};
use std::io::{Read, Write};
use std::net::TcpStream;
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

use puressh::auth::{ClientAuth, ClientStep};
use puressh::client::AlgoOverrides;
use puressh::driver::{ClientDriver, Event as DriverEvent};
use puressh::hazmat::channel::{
    ChannelEvent as RawEvent, ChannelOpen, ChannelRequest, ConnectionState, GlobalRequest,
};
use tokio::sync::oneshot;

use crate::ssh::auth::{password_credentials, public_key_credential, PreparedPrivateKey};
use crate::ssh::budget::{MIN_WRITE_CHUNK, WRITE_PROCESS_PERMITS};
use crate::ssh::cancel::Cancel;
use crate::ssh::channel::{ChannelEvent, ChannelQueue, Wake, DEFAULT_QUEUE_BYTES};
use crate::ssh::hostkey::{algorithm_name, fingerprint, key_blob_from_kex_reply, verify_by_name};
use crate::ssh::hub::Hub;
use crate::ssh::transport::{connect, map_error, map_io};
use crate::ssh::write::PermitSink;
use crate::ssh::{SshError, SshStage};

const POLL_LIVE: Duration = Duration::from_millis(2);
const POLL_IDLE: Duration = Duration::from_millis(200);

/// Data commands in flight. Matches the process-wide write permit ceiling so a
/// block that holds a permit always has a queue slot waiting for it.
const DATA_SLOTS: usize = WRITE_PROCESS_PERMITS;
/// Control commands are short lived; the queue only caps pathological callers.
const CONTROL_SLOTS: usize = 64;

/// A socket that reports `Interrupted` forever must not spin the actor thread.
const MAX_INTERRUPTED_RETRIES: usize = 8;

struct PinState {
    pinned: Option<Vec<u8>>,
    observed: Option<(String, String)>,
    mismatch: Option<(String, String)>,
}

#[derive(Clone)]
pub(crate) enum OpenKind {
    Exec {
        command: String,
    },
    DirectTcpip {
        target_host: String,
        target_port: u16,
        origin_host: String,
    },
}

type Reply<T> = oneshot::Sender<Result<T, SshError>>;

enum Command {
    Decide {
        kex_id: u64,
        allow: bool,
        reply: Reply<()>,
    },
    AuthenticatePassword {
        username: String,
        password: String,
        timeout: Duration,
        reply: Reply<()>,
    },
    AuthenticatePublicKey {
        username: String,
        key: PreparedPrivateKey,
        timeout: Duration,
        reply: Reply<()>,
    },
    Open {
        kind: OpenKind,
        timeout: Duration,
        reply: Reply<u64>,
        /// Cancelling the caller's wait does not cancel the channel open, so
        /// the token is kept here: a later tick closes a confirmation that
        /// arrives for an open nobody waits for.
        cancel: Cancel,
    },
    Write {
        channel: u64,
        data: Vec<u8>,
        sink: PermitSink,
    },
    SendEof {
        channel: u64,
        reply: Reply<()>,
    },
    CloseChannel {
        channel: u64,
        reply: Reply<()>,
    },
    ReleaseChannel {
        channel: u64,
    },
    Ping {
        timeout: Duration,
        reply: Reply<()>,
    },
    /// The caller cancelled an open before the server confirmed it.
    AbandonOpen {
        channel: u64,
    },
    /// Errors on this connection cannot be isolated; end it once.
    Terminate {
        cause: SshError,
    },
}

impl Command {
    fn settle(self, error: SshError) {
        match self {
            Command::Decide { reply, .. }
            | Command::AuthenticatePassword { reply, .. }
            | Command::AuthenticatePublicKey { reply, .. }
            | Command::SendEof { reply, .. }
            | Command::CloseChannel { reply, .. }
            | Command::Ping { reply, .. } => {
                let _ = reply.send(Err(error));
            }
            Command::Open { reply, .. } => {
                let _ = reply.send(Err(error));
            }
            Command::Write { sink, .. } => sink.settle_err(error),
            Command::ReleaseChannel { .. } | Command::AbandonOpen { .. } | Command::Terminate { .. } => {}
        }
    }
}

struct QueueState {
    control: VecDeque<Command>,
    data: VecDeque<Command>,
    terminal: Option<SshError>,
    shutdown: bool,
}

/// Bounded hand-off between callers and the connection thread.
pub(crate) struct CommandQueue {
    state: Mutex<QueueState>,
    wake: Arc<Wake>,
}

impl CommandQueue {
    fn new() -> Arc<Self> {
        Arc::new(Self {
            state: Mutex::new(QueueState {
                control: VecDeque::new(),
                data: VecDeque::new(),
                terminal: None,
                shutdown: false,
            }),
            wake: Arc::new(Wake::default()),
        })
    }

    pub(crate) fn wake(&self) -> Arc<Wake> {
        self.wake.clone()
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, QueueState> {
        self.state.lock().unwrap_or_else(|poison| poison.into_inner())
    }

    fn push_data(&self, command: Command) -> Result<(), SshError> {
        let mut state = self.lock();
        if let Some(error) = &state.terminal {
            return Err(error.clone());
        }
        if state.data.len() >= DATA_SLOTS {
            return Err(SshError::Internal(
                "the command queue is full; retry after writes drain".to_string(),
            ));
        }
        state.data.push_back(command);
        drop(state);
        self.wake.notify();
        Ok(())
    }

    fn push_control(&self, command: Command) -> Result<(), SshError> {
        let mut state = self.lock();
        if state.data.len() + state.control.len() >= DATA_SLOTS + CONTROL_SLOTS {
            return Err(SshError::Internal(
                "the control queue is full".to_string(),
            ));
        }
        if let Some(error) = state.terminal.clone() {
            // Clone before releasing the lock: the guard borrows `state`, so
            // the cause must outlive the drop.
            drop(state);
            command.settle(error.clone());
            return Err(error);
        }
        state.control.push_back(command);
        drop(state);
        self.wake.notify();
        Ok(())
    }

    fn pop(&self) -> Option<Command> {
        let mut state = self.lock();
        state
            .control
            .pop_front()
            .or_else(|| state.data.pop_front())
    }

    fn wait_timeout(&self, timeout: Duration) {
        self.wake.wait_timeout(timeout);
    }

    fn request_shutdown(&self) {
        {
            let mut state = self.lock();
            state.shutdown = true;
        }
        self.wake.notify();
    }

    fn shutdown_requested(&self) -> bool {
        self.lock().shutdown
    }

    /// Publish the terminal cause, refuse later pushes and wake queued callers.
    ///
    /// Idempotent: the first cause wins and later calls only release whatever
    /// is still queued with that same cause.
    fn finish(&self, error: &SshError) {
        let (cause, queued): (SshError, Vec<Command>) = {
            let mut state = self.lock();
            if state.terminal.is_none() {
                state.terminal = Some(error.clone());
            }
            let cause = state.terminal.clone().unwrap_or_else(|| error.clone());
            // Drain one queue at a time: `chain` over both `drain(..)` calls in
            // a single expression would borrow `state` mutably twice.
            let mut queued: Vec<Command> = state.control.drain(..).collect();
            queued.extend(state.data.drain(..));
            (cause, queued)
        };
        for command in queued {
            command.settle(cause.clone());
        }
        self.wake.notify();
    }
}

pub(crate) struct ActorHandle {
    queue: Arc<CommandQueue>,
    hub: Arc<Hub>,
}

impl ActorHandle {
    /// Start one connection attempt.
    ///
    /// Resolution and the TCP connect happen here, on the caller's async task,
    /// bound by `connect_timeout` and `cancel` (see [`crate::ssh::transport`]).
    /// Only a connected, still-wanted socket is handed to the actor thread: a
    /// cancel or timeout that lands first never spawns a live actor, and the
    /// socket this call did open is dropped (closed) with it. The returned
    /// handle always exists; a failed start is published through the hub, so
    /// the caller's `wait_host_key` sees the real cause.
    pub(crate) async fn spawn(
        host: String,
        port: u16,
        kex_id: u64,
        compress: bool,
        connect_timeout: Duration,
        handshake_timeout: Duration,
        cancel: &Cancel,
    ) -> Self {
        let queue = CommandQueue::new();
        let hub = Arc::new(Hub::new(kex_id));
        let started = match connect(&host, port, connect_timeout, cancel).await {
            Ok(stream) => {
                if cancel.is_cancelled() {
                    // The socket landed after the caller gave up: it is ours,
                    // so closing it here (by dropping it) is the whole cleanup.
                    Err(SshError::Cancelled)
                } else {
                    // `set_nonblocking` is a property of the socket, not the
                    // result: hand the same socket on once it is set.
                    stream.set_nonblocking(true).map_err(map_io).map(|()| stream)
                }
            }
            Err(error) => Err(error),
        };
        match started {
            Err(error) => {
                hub.finish(error.clone());
                queue.finish(&error);
                Self { queue, hub }
            }
            Ok(stream) => {
                let thread_queue = queue.clone();
                let thread_hub = hub.clone();
                thread::spawn(move || {
                    match Conn::new(
                        stream,
                        thread_queue.clone(),
                        thread_hub.clone(),
                        compress,
                        handshake_timeout,
                    ) {
                        Ok(conn) => conn.drive(),
                        Err(error) => {
                            thread_hub.finish(error.clone());
                            thread_queue.finish(&error);
                        }
                    }
                });
                Self { queue, hub }
            }
        }
    }

    pub(crate) fn hub(&self) -> Arc<Hub> {
        self.hub.clone()
    }

    async fn await_reply<T>(&self, rx: oneshot::Receiver<Result<T, SshError>>, cancel: &Cancel) -> Result<T, SshError> {
        tokio::select! {
            biased;
            _ = cancel.cancelled() => Err(SshError::Cancelled),
            received = rx => match received {
                Ok(result) => result,
                Err(_) => Err(SshError::SessionClosed),
            },
        }
    }

    /// A cancelled decision cannot leave a half-open attempt: end the session.
    pub(crate) async fn decide(&self, kex_id: u64, allow: bool, cancel: &Cancel) -> Result<(), SshError> {
        let (reply, rx) = oneshot::channel();
        self.queue.push_data(Command::Decide { kex_id, allow, reply })?;
        let result = self.await_reply(rx, cancel).await;
        if matches!(result, Err(SshError::Cancelled)) {
            // The attempt is stuck at the prompt with nobody left to answer it.
            self.terminate(SshError::Cancelled);
        }
        result
    }

    pub(crate) async fn authenticate_password(
        &self,
        username: &str,
        password: &str,
        timeout: Duration,
        cancel: &Cancel,
    ) -> Result<(), SshError> {
        let (reply, rx) = oneshot::channel();
        self.queue.push_data(Command::AuthenticatePassword {
            username: username.to_string(),
            password: password.to_string(),
            timeout,
            reply,
        })?;
        let result = self.await_reply(rx, cancel).await;
        if matches!(result, Err(SshError::Cancelled)) {
            // A half-finished auth exchange cannot be resumed.
            self.terminate(SshError::Cancelled);
        }
        result
    }

    pub(crate) async fn authenticate_public_key(
        &self,
        username: &str,
        key: PreparedPrivateKey,
        timeout: Duration,
        cancel: &Cancel,
    ) -> Result<(), SshError> {
        let (reply, rx) = oneshot::channel();
        self.queue.push_data(Command::AuthenticatePublicKey {
            username: username.to_string(),
            key,
            timeout,
            reply,
        })?;
        let result = self.await_reply(rx, cancel).await;
        if matches!(result, Err(SshError::Cancelled)) {
            self.terminate(SshError::Cancelled);
        }
        result
    }

    pub(crate) async fn open(&self, kind: OpenKind, timeout: Duration, cancel: &Cancel) -> Result<u64, SshError> {
        let (reply, rx) = oneshot::channel();
        self.queue.push_data(Command::Open {
            kind,
            timeout,
            reply,
            cancel: cancel.clone(),
        })?;
        let result = self.await_reply(rx, cancel).await;
        if let Ok(channel) = &result {
            if cancel.is_cancelled() {
                // The confirmation won the race; close what nobody will read.
                self.abandon_open(*channel);
            }
        }
        result
    }

    pub(crate) fn submit_write(&self, channel: u64, data: Vec<u8>, sink: PermitSink) -> Result<(), SshError> {
        self.queue.push_data(Command::Write { channel, data, sink })
    }

    pub(crate) async fn send_eof(&self, channel: u64, cancel: &Cancel) -> Result<(), SshError> {
        let (reply, rx) = oneshot::channel();
        self.queue.push_data(Command::SendEof { channel, reply })?;
        self.await_reply(rx, cancel).await
    }

    pub(crate) async fn close_channel(&self, channel: u64, cancel: &Cancel) -> Result<(), SshError> {
        let (reply, rx) = oneshot::channel();
        self.queue.push_data(Command::CloseChannel { channel, reply })?;
        self.await_reply(rx, cancel).await
    }

    /// Best effort: a control slot shortage only defers the release to session
    /// teardown, it never blocks the caller.
    pub(crate) fn release_channel(&self, channel: u64) {
        let _ = self.queue.push_control(Command::ReleaseChannel { channel });
    }

    pub(crate) async fn ping(&self, timeout: Duration, cancel: &Cancel) -> Result<(), SshError> {
        let (reply, rx) = oneshot::channel();
        self.queue.push_data(Command::Ping { timeout, reply })?;
        let result = self.await_reply(rx, cancel).await;
        if cancel.is_cancelled() {
            // A keepalive has no request id: once one is in flight the reply
            // cannot be told apart from a later one, so the session ends.
            self.terminate(SshError::Cancelled);
        }
        result
    }

    pub(crate) fn abandon_open(&self, channel: u64) {
        let _ = self.queue.push_control(Command::AbandonOpen { channel });
    }

    pub(crate) fn terminate(&self, cause: SshError) {
        let _ = self.queue.push_control(Command::Terminate { cause });
    }

    /// Ask the actor thread to stop and wait until it published its terminal
    /// cause.
    ///
    /// The wait uses the caller's `cancel`: a cancel only stops *this* wait,
    /// it never abandons the teardown already under way. `request_shutdown` is
    /// a flag write plus a notify, so this call is short and holds no I/O.
    pub(crate) async fn shutdown(&self, cancel: &Cancel) -> Result<(), SshError> {
        self.queue.request_shutdown();
        let _ = self.hub.wait_terminal(cancel).await;
        Ok(())
    }
}

impl Drop for ActorHandle {
    fn drop(&mut self) {
        // Best effort: the thread also exits when it notices the shutdown flag.
        self.queue.request_shutdown();
    }
}

// ---------------------------------------------------------------------------
// the connection thread

struct PendingOpen {
    kind: OpenKind,
    reply: Reply<u64>,
    deadline: Instant,
    /// The caller's token. If it fires before the confirmation arrives, the
    /// freshly opened channel is closed at once instead of being handed to
    /// nobody.
    cancel: Cancel,
}

#[derive(Debug)]
struct PendingRequest {
    reply: Reply<u64>,
    deadline: Instant,
}

struct PendingWrite {
    channel: u32,
    data: Vec<u8>,
    offset: usize,
    sink: PermitSink,
}

struct PendingCall {
    reply: Reply<()>,
    deadline: Instant,
}

/// Bytes accepted by the socket up to `offset` release the block's budget.
struct DrainMark {
    offset: u64,
    sink: Option<PermitSink>,
}

struct Conn {
    stream: TcpStream,
    driver: ClientDriver,
    channels: ConnectionState,
    auth: Option<ClientAuth>,
    queue: Arc<CommandQueue>,
    hub: Arc<Hub>,
    pin: Arc<Mutex<PinState>>,
    queues: HashMap<u32, Arc<ChannelQueue>>,
    pending_opens: HashMap<u32, PendingOpen>,
    /// Channels whose open the caller abandoned; a late confirmation closes them.
    late_close: Vec<u32>,
    pending_requests: HashMap<u32, PendingRequest>,
    pending_ping: Option<PendingCall>,
    pending_auth: Option<Reply<()>>,
    pending_writes: VecDeque<PendingWrite>,
    /// Application data that arrived before authentication started.
    early_app: VecDeque<Vec<u8>>,
    out: VecDeque<u8>,
    /// Bytes already accepted by the socket, counted from connection start.
    written: u64,
    /// Blocks fully encoded into the driver, waiting for the next flush to
    /// learn where their last byte landed in `out`.
    pending_marks: Vec<PermitSink>,
    marks: VecDeque<DrainMark>,
    handshake_deadline: Option<Instant>,
    auth_deadline: Option<Instant>,
    closed: bool,
}

impl Conn {
    fn new(
        stream: TcpStream,
        queue: Arc<CommandQueue>,
        hub: Arc<Hub>,
        compress: bool,
        handshake_timeout: Duration,
    ) -> Result<Self, SshError> {
        let pin = Arc::new(Mutex::new(PinState {
            pinned: None,
            observed: None,
            mismatch: None,
        }));
        let factory_pin = pin.clone();
        let factory = Box::new(
            move |reply: &[u8], runner: &puressh::hazmat::transport::KexRunner| {
                let blob = key_blob_from_kex_reply(reply)?;
                let mut state = factory_pin.lock().unwrap();
                if let Some(pinned) = &state.pinned {
                    if pinned.as_slice() != blob {
                        let (_, expected) = state
                            .observed
                            .clone()
                            .unwrap_or_else(|| (String::new(), String::new()));
                        state.mismatch = Some((expected, fingerprint(blob)));
                        return Err(puressh::Error::HostKeyRejected);
                    }
                } else {
                    let name = algorithm_name(blob).unwrap_or("unknown").to_string();
                    let print = fingerprint(blob);
                    state.pinned = Some(blob.to_vec());
                    state.observed = Some((name, print));
                }
                let negotiated = runner
                    .negotiated()
                    .ok_or(puressh::Error::Protocol("kex: no negotiated algorithms"))?;
                verify_by_name(&negotiated.host_key, blob)
            },
        );
        let mut overrides = AlgoOverrides::default();
        overrides.compression = Some(compress);
        let mut driver = ClientDriver::new(overrides, factory);
        let now = Instant::now();
        driver.start(now).map_err(map_error)?;
        hub.set_stage(SshStage::Handshake);
        Ok(Self {
            stream,
            driver,
            channels: ConnectionState::new(),
            auth: None,
            queue,
            hub,
            pin,
            queues: HashMap::new(),
            pending_opens: HashMap::new(),
            late_close: Vec::new(),
            pending_requests: HashMap::new(),
            pending_ping: None,
            pending_auth: None,
            pending_writes: VecDeque::new(),
            early_app: VecDeque::new(),
            out: VecDeque::new(),
            written: 0,
            pending_marks: Vec::new(),
            marks: VecDeque::new(),
            handshake_deadline: Some(now + handshake_timeout),
            auth_deadline: None,
            closed: false,
        })
    }

    fn drive(mut self) {
        loop {
            let now = Instant::now();
            if let Err(error) = self.tick(now) {
                let error = self.enrich(error);
                self.fail(error);
                return;
            }
            if self.closed {
                return;
            }
            if self.queue.shutdown_requested() {
                self.destroy();
                return;
            }
            let mut worked = false;
            while let Some(command) = self.queue.pop() {
                worked = true;
                if let Err(error) = self.handle(command, Instant::now()) {
                    let error = self.enrich(error);
                    self.fail(error);
                    return;
                }
                if self.closed {
                    return;
                }
            }
            if worked {
                continue;
            }
            self.queue.wait_timeout(self.poll_interval());
        }
    }

    /// When a re-KEX presented a different host key, report both fingerprints
    /// instead of the bare refusal the verifier can produce. A connection that
    /// dies while the prompt is still open is reported as unverified, so the
    /// caller can tell "user never answered" from "server proved a bad key".
    fn enrich(&self, error: SshError) -> SshError {
        if matches!(error, SshError::HostKeyRejected) {
            return match self.pin.lock().unwrap().mismatch.clone() {
                Some((expected, actual)) => SshError::HostKeyMismatch { expected, actual },
                None => error,
            };
        }
        if matches!(self.hub.stage(), SshStage::HostKeyPending)
            && matches!(error, SshError::Io(_) | SshError::SessionClosed)
        {
            return SshError::HostKeyUnverified;
        }
        error
    }

    /// Tear the connection down from our side.
    ///
    /// Every live channel gets an explicit `SSH_MSG_CHANNEL_CLOSE` before the
    /// socket goes away, so the server releases its side too, and every queue is
    /// closed so a waiter wakes instead of waiting forever.
    fn destroy(&mut self) {
        let ids: Vec<u32> = self.queues.keys().copied().collect();
        let mut payloads = Vec::new();
        for id in ids {
            if self.channels.channel(id).is_some() {
                if let Ok(payload) = self.channels.send_eof(id) {
                    payloads.push(payload);
                }
                if let Ok(payload) = self.channels.send_close(id) {
                    payloads.push(payload);
                }
            }
            if let Some(queue) = self.queues.get(&id) {
                queue.close();
            }
        }
        for payload in payloads {
            let _ = self.driver.enqueue_payload(&payload);
        }
        // Flushing the close notices is best effort: a dead socket must not
        // hide the cause the caller is about to read. `Hub::finish` is
        // first-wins, so an earlier real cause survives; with none, the flush
        // error is reported instead of a generic close, and teardown still
        // finishes either way.
        let flush_error = self.flush().err();
        self.closed = true;
        self.hub.finish(flush_error.unwrap_or(SshError::SessionClosed));
        self.hub.close_all();
        self.queue.finish(&SshError::SessionClosed);
    }

    fn poll_interval(&self) -> Duration {
        let ready = matches!(self.hub.stage(), SshStage::Ready);
        if ready && self.queues.values().all(|queue| queue.is_closed()) {
            POLL_IDLE
        } else {
            POLL_LIVE
        }
    }

    fn tick(&mut self, now: Instant) -> Result<(), SshError> {
        self.pump_read(now)?;
        self.check_deadlines(now)?;
        self.driver.handle_timeout(now).map_err(map_error)?;
        self.drain_events(now)?;
        self.replenish_consumed()?;
        self.flush()
    }

    // -- socket ------------------------------------------------------------

    fn pump_read(&mut self, now: Instant) -> Result<(), SshError> {
        if self.back_pressure() {
            return Ok(());
        }
        let mut buf = [0u8; 16 * 1024];
        loop {
            match self.stream.read(&mut buf) {
                Ok(0) => return Err(SshError::Io("connection closed by peer".to_string())),
                Ok(n) => self.feed(&buf[..n], now)?,
                Err(error) if error.kind() == std::io::ErrorKind::WouldBlock => return Ok(()),
                Err(error) => return Err(map_io(error)),
            }
            if self.back_pressure() {
                return Ok(());
            }
        }
    }

    /// Stop draining the socket while a channel queue is full. TCP then pushes
    /// back on the peer instead of this process buffering without bound.
    ///
    /// A closed queue is ignored: its remaining bytes are for a reader that is
    /// already done, and it can no longer grow.
    fn back_pressure(&self) -> bool {
        self.queues
            .values()
            .any(|queue| queue.is_full() && !queue.is_closed())
    }

    fn feed(&mut self, data: &[u8], now: Instant) -> Result<(), SshError> {
        // Decode one packet per call and drain events in between: that is what
        // keeps `USERAUTH_SUCCESS` and the first packet compressed under
        // `zlib@openssh.com` (often in the same read) from sharing a decode.
        // `notify_auth_success` runs inside the drain, so compression is on
        // before the next `feed_one`.
        let mut pending = data;
        loop {
            let progressed = feed_one(&mut self.driver, pending, now)?;
            pending = &[];
            self.drain_events(now)?;
            if !progressed {
                return Ok(());
            }
        }
    }

    /// Push pending driver frames into `out`, then hand them to the socket.
    ///
    /// A hard socket error is reported instead of being swallowed, so the
    /// caller's session fails with the real cause. A zero-byte write on a
    /// non-empty buffer is a broken socket, not back-pressure.
    fn flush(&mut self) -> Result<(), SshError> {
        while let Some(frame) = self.driver.poll_transmit() {
            self.out.extend(frame);
        }
        self.arm_marks();
        let drained = drain_out(&mut self.stream, &mut self.out)?;
        self.written += drained as u64;
        self.settle_marks();
        Ok(())
    }

    /// Blocks that are fully encoded are anchored at the end of `out` only when
    /// the driver has no deferred bytes left (a rekey keeps them inside the
    /// driver). Anchoring earlier would return budget for bytes the socket has
    /// not accepted yet.
    fn arm_marks(&mut self) {
        if self.pending_marks.is_empty() || self.driver.is_kexing() {
            return;
        }
        let offset = self.written + self.out.len() as u64;
        for sink in self.pending_marks.drain(..) {
            self.marks.push_back(DrainMark {
                offset,
                sink: Some(sink),
            });
        }
    }

    fn settle_marks(&mut self) {
        while let Some(front) = self.marks.front() {
            if front.offset > self.written {
                break;
            }
            let mut front = self.marks.pop_front().expect("front was checked");
            if let Some(sink) = front.sink.take() {
                sink.settle_ok();
            }
        }
    }

    // -- driver events -----------------------------------------------------

    fn drain_events(&mut self, _now: Instant) -> Result<(), SshError> {
        while let Some(event) = self.driver.poll_event() {
            match event {
                DriverEvent::HandshakeComplete => self.on_handshake_complete()?,
                DriverEvent::AppData(payload) => self.on_app_data(&payload)?,
                _ => {}
            }
        }
        Ok(())
    }

    fn on_handshake_complete(&mut self) -> Result<(), SshError> {
        let observed = self.pin.lock().unwrap().observed.clone();
        let Some((key_type, print)) = observed else {
            return Err(SshError::Internal(
                "handshake finished without a host key".to_string(),
            ));
        };
        self.hub.set_host_key(key_type, print);
        self.handshake_deadline = None;
        self.flush()
    }

    fn on_app_data(&mut self, payload: &[u8]) -> Result<(), SshError> {
        match self.hub.stage() {
            SshStage::Ready => self.on_channel_packet(payload),
            SshStage::Authenticating => {
                self.on_auth_packet(payload);
                Ok(())
            }
            _ => {
                self.early_app.push_back(payload.to_vec());
                Ok(())
            }
        }
    }

    // -- authentication ----------------------------------------------------

    fn on_auth_packet(&mut self, payload: &[u8]) {
        // Run the auth state machine first and drop the borrow before touching
        // the driver or the hub: `ClientStep::Success` clears `self.auth`.
        let step = match self.auth.as_mut() {
            Some(auth) => auth.on_packet(payload),
            None => return,
        };
        match step {
            Ok(ClientStep::Send(bytes)) => {
                if let Err(error) = self.driver.enqueue_payload(&bytes) {
                    self.fail(map_error(error));
                }
            }
            Ok(ClientStep::Success) => {
                // Turns on compression inside the codec. `feed` decodes one
                // packet per call and drains events in between, so this runs
                // before the next packet — the first one compressed under
                // `zlib@openssh.com` — is decoded.
                self.driver.notify_auth_success();
                self.auth_deadline = None;
                self.auth = None;
                self.hub.set_stage(SshStage::Ready);
                if let Some(reply) = self.pending_auth.take() {
                    let _ = reply.send(Ok(()));
                }
            }
            Ok(ClientStep::Failed { .. }) => {
                self.auth_deadline = None;
                self.auth = None;
                let error = SshError::Auth("authentication failed".to_string());
                self.hub.finish(error.clone());
                if let Some(reply) = self.pending_auth.take() {
                    let _ = reply.send(Err(error));
                }
            }
            // `ClientStep` is `#[non_exhaustive]`; banners and idle need no action.
            Ok(_) => {}
            Err(error) => {
                self.auth_deadline = None;
                self.auth = None;
                let mapped = map_error(error);
                self.hub.finish(mapped.clone());
                if let Some(reply) = self.pending_auth.take() {
                    let _ = reply.send(Err(mapped));
                }
            }
        }
    }

    fn begin_auth(&mut self, mut auth: ClientAuth, timeout: Duration) -> Result<(), SshError> {
        let start = auth.start();
        self.driver.enqueue_payload(&start).map_err(map_error)?;
        self.auth = Some(auth);
        self.auth_deadline = Some(Instant::now() + timeout);
        // Banners that arrived before the first credential are replayed here so
        // nothing is lost between the handshake and the first request.
        while let Some(payload) = self.early_app.pop_front() {
            self.on_auth_packet(&payload);
        }
        self.flush()
    }

    // -- channels ----------------------------------------------------------

    fn on_channel_packet(&mut self, payload: &[u8]) -> Result<(), SshError> {
        let event = match self.channels.on_packet(payload) {
            Ok(event) => event,
            Err(error) => return Err(map_error(error)),
        };
        self.on_channel_event(event)
    }

    fn on_channel_event(&mut self, event: RawEvent) -> Result<(), SshError> {
        match event {
            RawEvent::OpenConfirmed { channel } => self.on_open_confirmed(channel),
            RawEvent::OpenFailed {
                channel,
                reason,
                description,
            } => self.on_open_failed(channel, reason, &description),
            RawEvent::Data { channel, data } => {
                self.push(channel, ChannelEvent::Stdout { data });
                Ok(())
            }
            RawEvent::ExtendedData {
                channel,
                code,
                data,
            } => {
                if code == 1 {
                    self.push(channel, ChannelEvent::Stderr { data });
                }
                Ok(())
            }
            RawEvent::WindowAdjust { .. } => {
                self.flush_writes()?;
                self.flush()
            }
            RawEvent::Eof { channel } => {
                self.push(channel, ChannelEvent::Eof);
                Ok(())
            }
            RawEvent::Close { channel } => {
                // Answer the peer's close so the channel is torn down on both
                // sides; the queue keeps the exit status for late readers.
                if self.channels.channel(channel).is_some() {
                    if let Ok(payload) = self.channels.send_close(channel) {
                        let _ = self.driver.enqueue_payload(&payload);
                    }
                }
                self.settle(channel);
                Ok(())
            }
            RawEvent::Request {
                channel,
                request,
                want_reply,
            } => self.on_channel_request(channel, request, want_reply),
            RawEvent::Success { channel } => {
                // A request answers in order, so the oldest pending one belongs
                // to this channel. Nothing pending means the caller already
                // timed out: drop the orphaned queue instead of leaking it.
                if let Some(pending) = self.pending_requests.remove(&channel) {
                    if let Some(queue) = self.queues.get(&channel).cloned() {
                        self.hub.add_channel(channel, queue);
                    }
                    let _ = pending.reply.send(Ok(channel as u64));
                } else if let Some(queue) = self.queues.remove(&channel) {
                    queue.close();
                    self.hub.remove_channel(channel as u64);
                }
                Ok(())
            }
            RawEvent::Failure { channel } => {
                if let Some(pending) = self.pending_requests.remove(&channel) {
                    let _ = pending.reply.send(Err(SshError::Internal(
                        "the server refused the channel request".to_string(),
                    )));
                }
                if let Some(queue) = self.queues.remove(&channel) {
                    queue.close();
                }
                self.hub.remove_channel(channel as u64);
                Ok(())
            }
            RawEvent::GlobalSuccess { .. } | RawEvent::GlobalFailure => {
                if let Some(pending) = self.pending_ping.take() {
                    // Either answer confirms the round trip.
                    let _ = pending.reply.send(Ok(()));
                }
                Ok(())
            }
            RawEvent::GlobalRequest { request, want_reply } => {
                if want_reply {
                    let payload = match request {
                        GlobalRequest::Keepalive => self.channels.send_global_success(&[]),
                        _ => self.channels.send_global_failure(),
                    };
                    self.driver.enqueue_payload(&payload).map_err(map_error)?;
                }
                Ok(())
            }
            _ => Ok(()),
        }
    }

    fn push(&mut self, channel: u32, event: ChannelEvent) {
        if let Some(queue) = self.queues.get(&channel) {
            queue.push(event);
        }
    }

    fn on_open_confirmed(&mut self, channel: u32) -> Result<(), SshError> {
        if self.late_close.iter().any(|id| *id == channel) {
            // The caller already gave up on this open; close it at once so the
            // server does not keep a channel nobody will ever read.
            self.late_close.retain(|id| *id != channel);
            let payload = self.channels.send_close(channel).map_err(map_error)?;
            self.driver.enqueue_payload(&payload).map_err(map_error)?;
            if let Some(queue) = self.queues.remove(&channel) {
                queue.close();
            }
            self.hub.remove_channel(channel as u64);
            return self.flush();
        }
        let Some(pending) = self.pending_opens.remove(&channel) else {
            return Ok(());
        };
        let PendingOpen {
            kind,
            reply,
            deadline,
            cancel,
        } = pending;
        if cancel.is_cancelled() {
            // The caller stopped waiting before this confirmation landed: the
            // channel exists now, so close it instead of handing out an id
            // nobody will read from or release.
            self.close_channel_id(channel)?;
            let _ = reply.send(Err(SshError::Cancelled));
            return self.flush();
        }
        match kind {
            OpenKind::Exec { command } => {
                let sent = match self
                    .channels
                    .send_request(channel, ChannelRequest::Exec { command }, true)
                {
                    Ok(payload) => self.driver.enqueue_payload(&payload),
                    Err(error) => Err(error),
                }
                .map_err(map_error);
                match hand_over_exec_request(reply, deadline, sent) {
                    Ok(request) => {
                        self.pending_requests.insert(channel, request);
                    }
                    Err(error) => {
                        // The caller already has the real error. The open never
                        // became a live channel, so returning the error lets the
                        // normal failure path tear the session down; no reply is
                        // left dangling and nothing is registered with the hub.
                        return Err(error);
                    }
                }
            }
            OpenKind::DirectTcpip { .. } => {
                // A peer that advertises a pathological packet size would force
                // the write path into an unbounded number of tiny frames; that
                // cannot be covered by the per-block framing allowance.
                let too_small = self
                    .channels
                    .channel(channel)
                    .is_none_or(|state| state.remote_max_packet < 1024 + 9);
                if too_small {
                    let error = SshError::Internal(
                        "the peer advertised an unusable maximum packet size".to_string(),
                    );
                    if let Some(queue) = self.queues.remove(&channel) {
                        queue.close();
                    }
                    let _ = reply.send(Err(error.clone()));
                    return Err(error);
                }
                if let Some(queue) = self.queues.get(&channel).cloned() {
                    self.hub.add_channel(channel, queue);
                }
                let _ = reply.send(Ok(channel as u64));
            }
        }
        self.flush()
    }

    fn on_open_failed(
        &mut self,
        channel: u32,
        reason: u32,
        description: &str,
    ) -> Result<(), SshError> {
        self.late_close.retain(|id| *id != channel);
        let Some(pending) = self.pending_opens.remove(&channel) else {
            // A failure for an open nobody is waiting on: drop the queue and
            // let the channel table clean its own entry up.
            self.queues.remove(&channel);
            return Ok(());
        };
        let error = map_open_failure(&pending.kind, reason, description);
        self.queues.remove(&channel);
        let _ = pending.reply.send(Err(error));
        Ok(())
    }

    fn on_channel_request(
        &mut self,
        channel: u32,
        request: ChannelRequest,
        want_reply: bool,
    ) -> Result<(), SshError> {
        match request {
            ChannelRequest::ExitStatus { code } => {
                self.push(channel, ChannelEvent::ExitStatus { status: code })
            }
            _ => {
                if want_reply {
                    let payload = self
                        .channels
                        .send_request_failure(channel)
                        .map_err(map_error)?;
                    self.driver.enqueue_payload(&payload).map_err(map_error)?;
                }
            }
        }
        Ok(())
    }

    // -- writing -----------------------------------------------------------

    /// Whether a non-final part of a block may be framed right now.
    ///
    /// The budget charges one 8 KiB framing allowance per block, which is a real
    /// upper bound only if a block is not split into many frames smaller than
    /// [`MIN_WRITE_CHUNK`] payload bytes. A short window is therefore waited out
    /// (the next `WindowAdjust` wakes the actor) instead of being dribbled.
    ///
    /// Two cases are exempt, documented as a boundary: the tail of a block, and
    /// a peer whose advertised `maximum_packet_size` cannot carry a
    /// [`MIN_WRITE_CHUNK`] payload (`remote_max_packet - 9 < MIN_WRITE_CHUNK`).
    /// Such a peer forces the frame count; the reserved 8 KiB only bounds the
    /// common case.
    fn may_frame(remaining: usize, remote_max_packet: u32, remote_window: u32) -> bool {
        if remaining <= MIN_WRITE_CHUNK {
            return true;
        }
        if remote_max_packet < 9 {
            return true;
        }
        let packet_room = (remote_max_packet - 9) as usize;
        packet_room < MIN_WRITE_CHUNK || remote_window as usize >= MIN_WRITE_CHUNK
    }

    fn pump_write(&mut self, job: &mut PendingWrite) -> Result<bool, SshError> {
        while job.offset < job.data.len() {
            let remaining = job.data.len() - job.offset;
            if let Some(state) = self.channels.channel(job.channel) {
                if !Self::may_frame(remaining, state.remote_max_packet, state.remote_window) {
                    return Ok(false);
                }
            }
            let (payload, count) = self
                .channels
                .send_data(job.channel, &job.data[job.offset..])
                .map_err(map_error)?;
            if count == 0 {
                return Ok(false);
            }
            self.driver.enqueue_payload(&payload).map_err(map_error)?;
            job.offset += count;
        }
        Ok(true)
    }

    fn flush_writes(&mut self) -> Result<(), SshError> {
        while let Some(mut job) = self.pending_writes.pop_front() {
            match self.pump_write(&mut job) {
                Ok(true) => self.pending_marks.push(job.sink),
                Ok(false) => {
                    self.pending_writes.push_front(job);
                    break;
                }
                Err(error) => {
                    job.sink.settle_err(error.clone());
                    for queued in self.pending_writes.drain(..) {
                        queued.sink.settle_err(error.clone());
                    }
                    for sink in self.pending_marks.drain(..) {
                        sink.settle_err(error.clone());
                    }
                    return Err(error);
                }
            }
        }
        Ok(())
    }

    /// Merge the window credit returned by consumers into one command per
    /// channel per tick instead of one queued command per read.
    fn replenish_consumed(&mut self) -> Result<(), SshError> {
        let ids: Vec<u32> = self.queues.keys().copied().collect();
        for id in ids {
            let Some(queue) = self.queues.get(&id).cloned() else {
                continue;
            };
            let Some(bytes) = queue.take_consumed() else {
                continue;
            };
            if let Ok(Some(payload)) = self.channels.replenish_window(id, bytes) {
                self.driver.enqueue_payload(&payload).map_err(map_error)?;
            }
        }
        Ok(())
    }

    // -- deadlines ---------------------------------------------------------

    fn check_deadlines(&mut self, now: Instant) -> Result<(), SshError> {
        if let Some(deadline) = self.handshake_deadline {
            if now >= deadline {
                return Err(SshError::Timeout);
            }
        }
        if let Some(deadline) = self.auth_deadline {
            if now >= deadline {
                return Err(SshError::Timeout);
            }
        }
        let expired: Vec<u32> = self
            .pending_opens
            .iter()
            .filter(|(_, pending)| now >= pending.deadline)
            .map(|(id, _)| *id)
            .collect();
        for id in expired {
            if let Some(pending) = self.pending_opens.remove(&id) {
                let _ = pending.reply.send(Err(SshError::Timeout));
                self.late_close.push(id);
            }
        }
        let expired: Vec<u32> = self
            .pending_requests
            .iter()
            .filter(|(_, pending)| now >= pending.deadline)
            .map(|(id, _)| *id)
            .collect();
        for id in expired {
            if let Some(pending) = self.pending_requests.remove(&id) {
                let _ = pending.reply.send(Err(SshError::Timeout));
                // The channel opened but the request never answered: close it
                // now, and keep the queue so a late reader still sees `Close`.
                self.close_channel_id(id)?;
            }
        }
        let ping_expired = self
            .pending_ping
            .as_ref()
            .is_some_and(|pending| now >= pending.deadline);
        if ping_expired {
            // A keepalive has no request id: leaving the reply outstanding would
            // let the next ping consume this answer as its own.
            return Err(SshError::Timeout);
        }
        Ok(())
    }

    // -- command handling --------------------------------------------------

    fn handle(&mut self, command: Command, now: Instant) -> Result<(), SshError> {
        match command {
            Command::Decide { kex_id, allow, reply } => {
                if self.hub.kex_id() != kex_id {
                    let _ = reply.send(Err(SshError::Internal(
                        "host-key decision does not match connection attempt".to_string(),
                    )));
                    return Ok(());
                }
                if !matches!(self.hub.stage(), SshStage::HostKeyPending) {
                    let _ = reply.send(Err(SshError::HandshakeOrder(
                        "the attempt is no longer awaiting a host-key decision".to_string(),
                    )));
                    return Ok(());
                }
                if allow {
                    self.hub.set_stage(SshStage::Authenticating);
                    let _ = reply.send(Ok(()));
                    self.flush()
                } else {
                    let _ = reply.send(Err(SshError::HostKeyRejected));
                    return Err(SshError::HostKeyRejected);
                }
            }
            Command::AuthenticatePassword {
                username,
                password,
                timeout,
                reply,
            } => {
                if !matches!(self.hub.stage(), SshStage::Authenticating) {
                    let _ = reply.send(Err(auth_order_error()));
                    return Ok(());
                }
                let mut auth = ClientAuth::new(username, self.driver.session_id().to_vec());
                auth.set_hostbound(self.pin.lock().unwrap().pinned.clone());
                for credential in password_credentials(&password) {
                    auth.add_credential(credential);
                }
                self.pending_auth = Some(reply);
                self.start_auth(auth, timeout)
            }
            Command::AuthenticatePublicKey {
                username,
                key,
                timeout,
                reply,
            } => {
                if !matches!(self.hub.stage(), SshStage::Authenticating) {
                    let _ = reply.send(Err(auth_order_error()));
                    return Ok(());
                }
                let mut auth = ClientAuth::new(username, self.driver.session_id().to_vec());
                auth.set_hostbound(self.pin.lock().unwrap().pinned.clone());
                auth.add_credential(public_key_credential(key.into_key()));
                self.pending_auth = Some(reply);
                self.start_auth(auth, timeout)
            }
            Command::Open {
                kind,
                timeout,
                reply,
                cancel,
            } => {
                if !matches!(self.hub.stage(), SshStage::Ready) {
                    let _ = reply.send(Err(SshError::HandshakeOrder(
                        "channels require an authenticated session".to_string(),
                    )));
                    return Ok(());
                }
                let open = match &kind {
                    OpenKind::Exec { .. } => ChannelOpen::Session,
                    OpenKind::DirectTcpip {
                        target_host,
                        target_port,
                        origin_host,
                    } => ChannelOpen::DirectTcpip {
                        dest_host: target_host.clone(),
                        dest_port: *target_port as u32,
                        orig_host: origin_host.clone(),
                        orig_port: 0,
                    },
                };
                let (id, payload) = match self.channels.open(open) {
                    Ok(opened) => opened,
                    Err(error) => {
                        let error = map_error(error);
                        let _ = reply.send(Err(error.clone()));
                        return Err(error);
                    }
                };
                if let Err(error) = self.driver.enqueue_payload(&payload) {
                    let error = map_error(error);
                    let _ = reply.send(Err(error.clone()));
                    return Err(error);
                }
                self.queues.insert(
                    id,
                    Arc::new(ChannelQueue::connected(DEFAULT_QUEUE_BYTES, self.queue.wake())),
                );
                self.pending_opens.insert(
                    id,
                    PendingOpen {
                        kind,
                        reply,
                        deadline: now + timeout,
                        cancel,
                    },
                );
                self.flush()
            }
            Command::Write {
                channel,
                data,
                sink,
            } => {
                let id = channel as u32;
                if self.channels.channel(id).is_none() {
                    sink.settle_err(SshError::ChannelClosed);
                    return Ok(());
                }
                if data.is_empty() {
                    sink.settle_ok();
                    return Ok(());
                }
                let mut job = PendingWrite {
                    channel: id,
                    data,
                    offset: 0,
                    sink,
                };
                match self.pump_write(&mut job) {
                    Ok(true) => self.pending_marks.push(job.sink),
                    Ok(false) => self.pending_writes.push_back(job),
                    Err(error) => {
                        job.sink.settle_err(error.clone());
                        return Err(error);
                    }
                }
                self.flush()
            }
            Command::SendEof { channel, reply } => {
                let id = channel as u32;
                if self.channels.channel(id).is_none() {
                    let _ = reply.send(Err(SshError::ChannelClosed));
                    return Ok(());
                }
                // Half-close only: the read side keeps working.
                match self.channels.send_eof(id) {
                    Ok(payload) => {
                        let _ = self.driver.enqueue_payload(&payload);
                        let _ = reply.send(Ok(()));
                        self.flush()
                    }
                    Err(_) => {
                        // Already sent; treat the second call as a no-op.
                        let _ = reply.send(Ok(()));
                        Ok(())
                    }
                }
            }
            Command::CloseChannel { channel, reply } => {
                let id = channel as u32;
                self.pending_writes.retain_mut(|job| {
                    if job.channel == id {
                        job.sink.settle_err(SshError::ChannelClosed);
                        false
                    } else {
                        true
                    }
                });
                self.pending_opens.remove(&id);
                self.pending_requests.remove(&id);
                // Half-close the write direction and ask the peer to close,
                // but keep the queue: the exit status and the remaining output
                // stay readable until `release`.
                if self.channels.channel(id).is_some() {
                    let _ = self.channels.send_eof(id);
                    if let Ok(payload) = self.channels.send_close(id) {
                        let _ = self.driver.enqueue_payload(&payload);
                    }
                    self.settle(id);
                }
                let _ = reply.send(Ok(()));
                self.flush()
            }
            Command::ReleaseChannel { channel } => {
                let id = channel as u32;
                self.queues.remove(&id);
                self.hub.remove_channel(id as u64);
                Ok(())
            }
            Command::Ping { timeout, reply } => {
                if self.hub.stage() != SshStage::Ready {
                    let _ = reply.send(Err(SshError::HandshakeOrder(
                        "ping requires an authenticated session".to_string(),
                    )));
                    return Ok(());
                }
                if self.pending_ping.is_some() {
                    let _ = reply.send(Err(SshError::Internal(
                        "a ping is already awaiting a reply".to_string(),
                    )));
                    return Ok(());
                }
                let payload = self
                    .channels
                    .send_global_request(GlobalRequest::Keepalive, true);
                if let Err(error) = self.driver.enqueue_payload(&payload) {
                    let error = map_error(error);
                    let _ = reply.send(Err(error.clone()));
                    return Err(error);
                }
                self.pending_ping = Some(PendingCall {
                    reply,
                    deadline: now + timeout,
                });
                self.flush()
            }
            Command::AbandonOpen { channel } => {
                let id = channel as u32;
                if self.pending_opens.remove(&id).is_some() {
                    // Confirmation may still arrive; close it then.
                    self.late_close.push(id);
                    Ok(())
                } else if self.queues.contains_key(&id) {
                    self.close_channel_id(id)
                } else {
                    Ok(())
                }
            }
            Command::Terminate { cause } => Err(cause),
        }
    }

    fn start_auth(&mut self, auth: ClientAuth, timeout: Duration) -> Result<(), SshError> {
        match self.begin_auth(auth, timeout) {
            Ok(()) => Ok(()),
            Err(error) => {
                // The caller must see the real reason, not `SessionClosed` from
                // a dropped reply slot, before the session fails.
                if let Some(reply) = self.pending_auth.take() {
                    let _ = reply.send(Err(error.clone()));
                }
                Err(error)
            }
        }
    }

    // -- teardown ----------------------------------------------------------

    fn settle(&mut self, channel: u32) {
        if let Some(queue) = self.queues.get(&channel) {
            queue.close();
        }
    }

    fn close_channel_id(&mut self, id: u32) -> Result<(), SshError> {
        if self.channels.channel(id).is_some() {
            let _ = self.channels.send_eof(id);
            if let Ok(payload) = self.channels.send_close(id) {
                let _ = self.driver.enqueue_payload(&payload);
            }
            self.settle(id);
        }
        self.flush()
    }

    fn fail(&mut self, error: SshError) {
        self.closed = true;
        self.hub.finish(error.clone());
        // Wake every blocked reader: queues registered with the hub and any
        // channel still waiting for its open to finish.
        for queue in self.queues.values() {
            queue.close();
        }
        self.hub.close_all();
        if let Some(reply) = self.pending_auth.take() {
            let _ = reply.send(Err(error.clone()));
        }
        for (_, pending) in self.pending_opens.drain() {
            let _ = pending.reply.send(Err(error.clone()));
        }
        for (_, pending) in self.pending_requests.drain() {
            let _ = pending.reply.send(Err(error.clone()));
        }
        if let Some(pending) = self.pending_ping.take() {
            let _ = pending.reply.send(Err(error.clone()));
        }
        for job in self.pending_writes.drain(..) {
            job.sink.settle_err(error.clone());
        }
        for sink in self.pending_marks.drain(..) {
            sink.settle_err(error.clone());
        }
        for mark in self.marks.drain(..) {
            if let Some(sink) = mark.sink {
                sink.settle_err(error.clone());
            }
        }
        self.queue.finish(&error);
    }
}

/// Feed buffered bytes into the driver and decode **at most one** complete
/// packet (or one version/banner line).
///
/// `true` means the call consumed something the caller must react to before
/// more bytes are decoded; with `false` the driver buffered the input without
/// forming a packet. The empty-slice follow-up calls in [`Conn::feed`] are what
/// let authentication and the post-`USERAUTH_SUCCESS` compression change take
/// effect between two packets of one read.
fn feed_one(driver: &mut ClientDriver, bytes: &[u8], now: Instant) -> Result<bool, SshError> {
    driver.handle_input_one(bytes, now).map_err(map_error)
}

fn auth_order_error() -> SshError {
    SshError::HandshakeOrder("authentication requires an allowed host key".to_string())
}

/// Hand the `Exec` request stage over to the connection loop.
///
/// The caller in `open_exec` is still waiting on `reply`. If building the
/// request fails, that error is the real reason the open did not happen:
/// deliver it on the reply before returning it, otherwise dropping the sender
/// turns the call into `SessionClosed` and the cause is lost.
fn hand_over_exec_request(
    reply: Reply<u64>,
    deadline: Instant,
    sent: Result<(), SshError>,
) -> Result<PendingRequest, SshError> {
    match sent {
        Ok(()) => Ok(PendingRequest { reply, deadline }),
        Err(error) => {
            let _ = reply.send(Err(error.clone()));
            Err(error)
        }
    }
}

/// Only `direct-tcpip` with `SSH_OPEN_CONNECT_FAILED` becomes `TunnelRefused`;
/// everything else keeps the server's own reason and description.
fn map_open_failure(kind: &OpenKind, reason: u32, description: &str) -> SshError {
    match kind {
        OpenKind::DirectTcpip { .. } if reason == 2 => SshError::TunnelRefused,
        _ => SshError::Internal(format!(
            "channel open failed (reason {reason}): {description}"
        )),
    }
}

/// Move queued bytes into the socket, reporting a broken socket instead of
/// swallowing it.
///
/// Returns the number of bytes the socket accepted. `WouldBlock` and a bounded
/// run of `Interrupted` stop the attempt so the actor thread can service other
/// work; a zero-byte write on a non-empty buffer is a hard error (the peer
/// stopped reading without closing), never silent progress.
pub(crate) fn drain_out<W: Write>(writer: &mut W, out: &mut VecDeque<u8>) -> Result<usize, SshError> {
    let mut drained = 0;
    let mut interrupted = 0;
    while !out.is_empty() {
        let (head, tail) = out.as_slices();
        let chunk = if head.is_empty() { tail } else { head };
        match writer.write(chunk) {
            Ok(0) => {
                return Err(SshError::Io(
                    "the socket accepted no bytes for a non-empty write".to_string(),
                ))
            }
            Ok(n) => {
                out.drain(..n);
                drained += n;
                interrupted = 0;
            }
            Err(error) if error.kind() == std::io::ErrorKind::Interrupted => {
                interrupted += 1;
                if interrupted >= MAX_INTERRUPTED_RETRIES {
                    break;
                }
            }
            Err(error) if error.kind() == std::io::ErrorKind::WouldBlock => break,
            Err(error) => return Err(map_io(error)),
        }
    }
    Ok(drained)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io;

    /// A host-key verifier the tests below never reach: they only exercise the
    /// version banner, which is decoded before any KEX reply exists.
    fn unused_verifier() -> puressh::driver::VerifierFactory {
        Box::new(
            |_reply: &[u8], _runner: &puressh::hazmat::transport::KexRunner| {
                Err(puressh::Error::Protocol("verifier unused in this test"))
            },
        )
    }

    /// Accepts `limit` bytes per call, then reports `WouldBlock`.
    struct Parcel {
        limit: usize,
        writes: usize,
    }

    impl Write for Parcel {
        fn write(&mut self, buf: &[u8]) -> io::Result<usize> {
            self.writes += 1;
            if self.writes > 1 {
                return Err(io::Error::from(io::ErrorKind::WouldBlock));
            }
            Ok(buf.len().min(self.limit))
        }

        fn flush(&mut self) -> io::Result<()> {
            Ok(())
        }
    }

    /// Never accepts a byte although the buffer is non-empty.
    struct Stalled;

    impl Write for Stalled {
        fn write(&mut self, _buf: &[u8]) -> io::Result<usize> {
            Ok(0)
        }

        fn flush(&mut self) -> io::Result<()> {
            Ok(())
        }
    }

    /// Fails every attempt with one fixed kind.
    struct Broken {
        kind: io::ErrorKind,
        attempts: usize,
    }

    impl Write for Broken {
        fn write(&mut self, _buf: &[u8]) -> io::Result<usize> {
            self.attempts += 1;
            Err(io::Error::from(self.kind))
        }

        fn flush(&mut self) -> io::Result<()> {
            Ok(())
        }
    }

    fn buffered(bytes: &[u8]) -> VecDeque<u8> {
        bytes.iter().copied().collect()
    }

    #[test]
    fn a_zero_byte_write_on_a_non_empty_buffer_is_a_hard_error() {
        // The peer stopped reading without closing; reporting success would
        // silently drop every queued frame.
        let mut out = buffered(b"payload");
        let error = drain_out(&mut Stalled, &mut out).unwrap_err();
        assert!(matches!(error, SshError::Io(_)), "got {error:?}");
        assert_eq!(out.len(), 7, "nothing was consumed");
    }

    #[test]
    fn would_block_keeps_the_unsent_bytes_queued() {
        let mut out = buffered(b"0123456789");
        let mut socket = Parcel {
            limit: 4,
            writes: 0,
        };
        assert_eq!(drain_out(&mut socket, &mut out).unwrap(), 4);
        assert_eq!(out.iter().copied().collect::<Vec<u8>>(), b"456789");
    }

    #[test]
    fn a_hard_socket_error_is_reported_instead_of_swallowed() {
        let mut out = buffered(b"x");
        let mut socket = Broken {
            kind: io::ErrorKind::BrokenPipe,
            attempts: 0,
        };
        let error = drain_out(&mut socket, &mut out).unwrap_err();
        assert!(matches!(error, SshError::Io(_)), "got {error:?}");
        assert_eq!(socket.attempts, 1, "a broken socket is not retried");
        assert_eq!(out.len(), 1, "unsent bytes stay for the failure path");
    }

    #[test]
    fn interrupted_writes_yield_after_a_bounded_number_of_retries() {
        let mut out = buffered(b"x");
        let mut socket = Broken {
            kind: io::ErrorKind::Interrupted,
            attempts: 0,
        };
        // A signal storm must not spin the actor thread forever.
        assert_eq!(drain_out(&mut socket, &mut out).unwrap(), 0);
        assert_eq!(socket.attempts, MAX_INTERRUPTED_RETRIES);
        assert_eq!(out.len(), 1);
    }

    #[test]
    fn only_a_refused_direct_tcpip_becomes_tunnel_refused() {
        let direct = OpenKind::DirectTcpip {
            target_host: "example.test".to_string(),
            target_port: 22,
            origin_host: "local".to_string(),
        };
        assert_eq!(
            map_open_failure(&direct, 2, "connect failed"),
            SshError::TunnelRefused
        );
        let other_reason = map_open_failure(&direct, 1, "administratively prohibited");
        match other_reason {
            SshError::Internal(message) => {
                assert!(message.contains("reason 1"), "{message}");
                assert!(message.contains("administratively prohibited"), "{message}");
            }
            other => panic!("expected Internal, got {other:?}"),
        }
        let exec = OpenKind::Exec {
            command: "true".to_string(),
        };
        assert!(matches!(
            map_open_failure(&exec, 2, "connect failed"),
            SshError::Internal(_)
        ));
    }

    #[tokio::test]
    async fn a_failed_exec_hand_over_reaches_the_caller_unchanged() {
        let (reply, mut rx) = tokio::sync::oneshot::channel();
        let error = SshError::Io("socket closed".to_string());
        let result = hand_over_exec_request(reply, Instant::now(), Err(error.clone()));
        assert_eq!(result.unwrap_err(), error);
        // The sender was not dropped: the caller sees the real cause instead of
        // a synthesised `SessionClosed`.
        assert_eq!(rx.try_recv().unwrap().unwrap_err(), error);
    }

    #[tokio::test]
    async fn a_sent_exec_request_keeps_the_caller_waiting_for_the_server() {
        let (reply, mut rx) = tokio::sync::oneshot::channel();
        let pending = hand_over_exec_request(reply, Instant::now(), Ok(())).unwrap();
        assert!(rx.try_recv().is_err(), "no reply before the server answers");
        pending.reply.send(Ok(9)).unwrap();
        assert_eq!(rx.await.unwrap().unwrap(), 9);
    }

    #[test]
    fn a_partial_frame_is_not_reported_as_progress() {
        // `Conn::feed` stops calling `feed_one` as soon as it reports no
        // progress, so "progress" must mean a whole packet or version line —
        // never bytes that were merely buffered. A frontend that took a split
        // frame for progress would loop draining events forever.
        let now = Instant::now();
        let mut driver = ClientDriver::new(AlgoOverrides::default(), unused_verifier());
        assert!(!feed_one(&mut driver, b"SSH-2.0-OpenSSH_9.6", now).unwrap());
        assert!(
            feed_one(&mut driver, b"\r\n", now).unwrap(),
            "the line that completes the version banner is progress"
        );
        assert!(!feed_one(&mut driver, &[], now).unwrap());
    }

    #[test]
    fn a_short_window_waits_instead_of_dribbling_sub_chunk_frames() {
        // The 8 KiB framing charge is an upper bound only if every non-final
        // frame carries at least `MIN_WRITE_CHUNK` payload bytes.
        assert!(Conn::may_frame(MIN_WRITE_CHUNK, 32 * 1024, 4096));
        assert!(
            Conn::may_frame(MIN_WRITE_CHUNK + 1, 32 * 1024, 4096),
            "a window at least one chunk wide frames"
        );
        assert!(
            !Conn::may_frame(MIN_WRITE_CHUNK + 1, 32 * 1024, (MIN_WRITE_CHUNK - 1) as u32),
            "a sub-chunk window is waited out"
        );
        assert!(
            Conn::may_frame(MIN_WRITE_CHUNK + 1, 32 * 1024, MIN_WRITE_CHUNK as u32),
            "a window exactly one chunk wide frames"
        );
        assert!(
            Conn::may_frame(MIN_WRITE_CHUNK - 1, 32 * 1024, 1),
            "the tail may always be framed"
        );
        assert!(
            Conn::may_frame(4096, 8, 0),
            "a peer that cannot carry a frame forces the split"
        );
        assert!(
            Conn::may_frame(4096, 100, 0),
            "a peer whose packet size is below one chunk forces the split"
        );
    }

    #[test]
    fn a_flush_failure_does_not_hide_an_earlier_terminal_cause() {
        // `destroy` reports a failed close-flush through the same first-wins
        // `Hub::finish` path the real cause used, so teardown can never
        // overwrite what ended the session.
        let hub = Hub::new(1);
        let primary = SshError::Io("socket closed by peer".to_string());
        hub.finish(primary.clone());
        hub.finish(SshError::Io("flush failed".to_string()));
        assert_eq!(hub.terminal(), Some(primary));
    }

    #[tokio::test]
    async fn the_first_terminal_cause_settles_queued_commands_and_refuses_new_ones() {
        let queue = CommandQueue::new();
        let (first, first_rx) = tokio::sync::oneshot::channel();
        queue
            .push_data(Command::SendEof {
                channel: 1,
                reply: first,
            })
            .unwrap();
        queue.finish(&SshError::Timeout);
        assert_eq!(first_rx.await.unwrap().unwrap_err(), SshError::Timeout);

        // A later failure does not overwrite the published cause.
        queue.finish(&SshError::SessionClosed);
        let (second, _second_rx) = tokio::sync::oneshot::channel();
        assert_eq!(
            queue
                .push_data(Command::SendEof {
                    channel: 2,
                    reply: second,
                })
                .unwrap_err(),
            SshError::Timeout
        );
    }
}
