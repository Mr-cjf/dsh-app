// Tests for the Rust SSH transport seam. No FFI at run time: a fake RustSshApi
// records the calls and feeds channel events by hand. The transport links the
// codegen-backed adapter, but these tests never initialize it; `KexAttempt`
// reuse and the adapter's own error table are covered in
// `rust_ssh_adapter_test.dart`.
//
// Run with: (cd app && flutter test test/remote/rust_ssh_transport_test.dart)

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/remote/link_status.dart';
import 'package:dsh_app/remote/ssh/rust_ssh_adapter.dart';
import 'package:dsh_app/remote/ssh/rust_ssh_transport.dart';
import 'package:dsh_app/remote/ssh/ssh_host_config.dart';
import 'package:dsh_app/remote/ssh/ssh_transport.dart';
import 'package:dsh_app/src/rust/ssh.dart' as rust;
import 'package:flutter_test/flutter_test.dart';

const _params = SshConnectParams(
  host: '192.0.2.1',
  port: 22,
  username: 'me',
  auth: SshAuthMethod.password,
  secrets: SshSecrets(password: 'secret'),
);

void main() {
  test('does not authenticate before the host key is allowed', () async {
    final fake = _FakeRustSshApi();
    final decision = Completer<bool>();
    final connecting = RustSshTransport.connect(
      api: fake,
      params: _params,
      verifyHostKey: (_) => decision.future,
    );
    await pumpEventQueue();

    expect(fake.calls, ['beginHostKey 192.0.2.1:22']);

    decision.complete(true);
    final transport = await connecting;
    expect(fake.calls, [
      'beginHostKey 192.0.2.1:22',
      'hostKeyDecision allow=true',
      'authenticatePassword me',
    ]);
    transport.close();
  });

  test('a private key is prepared before the socket and signed after the decision', () async {
    final fake = _FakeRustSshApi();
    const params = SshConnectParams(
      host: '192.0.2.1',
      port: 22,
      username: 'me',
      auth: SshAuthMethod.privateKey,
      secrets: SshSecrets(
        privateKey: '-----BEGIN OPENSSH PRIVATE KEY-----\nAA\n-----END OPENSSH PRIVATE KEY-----',
        passphrase: 'pp',
      ),
    );

    final transport = await RustSshTransport.connect(api: fake, params: params, verifyHostKey: (_) => true);

    expect(fake.calls, [
      'preparePrivateKey',
      'beginHostKey 192.0.2.1:22',
      'hostKeyDecision allow=true',
      'authenticatePreparedPublicKey me',
    ]);
    transport.close();
  });

  test('a rejected host key closes the handle and never authenticates', () async {
    final fake = _FakeRustSshApi();
    final error = await _connectError(fake, verifyHostKey: (_) => false);

    expect(error, isA<HostLinkError>());
    expect((error as HostLinkError).kind, HostLinkErrorKind.hostKeyRejected);
    expect(fake.calls, [
      'beginHostKey 192.0.2.1:22',
      'hostKeyDecision allow=false',
      'sessionClose 7',
      'sessionRelease 7',
    ]);
  });

  test('a host-key check failure keeps the original error and closes the handle', () async {
    final fake = _FakeRustSshApi();
    final boom = StateError('boom');

    await expectLater(
      RustSshTransport.connect(
        api: fake,
        params: _params,
        verifyHostKey: (_) async => throw boom,
      ),
      throwsA(same(boom)),
    );

    expect(fake.calls, ['beginHostKey 192.0.2.1:22', 'sessionClose 7', 'sessionRelease 7']);
  });

  test('bootstrap finishes when both frames arrive, without EOF', () async {
    final fake = _FakeRustSshApi();
    final transport = await _connected(fake);
    final future = transport.runBootstrap('echo hi', timeout: const Duration(seconds: 5));
    await pumpEventQueue();

    final marker = _markerOf(fake.execCommands.single);
    final id = fake.lastChannel;

    fake.push(id, RustChannelStdout(Uint8List.fromList(utf8.encode('hello'))));
    fake.push(id, RustChannelStderr(Uint8List.fromList(utf8.encode('\n$marker stderr 0\n'))));
    fake.push(id, RustChannelStdout(Uint8List.fromList(utf8.encode('\n$marker stdout 0\n'))));

    final result = await future.timeout(const Duration(seconds: 2));
    expect(result.exitCode, 0);
    expect(result.stdout, 'hello');
    expect(result.stderr, '');
    expect(fake.calls, contains('channelClose $id'));
    transport.close();
  });

  test('bootstrap joins split UTF-8 and a marker split across reads', () async {
    final fake = _FakeRustSshApi();
    final transport = await _connected(fake);
    final future = transport.runBootstrap('echo 第一行', timeout: const Duration(seconds: 5));
    await pumpEventQueue();

    final marker = _markerOf(fake.execCommands.single);
    final id = fake.lastChannel;

    final stdout = Uint8List.fromList(utf8.encode('第一行\n$marker stdout 0\n'));
    final cut1 = 1; // inside the first three-byte character
    final cut2 = utf8.encode('第一行').length + marker.length ~/ 2; // inside the marker
    fake.push(id, RustChannelStdout(stdout.sublist(0, cut1)));
    fake.push(id, RustChannelStdout(stdout.sublist(cut1, cut2)));
    fake.push(id, RustChannelStdout(stdout.sublist(cut2)));
    fake.push(id, RustChannelStderr(Uint8List.fromList(utf8.encode('\n$marker stderr 0\n'))));

    final result = await future.timeout(const Duration(seconds: 2));
    expect(result.exitCode, 0);
    expect(result.stdout, '第一行');
    expect(result.stderr, '');
    transport.close();
  });

  test('ExitStatus records the code without truncating output', () async {
    final fake = _FakeRustSshApi();
    final transport = await _connected(fake);
    final future = transport.run('echo hi', timeout: const Duration(seconds: 5));
    await pumpEventQueue();

    final id = fake.lastChannel;
    fake.push(id, RustChannelStdout(Uint8List.fromList(utf8.encode('before'))));
    fake.push(id, const RustChannelExitStatus(0));
    fake.push(id, RustChannelStdout(Uint8List.fromList(utf8.encode('after'))));
    fake.push(id, RustChannelStderr(Uint8List.fromList(utf8.encode('err'))));
    fake.push(id, const RustChannelEof());
    fake.push(id, const RustChannelClose());

    final result = await future.timeout(const Duration(seconds: 2));
    expect(result.exitCode, 0);
    expect(result.stdout, 'beforeafter');
    expect(result.stderr, 'err');
    transport.close();
  });

  test('sink.close() sends EOF and still allows reads', () async {
    final fake = _FakeRustSshApi();
    final transport = await _connected(fake);
    final tunnel = await transport.openTunnel('127.0.0.1', 8080);
    final id = fake.lastChannel;
    final received = <int>[];
    final streamDone = Completer<void>();
    tunnel.stream.listen(received.addAll, onDone: () => streamDone.complete());

    await tunnel.sink.close();
    await pumpEventQueue();
    expect(fake.calls, contains('channelSendEof $id'));

    fake.push(id, RustChannelStdout(Uint8List.fromList(utf8.encode('late'))));
    fake.push(id, const RustChannelClose());

    await streamDone.future.timeout(const Duration(seconds: 1));
    expect(utf8.decode(received), 'late');
    transport.close();
  });

  test('a tunnel write goes reserve -> submit -> wait in order', () async {
    final fake = _FakeRustSshApi()..maxWriteLimit = 4;
    final transport = await _connected(fake);
    final tunnel = await transport.openTunnel('127.0.0.1', 8080);
    final id = fake.lastChannel;

    tunnel.sink.add(utf8.encode('abcdefgh'));
    await pumpEventQueue();

    // Eight bytes at a four-byte native maximum are two reserved blocks.
    final writes = fake.calls.where((call) => call.startsWith('write')).toList();
    expect(writes, [
      'writeReserve $id 4',
      'writeSubmit $id 4',
      'writeWait $id',
      'writeReserve $id 4',
      'writeSubmit $id 4',
      'writeWait $id',
    ]);
    expect(fake.submittedWrites.join(), 'abcdefgh');
    tunnel.destroy();
    transport.close();
  });

  test('a command timeout destroys only its channel and keeps the session', () async {
    final fake = _FakeRustSshApi();
    final transport = await _connected(fake);
    var done = false;
    unawaited(transport.done.then((_) => done = true));

    final future = transport.run('sleep 10', timeout: const Duration(milliseconds: 50));
    await pumpEventQueue();
    final id = fake.lastChannel;

    await expectLater(
      future,
      throwsA(isA<HostLinkError>().having((e) => e.kind, 'kind', HostLinkErrorKind.unreachable)),
    );
    await pumpEventQueue();

    expect(fake.calls, contains('channelClose $id'));
    expect(fake.calls.where((call) => call.startsWith('sessionClose')), isEmpty);
    expect(transport.isClosed, isFalse);
    expect(done, isFalse);
    transport.close();
  });

  test('a late channel open after a timeout is closed too', () async {
    final fake = _FakeRustSshApi();
    final open = Completer<int>();
    fake.nextExec = open.future;
    final transport = await _connected(fake);

    final future = transport.run('sleep 10', timeout: const Duration(milliseconds: 30));
    await expectLater(future, throwsA(isA<HostLinkError>()));

    open.complete(777);
    await pumpEventQueue();
    expect(fake.calls, contains('channelClose 777'));
    expect(fake.calls.where((call) => call.startsWith('sessionClose')), isEmpty);
    expect(transport.isClosed, isFalse);
    transport.close();
  });

  test('destroy() is idempotent', () async {
    final fake = _FakeRustSshApi();
    final transport = await _connected(fake);
    final tunnel = await transport.openTunnel('127.0.0.1', 8080);
    final id = fake.lastChannel;

    tunnel.destroy();
    tunnel.destroy();
    await pumpEventQueue();

    expect(fake.calls.where((call) => call == 'channelClose $id').length, 1);
    expect(transport.isClosed, isFalse);
    transport.close();
  });

  test('missing credentials fail before the native layer is called', () async {
    final fake = _FakeRustSshApi();
    await expectLater(
      RustSshTransport.connect(
        api: fake,
        params: const SshConnectParams(
          host: '192.0.2.1',
          port: 22,
          username: 'me',
          auth: SshAuthMethod.password,
          secrets: SshSecrets(),
        ),
        verifyHostKey: (_) => true,
      ),
      throwsA(isA<HostLinkError>().having((e) => e.kind, 'kind', HostLinkErrorKind.authFailed)),
    );
    await expectLater(
      RustSshTransport.connect(
        api: fake,
        params: const SshConnectParams(
          host: '192.0.2.1',
          port: 22,
          username: 'me',
          auth: SshAuthMethod.privateKey,
          secrets: SshSecrets(),
        ),
        verifyHostKey: (_) => true,
      ),
      throwsA(isA<HostLinkError>().having((e) => e.kind, 'kind', HostLinkErrorKind.badPrivateKey)),
    );
    expect(fake.calls, isEmpty);
  });

  group('error mapping', () {
    test('every native error kind keeps its link kind', () {
      HostLinkError mapped(Object error) => mapRustSshError(error, params: _params);

      final tcp = mapped(rust.SshError.tcp('refused'));
      expect(tcp.kind, HostLinkErrorKind.unreachable);
      expect(tcp.retryable, isTrue);
      expect(tcp.detail, 'refused');

      final handshake = mapped(rust.SshError.handshake('bad exchange'));
      expect(handshake.kind, HostLinkErrorKind.unreachable);
      expect(handshake.detail, 'bad exchange');

      final order = mapped(rust.SshError.handshakeOrder('early'));
      expect(order.kind, HostLinkErrorKind.other);
      expect(order.retryable, isFalse);

      expect(mapped(rust.SshError.privateKey('unreadable')).kind, HostLinkErrorKind.badPrivateKey);
      expect(mapped(rust.SshError.hostKeyUnverified()).kind, HostLinkErrorKind.hostKeyUnverified);

      final cancelled = mapped(rust.SshError.cancelled());
      expect(cancelled.kind, HostLinkErrorKind.unreachable);
      expect(cancelled.retryable, isTrue);

      expect(mapped(rust.SshError.io('reset')).detail, 'reset');
      expect(mapped(rust.SshError.sessionClosed()).kind, HostLinkErrorKind.unreachable);

      final internal = mapped(rust.SshError.internal('stale id'));
      expect(internal.kind, HostLinkErrorKind.other);
      expect(internal.detail, 'stale id');

      // New write/read budget vocabulary folds into `other`, never retryable.
      final busy = mapped(rust.SshError.channelBusy());
      expect(busy.kind, HostLinkErrorKind.other);
      expect(busy.retryable, isFalse);

      final tooLarge = mapped(rust.SshError.writeTooLarge(limit: BigInt.from(1024), requested: BigInt.from(4096)));
      expect(tooLarge.kind, HostLinkErrorKind.other);
      expect(tooLarge.detail, contains('4096'));
      expect(tooLarge.detail, contains('1024'));

      final wouldBlock = mapped(rust.SshError.budgetWouldBlock());
      expect(wouldBlock.kind, HostLinkErrorKind.other);
      expect(wouldBlock.retryable, isFalse);
    });

    test('only a native TunnelRefused is a tunnel refusal', () {
      expect(isRustTunnelRefusal(rust.SshError.tunnelRefused()), isTrue);
      expect(isRustTunnelRefusal(rust.SshError.internal('open failed')), isFalse);
      expect(isRustTunnelRefusal(rust.SshError.channelBusy()), isFalse);
      expect(isRustTunnelRefusal(rust.SshError.budgetWouldBlock()), isFalse);
    });

    test('a bare timeout keeps the stage name the caller supplied', () {
      final mapped = mapRustSshError(
        TimeoutException('late'),
        params: _params,
        timeoutMessage: appL10n.remoteErrCommandTimeout,
      );
      expect(mapped.kind, HostLinkErrorKind.unreachable);
      expect(mapped.message, appL10n.remoteErrCommandTimeout);
      expect(mapped.retryable, isTrue);
    });
  });
}

Future<RustSshTransport> _connected(_FakeRustSshApi api) =>
    RustSshTransport.connect(api: api, params: _params, verifyHostKey: (_) => true);

Future<Object> _connectError(_FakeRustSshApi api, {required HostKeyCheck verifyHostKey}) async {
  try {
    await RustSshTransport.connect(api: api, params: _params, verifyHostKey: verifyHostKey);
  } catch (error) {
    return error;
  }
  fail('connect should have failed');
}

String _markerOf(String command) {
  final match = RegExp(r'DSHAPP_DONE_[0-9a-f]{32}').firstMatch(command);
  if (match == null) fail('bootstrap command has no marker');
  return match.group(0)!;
}

class _FakeRustSshApi implements RustSshApi {
  final calls = <String>[];
  final execCommands = <String>[];
  final openedChannels = <int>[];
  final submittedWrites = <String>[];
  final _reads = <int, _ReadQueue>{};

  /// When set, the next [openExec] waits on this instead of opening immediately.
  Future<int>? nextExec;

  /// Largest block [writeReserveWait] accepts; a small value forces a split.
  int maxWriteLimit = 32 * 1024;

  int _nextChannel = 100;

  int get lastChannel => openedChannels.last;

  void push(int channelId, RustChannelEvent event) {
    _reads.putIfAbsent(channelId, _ReadQueue.new).add(event);
  }

  _ReadQueue _queue(int channelId) => _reads.putIfAbsent(channelId, _ReadQueue.new);

  int _open() {
    final id = _nextChannel++;
    openedChannels.add(id);
    return id;
  }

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
    return const HostKeyRequest(
      requestId: 7,
      kexId: 8,
      keyType: 'ssh-ed25519',
      fingerprint: 'SHA256:test',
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
    calls.add('probeHostKey $host:$port');
    return const HostKeyInfo(keyType: 'ssh-ed25519', fingerprint: 'SHA256:test');
  }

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
    calls.add('authenticatePassword $username');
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
  }

  @override
  Future<int> openExec({
    required int sessionId,
    required String command,
    required Duration timeout,
    required RustCancel cancel,
  }) {
    calls.add('openExec');
    execCommands.add(command);
    final gate = nextExec;
    nextExec = null;
    if (gate != null) return gate;
    return Future.value(_open());
  }

  @override
  Future<RustChannelEvent> channelRead({
    required int sessionId,
    required int channelId,
    int maxBytes = 64 * 1024,
    required RustCancel cancel,
  }) => _queue(channelId).next();

  @override
  int maxWriteBytes() => maxWriteLimit;

  @override
  Future<Object> writeReserveWait({
    required int sessionId,
    required int channelId,
    required int len,
    required RustCancel cancel,
  }) async {
    calls.add('writeReserve $channelId $len');
    return _WritePermit(channelId);
  }

  @override
  void writeSubmit({required Object permit, required List<int> data}) {
    final reserved = permit as _WritePermit;
    calls.add('writeSubmit ${reserved.channelId} ${data.length}');
    submittedWrites.add(utf8.decode(data, allowMalformed: true));
  }

  @override
  Future<void> writeWait({required Object permit, required RustCancel cancel}) async {
    calls.add('writeWait ${(permit as _WritePermit).channelId}');
  }

  @override
  Future<void> channelSendEof({
    required int sessionId,
    required int channelId,
    required RustCancel cancel,
  }) async {
    calls.add('channelSendEof $channelId');
  }

  @override
  Future<void> channelClose({
    required int sessionId,
    required int channelId,
    required RustCancel cancel,
  }) async {
    calls.add('channelClose $channelId');
    _reads[channelId]?.close();
  }

  @override
  void channelRelease({required int sessionId, required int channelId}) {
    calls.add('channelRelease $channelId');
  }

  @override
  Future<int> openDirectTcpip({
    required int sessionId,
    required String targetHost,
    required int targetPort,
    required String originHost,
    required Duration timeout,
    required RustCancel cancel,
  }) {
    calls.add('openDirectTcpip $targetHost:$targetPort');
    return Future.value(_open());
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
    calls.add('sessionClose $requestId');
  }

  @override
  void sessionRelease({required int sessionId}) {
    calls.add('sessionRelease $sessionId');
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

class _ReadQueue {
  final _pending = <RustChannelEvent>[];
  Completer<RustChannelEvent>? _waiter;
  bool _closed = false;

  Future<RustChannelEvent> next() {
    if (_pending.isNotEmpty) return Future.value(_pending.removeAt(0));
    if (_closed) return Future.error(StateError('channel closed'));
    return (_waiter ??= Completer<RustChannelEvent>()).future;
  }

  void add(RustChannelEvent event) {
    if (_closed) return;
    final waiter = _waiter;
    if (waiter != null && !waiter.isCompleted) {
      _waiter = null;
      waiter.complete(event);
    } else {
      _pending.add(event);
    }
  }

  void close() {
    _closed = true;
    final waiter = _waiter;
    if (waiter != null && !waiter.isCompleted) {
      _waiter = null;
      waiter.completeError(StateError('channel closed'));
    }
  }
}
