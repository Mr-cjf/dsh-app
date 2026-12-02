// [SshTransport] and [RemoteBootstrapShell] over the Rust SSH core.
//
// Not selected by any provider yet: the default factory still builds
// `DartSshTransport`. Tests inject a fake [RustSshApi], so nothing here touches
// FFI; the wiring layer passes [FrbRustSshApi] (the default) once Rust is
// chosen for production.
//
// The known gaps of the current native surface are marked with
// `TODO(rust-ssh-gap)` and each states what this side does instead. None of
// them is papered over.

import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import '../../l10n/l10n.dart';
import '../../src/rust/ssh.dart' as native;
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

  /// Opens the connection in the fixed order `beginHostKey -> verifyHostKey ->
  /// hostKeyDecision -> authenticate`. The returned transport is authenticated;
  /// any failure has already closed the native handle.
  ///
  /// The native transport always requests delayed `zlib@openssh.com`
  /// compression: `AlgoOverrides.compression` is set to `Some(true)` in
  /// `app/rust/src/ssh/transport.rs`, which advertises it ahead of `none` (a
  /// server without zlib falls back) and activates it after authentication.
  ///
  /// [SshConnectParams.compression] still has no path into the native stack —
  /// `beginHostKey` takes no compression flag — so a host whose compression is
  /// turned off is still compressed over Rust.
  ///
  /// TODO(rust-ssh-gap): pass compression through once the native API (and its
  /// generated bindings) exposes it.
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

  int? _requestId;

  bool _closed = false;

  Future<void> _start() async {
    final begin = _api.beginHostKey(
      host: _params.host,
      port: _params.port,
      connectTimeout: connectTimeout,
      handshakeTimeout: handshakeTimeout,
    );
    final HostKeyRequest request;
    try {
      request = await begin.timeout(connectTimeout + handshakeTimeout);
    } on TimeoutException {
      // This attempt stops waiting, but a native handle that resolves later
      // still owns a session nobody will ever answer. Close it when it arrives
      // instead of letting it outlive the attempt that abandoned it.
      unawaited(begin.then((abandoned) => _closeRequest(abandoned.requestId), onError: (Object _) {}));
      throw HostLinkError(
        HostLinkErrorKind.unreachable,
        appL10n.remoteErrSshHandshakeTimeout,
        detail: 'after ${connectTimeout + handshakeTimeout}',
        retryable: true,
      );
    } catch (error) {
      throw mapRustSshError(error, params: _params);
    }

    _requestId = request.requestId;
    _attempt.begin(request.kexId);

    if (_closed) {
      // The handle arrived after the transport was closed: nobody will answer
      // this prompt, so release it instead of leaving a native session behind.
      await _closeRequest(request.requestId);
      throw _interrupted();
    }

    final presented = PresentedHostKey(request.keyType, request.fingerprint);
    final bool allowed;
    try {
      allowed = await _verifyHostKey(presented);
    } catch (error, stack) {
      await _closeRequest(request.requestId);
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
      await _closeRequest(request.requestId);
      throw _interrupted();
    }

    try {
      await _api
          .hostKeyDecision(
            HostKeyDecision(requestId: request.requestId, kexId: request.kexId, allow: true),
          )
          .timeout(handshakeTimeout);
    } catch (error) {
      await _closeRequest(request.requestId);
      throw mapRustSshError(error, params: _params);
    }

    try {
      await _authenticate(request.requestId).timeout(authTimeout);
    } on TimeoutException {
      await _closeRequest(request.requestId);
      throw HostLinkError(
        HostLinkErrorKind.unreachable,
        appL10n.remoteErrSshHandshakeTimeout,
        detail: 'authentication after $authTimeout',
        retryable: true,
      );
    } catch (error) {
      await _closeRequest(request.requestId);
      throw mapRustSshError(error, params: _params);
    }
  }

  Future<void> _rejectRequest(HostKeyRequest request) async {
    _attempt.end();
    await Future.sync(
      () => _api.hostKeyDecision(HostKeyDecision(requestId: request.requestId, kexId: request.kexId, allow: false)),
    ).catchError((Object _) {});
    await _closeRequest(request.requestId);
  }

  Future<void> _closeRequest(int requestId) {
    _attempt.end();
    return Future.sync(() => _api.close(requestId: requestId)).catchError((Object _) {});
  }

  Future<void> _authenticate(int sessionId) {
    final secrets = _params.secrets;
    if (_params.auth == SshAuthMethod.privateKey) {
      final passphrase = secrets.passphrase;
      return _api.authenticatePublicKey(
        sessionId: sessionId,
        username: _params.username,
        privateKeyPem: secrets.privateKey ?? '',
        passphrase: passphrase == null || passphrase.isEmpty ? null : passphrase,
        timeout: authTimeout,
      );
    }
    return _api.authenticatePassword(
      sessionId: sessionId,
      username: _params.username,
      password: secrets.password ?? '',
      timeout: authTimeout,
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

  /// One command deadline covers the channel open too. A timeout destroys only
  /// this channel; the session stays usable (and a late open is closed).
  Future<RemoteExecResult> _runCommand({required String command, required Duration timeout, String? marker}) {
    final sessionId = _requestId;
    if (sessionId == null || _closed) return Future.error(_interrupted());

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

    // TODO(rust-ssh-gap): the native read has no deadline (puressh 0.2.9 has no
    // non-blocking channel read). This timer can only settle the Dart future
    // and close the channel; the parked native read returns once the channel
    // closes, so a silent channel holds one native call open until then.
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
      Future.sync(() => _api.openExec(sessionId: sessionId, command: command, timeout: timeout))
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
    final int channelId;
    try {
      channelId = await _api.openDirectTcpip(
        sessionId: sessionId,
        targetHost: host,
        targetPort: port,
        originHost: '127.0.0.1',
        timeout: connectTimeout,
      );
    } catch (error) {
      // puressh 0.2.9 drops the reason code of a refused CHANNEL_OPEN: a
      // refused direct-tcpip open arrives as `Internal` carrying the fixed
      // message `map_open_error` writes in app/rust/src/ssh/channel.rs. That
      // exact text is the only refusal signal available; re-check it when
      // puressh is upgraded, or this detection silently stops matching.
      if (error is native.SshError_Internal && error.field0.startsWith(_channelOpenFailure)) {
        throw TunnelRefused(error);
      }
      if (isRustTunnelRefusal(error)) throw TunnelRefused(error);
      rethrow;
    }
    if (_closed) {
      _closeChannelQuietly(sessionId, channelId);
      throw _interrupted();
    }
    final channel = _RustTunnelChannel(_api, sessionId, channelId);
    _tunnels.add(channel);
    unawaited(channel.done.whenComplete(() => _tunnels.remove(channel)));
    return channel;
  }

  @override
  Future<void> ping({Duration timeout = const Duration(seconds: 10)}) async {
    final sessionId = _requestId;
    if (sessionId == null || _closed) throw _interrupted();
    await _api.ping(sessionId: sessionId, timeout: timeout).timeout(timeout);
  }

  // TODO(rust-ssh-gap): the session reports a dropped link only through a
  // failing call; there is no passive termination notification. `done` thus
  // completes on close() only, and a dead link is noticed by the next ping or
  // channel call. Fix needs a native event stream.
  @override
  Future<void> get done => _done.future;

  @override
  bool get isClosed => _closed;

  @override
  void close() {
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
    final requestId = _requestId;
    if (requestId != null) {
      unawaited(Future.sync(() => _api.close(requestId: requestId)).catchError((Object _) {}));
    }
    if (!_done.isCompleted) _done.complete();
  }

  void _closeChannelQuietly(int sessionId, int channelId) {
    unawaited(
      Future.sync(
        () => _api.channelClose(sessionId: sessionId, channelId: channelId),
      ).catchError((Object _) {}),
    );
  }
}

/// One read task for an exec channel; it never completes the session.
class _ExecChannel {
  _ExecChannel({
    required RustSshApi api,
    required int sessionId,
    required int channelId,
    required void Function(bool isStderr, Uint8List bytes) onData,
    required void Function(int status) onExit,
    required void Function() onEof,
    required void Function() onClose,
    required void Function(Object error, StackTrace stack) onError,
    required void Function() onFinished,
  }) : _api = api,
       _sessionId = sessionId,
       _channelId = channelId,
       _onData = onData,
       _onExit = onExit,
       _onEof = onEof,
       _onClose = onClose,
       _onError = onError,
       _onFinished = onFinished;

  final RustSshApi _api;
  final int _sessionId;
  final int _channelId;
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
    _closeNative();
    _finish();
    if (cause != null) _onError(cause, StackTrace.current);
  }

  Future<void> _pump() async {
    try {
      while (!_destroyed) {
        // TODO(rust-ssh-gap): the native read returns stdout until stdout ends
        // and drains stderr only after that, so bytes of the two streams cannot
        // be interleaved in real time. Order within each stream is kept; a
        // program that blocks on stderr while stdout is full is not solvable
        // here. Fix needs a native select over both streams.
        final event = await _api.channelRead(sessionId: _sessionId, channelId: _channelId);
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
    unawaited(
      Future.sync(
        () => _api.channelClose(sessionId: _sessionId, channelId: _channelId),
      ).catchError((Object _) {}),
    );
  }

  void _finish() {
    if (_finished) return;
    _finished = true;
    _onFinished();
  }
}

/// One direct-tcpip channel: one read task, one single-subscription byte
/// stream, ordered writes, and half-close.
class _RustTunnelChannel implements TunnelChannel {
  _RustTunnelChannel(this._api, this._sessionId, this._channelId) {
    _writeSub = _write.stream.listen(_enqueue, onError: _writeError, onDone: _enqueueEof, cancelOnError: false);
    unawaited(_pump());
  }

  final RustSshApi _api;
  final int _sessionId;
  final int _channelId;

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
        // Same native read as an exec channel: see the TODO in _ExecChannel.
        final event = await _api.channelRead(sessionId: _sessionId, channelId: _channelId);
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
        .then((_) async {
          if (_destroyed) return;
          await _api.channelWrite(sessionId: _sessionId, channelId: _channelId, data: bytes);
        })
        .catchError((Object error, StackTrace stack) => _fail(error, stack));
  }

  void _enqueueEof() {
    _writeChain = _writeChain
        .then((_) async {
          if (_destroyed || _eofSent) return;
          _eofSent = true;
          await _api.channelSendEof(sessionId: _sessionId, channelId: _channelId);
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
    _finishRead();
    _stopWrites();
    _closeNative();
    _finish();
  }

  @override
  void destroy() {
    if (_destroyed) return;
    _destroyed = true;
    _finishRead();
    _stopWrites();
    _closeNative();
    _finish();
  }

  void _closeNative() {
    if (_closedNatively) return;
    _closedNatively = true;
    unawaited(
      Future.sync(
        () => _api.channelClose(sessionId: _sessionId, channelId: _channelId),
      ).catchError((Object _) {}),
    );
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

/// The fixed text `map_open_error` in `app/rust/src/ssh/channel.rs` attaches to
/// every failed CHANNEL_OPEN under puressh 0.2.9. It is a stable constant of
/// that file, not a guess; a puressh upgrade that exposes the reason code must
/// revisit the match in [RustSshTransport.openTunnel].
const String _channelOpenFailure =
    "channel open failed; puressh 0.2.9 does not expose the server's reason code";

HostLinkError _interrupted() =>
    HostLinkError(HostLinkErrorKind.unreachable, appL10n.remoteErrSshInterrupted, retryable: true);

HostLinkError _commandError(Object error, SshConnectParams params) =>
    mapRustSshError(error, params: params, timeoutMessage: appL10n.remoteErrCommandTimeout);
