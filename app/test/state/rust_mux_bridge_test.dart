import 'dart:async';

import 'package:dsh_app/rust_core/rust_core_bootstrap.dart';
import 'package:dsh_app/src/rust/api/mux_ready_api.dart' as rust;
import 'package:dsh_app/state/rust_mux_bridge.dart';
import 'package:dsh_app/state/rust_mux_ready_state.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_test/flutter_test.dart';

/// Stands in for the generated `MuxReadyBridge`: no FFI, same surface.
class _FakeGeneratedBridge implements rust.MuxReadyBridge {
  _FakeGeneratedBridge({BigInt? last}) : _last = last ?? BigInt.zero;

  BigInt _last;
  final List<(String, String)> commits = <(String, String)>[];

  @override
  bool get isDisposed => false;

  @override
  void dispose() {}

  @override
  BigInt commit({required String clientId, required String home}) {
    commits.add((clientId, home));
    _last += BigInt.one;
    return _last;
  }

  @override
  void clear() {}

  @override
  bool isReady() => false;

  @override
  BigInt lastNumber() => _last;
}

/// In-memory stand-in for one Rust ledger: independent count and history.
class _RecordingBridge implements RustMuxBridge {
  BigInt _last = BigInt.zero;
  int clearCalls = 0;

  @override
  BigInt get lastNumber => _last;

  @override
  BigInt commit(String clientId, String home) {
    _last += BigInt.one;
    return _last;
  }

  @override
  void clear() => clearCalls++;
}

RustCoreBootstrap _bootstrap({
  Future<void> Function()? init,
  bool available = true,
}) => RustCoreBootstrap(
  init: init ?? () async {},
  nativeAvailable: () => available,
);

void main() {
  group('FrbRustMuxBridge', () {
    test('forwards u64-sized BigInt generations without narrowing', () {
      final inner = _FakeGeneratedBridge(last: BigInt.parse('18446744073709551614'));
      final bridge = FrbRustMuxBridge(inner);

      final committed = bridge.commit('client-1', '/home/one');

      expect(committed, BigInt.parse('18446744073709551615'), reason: 'BigInt passes through exactly');
      expect(bridge.lastNumber, BigInt.parse('18446744073709551615'));
      expect(inner.commits, <(String, String)>[('client-1', '/home/one')]);
    });
  });

  group('newMuxReadyState', () {
    test('does not build a bridge before the core finishes initializing', () async {
      final initGate = Completer<void>();
      final built = <RustMuxBridge>[];
      final future = newMuxReadyState(
        bootstrap: _bootstrap(init: () => initGate.future),
        createBridge: () {
          final bridge = _RecordingBridge();
          built.add(bridge);
          return bridge;
        },
      );

      expect(built, isEmpty, reason: 'the bridge needs an initialized core');

      initGate.complete();
      final state = await future;

      expect(built, hasLength(1));
      expect(state, isA<RustMuxReadyState>());
    });

    test('rethrows the initialization error unchanged', () async {
      final error = StateError('rust core init failed');
      var builds = 0;
      final future = newMuxReadyState(
        bootstrap: _bootstrap(init: () async {
          throw error;
        }),
        createBridge: () {
          builds++;
          return _RecordingBridge();
        },
      );

      await expectLater(future, throwsA(same(error)));
      expect(builds, 0, reason: 'no bridge without an initialized core');
    });

    test('rethrows the bridge construction error unchanged', () async {
      final error = StateError('bindings not registered');
      final future = newMuxReadyState(
        bootstrap: _bootstrap(),
        createBridge: () => throw error,
      );

      await expectLater(future, throwsA(same(error)));
    });

    test('returns the Dart state without building a bridge off a native core', () async {
      var initCalls = 0;
      final state = await newMuxReadyState(
        bootstrap: _bootstrap(
          init: () async {
            initCalls++;
          },
          available: false,
        ),
        createBridge: () => throw StateError('must not build a native bridge off Android'),
      );

      expect(state, isA<DartMuxReadyState>());
      expect(initCalls, 0, reason: 'the unavailable core is never started');
    });

    test('gives each mux its own bridge, history, and generation', () async {
      final created = <_RecordingBridge>[];
      final bootstrap = _bootstrap();
      Future<MuxReadyState> open() => newMuxReadyState(
        bootstrap: bootstrap,
        createBridge: () {
          final bridge = _RecordingBridge();
          created.add(bridge);
          return bridge;
        },
      );

      final first = await open();
      final second = await open();

      expect(created, hasLength(2), reason: 'one bridge per mux, never shared or cached');
      expect(identical(created[0], created[1]), isFalse);
      expect(identical(first, second), isFalse);
      expect(first, isA<RustMuxReadyState>());
      expect(second, isA<RustMuxReadyState>());

      final firstGeneration = first.commit('client-1', '/home/one');
      expect(firstGeneration.number, 1);
      expect(second.lastReadyGenerationNumber, 0, reason: 'history must not leak between muxes');
      expect(first.lastReadyGenerationNumber, 1);

      first.clear();
      expect(first.lastReadyGenerationNumber, 1, reason: 'loss keeps the count');
      expect(created[0].clearCalls, 1);
      expect(created[1].clearCalls, 0, reason: 'clearing one mux must not touch the other ledger');
      final secondGeneration = second.commit('client-1', '/home/one');
      expect(secondGeneration.number, 1, reason: 'one clear must not reset the other ledger');
      expect(identical(secondGeneration, firstGeneration), isFalse, reason: 'each mux builds its own generation');
    });
  });
}
