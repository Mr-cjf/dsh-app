// The narrow seam between the Rust SSH core and the Dart transport.
//
// Everything the transport needs from `app/lib/src/rust/api/ssh_api.dart` is
// declared here, so tests replace one small interface and never touch FFI.
// Generated ids are `BigInt` and generated timeouts are milliseconds; both are
// converted at this boundary so the transport keeps plain `int`/`Duration`.
//
// Every wait takes the connection's [RustCancel]: one token flips every blocked
// read, write wait, ping and close at once. The generated opaque handles
// (`SshPreparedKey`, `SshWritePermit`) are passed back as opaque `Object`s; the
// transport never inspects them.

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

/// The cancellation token shared by every wait of one connection.
///
/// One handle is passed to each call; [cancel] flips them all, synchronously and
/// idempotently. It is a thin wrapper so the transport and its tests never need
/// the generated opaque type: the FRB implementation supplies [handle], a fake
/// supplies none and only tracks the flag.
class RustCancel {
  RustCancel({native.SshCancel? token}) : _token = token;

  final native.SshCancel? _token;
  bool _cancelled = false;

  /// The generated handle. Only [FrbRustSshApi] reaches this.
  native.SshCancel get handle => _token!;

  void cancel() {
    _cancelled = true;
    _token?.cancel();
  }

  bool get isCancelled => _cancelled || (_token?.isCancelled() ?? false);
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
/// production implementation. Prepared keys and write permits cross as opaque
/// `Object` handles: the transport only hands them back unchanged.
abstract interface class RustSshApi {
  /// A fresh cancellation token. Use one per connection for the session-level
  /// waits, and one per channel so that destroying a channel cancels only its
  /// own read/write and never the whole connection. Async because the native
  /// token is an opaque handle that needs the bridge initialized first.
  Future<RustCancel> newCancel();

  /// Connects, runs the key exchange, and stops at the server's host key.
  Future<HostKeyRequest> beginHostKey({
    required String host,
    required int port,
    required Duration connectTimeout,
    required Duration handshakeTimeout,
    required bool compress,
    required RustCancel cancel,
  });

  /// Reads the server's host key and drops the connection without authenticating.
  Future<HostKeyInfo> probeHostKey({
    required String host,
    required int port,
    required Duration connectTimeout,
    required Duration handshakeTimeout,
    required RustCancel cancel,
  });

  /// Answers the host-key prompt; [HostKeyDecision.allow] false closes the attempt.
  Future<void> hostKeyDecision(HostKeyDecision decision, {required RustCancel cancel});

  Future<void> authenticatePassword({
    required int sessionId,
    required String username,
    required String password,
    required Duration timeout,
    required RustCancel cancel,
  });

  /// Parses (and decrypts) a private key before any connection is opened.
  Future<Object> preparePrivateKey({required String privateKeyPem, String? passphrase});

  /// Authenticates with the signer [preparePrivateKey] produced. Single use.
  Future<void> authenticatePreparedPublicKey({
    required int sessionId,
    required String username,
    required Object key,
    required Duration timeout,
    required RustCancel cancel,
  });

  Future<int> openExec({
    required int sessionId,
    required String command,
    required Duration timeout,
    required RustCancel cancel,
  });

  Future<RustChannelEvent> channelRead({
    required int sessionId,
    required int channelId,
    int maxBytes = _maxReadBytes,
    required RustCancel cancel,
  });

  /// Bytes one [writeReserveWait] block may carry.
  int maxWriteBytes();

  /// Takes write budget for one block, waiting for room on [cancel].
  Future<Object> writeReserveWait({
    required int sessionId,
    required int channelId,
    required int len,
    required RustCancel cancel,
  });

  /// Hands the reserved block over exactly once. A permit never submitted is
  /// released by the Rust side when the caller drops it.
  void writeSubmit({required Object permit, required List<int> data});

  Future<void> writeWait({required Object permit, required RustCancel cancel});

  Future<void> channelSendEof({required int sessionId, required int channelId, required RustCancel cancel});

  /// Closes a channel. A [cancel] that is already flipped only withdraws the
  /// wait; the close command is still queued, so the channel closes anyway.
  Future<void> channelClose({required int sessionId, required int channelId, required RustCancel cancel});

  /// Drops the channel from the registry. Synchronous and final.
  void channelRelease({required int sessionId, required int channelId});

  Future<int> openDirectTcpip({
    required int sessionId,
    required String targetHost,
    required int targetPort,
    required String originHost,
    required Duration timeout,
    required RustCancel cancel,
  });

  Future<void> ping({required int sessionId, required Duration timeout, required RustCancel cancel});

  /// Waits until the session publishes its terminal cause (a dropped link, a
  /// cancelled token, or a close). Repeated waits report the same cause.
  Future<void> waitSessionClosed({required int sessionId, required RustCancel cancel});

  /// Closes a session; idempotent. Does not free the id: see [sessionRelease].
  Future<void> close({required int requestId, required RustCancel cancel});

  /// Removes a session from the registry. Synchronous and final.
  void sessionRelease({required int sessionId});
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
  Future<RustCancel> newCancel() async {
    await _ready();
    return RustCancel(token: native.SshCancel());
  }

  @override
  Future<HostKeyRequest> beginHostKey({
    required String host,
    required int port,
    required Duration connectTimeout,
    required Duration handshakeTimeout,
    required bool compress,
    required RustCancel cancel,
  }) async {
    await _ready();
    final request = await native.sshBeginHostKeyWith(
      host: host,
      port: port,
      connectTimeoutMs: rustTimeoutMs(connectTimeout),
      handshakeTimeoutMs: rustTimeoutMs(handshakeTimeout),
      compress: compress,
      cancel: cancel.handle,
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
    required RustCancel cancel,
  }) async {
    await _ready();
    final info = await native.sshProbeHostKey(
      host: host,
      port: port,
      connectTimeoutMs: rustTimeoutMs(connectTimeout),
      handshakeTimeoutMs: rustTimeoutMs(handshakeTimeout),
      cancel: cancel.handle,
    );
    return HostKeyInfo(keyType: info.keyType, fingerprint: info.fingerprint);
  }

  @override
  Future<void> hostKeyDecision(HostKeyDecision decision, {required RustCancel cancel}) async {
    await _ready();
    await native.sshHostKeyDecision(
      requestId: dartIdToBigInt(decision.requestId),
      kexId: dartIdToBigInt(decision.kexId),
      allow: decision.allow,
      cancel: cancel.handle,
    );
  }

  @override
  Future<void> authenticatePassword({
    required int sessionId,
    required String username,
    required String password,
    required Duration timeout,
    required RustCancel cancel,
  }) async {
    await _ready();
    await native.sshAuthenticatePassword(
      sessionId: dartIdToBigInt(sessionId),
      username: username,
      password: password,
      timeoutMs: rustTimeoutMs(timeout),
      cancel: cancel.handle,
    );
  }

  @override
  Future<Object> preparePrivateKey({required String privateKeyPem, String? passphrase}) async {
    await _ready();
    return native.sshPreparePrivateKey(privateKeyPem: privateKeyPem, passphrase: passphrase);
  }

  @override
  Future<void> authenticatePreparedPublicKey({
    required int sessionId,
    required String username,
    required Object key,
    required Duration timeout,
    required RustCancel cancel,
  }) async {
    await _ready();
    await native.sshAuthenticatePreparedPublicKey(
      sessionId: dartIdToBigInt(sessionId),
      username: username,
      key: key as native.SshPreparedKey,
      timeoutMs: rustTimeoutMs(timeout),
      cancel: cancel.handle,
    );
  }

  @override
  Future<int> openExec({
    required int sessionId,
    required String command,
    required Duration timeout,
    required RustCancel cancel,
  }) async {
    await _ready();
    final channelId = await native.sshOpenExec(
      sessionId: dartIdToBigInt(sessionId),
      command: command,
      timeoutMs: rustTimeoutMs(timeout),
      cancel: cancel.handle,
    );
    return rustIdToInt(channelId);
  }

  @override
  Future<RustChannelEvent> channelRead({
    required int sessionId,
    required int channelId,
    int maxBytes = _maxReadBytes,
    required RustCancel cancel,
  }) async {
    await _ready();
    final event = await native.sshChannelRead(
      sessionId: dartIdToBigInt(sessionId),
      channelId: dartIdToBigInt(channelId),
      maxBytes: maxBytes,
      cancel: cancel.handle,
    );
    return mapRustChannelEvent(event);
  }

  // The synchronous calls below run only after an awaited call has initialized
  // the bridge, so they cannot be the first native call of a connection.

  @override
  int maxWriteBytes() => rustIdToInt(native.sshMaxWriteBytes());

  @override
  Future<Object> writeReserveWait({
    required int sessionId,
    required int channelId,
    required int len,
    required RustCancel cancel,
  }) async {
    await _ready();
    return native.sshWriteReserveWait(
      sessionId: dartIdToBigInt(sessionId),
      channelId: dartIdToBigInt(channelId),
      len: BigInt.from(len),
      cancel: cancel.handle,
    );
  }

  @override
  void writeSubmit({required Object permit, required List<int> data}) {
    native.sshWriteSubmit(permit: permit as native.SshWritePermit, data: data);
  }

  @override
  Future<void> writeWait({required Object permit, required RustCancel cancel}) async {
    await _ready();
    await native.sshWriteWait(permit: permit as native.SshWritePermit, cancel: cancel.handle);
  }

  @override
  Future<void> channelSendEof({
    required int sessionId,
    required int channelId,
    required RustCancel cancel,
  }) async {
    await _ready();
    await native.sshChannelSendEof(
      sessionId: dartIdToBigInt(sessionId),
      channelId: dartIdToBigInt(channelId),
      cancel: cancel.handle,
    );
  }

  @override
  Future<void> channelClose({
    required int sessionId,
    required int channelId,
    required RustCancel cancel,
  }) async {
    await _ready();
    await native.sshChannelClose(
      sessionId: dartIdToBigInt(sessionId),
      channelId: dartIdToBigInt(channelId),
      cancel: cancel.handle,
    );
  }

  @override
  void channelRelease({required int sessionId, required int channelId}) {
    native.sshChannelRelease(sessionId: dartIdToBigInt(sessionId), channelId: dartIdToBigInt(channelId));
  }

  @override
  Future<int> openDirectTcpip({
    required int sessionId,
    required String targetHost,
    required int targetPort,
    required String originHost,
    required Duration timeout,
    required RustCancel cancel,
  }) async {
    await _ready();
    final channelId = await native.sshOpenDirectTcpip(
      sessionId: dartIdToBigInt(sessionId),
      targetHost: targetHost,
      targetPort: targetPort,
      originHost: originHost,
      timeoutMs: rustTimeoutMs(timeout),
      cancel: cancel.handle,
    );
    return rustIdToInt(channelId);
  }

  @override
  Future<void> ping({
    required int sessionId,
    required Duration timeout,
    required RustCancel cancel,
  }) async {
    await _ready();
    await native.sshPing(
      sessionId: dartIdToBigInt(sessionId),
      timeoutMs: rustTimeoutMs(timeout),
      cancel: cancel.handle,
    );
  }

  @override
  Future<void> waitSessionClosed({required int sessionId, required RustCancel cancel}) async {
    await _ready();
    await native.sshSessionWaitClosed(sessionId: dartIdToBigInt(sessionId), cancel: cancel.handle);
  }

  @override
  Future<void> close({required int requestId, required RustCancel cancel}) async {
    await _ready();
    await native.sshClose(requestId: dartIdToBigInt(requestId), cancel: cancel.handle);
  }

  @override
  void sessionRelease({required int sessionId}) {
    native.sshSessionRelease(sessionId: dartIdToBigInt(sessionId));
  }
}

/// Whether [error] is the native report for a refused direct-tcpip open.
///
/// The native side maps only `SSH_OPEN_CONNECT_FAILED` (reason 2) of a
/// `direct-tcpip` open to `TunnelRefused`; every other reason keeps its own
/// error and description (`app/rust/src/ssh/actor.rs`, `map_open_failure`).
/// So a confirmed refusal is exactly this variant, and no other failure — in
/// particular not `Internal` — may be reported as a refused tunnel.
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
      native.SshError_ChannelBusy() => HostLinkError(
        HostLinkErrorKind.other,
        appL10n.remoteErrSshConnection,
        detail: 'channel is already being read',
      ),
      native.SshError_WriteTooLarge(:final limit, :final requested) => HostLinkError(
        HostLinkErrorKind.other,
        appL10n.remoteErrSshConnection,
        detail: 'write of ${requested.toInt()} bytes exceeds ${limit.toInt()}',
      ),
      native.SshError_BudgetWouldBlock() => HostLinkError(
        HostLinkErrorKind.other,
        appL10n.remoteErrSshConnection,
        detail: 'write budget is exhausted',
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
