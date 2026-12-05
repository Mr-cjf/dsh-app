//! Timeouts shared by the Dart adapter and the actor.
//!
//! The Dart side currently hard-codes these numbers in
//! `app/lib/state/connection_state.dart`; keeping them here gives the adapter a
//! single place to read them from once it is wired to this crate.

use std::time::Duration;

/// DNS resolution plus the TCP connect.
pub const TCP_CONNECT: Duration = Duration::from_secs(12);
/// Version exchange, KEX and the first host-key check.
pub const HANDSHAKE: Duration = Duration::from_secs(20);
/// One authentication attempt (password or public key).
pub const AUTH: Duration = Duration::from_secs(30);
/// Opening a channel and getting it confirmed (and `exec` accepted).
pub const CHANNEL_PROBE: Duration = Duration::from_secs(10);
/// Reconnecting after the transport dropped.
pub const RECONNECT: Duration = Duration::from_secs(20);
/// A `keepalive@openssh.com` round trip.
pub const PING: Duration = Duration::from_secs(10);
/// Opening and accepting an `exec` request.
pub const EXEC: Duration = Duration::from_secs(30);

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn timeouts_match_the_dart_contract() {
        assert_eq!(TCP_CONNECT, Duration::from_secs(12));
        assert_eq!(HANDSHAKE, Duration::from_secs(20));
        assert_eq!(AUTH, Duration::from_secs(30));
        assert_eq!(CHANNEL_PROBE, Duration::from_secs(10));
        assert_eq!(RECONNECT, Duration::from_secs(20));
        assert_eq!(PING, Duration::from_secs(10));
        assert_eq!(EXEC, Duration::from_secs(30));
    }
}
