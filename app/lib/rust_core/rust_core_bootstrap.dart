import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show ExternalLibrary;

import '../src/rust/frb_generated.dart';

/// The real FFI start, injectable so tests never touch the generated
/// singleton (`RustLib.instance`) or its mock.
typedef RustCoreInit = Future<void> Function();

/// Which native library the core loads, described without opening it so the
/// selection stays a pure, testable value on any host.
enum RustCoreNativeLibrary {
  /// `ExternalLibrary.open` on a shared object: the Android APK and the OHOS
  /// HAR both package the cdylib as `libdsh_core.so`.
  sharedObject('libdsh_core.so'),

  /// `ExternalLibrary.process`: iOS links the crate as a static archive into
  /// the app image (`rust_lib_dsh_core.podspec` `-force_load`), so there is no
  /// dylib or framework to open.
  process(null);

  const RustCoreNativeLibrary(this.sharedObjectPath);

  /// The file to open for [sharedObject], null for [process].
  final String? sharedObjectPath;

  /// Opens the library. Only the real start reaches this; tests check
  /// [rustCoreNativeLibraryFor] and never touch FFI.
  ExternalLibrary open() {
    final path = sharedObjectPath;
    return path == null
        ? ExternalLibrary.process(iKnowHowToUseIt: true)
        : ExternalLibrary.open(path);
  }
}

/// Which library this host would load, or null where the core must not be
/// loaded at all.
///
/// Pure: no FFI, so the whole table is testable on any host. Only
/// [rustCoreAvailableOn] decides whether it is reached. The iOS and OHOS
/// answers are prepared, unreachable until artifacts exist and the gate is
/// opened; turning one of them on is two edits (artifact first, then gate) and
/// this table already holds its half.
RustCoreNativeLibrary? rustCoreNativeLibraryFor({
  required bool isWeb,
  required String operatingSystem,
}) {
  if (isWeb) return null;
  switch (operatingSystem) {
    // flutter_rust_bridge 2.13.0's default loader already opens
    // `libdsh_core.so` here (`loader/_io.dart:60-62`: `lib$stem.so`, stem
    // `dsh_core`), so naming the file keeps Android on the same library
    // without depending on the generated stem.
    case 'android':
    case 'ohos':
      return RustCoreNativeLibrary.sharedObject;
    // Prepared, unreachable until artifacts exist and the gate is opened.
    case 'ios':
      return RustCoreNativeLibrary.process;
    default:
      return null;
  }
}

/// Whether the core can be loaded on this host at all: a real Android OS and
/// not web.
///
/// Only Android ships the `dsh_core` library today. iOS, OHOS and desktop have
/// no library in the build, so they must not try; when one of them gains one,
/// widen this check (and its platform package) here. `defaultTargetPlatform` is
/// deliberately not consulted: flutter_test reports Android on every host, so
/// a desktop test run would load the library.
///
/// Order: the artifact comes first, this gate second. Opening the gate before
/// the library is in the build sends the app down the Rust path on a device
/// where loading fails; [rustCoreNativeLibraryFor] already holds the loader
/// for that later step.
bool rustCoreAvailableOn({required bool isWeb, required String operatingSystem}) =>
    !isWeb && operatingSystem == 'android';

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
/// calls `RustLib.resetState()`, never swallows an error, and never falls back
/// to a Dart path when the native start fails.
///
/// The guarantee is for the main isolate only. A `compute` worker has its own
/// statics, so it must neither start the core nor call it: whoever needs the
/// core awaits [ensureInitialized] on the main isolate first, then makes the
/// FRB calls there.
class RustCoreBootstrap {
  RustCoreBootstrap({RustCoreInit? init, bool Function()? nativeAvailable})
    : _init = init ?? _initHere,
      _nativeAvailable = nativeAvailable ?? _nativeAvailableByDefault;

  /// The app's process-wide instance. Not wired into `main` yet.
  static final RustCoreBootstrap instance = RustCoreBootstrap();

  static bool _nativeAvailableByDefault() =>
      rustCoreAvailableOn(isWeb: kIsWeb, operatingSystem: Platform.operatingSystem);

  /// The real start: open the library [rustCoreNativeLibraryFor] names for
  /// this host. Null keeps flutter_rust_bridge's default loader, which on
  /// Android opens the same `libdsh_core.so`.
  static Future<void> _initHere() => RustLib.init(
    externalLibrary: rustCoreNativeLibraryFor(
      isWeb: kIsWeb,
      operatingSystem: Platform.operatingSystem,
    )?.open(),
  );

  final RustCoreInit _init;
  final bool Function() _nativeAvailable;

  /// Whether this platform loads the core at all. It does not change during a
  /// run, so a caller that can also do the work in Dart (share decode, backups)
  /// checks this before choosing the core path.
  bool get nativeAvailable => _nativeAvailable();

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
    if (!nativeAvailable) return;
    await _init();
  }
}
