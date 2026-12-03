// SPDX-FileCopyrightText: 2026 DSH Remote contributors
// SPDX-License-Identifier: MIT
// See THIRD_PARTY_NOTICES.md.
// Client-side Noise IK channel over a [SecureHandshakeTransport].
library;

import 'dart:async';
import 'dart:typed_data';

import '../crypto/noise_ik.dart';
import '../protocol/control.dart';
import '../protocol/messages.dart';
import '../transport/transport.dart';

/// Why a secure channel ended.
class SecureChannelClosed {
  const SecureChannelClosed(this.code, this.message, {this.retryable = true});

  /// `SECURE_CHANNEL_FAILED` (decrypt, replay, reorder, framing),
  /// `PEER_IDENTITY_MISMATCH`, or the transport's code
  /// ([RemoteTransportClosed.code]).
  final String code;
  final String message;
  final bool retryable;

  @override
  String toString() => 'SecureChannelClosed($code): $message';
}

class SecureChannelException implements Exception {
  const SecureChannelException(this.code, this.message, {this.retryable = true});
  final String code;
  final String message;
  final bool retryable;

  @override
  String toString() => 'SecureChannelException($code): $message';
}

/// Authenticated, ordered, replay-protected message pipe to one Host.
///
/// * Handshake: client = initiator, both payloads empty, 10 s deadline; the
///   Host's static key must equal the pinned [hostIdentityKey].
/// * Sending: Remote message bytes (≤ 4 MiB) → DSHF fragments (> 48 KiB)
///   → one Noise message each, sent strictly in nonce order.
/// * Receiving: the Relay `counter` must equal the next Noise receive nonce;
///   any duplicate, gap, reorder, forgery or framing error closes the
///   channel (fail closed). There is no rekey (upstream roadmap).
class SecureChannel {
  SecureChannel._(this._transport, this._noise);

  /// Creates and handshakes the channel, taking ownership of [transport].
  ///
  /// Any failure before the returned channel is handed out - a device-id or
  /// factory failure, a handshake timeout, a transport error, or an error
  /// outside the Noise vocabulary - closes the transport (the Noise session is
  /// closed too once it exists), and the caller never receives a channel it
  /// must clean up. A failure inside the vocabulary keeps its translation; any
  /// other error is rethrown with its own type and stack.
  static Future<SecureChannel> establish({
    required SecureHandshakeTransport transport,
    required String clientDeviceId,
    required String clientPrivateKey,
    required String clientPublicKey,
    required String hostDeviceId,
    required String hostIdentityKey,
    Duration timeout = const Duration(seconds: 10),
    NoiseSessionFactory? noiseFactory,
  }) async {
    final info = transport.info;
    if (info.localDeviceId != clientDeviceId || info.remoteDeviceId != hostDeviceId) {
      await _closeTransportQuietly(transport);
      throw const SecureChannelException(
        'SECURE_CHANNEL_FAILED',
        'The relay connection is bound to an unexpected device.',
        retryable: false,
      );
    }
    final NoiseSession noise;
    try {
      noise = (noiseFactory ?? const DartNoiseSessionFactory()).createInitiator(
        localPrivateKey: clientPrivateKey,
        localPublicKey: clientPublicKey,
        remotePublicKey: hostIdentityKey,
        prologue: createNoisePrologue(info.connectionId, hostDeviceId, clientDeviceId),
      );
    } on NoiseSessionError catch (error) {
      await _closeTransportQuietly(transport);
      throw SecureChannelException(error.code, error.message, retryable: false);
    } on Object {
      // The factory may fail outside the Noise vocabulary (for example an FRB
      // panic). This channel still owns the open transport, so close it and
      // rethrow the original error with its stack.
      await _closeTransportQuietly(transport);
      rethrow;
    }
    final channel = SecureChannel._(transport, noise);
    await channel._handshake(timeout);
    return channel;
  }

  /// Closes a transport whose channel was never handed out. The setup failure
  /// is the one the caller sees; a failing close cannot replace it.
  static Future<void> _closeTransportQuietly(SecureHandshakeTransport transport) async {
    try {
      await transport.close();
    } on Object {
      // Keep the failure that prevented the channel from being established.
    }
  }

  final SecureHandshakeTransport _transport;
  final NoiseSession _noise;
  final SecureMessageCodec _incoming = SecureMessageCodec();
  final SecureMessageCodec _outgoing = SecureMessageCodec();
  Completer<void>? _handshakeDone;
  void Function(Uint8List message)? _onMessage;
  void Function(SecureChannelClosed reason)? _onClosed;
  final List<Uint8List> _backlog = [];
  SecureChannelClosed? _closedReason;
  bool _closed = false;
  Future<void> _sendTail = Future.value();
  Future<void>? _transportClose;
  Object? _cleanupError;
  StackTrace? _cleanupStack;
  // Fixed by the first terminal transition. True only when a healthy channel
  // was closed by [close] without a [reason]; then every no-reason close waits
  // on the same transport close and rethrows the same first cleanup error. A
  // close that joins a channel already retired by a protocol/transport failure
  // (or that names its own [reason]) stays quiet, so cleanup never replaces the
  // failure that owns the report. A later primary failure cannot rewrite it.
  bool _reportCleanupOnClose = false;

  RemoteTransportMode get mode => _transport.mode;

  RemoteConnectionInfo get info => _transport.info;

  bool get isClosed => _closed;

  SecureChannelClosed? get closedReason => _closedReason;

  /// Checks Control liveness without replacing this channel or its RPCs.
  void checkControlHealth() {
    final transport = _transport;
    if (!_closed && transport is LeaseAwareTransport) transport.checkControlHealth();
  }

  Future<void> _handshake(Duration timeout) async {
    final done = _handshakeDone = Completer<void>();
    // listen may synchronously replay closure before the awaited send starts.
    done.future.ignore();
    try {
      _transport.listen(onData: _onData, onHandshake: _onHandshakeMessage, onClosed: _onTransportClosed);
      // listen may replay the terminal closure synchronously. Every path that
      // completes [done] fails the channel first, so awaiting the completed
      // future here only rethrows the same error through the branches below
      // without a second teardown.
      if (done.isCompleted) return await done.future;
      await _transport.sendHandshake(1, _noise.writeHandshake());
      await done.future.timeout(timeout);
    } on TimeoutException {
      _fail(const SecureChannelClosed('SECURE_CHANNEL_FAILED', 'Noise IK handshake timed out.'));
      throw const SecureChannelException('SECURE_CHANNEL_FAILED', 'Noise IK handshake timed out.');
    } on SecureChannelException catch (error) {
      // The completed-future path is normally already failed by its producer
      // (transport closure or a rejected handshake message). A transport that
      // throws this type directly still gets the same teardown first, and the
      // error is rethrown unchanged.
      _fail(_closedReason ?? SecureChannelClosed(error.code, error.message, retryable: error.retryable));
      rethrow;
    } on RemoteTransportException catch (error) {
      _fail(SecureChannelClosed(error.code, error.message, retryable: error.retryable));
      throw SecureChannelException(error.code, error.message, retryable: error.retryable);
    } on NoiseSessionError catch (error) {
      final reason = SecureChannelClosed(error.code, error.message, retryable: false);
      _fail(reason);
      throw SecureChannelException(error.code, error.message, retryable: false);
    } on Object catch (error, stack) {
      // Outside the Noise vocabulary (FRB panic behind a native session, a
      // transport that throws instead of returning a failed future). The
      // channel owns the session it just created and the transport, so tear
      // both down and rethrow the original error unchanged.
      _fail(SecureChannelClosed('SECURE_CHANNEL_FAILED', 'Noise IK handshake failed: $error'));
      Error.throwWithStackTrace(error, stack);
    }
  }

  void _onHandshakeMessage(int step, Uint8List data) {
    final done = _handshakeDone;
    if (done == null || done.isCompleted || _closed) return;
    try {
      if (step != 2) {
        throw const NoiseSessionError(
          'NOISE_HANDSHAKE_ORDER',
          'Noise IK responder sent an out-of-order handshake message.',
        );
      }
      _noise.readHandshake(data);
      if (!_noise.complete) {
        throw const NoiseSessionError('SECURE_CHANNEL_FAILED', 'Noise IK handshake did not complete.');
      }
      done.complete();
    } on NoiseSessionError catch (error) {
      final code = error.code == 'PEER_IDENTITY_MISMATCH' ? error.code : 'SECURE_CHANNEL_FAILED';
      final retryable = code != 'PEER_IDENTITY_MISMATCH';
      _fail(SecureChannelClosed(code, error.message, retryable: retryable));
      done.completeError(SecureChannelException(code, error.message, retryable: retryable));
    } on Object catch (error, stack) {
      // A native session can fail outside the Noise vocabulary (for example an
      // FRB panic). Fail the channel like any other handshake error, but hand
      // the awaiting establish the original error and stack unchanged.
      _fail(SecureChannelClosed('SECURE_CHANNEL_FAILED', 'Noise IK handshake failed: $error'));
      done.completeError(error, stack);
    }
  }

  void _onData(Uint8List ciphertext, int? counter) {
    if (_closed) return;
    try {
      if (!_noise.complete) {
        throw const ProtocolError('Ciphertext arrived before the Noise handshake completed.');
      }
      if (counter != null && counter != _noise.receivingCounter) {
        throw const ProtocolError('Relay counter is duplicated or out of order.');
      }
      final message = _incoming.decode(_noise.decrypt(ciphertext));
      if (message == null) return;
      final handler = _onMessage;
      if (handler == null) {
        _backlog.add(message);
      } else {
        handler(message);
      }
    } on Object catch (error) {
      _fail(SecureChannelClosed('SECURE_CHANNEL_FAILED', 'Secure channel input rejected: $error'));
    }
  }

  void _onTransportClosed(RemoteTransportClosed reason) {
    final done = _handshakeDone;
    if (done != null && !done.isCompleted) {
      done.completeError(SecureChannelException(reason.code, reason.message, retryable: reason.retryable));
    }
    _fail(SecureChannelClosed(reason.code, reason.message, retryable: reason.retryable));
  }

  /// Registers the receiver. Messages decrypted earlier are delivered now.
  /// [onClosed] fires once (also immediately if already closed).
  void listen({
    required void Function(Uint8List message) onMessage,
    required void Function(SecureChannelClosed reason) onClosed,
  }) {
    _onMessage = onMessage;
    _onClosed = onClosed;
    final backlog = [..._backlog];
    _backlog.clear();
    backlog.forEach(onMessage);
    final reason = _closedReason;
    if (reason != null) onClosed(reason);
  }

  /// Sends one Remote message. Calls are serialized; a failure closes the
  /// channel. [canSend] may retire a queued message before its first fragment
  /// is encoded/encrypted. It is not checked again once sending has started.
  Future<void> send(Uint8List message, {bool Function()? canSend}) {
    final run = _sendTail.then<void>((_) {
      if (canSend?.call() == false) return null;
      return _sendNow(message);
    });
    _sendTail = run.catchError((Object _) {});
    return run;
  }

  Future<void> _sendNow(Uint8List message) async {
    if (_closed) {
      throw SecureChannelException(_closedReason?.code ?? 'SECURE_CHANNEL_FAILED', 'The secure channel is closed.');
    }
    try {
      for (final fragment in _outgoing.encode(message)) {
        final counter = _noise.sendingCounter;
        await _transport.send(_noise.encrypt(fragment), counter: counter);
      }
    } on ProtocolError catch (error) {
      // Oversized message: the channel is still intact, refuse just this one.
      if (error.code == 'FRAME_TOO_LARGE') {
        throw SecureChannelException('FRAME_TOO_LARGE', error.message, retryable: false);
      }
      rethrow;
    } on Object catch (error) {
      _fail(SecureChannelClosed('SECURE_CHANNEL_FAILED', 'Secure send failed: $error'));
      rethrow;
    }
  }

  /// Fails the channel once. Every teardown step runs even if another throws;
  /// the first cleanup failure is kept for an explicit [close] to report, so a
  /// protocol failure is never replaced by a teardown error.
  void _fail(SecureChannelClosed reason) {
    if (_closed) return;
    _closed = true;
    _closedReason = reason;
    _destroyNoise();
    _resetOutgoing();
    _resetIncoming();
    // Close the transport once per channel. The failure is recorded rather
    // than thrown, so a receiver callback or a later close cannot turn it into
    // an unhandled asynchronous error; [close] awaits the same future when it
    // is the caller that retired the channel.
    unawaited(_beginTransportClose());
    _notifyClosed(reason);
  }

  /// Starts the one transport close, or returns the one already running.
  ///
  /// The shared future is stored before [SecureHandshakeTransport.close] runs:
  /// a transport whose close calls back into this channel leaves a joinable
  /// completion boundary rather than a null one. The close itself never fails
  /// this future; its error is recorded for an explicit [close] to report.
  Future<void> _beginTransportClose() {
    final existing = _transportClose;
    if (existing != null) return existing;
    final completer = Completer<void>();
    _transportClose = completer.future;
    unawaited(_closeTransport().whenComplete(completer.complete));
    return completer.future;
  }

  void _recordCleanupError(Object error, StackTrace stack) {
    if (_cleanupError != null) return;
    _cleanupError = error;
    _cleanupStack = stack;
  }

  void _destroyNoise() {
    try {
      _noise.destroy();
    } on Object catch (error, stack) {
      _recordCleanupError(error, stack);
    }
  }

  void _resetIncoming() {
    try {
      _incoming.reset();
    } on Object catch (error, stack) {
      _recordCleanupError(error, stack);
    }
  }

  void _resetOutgoing() {
    try {
      _outgoing.reset();
    } on Object catch (error, stack) {
      _recordCleanupError(error, stack);
    }
  }

  /// Closes the relay transport at most once per channel lifetime.
  Future<void> _closeTransport() async {
    try {
      await _transport.close();
    } on Object catch (error, stack) {
      _recordCleanupError(error, stack);
    }
  }

  void _notifyClosed(SecureChannelClosed reason) {
    final handler = _onClosed;
    if (handler == null) return;
    try {
      handler(reason);
    } on Object catch (error, stack) {
      // A receiver callback cannot interrupt the teardown of the others.
      _recordCleanupError(error, stack);
    }
  }

  /// Closes the channel, retaining an optional local protocol failure instead
  /// of reporting it as a client shutdown.
  ///
  /// A cleanup failure (such as a transport that refuses to close) is reported
  /// only to callers of a channel whose terminal transition was a healthy
  /// no-reason close. That policy is fixed by the first transition:
  ///
  /// * A healthy channel closed here without [reason] marks the channel as
  ///   cleanup-reporting, and every concurrent or repeated no-reason close
  ///   joins the one transport close and rethrows the same first cleanup error
  ///   (with its original stack). An explicit [reason] on one call stays quiet
  ///   and never changes the policy the other callers already see.
  /// * A channel already retired by a protocol/transport failure (via [_fail])
  ///   is cleanup-quiet: [close] still waits for the same transport close, but
  ///   does not throw the cleanup error, so `rpc.close()` and its `unawaited`
  ///   caller never surface a teardown error in place of the real failure. A
  ///   late primary failure after a healthy close is ignored by [_fail] and
  ///   cannot rewrite this policy.
  ///
  /// A repeated or concurrent close joins the one transport close started by
  /// the first one instead of returning before the transport is gone, so every
  /// external caller observes the same completion boundary. It never awaits a
  /// close it is itself running: the shared future is the transport close, not
  /// the whole teardown, so a caller inside the terminal callback cannot
  /// deadlock on its own notification.
  Future<void> close({SecureChannelClosed? reason}) async {
    if (!_closed) {
      // Fix the report policy before the transition so concurrent callers read
      // a settled value rather than guessing from [_closed].
      if (reason == null) _reportCleanupOnClose = true;
      _fail(
        reason ?? const SecureChannelClosed('CLIENT_CLOSED', 'The client closed the secure channel.', retryable: false),
      );
    }
    // [_fail] starts the transport close before it notifies, so this is the
    // single close every external caller waits on.
    await _beginTransportClose();
    if (reason != null) return;
    if (!_reportCleanupOnClose) return;
    final cleanupError = _cleanupError;
    if (cleanupError != null) {
      Error.throwWithStackTrace(cleanupError, _cleanupStack ?? StackTrace.current);
    }
  }
}
