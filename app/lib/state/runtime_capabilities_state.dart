import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'connection_state.dart';
import 'hosts_state.dart';
import 'read_list_identity.dart';

/// Who an engine capability answer belongs to: the selected Host, the client
/// that owns the HTTP carrier, the identity that client is authorized under and
/// the mux generation that is ready right now.
///
/// Without this, a reconnect that keeps the same [DshClient] (only the mux is
/// re-established) or a Host switch that reuses the same API object would let
/// an answer from the previous engine authorize the new one. `bootId` describes
/// an engine instance but cannot tell us *which* connection we are now on, so it
/// is never used for this decision.
typedef RuntimeCapabilitiesOwner = ({
  HostRef host,
  DshClient client,
  ReadListIdentity? identity,
  MuxGeneration? generation,
});

/// The current owner, or null when no connection on the selected Host can be
/// asked. Watching [readListMuxProvider] keeps the ready generation live: a new
/// ready, or its loss, is a different engine to ask. Observation starts
/// nothing - it only listens to `mux.states`.
final runtimeCapabilitiesOwnerProvider = Provider.autoDispose<RuntimeCapabilitiesOwner?>((ref) {
  final host = ref.watch(activeHostProvider);
  final connection = readListConnection(ref.watch(activeConnectionProvider), host);
  final client = connection?.client;
  if (client == null || !client.canReadRuntimeCapabilities) return null;
  ref.watch(readListMuxProvider(client).select((mux) => mux.value?.generation));
  return (
    host: host,
    client: client,
    identity: ref.watch(readListIdentityProvider),
    generation: client.mux.generation,
  );
});

/// Read the engine's capabilities for the owner that is current when the
/// request starts. Null when there's no answer.
///
/// An HTTP-capable client whose mux is not ready yet still reads: the previous
/// answer stays visible while loading, so the chain keeps working across a
/// reconnect. The answer is re-read for the new engine once it is ready. A
/// late answer for an owner that has moved on is dropped rather than merged.
final runtimeCapabilitiesProvider = FutureProvider.autoDispose<RuntimeCapabilities?>((ref) async {
  final owner = ref.watch(runtimeCapabilitiesOwnerProvider);
  if (owner == null) return null;
  final client = owner.client;

  final RuntimeCapabilities? capabilities;
  try {
    capabilities = await client.readRuntimeCapabilities();
  } on Object {
    return null;
  }

  // The answer outlived this element (autoDispose): a disposed ref must not be
  // read, and nothing should be merged.
  if (!ref.mounted) return null;
  // The owner moved while the request was out. Compare the captured snapshot
  // with the owner now - identity, client or host may have changed.
  if (ref.read(runtimeCapabilitiesOwnerProvider) != owner) return null;
  // The ready generation can change before `mux.states` notifies us, so the
  // engine instance itself is checked directly. A stale answer must not cover
  // the new engine's (lack of) capabilities.
  if (!identical(client.mux.generation, owner.generation)) return null;
  return capabilities;
});

/// What an engine capability answer may authorize. Only the current owner with
/// a ready generation and a settled answer for it qualifies; while loading,
/// failed or still owning a previous generation the old value is not authority,
/// even though [runtimeCapabilitiesProvider] keeps showing it.
final runtimeCapabilitiesAuthorityProvider = Provider.autoDispose<RuntimeCapabilities?>((ref) {
  final owner = ref.watch(runtimeCapabilitiesOwnerProvider);
  if (owner == null || owner.generation == null) return null;
  final capabilities = ref.watch(runtimeCapabilitiesProvider);
  if (capabilities.isLoading || capabilities.hasError) return null;
  return capabilities.value;
});

/// The engine said it refuses market installs, so don't offer one to fail.
final marketInstallRefusedProvider = Provider.autoDispose<bool>(
  (ref) => ref.watch(runtimeCapabilitiesProvider).value?.plugins.marketInstall == RuntimeSupport.unsupported,
);
