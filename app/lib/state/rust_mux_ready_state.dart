/// Rust-backed [MuxReadyState]: the accepted-ready count and its history live
/// in the Rust core, the live [MuxGeneration] object identity in Dart.
///
/// Ownership is split on purpose:
/// * the count and its history are owned by the Rust core, and
/// * the **identity of the current [MuxGeneration] object is owned by Dart**.
///
/// It cannot be otherwise: the mux's provenance check compares generations by
/// `identical(mux.generation, generation)`
/// (`packages/dsh_client/lib/src/mux.dart:72`), which is a Dart heap identity
/// with no cross-language equivalent. Do not try to "let Rust own identity
/// too" by turning the ready gate at
/// `packages/dsh_client/lib/src/mux.dart:428` into an FFI query.
///
/// The mux commits and clears synchronously from its `$events` frame handler,
/// so every member here is synchronous. Any async setup the Rust side needs
/// must be awaited by the caller — the `connectHost` entry point — before a
/// mux is built with this state.
///
/// This file intentionally does not import the generated bindings
/// (`lib/src/rust/**`): they are not registered yet. A wiring package supplies
/// a [RustMuxBridge] over those bindings; until then [buildMuxReadyState]
/// keeps the mux on [DartMuxReadyState].
library;

import 'package:dsh_client/dsh_client.dart';

/// The narrow slice of the Rust ready store [RustMuxReadyState] needs.
///
/// Every method must be synchronous: the mux calls them inline while handling
/// the `$events` ready frame (`packages/dsh_client/lib/src/mux.dart:437`).
///
/// Generation numbers are Rust `u64`, which maps to Dart [BigInt]: the FRB
/// codegen config (`app/flutter_rust_bridge.yaml`) does not enable large-int
/// conversion (same note as `app/rust/src/api/noise_ik_api.rs:34-37`).
/// [RustMuxReadyState] converts them once with `toInt()`.
abstract interface class RustMuxBridge {
  /// Commits one accepted ready and returns its generation number: monotonic,
  /// starting at 1, and retained across [clear].
  BigInt commit(String clientId, String home);

  /// Clears the live generation after loss or close; the count is retained.
  void clear();

  /// Number of the last accepted ready on this mux, 0 before its first.
  BigInt get lastNumber;
}

/// [MuxReadyState] whose accepted-ready count is owned by the Rust core.
///
/// [commit] asks the bridge for the next number, converts it once with
/// `toInt()`, and caches the [MuxGeneration] it builds; [current] returns that
/// exact instance. The mux's provenance check compares generations by identity
/// (`identical(mux.generation, generation)` in
/// `packages/dsh_client/lib/src/mux.dart:72`), so each [commit] creates one
/// instance and never reuses a previous one. No Dart-side counter is kept;
/// [lastReadyGenerationNumber] reads [RustMuxBridge.lastNumber].
///
/// [clear] drops the Dart instance *before* clearing Rust. Should the bridge
/// call fail, the worst case is "Dart cleared, Rust still holds a stale
/// current", which the next [commit] replaces — at worst a skipped generation
/// number, never a hung connection. The opposite order would leave "Rust
/// cleared, Dart still current", and the ready gate at
/// `packages/dsh_client/lib/src/mux.dart:428` would read the next connection as
/// already ready: it never commits, and `ready()` stays pending forever.
class RustMuxReadyState implements MuxReadyState {
  RustMuxReadyState(this._bridge);

  final RustMuxBridge _bridge;
  MuxGeneration? _current;

  @override
  int get lastReadyGenerationNumber => _bridge.lastNumber.toInt();

  @override
  MuxGeneration? get current => _current;

  @override
  MuxGeneration commit(String clientId, String home) {
    final generation = MuxGeneration(_bridge.commit(clientId, home).toInt(), clientId, home);
    _current = generation;
    return generation;
  }

  @override
  void clear() {
    _current = null;
    _bridge.clear();
  }
}

/// Picks the ready-state implementation for one mux.
///
/// [bridge] is an already-built instance (the caller awaits its async Rust
/// setup first), and **each mux must own its bridge exclusively**. Sharing one
/// bridge across muxes makes one mux's [RustMuxReadyState.clear] drop the
/// other's Rust current; the other mux's next ready is then swallowed by the
/// `_readyState.current == null` gate at
/// `packages/dsh_client/lib/src/mux.dart:428` and its `ready()` hangs forever.
///
/// Each mux keeps the implementation it was built with: this runs once at
/// `connectHost` time and is never switched while the mux lives. A false
/// [rustAvailable] or a null [bridge] falls back to [DartMuxReadyState], so a
/// missing or not-yet-initialized Rust core never blocks a connection.
MuxReadyState buildMuxReadyState({
  required bool rustAvailable,
  RustMuxBridge? bridge,
}) {
  if (rustAvailable && bridge != null) return RustMuxReadyState(bridge);
  return DartMuxReadyState();
}
