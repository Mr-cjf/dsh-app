import 'package:dsh_client/dsh_client.dart';
import 'package:test/test.dart';

import 'support/mux_machine_scenarios.dart';

/// Regression tests for the thin Dart execution layer over a scripted
/// [MuxMachine]. Every decision below is the script's, so anything the shell
/// decides on its own (minting generations, replaying an open, finishing a
/// stream early) shows up as a wrong observation.
void main() {
  late List<String> wire;

  setUp(() => wire = <String>[]);

  /// Lets every async hop of the shell (link open, controller delivery) run.
  Future<void> settle([int rounds = 20]) async {
    for (var i = 0; i < rounds; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  DshMux build(
    ScriptedCarrier carrier,
    MuxTurn Function(ScriptedMuxMachine machine, MuxInput input) script, {
    MuxOptions options = const MuxOptions(),
  }) {
    return DshMux(
      carrier,
      options: options,
      machineFactory: (MuxMachineConfig config) =>
          ScriptedMuxMachine(config, script),
    );
  }

  test('readyState and machineFactory together are an ArgumentError', () {
    expect(
      () => DshMux(
        ScriptedCarrier(log: wire),
        readyState: DartMuxReadyState(),
        machineFactory: (MuxMachineConfig config) =>
            ScriptedMuxMachine(config, (machine, input) => turn()),
      ),
      throwsArgumentError,
    );
  });

  test('a failing factory rethrows without leaving a half-built mux', () {
    expect(
      () => DshMux(
        ScriptedCarrier(log: wire),
        machineFactory: (MuxMachineConfig config) =>
            throw StateError('no machine for you'),
      ),
      throwsStateError,
    );
  });

  test('a throwing step is an emergency stop: every resource ends closed',
      () async {
    final carrier = ScriptedCarrier(log: wire);
    final script = _Script();
    script.onSendItem = (input) => throw StateError('script exploded');
    final mux = build(carrier, script.call);

    final ready = mux.ready(timeout: const Duration(seconds: 30));
    final readyFailure = expectLater(ready, throwsA(isA<DshClosedException>()));

    final stream = mux.open('/broken', const <String, Object?>{});
    final items = <Object?>[];
    final itemErrors = <Object>[];
    stream.items.listen(items.add, onError: itemErrors.add);
    await settle();
    expect(stream.isClosed, isFalse);

    expect(() => stream.send('boom'), throwsA(isA<StateError>()));
    // The emergency stop fails the stream and closes its controller; delivery
    // is asynchronous, so let those events land before asserting.
    await settle();

    expect(mux.state, DshConnectionState.closed);
    expect(mux.generation, isNull);
    expect(stream.isClosed, isTrue);
    expect(itemErrors, hasLength(1));
    expect(items, isEmpty);

    // The physical link is closed, no replacement machine was built, and the
    // broken one is never consulted again.
    expect(carrier.lastLink.closes.single.$1, 4002, reason: 'emergency close');
    expect(script.machine!.disposed, isFalse);
    expect(script.machine!.disposes, 0);
    expect(() => mux.open('/again', const <String, Object?>{}),
        throwsA(isA<DshClosedException>()));

    await readyFailure;
    await mux.close();
  });

  test(r'a synchronous ready inside open($events) re-enters and commits once',
      () async {
    final carrier = ScriptedCarrier(log: wire)
      ..configureLink = (link) => link.onOpen = (opened, streamId, frame) {
            if (frame['endpoint'] == hostEventsEndpoint) opened.ready();
          };
    final script = _Script();
    final mux = build(carrier, script.call);

    final generations = <MuxGeneration>[];
    final receipts = <MuxEventReceipt>[];
    final events = <HostEvent>[];
    final order = <String>[];
    mux.generations.listen((generation) {
      generations.add(generation);
      order.add('generation');
    });
    mux.hostEventReceipts.listen((receipt) {
      receipts.add(receipt);
      order.add('receipt');
    });
    mux.hostEvents.listen((event) {
      events.add(event);
      order.add('event');
    });

    final ready = mux.ready(timeout: const Duration(seconds: 1));
    mux.open('/first', const <String, Object?>{});
    final generation = await ready;
    await settle();

    expect(generation.number, 1);
    expect(generations.single, same(generation));
    expect(identical(mux.generation, generation), isTrue);
    expect(mux.lastReadyGenerationNumber, 1);
    expect(receipts.single.provenance.current, isTrue);
    expect(identical(mux.provenanceFor(events.single), receipts.single.provenance),
        isTrue);
    // The ready frame arrived inside the `$events` open call, so the commit
    // happened before that open reported its outcome.
    expect(order.take(3), <String>['generation', 'receipt', 'event']);
    expect(script.machine!.ofType<FrameReceived>().first.frame,
        isA<MuxHostFrame>());
    expect(wire.where((entry) => entry == 'open:$hostEventsEndpoint'),
        hasLength(1));

    await mux.close();
    expect(mux.generation, isNull);
    expect(mux.lastReadyGenerationNumber, 1);
  });

  test('a repeated ready is a host event and never a new generation',
      () async {
    final carrier = ScriptedCarrier(log: wire);
    final script = _Script();
    final mux = build(carrier, script.call);

    final ready = mux.ready(timeout: const Duration(seconds: 1));
    mux.open('/first', const <String, Object?>{});
    await settle();
    carrier.lastLink.ready();
    final generation = await ready;
    await settle();
    final events = <HostEvent>[];
    mux.hostEvents.listen(events.add);

    carrier.lastLink.ready();
    await settle();

    expect(events, hasLength(1));
    expect(events.single, isA<HostReadyEvent>());
    expect(mux.lastReadyGenerationNumber, 1);
    expect(identical(mux.generation, generation), isTrue);

    await mux.close();
  });

  test('cancelling before ready sends no wire cancel; an online cancel once',
      () async {
    final carrier = ScriptedCarrier(log: wire);
    final script = _Script();
    final mux = build(carrier, script.call);

    final pending = mux.open('/pending', const <String, Object?>{});
    await settle();
    // The link is up but no ready has arrived, so the open is still pending.
    expect(mux.generation, isNull);
    await pending.cancel();
    await settle();
    expect(pending.isClosed, isTrue);
    expect(carrier.lastLink.cancels, isEmpty);
    expect(wire.where((entry) => entry.startsWith('cancel:')), isEmpty);

    final ready = mux.ready(timeout: const Duration(seconds: 1));
    carrier.lastLink.ready();
    await ready;
    await settle();

    final live = mux.open('/live', const <String, Object?>{});
    await settle();
    expect(live.isClosed, isFalse);

    await live.cancel();
    await settle();
    expect(carrier.lastLink.cancels, <String>[live.streamId]);
    expect(live.isClosed, isTrue);

    // A second cancel is a local no-op: the wire cancel happened exactly once.
    await live.cancel();
    await settle();
    expect(carrier.lastLink.cancels, hasLength(1));

    await mux.close();
  });

  test('half-close keeps the downlink and hands payloads over by ref',
      () async {
    final carrier = ScriptedCarrier(log: wire);
    final script = _Script();
    final mux = build(carrier, script.call);

    final ready = mux.ready(timeout: const Duration(seconds: 1));
    final stream = mux.open('/down', const <String, Object?>{});
    await settle();
    carrier.lastLink.ready();
    await ready;
    await settle();

    final items = <Object?>[];
    stream.items.listen(items.add);
    final link = carrier.lastLink;

    link.item(stream.streamId, <String, Object?>{'n': 1});
    await settle();
    expect(items, <Object?>[
      <String, Object?>{'n': 1},
    ]);

    stream.endUplink();
    await settle();
    expect(link.endedUplinks, <String>[stream.streamId]);

    // Ending the uplink does not end the downlink.
    link.item(stream.streamId, <String, Object?>{'n': 2});
    await settle();
    expect(items, hasLength(2));
    expect(stream.isClosed, isFalse);

    link.end(stream.streamId);
    await settle();
    expect(stream.isClosed, isTrue);
    expect(wire.where((entry) => entry.startsWith('cancel:')), isEmpty);

    await mux.close();
  });

  test('a retired link cannot revive a stream and dispatched opens never replay',
      () async {
    final carrier = ScriptedCarrier(log: wire);
    final script = _Script();
    final mux = build(carrier, script.call);

    final ready = mux.ready(timeout: const Duration(seconds: 1));
    final stream = mux.open('/replay', const <String, Object?>{});
    await settle();
    carrier.lastLink.ready();
    await ready;
    await settle();

    final items = <Object?>[];
    final errors = <Object>[];
    stream.items.listen(items.add, onError: errors.add);
    final retired = carrier.lastLink;
    expect(retired.openedEndpoints.where((e) => e == '/replay'), hasLength(1));

    retired.lose();
    await settle();
    expect(mux.generation, isNull);
    expect(mux.state, DshConnectionState.idle);

    // A frame from the retired link is dropped by the machine; the shell must
    // not resurrect the stream, mint a generation, or open anything again.
    retired.item(stream.streamId, <String, Object?>{'stale': true});
    await settle();
    expect(items, isEmpty);
    expect(mux.generation, isNull);
    expect(retired.openedEndpoints.where((e) => e == '/replay'), hasLength(1));
    expect(carrier.links, hasLength(1));

    await mux.close();
  });
}

/// A scripted MuxMachine body that mirrors the reference machine's decisions
/// only as far as these scenarios need: it owns phase/generation/pending state
/// and tells the shell exactly what to do.
class _Script {
  int _effect = 0;
  int _attempt = 0;
  int _link = 0;
  int _generation = 0;
  bool _opening = false;
  MuxLinkToken? _liveLink;
  ScriptedMuxMachine? machine;

  final List<OpenStreamRequested> _pendingOpens = <OpenStreamRequested>[];
  final Map<int, MuxStreamId> _openEffects = <int, MuxStreamId>{};
  final Set<String> _openedStreams = <String>{};
  final Set<int> _completedWaiters = <int>{};

  void Function(SendItemRequested input)? onSendItem;

  MuxEffectToken _nextEffect() => MuxEffectToken(++_effect);

  MuxTurn call(ScriptedMuxMachine mux, MuxInput input) {
    machine = mux;

    if (input is ReadyRequested) {
      // A ready without a link starts the very first attempt, like the
      // reference machine's `_ensureAttempt`.
      if (_liveLink == null && !_opening) {
        _opening = true;
        return turn(<MuxAction>[
          OpenLink(
            attempt: MuxAttemptToken(++_attempt),
            link: MuxLinkToken(++_link),
            effect: _nextEffect(),
          ),
        ]);
      }
      return turn();
    }

    if (input is OpenStreamRequested) {
      _pendingOpens.add(input);
      if (_liveLink != null) return turn(_flushOpens());
      if (!_opening) {
        _opening = true;
        return turn(<MuxAction>[
          OpenLink(
            attempt: MuxAttemptToken(++_attempt),
            link: MuxLinkToken(++_link),
            effect: _nextEffect(),
          ),
        ]);
      }
      return turn();
    }

    if (input is LinkOpened) {
      _opening = false;
      _liveLink = input.link;
      return turn(<MuxAction>[
        StartLink(link: input.link, effect: _nextEffect()),
      ]);
    }

    if (input is LinkStarted) {
      return turn(<MuxAction>[
        OpenEvents(
          link: input.link,
          stream: input.eventsStreamId,
          effect: _nextEffect(),
        ),
      ]);
    }

    if (input is FrameReceived) return _onFrame(input);

    if (input is IoOutcome) {
      final stream = _openEffects.remove(input.effect.value);
      if (stream != null && input.status == MuxIoStatus.ok) {
        _openedStreams.add(stream.value);
      }
      return turn();
    }

    if (input is SendItemRequested) {
      onSendItem?.call(input);
      final link = _liveLink;
      if (link == null) {
        return turn(<MuxAction>[ReleaseObjects(<MuxObjectRef>[input.value])]);
      }
      return turn(<MuxAction>[
        SendItem(
          link: link,
          stream: input.stream,
          value: input.value,
          effect: _nextEffect(),
        ),
        ReleaseObjects(<MuxObjectRef>[input.value]),
      ]);
    }

    if (input is EndUplinkRequested) {
      final link = _liveLink;
      if (link == null) return turn();
      return turn(<MuxAction>[
        EndUplink(
          link: link,
          stream: input.stream,
          effect: _nextEffect(),
        ),
      ]);
    }

    if (input is CancelStreamRequested) {
      _pendingOpens.removeWhere((request) => request.stream == input.stream);
      final link = _liveLink;
      if (link == null || !_openedStreams.contains(input.stream.value)) {
        // Never dispatched: drop locally, no wire cancel.
        return turn(<MuxAction>[FinishStream(input.stream)]);
      }
      return turn(<MuxAction>[
        CancelStream(
          link: link,
          stream: input.stream,
          effect: _nextEffect(),
        ),
        FinishStream(input.stream),
      ]);
    }

    if (input is LinkLost) {
      _liveLink = null;
      _opening = false;
      final actions = <MuxAction>[];
      if (_generation > 0) {
        actions.add(RevokeGeneration(BigInt.from(_generation)));
        _generation = 0;
      }
      actions.add(const PublishState(MuxConnectionState.idle));
      return turn(actions);
    }

    return turn();
  }

  MuxTurn _onFrame(FrameReceived input) {
    final frame = input.frame;

    if (input.link != _liveLink) {
      // Retired link: release whatever the frame owns and drop it.
      final refs = <MuxObjectRef>[];
      if (frame is MuxItemFrame && frame.value is MuxPayloadRef) {
        refs.add((frame.value as MuxPayloadRef).ref);
      } else if (frame is MuxErrorFrame) {
        if (frame.error.details is MuxPayloadRef) {
          refs.add((frame.error.details as MuxPayloadRef).ref);
        }
        if (frame.error.cause is MuxPayloadRef) {
          refs.add((frame.error.cause as MuxPayloadRef).ref);
        }
      } else if (frame is MuxHostFrame) {
        refs.add(frame.event.eventRef);
      }
      return turn(<MuxAction>[
        if (refs.isNotEmpty) ReleaseObjects(refs),
      ]);
    }

    if (frame is MuxHostFrame) return _onHostEvent(frame);

    if (frame is MuxItemFrame) {
      return turn(<MuxAction>[
        DeliverItem(stream: input.stream, value: frame.value),
        if (frame.value is MuxPayloadRef)
          ReleaseObjects(<MuxObjectRef>[(frame.value as MuxPayloadRef).ref]),
      ]);
    }

    if (frame is MuxErrorFrame) {
      return turn(<MuxAction>[
        FailStream(stream: input.stream, error: frame.error),
      ]);
    }

    // MuxEndFrame: the readable side is over.
    return turn(<MuxAction>[FinishStream(input.stream)]);
  }

  MuxTurn _onHostEvent(MuxHostFrame frame) {
    final event = frame.event;
    final actions = <MuxAction>[];

    if (event.kind == MuxHostEventKind.ready && _generation == 0) {
      final ready = event.ready!;
      _generation = 1;
      final info = MuxGenerationInfo(
        number: BigInt.one,
        clientId: ready.clientId,
        home: ready.home,
      );
      actions
        ..add(CommitGeneration(info))
        ..add(const PublishState(MuxConnectionState.connected));
      for (final request in machine!.ofType<ReadyRequested>()) {
        if (_completedWaiters.add(request.waiter.value)) {
          actions.add(CompleteWaiter(waiter: request.waiter, generation: info));
        }
      }
      actions.addAll(_flushOpens());
      actions.add(PublishGeneration(info));
    }

    actions
      ..add(PublishHostEvent(event.eventRef))
      ..add(ReleaseObjects(<MuxObjectRef>[event.eventRef]));
    return turn(actions);
  }

  List<MuxAction> _flushOpens() {
    final link = _liveLink;
    if (link == null) return const <MuxAction>[];
    final actions = <MuxAction>[];
    for (final request in _pendingOpens) {
      final effect = _nextEffect();
      _openEffects[effect.value] = request.stream;
      actions
        ..add(OpenStream(
          link: link,
          stream: request.stream,
          endpoint: request.endpoint,
          payload: request.payload,
          effect: effect,
        ))
        ..add(ReleaseObjects(<MuxObjectRef>[request.payload]));
    }
    _pendingOpens.clear();
    return actions;
  }
}
