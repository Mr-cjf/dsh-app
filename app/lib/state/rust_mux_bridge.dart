/// Wires the generated `MuxReadyBridge` (Rust) into [RustMuxReadyState].
///
/// [RustCoreBootstrap.ensureInitialized] is asynchronous while bridge
/// construction is synchronous: [newMuxReadyState] awaits the bootstrap first,
/// then builds one bridge per mux.
library;

import 'package:dsh_client/dsh_client.dart';

import '../rust_core/rust_core_bootstrap.dart';
import '../src/rust/api/mux_ready_api.dart' as rust;
import 'rust_mux_ready_state.dart';

/// Adapts the FRB bridge to [RustMuxBridge], forwarding synchronously.
class FrbRustMuxBridge implements RustMuxBridge {
  FrbRustMuxBridge(this._inner);

  final rust.MuxReadyBridge _inner;

  @override
  BigInt commit(String clientId, String home) => _inner.commit(clientId: clientId, home: home);

  @override
  void clear() => _inner.clear();

  @override
  BigInt get lastNumber => _inner.lastNumber();
}

/// Builds a fresh bridge over the generated bindings.
///
/// One call, one bridge: each mux must own its ready ledger exclusively, since
/// a shared bridge lets one mux's clear drop the other's Rust current (see
/// [buildMuxReadyState]). Throws when the bindings cannot be constructed; the
/// caller awaits [RustCoreBootstrap.ensureInitialized] first and handles the
/// failure.
RustMuxBridge createRustMuxBridge() => FrbRustMuxBridge(rust.MuxReadyBridge());

/// Ready state for one new mux: Rust on a native core, Dart elsewhere.
///
/// Off a native platform this returns [DartMuxReadyState] by design. On a
/// native platform a failed [RustCoreBootstrap.ensureInitialized] or bridge
/// construction is rethrown unchanged: the caller's own error path decides
/// what to do, and no mux silently falls back to Dart.
///
/// [bootstrap] and [createBridge] are test seams; production callers use the
/// process-wide bootstrap and the generated bindings.
Future<MuxReadyState> newMuxReadyState({
  RustCoreBootstrap? bootstrap,
  RustMuxBridge Function()? createBridge,
}) async {
  final core = bootstrap ?? RustCoreBootstrap.instance;
  if (!core.nativeAvailable) return DartMuxReadyState();
  await core.ensureInitialized();
  final buildBridge = createBridge ?? createRustMuxBridge;
  return buildMuxReadyState(rustAvailable: true, bridge: buildBridge());
}
