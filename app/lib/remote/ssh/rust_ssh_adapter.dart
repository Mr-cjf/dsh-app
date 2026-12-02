// The narrow seam between the Rust SSH core and the Dart transport.
//
// Everything the transport needs from `app/lib/src/rust/api/ssh_api.dart` is
// declared here, so tests replace one small interface and never touch FFI.
// Generated ids are `BigInt` and generated timeouts are milliseconds; both are
// converted at this boundary so the transport keeps plain `int`/`Duration`.

import 'dart:async';
import 'dart:typed_data';

import '../../l10n/l10n.dart';
import '../../rust_core/rust_core_bootstrap.dart';
import '../../src/rust/api/ssh_api.dart' as native;
import '../../src/rust/ssh.dart' as native;
import '../../src/rust/ssh/channel.dart' as native;
import '../link_status.dart';
import 'ssh_host_config.dart';
import 'ssh_transport.dart';

/// A server key waiting for the user's decision.
class HostKeyRequest {
  const HostKeyRequest({
    required this.requestId,
    required this.kexId,
    required this.keyType,
    required this.fingerprint,
  });

  /// Identifies this prompt; also the session handle for the decision and close.
  final int requestId;

  /// Identifies the connection attempt the prompt belongs to.
  final int kexId;

  /// Algorithm name reported by the server, e.g. `ssh-ed25519`.
  final String keyType;

  /// SHA256 fingerprint in `SHA256:<base64>` form.
  final String fingerprint;
}

/// The host key a probe collected, without a live session behind it.
class HostKeyInfo {
  const HostKeyInfo({required this.keyType, required this.fingerprint});

  final String keyType;
  final String fingerprint;
}

/// The user's answer to [HostKeyRequest], bound to the attempt that asked it.
class HostKeyDecision {
  const HostKeyDecision({required this.requestId, required this.kexId, required this.allow});

  final int requestId;
  final int kexId;
  final bool allow;
}

/// Tracks the kex id of the connection attempt in flight.
///
/// The native side mints a fresh `kex_id` for every attempt, so a prompt
/// answered late must never authorize a newer attempt and a second answer must
/// never reuse the first. [begin] starts an attempt and forgets the previous
/// id; [consume] accepts exactly one answer for the current id.
class KexAttempt {
  int? _live;

  /// Starts a new attempt. Any answer still pending for an older id is refused.
  void begin(int kexId) => _live = kexId;

  /// Whether [kexId] is the attempt still waiting for an answer.
  bool isCurrent(int kexId) => _live == kexId;

  /// The live attempt, or null once it ended or was answered.
  int? get current => _live;

  /// Accepts one decision for the current attempt. Returns false and changes
  /// nothing when [kexId] is stale or the answer was already used.
  bool consume(int kexId) {
    if (_live != kexId) return false;
    _live = null;
    return true;
  }

  /// Ends the attempt without an answer (close, failure).
  void end() => _live = null;
}

/// One event from an exec channel read.
sealed class RustChannelEvent {
  const RustChannelEvent();
}

class RustChannelStdout extends RustChannelEvent {
  const RustChannelStdout(this.data);
  final Uint8List data;
}

class RustChannelStderr extends RustChannelEvent {
  const RustChannelStderr(this.data);
  final Uint8List data;
}

class RustChannelExitStatus extends RustChannelEvent {
  const RustChannelExitStatus(this.status);
  final int status;
}

class RustChannelEof extends RustChannelEvent {
  const RustChannelEof();
}

class RustChannelClose extends RustChannelEvent {
  const RustChannelClose();
}

const int _maxReadBytes = 64 * 1024;

/// Generated ids are `BigInt`; the transport keeps plain `int`.
int rustIdToInt(BigInt value) => value.toInt();

/// Generated ids are `BigInt`; the transport keeps plain `int`.
BigInt dartIdToBigInt(int value) => BigInt.from(value);

/// Generated timeouts are milliseconds.
BigInt rustTimeoutMs(Duration value) => BigInt.from(value.inMilliseconds);

/// Converts a generated channel event into the transport-facing one.
RustChannelEvent mapRustChannelEvent(native.ChannelEvent event) => switch (event) {
  native.ChannelEvent_Stdout(:final data) => RustChannelStdout(data),
  native.ChannelEvent_Stderr(:final data) => RustChannelStderr(data),
  native.ChannelEvent_ExitStatus(:final status) => RustChannelExitStatus(status),
  native.ChannelEvent_Eof() => const RustChannelEof(),
  native.ChannelEvent_Close() => const RustChannelClose(),
};

/// The slice of the generated SSH bindings the transport uses.
///
/// Tests implement this instead of starting the bridge; [FrbRustSshApi] is the
/// production implementation.
abstract interface class RustSshApi {
  /// Connects, runs the key exchange, and stops at the server's host key.
  Future<HostKeyRequest> beginHostKey({
    required String host,
    required int port,
    required Duration connectTimeout,
    required Duration handshakeTimeout,
  });

  /// Reads the server's host key and drops the connection without authenticating.
  Future<HostKeyInfo> probeHostKey({
    required String host,
    required int port,
    required Duration connectTimeout,
    required Duration handshakeTimeout,
  });

  /// Answers the host-key prompt; [HostKeyDecision.allow] false closes the attempt.
  Future<void> hostKeyDecision(HostKeyDecision decision);

  Future<void> authenticatePassword({
    required int sessionId,
    required String username,
    required String password,
    required Duration timeout,
  });

  Future<void> authenticatePublicKey({
    required int sessionId,
    required String username,
    required String privateKeyPem,
    String? passphrase,
    required Duration timeout,
  });

  Future<int> openExec({required int sessionId, required String command, required Duration timeout});

  Future<RustChannelEvent> channelRead({required int sessionId, required int channelId, int maxBytes = _maxReadBytes});

  Future<void> channelWrite({required int sessionId, required int channelId, required List<int> data});

  Future<void> channelSendEof({required int sessionId, required int channelId});

  Future<void> channelClose({required int sessionId, required int channelId});

  Future<int> openDirectTcpip({
    required int sessionId,
    required String targetHost,
    required int targetPort,
    required String originHost,
    required Duration timeout,
  });

  Future<void> ping({required int sessionId, required Duration timeout});

  /// Closes a session; idempotent.
  Future<void> close({required int requestId});
}

/// [RustSshApi] over the generated flutter_rust_bridge bindings.
class FrbRustSshApi implements RustSshApi {
  FrbRustSshApi({RustCoreBootstrap? bootstrap}) : _bootstrap = bootstrap ?? RustCoreBootstrap.instance;

  final RustCoreBootstrap _bootstrap;

  Future<void> _ready() async {
    if (!_bootstrap.nativeAvailable) {
      throw HostLinkError(HostLinkErrorKind.unavailable, appL10n.remoteErrSshConnection);
    }
    await _bootstrap.ensureInitialized();
  }

  @override
  Future<HostKeyRequest> beginHostKey({
    required String host,
    required int port,
    required Duration connectTimeout,
    required Duration handshakeTimeout,
  }) async {
    await _ready();
    final request = await native.sshBeginHostKey(
      host: host,
      port: port,
      connectTimeoutMs: rustTimeoutMs(connectTimeout),
      handshakeTimeoutMs: rustTimeoutMs(handshakeTimeout),
    );
    return HostKeyRequest(
      requestId: rustIdToInt(request.requestId),
      kexId: rustIdToInt(request.kexId),
      keyType: request.keyType,
      fingerprint: request.fingerprint,
    );
  }

  @override
  Future<HostKeyInfo> probeHostKey({
    required String host,
    required int port,
    required Duration connectTimeout,
    required Duration handshakeTimeout,
  }) async {
    await _ready();
    final info = await native.sshProbeHostKey(
      host: host,
      port: port,
      connectTimeoutMs: rustTimeoutMs(connectTimeout),
      handshakeTimeoutMs: rustTimeoutMs(handshakeTimeout),
    );
    return HostKeyInfo(keyType: info.keyType, fingerprint: info.fingerprint);
  }

  @override
  Future<void> hostKeyDecision(HostKeyDecision decision) async {
    await _ready();
    await native.sshHostKeyDecision(
      requestId: dartIdToBigInt(decision.requestId),
      kexId: dartIdToBigInt(decision.kexId),
      allow: decision.allow,
    );
  }

  @override
  Future<void> authenticatePassword({
    required int sessionId,
    required String username,
    required String password,
    required Duration timeout,
  }) async {
    await _ready();
    await native.sshAuthenticatePassword(
      sessionId: dartIdToBigInt(sessionId),
      username: username,
      password: password,
      timeoutMs: rustTimeoutMs(timeout),
    );
  }

  @override
  Future<void> authenticatePublicKey({
    required int sessionId,
    required String username,
    required String privateKeyPem,
    String? passphrase,
    required Duration timeout,
  }) async {
    await _ready();
    await native.sshAuthenticatePublicKey(
      sessionId: dartIdToBigInt(sessionId),
      username: username,
      privateKeyPem: privateKeyPem,
      passphrase: passphrase,
      timeoutMs: rustTimeoutMs(timeout),
    );
  }

  @override
  Future<int> openExec({required int sessionId, required String command, required Duration timeout}) async {
    await _ready();
    final channelId = await native.sshOpenExec(
      sessionId: dartIdToBigInt(sessionId),
      command: command,
      timeoutMs: rustTimeoutMs(timeout),
    );
    return rustIdToInt(channelId);
  }

  @override
  Future<RustChannelEvent> channelRead({
    required int sessionId,
    required int channelId,
    int maxBytes = _maxReadBytes,
  }) async {
    await _ready();
    final event = await native.sshChannelRead(
      sessionId: dartIdToBigInt(sessionId),
      channelId: dartIdToBigInt(channelId),
      maxBytes: maxBytes,
    );
    return mapRustChannelEvent(event);
  }

  @override
  Future<void> channelWrite({required int sessionId, required int channelId, required List<int> data}) async {
    await _ready();
    await native.sshChannelWrite(
      sessionId: dartIdToBigInt(sessionId),
      channelId: dartIdToBigInt(channelId),
      data: data,
    );
  }

  @override
  Future<void> channelSendEof({required int sessionId, required int channelId}) async {
    await _ready();
    await native.sshChannelSendEof(sessionId: dartIdToBigInt(sessionId), channelId: dartIdToBigInt(channelId));
  }

  @override
  Future<void> channelClose({required int sessionId, required int channelId}) async {
    await _ready();
    await native.sshChannelClose(sessionId: dartIdToBigInt(sessionId), channelId: dartIdToBigInt(channelId));
  }

  @override
  Future<int> openDirectTcpip({
    required int sessionId,
    required String targetHost,
    required int targetPort,
    required String originHost,
    required Duration timeout,
  }) async {
    await _ready();
    final channelId = await native.sshOpenDirectTcpip(
      sessionId: dartIdToBigInt(sessionId),
      targetHost: targetHost,
      targetPort: targetPort,
      originHost: originHost,
      timeoutMs: rustTimeoutMs(timeout),
    );
    return rustIdToInt(channelId);
  }

  @override
  Future<void> ping({required int sessionId, required Duration timeout}) async {
    await _ready();
    await native.sshPing(sessionId: dartIdToBigInt(sessionId), timeoutMs: rustTimeoutMs(timeout));
  }

  @override
  Future<void> close({required int requestId}) async {
    await _ready();
    await native.sshClose(requestId: dartIdToBigInt(requestId));
  }
}

/// Whether [error] is the native report for a refused direct-tcpip open.
///
/// `puressh` 0.2.9 discards the reason code of `SSH_MSG_CHANNEL_OPEN_FAILURE`,
/// so a server refusing the destination and a genuine internal fault both
/// arrive as `Internal`. Guessing a refusal from `Internal` would report a real
/// fault as a refused tunnel, so only a confirmed refusal maps here.
///
/// The native data path never produces `TunnelRefused` today, so this is
/// currently always false; it becomes reachable once the bindings expose the
/// reason code. `Internal` stays a plain internal error meanwhile.
bool isRustTunnelRefusal(Object error) => error is native.SshError_TunnelRefused;

/// Maps a native failure onto the link layer's vocabulary.
///
/// [timeoutMessage] names the stage that ran out (defaults to the handshake).
/// Only transport-level failures are retryable: timeouts, TCP/handshake
/// interruptions, and closed sessions or channels. A refused authentication,
/// an unreadable private key, and every host-key decision are not retryable.
HostLinkError mapRustSshError(Object error, {required SshConnectParams params, String? timeoutMessage}) {
  if (error is HostLinkError) return error;
  if (error is TimeoutException) return _rustTimeout(timeoutMessage);
  if (error is native.SshError) {
    final where = '${params.host}:${params.port}';
    return switch (error) {
      native.SshError_Tcp(:final field0) => HostLinkError(
        HostLinkErrorKind.unreachable,
        appL10n.remoteErrSshAddressUnresponsive(where),
        detail: field0,
        retryable: true,
      ),
      native.SshError_Handshake(:final field0) => HostLinkError(
        HostLinkErrorKind.unreachable,
        appL10n.remoteErrSshInterrupted,
        detail: field0,
        retryable: true,
      ),
      native.SshError_HandshakeOrder(:final field0) => HostLinkError(
        HostLinkErrorKind.other,
        appL10n.remoteErrSshConnection,
        detail: field0,
      ),
      native.SshError_Auth(:final field0) => HostLinkError(
        HostLinkErrorKind.authFailed,
        params.auth == SshAuthMethod.password ? appL10n.remoteErrUsernamePassword : appL10n.remoteErrPrivateKeyRejected,
        detail: field0,
      ),
      native.SshError_PrivateKey(:final field0) => HostLinkError(
        HostLinkErrorKind.badPrivateKey,
        appL10n.remoteErrKeyUnreadable,
        detail: field0,
      ),
      native.SshError_HostKeyMismatch(:final expected, :final actual) => HostLinkError(
        HostLinkErrorKind.hostKeyMismatch,
        appL10n.remoteErrFingerprintChanged,
        detail: 'expected $expected, got $actual',
      ),
      native.SshError_HostKeyRejected() => HostLinkError(
        HostLinkErrorKind.hostKeyRejected,
        appL10n.remoteErrFingerprintUntrusted,
      ),
      native.SshError_HostKeyUnverified() => HostLinkError(
        HostLinkErrorKind.hostKeyUnverified,
        appL10n.remoteErrFingerprintUnconfirmed,
      ),
      native.SshError_TunnelRefused() => HostLinkError(
        HostLinkErrorKind.tunnelFailed,
        appL10n.remoteErrDshPort,
        retryable: true,
      ),
      native.SshError_Timeout() => _rustTimeout(timeoutMessage),
      native.SshError_Cancelled() => HostLinkError(
        HostLinkErrorKind.unreachable,
        appL10n.remoteErrSshInterrupted,
        retryable: true,
      ),
      native.SshError_Io(:final field0) => HostLinkError(
        HostLinkErrorKind.unreachable,
        appL10n.remoteErrSshInterrupted,
        detail: field0,
        retryable: true,
      ),
      native.SshError_SessionClosed() || native.SshError_ChannelClosed() => HostLinkError(
        HostLinkErrorKind.unreachable,
        appL10n.remoteErrSshInterrupted,
        retryable: true,
      ),
      native.SshError_Internal(:final field0) => HostLinkError(
        HostLinkErrorKind.other,
        appL10n.remoteErrSshConnection,
        detail: field0,
      ),
    };
  }
  return HostLinkError(HostLinkErrorKind.other, appL10n.remoteErrSshConnection, detail: '$error');
}

HostLinkError _rustTimeout(String? message) => HostLinkError(
  HostLinkErrorKind.unreachable,
  message ?? appL10n.remoteErrSshHandshakeTimeout,
  retryable: true,
);
