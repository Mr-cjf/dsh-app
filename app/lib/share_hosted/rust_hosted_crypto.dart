// The hosted-link crypto as the app runs it: the Rust core on Android, the
// Dart implementation (`hosted_crypto.dart`) everywhere else.
//
// The blob format is unchanged: "DSG1" ‖ IV (12) ‖ AES-256-GCM(gzip(file), no
// AAD) incl. 16-byte tag. The core generates the IV; the 32-byte key is still
// `newHostedKey()` because the generated bridge exposes no `new_key`.
//
// The choice is made before the work starts (`RustCoreBootstrap.nativeAvailable`),
// the core is started once per process on the main isolate, and a failed start
// reaches the caller unchanged: there is no retry and no fallback to Dart. The
// core's async calls run its own thread, so they must not be wrapped in
// `compute`/`Isolate.run`; the Dart path keeps its large-file isolate.

import 'dart:isolate';
import 'dart:typed_data';

import '../rust_core/rust_core_bootstrap.dart';
import '../src/rust/api/hosted_share_api.dart' as rust;
import 'hosted_crypto.dart';

/// The generated `HostedShareFailure`, without the bridge type, so tests can
/// inject an outcome.
enum RustHostedCryptoFailure { format, authentication, runtime }

/// The generated `HostedShareOutput` as a record, so tests can inject one
/// without touching the bridge.
typedef RustHostedCryptoOutput = ({Uint8List? data, RustHostedCryptoFailure? failure});

/// One native seal (`hostedShareSeal`), injectable for tests.
typedef RustHostedCryptoSeal = Future<RustHostedCryptoOutput> Function({
  required List<int> file,
  required List<int> key,
});

/// One native open (`hostedShareOpen`), injectable for tests.
typedef RustHostedCryptoOpen = Future<RustHostedCryptoOutput> Function({
  required List<int> blob,
  required List<int> key,
});

Future<RustHostedCryptoOutput> _nativeSeal({required List<int> file, required List<int> key}) async {
  final out = await rust.hostedShareSeal(file: file, key: key);
  return (data: out.data, failure: _failureOf(out.failure));
}

Future<RustHostedCryptoOutput> _nativeOpen({required List<int> blob, required List<int> key}) async {
  final out = await rust.hostedShareOpen(blob: blob, key: key);
  return (data: out.data, failure: _failureOf(out.failure));
}

RustHostedCryptoFailure? _failureOf(rust.HostedShareFailure? failure) => switch (failure) {
  null => null,
  rust.HostedShareFailure.format => RustHostedCryptoFailure.format,
  rust.HostedShareFailure.authentication => RustHostedCryptoFailure.authentication,
  rust.HostedShareFailure.runtime => RustHostedCryptoFailure.runtime,
};

/// Seals and opens hosted-link blobs: the native core where it exists, the
/// Dart implementation otherwise. Only the native calls must stay on the main
/// isolate; the Dart path keeps its background isolate for large files.
class RustHostedCrypto {
  RustHostedCrypto({RustCoreBootstrap? bootstrap, RustHostedCryptoSeal? seal, RustHostedCryptoOpen? open})
    : _bootstrap = bootstrap ?? RustCoreBootstrap.instance,
      _seal = seal ?? _nativeSeal,
      _open = open ?? _nativeOpen;

  /// The app's process-wide instance. Off Android every call uses Dart.
  static final RustHostedCrypto instance = RustHostedCrypto();

  final RustCoreBootstrap _bootstrap;
  final RustHostedCryptoSeal _seal;
  final RustHostedCryptoOpen _open;

  /// Whether the native core will be used.
  bool get nativeAvailable => _bootstrap.nativeAvailable;

  /// The DSG1 blob for [file] under [key] (32 bytes), sealed with a fresh IV.
  Future<Uint8List> seal(Uint8List file, Uint8List key) async {
    if (!_bootstrap.nativeAvailable) {
      return file.length < hostedIsolateFrom ? sealHosted(file, key) : Isolate.run(() => sealHosted(file, key));
    }
    await _bootstrap.ensureInitialized();
    return _data(await _seal(file: file, key: key));
  }

  /// The file bytes inside [blob] (authenticate, then gunzip).
  Future<Uint8List> open(Uint8List blob, Uint8List key) async {
    if (!_bootstrap.nativeAvailable) {
      return blob.length < hostedIsolateFrom ? openHosted(blob, key) : Isolate.run(() => openHosted(blob, key));
    }
    await _bootstrap.ensureInitialized();
    return _data(await _open(blob: blob, key: key));
  }
}

Uint8List _data(RustHostedCryptoOutput out) {
  final data = out.data;
  if (data != null) {
    if (out.failure != null) throw StateError('hosted crypto returned both data and a failure');
    return data;
  }
  final failure = out.failure;
  if (failure == null) throw StateError('hosted crypto returned neither data nor a failure');
  final error = switch (failure) {
    RustHostedCryptoFailure.authentication => const HostedFormatException('key'),
    RustHostedCryptoFailure.format => const HostedFormatException('format'),
    RustHostedCryptoFailure.runtime => const HostedCryptoRuntimeException(),
  };
  throw error;
}
