/// The `/api/remote.mux` WebSocket: many logical streams over one socket.
///
/// Frames (JSON text, one per WebSocket message):
/// ```text
/// client -> host  {"type":"open","streamId":"<uuid>","endpoint":"session/follow","payload":{"args":{...}}}
///                 {"type":"item","streamId":"..","value":...}     uplink item
///                 {"type":"end","streamId":".."}                  uplink half-close
///                 {"type":"cancel","streamId":".."}
/// host -> client  {"type":"item","streamId":"..","value":...}
///                 {"type":"end","streamId":".."}
///                 {"type":"error","streamId":"..","error":{"code","message","details"}}
/// ```
/// The Gateway-internal `$events` stream (payload `{"args":{}}`) opens every
/// connection generation: its first item must be
/// `{"type":"ready","clientId":"..","host":{"home":".."}}`, after which it
/// carries `emit`, `waterfall` and `cancel` items.
///
/// The physical link comes from a [DshCarrier]: the `/api/remote.mux`
/// WebSocket for [DshHttpCarrier] (the Host pings every 2 s; `dart:io`
/// answers), or an encrypted tunnel connection for remote carriers.
///
/// Protocol decisions belong to an injected [MuxMachine]: connection phase,
/// attempt/effect tokens, retry backoff, the ready handshake, generation
/// numbers, waiter bookkeeping, the pending-opening-opened-terminal stream
/// lifecycle and the open/send/cancel ordering. This class is the execution
/// layer around it: carriers and links, [StreamController]s, [Completer]s,
/// UUIDs, the [MuxObjectTable] that carries Dart objects across the boundary
/// without serializing them, the local clock and jitter source, and read-only
/// projections ([state], [generation], [pendingRequests]).
///
/// Nothing is replayed across sockets: one-way notifications sent while
/// disconnected are lost, pending waterfalls (approvals, questions) are
/// redelivered with the same `eventId`, and every logical stream must be
/// reopened (follow streams start with a fresh snapshot). Settled requests are
/// neither replayed nor cancelled: watches reconcile them after Host ready.
library;

import 'dart:async';
import 'dart:math';

import 'carrier.dart';
import 'connection.dart';
import 'dart_mux_machine.dart';
import 'errors.dart';
import 'json.dart';
import 'models.dart';
import 'mux_machine.dart';

const String remoteMuxPath = '/api/remote.mux';
const String hostEventsEndpoint = r'$events';

/// The mux's own process-local monotonic clock. `Stopwatch` never moves with
/// the wall clock, so only differences between two readings are meaningful.
final Stopwatch _monotonic = Stopwatch()..start();
int _monotonicMs() => _monotonic.elapsedMilliseconds;
int _monotonicMicros() => _monotonic.elapsedMicroseconds;

/// One established connection generation (a socket whose `$events` stream
/// delivered `ready`).
class MuxGeneration {
  const MuxGeneration(this.number, this.clientId, this.home);

  /// Increments on every successful (re)connect, starting at 1.
  final int number;

  /// Must accompany `$events/result` replies sent during this generation.
  final String clientId;
  final String home;
}

/// Metadata-only receipt captured before asynchronous event delivery. It does
/// not retain event content, approval arguments, titles or messages.
final class MuxEventProvenance {
  MuxEventProvenance._(this.mux, this.generation)
    : observedAt = DateTime.now().toUtc(),
      receivedMonotonicMs = _monotonicMs();
  final DshMux mux;
  final MuxGeneration generation;
  final DateTime observedAt;
  final int receivedMonotonicMs;
  int get ageMs => _monotonicMs() - receivedMonotonicMs;
  bool get current => identical(mux.generation, generation);
}

final class MuxEventReceipt {
  MuxEventReceipt._(this.event, this.provenance);
  final HostEvent event;
  final MuxEventProvenance provenance;
}

class MuxOptions {
  const MuxOptions({
    this.readyTimeout = const Duration(seconds: 15),
    this.pingInterval = const Duration(seconds: 15),
    this.retryCaps = const [
      Duration(milliseconds: 500),
      Duration(seconds: 1),
      Duration(seconds: 2),
      Duration(seconds: 4),
      Duration(seconds: 8),
      Duration(seconds: 10),
    ],
    this.autoReconnect = true,
  });

  /// Deadline for the `ready` item after the socket opens (Host default 15 s).
  final Duration readyTimeout;

  /// Client ping cadence; a missing pong closes the socket (dead-link
  /// detection). Used by WebSocket carriers; tunnel carriers run their own
  /// health checks.
  final Duration pingInterval;

  /// Backoff caps per attempt (50-100 % jitter), the last one repeats; same
  /// schedule as the official web client.
  final List<Duration> retryCaps;
  final bool autoReconnect;
}

/// Per-mux ready-generation bookkeeping: the accepted-ready count plus the
/// current generation's commit/clear.
///
/// Counting and commit/clear are synchronous, so an injected implementation
/// observes exactly what the mux accepts. Each instance belongs to one
/// [DshMux]: there is no global registration, ready history never leaks
/// between muxes, and the default has no platform or framework dependency.
///
/// This ledger is implemented inside [DartMuxMachine]; a native machine owns
/// its generation numbers instead, which is why [DshMux] refuses to combine an
/// injected [MuxReadyState] with a [MuxMachineFactory].
abstract interface class MuxReadyState {
  /// Number of the last accepted ready on this mux, 0 before its first.
  /// Retained across loss and close.
  int get lastReadyGenerationNumber;

  /// The generation committed by the live connection, or null when none is
  /// live (lost or closed). Clearing never changes the ready count. An
  /// implementation must return the exact instance [commit] returned:
  /// [MuxEventProvenance.current] compares generations by identity.
  MuxGeneration? get current;

  /// Commits the next accepted ready synchronously and returns it. Called
  /// once per accepted `$events` ready, before waiters and pending opens run.
  MuxGeneration commit(String clientId, String home);

  /// Clears [current] after loss or close.
  void clear();
}

/// Default [MuxReadyState]: plain in-memory fields, one per mux.
final class DartMuxReadyState implements MuxReadyState {
  int _last = 0;
  MuxGeneration? _current;

  @override
  int get lastReadyGenerationNumber => _last;

  @override
  MuxGeneration? get current => _current;

  @override
  MuxGeneration commit(String clientId, String home) {
    final generation = MuxGeneration(++_last, clientId, home);
    _current = generation;
    return generation;
  }

  @override
  void clear() => _current = null;
}

/// Executes the actions of one injected [MuxMachine] and owns the Dart
/// resources those actions name.
class DshMux {
  /// [machineFactory] supplies this mux's own machine (exactly one call, made
  /// synchronously here). Omit it for the pure-Dart [DartMuxMachine] reference
  /// implementation.
  ///
  /// [readyState] injects ready-generation bookkeeping; only the Dart
  /// reference machine can honour it, so combining it with [machineFactory] is
  /// an [ArgumentError] rather than a silent ignore.
  DshMux(
    this.carrier, {
    this.options = const MuxOptions(),
    MuxReadyState? readyState,
    MuxMachineFactory? machineFactory,
  }) : _readyState = readyState ?? DartMuxReadyState() {
    if (readyState != null && machineFactory != null) {
      throw ArgumentError.value(
        machineFactory,
        'machineFactory',
        'cannot be combined with readyState: a native MuxMachine owns generation numbers',
      );
    }
    final config = MuxMachineConfig(
      readyTimeoutMicros: options.readyTimeout.inMicroseconds,
      pingIntervalMicros: options.pingInterval.inMicroseconds,
      retryCapsMicros: [for (final cap in options.retryCaps) cap.inMicroseconds],
      autoReconnect: options.autoReconnect,
      supportsUplink: carrier.supportsUplink,
    );
    try {
      _machine = machineFactory == null
          ? DartMuxMachine(
              config,
              commitReady: _commitReadyFromLedger,
              clearReady: _clearReadyFromLedger,
            )
          : machineFactory(config);
    } on Object {
      _closeControllers();
      rethrow;
    }
  }

  final DshCarrier carrier;
  final MuxOptions options;
  final MuxReadyState _readyState;

  late final MuxMachine _machine;
  final MuxObjectTable _objects = MuxObjectTable();
  final Random _random = Random();

  final StreamController<DshConnectionState> _states = StreamController.broadcast();
  final StreamController<HostEvent> _hostEvents = StreamController.broadcast();
  final StreamController<MuxEventReceipt> _hostReceipts = StreamController.broadcast();
  final StreamController<MuxGeneration> _generations = StreamController.broadcast();
  final Expando<MuxEventProvenance> _provenance = Expando();

  final Map<String, MuxStream> _streams = <String, MuxStream>{};
  final Map<int, Completer<MuxGeneration>> _waiters = <int, Completer<MuxGeneration>>{};
  final Map<int, Duration> _waiterTimeouts = <int, Duration>{};
  final Map<int, Timer> _timers = <int, Timer>{};
  final Map<int, DshMuxLink> _links = <int, DshMuxLink>{};
  final Map<int, String> _eventsStreamIds = <int, String>{};
  final Map<int, List<void Function()>> _startingLinks = <int, List<void Function()>>{};
  final List<Future<void>> _closingLinks = <Future<void>>[];
  final Map<String, HostEvent> _pendingRequests = <String, HostEvent>{};

  DshConnectionState _state = DshConnectionState.idle;
  MuxGeneration? _currentGeneration;
  int _lastReadyNumber = 0;
  int? _liveNumber;
  Object? _lastError;
  bool _closed = false;
  bool _faulted = false;
  int _nextWaiter = 1;

  DshConnectionState get state => _state;
  Stream<DshConnectionState> get states => _states.stream;

  /// Parsed `$events` items after `ready` (broadcast; not replayed).
  Stream<HostEvent> get hostEvents => _hostEvents.stream;
  Stream<MuxEventReceipt> get hostEventReceipts => _hostReceipts.stream;
  MuxEventProvenance? provenanceFor(HostEvent event) => _provenance[event];

  void _publishHostEvent(HostEvent event) {
    final current = generation;
    if (current != null) {
      final proof = MuxEventProvenance._(this, current);
      _provenance[event] = proof;
      if (!_hostReceipts.isClosed) _hostReceipts.add(MuxEventReceipt._(event, proof));
    }
    if (!_hostEvents.isClosed) _hostEvents.add(event);
  }

  /// Fires on every new ready generation: reopen your logical streams.
  Stream<MuxGeneration> get generations => _generations.stream;

  /// The generation of the live connection, or null when none is live. This is
  /// the exact instance committed for this generation, so
  /// [MuxEventProvenance.current] can compare by identity.
  MuxGeneration? get generation => _state == DshConnectionState.connected ? _currentGeneration : null;

  /// Increments on every accepted ready, starting at 1. Updated synchronously
  /// and retained across loss and close, so teardown can detect an unseen
  /// successor even if it cancels queued state notifications. This is
  /// connection history, not live authority: use [generation] for the current
  /// ready connection. A different mux starts its own history at 0.
  int get lastReadyGenerationNumber => _lastReadyNumber;

  Object? get lastError => _lastError;

  /// Approval/question requests delivered in the current generation and not
  /// yet answered or cancelled, in arrival order.
  List<HostEvent> get pendingRequests => List.unmodifiable(_pendingRequests.values);

  /// Starts connecting (if needed) and resolves with the first ready generation.
  Future<MuxGeneration> start({Duration? timeout}) => ready(timeout: timeout);

  /// Resolves once a generation is ready, starting the connection if idle.
  /// Fails immediately while [state] is `unauthorized` or after [close].
  Future<MuxGeneration> ready({Duration? timeout}) {
    if (_closed) return Future.error(const DshClosedException('mux closed'));
    final current = generation;
    if (current != null) return Future.value(current);
    if (_state == DshConnectionState.unauthorized && _lastError != null) {
      return Future.error(_lastError!);
    }
    final MuxWaiterId waiter = MuxWaiterId(_nextWaiter++);
    final completer = Completer<MuxGeneration>();
    _waiters[waiter.value] = completer;
    if (timeout != null) _waiterTimeouts[waiter.value] = timeout;
    _dispatch(
      ReadyRequested(
        _monotonicMicros(),
        waiter: waiter,
        timeoutMicros: timeout?.inMicroseconds,
      ),
    );
    if (timeout == null) return completer.future;
    return completer.future.timeout(
      timeout,
      onTimeout: () {
        _waiters.remove(waiter.value);
        _waiterTimeouts.remove(waiter.value);
        // Let the machine drop the waiter and cancel its own timer.
        _dispatch(WaiterTimedOut(_monotonicMicros(), waiter));
        throw DshTransportException('no ready Host generation within $timeout', _lastError);
      },
    );
  }

  /// Drops the current socket (if any) and starts a fresh attempt now,
  /// resetting the backoff. Also the way out of `unauthorized` after a new
  /// login.
  void reconnect() {
    if (_closed) return;
    _dispatch(ReconnectRequested(_monotonicMicros()));
  }

  /// Opens one logical stream. The `open` frame is sent once a generation is
  /// ready; if the socket drops first, or later, [MuxStream.items] fails with
  /// [DshCarrierLostException] and the caller decides whether to reopen.
  MuxStream open(String endpoint, Map<String, Object?> args) {
    if (_closed) throw const DshClosedException('mux closed');
    final streamId = uuidV4();
    final stream = MuxStream._(this, streamId, endpoint);
    _streams[streamId] = stream;
    final rejection = _dispatch(
      OpenStreamRequested(
        _monotonicMicros(),
        stream: MuxStreamId(streamId),
        endpoint: endpoint,
        payload: _objects.retain(<String, Object?>{'args': args}),
      ),
    );
    if (rejection == MuxRejection.muxClosed) {
      _streams.remove(streamId);
      throw const DshClosedException('mux closed');
    }
    return stream;
  }

  /// Forget a pending request locally (after this client answered it; the
  /// Host only sends `cancel` to the *other* clients).
  void resolvePendingRequest(String eventId) {
    _dispatch(
      ResolvePendingRequest(
        _monotonicMicros(),
        requestId: MuxRequestId(eventId),
        cancelledEvent: _objects.retain(HostRequestCancelledEvent(eventId)),
      ),
    );
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    if (!_faulted) _dispatch(CloseRequested(_monotonicMicros()));
    await _drainClosingLinks();
    if (!_faulted) _machine.dispose();
    _objects.clear();
    _setState(DshConnectionState.closed);
    _closeControllers();
  }

  Future<void> _drainClosingLinks() async {
    final closing = _closingLinks.toList();
    _closingLinks.clear();
    for (final future in closing) {
      try {
        await future;
      } on Object {
        // The link is gone either way; close() reports nothing.
      }
    }
  }

  void _closeControllers() {
    if (!_states.isClosed) unawaited(_states.close());
    if (!_hostEvents.isClosed) unawaited(_hostEvents.close());
    if (!_hostReceipts.isClosed) unawaited(_hostReceipts.close());
    if (!_generations.isClosed) unawaited(_generations.close());
  }

  // ---------------------------------------------------------------------------
  // Machine boundary
  // ---------------------------------------------------------------------------

  /// Feeds one input to the core and runs the resulting actions in order.
  ///
  /// A core or action failure tears the mux down for good and rethrows the
  /// original error with its own stack: no fallback machine, no half-open
  /// state, and no reliance on the failed machine during cleanup.
  MuxRejection? _dispatch(MuxInput input) {
    if (_faulted) {
      _releaseInput(input);
      return _faultedRejection(input);
    }
    MuxTurn turn;
    try {
      turn = _machine.step(input);
    } on Object catch (error, stack) {
      _emergencyStop(error);
      Error.throwWithStackTrace(error, stack);
    }
    try {
      _runActions(turn.actions, claim: turn.claim);
    } on Object catch (error, stack) {
      _emergencyStop(error);
      Error.throwWithStackTrace(error, stack);
    }
    return turn.rejection;
  }

  /// Runs one turn's actions in order. [claim] is the turn-level claim decision
  /// (see [MuxTurn.claim]): `false` means the kernel revoked this turn's
  /// ticketed action, so its cleanup still runs but the action itself is
  /// skipped and reports no outcome.
  ///
  /// Each ticketed action claims itself inside its runner, after any payload
  /// resolution / [DshTraceEntry] and immediately before the carrier call, so
  /// tracing can never re-enter between the grant and the call.
  void _runActions(List<MuxAction> actions, {bool? claim}) {
    final revoked = claim == false;
    if (revoked) {
      // Cleanup first: a revoked turn may still carry ReleaseObjects, and a
      // leaked pin would otherwise never be released.
      for (final action in actions) {
        if (action is ReleaseObjects) _releaseRefs(action.refs);
      }
    }
    for (final action in actions) {
      if (revoked && (action is ReleaseObjects || _ticketOf(action) != null)) {
        continue;
      }
      switch (action) {
        case PublishState(:final state):
          _setState(_mapState(state));
        case CommitGeneration(generation: final info):
          _commitGeneration(info);
        case RevokeGeneration(:final number):
          if (_liveNumber == number.toInt()) {
            _liveNumber = null;
            // The Dart reference machine already cleared through its hook;
            // a native machine relies on this projection-side clear.
            if (_currentGeneration != null) _clearProjection();
          }
        case CompleteWaiter(:final waiter, :final generation):
          _waiterTimeouts.remove(waiter.value);
          final completer = _waiters.remove(waiter.value);
          if (completer != null && !completer.isCompleted) {
            completer.complete(_generationFor(generation));
          }
        case FailWaiter(:final waiter, :final error):
          final timeout = _waiterTimeouts.remove(waiter.value);
          final completer = _waiters.remove(waiter.value);
          if (completer != null && !completer.isCompleted) {
            completer.completeError(_waiterError(error, timeout));
          }
        case OpenLink(:final attempt, :final link, :final ticket):
          unawaited(_openLink(attempt, link, ticket));
        case StartLink(:final link, :final ticket):
          _startLink(link, ticket);
        case OpenEvents(:final link, :final stream, :final effect, :final ticket):
          _runOpenEvents(link, stream, effect, ticket);
        case OpenStream(:final link, :final stream, :final endpoint, :final payload, :final effect, :final ticket):
          _runOpenStream(link, stream, endpoint, payload, effect, ticket);
        case SendItem(:final link, :final stream, :final value, :final effect, :final ticket):
          _runSendItem(link, stream, value, effect, ticket);
        case EndUplink(:final link, :final stream, :final effect, :final ticket):
          _runEndUplink(link, stream, effect, ticket);
        case CancelStream(:final link, :final stream, :final effect, :final ticket):
          _runCancelStream(link, stream, effect, ticket);
        case CloseLink(:final link, :final code, :final reason, :final ticket):
          if (ticket == null || _claim(ticket)) {
            final target = _links.remove(link.value);
            _eventsStreamIds.remove(link.value);
            if (target != null) _closingLinks.add(target.close(code, reason));
          }
        case DeliverItem(:final stream, :final value):
          _streams[stream.value]?._add(_resolvePayload(value));
        case FinishStream(:final stream):
          _streams.remove(stream.value)?._finish();
        case FailStream(:final stream, :final error):
          // Resolve before dropping the stream: if the error names a released
          // ref this throws, and the stream must still be reachable so the
          // emergency stop can close its controller.
          final failure = _error(error);
          _streams.remove(stream.value)?._fail(failure);
        case SampleJitter(:final jitter):
          _dispatch(
            JitterSampled(_monotonicMicros(), jitter: jitter, sample: _random.nextDouble()),
          );
        case ArmTimer(:final timer, :final deadlineMicros):
          _armTimer(timer, deadlineMicros);
        case CancelTimer(:final timer):
          _timers.remove(timer.value)?.cancel();
        case PublishGeneration(:final generation, :final ticket):
          if (ticket == null || _claim(ticket)) {
            if (!_generations.isClosed) {
              _generations.add(_generationFor(generation));
            }
            if (ticket != null) _dispatch(ActionDone(_monotonicMicros(), ticket));
          }
        case PublishHostEvent(:final event, :final ticket):
          if (ticket == null || _claim(ticket)) {
            _publishParsedHostEvent(_objects.lookup(event) as HostEvent);
            if (ticket != null) _dispatch(ActionDone(_monotonicMicros(), ticket));
          }
        case ReleaseObjects(:final refs):
          _releaseRefs(refs);
      }
    }
  }

  /// The ticket a ticketed action carries, or `null` when it is unticketed.
  int? _ticketOf(MuxAction action) => switch (action) {
    OpenLink(:final ticket) => ticket,
    StartLink(:final ticket) => ticket,
    OpenEvents(:final ticket) => ticket,
    CloseLink(:final ticket) => ticket,
    OpenStream(:final ticket) => ticket,
    SendItem(:final ticket) => ticket,
    EndUplink(:final ticket) => ticket,
    CancelStream(:final ticket) => ticket,
    PublishGeneration(:final ticket) => ticket,
    PublishHostEvent(:final ticket) => ticket,
    _ => null,
  };

  void _releaseRefs(Iterable<MuxObjectRef> refs) {
    for (final ref in refs) {
      if (_objects.contains(ref)) _objects.release(ref);
    }
  }

  /// Asks the core to claim [ticket] exactly once, immediately before the
  /// carrier call. Returns `true` when the grant succeeded. A revoked or faulted
  /// claim returns `false`; the caller then skips its action and reports no
  /// outcome. Uses the same fault path as [_dispatch].
  bool _claim(int ticket) {
    if (_faulted) return false;
    MuxTurn turn;
    try {
      turn = _machine.step(ClaimAction(_monotonicMicros(), ticket));
    } on Object catch (error, stack) {
      _emergencyStop(error);
      Error.throwWithStackTrace(error, stack);
    }
    try {
      _runActions(turn.actions, claim: turn.claim);
    } on Object catch (error, stack) {
      _emergencyStop(error);
      Error.throwWithStackTrace(error, stack);
    }
    return turn.claim == true;
  }

  void _publishParsedHostEvent(HostEvent event) {
    switch (event) {
      case ApprovalRequestedEvent(:final request):
        _pendingRequests[request.eventId] = event;
      case UserQuestionRequestedEvent(:final request):
        _pendingRequests[request.eventId] = event;
      case HostRequestCancelledEvent(:final eventId):
        _pendingRequests.remove(eventId);
      case UnknownHostEvent(:final eventId?):
        _pendingRequests[eventId] = event;
      case HostReadyEvent():
      case SessionAddedEvent():
      case SessionRemovedEvent():
      case SessionStatusEvent():
      case SessionActivityEvent():
      case SessionErrorEvent():
      case CredentialUpdatedEvent():
      case SettingsUpdatedEvent():
      case UnknownHostEvent():
        break;
    }
    _publishHostEvent(event);
  }

  void _runOpenEvents(MuxLinkToken link, MuxStreamId stream, MuxEffectToken effect, int? ticket) {
    final target = _links[link.value];
    if (target == null) {
      _dispatch(
        IoOutcome(
          _monotonicMicros(),
          effect: effect,
          status: MuxIoStatus.failed,
          failure: const MuxError(kind: MuxErrorKind.carrierLost, message: 'link is gone'),
        ),
      );
      return;
    }
    final payload = <String, Object?>{'args': <String, Object?>{}};
    _traceFrame({
      'type': 'open',
      'streamId': stream.value,
      'endpoint': hostEventsEndpoint,
      'payload': payload,
    });
    if (ticket != null && !_claim(ticket)) return;
    target.open(stream.value, hostEventsEndpoint, payload);
    _dispatch(IoOutcome(_monotonicMicros(), effect: effect, status: MuxIoStatus.ok));
  }

  void _runOpenStream(
    MuxLinkToken link,
    MuxStreamId stream,
    String endpoint,
    MuxObjectRef payload,
    MuxEffectToken effect,
    int? ticket,
  ) {
    final target = _links[link.value];
    if (target == null) {
      _dispatch(
        IoOutcome(
          _monotonicMicros(),
          effect: effect,
          status: MuxIoStatus.failed,
          failure: const MuxError(kind: MuxErrorKind.carrierLost, message: 'link is gone'),
        ),
      );
      return;
    }
    final body = _resolvePayload(MuxPayloadRef(payload));
    final framePayload = body is Map<String, Object?>
        ? body
        : <String, Object?>{'args': <String, Object?>{}};
    _traceFrame({
      'type': 'open',
      'streamId': stream.value,
      'endpoint': endpoint,
      'payload': framePayload,
    });
    if (ticket != null && !_claim(ticket)) return;
    target.open(stream.value, endpoint, framePayload);
    _dispatch(IoOutcome(_monotonicMicros(), effect: effect, status: MuxIoStatus.ok));
  }

  void _runSendItem(MuxLinkToken link, MuxStreamId stream, MuxObjectRef value, MuxEffectToken effect, int? ticket) {
    final target = _links[link.value];
    if (target == null) {
      _dispatch(
        IoOutcome(
          _monotonicMicros(),
          effect: effect,
          status: MuxIoStatus.failed,
          failure: const MuxError(kind: MuxErrorKind.carrierLost, message: 'link is gone'),
        ),
      );
      return;
    }
    final item = _resolvePayload(MuxPayloadRef(value));
    _traceFrame({'type': 'item', 'streamId': stream.value, 'value': item});
    if (ticket != null && !_claim(ticket)) return;
    target.sendItem(stream.value, item);
    _dispatch(IoOutcome(_monotonicMicros(), effect: effect, status: MuxIoStatus.ok));
  }

  void _runEndUplink(MuxLinkToken link, MuxStreamId stream, MuxEffectToken effect, int? ticket) {
    final target = _links[link.value];
    if (target == null) {
      _dispatch(
        IoOutcome(
          _monotonicMicros(),
          effect: effect,
          status: MuxIoStatus.failed,
          failure: const MuxError(kind: MuxErrorKind.carrierLost, message: 'link is gone'),
        ),
      );
      return;
    }
    _traceFrame({'type': 'end', 'streamId': stream.value});
    if (ticket != null && !_claim(ticket)) return;
    target.endUplink(stream.value);
    _dispatch(IoOutcome(_monotonicMicros(), effect: effect, status: MuxIoStatus.ok));
  }

  void _runCancelStream(MuxLinkToken link, MuxStreamId stream, MuxEffectToken effect, int? ticket) {
    final target = _links[link.value];
    if (target != null) {
      _traceFrame({'type': 'cancel', 'streamId': stream.value});
      if (ticket != null && !_claim(ticket)) return;
      target.cancel(stream.value);
    }
    _dispatch(IoOutcome(_monotonicMicros(), effect: effect, status: MuxIoStatus.ok));
  }

  Future<void> _openLink(MuxAttemptToken attempt, MuxLinkToken link, int? ticket) async {
    if (ticket != null && !_claim(ticket)) return;
    final DshMuxLink opened;
    try {
      opened = await carrier.openLink(options);
    } on Object catch (error) {
      if (_faulted || _closed) return;
      _lastError = error;
      _dispatch(LinkOpenFailed(_monotonicMicros(), attempt: attempt, failure: _machineError(error)));
      return;
    }
    if (_faulted || _closed) {
      unawaited(opened.close(1000, 'mux closed'));
      return;
    }
    _links[link.value] = opened;
    _dispatch(LinkOpened(_monotonicMicros(), attempt: attempt, link: link));
  }

  void _startLink(MuxLinkToken link, int? ticket) {
    final target = _links[link.value];
    if (target == null) return;
    if (ticket != null && !_claim(ticket)) return;
    final eventsId = uuidV4();
    _eventsStreamIds[link.value] = eventsId;
    // Frames the link delivers synchronously inside `start` are queued: the
    // core only learns the `$events` id from `LinkStarted`, and a re-entrant
    // frame before that would be routed as an unknown logical stream.
    final queued = <void Function()>[];
    _startingLinks[link.value] = queued;
    try {
      target.start(
        onFrame: (frame) {
          if (_startingLinks.containsKey(link.value)) {
            queued.add(() => _onLinkFrame(link, frame));
          } else {
            _onLinkFrame(link, frame);
          }
        },
        onLost: (failure, cause) {
          if (_startingLinks.containsKey(link.value)) {
            queued.add(() => _onLinkLost(link, failure, cause));
          } else {
            _onLinkLost(link, failure, cause);
          }
        },
      );
    } on Object catch (error) {
      _startingLinks.remove(link.value);
      _lastError = error;
      _dispatch(LinkLost(_monotonicMicros(), link: link, failure: _machineError(error)));
      return;
    }
    _dispatch(
      LinkStarted(_monotonicMicros(), link: link, eventsStreamId: MuxStreamId(eventsId)),
    );
    _startingLinks.remove(link.value);
    for (final deliver in queued) {
      if (_faulted || _closed) break;
      deliver();
    }
  }

  void _onLinkLost(MuxLinkToken link, DshCarrierLostException failure, Object? cause) {
    if (_faulted) return;
    _lastError = cause ?? failure;
    _links.remove(link.value);
    _eventsStreamIds.remove(link.value);
    _dispatch(
      LinkLost(
        _monotonicMicros(),
        link: link,
        failure: MuxError(kind: MuxErrorKind.carrierLost, message: failure.message),
      ),
    );
  }

  /// Parses one link frame into the machine's frame vocabulary. The parsed
  /// `$events` [HostEvent] stays in Dart behind a [MuxObjectRef].
  void _onLinkFrame(MuxLinkToken link, Map<String, Object?> frame) {
    if (_faulted) return;
    final streamId = asString(frame['streamId']);
    if (streamId == null) return;
    final MuxStreamId stream = MuxStreamId(streamId);
    final isEvents = _eventsStreamIds[link.value] == streamId;
    switch (asString(frame['type'])) {
      case 'item':
        final value = frame['value'];
        if (isEvents) {
          final event = HostEvent.fromFrame(value);
          _dispatch(
            FrameReceived(
              _monotonicMicros(),
              link: link,
              stream: stream,
              frame: MuxHostFrame(_hostEvent(event)),
            ),
          );
          return;
        }
        _dispatch(
          FrameReceived(
            _monotonicMicros(),
            link: link,
            stream: stream,
            frame: MuxItemFrame(MuxPayloadRef(_objects.retain(value))),
          ),
        );
      case 'end':
        _dispatch(FrameReceived(_monotonicMicros(), link: link, stream: stream, frame: const MuxEndFrame()));
      case 'error':
        final raw = asMapOrEmpty(frame['error']);
        _dispatch(
          FrameReceived(
            _monotonicMicros(),
            link: link,
            stream: stream,
            frame: MuxErrorFrame(
              MuxError(
                kind: MuxErrorKind.remote,
                message: asString(raw['message']) ?? 'Host returned an error without a message',
                code: asString(raw['code']) ?? 'unknown',
                details: MuxPayloadRef(_objects.retain(asMapOrEmpty(raw['details']))),
              ),
            ),
          ),
        );
      default:
        // Legacy `DshMux` ignored unknown frame types on logical streams;
        // `$events` treats them as the stream ending (4003 close).
        if (isEvents) {
          _dispatch(
            FrameReceived(_monotonicMicros(), link: link, stream: stream, frame: const MuxEndFrame()),
          );
        }
    }
  }

  MuxHostEvent _hostEvent(HostEvent event) {
    final MuxObjectRef ref = _objects.retain(event);
    switch (event) {
      case HostReadyEvent(:final clientId, :final home):
        return MuxHostEvent(
          eventRef: ref,
          kind: MuxHostEventKind.ready,
          ready: MuxReadyInfo(clientId: clientId, home: home),
        );
      case ApprovalRequestedEvent(:final request):
        return MuxHostEvent(
          eventRef: ref,
          kind: MuxHostEventKind.approvalRequest,
          requestId: MuxRequestId(request.eventId),
        );
      case UserQuestionRequestedEvent(:final request):
        return MuxHostEvent(
          eventRef: ref,
          kind: MuxHostEventKind.userQuestionRequest,
          requestId: MuxRequestId(request.eventId),
        );
      case HostRequestCancelledEvent(:final eventId):
        return MuxHostEvent(
          eventRef: ref,
          kind: MuxHostEventKind.requestCancelled,
          requestId: MuxRequestId(eventId),
        );
      case UnknownHostEvent(:final eventId?):
        return MuxHostEvent(
          eventRef: ref,
          kind: MuxHostEventKind.pendingUnknown,
          requestId: MuxRequestId(eventId),
        );
      default:
        return MuxHostEvent(eventRef: ref, kind: MuxHostEventKind.other);
    }
  }

  // ---------------------------------------------------------------------------
  // Projections
  // ---------------------------------------------------------------------------

  /// Ledger hook used by [DartMuxMachine]: commits through the injected
  /// [MuxReadyState] so [MuxEventProvenance] keeps the exact instance.
  int _commitReadyFromLedger(String clientId, String home) {
    final committed = _readyState.commit(clientId, home);
    _currentGeneration = committed;
    _lastReadyNumber = committed.number;
    return committed.number;
  }

  /// Ledger hook used by [DartMuxMachine] on link loss/close. The machine emits
  /// [RevokeGeneration] right after, which is a no-op once this cleared.
  void _clearReadyFromLedger() {
    _currentGeneration = null;
    _readyState.clear();
  }

  /// Projection of one accepted generation. A native machine reports the
  /// number it owns; the shell then commits its own [MuxReadyState] so the
  /// public [generation] instance stays identical for its lifetime.
  void _commitGeneration(MuxGenerationInfo info) {
    final projected = _currentGeneration;
    if (projected == null || projected.number != info.number.toInt()) {
      final committed = _readyState.commit(info.clientId, info.home);
      _currentGeneration = committed;
      _lastReadyNumber = committed.number;
    }
    _liveNumber = info.number.toInt();
    _pendingRequests.clear();
  }

  void _clearProjection() {
    _currentGeneration = null;
    _readyState.clear();
  }

  /// The exact Dart [MuxGeneration] instance for [info]. [CommitGeneration]
  /// normally ran earlier in the same batch, so this returns that instance;
  /// a machine that completes a waiter without a preceding commit still gets a
  /// stable projection rather than a fresh object per waiter.
  MuxGeneration _generationFor(MuxGenerationInfo info) {
    final projected = _currentGeneration;
    if (projected != null && projected.number == info.number.toInt()) return projected;
    _commitGeneration(info);
    return _currentGeneration!;
  }

  void _setState(DshConnectionState next) {
    if (_state == next) return;
    _state = next;
    if (!_states.isClosed) _states.add(next);
  }

  DshConnectionState _mapState(MuxConnectionState state) => switch (state) {
    MuxConnectionState.idle => DshConnectionState.idle,
    MuxConnectionState.connecting => DshConnectionState.connecting,
    MuxConnectionState.connected => DshConnectionState.connected,
    MuxConnectionState.reconnecting => DshConnectionState.reconnecting,
    MuxConnectionState.unauthorized => DshConnectionState.unauthorized,
    MuxConnectionState.closed => DshConnectionState.closed,
  };

  // ---------------------------------------------------------------------------
  // Timers, refs, errors
  // ---------------------------------------------------------------------------

  void _armTimer(MuxTimerToken timer, int deadlineMicros) {
    _timers.remove(timer.value)?.cancel();
    final delay = deadlineMicros - _monotonicMicros();
    _timers[timer.value] = Timer(
      delay <= 0 ? Duration.zero : Duration(microseconds: delay),
      () {
        _timers.remove(timer.value);
        if (_faulted || _closed) return;
        _dispatch(TimerFired(_monotonicMicros(), timer));
      },
    );
  }

  /// Resolves the Dart value behind [payload] while the machine is alive.
  ///
  /// [MuxPayloadAbsent] keeps the legacy "no value" projection: a missing open
  /// payload falls back to empty args and an absent delivered item is null. A
  /// [MuxPayloadRef] must still be in the table, so a released or never-retained
  /// ref is a machine-lifecycle failure: [MuxObjectTable.lookup] throws instead
  /// of the shell inventing a null payload, and the surrounding `_dispatch`
  /// turns that throw into the permanent emergency stop before any wire call.
  Object? _resolvePayload(MuxPayload payload) {
    if (payload is! MuxPayloadRef) return null;
    return _objects.lookup(payload.ref);
  }

  /// Maps a core failure to the Dart exception the public API has always
  /// thrown, preferring the original object the shell retained as the cause.
  ///
  /// Both refs are resolved strictly before the cause short-circuit: a released
  /// `details`/`cause` ref is a lifecycle failure even when the other one would
  /// have answered, so it can never leak past this point unreported.
  DshException _error(MuxError error) {
    final cause = _resolvePayload(error.cause);
    final details = _resolvePayload(error.details);
    if (cause is DshException) return cause;
    return switch (error.kind) {
      MuxErrorKind.closed => DshClosedException(error.message),
      MuxErrorKind.transport => DshTransportException(error.message, cause),
      MuxErrorKind.protocol => DshProtocolException(error.message),
      MuxErrorKind.carrierLost => DshCarrierLostException(error.message),
      MuxErrorKind.remote => DshRemoteException(
        error.code ?? 'unknown',
        error.message,
        details is Map<String, Object?> ? details : const <String, Object?>{},
      ),
      MuxErrorKind.http => DshHttpException(error.httpStatus ?? 0, error.message),
      MuxErrorKind.refused => DshCarrierRefusedException(error.code ?? 'unknown', error.message),
      MuxErrorKind.unknown => DshTransportException(error.message, cause),
    };
  }

  DshException _waiterError(MuxError error, Duration? timeout) {
    if (timeout != null && error.code == 'mux/waiter-timeout') {
      return DshTransportException('no ready Host generation within $timeout', _lastError);
    }
    return _error(error);
  }

  /// Describes a carrier failure for the core without stringifying it. The
  /// original exception stays in Dart as [DshMux.lastError]; the remote
  /// `details` map and a transport `cause` (both needed to rebuild the public
  /// exception verbatim) cross through the object table by reference, never as
  /// string/JSON and never cloned.
  MuxError _machineError(Object error) {
    switch (error) {
      case DshHttpException(:final statusCode):
        return MuxError(kind: MuxErrorKind.http, message: error.message, httpStatus: statusCode);
      case DshCarrierRefusedException(:final code):
        return MuxError(kind: MuxErrorKind.refused, message: error.message, code: code);
      case DshRemoteException(:final code):
        return MuxError(
          kind: MuxErrorKind.remote,
          message: error.message,
          code: code,
          details: MuxPayloadRef(_objects.retain(error.details)),
        );
      case DshProtocolException():
        return MuxError(kind: MuxErrorKind.protocol, message: error.message);
      case DshCarrierLostException():
        return MuxError(kind: MuxErrorKind.carrierLost, message: error.message);
      case DshClosedException():
        return MuxError(kind: MuxErrorKind.closed, message: error.message);
      case DshTransportException(:final cause):
        return MuxError(
          kind: MuxErrorKind.transport,
          message: error.message,
          cause: cause == null ? MuxPayload.absent : MuxPayloadRef(_objects.retain(cause)),
        );
      default:
        return MuxError(kind: MuxErrorKind.unknown, message: '$error');
    }
  }

  /// Releases refs that arrived after the machine is gone, so a late carrier
  /// callback cannot leak retained Dart objects.
  void _releaseInput(MuxInput input) {
    switch (input) {
      case OpenStreamRequested(:final payload):
        _releaseRef(payload);
      case SendItemRequested(:final value):
        _releaseRef(value);
      case ResolvePendingRequest(:final cancelledEvent):
        _releaseRef(cancelledEvent);
      case LinkOpenFailed(:final failure):
        _releaseErrorRefs(failure);
      case LinkLost(:final failure):
        _releaseErrorRefs(failure);
      case FrameReceived(:final frame):
        switch (frame) {
          case MuxItemFrame(value: MuxPayloadRef(:final ref)):
            _releaseRef(ref);
          case MuxItemFrame():
            break;
          case MuxErrorFrame(:final error):
            _releaseErrorRefs(error);
          case MuxHostFrame(:final event):
            _releaseRef(event.eventRef);
          case MuxEndFrame():
            break;
        }
      default:
        break;
    }
  }

  void _releaseErrorRefs(MuxError error) {
    if (error.details case MuxPayloadRef(:final ref)) _releaseRef(ref);
    if (error.cause case MuxPayloadRef(:final ref)) _releaseRef(ref);
  }

  void _releaseRef(MuxObjectRef ref) {
    if (_objects.contains(ref)) _objects.release(ref);
  }

  MuxRejection? _faultedRejection(MuxInput input) => switch (input) {
    OpenStreamRequested() => MuxRejection.muxClosed,
    SendItemRequested() =>
      carrier.supportsUplink ? MuxRejection.streamClosed : MuxRejection.unsupportedUplink,
    _ => null,
  };

  /// Tears the mux down for good after a core/action failure. Every step is
  /// best-effort and independent of the failed machine; the caller rethrows the
  /// original error with its own stack.
  void _emergencyStop(Object error) {
    if (_faulted) return;
    _faulted = true;
    _closed = true;
    _lastError = error;
    for (final timer in _timers.values) {
      timer.cancel();
    }
    _timers.clear();
    for (final link in _links.values) {
      try {
        unawaited(link.close(4002, 'mux state failure'));
      } on Object {
        // Best effort only; the link is already unreachable.
      }
    }
    _links.clear();
    _eventsStreamIds.clear();
    _startingLinks.clear();
    const failure = DshClosedException('mux failed: internal state error');
    for (final stream in _streams.values.toList()) {
      try {
        stream._fail(failure);
      } on Object {
        // A controller failure must not mask the original error.
      }
    }
    _streams.clear();
    for (final completer in _waiters.values) {
      if (!completer.isCompleted) completer.completeError(failure);
    }
    _waiters.clear();
    _waiterTimeouts.clear();
    _pendingRequests.clear();
    _objects.clear();
    try {
      _readyState.clear();
    } on Object {
      // An injected ledger must not mask the original error either.
    }
    _currentGeneration = null;
    _liveNumber = null;
    _setState(DshConnectionState.closed);
    _closeControllers();
  }

  // ---------------------------------------------------------------------------
  // Outgoing frames
  // ---------------------------------------------------------------------------

  /// Records an outgoing frame for carriers that do not trace themselves.
  void _traceFrame(Map<String, Object?> frame) {
    if (carrier is DshHttpCarrier) return; // traced by the WebSocket link
    carrier.tracer?.call(DshTraceEntry('out', 'mux', frame));
  }
}

/// One logical stream on the mux.
///
/// [items] emits each `item` value, closes on `end`, and fails with
/// [DshRemoteException] on an `error` frame or [DshCarrierLostException] when
/// the socket drops. Cancelling the subscription sends `cancel`.
class MuxStream {
  MuxStream._(this._mux, this.streamId, this.endpoint) {
    _controller = StreamController<Object?>(onCancel: () => cancel());
  }

  final DshMux _mux;
  final String streamId;
  final String endpoint;
  late final StreamController<Object?> _controller;
  bool _terminal = false;

  Stream<Object?> get items => _controller.stream;
  bool get isClosed => _terminal;

  /// Whether this stream's carrier supports uplink items ([send],
  /// [endUplink]). Remote tunnels do not.
  bool get supportsUplink => _mux.carrier.supportsUplink;

  /// Queues one uplink item (endpoints that read `ctx.invocation.uplink()`).
  ///
  /// Throws [UnsupportedError] when the carrier has no uplink (remote
  /// tunnels), [StateError] when the stream is closed.
  void send(Object? value) {
    if (!supportsUplink) {
      throw UnsupportedError('uplink items are not supported by the ${_mux.carrier.kind} carrier');
    }
    if (isClosed) throw StateError('stream $endpoint is closed');
    final rejection = _mux._sendItem(streamId, value);
    if (rejection != null) throw _mux._rejectionError(rejection, endpoint);
  }

  /// Half-closes the uplink (a no-op on carriers without uplink).
  void endUplink() {
    if (isClosed || !supportsUplink) return;
    _mux._endUplink(streamId);
  }

  /// Stops the stream: sends `cancel` unless the Host already finished it.
  Future<void> cancel() async {
    if (isClosed) return;
    _mux._cancelStream(streamId);
  }

  void _add(Object? value) {
    if (_terminal || _controller.isClosed) return;
    _controller.add(value);
  }

  void _finish() {
    if (_terminal) return;
    _terminal = true;
    if (!_controller.isClosed) unawaited(_controller.close());
  }

  void _fail(Object error) {
    if (_terminal) return;
    _terminal = true;
    if (_controller.isClosed) return;
    _controller.addError(error);
    unawaited(_controller.close());
  }
}

extension on DshMux {
  MuxRejection? _sendItem(String streamId, Object? value) {
    if (_closed) {
      return carrier.supportsUplink ? MuxRejection.streamClosed : MuxRejection.unsupportedUplink;
    }
    return _dispatch(
      SendItemRequested(
        _monotonicMicros(),
        stream: MuxStreamId(streamId),
        value: _objects.retain(value),
      ),
    );
  }

  void _endUplink(String streamId) {
    _dispatch(EndUplinkRequested(_monotonicMicros(), stream: MuxStreamId(streamId)));
  }

  void _cancelStream(String streamId) {
    if (_faulted) {
      _streams.remove(streamId)?._finish();
      return;
    }
    _dispatch(CancelStreamRequested(_monotonicMicros(), stream: MuxStreamId(streamId)));
  }

  Object _rejectionError(MuxRejection rejection, String endpoint) => switch (rejection) {
    MuxRejection.unsupportedUplink =>
      UnsupportedError('uplink items are not supported by the ${carrier.kind} carrier'),
    MuxRejection.streamClosed ||
    MuxRejection.muxClosed => StateError('stream $endpoint is closed'),
  };
}
