import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform, kIsWeb;

import '../src/rust/frb_generated.dart';

/// The real FFI start, injectable so tests never touch the generated
/// singleton (`RustLib.instance`) or its mock.
typedef RustCoreInit = Future<void> Function();

/// Starts the flutter_rust_bridge core at most once per process, on the main
/// isolate.
///
/// flutter_rust_bridge 2.13.0 throws a [StateError] from a second
/// `RustLib.init()` (`entrypoint.dart:49-75`), and two concurrent calls can
/// both pass its guard. The Rust initializers run before that state is set, so
/// a partial failure cannot be retried safely, and the native callbacks are
/// process-wide. Hence this class does only four things: one shared future,
/// reuse after completion, a cached failure that reaches every caller as the
/// original error, and no FFI at all off Android. It never retries, never
/// calls `RustLib.resetState()`, and never swallows an error.
///
/// The guarantee is for the main isolate only; it is not shared with `compute`
/// or any other isolate.
class RustCoreBootstrap {
  RustCoreBootstrap({RustCoreInit? init, bool Function()? isAndroid})
    : _init = init ?? RustLib.init,
      _isAndroid = isAndroid ?? _onAndroidByDefault;

  /// The app's process-wide instance. Not wired into `main` yet.
  static final RustCoreBootstrap instance = RustCoreBootstrap();

  static bool _onAndroidByDefault() => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  final RustCoreInit _init;
  final bool Function() _isAndroid;

  /// The one start attempt. Kept after completion, including failure, so a
  /// later caller sees the same result or the same error.
  Future<void>? _started;

  /// Completes when the core is ready.
  ///
  /// Concurrent and later callers get the identical future. Off Android it
  /// completes without calling [_init]. If the start failed, awaiting throws
  /// that original error; the failure is not retried, so the caller must
  /// handle it.
  Future<void> ensureInitialized() => _started ??= _start();

  Future<void> _start() async {
    if (!_isAndroid()) return;
    await _init();
  }
}
