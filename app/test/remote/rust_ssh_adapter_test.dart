// The Rust SSH seam without FFI: kex ids that expire with their attempt, the
// native error vocabulary mapped onto HostLinkError, channel event ordering,
// close idempotence, and the platform guard that keeps the bridge untouched off
// Android.
//
//   flutter test test/remote/rust_ssh_adapter_test.dart

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/remote/link_status.dart';
import 'package:dsh_app/remote/ssh/rust_ssh_adapter.dart';
import 'package:dsh_app/remote/ssh/rust_ssh_transport.dart';
import 'package:dsh_app/remote/ssh/ssh_host_config.dart';
import 'package:dsh_app/remote/ssh/ssh_transport.dart';
import 'package:dsh_app/rust_core/rust_core_bootstrap.dart';
import 'package:dsh_app/src/rust/ssh.dart' as rust;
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

/// The generated seam without the generated code: records every call and plays
/// back the channel events a test asks for.
class _FakeRustApi implements RustSshApi {
  _FakeRustApi();

  final calls = <String>[];
  final decisions = <HostKeyDecision>[];
  final events = <RustChannelEvent>[];

  static const request = HostKeyRequest(
    requestId: 1101,
    kexId: 2202,
    keyType: 'ssh-ed25519',
    fingerprint: 'SHA256:test',
  );

  int nextChannel = 7;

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
    calls.add('beginHostKey');
    return request;
  }

  @override
  Future<HostKeyInfo> probeHostKey({
    required String host,
    required int port,
    required Duration connectTimeout,
    required Duration handshakeTimeout,
    required RustCancel cancel,
  }) async {
    calls.add('probeHostKey');
    return const HostKeyInfo(keyType: 'ssh-ed25519', fingerprint: 'SHA256:test');
  }

  @override
  Future<void> hostKeyDecision(HostKeyDecision decision, {required RustCancel cancel}) async {
    calls.add('hostKeyDecision');
    decisions.add(decision);
  }

  @override
  Future<void> authenticatePassword({
    required int sessionId,
    required String username,
    required String password,
    required Duration timeout,
    required RustCancel cancel,
  }) async {
    calls.add('authenticatePassword');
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
    calls.add('authenticatePreparedPublicKey');
  }

  @override
  Future<int> openExec({
    required int sessionId,
    required String command,
    required Duration timeout,
    required RustCancel cancel,
  }) async {
    calls.add('openExec');
    return nextChannel++;
  }

  @override
  Future<RustChannelEvent> channelRead({
    required int sessionId,
    required int channelId,
    int maxBytes = 64 * 1024,
    required RustCancel cancel,
  }) async {
    calls.add('channelRead');
    return events.isEmpty ? const RustChannelEof() : events.removeAt(0);
  }

  @override
  int maxWriteBytes() => 32 * 1024;

  @override
  Future<Object> writeReserveWait({
    required int sessionId,
    required int channelId,
    required int len,
    required RustCancel cancel,
  }) async {
    calls.add('writeReserve');
    return _WritePermit(channelId);
  }

  @override
  void writeSubmit({required Object permit, required List<int> data}) {
    calls.add('writeSubmit');
  }

  @override
  Future<void> writeWait({required Object permit, required RustCancel cancel}) async {
    calls.add('writeWait');
  }

  @override
  Future<void> channelSendEof({
    required int sessionId,
    required int channelId,
    required RustCancel cancel,
  }) async {
    calls.add('channelSendEof');
  }

  @override
  Future<void> channelClose({
    required int sessionId,
    required int channelId,
    required RustCancel cancel,
  }) async {
    calls.add('channelClose');
  }

  @override
  void channelRelease({required int sessionId, required int channelId}) {
    calls.add('channelRelease');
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
    calls.add('openDirectTcpip');
    return nextChannel++;
  }

  @override
  Future<void> ping({
    required int sessionId,
    required Duration timeout,
    required RustCancel cancel,
  }) async {
    calls.add('ping');
  }

  @override
  Future<void> waitSessionClosed({required int sessionId, required RustCancel cancel}) {
    // Never completes: the tests drive teardown themselves.
    return Completer<void>().future;
  }

  @override
  Future<void> close({required int requestId, required RustCancel cancel}) async {
    calls.add('close');
  }

  @override
  void sessionRelease({required int sessionId}) {
    calls.add('sessionRelease');
  }
}

class _PreparedKey {
  _PreparedKey(this.pem);
  final String pem;
}

class _WritePermit {
  _WritePermit(this.channelId);
  final int channelId;
}

void main() {
  group('KexAttempt', () {
    test('accepts exactly one decision for the live attempt', () {
      final attempt = KexAttempt()..begin(1);
      expect(attempt.isCurrent(1), isTrue);
      expect(attempt.consume(1), isTrue);
      expect(attempt.consume(1), isFalse, reason: 'a second answer must not reuse the first');
      expect(attempt.current, isNull);
    });

    test('a newer attempt refuses the old decision', () {
      final attempt = KexAttempt()..begin(1);
      attempt.begin(2);
      expect(attempt.isCurrent(1), isFalse);
      expect(attempt.consume(1), isFalse);
      expect(attempt.consume(2), isTrue);
    });

    test('an ended attempt refuses every decision', () {
      final attempt = KexAttempt()..begin(1);
      attempt.end();
      expect(attempt.consume(1), isFalse);
    });
  });

  group('mapRustSshError', () {
    test('timeout names the handshake stage by default', () {
      final error = mapRustSshError(rust.SshError.timeout(), params: _params());
      expect(error.kind, HostLinkErrorKind.unreachable);
      expect(error.message, appL10n.remoteErrSshHandshakeTimeout);
      expect(error.retryable, isTrue);
    });

    test('auth uses the credential kind that was tried', () {
      final password = mapRustSshError(rust.SshError.auth('denied'), params: _params());
      expect(password.kind, HostLinkErrorKind.authFailed);
      expect(password.message, appL10n.remoteErrUsernamePassword);

      final key = mapRustSshError(rust.SshError.auth('denied'), params: _params(auth: SshAuthMethod.privateKey));
      expect(key.message, appL10n.remoteErrPrivateKeyRejected);
    });

    test('host key rejection and disagreement stay distinct', () {
      final rejected = mapRustSshError(rust.SshError.hostKeyRejected(), params: _params());
      expect(rejected.kind, HostLinkErrorKind.hostKeyRejected);
      expect(rejected.message, appL10n.remoteErrFingerprintUntrusted);

      final mismatch = mapRustSshError(
        rust.SshError.hostKeyMismatch(expected: 'SHA256:a', actual: 'SHA256:b'),
        params: _params(),
      );
      expect(mismatch.kind, HostLinkErrorKind.hostKeyMismatch);
      expect(mismatch.message, appL10n.remoteErrFingerprintChanged);
      expect(mismatch.detail, contains('SHA256:a'));
    });

    test('tunnel refusal maps to the DSH port sentence', () {
      final error = mapRustSshError(rust.SshError.tunnelRefused(), params: _params());
      expect(error.kind, HostLinkErrorKind.tunnelFailed);
      expect(error.message, appL10n.remoteErrDshPort);
      expect(error.retryable, isTrue);
    });

    test('closed channel is an interruption the link may retry', () {
      final error = mapRustSshError(rust.SshError.channelClosed(), params: _params());
      expect(error.kind, HostLinkErrorKind.unreachable);
      expect(error.message, appL10n.remoteErrSshInterrupted);
      expect(error.retryable, isTrue);
    });

    test('native Internal stays an internal error, not a tunnel refusal', () {
      // puressh 0.2.9 drops the refusal reason, so Internal cannot confirm a
      // refusal; guessing one would misreport a real internal fault.
      expect(isRustTunnelRefusal(rust.SshError.internal('open failed')), isFalse);
      expect(isRustTunnelRefusal(rust.SshError.tunnelRefused()), isTrue);

      final error = mapRustSshError(rust.SshError.internal('open failed'), params: _params());
      expect(error.kind, HostLinkErrorKind.other);
      expect(error.message, appL10n.remoteErrSshConnection);
      expect(error.retryable, isFalse);
    });

    test('the write/read budget vocabulary stays an ordinary error', () {
      final busy = mapRustSshError(rust.SshError.channelBusy(), params: _params());
      expect(busy.kind, HostLinkErrorKind.other);
      expect(busy.message, appL10n.remoteErrSshConnection);
      expect(busy.retryable, isFalse);

      final tooLarge = mapRustSshError(
        rust.SshError.writeTooLarge(limit: BigInt.from(32 * 1024), requested: BigInt.from(64 * 1024)),
        params: _params(),
      );
      expect(tooLarge.kind, HostLinkErrorKind.other);
      expect(tooLarge.detail, contains('65536'));
      expect(tooLarge.detail, contains('32768'));

      final wouldBlock = mapRustSshError(rust.SshError.budgetWouldBlock(), params: _params());
      expect(wouldBlock.kind, HostLinkErrorKind.other);
      expect(wouldBlock.retryable, isFalse);

      // None of them is a tunnel refusal; only the native variant is.
      expect(isRustTunnelRefusal(rust.SshError.channelBusy()), isFalse);
      expect(isRustTunnelRefusal(rust.SshError.budgetWouldBlock()), isFalse);
    });
  });
  group('RustSshTransport', () {
    test('host-key decision carries the kex id from begin', () async {
      final api = _FakeRustApi();
      final transport = await RustSshTransport.connect(
        params: _params(),
        verifyHostKey: (key) => key.fingerprint == 'SHA256:test',
        api: api,
      );

      expect(api.decisions.single.requestId, _FakeRustApi.request.requestId);
      expect(api.decisions.single.kexId, _FakeRustApi.request.kexId);
      expect(api.decisions.single.allow, isTrue);
      expect(api.calls, ['beginHostKey', 'hostKeyDecision', 'authenticatePassword']);

      transport.close();
    });

    test('a rejected host key answers allow=false and closes the attempt', () async {
      final api = _FakeRustApi();
      await expectLater(
        RustSshTransport.connect(params: _params(), verifyHostKey: (_) => false, api: api),
        throwsA(isA<HostLinkError>().having((e) => e.kind, 'kind', HostLinkErrorKind.hostKeyRejected)),
      );

      expect(api.decisions.single.allow, isFalse);
      expect(api.calls, ['beginHostKey', 'hostKeyDecision', 'close', 'sessionRelease']);
    });

    test('exec events collapse to one RemoteExecResult in stream order', () async {
      final api = _FakeRustApi()
        ..events.addAll([
          RustChannelStdout(Uint8List.fromList(utf8.encode('out\n'))),
          RustChannelStderr(Uint8List.fromList(utf8.encode('err\n'))),
          const RustChannelExitStatus(3),
          const RustChannelEof(),
          const RustChannelClose(),
        ]);
      final transport = await RustSshTransport.connect(
        params: _params(),
        verifyHostKey: (_) => true,
        api: api,
      );

      final result = await transport.run('echo hi');

      expect(result.exitCode, 3);
      expect(result.stdout, 'out\n');
      expect(result.stderr, 'err\n');
      transport.close();
    });

    test('a tunnel forwards stdout and stderr bytes and ends on close', () async {
      final api = _FakeRustApi()
        ..events.addAll([
          RustChannelStdout(Uint8List.fromList([1, 2])),
          RustChannelStderr(Uint8List.fromList([3])),
          const RustChannelEof(),
          const RustChannelClose(),
        ]);
      final transport = await RustSshTransport.connect(
        params: _params(),
        verifyHostKey: (_) => true,
        api: api,
      );

      final channel = await transport.openTunnel('127.0.0.1', 8080);
      final chunks = await channel.stream.toList();

      expect(chunks, [
        Uint8List.fromList([1, 2]),
        Uint8List.fromList([3]),
      ]);
      expect(api.calls, contains('openDirectTcpip'));
      transport.close();
    });

    test('close is idempotent and completes done once', () async {
      final api = _FakeRustApi();
      final transport = await RustSshTransport.connect(
        params: _params(),
        verifyHostKey: (_) => true,
        api: api,
      );

      transport.close();
      transport.close();
      await transport.done;
      await pumpEventQueue();

      expect(transport.isClosed, isTrue);
      expect(api.calls.where((call) => call == 'close'), hasLength(1));
    });
  });

  group('FrbRustSshApi', () {
    test('nativeAvailable=false reports unavailable without starting the bridge', () async {
      var starts = 0;
      final api = FrbRustSshApi(
        bootstrap: RustCoreBootstrap(
          init: () async {
            starts++;
          },
          nativeAvailable: () => false,
        ),
      );

      await expectLater(
        api.beginHostKey(
          host: 'example.invalid',
          port: 22,
          connectTimeout: const Duration(seconds: 1),
          handshakeTimeout: const Duration(seconds: 1),
          compress: true,
          cancel: RustCancel(),
        ),
        throwsA(isA<HostLinkError>().having((e) => e.kind, 'kind', HostLinkErrorKind.unavailable)),
      );
      expect(starts, 0);
    });
  });
}
