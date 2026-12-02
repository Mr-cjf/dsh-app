import 'dart:async';

import 'package:dsh_app/state/rust_mux_ready_state.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_test/flutter_test.dart';

/// In-memory stand-in for the Rust store: same monotonic count, no Rust.
/// Counts are [BigInt] like the real `u64` bridge.
class _FakeRustMuxBridge implements RustMuxBridge {
  _FakeRustMuxBridge({BigInt? start}) : _last = start ?? BigInt.zero;

  BigInt _last;
  int clearCalls = 0;
  void Function()? onClear;
  final List<(String, String)> commits = <(String, String)>[];

  @override
  BigInt get lastNumber => _last;

  @override
  BigInt commit(String clientId, String home) {
    commits.add((clientId, home));
    _last += BigInt.one;
    return _last;
  }

  @override
  void clear() {
    clearCalls++;
    onClear?.call();
  }
}

/// Controllable physical link, same shape as the dsh_client generation tests.
class _ControlledCarrier extends DshCarrier {
  Completer<_ControlledLink> nextLink = Completer<_ControlledLink>();

  @override
  String get kind => 'controlled-rust-ready';

  @override
  DshTracer? get tracer => null;

  @override
  Future<RpcResult> call(String endpoint, Map<String, Object?> args, {Duration? timeout}) async => const RpcOk(null);

  @override
  Future<DshMuxLink> openLink(MuxOptions options) async {
    final link = _ControlledLink();
    nextLink.complete(link);
    nextLink = Completer<_ControlledLink>();
    return link;
  }

  @override
  Future<void> close() async {}
}

class _ControlledLink implements DshMuxLink {
  late DshMuxFrameHandler frame;
  String? eventsId;
  final eventsOpened = Completer<void>();

  @override
  void start({required DshMuxFrameHandler onFrame, required DshMuxLossHandler onLost}) => frame = onFrame;

  @override
  void open(String streamId, String endpoint, Map<String, Object?> payload) {
    if (endpoint == r'$events') {
      eventsId = streamId;
      eventsOpened.complete();
    }
  }

  void event(Map<String, Object?> value) => frame({'type': 'item', 'streamId': eventsId!, 'value': value});

  void ready() => event({
    'type': 'ready',
    'clientId': 'same-wire-client-id',
    'host': {'home': '/home/u'},
  });

  @override
  void cancel(String streamId) {}

  @override
  Future<void> close(int code, String reason) async {}

  @override
  void sendItem(String streamId, Object? value) {}

  @override
  void endUplink(String streamId) {}
}

const _options = MuxOptions(retryCaps: [Duration.zero]);

void main() {
  group('RustMuxReadyState', () {
    test('commit numbers start at 1 and increase', () {
      final state = RustMuxReadyState(_FakeRustMuxBridge());

      expect(state.lastReadyGenerationNumber, 0);
      expect(state.commit('client-1', '/home/one').number, 1);
      expect(state.lastReadyGenerationNumber, 1);
      expect(state.commit('client-2', '/home/two').number, 2);
      expect(state.lastReadyGenerationNumber, 2);
    });

    test('BigInt bridge values are narrowed to int, including values beyond 2^32', () {
      final bridge = _FakeRustMuxBridge(start: BigInt.two.pow(40));
      final state = RustMuxReadyState(bridge);

      final generation = state.commit('client-1', '/home/one');

      expect(generation.number, 1099511627777);
      expect(state.lastReadyGenerationNumber, 1099511627777);
      expect(identical(generation, state.current), isTrue);
    });

    test('commit forwards clientId and home to the bridge', () {
      final bridge = _FakeRustMuxBridge();
      final state = RustMuxReadyState(bridge);

      state.commit('client-1', '/home/one');

      expect(bridge.commits, <(String, String)>[('client-1', '/home/one')]);
    });

    test('current returns the exact instance commit returned', () {
      final state = RustMuxReadyState(_FakeRustMuxBridge());

      final committed = state.commit('client-1', '/home/one');

      expect(identical(committed, state.current), isTrue);
    });

    test('clear drops the Dart instance before clearing Rust and keeps the count', () {
      late final RustMuxReadyState state;
      final bridge = _FakeRustMuxBridge();
      state = RustMuxReadyState(bridge);
      bridge.onClear = () {
        expect(state.current, isNull, reason: 'Dart clears first, so a failing bridge cannot leave Dart current');
      };
      state.commit('client-1', '/home/one');

      state.clear();

      expect(state.current, isNull);
      expect(state.lastReadyGenerationNumber, 1);
      expect(bridge.clearCalls, 1);
    });

    test('commits continue increasing after clear', () {
      final state = RustMuxReadyState(_FakeRustMuxBridge());
      state.commit('client-1', '/home/one');
      state.clear();

      final second = state.commit('client-2', '/home/two');

      expect(second.number, 2);
      expect(identical(second, state.current), isTrue);
    });

    test('consecutive commits do not share an instance', () {
      final state = RustMuxReadyState(_FakeRustMuxBridge());

      final first = state.commit('client-1', '/home/one');
      final second = state.commit('client-2', '/home/two');

      expect(identical(first, second), isFalse);
      expect(identical(second, state.current), isTrue);
      expect(state.current, isNot(same(first)));
    });
  });

  group('buildMuxReadyState', () {
    test('rustAvailable=false returns DartMuxReadyState even with a bridge', () {
      final state = buildMuxReadyState(
        rustAvailable: false,
        bridge: _FakeRustMuxBridge(),
      );

      expect(state, isA<DartMuxReadyState>());
    });

    test('rustAvailable=true without a bridge falls back to DartMuxReadyState', () {
      final state = buildMuxReadyState(rustAvailable: true, bridge: null);

      expect(state, isA<DartMuxReadyState>());
    });

    test('rustAvailable=true with a bridge instance returns RustMuxReadyState using that instance', () {
      final bridge = _FakeRustMuxBridge();
      final state = buildMuxReadyState(rustAvailable: true, bridge: bridge);

      expect(state, isA<RustMuxReadyState>());
      expect(state.commit('client-1', '/home/one').number, 1);
      expect(bridge.commits, hasLength(1));
    });

    test('muxes that build their own bridge never share state or history', () {
      MuxReadyState build() => buildMuxReadyState(rustAvailable: true, bridge: _FakeRustMuxBridge());

      final first = build();
      final second = build();

      expect(identical(first, second), isFalse);
      expect(first.commit('client-1', '/home/one').number, 1);
      expect(second.commit('client-1', '/home/one').number, 1, reason: 'history must not leak between muxes');
      expect(first.lastReadyGenerationNumber, 1);
    });
  });

  group('DshMux over RustMuxReadyState', () {
    test('ready → loss → reconnect keeps Rust history and revokes old provenance', () async {
      final carrier = _ControlledCarrier();
      final bridge = _FakeRustMuxBridge();
      final readyState = buildMuxReadyState(rustAvailable: true, bridge: bridge);
      expect(readyState, isA<RustMuxReadyState>(), reason: 'this test must exercise the Rust-backed path');
      final client = DshClient.withCarrier(carrier, muxOptions: _options, readyState: readyState);
      addTearDown(client.close);

      final firstReceipt = client.mux.hostEventReceipts.first;
      final firstLinkFuture = carrier.nextLink.future;
      final started = client.mux.ready();
      final firstLink = await firstLinkFuture;
      await firstLink.eventsOpened.future;
      expect(bridge.clearCalls, 0, reason: 'the first connect never clears');
      firstLink.ready();
      final firstGeneration = await started;
      expect(firstGeneration.number, 1);
      expect(client.mux.generation, same(firstGeneration));
      expect(client.mux.lastReadyGenerationNumber, 1);
      expect(bridge.lastNumber, BigInt.one);
      final oldProvenance = (await firstReceipt).provenance;
      expect(oldProvenance.current, isTrue);

      final secondLinkFuture = carrier.nextLink.future;
      client.mux.reconnect();
      expect(bridge.clearCalls, 1, reason: 'loss clears the Rust current exactly once');
      expect(readyState.current, isNull);
      expect(client.mux.generation, isNull);
      expect(client.mux.lastReadyGenerationNumber, 1, reason: 'loss keeps the count');

      final secondLink = await secondLinkFuture;
      await secondLink.eventsOpened.future;
      secondLink.ready();
      expect(client.mux.generation!.number, 2);
      expect(client.mux.generation!.clientId, 'same-wire-client-id');
      expect(client.mux.generation!.home, '/home/u');
      expect(client.mux.lastReadyGenerationNumber, 2);
      expect(bridge.lastNumber, BigInt.two);
      expect(bridge.clearCalls, 1, reason: 'a fresh ready on the new link does not clear');
      expect(oldProvenance.current, isFalse, reason: 'the previous generation lost its identity');
      expect(identical(client.mux.generation, firstGeneration), isFalse);

      final closing = client.close();
      expect(client.mux.lastReadyGenerationNumber, 2, reason: 'history survives close');
      await closing;
      expect(client.mux.state, DshConnectionState.closed);
      expect(bridge.clearCalls, 2, reason: 'close clears the live generation once more');
    });
  });
}
