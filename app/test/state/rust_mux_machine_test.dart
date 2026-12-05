import 'package:dsh_app/rust_core/rust_core_bootstrap.dart';
import 'package:dsh_app/src/rust/api/mux_machine_api.dart' as rust;
import 'package:dsh_app/state/rust_mux_machine.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge.dart' show Uint64List;
import 'package:flutter_test/flutter_test.dart';

/// Stands in for the generated [rust.MuxMachineBridge] so these tests never
/// touch FFI. It records the last input and returns whatever [responder] gives.
class _RecordingBridge implements MuxMachineBridgeApi {
  _RecordingBridge({this.responder});

  final rust.ApiMuxTurn Function(rust.ApiMuxInput input)? responder;

  rust.ApiMuxInput? lastInput;
  int disposeCount = 0;

  @override
  rust.ApiMuxTurn step({required rust.ApiMuxInput input}) {
    lastInput = input;
    final respond = responder;
    if (respond == null) return const rust.ApiMuxTurn(actions: <rust.ApiMuxAction>[]);
    return respond(input);
  }

  @override
  void dispose() => disposeCount++;
}

MuxMachineConfig _config() => MuxMachineConfig(
  readyTimeoutMicros: 1000,
  pingIntervalMicros: 500,
  retryCapsMicros: const <int>[10, 20],
  autoReconnect: true,
  supportsUplink: true,
);

/// Runs one input through a machine whose bridge returns exactly [apiAction],
/// and returns the single mapped action.
MuxAction _mapAction(rust.ApiMuxAction apiAction) {
  final bridge = _RecordingBridge(
    responder: (_) => rust.ApiMuxTurn(actions: <rust.ApiMuxAction>[apiAction]),
  );
  final turn = RustMuxMachine(_config(), bridge: bridge).step(CloseRequested(0));
  expect(turn.actions, hasLength(1));
  return turn.actions.single;
}

rust.ApiMuxError _apiError() => rust.ApiMuxError(
  kind: rust.ApiMuxErrorKind.transport,
  message: 'boom',
  details: rust.ApiMuxPayload.absent(),
  cause: rust.ApiMuxPayload.absent(),
);

MuxError _muxError() => const MuxError(kind: MuxErrorKind.transport, message: 'boom');

rust.ApiMuxGenerationInfo _apiGeneration() =>
    rust.ApiMuxGenerationInfo(number: BigInt.from(3), clientId: 'c', home: 'h');

void main() {
  group('MuxInput -> ApiMuxInput', () {
    void expectInput(MuxInput input, rust.ApiMuxInput expected) {
      final bridge = _RecordingBridge();
      RustMuxMachine(_config(), bridge: bridge).step(input);
      expect(bridge.lastInput, equals(expected));
    }

    test('ReadyRequested', () => expectInput(
      ReadyRequested(10, waiter: const MuxWaiterId(7), timeoutMicros: 99),
      rust.ApiMuxInput.readyRequested(
        nowMicros: BigInt.from(10),
        waiter: BigInt.from(7),
        timeoutMicros: BigInt.from(99),
      ),
    ));
    test('ReadyRequested without timeout', () => expectInput(
      const ReadyRequested(10, waiter: MuxWaiterId(7)),
      rust.ApiMuxInput.readyRequested(nowMicros: BigInt.from(10), waiter: BigInt.from(7)),
    ));
    test('WaiterTimedOut', () => expectInput(
      const WaiterTimedOut(11, MuxWaiterId(8)),
      rust.ApiMuxInput.waiterTimedOut(nowMicros: BigInt.from(11), waiter: BigInt.from(8)),
    ));
    test('ReconnectRequested', () => expectInput(
      const ReconnectRequested(12),
      rust.ApiMuxInput.reconnectRequested(nowMicros: BigInt.from(12)),
    ));
    test('CloseRequested', () => expectInput(
      const CloseRequested(13),
      rust.ApiMuxInput.closeRequested(nowMicros: BigInt.from(13)),
    ));
    test('OpenStreamRequested', () => expectInput(
      const OpenStreamRequested(14, stream: MuxStreamId('s1'), endpoint: '/ep', payload: MuxObjectRef(42)),
      rust.ApiMuxInput.openStreamRequested(
        nowMicros: BigInt.from(14),
        stream: 's1',
        endpoint: '/ep',
        payload: BigInt.from(42),
      ),
    ));
    test('SendItemRequested', () => expectInput(
      const SendItemRequested(15, stream: MuxStreamId('s1'), value: MuxObjectRef(43)),
      rust.ApiMuxInput.sendItemRequested(nowMicros: BigInt.from(15), stream: 's1', value: BigInt.from(43)),
    ));
    test('EndUplinkRequested', () => expectInput(
      const EndUplinkRequested(16, stream: MuxStreamId('s1')),
      rust.ApiMuxInput.endUplinkRequested(nowMicros: BigInt.from(16), stream: 's1'),
    ));
    test('CancelStreamRequested', () => expectInput(
      const CancelStreamRequested(17, stream: MuxStreamId('s1')),
      rust.ApiMuxInput.cancelStreamRequested(nowMicros: BigInt.from(17), stream: 's1'),
    ));
    test('LinkOpened', () => expectInput(
      const LinkOpened(18, attempt: MuxAttemptToken(1), link: MuxLinkToken(2)),
      rust.ApiMuxInput.linkOpened(nowMicros: BigInt.from(18), attempt: BigInt.from(1), link: BigInt.from(2)),
    ));
    test('LinkOpenFailed', () => expectInput(
      LinkOpenFailed(19, attempt: const MuxAttemptToken(1), failure: _muxError()),
      rust.ApiMuxInput.linkOpenFailed(nowMicros: BigInt.from(19), attempt: BigInt.from(1), failure: _apiError()),
    ));
    test('LinkStarted', () => expectInput(
      const LinkStarted(20, link: MuxLinkToken(2), eventsStreamId: MuxStreamId('ev')),
      rust.ApiMuxInput.linkStarted(nowMicros: BigInt.from(20), link: BigInt.from(2), eventsStream: 'ev'),
    ));
    test('FrameReceived', () => expectInput(
      const FrameReceived(21, link: MuxLinkToken(2), stream: MuxStreamId('s1'), frame: MuxEndFrame()),
      rust.ApiMuxInput.frameReceived(
        nowMicros: BigInt.from(21),
        link: BigInt.from(2),
        stream: 's1',
        frame: rust.ApiMuxFrame.end(),
      ),
    ));
    test('LinkLost', () => expectInput(
      LinkLost(22, link: const MuxLinkToken(2), failure: _muxError()),
      rust.ApiMuxInput.linkLost(nowMicros: BigInt.from(22), link: BigInt.from(2), failure: _apiError()),
    ));
    test('TimerFired', () => expectInput(
      const TimerFired(23, MuxTimerToken(5)),
      rust.ApiMuxInput.timerFired(nowMicros: BigInt.from(23), timer: BigInt.from(5)),
    ));
    test('JitterSampled', () => expectInput(
      JitterSampled(24, jitter: const MuxJitterToken(6), sample: 0.25),
      rust.ApiMuxInput.jitterSampled(nowMicros: BigInt.from(24), jitter: BigInt.from(6), sample: 0.25),
    ));
    test('IoOutcome ok', () => expectInput(
      const IoOutcome(25, effect: MuxEffectToken(9), status: MuxIoStatus.ok),
      rust.ApiMuxInput.ioOutcome(nowMicros: BigInt.from(25), effect: BigInt.from(9), status: rust.ApiMuxIoStatus.ok),
    ));
    test('IoOutcome failed', () => expectInput(
      IoOutcome(25, effect: const MuxEffectToken(9), status: MuxIoStatus.failed, failure: _muxError()),
      rust.ApiMuxInput.ioOutcome(
        nowMicros: BigInt.from(25),
        effect: BigInt.from(9),
        status: rust.ApiMuxIoStatus.failed,
        failure: _apiError(),
      ),
    ));
    test('ResolvePendingRequest', () => expectInput(
      const ResolvePendingRequest(26, requestId: MuxRequestId('r1'), cancelledEvent: MuxObjectRef(50)),
      rust.ApiMuxInput.resolvePendingRequest(
        nowMicros: BigInt.from(26),
        requestId: 'r1',
        cancelledEvent: BigInt.from(50),
      ),
    ));
    test('ClaimAction', () => expectInput(
      const ClaimAction(27, 100),
      rust.ApiMuxInput.claimAction(nowMicros: BigInt.from(27), ticket: BigInt.from(100)),
    ));
    test('ActionDone', () => expectInput(
      const ActionDone(28, 100),
      rust.ApiMuxInput.actionDone(nowMicros: BigInt.from(28), ticket: BigInt.from(100)),
    ));
  });

  group('MuxFrame -> ApiMuxFrame', () {
    // Frames only travel Dart -> Rust (FrameReceived); there is no reverse
    // mapping to test.
    rust.ApiMuxFrame mapFrame(MuxFrame frame) {
      final bridge = _RecordingBridge();
      RustMuxMachine(
        _config(),
        bridge: bridge,
      ).step(FrameReceived(0, link: const MuxLinkToken(1), stream: const MuxStreamId('s'), frame: frame));
      final sent = bridge.lastInput;
      if (sent is rust.ApiMuxInput_FrameReceived) return sent.frame;
      fail('expected FrameReceived, got ${sent.runtimeType}');
    }

    test('item absent vs ref', () {
      expect(
        mapFrame(const MuxItemFrame(MuxPayload.absent)),
        equals(rust.ApiMuxFrame.item(rust.ApiMuxPayload.absent())),
      );
      expect(
        mapFrame(const MuxItemFrame(MuxPayloadRef(MuxObjectRef(4)))),
        equals(rust.ApiMuxFrame.item(rust.ApiMuxPayload.ref(BigInt.from(4)))),
      );
    });
    test('end', () => expect(mapFrame(const MuxEndFrame()), equals(rust.ApiMuxFrame.end())));
    test('error', () => expect(mapFrame(MuxErrorFrame(_muxError())), equals(rust.ApiMuxFrame.error(_apiError()))));
    test('host with ready info', () {
      const event = MuxHostEvent(
        eventRef: MuxObjectRef(9),
        kind: MuxHostEventKind.ready,
        requestId: MuxRequestId('r1'),
        ready: MuxReadyInfo(clientId: 'c', home: 'h'),
      );
      expect(
        mapFrame(const MuxHostFrame(event)),
        equals(
          rust.ApiMuxFrame.host(
            rust.ApiMuxHostEvent(
              eventRef: BigInt.from(9),
              kind: rust.ApiMuxHostEventKind.ready,
              requestId: 'r1',
              ready: const rust.ApiMuxReadyInfo(clientId: 'c', home: 'h'),
            ),
          ),
        ),
      );
    });
  });

  group('ApiMuxAction -> MuxAction', () {
    test('PublishState', () {
      final action = _mapAction(rust.ApiMuxAction.publishState(rust.ApiMuxConnectionState.connected));
      expect(action, isA<PublishState>().having((a) => a.state, 'state', MuxConnectionState.connected));
    });
    test('CommitGeneration', () {
      final action = _mapAction(rust.ApiMuxAction.commitGeneration(_apiGeneration()));
      expect(action, isA<CommitGeneration>().having((a) => a.generation.number, 'number', BigInt.from(3)));
    });
    test('RevokeGeneration', () {
      final action = _mapAction(rust.ApiMuxAction.revokeGeneration(BigInt.from(3)));
      expect(action, isA<RevokeGeneration>().having((a) => a.number, 'number', BigInt.from(3)));
    });
    test('CompleteWaiter', () {
      final action = _mapAction(
        rust.ApiMuxAction.completeWaiter(waiter: BigInt.from(7), generation: _apiGeneration()),
      );
      expect(action, isA<CompleteWaiter>().having((a) => a.waiter, 'waiter', const MuxWaiterId(7)));
    });
    test('FailWaiter', () {
      final action = _mapAction(rust.ApiMuxAction.failWaiter(waiter: BigInt.from(7), error: _apiError()));
      expect(action, isA<FailWaiter>().having((a) => a.waiter, 'waiter', const MuxWaiterId(7)));
    });
    test('OpenLink ticket equals effect', () {
      final action = _mapAction(
        rust.ApiMuxAction.openLink(attempt: BigInt.from(1), link: BigInt.from(2), effect: BigInt.from(3)),
      );
      expect(
        action,
        isA<OpenLink>()
            .having((a) => a.attempt, 'attempt', const MuxAttemptToken(1))
            .having((a) => a.link, 'link', const MuxLinkToken(2))
            .having((a) => a.effect, 'effect', const MuxEffectToken(3))
            .having((a) => a.ticket, 'ticket', 3),
      );
    });
    test('StartLink ticket equals effect', () {
      final action = _mapAction(rust.ApiMuxAction.startLink(link: BigInt.from(2), effect: BigInt.from(3)));
      expect(action, isA<StartLink>().having((a) => a.ticket, 'ticket', 3));
    });
    test('OpenEvents ticket equals effect', () {
      final action = _mapAction(
        rust.ApiMuxAction.openEvents(link: BigInt.from(2), stream: 'ev', effect: BigInt.from(3)),
      );
      expect(
        action,
        isA<OpenEvents>()
            .having((a) => a.stream, 'stream', const MuxStreamId('ev'))
            .having((a) => a.ticket, 'ticket', 3),
      );
    });
    test('CloseLink ticket equals effect', () {
      final action = _mapAction(
        rust.ApiMuxAction.closeLink(link: BigInt.from(2), effect: BigInt.from(3), code: 1000, reason: 'bye'),
      );
      expect(
        action,
        isA<CloseLink>()
            .having((a) => a.code, 'code', 1000)
            .having((a) => a.reason, 'reason', 'bye')
            .having((a) => a.ticket, 'ticket', 3),
      );
    });
    test('OpenStream payload ref + ticket', () {
      final action = _mapAction(
        rust.ApiMuxAction.openStream(
          link: BigInt.from(2),
          stream: 's1',
          endpoint: '/ep',
          payload: BigInt.from(42),
          effect: BigInt.from(3),
        ),
      );
      expect(
        action,
        isA<OpenStream>()
            .having((a) => a.payload, 'payload', const MuxObjectRef(42))
            .having((a) => a.ticket, 'ticket', 3),
      );
    });
    test('SendItem value ref + ticket', () {
      final action = _mapAction(
        rust.ApiMuxAction.sendItem(link: BigInt.from(2), stream: 's1', value: BigInt.from(43), effect: BigInt.from(3)),
      );
      expect(
        action,
        isA<SendItem>()
            .having((a) => a.value, 'value', const MuxObjectRef(43))
            .having((a) => a.ticket, 'ticket', 3),
      );
    });
    test('EndUplink ticket equals effect', () {
      final action = _mapAction(
        rust.ApiMuxAction.endUplink(link: BigInt.from(2), stream: 's1', effect: BigInt.from(3)),
      );
      expect(action, isA<EndUplink>().having((a) => a.ticket, 'ticket', 3));
    });
    test('CancelStream ticket equals effect', () {
      final action = _mapAction(
        rust.ApiMuxAction.cancelStream(link: BigInt.from(2), stream: 's1', effect: BigInt.from(3)),
      );
      expect(action, isA<CancelStream>().having((a) => a.ticket, 'ticket', 3));
    });
    test('DeliverItem', () {
      final action = _mapAction(
        rust.ApiMuxAction.deliverItem(stream: 's1', value: rust.ApiMuxPayload.absent()),
      );
      expect(action, isA<DeliverItem>().having((a) => a.value, 'value', MuxPayload.absent));
    });
    test('FinishStream', () {
      final action = _mapAction(rust.ApiMuxAction.finishStream('s1'));
      expect(action, isA<FinishStream>().having((a) => a.stream, 'stream', const MuxStreamId('s1')));
    });
    test('FailStream', () {
      final action = _mapAction(rust.ApiMuxAction.failStream(stream: 's1', error: _apiError()));
      expect(action, isA<FailStream>().having((a) => a.error.message, 'message', 'boom'));
    });
    test('SampleJitter', () {
      final action = _mapAction(rust.ApiMuxAction.sampleJitter(BigInt.from(6)));
      expect(action, isA<SampleJitter>().having((a) => a.jitter, 'jitter', const MuxJitterToken(6)));
    });
    test('ArmTimer', () {
      final action = _mapAction(
        rust.ApiMuxAction.armTimer(
          timer: BigInt.from(5),
          deadlineMicros: BigInt.from(1000),
          purpose: rust.ApiMuxTimerPurpose.retryBackoff,
        ),
      );
      expect(
        action,
        isA<ArmTimer>()
            .having((a) => a.deadlineMicros, 'deadlineMicros', 1000)
            .having((a) => a.purpose, 'purpose', MuxTimerPurpose.retryBackoff),
      );
    });
    test('CancelTimer', () {
      final action = _mapAction(rust.ApiMuxAction.cancelTimer(BigInt.from(5)));
      expect(action, isA<CancelTimer>().having((a) => a.timer, 'timer', const MuxTimerToken(5)));
    });
    test('PublishGeneration carries its own ticket', () {
      final action = _mapAction(
        rust.ApiMuxAction.publishGeneration(info: _apiGeneration(), ticket: BigInt.from(77)),
      );
      expect(action, isA<PublishGeneration>().having((a) => a.ticket, 'ticket', 77));
    });
    test('PublishHostEvent drops generation, keeps ticket', () {
      final action = _mapAction(
        rust.ApiMuxAction.publishHostEvent(event: BigInt.from(9), generation: BigInt.from(3), ticket: BigInt.from(88)),
      );
      expect(
        action,
        isA<PublishHostEvent>()
            .having((a) => a.event, 'event', const MuxObjectRef(9))
            .having((a) => a.ticket, 'ticket', 88),
      );
    });
    test('ReleaseObjects', () {
      final action = _mapAction(rust.ApiMuxAction.releaseObjects(Uint64List.fromList(<int>[1, 2, 3])));
      expect(
        action,
        isA<ReleaseObjects>().having(
          (a) => a.refs,
          'refs',
          <MuxObjectRef>[const MuxObjectRef(1), const MuxObjectRef(2), const MuxObjectRef(3)],
        ),
      );
    });
  });

  group('claim and ticket absence', () {
    test('claim null is preserved', () {
      final bridge = _RecordingBridge(responder: (_) => const rust.ApiMuxTurn(actions: <rust.ApiMuxAction>[]));
      expect(RustMuxMachine(_config(), bridge: bridge).step(CloseRequested(0)).claim, isNull);
    });
    test('claim true is preserved', () {
      final bridge = _RecordingBridge(
        responder: (_) => const rust.ApiMuxTurn(actions: <rust.ApiMuxAction>[], claim: true),
      );
      expect(RustMuxMachine(_config(), bridge: bridge).step(ClaimAction(0, 1)).claim, isTrue);
    });
    test('claim false is preserved', () {
      final bridge = _RecordingBridge(
        responder: (_) => const rust.ApiMuxTurn(actions: <rust.ApiMuxAction>[], claim: false),
      );
      expect(RustMuxMachine(_config(), bridge: bridge).step(ClaimAction(0, 1)).claim, isFalse);
    });
    test('there is no null-ticket path for network actions', () {
      // The kernel always stamps a network action's ticket from its effect, so
      // the mapped ticket is never null for the eight carrier actions; the two
      // projections require one. A test for a null ticket would assert a state
      // the bridge cannot produce.
      final action = _mapAction(
        rust.ApiMuxAction.sendItem(link: BigInt.from(2), stream: 's1', value: BigInt.from(43), effect: BigInt.from(3)),
      );
      expect(action, isA<SendItem>().having((a) => a.ticket, 'ticket', isNotNull));
    });
  });

  group('rejection', () {
    test('muxClosed maps to MuxRejection.muxClosed', () {
      final bridge = _RecordingBridge(
        responder: (_) =>
            const rust.ApiMuxTurn(actions: <rust.ApiMuxAction>[], rejection: rust.ApiMuxRejection.muxClosed),
      );
      expect(RustMuxMachine(_config(), bridge: bridge).step(CloseRequested(0)).rejection, MuxRejection.muxClosed);
    });
    test('unsupportedUplink maps through', () {
      final bridge = _RecordingBridge(
        responder: (_) => const rust.ApiMuxTurn(
          actions: <rust.ApiMuxAction>[],
          rejection: rust.ApiMuxRejection.unsupportedUplink,
        ),
      );
      expect(
        RustMuxMachine(_config(), bridge: bridge).step(CloseRequested(0)).rejection,
        MuxRejection.unsupportedUplink,
      );
    });
  });

  group('ref and id range checks', () {
    test('negative object ref throws StateError', () {
      final bridge = _RecordingBridge();
      final machine = RustMuxMachine(_config(), bridge: bridge);
      expect(
        () => machine.step(
          const OpenStreamRequested(0, stream: MuxStreamId('s'), endpoint: '/e', payload: MuxObjectRef(-1)),
        ),
        throwsStateError,
      );
      expect(bridge.lastInput, isNull, reason: 'the bridge must not be reached');
    });
    test('a kernel id too large for a Dart int is refused, not truncated', () {
      // `MuxObjectRef` wraps a Dart int, so on the VM a negative id is the only
      // out-of-range value the Dart side can hand the adapter (covered above).
      // The reverse direction is reachable: a u64 id from the kernel that does
      // not fit an int must fail instead of silently wrapping.
      final bridge = _RecordingBridge(
        responder: (_) => rust.ApiMuxTurn(
          actions: <rust.ApiMuxAction>[
            rust.ApiMuxAction.completeWaiter(waiter: BigInt.one << 64, generation: _apiGeneration()),
          ],
        ),
      );
      expect(() => RustMuxMachine(_config(), bridge: bridge).step(CloseRequested(0)), throwsStateError);
    });
  });

  group('error mapping', () {
    test('ApiMuxBridgeError becomes RustMuxMachineException', () {
      final bridge = _RecordingBridge(
        responder: (_) => throw rust.ApiMuxBridgeError.disposed,
      );
      final machine = RustMuxMachine(_config(), bridge: bridge);
      expect(
        () => machine.step(CloseRequested(0)),
        throwsA(
          isA<RustMuxMachineException>().having((e) => e.error, 'error', rust.ApiMuxBridgeError.disposed),
        ),
      );
    });
    test('RustMuxMachineException renders the error name', () {
      expect(
        const RustMuxMachineException(rust.ApiMuxBridgeError.emptyRetryCaps).toString(),
        'RustMuxMachineException(emptyRetryCaps)',
      );
    });
    test('non bridge exceptions propagate unchanged', () {
      final bridge = _RecordingBridge(responder: (_) => throw StateError('inner'));
      final machine = RustMuxMachine(_config(), bridge: bridge);
      expect(() => machine.step(CloseRequested(0)), throwsStateError);
    });
  });

  group('dispose', () {
    test('is idempotent', () {
      final bridge = _RecordingBridge();
      final machine = RustMuxMachine(_config(), bridge: bridge);
      machine.dispose();
      machine.dispose();
      expect(bridge.disposeCount, 1);
    });
    test('step after dispose reports Disposed without calling the bridge', () {
      final bridge = _RecordingBridge();
      final machine = RustMuxMachine(_config(), bridge: bridge)..dispose();
      expect(
        () => machine.step(CloseRequested(0)),
        throwsA(isA<RustMuxMachineException>().having((e) => e.error, 'error', rust.ApiMuxBridgeError.disposed)),
      );
      expect(bridge.lastInput, isNull);
    });
  });

  group('factory', () {
    test('returns null when the native core is unavailable', () async {
      final core = RustCoreBootstrap(nativeAvailable: () => false, init: () async {});
      expect(await newRustMuxMachineFactory(bootstrap: core), isNull);
    });
    test('awaits initialization then returns a factory', () async {
      var inits = 0;
      final core = RustCoreBootstrap(
        nativeAvailable: () => true,
        init: () async {
          inits++;
        },
      );
      final factory = await newRustMuxMachineFactory(bootstrap: core);
      expect(inits, 1);
      expect(factory, isNotNull);
    });
    test('initialization failure is rethrown, not swallowed', () async {
      final core = RustCoreBootstrap(
        nativeAvailable: () => true,
        init: () async => throw StateError('no core'),
      );
      await expectLater(newRustMuxMachineFactory(bootstrap: core), throwsStateError);
    });
  });
}

