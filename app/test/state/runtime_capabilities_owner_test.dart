// Runtime capabilities ownership tests.
//
// HTTP capabilities are always displayed for the active HTTP host, but only
// an owner with a live mux generation may authorize paginated reads. A late
// answer from an old host, client, identity or mux generation must never
// become authoritative.
//
// The fake mux never calls ready()/start(): the owner is supposed to observe
// mux.states, not drive the connection.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/state/read_list_identity.dart';
import 'package:dsh_app/state/runtime_capabilities_state.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../plugins/support/fake_plugin_host.dart';
import 'read_list_refresh_test.dart'
    show
        SwitchConnection,
        SwitchIdentity,
        switchConnectionProvider,
        switchIdentityProvider;

class _SwitchHost extends ActiveHostController {
  _SwitchHost(this.initial);

  final HostRef initial;

  @override
  HostRef build() => initial;

  void set(HostRef value) => state = value;
}

class _ScriptedConnection extends DshConnection {
  _ScriptedConnection() : super(Uri.parse('http://127.0.0.1:9'));

  final List<String> paths = [];
  final List<Completer<DshHttpResponse>> _pending = [];

  @override
  Future<DshHttpResponse> get(
    String path, {
    Map<String, String>? query,
    Map<String, String>? headers,
    Duration? timeout,
    bool followRedirects = true,
    int? maxResponseBytes,
  }) {
    paths.add(path);
    final completer = Completer<DshHttpResponse>();
    _pending.add(completer);
    return completer.future;
  }

  void answer(int index, DshHttpResponse response) {
    final completer = _pending[index];
    if (completer.isCompleted) {
      throw StateError('request $index already answered');
    }
    completer.complete(response);
  }
}

class _TestMux extends DshMux {
  _TestMux(super.carrier);

  final StreamController<DshConnectionState> _events =
      StreamController<DshConnectionState>.broadcast();
  DshConnectionState _state = DshConnectionState.idle;
  MuxGeneration? _generation;
  int readyCalls = 0;
  int startCalls = 0;

  @override
  DshConnectionState get state => _state;

  @override
  Stream<DshConnectionState> get states => _events.stream;

  @override
  MuxGeneration? get generation =>
      _state == DshConnectionState.connected ? _generation : null;

  @override
  Future<MuxGeneration> ready({Duration? timeout}) {
    readyCalls++;
    return Completer<MuxGeneration>().future;
  }

  @override
  Future<MuxGeneration> start({Duration? timeout}) {
    startCalls++;
    return Completer<MuxGeneration>().future;
  }

  void publish(DshConnectionState state, [MuxGeneration? generation]) {
    _state = state;
    _generation = generation;
    _events.add(state);
  }

  Future<void> dispose() => _events.close();
}

class _Client extends DshClient {
  _Client(this.scripted) : super.withCarrier(DshHttpCarrier(scripted));

  final _ScriptedConnection scripted;
  late final _TestMux testMux = _TestMux(carrier);

  @override
  DshMux get mux => testMux;
}

DshHttpResponse _capabilities({
  String bootId = 'boot-a',
  int paginationVersion = 1,
}) {
  return DshHttpResponse(
    200,
    'application/json',
    Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'v': 1,
          'bootId': bootId,
          'sessionListPagination': {'version': paginationVersion},
        }),
      ),
    ),
  );
}

ProviderContainer _container({
  required _SwitchHost host,
  required SwitchConnection connection,
  required SwitchIdentity identity,
}) {
  final container = ProviderContainer(
    overrides: [
      activeHostProvider.overrideWith(() => host),
      switchConnectionProvider.overrideWith(() => connection),
      activeConnectionProvider.overrideWith(
        (ref) => ref.watch(switchConnectionProvider),
      ),
      switchIdentityProvider.overrideWith(() => identity),
      readListIdentityProvider.overrideWith(
        (ref) => ref.watch(switchIdentityProvider),
      ),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

void main() {
  test('idle mux still shows HTTP capabilities but never authorizes', () async {
    final client = _Client(_ScriptedConnection());
    final host = _SwitchHost(HostRef.local);
    final connection = SwitchConnection(
      HostConnection(client: client, isLocal: true),
    );
    final identity = SwitchIdentity(ReadListIdentity.of(['identity-a']));
    final container = _container(
      host: host,
      connection: connection,
      identity: identity,
    );
    final subscription = container.listen(
      runtimeCapabilitiesProvider,
      (_, __) {},
    );
    addTearDown(subscription.close);
    addTearDown(client.testMux.dispose);

    await pumpEventQueue();
    expect(client.scripted.paths, [runtimeCapabilitiesPath]);

    client.scripted.answer(0, _capabilities(bootId: 'boot-a'));
    final capabilities = await container.read(
      runtimeCapabilitiesProvider.future,
    );

    expect(capabilities, isNotNull);
    expect(capabilities?.bootId, 'boot-a');
    expect(capabilities?.supportsSessionListPagination, isTrue);
    expect(
      container.read(runtimeCapabilitiesOwnerProvider)?.generation,
      isNull,
    );
    expect(container.read(runtimeCapabilitiesAuthorityProvider), isNull);
    expect(client.testMux.readyCalls, 0);
    expect(client.testMux.startCalls, 0);
  });

  test(
    'a live generation turns the same capabilities into an authorization',
    () async {
      final client = _Client(_ScriptedConnection());
      final host = _SwitchHost(HostRef.local);
      final connection = SwitchConnection(
        HostConnection(client: client, isLocal: true),
      );
      final identity = SwitchIdentity(ReadListIdentity.of(['identity-a']));
      final container = _container(
        host: host,
        connection: connection,
        identity: identity,
      );
      final subscription = container.listen(
        runtimeCapabilitiesProvider,
        (_, __) {},
      );
      addTearDown(subscription.close);
      addTearDown(client.testMux.dispose);

      await pumpEventQueue();
      expect(client.scripted.paths, [runtimeCapabilitiesPath]);
      client.scripted.answer(0, _capabilities(bootId: 'before-ready'));
      expect(
        (await container.read(runtimeCapabilitiesProvider.future))?.bootId,
        'before-ready',
      );
      expect(container.read(runtimeCapabilitiesAuthorityProvider), isNull);

      const generation = MuxGeneration(1, 'client', '/fixture');
      client.testMux.publish(DshConnectionState.connected, generation);
      await pumpEventQueue();

      expect(client.scripted.paths.length, 2);
      client.scripted.answer(1, _capabilities(bootId: 'ready'));
      final capabilities = await container.read(
        runtimeCapabilitiesProvider.future,
      );

      expect(capabilities?.bootId, 'ready');
      expect(
        container.read(runtimeCapabilitiesAuthorityProvider),
        same(capabilities),
      );
      expect(
        container.read(runtimeCapabilitiesOwnerProvider)?.generation,
        same(generation),
      );
      expect(client.testMux.readyCalls, 0);
      expect(client.testMux.startCalls, 0);
    },
  );

  test('a late answer from an old generation cannot authorize', () async {
    final client = _Client(_ScriptedConnection());
    final host = _SwitchHost(HostRef.local);
    final connection = SwitchConnection(
      HostConnection(client: client, isLocal: true),
    );
    final identity = SwitchIdentity(ReadListIdentity.of(['identity-a']));
    final container = _container(
      host: host,
      connection: connection,
      identity: identity,
    );

    const firstGeneration = MuxGeneration(1, 'client', '/fixture');
    client.testMux.publish(DshConnectionState.connected, firstGeneration);

    final subscription = container.listen(
      runtimeCapabilitiesProvider,
      (_, __) {},
    );
    addTearDown(subscription.close);
    addTearDown(client.testMux.dispose);

    await pumpEventQueue();
    expect(client.scripted.paths.length, 1);

    const secondGeneration = MuxGeneration(2, 'client', '/fixture');
    client.testMux.publish(DshConnectionState.connected, secondGeneration);
    await pumpEventQueue();
    expect(client.scripted.paths.length, 2);

    client.scripted.answer(0, _capabilities(bootId: 'generation-1'));
    await pumpEventQueue();
    expect(container.read(runtimeCapabilitiesProvider).isLoading, isTrue);
    expect(container.read(runtimeCapabilitiesAuthorityProvider), isNull);

    client.scripted.answer(1, _capabilities(bootId: 'generation-2'));
    final capabilities = await container.read(
      runtimeCapabilitiesProvider.future,
    );

    expect(capabilities?.bootId, 'generation-2');
    expect(
      container.read(runtimeCapabilitiesAuthorityProvider)?.bootId,
      'generation-2',
    );
  });

  test('a late answer from an old host and client cannot authorize', () async {
    final first = _Client(_ScriptedConnection());
    final second = _Client(_ScriptedConnection());
    final host = _SwitchHost(HostRef.local);
    final connection = SwitchConnection(
      HostConnection(client: first, isLocal: true),
    );
    final identity = SwitchIdentity(ReadListIdentity.of(['identity-a']));
    final container = _container(
      host: host,
      connection: connection,
      identity: identity,
    );

    const firstGeneration = MuxGeneration(1, 'client-1', '/fixture');
    const secondGeneration = MuxGeneration(1, 'client-2', '/fixture');
    first.testMux.publish(DshConnectionState.connected, firstGeneration);
    second.testMux.publish(DshConnectionState.connected, secondGeneration);

    final subscription = container.listen(
      runtimeCapabilitiesProvider,
      (_, __) {},
    );
    addTearDown(subscription.close);
    addTearDown(first.testMux.dispose);
    addTearDown(second.testMux.dispose);

    await pumpEventQueue();
    expect(first.scripted.paths.length, 1);

    host.set(const HostRef.ssh('remote'));
    connection.set(
      HostConnection(
        client: second,
        isLocal: false,
        kind: HostKind.ssh,
        hostId: 'remote',
      ),
    );
    await pumpEventQueue();
    expect(second.scripted.paths.length, 1);

    first.scripted.answer(0, _capabilities(bootId: 'old-host'));
    await pumpEventQueue();
    expect(container.read(runtimeCapabilitiesAuthorityProvider), isNull);

    second.scripted.answer(0, _capabilities(bootId: 'new-host'));
    final capabilities = await container.read(
      runtimeCapabilitiesProvider.future,
    );

    expect(capabilities?.bootId, 'new-host');
    expect(
      container.read(runtimeCapabilitiesOwnerProvider)?.host,
      const HostRef.ssh('remote'),
    );
    expect(
      container.read(runtimeCapabilitiesAuthorityProvider)?.bootId,
      'new-host',
    );
  });

  test('a late answer from an old identity cannot authorize', () async {
    final client = _Client(_ScriptedConnection());
    final host = _SwitchHost(HostRef.local);
    final connection = SwitchConnection(
      HostConnection(client: client, isLocal: true),
    );
    final identity = SwitchIdentity(ReadListIdentity.of(['identity-a']));
    final container = _container(
      host: host,
      connection: connection,
      identity: identity,
    );

    const generation = MuxGeneration(1, 'client', '/fixture');
    client.testMux.publish(DshConnectionState.connected, generation);

    final subscription = container.listen(
      runtimeCapabilitiesProvider,
      (_, __) {},
    );
    addTearDown(subscription.close);
    addTearDown(client.testMux.dispose);

    await pumpEventQueue();
    expect(client.scripted.paths.length, 1);

    identity.set(ReadListIdentity.of(['identity-b']));
    await pumpEventQueue();
    expect(client.scripted.paths.length, 2);

    client.scripted.answer(0, _capabilities(bootId: 'identity-a'));
    await pumpEventQueue();
    expect(container.read(runtimeCapabilitiesAuthorityProvider), isNull);

    client.scripted.answer(1, _capabilities(bootId: 'identity-b'));
    final capabilities = await container.read(
      runtimeCapabilitiesProvider.future,
    );

    expect(capabilities?.bootId, 'identity-b');
    expect(
      container.read(runtimeCapabilitiesAuthorityProvider)?.bootId,
      'identity-b',
    );
  });

  test('bootId changes are not part of the owner', () async {
    final client = _Client(_ScriptedConnection());
    final host = _SwitchHost(HostRef.local);
    final connection = SwitchConnection(
      HostConnection(client: client, isLocal: true),
    );
    final identity = SwitchIdentity(ReadListIdentity.of(['identity-a']));
    final container = _container(
      host: host,
      connection: connection,
      identity: identity,
    );

    const generation = MuxGeneration(1, 'client', '/fixture');
    client.testMux.publish(DshConnectionState.connected, generation);

    final subscription = container.listen(
      runtimeCapabilitiesProvider,
      (_, __) {},
    );
    addTearDown(subscription.close);
    addTearDown(client.testMux.dispose);

    await pumpEventQueue();
    client.scripted.answer(0, _capabilities(bootId: 'boot-a'));
    expect(
      (await container.read(runtimeCapabilitiesProvider.future))?.bootId,
      'boot-a',
    );
    expect(
      container.read(runtimeCapabilitiesAuthorityProvider)?.bootId,
      'boot-a',
    );
    final ownerBefore = container.read(runtimeCapabilitiesOwnerProvider);

    container.invalidate(runtimeCapabilitiesProvider);
    await pumpEventQueue();
    expect(client.scripted.paths.length, 2);
    client.scripted.answer(1, _capabilities(bootId: 'boot-b'));
    final capabilities = await container.read(
      runtimeCapabilitiesProvider.future,
    );

    expect(capabilities?.bootId, 'boot-b');
    expect(
      container.read(runtimeCapabilitiesAuthorityProvider)?.bootId,
      'boot-b',
    );
    expect(container.read(runtimeCapabilitiesOwnerProvider), ownerBefore);
    expect(
      container.read(runtimeCapabilitiesOwnerProvider)?.generation,
      same(generation),
    );
  });

  test(
    'a carrier without the HTTP capability route yields no owner or request',
    () async {
      final carrier = FakePluginCarrier();
      final client = DshClient.withCarrier(carrier);
      final host = _SwitchHost(HostRef.local);
      final connection = SwitchConnection(
        HostConnection(client: client, isLocal: true),
      );
      final identity = SwitchIdentity(ReadListIdentity.of(['identity-a']));
      final container = _container(
        host: host,
        connection: connection,
        identity: identity,
      );
      final subscription = container.listen(
        runtimeCapabilitiesProvider,
        (_, __) {},
      );
      addTearDown(subscription.close);

      await pumpEventQueue();
      expect(container.read(runtimeCapabilitiesOwnerProvider), isNull);
      expect(await container.read(runtimeCapabilitiesProvider.future), isNull);
      expect(container.read(runtimeCapabilitiesAuthorityProvider), isNull);
      expect(carrier.calls, isEmpty);
    },
  );
}
