import 'package:dsh_client/dsh_client.dart';
import 'package:test/test.dart';

/// Round-trip checks for the Dart side of the claim/ticket protocol added to
/// mirror the Rust kernel (`app/rust/src/api/mux_machine_api.rs`).
///
/// These are protocol-shape tests only: they pin the constructors, the three
/// `MuxTurn.claim` states, the default-null `ticket` field on ticketed actions,
/// and that the two new `MuxInput` variants are consumable by a `MuxMachine`.
/// They never touch a carrier or the execution layer.
void main() {
  group('MuxTurn.claim three-state', () {
    test('defaults to null (not a claim turn)', () {
      final turn = MuxTurn(const <MuxAction>[]);
      expect(turn.claim, isNull);
    });

    test('reads back true', () {
      final turn = MuxTurn(const <MuxAction>[], claim: true);
      expect(turn.claim, isTrue);
    });

    test('reads back false', () {
      final turn = MuxTurn(const <MuxAction>[], claim: false);
      expect(turn.claim, isFalse);
    });

    test('a rejected call still forbids actions', () {
      expect(
        () => MuxTurn(<MuxAction>[ReleaseObjects(<MuxObjectRef>[])], rejection: MuxRejection.muxClosed),
        throwsA(isA<AssertionError>()),
      );
    });
  });

  group('ticketed actions default ticket to null', () {
    // One instance of every ticketed action, built the legacy way (no ticket).
    // Existing call sites keep compiling because the field is optional.
    final ticketed = <MuxAction>[
      const OpenLink(attempt: MuxAttemptToken(1), link: MuxLinkToken(1), effect: MuxEffectToken(1)),
      const StartLink(link: MuxLinkToken(1), effect: MuxEffectToken(2)),
      const OpenEvents(link: MuxLinkToken(1), stream: MuxStreamId('e'), effect: MuxEffectToken(3)),
      const CloseLink(link: MuxLinkToken(1), effect: MuxEffectToken(4), code: 1000, reason: 'done'),
      const OpenStream(
        link: MuxLinkToken(1),
        stream: MuxStreamId('s'),
        endpoint: '/x',
        payload: MuxObjectRef(1),
        effect: MuxEffectToken(5),
      ),
      const SendItem(
        link: MuxLinkToken(1),
        stream: MuxStreamId('s'),
        value: MuxObjectRef(2),
        effect: MuxEffectToken(6),
      ),
      const EndUplink(link: MuxLinkToken(1), stream: MuxStreamId('s'), effect: MuxEffectToken(7)),
      const CancelStream(link: MuxLinkToken(1), stream: MuxStreamId('s'), effect: MuxEffectToken(8)),
      PublishGeneration(MuxGenerationInfo(number: BigInt.one, clientId: 'c', home: '/h')),
      const PublishHostEvent(MuxObjectRef(3)),
    ];

    test('every ticketed action starts as unticketed', () {
      expect(ticketed, hasLength(10));
      for (final action in ticketed) {
        expect(_ticketOf(action), isNull, reason: '${action.runtimeType} must stay unticketed by default');
      }
    });

    test('a ticket can be attached and read back', () {
      const action = OpenStream(
        link: MuxLinkToken(1),
        stream: MuxStreamId('s'),
        endpoint: '/x',
        payload: MuxObjectRef(1),
        effect: MuxEffectToken(5),
        ticket: 42,
      );
      expect(action.ticket, 42);
    });
  });

  group('new MuxInput variants are consumable', () {
    late DartMuxMachine machine;

    setUp(() {
      machine = DartMuxMachine(
        MuxMachineConfig(
          readyTimeoutMicros: 1000,
          pingIntervalMicros: 1000,
          retryCapsMicros: const <int>[1000],
          autoReconnect: false,
          supportsUplink: true,
        ),
      );
    });

    test('ClaimAction yields an empty non-claim turn', () {
      final turn = machine.step(const ClaimAction(0, 7));
      // The pure Dart reference machine has no ticket mechanism: it neither
      // grants nor executes anything, and never claims.
      expect(turn.actions, isEmpty);
      expect(turn.claim, isNull);
      expect(turn.rejection, isNull);
    });

    test('ActionDone yields an empty turn', () {
      final turn = machine.step(const ActionDone(0, 7));
      expect(turn.actions, isEmpty);
      expect(turn.claim, isNull);
      expect(turn.rejection, isNull);
    });

    test('both inputs keep the ticket value as an int', () {
      const c = ClaimAction(1, 99);
      const d = ActionDone(1, 99);
      expect(c.ticket, 99);
      expect(d.ticket, 99);
      expect(c.nowMicros, 1);
      expect(d.nowMicros, 1);
    });
  });
}

/// Exhaustive over every [MuxAction] subtype (no `default`): a future action
/// added to the protocol forces this to be updated at compile time, and the
/// ticketed ones are exactly the ten the Rust bridge defines.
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
  PublishState() ||
  CommitGeneration() ||
  RevokeGeneration() ||
  CompleteWaiter() ||
  FailWaiter() ||
  DeliverItem() ||
  FinishStream() ||
  FailStream() ||
  SampleJitter() ||
  ArmTimer() ||
  CancelTimer() ||
  ReleaseObjects() => null,
};
