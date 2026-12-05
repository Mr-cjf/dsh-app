import 'package:dsh_client/dsh_client.dart';
import 'package:test/test.dart';

import 'support/mux_machine_scenarios.dart';

/// Regressions for the two payload-provenance gaps of the mux shell:
/// * a released/unknown object ref must fail the mux instead of silently
///   becoming an empty payload or a null item, while `MuxPayloadAbsent` and a
///   ref that literally points at `null` keep their legacy meaning;
/// * a remote `error.details` map must reach the caller as the same Dart
///   object, not as a string/JSON copy.
void main() {
  late List<String> wire;

  setUp(() => wire = <String>[]);

  Future<void> settle([int rounds = 24]) async {
    for (var i = 0; i < rounds; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  /// A scripted machine that connects one `$events` link like a production
  /// machine (open → start → open events). Once that link is live it answers
  /// every `open` with [buildActions]; an open that arrives before the link is
  /// ready is queued and replayed on `LinkStarted`, so no request is dropped.
  MuxTurn Function(ScriptedMuxMachine machine, MuxInput input) connectThen(
    List<MuxAction> Function(OpenStreamRequested input, MuxLinkToken link) buildActions,
  ) {
    var opening = false;
    MuxLinkToken? live;
    const link = MuxLinkToken(1);
    final pending = <OpenStreamRequested>[];

    MuxTurn connect() {
      if (live != null || opening) return turn();
      opening = true;
      return turn(<MuxAction>[
        const OpenLink(attempt: MuxAttemptToken(1), link: link, effect: MuxEffectToken(1)),
      ]);
    }

    return (machine, input) {
      if (input is OpenStreamRequested) {
        if (live != null) return turn(buildActions(input, live!));
        pending.add(input);
        return connect();
      }
      if (input is ReadyRequested) return connect();
      if (input is LinkOpened) {
        opening = false;
        live = input.link;
        return turn(<MuxAction>[
          StartLink(link: input.link, effect: const MuxEffectToken(2)),
        ]);
      }
      if (input is LinkStarted) {
        final actions = <MuxAction>[
          OpenEvents(
            link: input.link,
            stream: input.eventsStreamId,
            effect: const MuxEffectToken(3),
          ),
        ];
        for (final request in pending) {
          actions.addAll(buildActions(request, input.link));
        }
        pending.clear();
        return turn(actions);
      }
      return turn();
    };
  }

  DshMux scripted(
    ScriptedCarrier carrier,
    List<MuxAction> Function(OpenStreamRequested input, MuxLinkToken link) buildActions,
  ) => DshMux(
    carrier,
    machineFactory: (MuxMachineConfig config) =>
        ScriptedMuxMachine(config, connectThen(buildActions)),
  );

  test('remote error details keep the exact Dart map and nested values', () async {
    final carrier = ScriptedCarrier(log: wire);
    final mux = DshMux(carrier);
    final ready = mux.ready(timeout: const Duration(seconds: 1));
    final stream = mux.open('/detail', const <String, Object?>{});
    await settle();
    carrier.lastLink.ready();
    await ready;
    await settle();

    final marker = Object();
    final nested = <String, Object?>{'marker': marker, 'count': 2};
    final details = <String, Object?>{'nested': nested, 'nullv': null};
    final errors = <Object>[];
    stream.items.listen((_) {}, onError: errors.add);

    carrier.lastLink.frame({
      'type': 'error',
      'streamId': stream.streamId,
      'error': {
        'code': 'session/not-found',
        'message': 'no such session',
        'details': details,
      },
    });
    await settle();

    final error = errors.single as DshRemoteException;
    // code/message are unchanged; details is the same instance, not a copy.
    expect(error.code, 'session/not-found');
    expect(error.message, 'no such session');
    expect(identical(error.details, details), isTrue);
    expect(identical(error.details['nested'], nested), isTrue);
    expect((error.details['nested'] as Map<String, Object?>)['marker'], same(marker));
    // A JSON null inside details survives as "present and null".
    expect(error.details.containsKey('nullv'), isTrue);
    expect(error.details['nullv'], isNull);

    await mux.close();
    expect(stream.isClosed, isTrue);
  });

  test('a carrier remote failure keeps its details map across the machine', () async {
    final carrier = ScriptedCarrier(log: wire);
    final marker = Object();
    final details = <String, Object?>{
      'nested': <String, Object?>{'marker': marker},
      'nullv': null,
    };
    // The shell's `_machineError` path: a failing `openLink` must hand the very
    // same `details` map to the caller instead of dropping it.
    carrier.openFailures.add(
      DshRemoteException('session/writer-held', 'another writer holds it', details),
    );

    final waiters = <MuxWaiterId>[];
    final mux = DshMux(
      carrier,
      machineFactory: (MuxMachineConfig config) => ScriptedMuxMachine(
        config,
        (machine, input) {
          if (input is ReadyRequested) {
            waiters.add(input.waiter);
            return turn(<MuxAction>[
              const OpenLink(
                attempt: MuxAttemptToken(1),
                link: MuxLinkToken(1),
                effect: MuxEffectToken(1),
              ),
            ]);
          }
          if (input is LinkOpenFailed) {
            return turn(<MuxAction>[FailWaiter(waiter: waiters.single, error: input.failure)]);
          }
          return turn();
        },
      ),
    );

    final failure = expectLater(
      mux.ready(timeout: const Duration(seconds: 5)),
      throwsA(
        isA<DshRemoteException>()
            .having((e) => e.code, 'code', 'session/writer-held')
            .having((e) => e.message, 'message', 'another writer holds it')
            .having((e) => identical(e.details, details), 'details identity', isTrue)
            .having(
              (e) => (e.details['nested'] as Map<String, Object?>)['marker'],
              'nested marker',
              same(marker),
            )
            .having((e) => e.details.containsKey('nullv'), 'null key present', isTrue)
            .having((e) => e.details['nullv'], 'null value', isNull),
      ),
    );
    await settle();
    await failure;

    expect(carrier.openLinkCalls, 1);

    await mux.close();
  });

  test('an unknown payload ref never reaches the carrier and kills the mux', () async {
    final carrier = ScriptedCarrier(log: wire);
    final mux = scripted(
      carrier,
      (input, link) => input.endpoint == '/poison'
          ? <MuxAction>[
              OpenStream(
                link: link,
                stream: input.stream,
                endpoint: input.endpoint,
                payload: const MuxObjectRef(9999),
                effect: const MuxEffectToken(4),
              ),
            ]
          : const <MuxAction>[],
    );
    final ready = mux.ready(timeout: const Duration(seconds: 30));
    final readyFailure = expectLater(ready, throwsA(isA<DshClosedException>()));
    // First open queues and drives the link to `started`; it injects nothing.
    final prime = mux.open('/prime', const <String, Object?>{});
    final primeErrors = <Object>[];
    prime.items.listen((_) {}, onError: primeErrors.add);
    await settle();
    expect(carrier.lastLink.isStarted, isTrue);

    // Ref 9999 was never retained: resolving it must throw, not open with `{}`.
    expect(() => mux.open('/poison', const <String, Object?>{}), throwsStateError);
    await settle();

    expect(carrier.lastLink.openedEndpoints, isNot(contains('/poison')));
    expect(carrier.lastLink.sentItems, isEmpty);
    expect(mux.state, DshConnectionState.closed);
    expect(mux.generation, isNull);
    // The physical link was retired by the permanent emergency stop.
    expect(carrier.lastLink.closes.single.$1, 4002);
    expect(() => mux.open('/again', const <String, Object?>{}), throwsA(isA<DshClosedException>()));

    await readyFailure;
    expect(prime.isClosed, isTrue);
    expect(primeErrors.single, isA<DshClosedException>());
  });

  test('a legal null item stays null and an absent payload is not an unknown ref', () async {
    // A ref that points at JSON null is a value, delivered by the real machine.
    final carrier = ScriptedCarrier(log: wire);
    final mux = DshMux(carrier);
    final ready = mux.ready(timeout: const Duration(seconds: 1));
    final stream = mux.open('/null', const <String, Object?>{});
    await settle();
    carrier.lastLink.ready();
    await ready;
    await settle();

    final items = <Object?>[];
    final closeErrors = <Object>[];
    stream.items.listen(items.add, onError: closeErrors.add);
    carrier.lastLink.item(stream.streamId, null);
    await settle();

    expect(items, <Object?>[null]);
    expect(stream.isClosed, isFalse);
    await mux.close();
    await settle();

    // Closing the mux fails every still-open stream with `MuxErrorKind.closed`
    // → `DshClosedException('mux closed')`. That is the contract; assert it
    // instead of letting it escape as an uncaught async error.
    expect(closeErrors, hasLength(1));
    expect(closeErrors, everyElement(isA<DshClosedException>()));
    expect(stream.isClosed, isTrue);

    // `MuxPayload.absent` keeps its legacy null projection and does not fault
    // the mux, so absence is never mistaken for a released ref.
    final absentCarrier = ScriptedCarrier(log: wire);
    final absentMux = scripted(
      absentCarrier,
      (input, link) => <MuxAction>[
        DeliverItem(stream: input.stream, value: MuxPayload.absent),
      ],
    );
    final absentStream = absentMux.open('/absent', const <String, Object?>{});
    final absentItems = <Object?>[];
    final absentErrors = <Object>[];
    absentStream.items.listen(absentItems.add, onError: absentErrors.add);
    await settle();

    expect(absentMux.state, isNot(DshConnectionState.closed));
    expect(absentItems, <Object?>[null]);
    // Absence is not an error: the stream never failed.
    expect(absentErrors, isEmpty);

    await absentMux.close();
  });

  test('a released details ref fails the mux instead of becoming empty details', () async {
    final carrier = ScriptedCarrier(log: wire);
    final mux = scripted(
      carrier,
      (input, link) => input.endpoint == '/lost-details'
          ? <MuxAction>[
              FailStream(
                stream: input.stream,
                error: const MuxError(
                  kind: MuxErrorKind.remote,
                  message: 'host refused',
                  code: 'session/not-found',
                  details: MuxPayloadRef(MuxObjectRef(4242)),
                ),
              ),
            ]
          : const <MuxAction>[],
    );
    final ready = mux.ready(timeout: const Duration(seconds: 30));
    final readyFailure = expectLater(ready, throwsA(isA<DshClosedException>()));
    mux.open('/prime', const <String, Object?>{});
    await settle();

    // The details ref was never retained: rebuilding the exception must throw
    // instead of quietly degrading to `const {}`.
    expect(() => mux.open('/lost-details', const <String, Object?>{}), throwsStateError);
    await settle();

    expect(mux.state, DshConnectionState.closed);
    // The machine never becomes the error source: the lifecycle error surfaces.
    expect(mux.lastError, isA<StateError>());
    expect(carrier.lastLink.closes.single.$1, 4002);

    await readyFailure;
  });
}
