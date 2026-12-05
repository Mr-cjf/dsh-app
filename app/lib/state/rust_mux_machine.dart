/// Wires the generated `MuxMachineBridge` (Rust) into [MuxMachine].
///
/// The Rust kernel owns the protocol state; this adapter only translates the
/// two sealed hierarchies and forwards synchronously. Everything here runs on
/// the caller's isolate and never awaits.
///
/// Translation rules:
/// * `MuxInput` → `ApiMuxInput` and `ApiMuxAction` → `MuxAction` are exhaustive
///   switches. Both hierarchies are `sealed`, so a new variant is a compile
///   error rather than a silent fallthrough.
/// * Every `u64` field crosses as [BigInt]; ids narrow back with range checks so
///   a broken bridge cannot silently truncate them.
/// * Network actions have no ticket field in the generated bindings. The kernel
///   defines their ticket as the effect token (`CoreMuxAction::ticket` in
///   `app/rust/src/mux_kernel.rs`), so [OpenLink.ticket] and the seven other
///   network tickets are filled from `effect`. The two local projections carry
///   their own ticket field.
/// * `ApiMuxAction.publishHostEvent` has an optional `generation`. The Dart
///   contract has no field for it and the shell only publishes the receipt, so
///   it is dropped here (see the report: `MuxObjectRef` is the only payload).
library;

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge.dart' show Uint64List;

import '../rust_core/rust_core_bootstrap.dart';
import '../src/rust/api/mux_machine_api.dart' as rust;

/// The slice of the generated `MuxMachineBridge` this adapter needs.
///
/// Keeping it narrow lets tests drive [RustMuxMachine] with a plain Dart object:
/// importing the generated bindings does not start the native library, but
/// constructing the real bridge would.
abstract interface class MuxMachineBridgeApi {
  /// Pushes one input through the kernel and returns its ordered actions.
  rust.ApiMuxTurn step({required rust.ApiMuxInput input});

  /// Releases the kernel state. Repeated calls must stay harmless.
  void dispose();
}

/// Adapts the FRB bridge to [MuxMachineBridgeApi], forwarding synchronously.
class FrbMuxMachineBridge implements MuxMachineBridgeApi {
  FrbMuxMachineBridge(this._inner);

  final rust.MuxMachineBridge _inner;

  @override
  rust.ApiMuxTurn step({required rust.ApiMuxInput input}) => _inner.step(input: input);

  @override
  void dispose() => _inner.dispose();
}

/// The bridge rejected a call (`ApiMuxBridgeError`).
///
/// Any other exception (an FRB `PanicException`, a [StateError] from a range
/// check) propagates unchanged; this type never wraps those.
final class RustMuxMachineException implements Exception {
  const RustMuxMachineException(this.error);

  /// The stable, enumerable bridge failure.
  final rust.ApiMuxBridgeError error;

  @override
  String toString() => 'RustMuxMachineException(${error.name})';
}

/// [MuxMachine] backed by the Rust kernel.
class RustMuxMachine implements MuxMachine {
  /// Builds the real bridge unless [bridge] is injected (tests only).
  RustMuxMachine(MuxMachineConfig config, {MuxMachineBridgeApi? bridge})
    : _bridge = bridge ?? _openBridge(config);

  final MuxMachineBridgeApi _bridge;
  bool _disposed = false;

  @override
  MuxTurn step(MuxInput input) {
    if (_disposed) throw const RustMuxMachineException(rust.ApiMuxBridgeError.disposed);
    final rust.ApiMuxTurn turn;
    try {
      turn = _bridge.step(input: _inputToApi(input));
    } on rust.ApiMuxBridgeError catch (error) {
      throw RustMuxMachineException(error);
    }
    final rust.ApiMuxRejection? rejection = turn.rejection;
    return MuxTurn(
      <MuxAction>[for (final action in turn.actions) _actionFromApi(action)],
      rejection: rejection == null ? null : _rejectionFromApi(rejection),
      claim: turn.claim,
    );
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _bridge.dispose();
  }

  static MuxMachineBridgeApi _openBridge(MuxMachineConfig config) {
    try {
      return FrbMuxMachineBridge(rust.MuxMachineBridge(config: _configToApi(config)));
    } on rust.ApiMuxBridgeError catch (error) {
      throw RustMuxMachineException(error);
    }
  }
}

/// Builds a native [MuxMachineFactory], or `null` when this platform has no core.
///
/// A `null` result means "no native core here": the caller falls back to its own
/// machine. A failed [RustCoreBootstrap.ensureInitialized] is rethrown unchanged,
/// matching the SSH/Noise wiring: a platform that should have the core never
/// silently degrades.
Future<MuxMachineFactory?> newRustMuxMachineFactory({RustCoreBootstrap? bootstrap}) async {
  final core = bootstrap ?? RustCoreBootstrap.instance;
  if (!core.nativeAvailable) return null;
  await core.ensureInitialized();
  return (MuxMachineConfig config) => RustMuxMachine(config);
}

// ---------------------------------------------------------------------------
// ids and config
// ---------------------------------------------------------------------------

/// Largest value representable as a `u64`, the kernel's id width.
final BigInt _maxUint64 = (BigInt.one << 64) - BigInt.one;

/// Widens a Dart-side id to the kernel's `u64`.
BigInt _bigId(int value) => BigInt.from(value);

/// Narrows a kernel `u64` to a Dart [int], refusing anything that would not fit.
///
/// On the VM every `u64` id the kernel emits fits, but on the web `int` is only
/// 53-bit exact, so a silent `toInt()` would corrupt an id rather than fail.
int _intId(BigInt value) {
  if (!value.isValidInt) {
    throw StateError('id $value does not fit in a Dart int');
  }
  return value.toInt();
}

/// Object-table ids shared with the kernel: [MuxObjectRef] wraps an [int], so a
/// negative one is the only reachable invalid value, but the full `u64` bound is
/// checked so the contract holds if the width ever changes.
BigInt _refId(MuxObjectRef ref) {
  final int value = ref.value;
  final BigInt id = BigInt.from(value);
  if (id.isNegative || id > _maxUint64) {
    throw StateError('object reference id $value is outside the u64 range');
  }
  return id;
}

rust.ApiMuxConfig _configToApi(MuxMachineConfig config) => rust.ApiMuxConfig(
  readyTimeoutMicros: _bigId(config.readyTimeoutMicros),
  pingIntervalMicros: _bigId(config.pingIntervalMicros),
  retryCapsMicros: Uint64List.fromList(config.retryCapsMicros),
  autoReconnect: config.autoReconnect,
  supportsUplink: config.supportsUplink,
);

// ---------------------------------------------------------------------------
// MuxInput -> ApiMuxInput
// ---------------------------------------------------------------------------

rust.ApiMuxInput _inputToApi(MuxInput input) => switch (input) {
  ReadyRequested(:final nowMicros, :final waiter, :final timeoutMicros) => rust.ApiMuxInput.readyRequested(
    nowMicros: _bigId(nowMicros),
    waiter: _bigId(waiter.value),
    timeoutMicros: timeoutMicros == null ? null : _bigId(timeoutMicros),
  ),
  WaiterTimedOut(:final nowMicros, :final waiter) => rust.ApiMuxInput.waiterTimedOut(
    nowMicros: _bigId(nowMicros),
    waiter: _bigId(waiter.value),
  ),
  ReconnectRequested(:final nowMicros) => rust.ApiMuxInput.reconnectRequested(nowMicros: _bigId(nowMicros)),
  CloseRequested(:final nowMicros) => rust.ApiMuxInput.closeRequested(nowMicros: _bigId(nowMicros)),
  OpenStreamRequested(:final nowMicros, :final stream, :final endpoint, :final payload) =>
    rust.ApiMuxInput.openStreamRequested(
      nowMicros: _bigId(nowMicros),
      stream: stream.value,
      endpoint: endpoint,
      payload: _refId(payload),
    ),
  SendItemRequested(:final nowMicros, :final stream, :final value) => rust.ApiMuxInput.sendItemRequested(
    nowMicros: _bigId(nowMicros),
    stream: stream.value,
    value: _refId(value),
  ),
  EndUplinkRequested(:final nowMicros, :final stream) => rust.ApiMuxInput.endUplinkRequested(
    nowMicros: _bigId(nowMicros),
    stream: stream.value,
  ),
  CancelStreamRequested(:final nowMicros, :final stream) => rust.ApiMuxInput.cancelStreamRequested(
    nowMicros: _bigId(nowMicros),
    stream: stream.value,
  ),
  LinkOpened(:final nowMicros, :final attempt, :final link) => rust.ApiMuxInput.linkOpened(
    nowMicros: _bigId(nowMicros),
    attempt: _bigId(attempt.value),
    link: _bigId(link.value),
  ),
  LinkOpenFailed(:final nowMicros, :final attempt, :final failure) => rust.ApiMuxInput.linkOpenFailed(
    nowMicros: _bigId(nowMicros),
    attempt: _bigId(attempt.value),
    failure: _errorToApi(failure),
  ),
  LinkStarted(:final nowMicros, :final link, :final eventsStreamId) => rust.ApiMuxInput.linkStarted(
    nowMicros: _bigId(nowMicros),
    link: _bigId(link.value),
    eventsStream: eventsStreamId.value,
  ),
  FrameReceived(:final nowMicros, :final link, :final stream, :final frame) => rust.ApiMuxInput.frameReceived(
    nowMicros: _bigId(nowMicros),
    link: _bigId(link.value),
    stream: stream.value,
    frame: _frameToApi(frame),
  ),
  LinkLost(:final nowMicros, :final link, :final failure) => rust.ApiMuxInput.linkLost(
    nowMicros: _bigId(nowMicros),
    link: _bigId(link.value),
    failure: _errorToApi(failure),
  ),
  TimerFired(:final nowMicros, :final timer) => rust.ApiMuxInput.timerFired(
    nowMicros: _bigId(nowMicros),
    timer: _bigId(timer.value),
  ),
  JitterSampled(:final nowMicros, :final jitter, :final sample) => rust.ApiMuxInput.jitterSampled(
    nowMicros: _bigId(nowMicros),
    jitter: _bigId(jitter.value),
    sample: sample,
  ),
  IoOutcome(:final nowMicros, :final effect, :final status, :final failure) => rust.ApiMuxInput.ioOutcome(
    nowMicros: _bigId(nowMicros),
    effect: _bigId(effect.value),
    status: _ioStatusToApi(status),
    failure: failure == null ? null : _errorToApi(failure),
  ),
  ResolvePendingRequest(:final nowMicros, :final requestId, :final cancelledEvent) =>
    rust.ApiMuxInput.resolvePendingRequest(
      nowMicros: _bigId(nowMicros),
      requestId: requestId.value,
      cancelledEvent: _refId(cancelledEvent),
    ),
  ClaimAction(:final nowMicros, :final ticket) => rust.ApiMuxInput.claimAction(
    nowMicros: _bigId(nowMicros),
    ticket: _bigId(ticket),
  ),
  ActionDone(:final nowMicros, :final ticket) => rust.ApiMuxInput.actionDone(
    nowMicros: _bigId(nowMicros),
    ticket: _bigId(ticket),
  ),
};

// ---------------------------------------------------------------------------
// ApiMuxAction -> MuxAction
// ---------------------------------------------------------------------------

MuxAction _actionFromApi(rust.ApiMuxAction action) => switch (action) {
  rust.ApiMuxAction_PublishState(:final field0) => PublishState(_stateFromApi(field0)),
  rust.ApiMuxAction_CommitGeneration(:final field0) => CommitGeneration(_generationFromApi(field0)),
  rust.ApiMuxAction_RevokeGeneration(:final field0) => RevokeGeneration(field0),
  rust.ApiMuxAction_CompleteWaiter(:final waiter, :final generation) => CompleteWaiter(
    waiter: MuxWaiterId(_intId(waiter)),
    generation: _generationFromApi(generation),
  ),
  rust.ApiMuxAction_FailWaiter(:final waiter, :final error) => FailWaiter(
    waiter: MuxWaiterId(_intId(waiter)),
    error: _errorFromApi(error),
  ),
  rust.ApiMuxAction_OpenLink(:final attempt, :final link, :final effect) => OpenLink(
    attempt: MuxAttemptToken(_intId(attempt)),
    link: MuxLinkToken(_intId(link)),
    effect: MuxEffectToken(_intId(effect)),
    ticket: _intId(effect),
  ),
  rust.ApiMuxAction_StartLink(:final link, :final effect) => StartLink(
    link: MuxLinkToken(_intId(link)),
    effect: MuxEffectToken(_intId(effect)),
    ticket: _intId(effect),
  ),
  rust.ApiMuxAction_OpenEvents(:final link, :final stream, :final effect) => OpenEvents(
    link: MuxLinkToken(_intId(link)),
    stream: MuxStreamId(stream),
    effect: MuxEffectToken(_intId(effect)),
    ticket: _intId(effect),
  ),
  rust.ApiMuxAction_CloseLink(:final link, :final effect, :final code, :final reason) => CloseLink(
    link: MuxLinkToken(_intId(link)),
    effect: MuxEffectToken(_intId(effect)),
    code: code,
    reason: reason,
    ticket: _intId(effect),
  ),
  rust.ApiMuxAction_OpenStream(:final link, :final stream, :final endpoint, :final payload, :final effect) =>
    OpenStream(
      link: MuxLinkToken(_intId(link)),
      stream: MuxStreamId(stream),
      endpoint: endpoint,
      payload: MuxObjectRef(_intId(payload)),
      effect: MuxEffectToken(_intId(effect)),
      ticket: _intId(effect),
    ),
  rust.ApiMuxAction_SendItem(:final link, :final stream, :final value, :final effect) => SendItem(
    link: MuxLinkToken(_intId(link)),
    stream: MuxStreamId(stream),
    value: MuxObjectRef(_intId(value)),
    effect: MuxEffectToken(_intId(effect)),
    ticket: _intId(effect),
  ),
  rust.ApiMuxAction_EndUplink(:final link, :final stream, :final effect) => EndUplink(
    link: MuxLinkToken(_intId(link)),
    stream: MuxStreamId(stream),
    effect: MuxEffectToken(_intId(effect)),
    ticket: _intId(effect),
  ),
  rust.ApiMuxAction_CancelStream(:final link, :final stream, :final effect) => CancelStream(
    link: MuxLinkToken(_intId(link)),
    stream: MuxStreamId(stream),
    effect: MuxEffectToken(_intId(effect)),
    ticket: _intId(effect),
  ),
  rust.ApiMuxAction_DeliverItem(:final stream, :final value) => DeliverItem(
    stream: MuxStreamId(stream),
    value: _payloadFromApi(value),
  ),
  rust.ApiMuxAction_FinishStream(:final field0) => FinishStream(MuxStreamId(field0)),
  rust.ApiMuxAction_FailStream(:final stream, :final error) => FailStream(
    stream: MuxStreamId(stream),
    error: _errorFromApi(error),
  ),
  rust.ApiMuxAction_SampleJitter(:final field0) => SampleJitter(MuxJitterToken(_intId(field0))),
  rust.ApiMuxAction_ArmTimer(:final timer, :final deadlineMicros, :final purpose) => ArmTimer(
    timer: MuxTimerToken(_intId(timer)),
    deadlineMicros: _intId(deadlineMicros),
    purpose: _timerPurposeFromApi(purpose),
  ),
  rust.ApiMuxAction_CancelTimer(:final field0) => CancelTimer(MuxTimerToken(_intId(field0))),
  rust.ApiMuxAction_PublishGeneration(:final info, :final ticket) => PublishGeneration(
    _generationFromApi(info),
    ticket: _intId(ticket),
  ),
  rust.ApiMuxAction_PublishHostEvent(:final event, :final ticket) => PublishHostEvent(
    MuxObjectRef(_intId(event)),
    ticket: _intId(ticket),
  ),
  rust.ApiMuxAction_ReleaseObjects(:final field0) => ReleaseObjects(<MuxObjectRef>[
    for (final id in field0) MuxObjectRef(_intId(id)),
  ]),
};

// ---------------------------------------------------------------------------
// enums
// ---------------------------------------------------------------------------

MuxRejection _rejectionFromApi(rust.ApiMuxRejection rejection) => switch (rejection) {
  rust.ApiMuxRejection.muxClosed => MuxRejection.muxClosed,
  rust.ApiMuxRejection.streamClosed => MuxRejection.streamClosed,
  rust.ApiMuxRejection.unsupportedUplink => MuxRejection.unsupportedUplink,
};

MuxConnectionState _stateFromApi(rust.ApiMuxConnectionState state) => switch (state) {
  rust.ApiMuxConnectionState.idle => MuxConnectionState.idle,
  rust.ApiMuxConnectionState.connecting => MuxConnectionState.connecting,
  rust.ApiMuxConnectionState.connected => MuxConnectionState.connected,
  rust.ApiMuxConnectionState.reconnecting => MuxConnectionState.reconnecting,
  rust.ApiMuxConnectionState.unauthorized => MuxConnectionState.unauthorized,
  rust.ApiMuxConnectionState.closed => MuxConnectionState.closed,
};

MuxTimerPurpose _timerPurposeFromApi(rust.ApiMuxTimerPurpose purpose) => switch (purpose) {
  rust.ApiMuxTimerPurpose.readyTimeout => MuxTimerPurpose.readyTimeout,
  rust.ApiMuxTimerPurpose.retryBackoff => MuxTimerPurpose.retryBackoff,
  rust.ApiMuxTimerPurpose.waiterTimeout => MuxTimerPurpose.waiterTimeout,
};

rust.ApiMuxIoStatus _ioStatusToApi(MuxIoStatus status) => switch (status) {
  MuxIoStatus.ok => rust.ApiMuxIoStatus.ok,
  MuxIoStatus.failed => rust.ApiMuxIoStatus.failed,
};

rust.ApiMuxErrorKind _errorKindToApi(MuxErrorKind kind) => switch (kind) {
  MuxErrorKind.closed => rust.ApiMuxErrorKind.closed,
  MuxErrorKind.transport => rust.ApiMuxErrorKind.transport,
  MuxErrorKind.protocol => rust.ApiMuxErrorKind.protocol,
  MuxErrorKind.carrierLost => rust.ApiMuxErrorKind.carrierLost,
  MuxErrorKind.remote => rust.ApiMuxErrorKind.remote,
  MuxErrorKind.http => rust.ApiMuxErrorKind.http,
  MuxErrorKind.refused => rust.ApiMuxErrorKind.refused,
  MuxErrorKind.unknown => rust.ApiMuxErrorKind.unknown,
};

MuxErrorKind _errorKindFromApi(rust.ApiMuxErrorKind kind) => switch (kind) {
  rust.ApiMuxErrorKind.closed => MuxErrorKind.closed,
  rust.ApiMuxErrorKind.transport => MuxErrorKind.transport,
  rust.ApiMuxErrorKind.protocol => MuxErrorKind.protocol,
  rust.ApiMuxErrorKind.carrierLost => MuxErrorKind.carrierLost,
  rust.ApiMuxErrorKind.remote => MuxErrorKind.remote,
  rust.ApiMuxErrorKind.http => MuxErrorKind.http,
  rust.ApiMuxErrorKind.refused => MuxErrorKind.refused,
  rust.ApiMuxErrorKind.unknown => MuxErrorKind.unknown,
};

rust.ApiMuxHostEventKind _hostEventKindToApi(MuxHostEventKind kind) => switch (kind) {
  MuxHostEventKind.ready => rust.ApiMuxHostEventKind.ready,
  MuxHostEventKind.approvalRequest => rust.ApiMuxHostEventKind.approvalRequest,
  MuxHostEventKind.userQuestionRequest => rust.ApiMuxHostEventKind.userQuestionRequest,
  MuxHostEventKind.requestCancelled => rust.ApiMuxHostEventKind.requestCancelled,
  MuxHostEventKind.pendingUnknown => rust.ApiMuxHostEventKind.pendingUnknown,
  MuxHostEventKind.other => rust.ApiMuxHostEventKind.other,
};

// ---------------------------------------------------------------------------
// payloads, errors, frames
// ---------------------------------------------------------------------------

rust.ApiMuxPayload _payloadToApi(MuxPayload payload) => switch (payload) {
  MuxPayloadAbsent() => rust.ApiMuxPayload.absent(),
  MuxPayloadRef(:final ref) => rust.ApiMuxPayload.ref(_refId(ref)),
};

MuxPayload _payloadFromApi(rust.ApiMuxPayload payload) => switch (payload) {
  rust.ApiMuxPayload_Absent() => MuxPayload.absent,
  rust.ApiMuxPayload_Ref(:final field0) => MuxPayloadRef(MuxObjectRef(_intId(field0))),
};

rust.ApiMuxError _errorToApi(MuxError error) => rust.ApiMuxError(
  kind: _errorKindToApi(error.kind),
  message: error.message,
  code: error.code,
  httpStatus: error.httpStatus,
  details: _payloadToApi(error.details),
  cause: _payloadToApi(error.cause),
);

MuxError _errorFromApi(rust.ApiMuxError error) => MuxError(
  kind: _errorKindFromApi(error.kind),
  message: error.message,
  code: error.code,
  httpStatus: error.httpStatus,
  details: _payloadFromApi(error.details),
  cause: _payloadFromApi(error.cause),
);

MuxGenerationInfo _generationFromApi(rust.ApiMuxGenerationInfo info) =>
    MuxGenerationInfo(number: info.number, clientId: info.clientId, home: info.home);

rust.ApiMuxFrame _frameToApi(MuxFrame frame) => switch (frame) {
  MuxItemFrame(:final value) => rust.ApiMuxFrame.item(_payloadToApi(value)),
  MuxEndFrame() => rust.ApiMuxFrame.end(),
  MuxErrorFrame(:final error) => rust.ApiMuxFrame.error(_errorToApi(error)),
  MuxHostFrame(:final event) => rust.ApiMuxFrame.host(_hostEventToApi(event)),
};

rust.ApiMuxHostEvent _hostEventToApi(MuxHostEvent event) {
  final MuxReadyInfo? ready = event.ready;
  return rust.ApiMuxHostEvent(
    eventRef: _refId(event.eventRef),
    kind: _hostEventKindToApi(event.kind),
    requestId: event.requestId?.value,
    ready: ready == null ? null : rust.ApiMuxReadyInfo(clientId: ready.clientId, home: ready.home),
  );
}
