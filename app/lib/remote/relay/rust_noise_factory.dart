// The App-side [NoiseSessionFactory] backed by the Rust Noise core
// (`app/rust/src/noise_ik.rs` via `app/rust/src/api/noise_ik_api.rs`).
//
// # Injection contract
//
// [SecureChannel] creates its session on a synchronous path (frame order must
// not pass through an await), so [RustNoiseSessionFactory.createInitiator]
// returns synchronously like [DartNoiseSessionFactory] does. The Rust start is
// asynchronous: the caller must `await
// RustCoreBootstrap.instance.ensureInitialized()` before connecting, exactly
// where the relay backend already does it for the Rust mux
// (`app/lib/remote/relay/dsh_remote_backend.dart:279`). This factory never
// awaits or blocks inside `createInitiator`; it only checks the synchronous
// FRB entrypoint flag (`RustLib.instance.initialized`).
//
// There is deliberately no Dart fallback. When `nativeAvailable` is false, or
// when the core has not been initialized, `createInitiator` throws
// [NoiseSessionError] with code `NOISE_UNAVAILABLE` instead of opening a
// [DartNoiseSessionFactory] session: a Dart-backed session behind a class
// named "Rust" would misreport which implementation actually protected the
// connection. Callers that want the Dart path on unsupported hosts pass
// `null`/`DartNoiseSessionFactory` themselves.
//
// The failure is a [NoiseSessionError] rather than a [StateError] because
// `NOISE_UNAVAILABLE` is part of the vocabulary the caller already presents.
// `SecureChannel.establish` also closes the transport when the factory throws
// anything else, but such an error keeps its own type and stack and is
// rethrown unchanged.
//
// # Differences from the Dart implementation
//
// * `localPublicKey` is decoded here and passed to Rust, which verifies that
//   it is the public key derived from `local_private_key` and otherwise
//   returns `InvalidKey`. That mirrors the Dart [NoiseIkSession] consistency
//   assertion (`packages/dsh_remote/lib/src/crypto/noise_ik.dart:321-326`);
//   the key never enters the hash, the prologue or the wire.
// * `writeHandshake` carries the caller's payload inside the handshake
//   message and `readHandshake` returns the peer payload Rust decrypted, the
//   same value the Dart implementation returns
//   (`packages/dsh_remote/lib/src/crypto/noise_ik.dart:394-430`, payload at
//   `:422`/`:425`). Both production handshake payloads are empty
//   (`createNoisePrologue` binds the connection instead).
//
// # Failure semantics
//
// A Rust protocol failure closes the session (state machine
// `Handshake -> Transport -> Closed`). The adapter translates those errors and
// keeps no state for them, so every later call still reaches the closed core
// and surfaces `NOISE_DESTROYED` instead of pretending the session is usable.
//
// A failure outside that vocabulary - an FRB panic or a Rust error that is not
// a `NoiseIkError` - cannot be attributed to one call, so the adapter marks the
// handle permanently terminal, tries to close the core once, and rethrows the
// original error and stack unchanged. Later calls fail locally with
// `NOISE_DESTROYED`; they never touch the core again.
//
// `close` is idempotent; [RustNoiseSession.destroy] swallows only
// `NOISE_DESTROYED` and never runs a second close.
//
// # Identity pinning
//
// Pinning is not implemented here and never enters the Rust core. The single
// source of truth remains `RemoteAccount._checkPin`
// (`packages/dsh_remote/lib/src/account/remote_account.dart:1626`); the
// `remotePublicKey` handed to this factory is the key that `_checkPin` already
// verified or freshly pinned.

import 'dart:convert';
import 'dart:typed_data';

import 'package:dsh_remote/dsh_remote.dart'
    show NoiseSession, NoiseSessionError, NoiseSessionFactory;

import '../../rust_core/rust_core_bootstrap.dart';
import '../../src/rust/api/noise_ik_api.dart' as rust;
import '../../src/rust/frb_generated.dart' show RustLib;
import '../../src/rust/noise_ik.dart' as rust_core;

/// Decodes one key string exactly like `fromBase64Url`
/// (`packages/dsh_remote/lib/src/util/bytes.dart:18-22`): base64url with or
/// without padding. That helper is package-private, so the App side mirrors the
/// algorithm instead of importing `dsh_remote/src/`.
Uint8List _decodeKey(String value, String label) {
  final Uint8List key;
  try {
    final pad = (4 - value.length % 4) % 4;
    if (pad == 3) throw const FormatException('invalid base64url length');
    key = base64Url.decode(value + ('=' * pad));
  } on FormatException {
    throw NoiseSessionError('INVALID_KEY', '$label is not base64url.');
  }
  if (key.length != 32) {
    throw NoiseSessionError('INVALID_KEY', '$label must be a 32-byte X25519 key.');
  }
  return key;
}

/// Maps the Rust core's fieldless [rust_core.NoiseIkError] onto the vocabulary
/// `SecureChannel` already handles. Public so the mapping can be asserted
/// without FFI; production calls go through [_FrbNoiseSessionHandle].
///
/// `authentication` is the conservative choice: Rust reports the same value
/// for a failed transport tag and for a peer static key that does not match
/// (`app/rust/src/noise_ik.rs:449-457`, `:632-653`), so it maps to
/// `NOISE_DECRYPT_FAILED` rather than claiming `PEER_IDENTITY_MISMATCH`
/// (which would show the "host key changed" message).
NoiseSessionError noiseErrorFromRust(rust_core.NoiseIkError error) => switch (error) {
  rust_core.NoiseIkError.invalidKey => const NoiseSessionError(
    'INVALID_KEY',
    'The Rust Noise core rejected the key material.',
  ),
  rust_core.NoiseIkError.handshakeOrder => const NoiseSessionError(
    'NOISE_HANDSHAKE_ORDER',
    'The Noise handshake message arrived out of order.',
  ),
  rust_core.NoiseIkError.alreadyReady => const NoiseSessionError(
    'NOISE_ALREADY_READY',
    'The Noise handshake is already complete.',
  ),
  rust_core.NoiseIkError.notReady => const NoiseSessionError(
    'NOISE_NOT_READY',
    'The Noise handshake is not complete.',
  ),
  rust_core.NoiseIkError.destroyed => const NoiseSessionError(
    'NOISE_DESTROYED',
    'The Noise session is closed.',
  ),
  rust_core.NoiseIkError.authentication => const NoiseSessionError(
    'NOISE_DECRYPT_FAILED',
    'The Noise message failed authentication.',
  ),
  rust_core.NoiseIkError.messageInvalid => const NoiseSessionError(
    'NOISE_MESSAGE_INVALID',
    'The Noise message is outside the accepted bounds.',
  ),
  rust_core.NoiseIkError.nonceExhausted => const NoiseSessionError(
    'NOISE_NONCE_EXHAUSTED',
    'The Noise nonce space is exhausted.',
  ),
  rust_core.NoiseIkError.runtime => const NoiseSessionError(
    'NOISE_RUNTIME',
    'The Rust Noise core failed internally.',
  ),
};

/// The part of the generated `rust.NoiseIkSession` this adapter drives.
///
/// Tests implement this without FFI; production uses [_FrbNoiseSessionHandle].
/// Implementations report failures as [NoiseSessionError] (already mapped).
abstract interface class RustNoiseSessionHandle {
  bool isReady();

  BigInt sendCounter();

  BigInt receiveCounter();

  Uint8List writeHandshake(List<int> payload);

  /// Returns the peer payload (`HandshakeRead.payload`), not the message as
  /// read: the Dart implementation returns the same value
  /// (`packages/dsh_remote/lib/src/crypto/noise_ik.dart:394-430`).
  Uint8List readHandshake(List<int> message);

  Uint8List encrypt(List<int> plaintext);

  Uint8List decrypt(List<int> ciphertext);

  void close();
}

/// Converts a Rust opener error and every later call into [NoiseSessionError].
class _FrbNoiseSessionHandle implements RustNoiseSessionHandle {
  _FrbNoiseSessionHandle(this._inner);

  final rust.NoiseIkSession _inner;

  static T _guard<T>(T Function() call) {
    try {
      return call();
    } on rust_core.NoiseIkError catch (error) {
      throw noiseErrorFromRust(error);
    }
  }

  @override
  bool isReady() => _guard(_inner.isReady);

  @override
  BigInt sendCounter() => _guard(_inner.sendCounter);

  @override
  BigInt receiveCounter() => _guard(_inner.receiveCounter);

  @override
  Uint8List writeHandshake(List<int> payload) => _guard(() => _inner.writeHandshake(payload: payload));

  @override
  Uint8List readHandshake(List<int> message) => _guard(() => _inner.readHandshake(message: message)).payload;

  @override
  Uint8List encrypt(List<int> plaintext) => _guard(() => _inner.encrypt(plaintext: plaintext));

  @override
  Uint8List decrypt(List<int> ciphertext) => _guard(() => _inner.decrypt(ciphertext: ciphertext));

  @override
  void close() => _guard(_inner.close);
}

/// Opens the Rust session; injected in tests so no FFI is touched.
typedef RustNoiseSessionOpener = RustNoiseSessionHandle Function({
  required List<int> localPrivateKey,
  required List<int> localPublicKey,
  required List<int> remotePublicKey,
  required List<int> prologue,
});

RustNoiseSessionHandle _openNativeSession({
  required List<int> localPrivateKey,
  required List<int> localPublicKey,
  required List<int> remotePublicKey,
  required List<int> prologue,
}) {
  try {
    return _FrbNoiseSessionHandle(
      rust.NoiseIkSession.createInitiator(
        localPrivateKey: localPrivateKey,
        localPublicKey: localPublicKey,
        remotePublicKey: remotePublicKey,
        prologue: prologue,
      ),
    );
  } on rust_core.NoiseIkError catch (error) {
    throw noiseErrorFromRust(error);
  }
}

bool _rustCoreInitialized() => RustLib.instance.initialized;

/// [NoiseSessionFactory] that drives the Rust Noise core.
///
/// Only usable on hosts where [RustCoreBootstrap.nativeAvailable] is true and
/// after `RustCoreBootstrap.instance.ensureInitialized()` has completed;
/// otherwise [createInitiator] throws [NoiseSessionError] (`NOISE_UNAVAILABLE`)
/// rather than falling back to Dart.
class RustNoiseSessionFactory implements NoiseSessionFactory {
  RustNoiseSessionFactory({
    RustCoreBootstrap? bootstrap,
    RustNoiseSessionOpener? opener,
    bool Function()? initialized,
  }) : _opener = opener ?? _openNativeSession,
       _native = (bootstrap ?? RustCoreBootstrap.instance).nativeAvailable,
       _initialized = initialized ?? _rustCoreInitialized;

  final RustNoiseSessionOpener _opener;
  final bool _native;
  final bool Function() _initialized;

  @override
  NoiseSession createInitiator({
    required String localPrivateKey,
    required String localPublicKey,
    required String remotePublicKey,
    required Uint8List prologue,
  }) {
    if (!_native) {
      throw const NoiseSessionError(
        'NOISE_UNAVAILABLE',
        'The Rust Noise core is not available on this host; '
        'use DartNoiseSessionFactory instead of RustNoiseSessionFactory.',
      );
    }
    if (!_initialized()) {
      throw const NoiseSessionError(
        'NOISE_UNAVAILABLE',
        'The Rust Noise core has not been initialized; '
        'await RustCoreBootstrap.instance.ensureInitialized() before connecting.',
      );
    }
    final handle = _opener(
      localPrivateKey: _decodeKey(localPrivateKey, 'local private key'),
      // Rust rejects a public key that is not the one derived from the private
      // key (`InvalidKey`), mirroring the Dart assertion (see the file header).
      localPublicKey: _decodeKey(localPublicKey, 'local public key'),
      remotePublicKey: _decodeKey(remotePublicKey, 'remote public key'),
      prologue: prologue,
    );
    return RustNoiseSession(handle);
  }
}

/// [NoiseSession] over a [RustNoiseSessionHandle].
///
/// A [NoiseSessionError] is the protocol talking: it passes through and the
/// core itself has already moved to `Closed`. Anything else (an FRB panic, a
/// binding failure) leaves the core's state unknown, so the session becomes
/// permanently terminal: the core is closed once, the original error keeps its
/// own type and stack, and every later call fails locally with
/// `NOISE_DESTROYED` without touching the core again.
class RustNoiseSession implements NoiseSession {
  RustNoiseSession(this._handle);

  final RustNoiseSessionHandle _handle;

  static const NoiseSessionError _terminalError = NoiseSessionError(
    'NOISE_DESTROYED',
    'The Noise session is closed.',
  );

  bool _terminal = false;
  bool _closeAttempted = false;

  T _call<T>(T Function() body) {
    if (_terminal) throw _terminalError;
    try {
      return body();
    } on NoiseSessionError {
      rethrow;
    } on Object catch (error, stack) {
      _retire();
      Error.throwWithStackTrace(error, stack);
    }
  }

  /// Marks the session unusable and tries to close the core once. A failing
  /// close cannot replace the error that retired the session.
  void _retire() {
    if (_terminal) return;
    _terminal = true;
    if (_closeAttempted) return;
    _closeAttempted = true;
    try {
      _handle.close();
    } on Object {
      // The caller sees the failure that retired the session, not this one.
    }
  }

  @override
  bool get complete => _call(_handle.isReady);

  @override
  int get sendingCounter => _narrowCounter(_call(_handle.sendCounter));

  @override
  int get receivingCounter => _narrowCounter(_call(_handle.receiveCounter));

  /// The optional payload keeps the [NoiseSession] signature; its default is
  /// empty, like the Dart implementation (`noise_ik.dart:361`).
  @override
  Uint8List writeHandshake([List<int> payload = const []]) => _call(() => _handle.writeHandshake(payload));

  /// Returns the peer payload Rust decrypted, not the message as read: the
  /// Dart implementation returns the same value (`noise_ik.dart:394-430`).
  @override
  Uint8List readHandshake(List<int> message) => _call(() => _handle.readHandshake(message));

  @override
  Uint8List encrypt(List<int> plaintext) => _call(() => _handle.encrypt(plaintext));

  @override
  Uint8List decrypt(List<int> ciphertext) => _call(() => _handle.decrypt(ciphertext));

  @override
  void destroy() {
    if (_closeAttempted) return;
    _closeAttempted = true;
    try {
      _handle.close();
    } on NoiseSessionError catch (error) {
      if (error.code != 'NOISE_DESTROYED') rethrow;
    }
  }

  /// Rust stores transport counters as `u64`; Noise nonces stay below 2^62, so
  /// the value always fits a Dart `int` on the VM.
  static int _narrowCounter(BigInt value) => value.toInt();
}
