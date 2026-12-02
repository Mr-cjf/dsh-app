//! TCP and key exchange, stopping before authentication.

use std::io;
use std::net::{TcpStream, ToSocketAddrs};
use std::time::{Duration, Instant};

use puressh::client::{Client, Config, HostKeyPolicy};

use super::hostkey;
use super::SshError;

/// Delayed SSH compression (`zlib@openssh.com`) preference for the native
/// transport.
///
/// Dart's `SshConnectParams.compression` (default `true`) has no path into this
/// crate yet: `ssh_begin_host_key` (`app/rust/src/api/ssh_api.rs`) takes only
/// host, port and timeouts. Until the FRB surface carries the flag, this
/// constant is the native default; passing the per-host preference through
/// requires extending the generated API.
const COMPRESSION: bool = true;

/// A keyed transport that has completed KEX and has sent no
/// `SSH_MSG_USERAUTH_REQUEST`.
pub(crate) struct Handshake {
    pub(crate) client: Client,
    pub(crate) key_type: String,
    pub(crate) fingerprint: String,
}

/// Connect and run version exchange + KEX. Returns as soon as NEWKEYS has
/// completed: the client is ready for userauth, but nothing is sent.
pub(crate) fn handshake(
    host: &str,
    port: u16,
    connect_timeout: Duration,
    handshake_timeout: Duration,
) -> Result<Handshake, SshError> {
    let stream = connect(host, port, connect_timeout, handshake_timeout)?;
    // The `compress` feature is compiled in (`app/rust/Cargo.toml`), but that
    // alone only ships the zlib codec: negotiation starts only once
    // `AlgoOverrides.compression` is `Some(true)`. That advertises
    // `["zlib@openssh.com", "none"]`, so a server without zlib falls back to
    // `none` instead of failing the handshake, and the codec switches on after
    // authentication (delayed zlib, matching OpenSSH).
    //
    // Regression point: if the `compress` feature is ever removed from
    // Cargo.toml, the `cfg!(feature = "compress")` short-circuit at
    // puressh-0.2.9/src/client.rs:3960 silently degrades this to `none` — no
    // error, compression just stops.
    let mut config = Config::new(HostKeyPolicy::AcceptAny).with_timeout(nonzero(handshake_timeout));
    config.algorithms.compression = Some(COMPRESSION);
    let client = Client::connect_via(Box::new(stream), host, port, config).map_err(map_error)?;
    let binding = client
        .session_binding()
        .ok_or_else(|| SshError::Handshake("key exchange produced no host key".to_owned()))?;
    let key_type = hostkey::algorithm_name(&binding.host_key)
        .ok_or_else(|| SshError::Handshake("host key is not a well-formed SSH key".to_owned()))?
        .to_owned();
    let fingerprint = hostkey::fingerprint(&binding.host_key);
    Ok(Handshake {
        client,
        key_type,
        fingerprint,
    })
}

/// Open the TCP socket, honouring one deadline across DNS and every address.
fn connect(
    host: &str,
    port: u16,
    connect_timeout: Duration,
    handshake_timeout: Duration,
) -> Result<TcpStream, SshError> {
    let deadline = Instant::now() + nonzero(connect_timeout);
    let addresses = (host, port)
        .to_socket_addrs()
        .map_err(|error| SshError::Tcp(error.to_string()))?;
    let mut last_error = None;
    for address in addresses {
        let remaining = deadline.saturating_duration_since(Instant::now());
        if remaining.is_zero() {
            break;
        }
        match TcpStream::connect_timeout(&address, remaining) {
            Ok(stream) => {
                stream
                    .set_nodelay(true)
                    .map_err(|error| SshError::Tcp(error.to_string()))?;
                stream
                    .set_read_timeout(Some(nonzero(handshake_timeout)))
                    .map_err(|error| SshError::Io(error.to_string()))?;
                stream
                    .set_write_timeout(Some(nonzero(handshake_timeout)))
                    .map_err(|error| SshError::Io(error.to_string()))?;
                return Ok(stream);
            }
            Err(error) => last_error = Some(error),
        }
    }
    Err(match last_error {
        Some(error) if is_timeout(error.kind()) => SshError::Timeout,
        Some(error) => SshError::Tcp(error.to_string()),
        None => SshError::Timeout,
    })
}

fn nonzero(duration: Duration) -> Duration {
    if duration.is_zero() {
        Duration::from_millis(1)
    } else {
        duration
    }
}

fn is_timeout(kind: io::ErrorKind) -> bool {
    matches!(kind, io::ErrorKind::TimedOut | io::ErrorKind::WouldBlock)
}

pub(crate) fn map_error(error: puressh::Error) -> SshError {
    match error {
        puressh::Error::HostKeyRejected => SshError::HostKeyRejected,
        puressh::Error::AuthFailed => SshError::Auth("authentication failed".to_owned()),
        puressh::Error::Io(error) if is_timeout(error.kind()) => SshError::Timeout,
        puressh::Error::Io(error) => SshError::Io(error.to_string()),
        puressh::Error::Config(reason) => SshError::Internal(format!("ssh client config: {reason}")),
        other => SshError::Handshake(other.to_string()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn timed_out_io_maps_to_timeout() {
        let error = map_error(puressh::Error::Io(io::Error::from(io::ErrorKind::TimedOut)));
        assert_eq!(error, SshError::Timeout);
    }

    #[test]
    fn other_io_stays_io() {
        let error = map_error(puressh::Error::Io(io::Error::from(
            io::ErrorKind::ConnectionReset,
        )));
        assert!(matches!(error, SshError::Io(_)));
    }
}
