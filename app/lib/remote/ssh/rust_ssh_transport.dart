// [SshTransport] and [RemoteBootstrapShell] over the Rust SSH core.
//
// Selected by the connection-state SSH factory wherever the core runs
// (`RustCoreBootstrap.nativeAvailable`, Android today); `DartSshTransport`
// stays the fallback elsewhere. Tests inject a fake [RustSshApi], so nothing
// here touches FFI; the wiring layer passes [FrbRustSshApi] (the default).
//
// Cancellation: every wait of one logical operation shares a single [RustCancel]
// token. A connection has one for its session-level waits (kex, auth, ping, the
// terminal wait) and every channel gets its own, so destroying one channel
// cancels only its own read/write and never the connection. Cancelling is the
// only cancellation path here: no `Future.timeout` is used to fake one, and the
// native deadlines (connect/handshake/auth/open/ping) are the ones that bound
// those calls.
//
// The known gaps of the current native surface are marked with
// `TODO(rust-ssh-gap)` and each states what this side does instead. None of
// them is papered over.

import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import '../../l10n/l10n.dart';
import '../link_status.dart';
import 'remote_shell.dart';
import 'rust_ssh_adapter.dart';
import 'ssh_host_config.dart';
import 'ssh_transport.dart';

class RustSshTransport implements SshTransport, RemoteBootstrapShell {
  RustSshTransport._({
    required RustSshApi api,
    required SshConnectParams params,
    required HostKeyCheck verifyHostKey,
    required this.connectTimeout,
    required this.handshakeTimeout,
    required this.authTimeout,
  }) : _api = api,
       _params = params,
       _verifyHostKey = verifyHostKey;

  /// Opens the connection in the fixed order `preparePrivateKey -> beginHostKey
  /// -> verifyHostKey -> hostKeyDecision -> authenticate`. The returned
  /// transport is authenticated; any failure has already closed and released the
  /// native handle.
  ///
  /// A private key is parsed before the socket is opened: [RustSshApi.preparePrivateKey]
  /// runs on the FRB worker pool and produces the signer the authentication step
  /// consumes, so the PEM is never parsed behind the connection.
  ///
  /// [SshConnectParams.compression] is passed through as the native compression
  /// flag, so a host that turns it off is no longer compressed over Rust.
  ///
  /// Pass [api] in tests; production uses [FrbRustSshApi].
  static Future<RustSshTransport> connect({
    required SshConnectParams params,
    required HostKeyCheck verifyHostKey,
    RustSshApi? api,
    Duration? connectTimeout,
    Duration handshakeTimeout = const Duration(seconds: 20),
    Duration authTimeout = const Duration(seconds: 30),
  }) async {
    _checkCredentials(params);
    final transport = RustSshTransport._(
      api: api ?? FrbRustSshApi(),
      params: params,
      verifyHostKey: verifyHostKey,
      connectTimeout: connectTimeout ?? params.connectTimeout,
      handshakeTimeout: handshakeTimeout,
      authTimeout: authTimeout,
    );
    await transport._start();
    return transport;
  }

  final RustSshApi _api;
  final SshConnectParams _params;
  final HostKeyCheck _verifyHostKey;

  final Duration connectTimeout;
  final Duration handshakeTimeout;
  final Duration authTimeout;

  final _done = Completer<void>();
  final _tunnels = <_RustTunnelChannel>{};
  final _exec = <_ExecChannel>{};
  final _attempt = KexAttempt();

  /// The session-level cancellation token, shared by the kex, auth, ping and the
  /// terminal wait. Cancelled once on [close].
  late RustCancel _cancel;

  /// The signer [RustSshApi.preparePrivateKey] produced, when the auth method is
  /// a private key. Consumed exactly once by authentication.
  Object? _preparedKey;

  int? _requestId;

  bool _closed = false;

  Future<void> _start() async {
    _cancel = await _api.newCancel();

    if (_params.auth == SshAuthMethod.privateKey) {
      final passphrase = _params.secrets.passphrase;
      try {
        _preparedKey = await _api.preparePrivateKey(
          privateKeyPem: _params.secrets.privateKey ?? '',
          passphrase: passphrase == null || passphrase.isEmpty ? null : passphrase,
        );
      } catch (error) {
        throw mapRustSshError(error, params: _params);
      }
    }

    final HostKeyRequest request;
    try {
      request = await _api.beginHostKey(
        host: _params.host,
        port: _params.port,
        connectTimeout: connectTimeout,
        handshakeTimeout: handshakeTimeout,
        compress: _params.compression,
        cancel: _cancel,
      );
    } catch (error) {
      throw mapRustSshError(error, params: _params);
    }

    _requestId = request.requestId;
    _attempt.begin(request.kexId);

    if (_closed) {
      // The token was cancelled by close() while the kex was in flight; the
      // handle must not be authorized, so discard it.
      await _discardSession(request.requestId);
      throw _interrupted();
    }

    final presented = PresentedHostKey(request.keyType, request.fingerprint);
    final bool allowed;
    try {
      allowed = await _verifyHostKey(presented);
    } catch (error, stack) {
      await _discardSession(request.requestId);
      Error.throwWithStackTrace(error, stack);
    }

    if (!allowed) {
      await _rejectRequest(request);
      throw HostLinkError(
        HostLinkErrorKind.hostKeyRejected,
        appL10n.remoteErrFingerprintUntrusted,
        detail: presented.fingerprint,
      );
    }

    // A prompt answered after this attempt ended (close, a newer attempt) must
    // not authorize anything.
    if (!_attempt.consume(request.kexId)) {
      await _discardSession(request.requestId);
      throw _interrupted();
    }

    try {
      await _api.hostKeyDecision(
        HostKeyDecision(requestId: request.requestId, kexId: request.kexId, allow: true),
        cancel: _cancel,
      );
    } catch (error) {
      await _discardSession(request.requestId);
      throw mapRustSshError(error, params: _params);
    }

    try {
      await _authenticate(request.requestId);
    } catch (error) {
      await _discardSession(request.requestId);
      throw mapRustSshError(error, params: _params);
    }

    _watchSession(request.requestId);
  }

  Future<void> _rejectRequest(HostKeyRequest request) async {
    _attempt.end();
    try {
      await _api.hostKeyDecision(
        HostKeyDecision(requestId: request.requestId, kexId: request.kexId, allow: false),
        cancel: _cancel,
      );
    } catch (_) {}
    await _discardSession(request.requestId);
  }

  Future<void> _authenticate(int sessionId) {
    if (_params.auth == SshAuthMethod.privateKey) {
      final key = _preparedKey;
      if (key == null) {
        // Unreachable: _start prepares the key before this session exists.
        throw HostLinkError(HostLinkErrorKind.badPrivateKey, appL10n.remoteErrKeyUnreadable);
      }
      return _api.authenticatePreparedPublicKey(
        sessionId: sessionId,
        username: _params.username,
        key: key,
        timeout: authTimeout,
        cancel: _cancel,
      );
    }
    return _api.authenticatePassword(
      sessionId: sessionId,
      username: _params.username,
      password: _params.secrets.password ?? '',
      timeout: authTimeout,
      cancel: _cancel,
    );
  }

  /// Waits for the session terminal cause and tears the transport down when it
  /// arrives. The wait shares the session token, so our own [close] also ends it.
  void _watchSession(int sessionId) {
    unawaited(
      _api
          .waitSessionClosed(sessionId: sessionId, cancel: _cancel)
          .then((_) => _shutdown(), onError: (Object _) => _shutdown()),
    );
  }

  @override
  Future<RemoteExecResult> run(String script, {Duration timeout = const Duration(seconds: 30)}) =>
      _runCommand(command: loginShell(script), timeout: timeout);

  @override
  Future<RemoteExecResult> runBootstrap(String script, {required Duration timeout}) {
    final marker = _bootstrapMarker();
    return _runCommand(command: _bootstrapCommand(script, marker), timeout: timeout, marker: marker);
  }

  /// One command deadline covers the channel open too. A timeout cancels the
  /// command's token and destroys only this channel; the session stays usable.
  Future<RemoteExecResult> _runCommand({
    required String command,
    required Duration timeout,
    String? marker,
  }) async {
    final sessionId = _requestId;
    if (sessionId == null || _closed) throw _interrupted();

    final cancel = await _api.newCancel();
    final out = _CommandOutput(marker: marker, stream: 'stdout');
    final err = _CommandOutput(marker: marker, stream: 'stderr');
    final result = Completer<RemoteExecResult>();
    var settled = false;
    var eof = false;
    var closed = false;
    int? exitStatus;
    _ExecChannel? channel;
    late final Timer timer;

    void stopChannel() {
      channel?.destroy();
      channel = null;
    }

    void finish(RemoteExecResult value) {
      if (settled) return;
      settled = true;
      timer.cancel();
      out.finish();
      err.finish();
      stopChannel();
      result.complete(value);
    }

    void fail(Object error, StackTrace stack) {
      if (settled) return;
      settled = true;
      timer.cancel();
      // Abort an open still in flight and any parked read, then close the channel.
      cancel.cancel();
      out.finish();
      err.finish();
      stopChannel();
      result.completeError(error, stack);
    }

    void finishIfReady() {
      if (settled) return;
      final framed = out.status != null && out.status == err.status;
      if (!framed && !(eof && closed)) return;
      finish(
        RemoteExecResult(framed ? out.status : exitStatus, out.text(beforeFrame: framed), err.text(beforeFrame: framed)),
      );
    }

    // The native channel read has no deadline of its own; the timer settles the
    // Dart future and cancels the token, which is what makes the parked read
    // return.
    timer = Timer(timeout, () {
      fail(
        HostLinkError(
          HostLinkErrorKind.unreachable,
          appL10n.remoteErrCommandTimeout,
          detail: 'after $timeout',
          retryable: true,
        ),
        StackTrace.current,
      );
    });

    unawaited(
      Future.sync(() => _api.openExec(sessionId: sessionId, command: command, timeout: timeout, cancel: cancel))
          .then((channelId) {
            if (settled || _closed) {
              _closeChannelQuietly(sessionId, channelId);
              if (!settled) fail(_interrupted(), StackTrace.current);
              return;
            }
            late final _ExecChannel opened;
            opened = _ExecChannel(
              api: _api,
              sessionId: sessionId,
              channelId: channelId,
              cancel: cancel,
              onData: (bool isStderr, Uint8List bytes) {
                if (settled) return;
                (isStderr ? err : out).addBytes(bytes);
                finishIfReady();
              },
              onExit: (int status) {
                if (settled) return;
                exitStatus = status;
              },
              onEof: () {
                if (settled) return;
                eof = true;
                out.finish();
                err.finish();
                finishIfReady();
              },
              onClose: () {
                if (settled) return;
                closed = true;
                eof = true;
                out.finish();
                err.finish();
                finishIfReady();
              },
              onError: (Object error, StackTrace stack) => fail(_commandError(error, _params), stack),
              onFinished: () => _exec.remove(opened),
            );
            channel = opened;
            _exec.add(opened);
            opened.start();
          })
          .catchError((Object error, StackTrace stack) => fail(_commandError(error, _params), stack)),
    );

    return result.future;
  }

  @override
  Future<TunnelChannel> openTunnel(String host, int port) async {
    final sessionId = _requestId;
    if (sessionId == null || _closed) throw _interrupted();
    final cancel = await _api.newCancel();
    final int channelId;
    try {
      channelId = await _api.openDirectTcpip(
        sessionId: sessionId,
        targetHost: host,
        targetPort: port,
        originHost: '127.0.0.1',
        timeout: connectTimeout,
        cancel: cancel,
      );
    } catch (error) {
      cancel.cancel();
      // Only the native TunnelRefused (a direct-tcpip CHANNEL_OPEN the server
      // answered with reason 2) is a refusal. Every other reason keeps its own
      // error and must not be reported as a refused tunnel.
      if (isRustTunnelRefusal(error)) throw TunnelRefused(error);
      rethrow;
    }
    if (_closed) {
      _closeChannelQuietly(sessionId, channelId);
      throw _interrupted();
    }
    final channel = _RustTunnelChannel(_api, sessionId, channelId, cancel);
    _tunnels.add(channel);
    unawaited(channel.done.whenComplete(() => _tunnels.remove(channel)));
    return channel;
  }

  @override
  Future<void> ping({Duration timeout = const Duration(seconds: 10)}) async {
    final sessionId = _requestId;
    if (sessionId == null || _closed) throw _interrupted();
    await _api.ping(sessionId: sessionId, timeout: timeout, cancel: _cancel);
  }

  @override
  Future<void> get done => _done.future;

  @override
  bool get isClosed => _closed;

  @override
  void close() => _shutdown();

  /// The single teardown path: our own [close] and the native terminal wait both
  /// land here. Idempotent.
  void _shutdown() {
    if (_closed) return;
    _closed = true;
    _attempt.end();
    for (final tunnel in _tunnels.toList()) {
      tunnel.destroy();
    }
    _tunnels.clear();
    for (final exec in _exec.toList()) {
      // Settle the in-flight command now: a pending run would otherwise wait
      // for its own timeout and report a command timeout instead of the link
      // being closed.
      exec.destroy(_interrupted());
    }
    _exec.clear();
    // Flip the shared token: every parked session read/wait returns at once.
    _cancel.cancel();
    final requestId = _requestId;
    if (requestId != null) unawaited(_releaseSession(requestId));
    if (!_done.isCompleted) _done.complete();
  }

  /// Closes the session and frees its id. [RustSshApi.close] only publishes the
  /// terminal cause; [RustSshApi.sessionRelease] is the sole path that drops the
  /// registry entry, so both run here.
  Future<void> _releaseSession(int requestId) async {
    try {
      // A fresh token: [_cancel] is already flipped on shutdown, and a
      // cancelled wait would return before the actor published its terminal
      // cause. The teardown still runs either way, but waiting here keeps the
      // release ordered after it.
      final closeCancel = await _api.newCancel();
      await _api.close(requestId: requestId, cancel: closeCancel);
    } catch (_) {
      // Already gone or the wait was withdrawn: the teardown still ran.
    }
    _api.sessionRelease(sessionId: requestId);
  }

  /// Closes a handshake-stage session (before authentication) and frees its id.
  Future<void> _discardSession(int requestId) => _releaseSession(requestId);

  void _closeChannelQuietly(int sessionId, int channelId) {
    unawaited(() async {
      // Fresh token: a token cancelled because the open was abandoned must not
      // withdraw the close before it reaches the actor.
      try {
        final closeCancel = await _api.newCancel();
        await _api.channelClose(sessionId: sessionId, channelId: channelId, cancel: closeCancel);
      } catch (_) {}
      _api.channelRelease(sessionId: sessionId, channelId: channelId);
    }());
  }
}

/// One read task for an exec channel; it never completes the session.
class _ExecChannel {
  _ExecChannel({
    required RustSshApi api,
    required int sessionId,
    required int channelId,
    required RustCancel cancel,
    required void Function(bool isStderr, Uint8List bytes) onData,
    required void Function(int status) onExit,
    required void Function() onEof,
    required void Function() onClose,
    required void Function(Object error, StackTrace stack) onError,
    required void Function() onFinished,
  }) : _api = api,
       _sessionId = sessionId,
       _channelId = channelId,
       _cancel = cancel,
       _onData = onData,
       _onExit = onExit,
       _onEof = onEof,
       _onClose = onClose,
       _onError = onError,
       _onFinished = onFinished;

  final RustSshApi _api;
  final int _sessionId;
  final int _channelId;
  final RustCancel _cancel;
  final void Function(bool isStderr, Uint8List bytes) _onData;
  final void Function(int status) _onExit;
  final void Function() _onEof;
  final void Function() _onClose;
  final void Function(Object error, StackTrace stack) _onError;
  final void Function() _onFinished;

  bool _destroyed = false;
  bool _closedNatively = false;
  bool _finished = false;

  void start() => unawaited(_pump());

  /// Ends the channel. With [cause] the command this channel belongs to is
  /// settled with that error instead of waiting for its own timeout; `fail`
  /// ignores a second settlement, so a later read error or close is harmless.
  void destroy([Object? cause]) {
    if (_destroyed) return;
    _destroyed = true;
    // Wake the parked read so the channel can be closed and released.
    _cancel.cancel();
    _closeNative();
    _finish();
    if (cause != null) _onError(cause, StackTrace.current);
  }

  Future<void> _pump() async {
    try {
      while (!_destroyed) {
        final event = await _api.channelRead(
          sessionId: _sessionId,
          channelId: _channelId,
          cancel: _cancel,
        );
        if (_destroyed) return;
        switch (event) {
          case RustChannelStdout(:final data):
            _onData(false, data);
          case RustChannelStderr(:final data):
            _onData(true, data);
          case RustChannelExitStatus(:final status):
            _onExit(status);
          case RustChannelEof():
            _onEof();
          case RustChannelClose():
            _closeNative();
            _onClose();
            return;
        }
      }
    } catch (error, stack) {
      if (!_destroyed) _onError(error, stack);
    } finally {
      _finish();
    }
  }

  void _closeNative() {
    if (_closedNatively) return;
    _closedNatively = true;
    unawaited(() async {
      // A fresh token: the channel's own token is already cancelled on teardown,
      // and a cancelled wait would let the release jump ahead of the queued
      // close, dropping the channel without telling the peer.
      try {
        final closeCancel = await _api.newCancel();
        await _api.channelClose(sessionId: _sessionId, channelId: _channelId, cancel: closeCancel);
      } catch (_) {}
      _api.channelRelease(sessionId: _sessionId, channelId: _channelId);
    }());
  }

  void _finish() {
    if (_finished) return;
    _finished = true;
    _onFinished();
  }
}

/// One direct-tcpip channel: one read task, one single-subscription byte
/// stream, ordered writes split into `maxWriteBytes` blocks, and half-close.
class _RustTunnelChannel implements TunnelChannel {
  _RustTunnelChannel(this._api, this._sessionId, this._channelId, this._cancel) {
    _maxWrite = _api.maxWriteBytes();
    _writeSub = _write.stream.listen(_enqueue, onError: _writeError, onDone: _enqueueEof, cancelOnError: false);
    unawaited(_pump());
  }

  final RustSshApi _api;
  final int _sessionId;
  final int _channelId;
  final RustCancel _cancel;

  late final int _maxWrite;

  final _out = StreamController<Uint8List>();
  final _write = StreamController<List<int>>();
  final _done = Completer<void>();

  late final StreamSubscription<List<int>> _writeSub;
  Future<void> _writeChain = Future<void>.value();

  bool _readDone = false;
  bool _destroyed = false;
  bool _closedNatively = false;
  bool _eofSent = false;

  Future<void> get done => _done.future;

  @override
  Stream<Uint8List> get stream => _out.stream;

  @override
  StreamSink<List<int>> get sink => _write.sink;

  Future<void> _pump() async {
    try {
      while (!_destroyed) {
        final event = await _api.channelRead(
          sessionId: _sessionId,
          channelId: _channelId,
          cancel: _cancel,
        );
        if (_destroyed) return;
        switch (event) {
          case RustChannelStdout(:final data):
            _deliver(data);
          case RustChannelStderr(:final data):
            _deliver(data);
          case RustChannelExitStatus():
            break;
          case RustChannelEof():
            _finishRead();
          case RustChannelClose():
            _closeNative();
            _finishRead();
            _stopWrites();
            _finish();
            return;
        }
      }
    } catch (error, stack) {
      if (_destroyed) return;
      _fail(error, stack);
    }
  }

  void _deliver(Uint8List bytes) {
    if (_readDone || _out.isClosed) return;
    _out.add(bytes);
  }

  void _enqueue(List<int> data) {
    final bytes = Uint8List.fromList(data);
    _writeChain = _writeChain
        .then((_) => _writeBlock(bytes))
        .catchError((Object error, StackTrace stack) => _fail(error, stack));
  }

  /// Reserve -> submit -> wait per block, split so no block exceeds the native
  /// maximum. A permit that is never submitted is dropped and the Rust side
  /// releases its budget.
  Future<void> _writeBlock(Uint8List bytes) async {
    if (_destroyed) return;
    var offset = 0;
    while (offset < bytes.length) {
      if (_destroyed) return;
      final end = min(offset + _maxWrite, bytes.length);
      final chunk = Uint8List.sublistView(bytes, offset, end);
      final permit = await _api.writeReserveWait(
        sessionId: _sessionId,
        channelId: _channelId,
        len: chunk.length,
        cancel: _cancel,
      );
      // Destroyed between reserve and submit: do not submit, just drop the
      // permit; the Rust side returns the reserved budget.
      if (_destroyed) return;
      _api.writeSubmit(permit: permit, data: chunk);
      await _api.writeWait(permit: permit, cancel: _cancel);
      offset = end;
    }
  }

  void _enqueueEof() {
    _writeChain = _writeChain
        .then((_) async {
          if (_destroyed || _eofSent) return;
          _eofSent = true;
          await _api.channelSendEof(sessionId: _sessionId, channelId: _channelId, cancel: _cancel);
        })
        .catchError((Object error, StackTrace stack) => _fail(error, stack));
  }

  void _writeError(Object error, StackTrace stack) => _fail(error, stack);

  void _finishRead() {
    if (_readDone) return;
    _readDone = true;
    if (!_out.isClosed) unawaited(_out.close());
  }

  void _stopWrites() {
    unawaited(_writeSub.cancel());
    if (!_write.isClosed) unawaited(_write.close());
  }

  void _fail(Object error, StackTrace stack) {
    if (_destroyed) return;
    if (!_out.isClosed) _out.addError(error, stack);
    _destroyed = true;
    _cancel.cancel();
    _finishRead();
    _stopWrites();
    _closeNative();
    _finish();
  }

  @override
  void destroy() {
    if (_destroyed) return;
    _destroyed = true;
    // Wake the parked read and any write wait, then close and release.
    _cancel.cancel();
    _finishRead();
    _stopWrites();
    _closeNative();
    _finish();
  }

  void _closeNative() {
    if (_closedNatively) return;
    _closedNatively = true;
    unawaited(() async {
      // Fresh token: the channel's own token is already cancelled on teardown,
      // and a cancelled wait would let the release jump ahead of the queued
      // close, dropping the channel without telling the peer.
      try {
        final closeCancel = await _api.newCancel();
        await _api.channelClose(sessionId: _sessionId, channelId: _channelId, cancel: closeCancel);
      } catch (_) {}
      _api.channelRelease(sessionId: _sessionId, channelId: _channelId);
    }());
  }

  void _finish() {
    if (_done.isCompleted) return;
    _done.complete();
  }
}

/// Accumulates one stream and, for bootstrap runs, spots the nonce frame that
/// says the command finished. The frame can be split across UTF-8 reads, so the
/// decode is chunked and the scan keeps a suffix window.
class _CommandOutput implements Sink<String> {
  _CommandOutput({String? marker, String? stream}) {
    if (marker != null) {
      _frame = RegExp('\n${RegExp.escape(marker)} $stream ([0-9]{1,3})\r?\n');
      _frames = RegExp('\n${RegExp.escape(marker)} (?:stdout|stderr) [0-9]{1,3}\r?\n');
      _suffixLength = marker.length + stream!.length + 8;
    }
  }

  RegExp? _frame;
  RegExp? _frames;
  int _suffixLength = 0;

  final _text = StringBuffer();
  late final _decoder = const Utf8Decoder(allowMalformed: true).startChunkedConversion(this);
  String _suffix = '';
  int _frameStart = 0;
  bool _finished = false;
  int? status;

  void addBytes(Uint8List bytes) {
    if (_finished) return;
    _decoder.add(bytes);
  }

  @override
  void add(String chunk) {
    final frame = _frame;
    final previousLength = _text.length;
    _text.write(chunk);
    // stderr may still follow the stdout frame; keep scanning until both
    // streams have reported the same status.
    if (frame == null || status != null) return;
    final scan = _suffix + chunk;
    final match = frame.firstMatch(scan);
    if (match != null && int.parse(match[1]!) <= 255) {
      status = int.parse(match[1]!);
      _frameStart = previousLength - _suffix.length + match.start;
      _suffix = '';
      return;
    }
    _suffix = scan.length <= _suffixLength ? scan : scan.substring(scan.length - _suffixLength);
  }

  void finish() {
    if (_finished) return;
    _finished = true;
    _decoder.close();
  }

  @override
  void close() {}

  String text({bool beforeFrame = false}) {
    final value = _text.toString();
    final frames = _frames;
    if (frames == null) return value;
    return (beforeFrame ? value.substring(0, _frameStart) : value).replaceAll(frames, '');
  }
}

String _bootstrapMarker() {
  final random = Random.secure();
  final hex = List.generate(16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  return 'DSHAPP_DONE_$hex';
}

String _bootstrapCommand(String script, String marker) {
  final trap =
      r'_dsh_status=$?; trap - 0; '
      'printf ${shQuote('\n$marker stdout %s\n')} "\$_dsh_status"; '
      'printf ${shQuote('\n$marker stderr %s\n')} "\$_dsh_status" >&2; '
      r'exit "$_dsh_status"';
  return loginShell('(\ntrap ${shQuote(trap)} 0\n$script\n)');
}

void _checkCredentials(SshConnectParams params) {
  if (params.auth == SshAuthMethod.privateKey) {
    if ((params.secrets.privateKey ?? '').trim().isEmpty) {
      throw HostLinkError(HostLinkErrorKind.badPrivateKey, appL10n.remoteErrPrivateKeyMissing);
    }
    return;
  }
  if ((params.secrets.password ?? '').isEmpty) {
    throw HostLinkError(HostLinkErrorKind.authFailed, appL10n.remoteErrPasswordMissing);
  }
}

HostLinkError _interrupted() =>
    HostLinkError(HostLinkErrorKind.unreachable, appL10n.remoteErrSshInterrupted, retryable: true);

HostLinkError _commandError(Object error, SshConnectParams params) =>
    mapRustSshError(error, params: params, timeoutMessage: appL10n.remoteErrCommandTimeout);
