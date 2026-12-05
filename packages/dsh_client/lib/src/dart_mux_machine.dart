/// Reference [MuxMachine]: the pre-split `DshMux` state algorithm expressed as
/// a pure synchronous step function.
///
/// This machine never touches the network, timers, randomness or futures. The
/// shell supplies every observation ([MuxInput]) and executes every action
/// ([MuxAction]) in order, exactly as the frozen contract in `mux_machine.dart`
/// requires. A later Rust core must produce the same turns for the same inputs.
library;

import 'mux_machine.dart';

/// One logical uplink op still queued in a pending stream.
sealed class _UplinkOp {
  const _UplinkOp();
}

final class _UplinkItem extends _UplinkOp {
  const _UplinkItem(this.ref);
  final MuxObjectRef ref;
}

final class _UplinkEnd extends _UplinkOp {
  const _UplinkEnd();
}

enum _StreamPhase { pending, dispatched, opened, terminal }

final class _StreamState {
  _StreamState(this.id, this.endpoint, this.payload);
  final MuxStreamId id;
  final String endpoint;
  MuxObjectRef? payload;
  MuxLinkToken? link;
  _StreamPhase phase = _StreamPhase.pending;
  final List<_UplinkOp> uplink = <_UplinkOp>[];
  MuxEffectToken? uplinkInFlight;
}

final class _WaiterState {
  MuxTimerToken? timer;
}

enum _EffectKind { openLink, startLink, openEvents, openStream, sendItem, endUplink, cancelStream, closeLink }

final class _Effect {
  const _Effect(this.kind, this.link, this.stream);
  final _EffectKind kind;
  final MuxLinkToken? link;
  final MuxStreamId? stream;
}

final class _TimerSlot {
  const _TimerSlot(this.purpose, {this.waiter});
  final MuxTimerPurpose purpose;
  final MuxWaiterId? waiter;
}

/// Pure-Dart [MuxMachine] mirroring the legacy `DshMux` decisions.
///
/// [commitReady]/[clearReady] are the optional compatibility ledger: when the
/// shell keeps an injected `MuxReadyState`, its `commit` returns the generation
/// number this machine uses (and `clear` is called on loss/close). A native
/// machine never uses them; the shell refuses to combine both.
final class DartMuxMachine implements MuxMachine {
  DartMuxMachine(this.config, {int Function(String clientId, String home)? commitReady, void Function()? clearReady})
    : _commitReadyHook = commitReady,
      _clearReady = clearReady;

  final MuxMachineConfig config;
  final int Function(String clientId, String home)? _commitReadyHook;
  final void Function()? _clearReady;

  bool _disposed = false;
  bool _closed = false;
  bool _running = false;
  bool _everConnected = false;
  MuxConnectionState _state = MuxConnectionState.idle;
  BigInt _lastNumber = BigInt.zero;
  MuxGenerationInfo? _live;
  MuxError? _lastFailure;

  MuxAttemptToken? _attemptInFlight;
  MuxLinkToken? _link;
  int _attempt = 0;
  int _nextAttempt = 0;
  int _nextLink = 0;
  int _nextEffect = 0;
  int _nextTimer = 0;
  int _nextJitter = 0;

  MuxTimerToken? _readyTimer;
  MuxTimerToken? _retryTimer;

  final Map<MuxAttemptToken, MuxLinkToken> _attemptLinks = <MuxAttemptToken, MuxLinkToken>{};
  final Map<MuxLinkToken, MuxStreamId> _eventsByLink = <MuxLinkToken, MuxStreamId>{};
  final Map<MuxStreamId, _StreamState> _streams = <MuxStreamId, _StreamState>{};
  final List<MuxStreamId> _openQueue = <MuxStreamId>[];
  MuxStreamId? _openInFlight;
  final Map<MuxEffectToken, _Effect> _effects = <MuxEffectToken, _Effect>{};
  final Map<MuxTimerToken, _TimerSlot> _timers = <MuxTimerToken, _TimerSlot>{};
  final Map<MuxWaiterId, _WaiterState> _waiters = <MuxWaiterId, _WaiterState>{};
  final List<MuxRequestId> _pending = <MuxRequestId>[];
  final Map<MuxJitterToken, int> _jitterCaps = <MuxJitterToken, int>{};

  MuxTimerToken _newTimer() => MuxTimerToken(_nextTimer++);

  MuxEffectToken _newEffect() => MuxEffectToken(_nextEffect++);

  MuxJitterToken _newJitter() => MuxJitterToken(_nextJitter++);

  MuxAttemptToken _newAttempt() => MuxAttemptToken(_nextAttempt++);

  MuxLinkToken _newLink() => MuxLinkToken(_nextLink++);

  @override
  void dispose() {
    _disposed = true;
    _streams.clear();
    _openQueue.clear();
    _effects.clear();
    _timers.clear();
    _waiters.clear();
    _jitterCaps.clear();
    _attemptLinks.clear();
    _eventsByLink.clear();
  }

  @override
  MuxTurn step(MuxInput input) {
    final actions = <MuxAction>[];
    if (_disposed) return MuxTurn(actions);
    if (_closed) return MuxTurn(actions, rejection: _releaseClosedInput(input, actions));
    MuxRejection? rejection;
    switch (input) {
      case ReadyRequested(:final waiter, :final timeoutMicros):
        _onReadyRequested(input.nowMicros, waiter, timeoutMicros, actions);
      case WaiterTimedOut(:final waiter):
        _failWaiter(waiter, _waiterTimeoutFailure(), actions);
      case ReconnectRequested():
        _onReconnect(input.nowMicros, actions);
      case CloseRequested():
        _onClose(input.nowMicros, actions);
      case OpenStreamRequested(:final stream, :final endpoint, :final payload):
        rejection = _onOpenStream(input.nowMicros, stream, endpoint, payload, actions);
      case SendItemRequested(:final stream, :final value):
        rejection = _onSendItem(input.nowMicros, stream, value, actions);
      case EndUplinkRequested(:final stream):
        rejection = _onEndUplink(stream, actions);
      case CancelStreamRequested(:final stream):
        rejection = _onCancelStream(stream, actions);
      case LinkOpened(:final attempt, :final link):
        _onLinkOpened(input.nowMicros, attempt, link, actions);
      case LinkOpenFailed(:final attempt, :final failure):
        _onLinkOpenFailed(input.nowMicros, attempt, failure, actions);
      case LinkStarted(:final link, :final eventsStreamId):
        _onLinkStarted(input.nowMicros, link, eventsStreamId, actions);
      case FrameReceived(:final link, :final stream, :final frame):
        _onFrame(input.nowMicros, link, stream, frame, actions);
      case LinkLost(:final link, :final failure):
        _onLinkLost(input.nowMicros, link, failure, actions);
      case TimerFired(:final timer):
        _onTimerFired(input.nowMicros, timer, actions);
      case JitterSampled(:final jitter, :final sample):
        _onJitterSampled(input.nowMicros, jitter, sample, actions);
      case IoOutcome(:final effect, :final status, :final failure):
        _onIoOutcome(input.nowMicros, effect, status, failure, actions);
      case ResolvePendingRequest(:final requestId, :final cancelledEvent):
        _onResolvePendingRequest(requestId, cancelledEvent, actions);
      // The pure Dart reference machine has no ticket mechanism: the kernel
      // issues ClaimAction/ActionDone inputs, but here they carry no state and
      // always yield an empty (non-claim) turn.
      case ClaimAction():
      case ActionDone():
        break;
    }
    return MuxTurn(actions, rejection: rejection);
  }

  // -------------------------------------------------------------------------
  // ready / reconnect / close
  // -------------------------------------------------------------------------

  static const MuxError _closedFailure = MuxError(kind: MuxErrorKind.closed, message: 'mux closed');

  MuxError _waiterTimeoutFailure() => MuxError(
    kind: MuxErrorKind.transport,
    message: 'no ready Host generation within timeout',
    code: 'mux/waiter-timeout',
  );

  void _onReadyRequested(int now, MuxWaiterId waiter, int? timeoutMicros, List<MuxAction> actions) {
    if (_live != null) {
      actions.add(CompleteWaiter(waiter: waiter, generation: _live!));
      return;
    }
    if (_state == MuxConnectionState.unauthorized && _lastFailure != null) {
      actions.add(FailWaiter(waiter: waiter, error: _lastFailure!));
      return;
    }
    _running = true;
    final state = _WaiterState();
    _waiters[waiter] = state;
    if (timeoutMicros != null) {
      final timer = _newTimer();
      state.timer = timer;
      _timers[timer] = _TimerSlot(MuxTimerPurpose.waiterTimeout, waiter: waiter);
      actions.add(
        ArmTimer(timer: timer, deadlineMicros: now + timeoutMicros, purpose: MuxTimerPurpose.waiterTimeout),
      );
    }
    _ensureAttempt(now, actions);
  }

  void _onReconnect(int now, List<MuxAction> actions) {
    _running = true;
    final link = _link;
    if (link != null) {
      _loseLink(
        link,
        const MuxError(kind: MuxErrorKind.carrierLost, message: 'reconnect requested'),
        actions,
      );
      // The loss queued a backed-off retry; an explicit reconnect goes now.
      final effect = _newEffect();
      _effects[effect] = _Effect(_EffectKind.closeLink, link, null);
      actions.add(CloseLink(link: link, effect: effect, code: 4000, reason: 'reconnect requested'));
    }
    _attempt = 0;
    // An attempt still starting cannot be replaced yet, so it keeps its retry.
    if (_attemptInFlight == null) _cancelRetryTimer(actions);
    _ensureAttempt(now, actions);
  }

  void _onClose(int now, List<MuxAction> actions) {
    _closed = true;
    _running = false;
    _cancelRetryTimer(actions);
    _cancelReadyTimer(actions);
    final refs = <MuxObjectRef>[];
    for (final waiter in _waiters.keys.toList()) {
      _failWaiter(waiter, _closedFailure, actions);
    }
    final live = _link;
    if (_live != null) {
      final number = _live!.number;
      _live = null;
      _clearReady?.call();
      actions.add(RevokeGeneration(number));
    }
    for (final stream in _streams.values) {
      if (stream.phase == _StreamPhase.terminal) continue;
      stream.phase = _StreamPhase.terminal;
      _collectStreamRefs(stream, refs);
      actions.add(FailStream(stream: stream.id, error: _closedFailure));
    }
    _streams.clear();
    _openQueue.clear();
    _openInFlight = null;
    _effects.clear();
    _pending.clear();
    if (live != null || _link != null) {
      final link = live ?? _link!;
      _link = null;
      final effect = _newEffect();
      _effects[effect] = _Effect(_EffectKind.closeLink, link, null);
      actions.add(CloseLink(link: link, effect: effect, code: 1000, reason: 'client closed'));
    }
    _publishState(MuxConnectionState.closed, actions);
    if (refs.isNotEmpty) actions.add(ReleaseObjects(refs));
  }

  void _ensureAttempt(int now, List<MuxAction> actions) {
    if (_closed || _attemptInFlight != null || _link != null) return;
    if (_retryTimer != null) return;
    _publishState(
      _everConnected ? MuxConnectionState.reconnecting : MuxConnectionState.connecting,
      actions,
    );
    final attempt = _newAttempt();
    final link = _newLink();
    _attemptInFlight = attempt;
    _attemptLinks[attempt] = link;
    final effect = _newEffect();
    _effects[effect] = _Effect(_EffectKind.openLink, null, null);
    actions.add(OpenLink(attempt: attempt, link: link, effect: effect));
  }

  void _scheduleRetry(List<MuxAction> actions) {
    if (_closed || !_running || !config.autoReconnect) {
      _failWaitersAndPending(
        _lastFailure ?? const MuxError(kind: MuxErrorKind.carrierLost, message: 'not connected'),
        actions,
      );
      if (!_closed) _publishState(MuxConnectionState.idle, actions);
      return;
    }
    final caps = config.retryCapsMicros;
    final cap = caps.isEmpty ? 0 : caps[_attempt < caps.length ? _attempt : caps.length - 1];
    _attempt++;
    _publishState(
      _everConnected ? MuxConnectionState.reconnecting : MuxConnectionState.connecting,
      actions,
    );
    final jitter = _newJitter();
    _jitterCaps[jitter] = cap;
    actions.add(SampleJitter(jitter));
  }

  void _onJitterSampled(int now, MuxJitterToken jitter, double sample, List<MuxAction> actions) {
    final cap = _jitterCaps.remove(jitter);
    if (cap == null || _closed) return;
    final delayMicros = (cap * (0.5 + sample * 0.5)).round();
    _cancelRetryTimer(actions);
    final timer = _newTimer();
    _retryTimer = timer;
    _timers[timer] = const _TimerSlot(MuxTimerPurpose.retryBackoff);
    actions.add(
      ArmTimer(timer: timer, deadlineMicros: now + delayMicros, purpose: MuxTimerPurpose.retryBackoff),
    );
  }

  void _onTimerFired(int now, MuxTimerToken timer, List<MuxAction> actions) {
    final slot = _timers.remove(timer);
    if (slot == null) return;
    switch (slot.purpose) {
      case MuxTimerPurpose.readyTimeout:
        if (_readyTimer == timer) _readyTimer = null;
        final link = _link;
        if (_live != null || link == null) return;
        _loseLink(
          link,
          const MuxError(kind: MuxErrorKind.carrierLost, message: 'ready timeout'),
          actions,
          closeCode: 4001,
          closeReason: 'ready timeout',
          lastFailure: const MuxError(
            kind: MuxErrorKind.transport,
            message: r'Host did not send ready on $events in time',
          ),
        );
      case MuxTimerPurpose.retryBackoff:
        if (_retryTimer == timer) _retryTimer = null;
        _ensureAttempt(now, actions);
      case MuxTimerPurpose.waiterTimeout:
        final waiter = slot.waiter;
        if (waiter == null) return;
        _failWaiter(waiter, _waiterTimeoutFailure(), actions);
    }
  }

  // -------------------------------------------------------------------------
  // link lifecycle
  // -------------------------------------------------------------------------

  void _onLinkOpened(int now, MuxAttemptToken attempt, MuxLinkToken link, List<MuxAction> actions) {
    if (_closed || _attemptInFlight != attempt) {
      final effect = _newEffect();
      _effects[effect] = _Effect(_EffectKind.closeLink, link, null);
      actions.add(CloseLink(link: link, effect: effect, code: 1000, reason: 'client closed'));
      return;
    }
    _attemptInFlight = null;
    _link = link;
    final effect = _newEffect();
    _effects[effect] = _Effect(_EffectKind.startLink, link, null);
    actions.add(StartLink(link: link, effect: effect));
  }

  void _onLinkOpenFailed(int now, MuxAttemptToken attempt, MuxError failure, List<MuxAction> actions) {
    if (_attemptInFlight != attempt) return;
    _attemptInFlight = null;
    _attemptLinks.remove(attempt);
    _rememberFailure(failure, actions);
    if (failure.isUnauthorized) {
      _running = false;
      _publishState(MuxConnectionState.unauthorized, actions);
      _failWaitersAndPending(failure, actions);
      return;
    }
    _scheduleRetry(actions);
  }

  void _onLinkStarted(int now, MuxLinkToken link, MuxStreamId eventsStreamId, List<MuxAction> actions) {
    if (_closed || _link != link) return;
    _eventsByLink[link] = eventsStreamId;
    final effect = _newEffect();
    _effects[effect] = _Effect(_EffectKind.openEvents, link, eventsStreamId);
    actions.add(OpenEvents(link: link, stream: eventsStreamId, effect: effect));
    _cancelReadyTimer(actions);
    final timer = _newTimer();
    _readyTimer = timer;
    _timers[timer] = const _TimerSlot(MuxTimerPurpose.readyTimeout);
    actions.add(
      ArmTimer(
        timer: timer,
        deadlineMicros: now + config.readyTimeoutMicros,
        purpose: MuxTimerPurpose.readyTimeout,
      ),
    );
  }

  void _onLinkLost(int now, MuxLinkToken link, MuxError failure, List<MuxAction> actions) {
    _loseLink(link, failure, actions);
  }

  /// Drops [link] and everything bound to it. Queued (never dispatched) opens
  /// survive: only dispatched streams fail, matching the pre-split behaviour.
  void _loseLink(
    MuxLinkToken link,
    MuxError failure,
    List<MuxAction> actions, {
    int? closeCode,
    String? closeReason,
    MuxError? lastFailure,
  }) {
    if (_link != link) return;
    _link = null;
    _eventsByLink.remove(link);
    _rememberFailure(lastFailure ?? failure, actions);
    if (_live != null) {
      final number = _live!.number;
      _live = null;
      _clearReady?.call();
      actions.add(RevokeGeneration(number));
    }
    _cancelReadyTimer(actions);
    _pending.clear();
    final refs = <MuxObjectRef>[];
    for (final stream in _streams.values) {
      if (stream.phase != _StreamPhase.opened && stream.phase != _StreamPhase.dispatched) continue;
      stream.phase = _StreamPhase.terminal;
      _collectStreamRefs(stream, refs);
      actions.add(FailStream(stream: stream.id, error: failure));
    }
    _streams.removeWhere((_, stream) => stream.phase == _StreamPhase.terminal);
    _openInFlight = null;
    // Outcomes of effects on this dead link are stale from now on.
    _effects.clear();
    if (closeCode != null) {
      final effect = _newEffect();
      _effects[effect] = _Effect(_EffectKind.closeLink, link, null);
      actions.add(CloseLink(link: link, effect: effect, code: closeCode, reason: closeReason ?? ''));
    }
    if (refs.isNotEmpty) actions.add(ReleaseObjects(refs));
    if (_closed) return;
    if (_running && config.autoReconnect) {
      _scheduleRetry(actions);
    } else {
      _publishState(MuxConnectionState.idle, actions);
      _failWaitersAndPending(failure, actions);
    }
  }

  /// Records the last failure for `ready()` after `unauthorized` or retries.
  /// A replacing failure releases the previous one's retained `details`/`cause`
  /// refs so repeated link failures cannot accumulate them; the shell guards
  /// each release against an already-cleared table.
  void _rememberFailure(MuxError error, List<MuxAction> actions) {
    final previous = _lastFailure;
    if (previous != null && !identical(previous, error)) {
      final refs = <MuxObjectRef>[];
      _collectErrorRefs(previous, refs);
      if (refs.isNotEmpty) actions.add(ReleaseObjects(refs));
    }
    _lastFailure = error;
  }

  void _failWaiter(MuxWaiterId waiter, MuxError error, List<MuxAction> actions) {
    final state = _waiters.remove(waiter);
    if (state == null) return;
    final timer = state.timer;
    if (timer != null) {
      if (_timers.remove(timer) != null) actions.add(CancelTimer(timer));
    }
    actions.add(FailWaiter(waiter: waiter, error: error));
  }

  void _failWaitersAndPending(MuxError error, List<MuxAction> actions) {
    for (final waiter in _waiters.keys.toList()) {
      _failWaiter(waiter, error, actions);
    }
    final refs = <MuxObjectRef>[];
    for (final id in _openQueue.toList()) {
      final stream = _streams.remove(id);
      if (stream == null) continue;
      stream.phase = _StreamPhase.terminal;
      _collectStreamRefs(stream, refs);
      actions.add(FailStream(stream: id, error: error));
    }
    _openQueue.clear();
    if (refs.isNotEmpty) actions.add(ReleaseObjects(refs));
  }

  void _publishState(MuxConnectionState state, List<MuxAction> actions) {
    if (_state == state) return;
    _state = state;
    actions.add(PublishState(state));
  }

  void _cancelReadyTimer(List<MuxAction> actions) {
    final timer = _readyTimer;
    if (timer == null) return;
    _readyTimer = null;
    if (_timers.remove(timer) != null) actions.add(CancelTimer(timer));
  }

  void _cancelRetryTimer(List<MuxAction> actions) {
    final timer = _retryTimer;
    if (timer == null) return;
    _retryTimer = null;
    if (_timers.remove(timer) != null) actions.add(CancelTimer(timer));
  }

  /// Inputs that arrive after [CloseRequested] must not leak their refs: the
  /// shell has already retained them, so the core releases them here. Requests
  /// that asked for a live stream report the terminal state back.
  MuxRejection? _releaseClosedInput(MuxInput input, List<MuxAction> actions) {
    final refs = <MuxObjectRef>[];
    MuxRejection? rejection;
    switch (input) {
      case ReadyRequested(:final waiter):
        actions.add(FailWaiter(waiter: waiter, error: _closedFailure));
      case OpenStreamRequested(:final payload):
        refs.add(payload);
        rejection = MuxRejection.muxClosed;
      case SendItemRequested(:final value):
        refs.add(value);
        rejection = MuxRejection.muxClosed;
      case FrameReceived(:final frame):
        _collectFrameRefs(frame, refs);
      case ResolvePendingRequest(:final cancelledEvent):
        refs.add(cancelledEvent);
      case WaiterTimedOut():
      case ReconnectRequested():
      case CloseRequested():
      case EndUplinkRequested():
      case CancelStreamRequested():
      case LinkOpened():
      case LinkOpenFailed():
      case LinkStarted():
      case LinkLost():
      case TimerFired():
      case JitterSampled():
      case IoOutcome():
      case ClaimAction():
      case ActionDone():
        break;
    }
    if (refs.isNotEmpty) actions.add(ReleaseObjects(refs));
    return rejection;
  }

  MuxRejection? _onOpenStream(
    int now,
    MuxStreamId stream,
    String endpoint,
    MuxObjectRef payload,
    List<MuxAction> actions,
  ) {
    final state = _StreamState(stream, endpoint, payload);
    _streams[stream] = state;
    _openQueue.add(stream);
    _running = true;
    if (_live != null) {
      _dispatchNextOpen(actions);
    } else {
      _ensureAttempt(now, actions);
    }
    return null;
  }

  MuxRejection? _onSendItem(int now, MuxStreamId stream, MuxObjectRef value, List<MuxAction> actions) {
    if (!config.supportsUplink) {
      actions.add(ReleaseObjects(<MuxObjectRef>[value]));
      return MuxRejection.unsupportedUplink;
    }
    final state = _streams[stream];
    if (state == null || state.phase == _StreamPhase.terminal) {
      actions.add(ReleaseObjects(<MuxObjectRef>[value]));
      return MuxRejection.streamClosed;
    }
    state.uplink.add(_UplinkItem(value));
    _pumpUplink(state, actions);
    return null;
  }

  /// Non-sticky, matching the legacy `MuxStream.endUplink`: repeats and a later
  /// `send` are accepted, and streams the caller no longer knows are ignored.
  MuxRejection? _onEndUplink(MuxStreamId stream, List<MuxAction> actions) {
    if (!config.supportsUplink) return null;
    final state = _streams[stream];
    if (state == null || state.phase == _StreamPhase.terminal) return null;
    state.uplink.add(const _UplinkEnd());
    _pumpUplink(state, actions);
    return null;
  }

  /// A queued open is dropped locally; a dispatched/opened live stream emits
  /// exactly one wire `cancel`. Either way the controller closes now.
  MuxRejection? _onCancelStream(MuxStreamId stream, List<MuxAction> actions) {
    final state = _streams.remove(stream);
    if (state == null) return null;
    final wasQueued = state.phase == _StreamPhase.pending;
    final link = _link;
    if (wasQueued) _openQueue.remove(stream);
    state.phase = _StreamPhase.terminal;
    if (!wasQueued && link != null && _live != null && state.link == link) {
      final effect = _newEffect();
      _effects[effect] = _Effect(_EffectKind.cancelStream, link, stream);
      actions.add(CancelStream(link: link, stream: stream, effect: effect));
    }
    // An in-flight open keeps `_openInFlight` until its outcome arrives: the
    // core must not dispatch the next queued open early.
    final refs = <MuxObjectRef>[];
    _collectStreamRefs(state, refs);
    if (refs.isNotEmpty) actions.add(ReleaseObjects(refs));
    actions.add(FinishStream(stream));
    return null;
  }

  void _onFrame(int now, MuxLinkToken link, MuxStreamId stream, MuxFrame frame, List<MuxAction> actions) {
    if (link != _link) {
      final dropped = <MuxObjectRef>[];
      _collectFrameRefs(frame, dropped);
      if (dropped.isNotEmpty) actions.add(ReleaseObjects(dropped));
      return;
    }
    if (_eventsByLink[link] == stream) {
      _onEventsFrame(link, frame, actions);
      return;
    }
    final state = _streams[stream];
    if (state == null || state.phase == _StreamPhase.terminal) {
      final dropped = <MuxObjectRef>[];
      _collectFrameRefs(frame, dropped);
      if (dropped.isNotEmpty) actions.add(ReleaseObjects(dropped));
      return;
    }
    switch (frame) {
      case MuxItemFrame(:final value):
        actions.add(DeliverItem(stream: stream, value: value));
        if (value is MuxPayloadRef) actions.add(ReleaseObjects(<MuxObjectRef>[value.ref]));
      case MuxEndFrame():
        state.phase = _StreamPhase.terminal;
        _streams.remove(stream);
        if (_openInFlight == stream) _openInFlight = null;
        actions.add(FinishStream(stream));
        final refs = <MuxObjectRef>[];
        _collectStreamRefs(state, refs);
        if (refs.isNotEmpty) actions.add(ReleaseObjects(refs));
        _dispatchNextOpen(actions);
      case MuxErrorFrame(:final error):
        state.phase = _StreamPhase.terminal;
        _streams.remove(stream);
        if (_openInFlight == stream) _openInFlight = null;
        actions.add(FailStream(stream: stream, error: error));
        final refs = <MuxObjectRef>[];
        _collectStreamRefs(state, refs);
        _collectErrorRefs(error, refs);
        if (refs.isNotEmpty) actions.add(ReleaseObjects(refs));
        _dispatchNextOpen(actions);
      case MuxHostFrame():
        // Legacy `_deliver` ignores anything that is not item/end/error.
        final dropped = <MuxObjectRef>[];
        _collectFrameRefs(frame, dropped);
        if (dropped.isNotEmpty) actions.add(ReleaseObjects(dropped));
    }
  }

  /// The `$events` stream carries the first `ready` plus every host event.
  /// A non-ready first item, a non-item frame or a broken stream is a protocol
  /// failure that retires the link with the legacy 4002/4003 close codes.
  void _onEventsFrame(MuxLinkToken link, MuxFrame frame, List<MuxAction> actions) {
    switch (frame) {
      case MuxHostFrame(:final event):
        _onHostEvent(link, event, actions);
      case MuxErrorFrame(:final error):
        _loseLink(
          link,
          MuxError(kind: MuxErrorKind.carrierLost, message: r'$events stream closed: ${error.message}'),
          actions,
          closeCode: 4003,
          closeReason: r'$events closed',
          lastFailure: error,
        );
      case MuxEndFrame():
        _loseLink(
          link,
          const MuxError(kind: MuxErrorKind.carrierLost, message: r'$events ended'),
          actions,
          closeCode: 4003,
          closeReason: r'$events closed',
        );
      case MuxItemFrame():
        _protocolFailure(link, r'$events opened without ready', actions);
    }
  }

  void _onHostEvent(MuxLinkToken link, MuxHostEvent event, List<MuxAction> actions) {
    final eventRef = event.eventRef;
    if (_live == null) {
      if (event.kind != MuxHostEventKind.ready || event.ready == null) {
        actions.add(ReleaseObjects(<MuxObjectRef>[eventRef]));
        _protocolFailure(link, r'$events opened without ready', actions);
        return;
      }
      _commitReady(link, event, actions);
      return;
    }
    switch (event.kind) {
      case MuxHostEventKind.approvalRequest:
      case MuxHostEventKind.userQuestionRequest:
      case MuxHostEventKind.pendingUnknown:
        final requestId = event.requestId;
        if (requestId != null && !_pending.contains(requestId)) _pending.add(requestId);
      case MuxHostEventKind.requestCancelled:
        final requestId = event.requestId;
        if (requestId != null) _pending.remove(requestId);
      case MuxHostEventKind.ready:
      case MuxHostEventKind.other:
        break;
    }
    actions.add(PublishHostEvent(eventRef));
    actions.add(ReleaseObjects(<MuxObjectRef>[eventRef]));
  }

  /// Legacy `ready` order: commit the number, publish the connection state,
  /// complete the waiters, start the queued opens, then broadcast the
  /// generation, the host event and its receipt.
  void _commitReady(MuxLinkToken link, MuxHostEvent event, List<MuxAction> actions) {
    final ready = event.ready!;
    _cancelReadyTimer(actions);
    _attempt = 0;
    _everConnected = true;
    _pending.clear();
    final committed = _commitReadyNumber(ready.clientId, ready.home);
    final generation = MuxGenerationInfo(
      number: committed,
      clientId: ready.clientId,
      home: ready.home,
    );
    _live = generation;
    actions.add(CommitGeneration(generation));
    _publishState(MuxConnectionState.connected, actions);
    for (final waiter in _waiters.keys.toList()) {
      final state = _waiters.remove(waiter);
      final timer = state?.timer;
      if (timer != null && _timers.remove(timer) != null) actions.add(CancelTimer(timer));
      actions.add(CompleteWaiter(waiter: waiter, generation: generation));
    }
    _dispatchNextOpen(actions);
    actions.add(PublishGeneration(generation));
    actions.add(PublishHostEvent(event.eventRef));
    actions.add(ReleaseObjects(<MuxObjectRef>[event.eventRef]));
  }

  BigInt _commitReadyNumber(String clientId, String home) {
    final hook = _commitReadyHook;
    if (hook != null) {
      final number = BigInt.from(hook(clientId, home));
      _lastNumber = number;
      return number;
    }
    final number = _lastNumber + BigInt.one;
    _lastNumber = number;
    return number;
  }

  void _protocolFailure(MuxLinkToken link, String reason, List<MuxAction> actions) {
    _loseLink(
      link,
      MuxError(kind: MuxErrorKind.carrierLost, message: 'protocol failure: $reason'),
      actions,
      closeCode: 4002,
      closeReason: 'invalid Remote stream frame',
    );
  }

  void _onIoOutcome(int now, MuxEffectToken effect, MuxIoStatus status, MuxError? failure, List<MuxAction> actions) {
    final pending = _effects.remove(effect);
    if (pending == null) {
      if (failure != null) {
        final refs = <MuxObjectRef>[];
        _collectErrorRefs(failure, refs);
        if (refs.isNotEmpty) actions.add(ReleaseObjects(refs));
      }
      return;
    }
    final stream = pending.stream;
    switch (pending.kind) {
      case _EffectKind.openStream:
        if (stream == null) return;
        if (_openInFlight == stream) _openInFlight = null;
        final state = _streams[stream];
        if (state == null || state.phase == _StreamPhase.terminal) {
          _dispatchNextOpen(actions);
          return;
        }
        if (status == MuxIoStatus.ok) {
          state.phase = _StreamPhase.opened;
          state.link = pending.link;
          _pumpUplink(state, actions);
        } else {
          state.phase = _StreamPhase.terminal;
          _streams.remove(stream);
          final error = failure ?? const MuxError(kind: MuxErrorKind.carrierLost, message: 'open failed');
          actions.add(FailStream(stream: stream, error: error));
          final refs = <MuxObjectRef>[];
          _collectStreamRefs(state, refs);
          _collectErrorRefs(error, refs);
          if (refs.isNotEmpty) actions.add(ReleaseObjects(refs));
        }
        _dispatchNextOpen(actions);
      case _EffectKind.sendItem:
      case _EffectKind.endUplink:
        if (stream == null) return;
        final state = _streams[stream];
        if (state == null) return;
        if (status == MuxIoStatus.failed) {
          state.phase = _StreamPhase.terminal;
          _streams.remove(stream);
          final error = failure ?? const MuxError(kind: MuxErrorKind.carrierLost, message: 'uplink failed');
          actions.add(FailStream(stream: stream, error: error));
          final refs = <MuxObjectRef>[];
          _collectStreamRefs(state, refs);
          _collectErrorRefs(error, refs);
          if (refs.isNotEmpty) actions.add(ReleaseObjects(refs));
          return;
        }
        state.uplinkInFlight = null;
        _pumpUplink(state, actions);
      case _EffectKind.openLink:
      case _EffectKind.startLink:
      case _EffectKind.openEvents:
      case _EffectKind.cancelStream:
      case _EffectKind.closeLink:
        break;
    }
  }

  void _onResolvePendingRequest(MuxRequestId requestId, MuxObjectRef cancelledEvent, List<MuxAction> actions) {
    _pending.remove(requestId);
    actions.add(PublishHostEvent(cancelledEvent));
    actions.add(ReleaseObjects(<MuxObjectRef>[cancelledEvent]));
  }

  /// Dispatch the head of the open queue, one at a time: the next open starts
  /// only after this stream's `open` outcome. Never replays a dispatched open.
  void _dispatchNextOpen(List<MuxAction> actions) {
    if (_openInFlight != null) return;
    final link = _link;
    if (link == null || _live == null) return;
    while (_openQueue.isNotEmpty) {
      final id = _openQueue.removeAt(0);
      final state = _streams[id];
      if (state == null || state.phase != _StreamPhase.pending) continue;
      final payload = state.payload;
      if (payload == null) continue;
      state.phase = _StreamPhase.dispatched;
      state.link = link;
      _openInFlight = id;
      final effect = _newEffect();
      _effects[effect] = _Effect(_EffectKind.openStream, link, id);
      actions.add(
        OpenStream(
          link: link,
          stream: id,
          endpoint: state.endpoint,
          payload: payload,
          effect: effect,
        ),
      );
      state.payload = null;
      actions.add(ReleaseObjects(<MuxObjectRef>[payload]));
      return;
    }
  }

  /// Flush one queued uplink op at a time; the next op waits for its outcome.
  void _pumpUplink(_StreamState state, List<MuxAction> actions) {
    if (state.phase != _StreamPhase.opened) return;
    if (state.uplinkInFlight != null) return;
    if (state.uplink.isEmpty) return;
    final link = state.link;
    if (link == null || link != _link || _live == null) return;
    final op = state.uplink.removeAt(0);
    final effect = _newEffect();
    switch (op) {
      case _UplinkItem(:final ref):
        state.uplinkInFlight = effect;
        _effects[effect] = _Effect(_EffectKind.sendItem, link, state.id);
        actions.add(SendItem(link: link, stream: state.id, value: ref, effect: effect));
        actions.add(ReleaseObjects(<MuxObjectRef>[ref]));
      case _UplinkEnd():
        state.uplinkInFlight = effect;
        _effects[effect] = _Effect(_EffectKind.endUplink, link, state.id);
        actions.add(EndUplink(link: link, stream: state.id, effect: effect));
    }
  }

  void _collectStreamRefs(_StreamState state, List<MuxObjectRef> refs) {
    final payload = state.payload;
    if (payload != null) {
      refs.add(payload);
      state.payload = null;
    }
    for (final op in state.uplink) {
      if (op is _UplinkItem) refs.add(op.ref);
    }
    state.uplink.clear();
    state.uplinkInFlight = null;
  }

  void _collectFrameRefs(MuxFrame frame, List<MuxObjectRef> refs) {
    switch (frame) {
      case MuxItemFrame(:final value):
        if (value is MuxPayloadRef) refs.add(value.ref);
      case MuxErrorFrame(:final error):
        _collectErrorRefs(error, refs);
      case MuxHostFrame(:final event):
        refs.add(event.eventRef);
      case MuxEndFrame():
        break;
    }
  }

  void _collectErrorRefs(MuxError error, List<MuxObjectRef> refs) {
    final details = error.details;
    if (details is MuxPayloadRef) refs.add(details.ref);
    final cause = error.cause;
    if (cause is MuxPayloadRef) refs.add(cause.ref);
  }
}
