//! Channel data plane for exec and direct-tcpip.
//!
//! Events are delivered one call at a time. A channel reports stdout until
//! that stream ends, then stderr, then the exit status (waiting for the remote
//! close when the server sends none), then [`ChannelEvent::Eof`] and finally
//! [`ChannelEvent::Close`]. stderr is therefore drained after stdout: a
//! process that fills both pipes at once can block on stderr while this side
//! is still reading stdout, the same trade-off a single-threaded reader has.
//! Reads are bounded by `max_bytes`; the channel never buffers more than one
//! socket-sized chunk.
//!
//! `puressh` 0.2.9's [`OwnedChannelStream`] has no non-blocking read and its
//! socket timeout only makes the internal pump release its lock, so a read
//! that sees no data keeps waiting. Read timeouts are not implementable with
//! this API; channel *opens* do honour `timeout`.
//!
//! A server refusal of `direct-tcpip` carries a reason code on the wire, but
//! `puressh`'s high-level open discards it (`open_failed_msg` in
//! `shared.rs:1498` returns one fixed string), so a refusal is reported as
//! [`SshError::Internal`] rather than [`SshError::TunnelRefused`].
//! [`map_open_failure`] keeps the reason mapping ready for a lower-level open.

use std::collections::HashMap;
use std::io::{self, Read};
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::Duration;

use puressh::shared::{OwnedChannelStream, SharedClient};

use super::session;
use super::SshError;

/// One event read from a channel.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ChannelEvent {
    /// Bytes from the channel's stdout stream.
    Stdout {
        /// Payload of this read; at most the requested maximum size.
        data: Vec<u8>,
    },
    /// Bytes from the channel's stderr stream.
    Stderr {
        /// Payload of this read; at most the requested maximum size.
        data: Vec<u8>,
    },
    /// The remote process exited.
    ExitStatus {
        /// Exit status reported by the server.
        status: u32,
    },
    /// The server will send no more data on this channel.
    Eof,
    /// The channel is gone. The next read fails with
    /// [`SshError::ChannelClosed`].
    Close,
}

/// One opened channel. The stream is behind its own lock so a blocking stdout
/// read does not hold the session lock; writes go through the shared client
/// and do not contend with the reader.
pub(crate) struct ChannelHandle {
    stream: Arc<Mutex<OwnedChannelStream>>,
    shared: SharedClient,
    remote: u32,
    progress: Mutex<ChannelProgress>,
}

impl ChannelHandle {
    fn new(stream: OwnedChannelStream, shared: SharedClient) -> Self {
        let remote = stream.channel_id();
        Self {
            stream: Arc::new(Mutex::new(stream)),
            shared,
            remote,
            progress: Mutex::new(ChannelProgress::default()),
        }
    }

    fn lock_stream(&self) -> MutexGuard<'_, OwnedChannelStream> {
        self.stream
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    fn lock_progress(&self) -> MutexGuard<'_, ChannelProgress> {
        self.progress
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }
}

pub(crate) fn channel_from(
    channels: &HashMap<u64, Arc<ChannelHandle>>,
    channel_id: u64,
) -> Result<Arc<ChannelHandle>, SshError> {
    channels
        .get(&channel_id)
        .cloned()
        .ok_or(SshError::ChannelClosed)
}

#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
struct ChannelProgress {
    stdout_done: bool,
    stderr_done: bool,
    exit_reported: bool,
    eof_reported: bool,
    close_reported: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum ChannelStep {
    ReadStdout,
    ReadStderr,
    CheckExit,
    EmitEof,
    EmitClose,
    Closed,
}

/// The one legal order: stdout, stderr, exit status, EOF, close. Once close
/// has been reported every further read is an error.
fn next_step(progress: &ChannelProgress) -> ChannelStep {
    if progress.close_reported {
        return ChannelStep::Closed;
    }
    if !progress.stdout_done {
        return ChannelStep::ReadStdout;
    }
    if !progress.stderr_done {
        return ChannelStep::ReadStderr;
    }
    if !progress.exit_reported {
        return ChannelStep::CheckExit;
    }
    if !progress.eof_reported {
        return ChannelStep::EmitEof;
    }
    ChannelStep::EmitClose
}

fn bounded_len(max_bytes: u32) -> usize {
    const MAX_READ_BYTES: u32 = 64 * 1024;
    max_bytes.clamp(1, MAX_READ_BYTES) as usize
}

/// Map an SSH channel-open failure reason to the public error.
///
/// `SSH_OPEN_CONNECT_FAILED` (2) is the server reporting that its own TCP
/// connect failed; that is the only reason a `direct-tcpip` caller can act on.
/// `puressh` 0.2.9's high-level open drops the reason before this crate can see
/// it, so this mapping is not wired into the data plane yet.
#[allow(dead_code)]
pub(crate) fn map_open_failure(reason: u32) -> SshError {
    match reason {
        2 => SshError::TunnelRefused,
        other => SshError::Internal(format!("channel open failed with reason {other}")),
    }
}

/// Open an exec channel and send `command`. The open honours `timeout`; the
/// channel stays registered until [`channel_close`] or the session closes.
pub fn open_exec(session_id: u64, command: &str, timeout: Duration) -> Result<u64, SshError> {
    let session = session::session_handle(session_id)?;
    let (shared, handshake_timeout) = {
        let session = session::lock_session(&session);
        (session.shared()?, session.handshake_timeout())
    };
    shared
        .set_read_timeout(Some(nonzero(timeout)))
        .map_err(map_open_error)?;
    let opened = shared.exec_stream(command);
    let restored = shared.set_read_timeout(Some(handshake_timeout));
    let stream = opened.map_err(map_open_error)?;
    restored.map_err(map_open_error)?;
    register_channel(&session, stream, shared)
}

/// Open a direct-tcpip channel to `target_host:target_port`. The origin is
/// reported as `origin_host:0` because this client never listens for the
/// forwarded connection. A refusal has no recoverable reason code with
/// `puressh` 0.2.9; see the module note.
pub fn open_direct_tcpip(
    session_id: u64,
    target_host: &str,
    target_port: u16,
    origin_host: &str,
    timeout: Duration,
) -> Result<u64, SshError> {
    let session = session::session_handle(session_id)?;
    let (shared, handshake_timeout) = {
        let session = session::lock_session(&session);
        (session.shared()?, session.handshake_timeout())
    };
    shared
        .set_read_timeout(Some(nonzero(timeout)))
        .map_err(map_open_error)?;
    let opened = shared.open_direct_tcpip(target_host, target_port, origin_host, 0);
    let restored = shared.set_read_timeout(Some(handshake_timeout));
    let stream = opened.map_err(map_open_error)?;
    restored.map_err(map_open_error)?;
    register_channel(&session, stream, shared)
}

fn register_channel(
    session: &Arc<Mutex<session::SshSession>>,
    stream: OwnedChannelStream,
    shared: SharedClient,
) -> Result<u64, SshError> {
    let handle = Arc::new(ChannelHandle::new(stream, shared));
    let mut session = session::lock_session(session);
    session.insert_channel(handle)
}

/// Read one event. `max_bytes` is clamped to `1..=65536`, so every payload is
/// bounded; a closed channel fails with [`SshError::ChannelClosed`].
pub fn channel_read(
    session_id: u64,
    channel_id: u64,
    max_bytes: u32,
) -> Result<ChannelEvent, SshError> {
    let handle = lookup_channel(session_id, channel_id)?;
    let mut stream = handle.lock_stream();
    let mut progress = handle.lock_progress();
    let mut buffer = vec![0u8; bounded_len(max_bytes)];
    loop {
        match next_step(&progress) {
            ChannelStep::ReadStdout => {
                let read = stream.read(&mut buffer).map_err(map_io)?;
                if read == 0 {
                    progress.stdout_done = true;
                    continue;
                }
                return Ok(ChannelEvent::Stdout {
                    data: buffer[..read].to_vec(),
                });
            }
            ChannelStep::ReadStderr => {
                let read = stream.read_stderr(&mut buffer).map_err(map_io)?;
                if read == 0 {
                    progress.stderr_done = true;
                    continue;
                }
                return Ok(ChannelEvent::Stderr {
                    data: buffer[..read].to_vec(),
                });
            }
            ChannelStep::CheckExit => {
                let status = match stream.exit_status() {
                    Some(status) => Some(status),
                    None => stream.wait_exit_status(None),
                };
                progress.exit_reported = true;
                if let Some(status) = status {
                    return Ok(ChannelEvent::ExitStatus {
                        status: status as u32,
                    });
                }
            }
            ChannelStep::EmitEof => {
                progress.eof_reported = true;
                return Ok(ChannelEvent::Eof);
            }
            ChannelStep::EmitClose => {
                progress.close_reported = true;
                return Ok(ChannelEvent::Close);
            }
            ChannelStep::Closed => return Err(SshError::ChannelClosed),
        }
    }
}

/// Write bytes to the channel. Writes go through the shared client, which
/// applies SSH flow-control credit; a closed channel fails with
/// [`SshError::ChannelClosed`].
pub fn channel_write(
    session_id: u64,
    channel_id: u64,
    data: &[u8],
) -> Result<(), SshError> {
    let handle = lookup_channel(session_id, channel_id)?;
    let mut written = 0;
    while written < data.len() {
        let count = handle
            .shared
            .channel_send_data(handle.remote, &data[written..])
            .map_err(map_io)?;
        if count == 0 {
            return Err(SshError::Io(
                "channel write made no progress".to_owned(),
            ));
        }
        written += count;
    }
    Ok(())
}

/// Send EOF on the channel without closing it: the remote can still send its
/// remaining stdout/stderr, which [`channel_read`] keeps returning. Sending
/// EOF twice is harmless.
pub fn channel_send_eof(session_id: u64, channel_id: u64) -> Result<(), SshError> {
    let handle = lookup_channel(session_id, channel_id)?;
    handle
        .shared
        .channel_send_eof(handle.remote)
        .map_err(map_io)?;
    Ok(())
}

/// Close a channel and remove it from the session. The owned stream sends EOF
/// and CLOSE when it is dropped. Closing an already removed channel fails with
/// [`SshError::ChannelClosed`].
pub fn channel_close(session_id: u64, channel_id: u64) -> Result<(), SshError> {
    let session = session::session_handle(session_id)?;
    let handle = {
        let mut session = session::lock_session(&session);
        session.take_channel(channel_id)?
    };
    drop(handle);
    Ok(())
}

fn lookup_channel(session_id: u64, channel_id: u64) -> Result<Arc<ChannelHandle>, SshError> {
    let session = session::session_handle(session_id)?;
    let session = session::lock_session(&session);
    session.channel(channel_id)
}

fn nonzero(duration: Duration) -> Duration {
    duration.max(Duration::from_millis(1))
}

fn map_io(error: io::Error) -> SshError {
    match error.kind() {
        io::ErrorKind::TimedOut | io::ErrorKind::WouldBlock => SshError::Timeout,
        _ => SshError::Io(error.to_string()),
    }
}

fn map_open_error(error: puressh::Error) -> SshError {
    match error {
        puressh::Error::Io(error) => map_io(error),
        puressh::Error::Protocol(message)
            if message == "direct-tcpip: open failed" || message == "exec: channel open failed" =>
        {
            SshError::Internal(
                "channel open failed; puressh 0.2.9 does not expose the server's reason code"
                    .to_owned(),
            )
        }
        other => SshError::Internal(format!("channel open failed: {other}")),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn refused_direct_tcpip_maps_to_tunnel_refused() {
        assert_eq!(map_open_failure(2), SshError::TunnelRefused);
        assert!(matches!(
            map_open_failure(1),
            SshError::Internal(message) if message.contains("reason 1")
        ));
    }

    #[test]
    fn reads_are_bounded() {
        assert_eq!(bounded_len(0), 1);
        assert_eq!(bounded_len(1024), 1024);
        assert_eq!(bounded_len(64 * 1024), 64 * 1024);
        assert_eq!(bounded_len(u32::MAX), 64 * 1024);
    }

    #[test]
    fn events_follow_stdout_stderr_exit_eof_close() {
        let mut progress = ChannelProgress::default();
        assert_eq!(next_step(&progress), ChannelStep::ReadStdout);
        progress.stdout_done = true;
        assert_eq!(next_step(&progress), ChannelStep::ReadStderr);
        progress.stderr_done = true;
        assert_eq!(next_step(&progress), ChannelStep::CheckExit);
        progress.exit_reported = true;
        assert_eq!(next_step(&progress), ChannelStep::EmitEof);
        progress.eof_reported = true;
        assert_eq!(next_step(&progress), ChannelStep::EmitClose);
        progress.close_reported = true;
        assert_eq!(next_step(&progress), ChannelStep::Closed);
    }

    #[test]
    fn a_half_closed_channel_still_reads_stdout() {
        let mut progress = ChannelProgress::default();
        progress.eof_reported = true;
        progress.exit_reported = true;
        progress.stderr_done = true;
        assert_eq!(next_step(&progress), ChannelStep::ReadStdout);
    }

    #[test]
    fn a_missing_channel_is_closed() {
        let channels: HashMap<u64, Arc<ChannelHandle>> = HashMap::new();
        assert_eq!(
            channel_from(&channels, 7).err(),
            Some(SshError::ChannelClosed)
        );
    }
}
