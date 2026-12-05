// Two background retirements own a session that no caller awaits: the account
// hands a pending Noise session to a carrier that closes it first, and the
// tunnel drops the session of a Host that disconnected its streams. A healthy
// close there rethrows the first cleanup failure, so the retirement must
// absorb it instead of leaking it as an unhandled async error - while a caller
// that explicitly awaits the same close still reports that exact error.
//
//   dart test test/rpc_disposal_cleanup_test.dart

import 'dart:async';
import 'dart:typed_data';

import 'package:dsh_remote/dsh_remote.dart';
import 'package:test/test.dart';

import 'support/fake_remote.dart';

const _fastMux = MuxOptions(readyTimeout: Duration(seconds: 3), retryCaps: [Duration(milliseconds: 30)]);

Future<void> _until(bool Function() condition, {Duration timeout = const Duration(seconds: 5)}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) fail('condition not met within $timeout');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

/// The default Noise session with one injected teardown failure: the native
/// destroy can panic after the protocol work is already done.
class _GuardedNoiseFactory implements NoiseSessionFactory {
  final NoiseSessionFactory _delegate = const DartNoiseSessionFactory();
  Object? destroyFailure;
  int destroyCalls = 0;

  @override
  NoiseSession createInitiator({
    required String localPrivateKey,
    required String localPublicKey,
    required String remotePublicKey,
    required Uint8List prologue,
  }) => _GuardedSession(
    _delegate.createInitiator(
      localPrivateKey: localPrivateKey,
      localPublicKey: localPublicKey,
      remotePublicKey: remotePublicKey,
      prologue: prologue,
    ),
    this,
  );
}

class _GuardedSession implements NoiseSession {
  _GuardedSession(this._inner, this._owner);

  final NoiseSession _inner;
  final _GuardedNoiseFactory _owner;

  @override
  bool get complete => _inner.complete;

  @override
  int get sendingCounter => _inner.sendingCounter;

  @override
  int get receivingCounter => _inner.receivingCounter;

  @override
  Uint8List writeHandshake([List<int> payload = const []]) => _inner.writeHandshake(payload);

  @override
  Uint8List readHandshake(List<int> message) => _inner.readHandshake(message);

  @override
  Uint8List encrypt(List<int> plaintext) => _inner.encrypt(plaintext);

  @override
  Uint8List decrypt(List<int> ciphertext) => _inner.decrypt(ciphertext);

  @override
  void destroy() {
    _owner.destroyCalls++;
    _inner.destroy();
    final failure = _owner.destroyFailure;
    if (failure != null) throw failure;
  }
}

/// A transport that completes the handshake synchronously and can inject a
/// ciphertext as if the peer had sent it.
class _PlainTransport implements SecureHandshakeTransport {
  @override
  final RemoteConnectionInfo info = const RemoteConnectionInfo(
    connectionId: 'connection-disposal',
    localDeviceId: 'phone',
    remoteDeviceId: 'host',
  );

  @override
  RemoteTransportMode get mode => RemoteTransportMode.relay;

  int closeCalls = 0;

  TransportDataHandler? _onData;
  TransportHandshakeHandler? _onHandshake;

  @override
  void listen({
    required TransportDataHandler onData,
    required TransportHandshakeHandler onHandshake,
    required TransportClosedHandler onClosed,
  }) {
    _onData = onData;
    _onHandshake = onHandshake;
  }

  @override
  Future<void> sendHandshake(int step, Uint8List data) async => _onHandshake?.call(2, Uint8List.fromList(const [7]));

  @override
  Future<void> send(Uint8List ciphertext, {required int counter}) async {}

  @override
  Future<void> close() async => closeCalls++;

  void emitData(Uint8List ciphertext) => _onData?.call(ciphertext, null);
}

class _PlainFactory implements NoiseSessionFactory {
  _PlainFactory(this.session);

  final _PlainSession session;

  @override
  NoiseSession createInitiator({
    required String localPrivateKey,
    required String localPublicKey,
    required String remotePublicKey,
    required Uint8List prologue,
  }) => session;
}

/// A passthrough session so the test can feed one already-framed event to the
/// real channel, and fail its own teardown.
class _PlainSession implements NoiseSession {
  bool _complete = false;
  int _sendCounter = 0;
  int _receiveCounter = 0;
  int destroyCalls = 0;
  Object? destroyFailure;

  @override
  bool get complete => _complete;

  @override
  int get sendingCounter => _sendCounter;

  @override
  int get receivingCounter => _receiveCounter;

  @override
  Uint8List writeHandshake([List<int> payload = const []]) => Uint8List.fromList(const [1, 2, 3]);

  @override
  Uint8List readHandshake(List<int> message) {
    _complete = true;
    return Uint8List.fromList(const [8]);
  }

  @override
  Uint8List encrypt(List<int> plaintext) {
    _sendCounter++;
    return Uint8List.fromList(plaintext);
  }

  @override
  Uint8List decrypt(List<int> ciphertext) {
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
  group('account retirement', () {
    late FakeRemoteServer server;
    late FakeRemoteHost host;

    setUp(() async {
      server = await FakeRemoteServer.start();
      host = await FakeRemoteHost.start(server);
    });

    tearDown(() async {
      expect(server.protocolErrors, isEmpty, reason: 'the client never violated the Control protocol');
      await host.close();
      await server.close();
    });

    test('a retired session absorbs the cleanup failure of its background close', () async {
      final factory = _GuardedNoiseFactory();
      final account = RemoteAccount(
        secrets: MemorySecretStore(),
        serverUrl: server.url,
        loginPollInterval: const Duration(milliseconds: 20),
        noiseFactory: factory,
      );
      addTearDown(account.close);
      await account.loginWithPassword(FakeRemoteServer.account, FakeRemoteServer.password);
      final target = (await account.listHosts()).single;
      // Holds the capability probe open, so the account still owns the session
      // the carrier has not installed yet.
      host.stallDescribe = true;

      final unhandled = <Object>[];
      await runZonedGuarded<Future<void>>(() async {
        final connecting = account.connectHost(target, muxOptions: _fastMux);
        connecting.ignore();
        await _until(() => host.rpcMethods.contains('harness.transport.describe'));

        factory.destroyFailure = StateError('Destroy failed outside the protocol');

        // The connection owner retires the pending session; nothing awaits it.
        await account.activeClient!.close();
        await _until(() => factory.destroyCalls == 1);
        await _until(() => account.activeClient == null);
        expect(factory.destroyCalls, 1, reason: 'the retirement closes the pending session exactly once');
        factory.destroyFailure = null;

        // The retired connection must not poison the next one.
        host.stallDescribe = false;
        final reconnected = await account.connectHost(target, muxOptions: _fastMux);
        expect(reconnected.mux.state, DshConnectionState.connected);
        await reconnected.close();
      }, (error, stack) => unhandled.add(error));

      expect(unhandled, isEmpty, reason: 'the retirement close has no receiver and must not leak');
    });
  });

  test('a Host-dropped tunnel retires its session once and absorbs the cleanup failure', () async {
    final transport = _PlainTransport();
    final session = _PlainSession();
    final destroyError = StateError('Destroy failed outside the protocol');
    session.destroyFailure = destroyError;
    final channel = await SecureChannel.establish(
      transport: transport,
      clientDeviceId: 'phone',
      clientPrivateKey: 'client-private-key',
      clientPublicKey: 'client-public-key',
      hostDeviceId: 'host',
      hostIdentityKey: 'host-identity-key',
      timeout: const Duration(milliseconds: 200),
      noiseFactory: _PlainFactory(session),
    );
    final rpc = RemoteRpcClient(channel);
    final carrier = RemoteTunnelCarrier(
      hostId: 'host',
      open: (_) async => RemoteHostSession(rpc: rpc, capabilities: const ['harness.remote.v3'], transport: 'relay'),
    );
    addTearDown(carrier.close);
    final link = await carrier.openLink(const MuxOptions());
    final lost = <DshCarrierLostException>[];
    link.start(onFrame: (_) {}, onLost: (failure, _) => lost.add(failure));
    link.open('stream-1', 'session/list', const <String, Object?>{});

    final unhandled = <Object>[];
    await runZonedGuarded<Future<void>>(() async {
      transport.emitData(
        RemoteMessage('event', {
          'event': 'harness.remote.stream.closed',
          'data': {'streamId': 'stream-1', 'reason': 'peer-disconnected'},
        }).encode(),
      );
      await _until(() => lost.isNotEmpty);
      await _until(() => session.destroyCalls == 1);
    }, (error, stack) => unhandled.add(error));

    expect(unhandled, isEmpty, reason: 'the background tunnel close has no receiver');
    expect(lost, hasLength(1));
    expect(transport.closeCalls, 1, reason: 'the connection is torn down exactly once');
    expect(session.destroyCalls, 1);

    // The very same failure still reaches a caller that awaits the close.
    await expectLater(rpc.close(), throwsA(same(destroyError)));
    expect(session.destroyCalls, 1);
  });
}
