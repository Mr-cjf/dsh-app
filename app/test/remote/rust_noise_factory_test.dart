// The Rust Noise factory without FFI: the native gate that never falls back to
// Dart, key decoding, the synchronous handshake surface, BigInt counter
// narrowing, the error vocabulary, the "a closed core keeps failing" rule, and
// the permanent terminal state a failure outside that vocabulary leaves behind.
//
//   flutter test test/remote/rust_noise_factory_test.dart

import 'dart:convert';
import 'dart:typed_data';

import 'package:dsh_app/remote/relay/rust_noise_factory.dart';
import 'package:dsh_app/rust_core/rust_core_bootstrap.dart';
import 'package:dsh_app/src/rust/noise_ik.dart' as rust_core;
import 'package:dsh_remote/dsh_remote.dart' show NoiseSessionError;
import 'package:flutter_test/flutter_test.dart';

// The golden Noise IK initiator pair from
// packages/dsh_remote/test/fixtures/noise-ik.json (base64url, no padding).
const _initiatorPrivateKey = 'AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8';
const _initiatorPublicKey = 'j0DFrbaPJWJK5bIU6nZ6bslNgp09e14a0bpvPiE4KF8';
const _responderPublicKey = 'NYBy1jZYgNGu6jKa35EhODhR7SGijjt16WXQ0s0WYlQ';

Uint8List _prologue() => Uint8List.fromList(const [1, 2, 3]);

/// The golden keys are 32 bytes, i.e. 43 base64url characters without padding.
Uint8List _decode(String value) => base64Url.decode('$value=');

/// The generated opaque session, faked: records calls and reproduces the Rust
/// state machine's "failures close the session" behaviour.
class _FakeHandle implements RustNoiseSessionHandle {
  _FakeHandle({this.ready = false, BigInt? sent, BigInt? received})
    : sent = sent ?? BigInt.zero,
      received = received ?? BigInt.zero;

  bool ready;
  BigInt sent;
  BigInt received;
  bool closed = false;
  int closeCalls = 0;
  Object? encryptFailure;
  Object? decryptFailure;
  Object? closeFailure;
  final calls = <String>[];
  final reads = <List<int>>[];
  final handshakeWrites = <List<int>>[];
  final plaintexts = <List<int>>[];
  final ciphertexts = <List<int>>[];
  Uint8List handshakePayload = Uint8List(0);

  @override
  bool isReady() {
    calls.add('isReady');
    _assertOpen();
    return ready;
  }

  void _assertOpen() {
    if (closed) throw const NoiseSessionError('NOISE_DESTROYED', 'The Noise session is closed.');
  }

  @override
  BigInt sendCounter() => sent;

  @override
  BigInt receiveCounter() => received;

  @override
  Uint8List writeHandshake(List<int> payload) {
    calls.add('writeHandshake');
    _assertOpen();
    handshakeWrites.add(payload);
    return Uint8List.fromList(const [1, 2, 3]);
  }

  @override
  Uint8List readHandshake(List<int> message) {
    calls.add('readHandshake');
    _assertOpen();
    reads.add(message);
    ready = true;
    return handshakePayload;
  }

  @override
  Uint8List encrypt(List<int> plaintext) {
    final failure = encryptFailure;
    if (failure != null) {
      closed = true;
      throw failure;
    }
    _assertOpen();
    plaintexts.add(plaintext);
    return Uint8List.fromList(plaintext);
  }

  @override
  Uint8List decrypt(List<int> ciphertext) {
    final failure = decryptFailure;
    if (failure != null) {
      closed = true;
      throw failure;
    }
    _assertOpen();
    ciphertexts.add(ciphertext);
    return Uint8List.fromList(ciphertext);
  }

  @override
  void close() {
    closeCalls++;
    closed = true;
    final failure = closeFailure;
    if (failure != null) throw failure;
  }
}

RustNoiseSessionFactory _factory({
  required bool native,
  RustNoiseSessionOpener? opener,
  bool initialized = true,
}) => RustNoiseSessionFactory(
  bootstrap: RustCoreBootstrap(nativeAvailable: () => native),
  opener: opener,
  initialized: () => initialized,
);

/// Captures what a call threw, keeping the instance and the stack.
({Object error, StackTrace stack}) _captureSync(void Function() action) {
  try {
    action();
  } on Object catch (error, stack) {
    return (error: error, stack: stack);
  }
  throw StateError('expected the action to fail');
}

void main() {
  test('throws NOISE_UNAVAILABLE when the native core is unavailable', () {
    final factory = _factory(
      native: false,
      opener: ({
        required List<int> localPrivateKey,
        required List<int> localPublicKey,
        required List<int> remotePublicKey,
        required List<int> prologue,
      }) {
        throw StateError('the native opener must not run');
      },
    );

    expect(
      () => factory.createInitiator(
        localPrivateKey: _initiatorPrivateKey,
        localPublicKey: _initiatorPublicKey,
        remotePublicKey: _responderPublicKey,
        prologue: _prologue(),
      ),
      throwsA(
        isA<NoiseSessionError>().having((error) => error.code, 'code', 'NOISE_UNAVAILABLE'),
      ),
    );
  });

  test('throws NOISE_UNAVAILABLE when the core has not been initialized', () {
    final factory = _factory(native: true, initialized: false);

    expect(
      () => factory.createInitiator(
        localPrivateKey: _initiatorPrivateKey,
        localPublicKey: _initiatorPublicKey,
        remotePublicKey: _responderPublicKey,
        prologue: _prologue(),
      ),
      throwsA(
        isA<NoiseSessionError>().having((error) => error.code, 'code', 'NOISE_UNAVAILABLE'),
      ),
    );
  });

  test('opens a Rust session with decoded keys, including the local public key', () {
    late List<int> openedPrivateKey;
    late List<int> openedLocalPublicKey;
    late List<int> openedRemoteKey;
    late List<int> openedPrologue;
    final handle = _FakeHandle();
    final factory = _factory(
      native: true,
      opener: ({
        required List<int> localPrivateKey,
        required List<int> localPublicKey,
        required List<int> remotePublicKey,
        required List<int> prologue,
      }) {
        openedPrivateKey = localPrivateKey;
        openedLocalPublicKey = localPublicKey;
        openedRemoteKey = remotePublicKey;
        openedPrologue = prologue;
        return handle;
      },
    );

    final session = factory.createInitiator(
      localPrivateKey: _initiatorPrivateKey,
      // Rust verifies that this key is the one derived from the private key.
      localPublicKey: _initiatorPublicKey,
      remotePublicKey: _responderPublicKey,
      prologue: _prologue(),
    );

    expect(session, isA<RustNoiseSession>());
    expect(openedPrivateKey, _decode(_initiatorPrivateKey));
    expect(openedLocalPublicKey, _decode(_initiatorPublicKey));
    expect(openedRemoteKey, _decode(_responderPublicKey));
    expect(openedPrologue, [1, 2, 3]);
  });

  test('maps key decoding failures to INVALID_KEY without opening a session', () {
    var opened = 0;
    final factory = _factory(
      native: true,
      opener: ({
        required List<int> localPrivateKey,
        required List<int> localPublicKey,
        required List<int> remotePublicKey,
        required List<int> prologue,
      }) {
        opened++;
        return _FakeHandle();
      },
    );

    Matcher invalidKey() =>
        isA<NoiseSessionError>().having((error) => error.code, 'code', 'INVALID_KEY');

    expect(
      () => factory.createInitiator(
        localPrivateKey: 'not base64url!',
        localPublicKey: _initiatorPublicKey,
        remotePublicKey: _responderPublicKey,
        prologue: _prologue(),
      ),
      throwsA(invalidKey()),
    );
    expect(
      () => factory.createInitiator(
        localPrivateKey: _initiatorPrivateKey,
        localPublicKey: _initiatorPublicKey,
        // 3 bytes, not a Curve25519 key.
        remotePublicKey: 'AAAA',
        prologue: _prologue(),
      ),
      throwsA(invalidKey()),
    );
    expect(
      () => factory.createInitiator(
        localPrivateKey: _initiatorPrivateKey,
        // 3 bytes, not a Curve25519 key: rejected here before Rust can check
        // that it matches the private key.
        localPublicKey: 'AAAA',
        remotePublicKey: _responderPublicKey,
        prologue: _prologue(),
      ),
      throwsA(invalidKey()),
    );
    expect(opened, 0);
  });

  test('forwards complete and narrows the BigInt counters', () {
    final handle = _FakeHandle(ready: true, sent: BigInt.from(7), received: BigInt.from(9));
    final session = RustNoiseSession(handle);

    expect(session.complete, isTrue);
    expect(handle.calls, ['isReady']);
    expect(session.sendingCounter, 7);
    expect(session.receivingCounter, 9);
    expect(session.sendingCounter, isA<int>());
  });

  test('forwards the handshake payload and returns the decrypted peer payload', () {
    final handle = _FakeHandle()..handshakePayload = Uint8List.fromList(const [4, 5]);
    final session = RustNoiseSession(handle);

    expect(session.writeHandshake(), [1, 2, 3]);
    expect(session.writeHandshake(const [7]), [1, 2, 3]);
    expect(handle.handshakeWrites, [const <int>[], const [7]]);
    expect(session.readHandshake(const [1, 2, 3]), [4, 5]);
    expect(handle.reads.single, [1, 2, 3]);
  });

  test('destroy is idempotent and swallows only NOISE_DESTROYED', () {
    final handle = _FakeHandle()
      ..closeFailure = const NoiseSessionError('NOISE_DESTROYED', 'already closed');
    final session = RustNoiseSession(handle);

    session.destroy();
    handle.closeFailure = null;
    session.destroy();
    // The core is closed at most once per session, even when destroy is
    // called again after the first close reported NOISE_DESTROYED.
    expect(handle.closeCalls, 1);

    final failing = _FakeHandle()
      ..closeFailure = const NoiseSessionError('NOISE_HANDSHAKE_ORDER', 'out of order');
    expect(
      () => RustNoiseSession(failing).destroy(),
      throwsA(
        isA<NoiseSessionError>().having((error) => error.code, 'code', 'NOISE_HANDSHAKE_ORDER'),
      ),
    );
  });

  test('a failed operation is not hidden: later calls keep failing', () {
    final handle = _FakeHandle(ready: true)
      ..decryptFailure = const NoiseSessionError('NOISE_DECRYPT_FAILED', 'bad tag');
    final session = RustNoiseSession(handle);

    expect(
      () => session.decrypt(const [1]),
      throwsA(
        isA<NoiseSessionError>().having((error) => error.code, 'code', 'NOISE_DECRYPT_FAILED'),
      ),
    );
    expect(
      () => session.complete,
      throwsA(
        isA<NoiseSessionError>().having((error) => error.code, 'code', 'NOISE_DESTROYED'),
      ),
    );
    expect(
      () => session.encrypt(const [1]),
      throwsA(
        isA<NoiseSessionError>().having((error) => error.code, 'code', 'NOISE_DESTROYED'),
      ),
    );
  });

  test('maps every Rust failure value onto the Dart NoiseSessionError vocabulary', () {
    const expected = {
      rust_core.NoiseIkError.invalidKey: 'INVALID_KEY',
      rust_core.NoiseIkError.handshakeOrder: 'NOISE_HANDSHAKE_ORDER',
      rust_core.NoiseIkError.alreadyReady: 'NOISE_ALREADY_READY',
      rust_core.NoiseIkError.notReady: 'NOISE_NOT_READY',
      rust_core.NoiseIkError.destroyed: 'NOISE_DESTROYED',
      rust_core.NoiseIkError.authentication: 'NOISE_DECRYPT_FAILED',
      rust_core.NoiseIkError.messageInvalid: 'NOISE_MESSAGE_INVALID',
      rust_core.NoiseIkError.nonceExhausted: 'NOISE_NONCE_EXHAUSTED',
      rust_core.NoiseIkError.runtime: 'NOISE_RUNTIME',
    };

    for (final entry in expected.entries) {
      final mapped = noiseErrorFromRust(entry.key);
      expect(mapped.code, entry.value, reason: entry.key.name);
      expect(mapped.message, isNotEmpty, reason: entry.key.name);
    }
  });

  test('an unexpected failure retires the session, closes the core once and keeps its own stack', () {
    final failure = StateError('FRB panic outside the Noise vocabulary');
    final handle = _FakeHandle(ready: true)..decryptFailure = failure;
    final session = RustNoiseSession(handle);

    final caught = _captureSync(() => session.decrypt(const [1]));

    // The caller sees the error it hit, not a translation and not a teardown
    // error: same instance, same stack, still a StateError.
    expect(identical(caught.error, failure), isTrue);
    expect(caught.error, isA<StateError>());
    expect(caught.stack.toString(), contains('_FakeHandle.decrypt'));
    expect(handle.closeCalls, 1);

    // Every later call fails locally; the core is not touched again.
    for (final action in <void Function()>[
      () => session.complete,
      () => session.sendingCounter,
      () => session.receivingCounter,
      () => session.writeHandshake(),
      () => session.readHandshake(const [1]),
      () => session.encrypt(const [1]),
      () => session.decrypt(const [1]),
    ]) {
      expect(
        action,
        throwsA(isA<NoiseSessionError>().having((error) => error.code, 'code', 'NOISE_DESTROYED')),
      );
    }
    // Not one of those calls reached the core again.
    expect(handle.calls, isEmpty);
    expect(handle.closeCalls, 1);
  });

  test('an unexpected failure with a failing close still keeps the original error', () {
    final failure = ArgumentError('FRB panic while encrypting');
    final handle = _FakeHandle(ready: true)..encryptFailure = failure;
    handle.closeFailure = StateError('FRB panic while closing');
    final session = RustNoiseSession(handle);

    expect(
      () => session.encrypt(const [1]),
      throwsA(same(failure)),
    );
    expect(handle.closeCalls, 1);

    // The teardown failure is not surfaced again and does not un-retire.
    expect(
      () => session.encrypt(const [1]),
      throwsA(isA<NoiseSessionError>().having((error) => error.code, 'code', 'NOISE_DESTROYED')),
    );
    expect(handle.closeCalls, 1);
  });

  test('destroy stays idempotent after an unexpected failure retired the session', () {
    final handle = _FakeHandle(ready: true)..decryptFailure = StateError('FRB panic');
    final session = RustNoiseSession(handle);

    expect(() => session.decrypt(const [1]), throwsA(isA<StateError>()));
    session.destroy();
    session.destroy();

    expect(handle.closeCalls, 1);
  });

  test('a known NoiseSessionError keeps its exact mapping and does not retire locally', () {
    final handle = _FakeHandle(ready: true)
      ..decryptFailure = const NoiseSessionError('NOISE_DECRYPT_FAILED', 'bad tag');
    final session = RustNoiseSession(handle);

    expect(
      () => session.decrypt(const [1]),
      throwsA(isA<NoiseSessionError>().having((error) => error.code, 'code', 'NOISE_DECRYPT_FAILED')),
    );
    // The core owns that failure: no adapter-side close, no local retirement
    // beyond what the core reports.
    expect(handle.closeCalls, 0);
  });
}
