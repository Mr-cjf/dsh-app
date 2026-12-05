// The Rust SSH binding boundary without FFI: BigInt/int and Duration/millisecond
// conversions, the generated event and error vocabulary, the default timeouts
// handed to the native seam, and the platform guard that keeps the bridge
// untouched when the native core is unavailable.
//
//   flutter test test/remote/rust_ssh_bindings_test.dart

import 'dart:async';
import 'dart:typed_data';

import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/remote/link_status.dart';
import 'package:dsh_app/remote/ssh/rust_ssh_adapter.dart';
import 'package:dsh_app/remote/ssh/rust_ssh_transport.dart';
import 'package:dsh_app/remote/ssh/ssh_host_config.dart';
import 'package:dsh_app/remote/ssh/ssh_transport.dart';
import 'package:dsh_app/rust_core/rust_core_bootstrap.dart';
import 'package:dsh_app/src/rust/ssh.dart' as rust;
import 'package:dsh_app/src/rust/ssh/channel.dart' as rust_channel;
import 'package:flutter_test/flutter_test.dart';

SshConnectParams _params({SshAuthMethod auth = SshAuthMethod.password}) => SshConnectParams(
  host: 'example.invalid',
  port: 22,
  username: 'tester',
  auth: auth,
  secrets: auth == SshAuthMethod.password
      ? const SshSecrets(password: 'pw')
      : const SshSecrets(privateKey: '-----BEGIN OPENSSH PRIVATE KEY-----\nAA\n-----END OPENSSH PRIVATE KEY-----'),
);

/// The seam without the generated code: records the arguments the transport
/// hands across and lets a connection succeed without a native session.
class _RecordingRustApi implements RustSshApi {
  final calls = <String>[];
  Duration? connectTimeoutSeen;
  Duration? handshakeTimeoutSeen;
  Duration? authTimeoutSeen;
  int closed = 0;
  Object? tunnelFailure;

  static const request = HostKeyRequest(
    requestId: 1101,
    kexId: 2202,
    keyType: 'ssh-ed25519',
    fingerprint: 'SHA256:test',
  );

  @override
  Future<RustCancel> newCancel() async => RustCancel();

  @override
  Future<HostKeyRequest> beginHostKey({
    required String host,
    required int port,
    required Duration connectTimeout,
    required Duration handshakeTimeout,
    required bool compress,
    required RustCancel cancel,
  }) async {
    calls.add('beginHostKey $host:$port');
    connectTimeoutSeen = connectTimeout;
    handshakeTimeoutSeen = handshakeTimeout;
    return request;
  }

  @override
  Future<HostKeyInfo> probeHostKey({
    required String host,
    required int port,
    required Duration connectTimeout,
    required Duration handshakeTimeout,
    required RustCancel cancel,
  }) async => const HostKeyInfo(keyType: 'ssh-ed25519', fingerprint: 'SHA256:test');

  @override
  Future<void> hostKeyDecision(HostKeyDecision decision, {required RustCancel cancel}) async {
    calls.add('hostKeyDecision allow=${decision.allow}');
  }

  @override
  Future<void> authenticatePassword({
    required int sessionId,
    required String username,
    required String password,
    required Duration timeout,
    required RustCancel cancel,
  }) async {
    calls.add('authenticatePassword $username:$password');
    authTimeoutSeen = timeout;
  }

  @override
  Future<Object> preparePrivateKey({required String privateKeyPem, String? passphrase}) async {
    calls.add('preparePrivateKey');
    return _PreparedKey(privateKeyPem);
  }

  @override
  Future<void> authenticatePreparedPublicKey({
    required int sessionId,
    required String username,
    required Object key,
    required Duration timeout,
    required RustCancel cancel,
  }) async {
    calls.add('authenticatePreparedPublicKey $username');
    authTimeoutSeen = timeout;
  }

  @override
  Future<int> openExec({
    required int sessionId,
    required String command,
    required Duration timeout,
    required RustCancel cancel,
  }) async => 1;

  @override
  Future<RustChannelEvent> channelRead({
    required int sessionId,
    required int channelId,
    int maxBytes = 64 * 1024,
    required RustCancel cancel,
  }) async => const RustChannelEof();

  @override
  int maxWriteBytes() => 32 * 1024;

  @override
  Future<Object> writeReserveWait({
    required int sessionId,
    required int channelId,
    required int len,
    required RustCancel cancel,
  }) async => _WritePermit(channelId);

  @override
  void writeSubmit({required Object permit, required List<int> data}) {}

  @override
  Future<void> writeWait({required Object permit, required RustCancel cancel}) async {}

  @override
  Future<void> channelSendEof({
    required int sessionId,
    required int channelId,
    required RustCancel cancel,
  }) async {}

  @override
  Future<void> channelClose({
    required int sessionId,
    required int channelId,
    required RustCancel cancel,
  }) async {}

  @override
  void channelRelease({required int sessionId, required int channelId}) {}

  @override
  Future<int> openDirectTcpip({
    required int sessionId,
    required String targetHost,
    required int targetPort,
    required String originHost,
    required Duration timeout,
    required RustCancel cancel,
  }) async {
    final failure = tunnelFailure;
    if (failure != null) throw failure;
    return 2;
  }

  @override
  Future<void> ping({
    required int sessionId,
    required Duration timeout,
    required RustCancel cancel,
  }) async {}

  @override
  Future<void> waitSessionClosed({required int sessionId, required RustCancel cancel}) {
    // Never completes: the tests drive teardown themselves.
    return Completer<void>().future;
  }

  @override
  Future<void> close({required int requestId, required RustCancel cancel}) async {
    closed++;
  }

  @override
  void sessionRelease({required int sessionId}) {}
}

class _PreparedKey {
  _PreparedKey(this.pem);
  final String pem;
}

class _WritePermit {
  _WritePermit(this.channelId);
  final int channelId;
}

/// A begin that resolves only when the test says so, to exercise the native
/// handle that arrives after the caller stopped awaiting the connect future.
class _DelayedBeginApi extends _RecordingRustApi {
  final begin = Completer<HostKeyRequest>();

  @override
  Future<HostKeyRequest> beginHostKey({
    required String host,
    required int port,
    required Duration connectTimeout,
    required Duration handshakeTimeout,
    required bool compress,
    required RustCancel cancel,
  }) {
    calls.add('beginHostKey $host:$port');
    connectTimeoutSeen = connectTimeout;
    handshakeTimeoutSeen = handshakeTimeout;
    return begin.future;
  }
}

void main() {
  group('binding conversions', () {
    test('native ids are BigInt, transport ids are int', () {
      expect(dartIdToBigInt(0), BigInt.zero);
      expect(dartIdToBigInt(1101), BigInt.from(1101));
      expect(rustIdToInt(BigInt.from(2202)), 2202);
      expect(rustIdToInt(BigInt.parse('9007199254740993')), 9007199254740993);
    });

    test('durations become millisecond BigInts', () {
      expect(rustTimeoutMs(const Duration(seconds: 12)), BigInt.from(12000));
      expect(rustTimeoutMs(const Duration(seconds: 20)), BigInt.from(20000));
      expect(rustTimeoutMs(const Duration(seconds: 30)), BigInt.from(30000));
      expect(rustTimeoutMs(const Duration(milliseconds: 1500)), BigInt.from(1500));
    });
  });

  group('mapRustChannelEvent', () {
    test('keeps stdout and stderr payloads', () {
      final out = mapRustChannelEvent(rust_channel.ChannelEvent.stdout(data: Uint8List.fromList([1, 2])));
      expect(out, isA<RustChannelStdout>());
      expect((out as RustChannelStdout).data, [1, 2]);

      final err = mapRustChannelEvent(rust_channel.ChannelEvent.stderr(data: Uint8List.fromList([3])));
      expect(err, isA<RustChannelStderr>());
      expect((err as RustChannelStderr).data, [3]);
    });

    test('maps exit status, eof and close', () {
      final status = mapRustChannelEvent(rust_channel.ChannelEvent.exitStatus(status: 7));
      expect((status as RustChannelExitStatus).status, 7);
      expect(mapRustChannelEvent(rust_channel.ChannelEvent.eof()), isA<RustChannelEof>());
      expect(mapRustChannelEvent(rust_channel.ChannelEvent.close()), isA<RustChannelClose>());
    });
  });

  group('mapRustSshError', () {
    final cases = <(String, Object, HostLinkErrorKind, bool)>[
      ('tcp', rust.SshError.tcp('refused'), HostLinkErrorKind.unreachable, true),
      ('handshake', rust.SshError.handshake('reset'), HostLinkErrorKind.unreachable, true),
      ('handshakeOrder', rust.SshError.handshakeOrder('out of order'), HostLinkErrorKind.other, false),
      ('auth', rust.SshError.auth('denied'), HostLinkErrorKind.authFailed, false),
      ('privateKey', rust.SshError.privateKey('unreadable'), HostLinkErrorKind.badPrivateKey, false),
      ('hostKeyMismatch', rust.SshError.hostKeyMismatch(expected: 'SHA256:a', actual: 'SHA256:b'), HostLinkErrorKind.hostKeyMismatch, false),
      ('hostKeyRejected', rust.SshError.hostKeyRejected(), HostLinkErrorKind.hostKeyRejected, false),
      ('hostKeyUnverified', rust.SshError.hostKeyUnverified(), HostLinkErrorKind.hostKeyUnverified, false),
      ('tunnelRefused', rust.SshError.tunnelRefused(), HostLinkErrorKind.tunnelFailed, true),
      ('timeout', rust.SshError.timeout(), HostLinkErrorKind.unreachable, true),
      ('cancelled', rust.SshError.cancelled(), HostLinkErrorKind.unreachable, true),
      ('io', rust.SshError.io('broken pipe'), HostLinkErrorKind.unreachable, true),
      ('sessionClosed', rust.SshError.sessionClosed(), HostLinkErrorKind.unreachable, true),
      ('channelClosed', rust.SshError.channelClosed(), HostLinkErrorKind.unreachable, true),
      ('internal', rust.SshError.internal('fault'), HostLinkErrorKind.other, false),
      ('channelBusy', rust.SshError.channelBusy(), HostLinkErrorKind.other, false),
      (
        'writeTooLarge',
        rust.SshError.writeTooLarge(limit: BigInt.from(32 * 1024), requested: BigInt.from(64 * 1024)),
        HostLinkErrorKind.other,
        false,
      ),
      ('budgetWouldBlock', rust.SshError.budgetWouldBlock(), HostLinkErrorKind.other, false),
    ];

    for (final (name, error, kind, retryable) in cases) {
      test('$name maps to $kind', () {
        final mapped = mapRustSshError(error, params: _params());
        expect(mapped.kind, kind);
        expect(mapped.retryable, retryable);
      });
    }

    test('the credential vocabulary matches the attempt', () {
      final password = mapRustSshError(rust.SshError.auth('denied'), params: _params());
      expect(password.message, appL10n.remoteErrUsernamePassword);

      final key = mapRustSshError(rust.SshError.auth('denied'), params: _params(auth: SshAuthMethod.privateKey));
      expect(key.message, appL10n.remoteErrPrivateKeyRejected);

      final unreadable = mapRustSshError(rust.SshError.privateKey('nope'), params: _params());
      expect(unreadable.message, appL10n.remoteErrKeyUnreadable);

      final rejected = mapRustSshError(rust.SshError.hostKeyRejected(), params: _params());
      expect(rejected.message, appL10n.remoteErrFingerprintUntrusted);

      final unverified = mapRustSshError(rust.SshError.hostKeyUnverified(), params: _params());
      expect(unverified.message, appL10n.remoteErrFingerprintUnconfirmed);

      final mismatch = mapRustSshError(
        rust.SshError.hostKeyMismatch(expected: 'SHA256:a', actual: 'SHA256:b'),
        params: _params(),
      );
      expect(mismatch.message, appL10n.remoteErrFingerprintChanged);
      expect(mismatch.detail, 'expected SHA256:a, got SHA256:b');

      final refused = mapRustSshError(rust.SshError.tunnelRefused(), params: _params());
      expect(refused.message, appL10n.remoteErrDshPort);
    });

    test('native Internal is not a tunnel refusal', () {
      // Regression: puressh drops the refusal reason, so Internal cannot
      // confirm a refusal and must stay an ordinary internal error.
      expect(isRustTunnelRefusal(rust.SshError.internal('open failed')), isFalse);
      expect(isRustTunnelRefusal(rust.SshError.tunnelRefused()), isTrue);
      // The new write/read budget variants are never a refusal either.
      expect(isRustTunnelRefusal(rust.SshError.channelBusy()), isFalse);
      expect(isRustTunnelRefusal(rust.SshError.budgetWouldBlock()), isFalse);
      expect(
        isRustTunnelRefusal(rust.SshError.writeTooLarge(limit: BigInt.from(1), requested: BigInt.from(2))),
        isFalse,
      );
    });
  });

  group('default timeouts', () {
    test('12s connect, 20s handshake and 30s auth reach the native seam', () async {
      final api = _RecordingRustApi();
      final transport = await RustSshTransport.connect(
        params: _params(),
        verifyHostKey: (_) => true,
        api: api,
      );

      expect(api.connectTimeoutSeen, const Duration(seconds: 12));
      expect(api.handshakeTimeoutSeen, const Duration(seconds: 20));
      expect(api.authTimeoutSeen, const Duration(seconds: 30));
      expect(api.calls, [
        'beginHostKey example.invalid:22',
        'hostKeyDecision allow=true',
        'authenticatePassword tester:pw',
      ]);

      transport.close();
      await pumpEventQueue();
      expect(api.closed, 1);
    });
  });

  group('aborted attempts', () {
    test('a begin cancelled natively interrupts the link and releases no session', () async {
      // The Dart-side timeout is gone: the native token is the only deadline, so
      // an aborted kex surfaces as a cancelled error with no handle to release.
      final api = _DelayedBeginApi();
      final connecting = RustSshTransport.connect(params: _params(), verifyHostKey: (_) => true, api: api);
      await pumpEventQueue();

      expect(api.calls, ['beginHostKey example.invalid:22']);

      api.begin.completeError(rust.SshError.cancelled());
      await expectLater(
        connecting,
        throwsA(isA<HostLinkError>().having((error) => error.kind, 'kind', HostLinkErrorKind.unreachable)),
      );

      // No request id ever arrived, so nothing may be closed.
      expect(api.closed, 0);
    });
  });

  group('tunnel open failures', () {
    test('a confirmed refusal becomes TunnelRefused', () async {
      final api = _RecordingRustApi()..tunnelFailure = rust.SshError.tunnelRefused();
      final transport = await RustSshTransport.connect(params: _params(), verifyHostKey: (_) => true, api: api);

      await expectLater(transport.openTunnel('127.0.0.1', 9000), throwsA(isA<TunnelRefused>()));

      transport.close();
    });

    test('an internal fault is not reported as a refusal', () async {
      final api = _RecordingRustApi()..tunnelFailure = rust.SshError.internal('open failed');
      final transport = await RustSshTransport.connect(params: _params(), verifyHostKey: (_) => true, api: api);

      await expectLater(transport.openTunnel('127.0.0.1', 9000), throwsA(isA<rust.SshError_Internal>()));

      transport.close();
    });

    test('the write/read budget errors are rethrown, never a refusal', () async {
      for (final failure in <Object>[
        rust.SshError.channelBusy(),
        rust.SshError.budgetWouldBlock(),
        rust.SshError.writeTooLarge(limit: BigInt.from(1), requested: BigInt.from(2)),
      ]) {
        final api = _RecordingRustApi()..tunnelFailure = failure;
        final transport = await RustSshTransport.connect(params: _params(), verifyHostKey: (_) => true, api: api);

        await expectLater(transport.openTunnel('127.0.0.1', 9000), throwsA(same(failure)));

        transport.close();
      }
    });
  });

  group('platform guard', () {
    test('an unavailable native core stops before the bridge starts', () async {
      var inits = 0;
      final bootstrap = RustCoreBootstrap(
        nativeAvailable: () => false,
        init: () async {
          inits++;
        },
      );
      final api = FrbRustSshApi(bootstrap: bootstrap);

      await expectLater(
        api.beginHostKey(
          host: 'example.invalid',
          port: 22,
          connectTimeout: const Duration(seconds: 12),
          handshakeTimeout: const Duration(seconds: 20),
          compress: true,
          cancel: RustCancel(),
        ),
        throwsA(
          isA<HostLinkError>()
              .having((error) => error.kind, 'kind', HostLinkErrorKind.unavailable)
              .having((error) => error.message, 'message', appL10n.remoteErrSshConnection),
        ),
      );
      expect(inits, 0);
    });

    test('a failed initialization never reaches the generated bindings', () async {
      final failure = StateError('native core failed to load');
      final bootstrap = RustCoreBootstrap(
        nativeAvailable: () => true,
        init: () async => throw failure,
      );
      final api = FrbRustSshApi(bootstrap: bootstrap);

      // A generated binding reached first would surface a bridge/loader error
      // instead of the injected one.
      await expectLater(
        api.beginHostKey(
          host: 'example.invalid',
          port: 22,
          connectTimeout: const Duration(seconds: 12),
          handshakeTimeout: const Duration(seconds: 20),
          compress: true,
          cancel: RustCancel(),
        ),
        throwsA(same(failure)),
      );
    });
  });
}
