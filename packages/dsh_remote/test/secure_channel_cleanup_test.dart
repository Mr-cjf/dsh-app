// Failures outside the NoiseSessionError vocabulary (an FRB panic behind a
// native session, a transport that throws instead of returning a failed
// future) must still release the session and the transport the channel owns,
// keep the original error and stack, and run every teardown step exactly once.
//
//   dart test test/secure_channel_cleanup_test.dart

import 'dart:async';
import 'dart:typed_data';

import 'package:dsh_remote/dsh_remote.dart';
import 'package:test/test.dart';

const _clientDeviceId = 'phone';
const _hostDeviceId = 'host';

Future<SecureChannel> _establish({
  required _FakeTransport transport,
  required _FakeSession session,
  _FakeNoiseFactory? factory,
  Duration timeout = const Duration(milliseconds: 200),
}) => SecureChannel.establish(
  transport: transport,
  clientDeviceId: _clientDeviceId,
  clientPrivateKey: 'client-private-key',
  clientPublicKey: 'client-public-key',
  hostDeviceId: _hostDeviceId,
  hostIdentityKey: 'host-identity-key',
  timeout: timeout,
  noiseFactory: factory ?? _FakeNoiseFactory(session),
);

Future<({Object error, StackTrace stack})> _capture(Future<void> Function() action) async {
  try {
    await action();
  } on Object catch (error, stack) {
    return (error: error, stack: stack);
  }
  throw StateError('expected the action to fail');
}

/// A transport that can answer the handshake synchronously and inject any
/// failure. It also implements [LeaseAwareTransport] so the control-health
/// path can be observed.
class _FakeTransport implements LeaseAwareTransport {
  @override
  final RemoteConnectionInfo info = const RemoteConnectionInfo(
    connectionId: 'connection-cleanup',
    localDeviceId: _clientDeviceId,
    remoteDeviceId: _hostDeviceId,
  );

  @override
  RemoteTransportMode get mode => RemoteTransportMode.relay;

  final sent = <Uint8List>[];
  final sentCounters = <int>[];
  int listenCalls = 0;
  int handshakeSends = 0;
  int closeCalls = 0;
  int checkControlHealthCalls = 0;
  Object? handshakeFailure;
  Object? sendFailure;
  Object? closeFailure;
  /// When set, [close] waits on this before returning, so a test can hold the
  /// one transport close open and observe concurrent callers joining it.
  Future<void>? closeGate;

  TransportDataHandler? _onData;
  TransportHandshakeHandler? _onHandshake;
  TransportClosedHandler? _onClosed;

  @override
  void listen({
    required TransportDataHandler onData,
    required TransportHandshakeHandler onHandshake,
    required TransportClosedHandler onClosed,
  }) {
    listenCalls++;
    _onData = onData;
    _onHandshake = onHandshake;
    _onClosed = onClosed;
  }

  @override
  Future<void> sendHandshake(int step, Uint8List data) async {
    handshakeSends++;
    final failure = handshakeFailure;
    if (failure != null) throw failure;
    _onHandshake?.call(2, Uint8List.fromList(const [7]));
  }

  @override
  Future<void> send(Uint8List ciphertext, {required int counter}) async {
    final failure = sendFailure;
    if (failure != null) throw failure;
    sent.add(ciphertext);
    sentCounters.add(counter);
  }

  @override
  Future<void> close() async {
    closeCalls++;
    final gate = closeGate;
    if (gate != null) await gate;
    final failure = closeFailure;
    if (failure != null) throw failure;
  }

  @override
  void markSecureReady() {}

  @override
  void checkControlHealth() => checkControlHealthCalls++;

  void emitData(Uint8List ciphertext, {int? counter}) => _onData?.call(ciphertext, counter);

  void emitClosed(RemoteTransportClosed reason) => _onClosed?.call(reason);
}

class _FakeNoiseFactory implements NoiseSessionFactory {
  _FakeNoiseFactory(this.session);

  final _FakeSession session;
  Object? failure;
  int calls = 0;

  @override
  NoiseSession createInitiator({
    required String localPrivateKey,
    required String localPublicKey,
    required String remotePublicKey,
    required Uint8List prologue,
  }) {
    calls++;
    final failure = this.failure;
    if (failure != null) throw failure;
    return session;
  }
}

/// A session that records the calls the channel makes and can throw any
/// failure, including ones outside the Noise vocabulary.
class _FakeSession implements NoiseSession {
  bool _complete = false;
  int _sendCounter = 0;
  int _receiveCounter = 0;
  int destroyCalls = 0;
  int writeCalls = 0;
  int encryptCalls = 0;
  Object? writeFailure;
  Object? readFailure;
  Object? encryptFailure;
  Object? decryptFailure;
  Object? destroyFailure;
  Object? sendingCounterFailure;
  Object? receivingCounterFailure;

  @override
  bool get complete => _complete;

  @override
  int get sendingCounter {
    final failure = sendingCounterFailure;
    if (failure != null) throw failure;
    return _sendCounter;
  }

  @override
  int get receivingCounter {
    final failure = receivingCounterFailure;
    if (failure != null) throw failure;
    return _receiveCounter;
  }

  @override
  Uint8List writeHandshake([List<int> payload = const []]) {
    writeCalls++;
    final failure = writeFailure;
    if (failure != null) throw failure;
    return Uint8List.fromList(const [1, 2, 3]);
  }

  @override
  Uint8List readHandshake(List<int> message) {
    final failure = readFailure;
    if (failure != null) throw failure;
    _complete = true;
    return Uint8List.fromList(const [8]);
  }

  @override
  Uint8List encrypt(List<int> plaintext) {
    encryptCalls++;
    final failure = encryptFailure;
    if (failure != null) throw failure;
    _sendCounter++;
    return Uint8List.fromList(plaintext);
  }

  @override
  Uint8List decrypt(List<int> ciphertext) {
    final failure = decryptFailure;
    if (failure != null) throw failure;
    _receiveCounter++;
    return Uint8List.fromList(ciphertext);
  }

  @override
  void destroy() {
    destroyCalls++;
    final failure = destroyFailure;
    if (failure != null) throw failure;
  }
}

void main() {
  test('a factory failure outside the Noise vocabulary closes the transport', () async {
    final transport = _FakeTransport()..closeFailure = StateError('close panic');
    final session = _FakeSession();
    final factory = _FakeNoiseFactory(session);
    final failure = StateError('FRB panic while creating the session');
    factory.failure = failure;

    final caught = await _capture(() => _establish(transport: transport, session: session, factory: factory));

    expect(identical(caught.error, failure), isTrue);
    expect(caught.stack.toString(), contains('createInitiator'));
    expect(factory.calls, 1);
    expect(transport.listenCalls, 0);
    expect(transport.closeCalls, 1);
    expect(session.destroyCalls, 0);
  });

  test('a handshake write failure outside the Noise vocabulary tears down session and transport', () async {
    final transport = _FakeTransport();
    final session = _FakeSession();
    final failure = StateError('FRB panic while writing the handshake');
    session.writeFailure = failure;

    final caught = await _capture(() => _establish(transport: transport, session: session));

    expect(identical(caught.error, failure), isTrue);
    expect(caught.stack.toString(), contains('writeHandshake'));
    expect(transport.listenCalls, 1);
    expect(transport.handshakeSends, 0);
    expect(transport.closeCalls, 1);
    expect(session.destroyCalls, 1);
  });

  test('a handshake send failure outside the Noise vocabulary cleans up before failing', () async {
    final transport = _FakeTransport();
    final session = _FakeSession();
    final failure = StateError('transport refused the handshake');
    transport.handshakeFailure = failure;

    final caught = await _capture(() => _establish(transport: transport, session: session));

    expect(identical(caught.error, failure), isTrue);
    expect(transport.handshakeSends, 1);
    expect(session.writeCalls, 1);
    expect(transport.closeCalls, 1);
    expect(session.destroyCalls, 1);
  });

  test('a handshake read failure outside the Noise vocabulary cleans up before failing', () async {
    final transport = _FakeTransport();
    final session = _FakeSession();
    final failure = StateError('FRB panic while reading the handshake');
    session.readFailure = failure;

    final caught = await _capture(() => _establish(transport: transport, session: session));

    expect(identical(caught.error, failure), isTrue);
    expect(caught.stack.toString(), contains('readHandshake'));
    expect(transport.closeCalls, 1);
    expect(session.destroyCalls, 1);
  });

  test('a counter failure during send fails the channel without writing', () async {
    final transport = _FakeTransport();
    final session = _FakeSession();
    final channel = await _establish(transport: transport, session: session);
    final failure = StateError('FRB panic while reading the send counter');
    session.sendingCounterFailure = failure;

    final caught = await _capture(() => channel.send(Uint8List.fromList(const [1, 2, 3])));

    expect(identical(caught.error, failure), isTrue);
    expect(channel.isClosed, isTrue);
    expect(channel.closedReason?.code, 'SECURE_CHANNEL_FAILED');
    expect(transport.sent, isEmpty);
    expect(transport.closeCalls, 1);
    expect(session.destroyCalls, 1);
  });

  test('an encrypt failure is rethrown unchanged and closes the channel once', () async {
    final transport = _FakeTransport();
    final session = _FakeSession();
    final channel = await _establish(transport: transport, session: session);
    final failure = StateError('FRB panic while encrypting');
    session.encryptFailure = failure;

    final caught = await _capture(() => channel.send(Uint8List.fromList(const [1, 2, 3])));

    expect(identical(caught.error, failure), isTrue);
    expect(caught.stack.toString(), contains('encrypt'));
    expect(channel.isClosed, isTrue);
    expect(channel.closedReason?.code, 'SECURE_CHANNEL_FAILED');
    expect(transport.sent, isEmpty);
    expect(transport.closeCalls, 1);
    expect(session.destroyCalls, 1);

    // No wire traffic after the failure, and no reuse of the retired session.
    await _capture(() => channel.send(Uint8List.fromList(const [4])));
    expect(transport.sent, isEmpty);
    expect(session.encryptCalls, 1);
  });

  test('a transport send failure fails the channel and keeps the error', () async {
    final transport = _FakeTransport();
    final session = _FakeSession();
    final channel = await _establish(transport: transport, session: session);
    final failure = StateError('transport refused the encrypted frame');
    transport.sendFailure = failure;

    final caught = await _capture(() => channel.send(Uint8List.fromList(const [1, 2, 3])));

    expect(identical(caught.error, failure), isTrue);
    expect(channel.isClosed, isTrue);
    expect(channel.closedReason?.code, 'SECURE_CHANNEL_FAILED');
    expect(transport.sent, isEmpty);
    expect(transport.closeCalls, 1);
    expect(session.destroyCalls, 1);
  });

  test('an input failure outside the Noise vocabulary closes quietly without sending', () async {
    final transport = _FakeTransport();
    final session = _FakeSession();
    final channel = await _establish(transport: transport, session: session);
    final closedReasons = <SecureChannelClosed>[];
    channel.listen(onMessage: (_) {}, onClosed: closedReasons.add);
    session.decryptFailure = StateError('FRB panic while decrypting');

    transport.emitData(Uint8List.fromList(const [9]));

    expect(channel.isClosed, isTrue);
    expect(closedReasons, hasLength(1));
    expect(closedReasons.single.code, 'SECURE_CHANNEL_FAILED');
    expect(transport.sent, isEmpty);
    expect(transport.closeCalls, 1);
    expect(session.destroyCalls, 1);
  });

  test('a receive counter failure during input closes the channel', () async {
    final transport = _FakeTransport();
    final session = _FakeSession();
    final channel = await _establish(transport: transport, session: session);
    final closedReasons = <SecureChannelClosed>[];
    channel.listen(onMessage: (_) {}, onClosed: closedReasons.add);
    session.receivingCounterFailure = StateError('FRB panic while reading the receive counter');

    transport.emitData(Uint8List.fromList(const [9]), counter: 0);

    expect(channel.isClosed, isTrue);
    expect(closedReasons, hasLength(1));
    expect(closedReasons.single.code, 'SECURE_CHANNEL_FAILED');
    expect(transport.sent, isEmpty);
    expect(transport.closeCalls, 1);
    expect(session.destroyCalls, 1);
  });

  test('a destroy failure does not skip the transport close or the terminal event', () async {
    final transport = _FakeTransport();
    final session = _FakeSession();
    final channel = await _establish(transport: transport, session: session);
    final closedReasons = <SecureChannelClosed>[];
    channel.listen(onMessage: (_) {}, onClosed: closedReasons.add);
    session.destroyFailure = StateError('FRB panic while closing the session');
    session.decryptFailure = StateError('FRB panic while decrypting');

    transport.emitData(Uint8List.fromList(const [9]));

    expect(closedReasons, hasLength(1));
    expect(channel.closedReason?.code, 'SECURE_CHANNEL_FAILED');
    expect(session.destroyCalls, 1);
    expect(transport.closeCalls, 1);
  });

  test('a failing transport close does not skip the terminal event or the session teardown', () async {
    final transport = _FakeTransport()..closeFailure = StateError('close panic');
    final session = _FakeSession();
    final channel = await _establish(transport: transport, session: session);
    final closedReasons = <SecureChannelClosed>[];
    channel.listen(onMessage: (_) {}, onClosed: closedReasons.add);
    session.decryptFailure = StateError('FRB panic while decrypting');

    transport.emitData(Uint8List.fromList(const [9]));

    expect(closedReasons, hasLength(1));
    expect(channel.isClosed, isTrue);
    expect(transport.closeCalls, 1);
    expect(session.destroyCalls, 1);
  });

  test('repeated close and repeated input failures settle once', () async {
    final transport = _FakeTransport();
    final session = _FakeSession();
    final channel = await _establish(transport: transport, session: session);
    var closedEvents = 0;
    channel.listen(onMessage: (_) {}, onClosed: (_) => closedEvents++);
    session.decryptFailure = StateError('first');
    transport.emitData(Uint8List.fromList(const [9]));
    session.decryptFailure = StateError('second');
    transport.emitData(Uint8List.fromList(const [9]));

    await channel.close();
    await channel.close();

    expect(closedEvents, 1);
    expect(session.destroyCalls, 1);
    expect(transport.closeCalls, 1);
  });

  test('an explicit close reports the first cleanup failure and keeps its reason', () async {
    final transport = _FakeTransport();
    final session = _FakeSession();
    final channel = await _establish(transport: transport, session: session);
    final failure = StateError('FRB panic while closing the session');
    session.destroyFailure = failure;

    final caught = await _capture(() => channel.close());

    expect(identical(caught.error, failure), isTrue);
    expect(caught.stack.toString(), contains('destroy'));
    expect(channel.isClosed, isTrue);
    expect(channel.closedReason?.code, 'CLIENT_CLOSED');
    expect(transport.closeCalls, 1);
  });

  test('a transport closure fails the channel once even if the receiver throws', () async {
    final transport = _FakeTransport();
    final session = _FakeSession();
    final channel = await _establish(transport: transport, session: session);
    var notifications = 0;
    channel.listen(
      onMessage: (_) {},
      onClosed: (_) {
        notifications++;
        throw StateError('receiver blew up');
      },
    );

    transport.emitClosed(const RemoteTransportClosed('CONNECTION_FAILED', 'relay went away'));
    transport.emitClosed(const RemoteTransportClosed('CONNECTION_FAILED', 'relay went away'));

    expect(notifications, 1);
    expect(channel.isClosed, isTrue);
    expect(channel.closedReason?.code, 'CONNECTION_FAILED');
    expect(session.destroyCalls, 1);
    expect(transport.closeCalls, 1);
  });

  test('a successful establishment keeps the session and the transport open', () async {
    final transport = _FakeTransport();
    final session = _FakeSession();
    final channel = await _establish(transport: transport, session: session);

    await channel.send(Uint8List.fromList(const [1, 2, 3]));

    expect(channel.isClosed, isFalse);
    expect(channel.closedReason, isNull);
    expect(session.destroyCalls, 0);
    expect(transport.closeCalls, 0);
    expect(transport.sent, hasLength(1));
    expect(transport.sentCounters, [0]);
    expect(session.encryptCalls, 1);
  });

  test('a control health check does not tear down an established channel', () async {
    final transport = _FakeTransport();
    final session = _FakeSession();
    final channel = await _establish(transport: transport, session: session);

    channel.checkControlHealth();

    expect(transport.checkControlHealthCalls, 1);
    expect(transport.closeCalls, 0);
    expect(session.destroyCalls, 0);
    expect(channel.closedReason, isNull);
  });

  test('close from inside the terminal callback does not self-wait', () async {
    final transport = _FakeTransport();
    final session = _FakeSession();
    final channel = await _establish(transport: transport, session: session);
    var closedEvents = 0;
    channel.listen(
      onMessage: (_) {},
      onClosed: (_) {
        closedEvents++;
        unawaited(channel.close());
      },
    );

    await channel.close();

    expect(closedEvents, 1);
    expect(transport.closeCalls, 1);
    expect(session.destroyCalls, 1);
  });

  test('a failed channel keeps its primary reason and a later close does not surface the cleanup error', () async {
    final transport = _FakeTransport()..closeFailure = StateError('close panic');
    final session = _FakeSession();
    final channel = await _establish(transport: transport, session: session);
    session.destroyFailure = StateError('destroy panic while tearing down after the failure');
    session.decryptFailure = StateError('input rejected');
    final closed = <SecureChannelClosed>[];
    channel.listen(onMessage: (_) {}, onClosed: closed.add);

    transport.emitData(Uint8List.fromList(const [9]));

    expect(closed.single.code, 'SECURE_CHANNEL_FAILED');
    // The protocol failure owns the report: close still waits for the same
    // teardown but does not replace the primary reason with a cleanup error.
    await channel.close();
    expect(channel.closedReason?.code, 'SECURE_CHANNEL_FAILED');
    expect(transport.closeCalls, 1);
    expect(session.destroyCalls, 1);

    // A Close that delegates straight to the channel (the RPC client path)
    // must not turn the preserved failure into a teardown error either.
    final rpc = RemoteRpcClient(channel);
    await rpc.close();
  });

  test('concurrent and repeated healthy closes rethrow the same first cleanup error', () async {
    final gate = Completer<void>();
    final transport = _FakeTransport()..closeGate = gate.future;
    final session = _FakeSession();
    final channel = await _establish(transport: transport, session: session);
    final firstCleanup = StateError('the first teardown failure');
    session.destroyFailure = firstCleanup;

    final calls = <Future<void>>[
      channel.close(),
      channel.close(),
      channel.close(),
    ];
    gate.complete();

    final results = await Future.wait(
      calls.map((call) async {
        try {
          await call;
        } on Object catch (error, stack) {
          return (error: error, stack: stack);
        }
        throw StateError('expected close to rethrow the cleanup error');
      }),
    );

    for (final result in results) {
      expect(identical(result.error, firstCleanup), isTrue);
      expect(result.stack.toString(), contains('destroy'));
    }
    expect(transport.closeCalls, 1);
    expect(session.destroyCalls, 1);
  });

  test('an explicit reason stays quiet and does not change the healthy close report', () async {
    final gate = Completer<void>();
    final transport = _FakeTransport()..closeGate = gate.future;
    final session = _FakeSession();
    final channel = await _establish(transport: transport, session: session);
    final firstCleanup = StateError('terminal cleanup failure');
    session.destroyFailure = firstCleanup;
    final quiet = <Future<void>>[];

    channel.listen(
      onMessage: (_) {},
      onClosed: (_) {
        // Re-entering from the terminal callback with an explicit reason must
        // stay quiet even while the first teardown is still running, and must
        // not change what the healthy no-reason caller sees.
        quiet.add(channel.close(reason: const SecureChannelClosed('CLIENT_CLOSED', 'local shutdown')));
      },
    );

    final reporting = _capture(() => channel.close());
    gate.complete();

    final caught = await reporting;
    await Future.wait(quiet);
    expect(identical(caught.error, firstCleanup), isTrue);
    expect(transport.closeCalls, 1);
    expect(session.destroyCalls, 1);
  });
}
