// Her conversation was never the drawer's while 小伙伴 owned it. That feature
// is gone, but the bindings it left in preferences still name exactly which
// rows of this host were hers: the drawer keeps hiding those (and only
// those), read straight from that value — nothing is migrated, deleted or
// rewritten, and a row merely sharing an id on another host is not hers.
//
// The list itself is read right away (a normal conversation must not wait for
// the bindings), but nothing is published before they land: a cold start must
// not show hers even once, and a late read for a host we left must not land on
// the one we switched to.

import 'dart:async';
import 'dart:convert';

import 'package:dsh_app/runtime/runtime_state.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/state/sessions_state.dart';
import 'package:dsh_app/state/settings_state.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../shell/golden_harness.dart' show FakeRuntime, FakeSettings, runningStatus;
import '../workspace/support.dart';

/// A host whose `session/list` can be held open, so a cold start or a host
/// switch overlaps the bindings' read — the case a first frame must not leak.
class _SlowHost extends FakeWorkspaceHost {
  Completer<void>? gate;

  @override
  Future<RpcResult> call(String endpoint, Map<String, Object?> args, {Duration? timeout}) async {
    final wait = gate;
    if (endpoint == 'session/list' && wait != null) await wait.future;
    return super.call(endpoint, args, timeout: timeout);
  }
}

/// The same, but its one held read answers with the rows as they were when it
/// went out. A read that is still out while we leave the host and come back
/// carries a list that is no longer this host's; only that first read waits.
class _LateHost extends FakeWorkspaceHost {
  Completer<void>? hold;

  /// Completes once that first read has taken its rows, so a test changes the
  /// list only after the held answer can no longer follow it.
  final Completer<void> took = Completer<void>();

  bool _held = false;

  @override
  Future<RpcResult> call(String endpoint, Map<String, Object?> args, {Duration? timeout}) async {
    final wait = hold;
    if (endpoint == 'session/list' && wait != null && !_held) {
      _held = true;
      final snapshot = [for (final row in sessions) Map<String, Object?>.of(row)];
      took.complete();
      await wait.future;
      return RpcOk({'items': snapshot});
    }
    return super.call(endpoint, args, timeout: timeout);
  }
}

/// Starts on 本机: the real controller restores a saved host asynchronously,
/// and these tests need a fixed A to leave and come back to.
class _HostSwitch extends ActiveHostController {
  @override
  HostRef build() => HostRef.local;
}

class _Connection extends Notifier<AsyncValue<HostConnection?>> {
  _Connection(this.initial);

  final HostConnection? initial;

  @override
  AsyncValue<HostConnection?> build() => AsyncData(initial);

  void replace(HostConnection? value) => state = AsyncData(value);
}

final _connectionProvider = NotifierProvider<_Connection, AsyncValue<HostConnection?>>(() => _Connection(null));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => WidgetsBinding.instance.handleAppLifecycleStateChanged(AppLifecycleState.resumed));

  test('the bindings it left hide exactly her rows of this host', () async {
    final hostKey = '${HostRef.local.kind.name}:${HostRef.local.id}';
    final saved = {
      hostKey: {'id': 'hers', 'full': true},
      'character:${jsonEncode(hostKey)}:${jsonEncode('import:x')}': {'id': 'hers-role', 'inline': true},
      // Another host's binding: an id it names is not hidden here.
      'ssh:desk': {'id': 'remote-only', 'full': true},
      // A value that isn't a binding is skipped, not treated as a whole.
      'bad-entry': 'not-a-map',
    };
    SharedPreferences.setMockInitialValues({'companion_sessions': jsonEncode(saved)});

    final host = FakeWorkspaceHost();
    host.seedSession('plain', '普通对话', DateTime.utc(2026, 10, 24, 6, 5));
    host.seedSession('hers', '她的旧对话', DateTime.utc(2026, 10, 24, 6, 4));
    host.seedSession('hers-role', '她的另一个身份', DateTime.utc(2026, 10, 24, 6, 3));
    host.seedSession('remote-only', '电脑上的同名对话', DateTime.utc(2026, 10, 24, 6, 2));
    host.seedSession('blank', '空对话', DateTime.utc(2026, 10, 24, 6, 1));
    host.sessions[4]['blank'] = true;
    host.seedSession('child', '子代理', DateTime.utc(2026, 10, 24, 6));
    host.sessions[5]['origin'] = 'subagent';

    final c = ProviderContainer(overrides: workspaceOverrides(host, current: null));
    final client = c.read(activeConnectionProvider).value!.client;
    // Every value the drawer is ever served: a cold start must not show hers
    // even once before the bindings are read.
    final shown = <List<String>>[];
    final sub = c.listen(sessionsProvider, (_, next) {
      final rows = next.value;
      if (rows != null) shown.add([for (final row in rows) row.sessionId]);
    });
    addTearDown(() async {
      sub.close();
      c.dispose();
      await client.close();
    });

    await c.read(sessionsProvider.future);
    await Future<void>.delayed(Duration.zero);

    expect(c.read(sessionsProvider).value!.map((row) => row.sessionId), ['plain', 'remote-only']);
    expect(shown, isNotEmpty);
    for (final rows in shown) {
      expect(rows, isNot(contains('hers')));
      expect(rows, isNot(contains('hers-role')));
    }
    // Read only: nothing is archived or deleted, and the value that names
    // them is exactly as it was.
    expect(host.calls.where((call) => call.$1.contains('archive') || call.$1.contains('delete')), isEmpty);
    final prefs = await SharedPreferences.getInstance();
    expect(jsonDecode(prefs.getString('companion_sessions')!), saved);
  });

  test('a cold start reads right away and still never shows hers', () async {
    SharedPreferences.setMockInitialValues({
      'companion_sessions': jsonEncode({'local:local': {'id': 'hers'}}),
    });

    final host = _SlowHost();
    host.seedSession('plain', '普通对话', DateTime.utc(2026, 10, 24, 6, 5));
    host.seedSession('hers', '她的旧对话', DateTime.utc(2026, 10, 24, 6, 4));
    host.gate = Completer<void>();

    final c = ProviderContainer(overrides: workspaceOverrides(host, current: null));
    final client = c.read(activeConnectionProvider).value!.client;
    final shown = <List<String>>[];
    final sub = c.listen(sessionsProvider, (_, next) {
      final rows = next.value;
      if (rows != null) shown.add([for (final row in rows) row.sessionId]);
    });
    addTearDown(() async {
      sub.close();
      c.dispose();
      await client.close();
    });

    // The first read is out; a refresh asked for meanwhile must join it (the
    // build's waiting chain is visible to it), not read a second time alone.
    final first = c.read(sessionsProvider.future);
    final refreshed = c.read(sessionsProvider.notifier).refresh();
    host.gate!.complete();
    host.gate = null;
    await first;
    await refreshed;
    await Future<void>.delayed(Duration.zero);

    expect(c.read(sessionsProvider).value!.map((row) => row.sessionId), ['plain']);
    expect(shown, isNotEmpty);
    for (final rows in shown) {
      expect(rows, isNot(contains('hers')));
    }
  });

  test('switching hosts drops the old filter and a late read does not land', () async {
    SharedPreferences.setMockInitialValues({
      'companion_sessions': jsonEncode({
        'local:local': {'id': 'hers'},
        'ssh:desk': {'id': 'desk-hers'},
      }),
    });

    final local = _SlowHost();
    local.seedSession('plain', '普通对话', DateTime.utc(2026, 10, 24, 6, 5));
    local.seedSession('hers', '她的旧对话', DateTime.utc(2026, 10, 24, 6, 4));
    local.gate = Completer<void>();

    final remote = FakeWorkspaceHost();
    remote.seedSession('desk-a', '电脑上的对话', DateTime.utc(2026, 10, 24, 6, 3));
    remote.seedSession('desk-hers', '电脑上她的对话', DateTime.utc(2026, 10, 24, 6, 2));

    final localConn = workspaceHost(local);
    final remoteConn = HostConnection(
      client: DshClient.withCarrier(remote),
      isLocal: false,
      kind: HostKind.ssh,
      hostId: 'desk',
    );
    final c = ProviderContainer(overrides: [
      activeHostProvider.overrideWith(_HostSwitch.new),
      _connectionProvider.overrideWith(() => _Connection(localConn)),
      activeConnectionProvider.overrideWith((ref) => ref.watch(_connectionProvider)),
      localRuntimeProvider.overrideWith(() => FakeRuntime(const LocalRuntimeState(loaded: true, status: runningStatus))),
      settingsProvider.overrideWith(() => FakeSettings(const AppSettings(loaded: true))),
    ]);
    addTearDown(() async {
      c.dispose();
      await localConn.client.close();
      await remoteConn.client.close();
    });

    final first = c.read(sessionsProvider.future);
    // The controller the tests run is the real one; `select` is the switch the
    // app itself makes (it also clears the open conversation and saves it).
    c.read(activeHostProvider.notifier).select(HostRef.ssh('desk'));
    c.read(_connectionProvider.notifier).replace(remoteConn);
    final second = c.read(sessionsProvider.future);
    // The local read lands after we already left: it must not be published.
    local.gate!.complete();
    local.gate = null;
    await first;
    await second;
    await Future<void>.delayed(Duration.zero);

    expect(c.read(sessionsProvider).value!.map((row) => row.sessionId), ['desk-a']);
  });

  test('a read still out when we leave and come back does not land', () async {
    SharedPreferences.setMockInitialValues({
      'companion_sessions': jsonEncode({'local:local': {'id': 'hers'}}),
    });

    final local = _LateHost();
    local.seedSession('old-only', '早先的对话', DateTime.utc(2026, 10, 24, 6, 5));
    local.seedSession('hers', '她的旧对话', DateTime.utc(2026, 10, 24, 6, 4));
    local.hold = Completer<void>();

    final remote = FakeWorkspaceHost();
    remote.seedSession('desk-a', '电脑上的对话', DateTime.utc(2026, 10, 24, 6, 3));

    final localConn = workspaceHost(local);
    final remoteConn = HostConnection(
      client: DshClient.withCarrier(remote),
      isLocal: false,
      kind: HostKind.ssh,
      hostId: 'desk',
    );
    final c = ProviderContainer(overrides: [
      activeHostProvider.overrideWith(_HostSwitch.new),
      _connectionProvider.overrideWith(() => _Connection(localConn)),
      activeConnectionProvider.overrideWith((ref) => ref.watch(_connectionProvider)),
      localRuntimeProvider.overrideWith(() => FakeRuntime(const LocalRuntimeState(loaded: true, status: runningStatus))),
      settingsProvider.overrideWith(() => FakeSettings(const AppSettings(loaded: true))),
    ]);
    final shown = <List<String>>[];
    final sub = c.listen(sessionsProvider, (_, next) {
      final rows = next.value;
      if (rows != null) shown.add([for (final row in rows) row.sessionId]);
    });
    addTearDown(() async {
      sub.close();
      c.dispose();
      await localConn.client.close();
      await remoteConn.client.close();
    });

    // This host's first read is out. Leave for another host and come back: the
    // rows it was asked for are not the ones this host lists now.
    final first = c.read(sessionsProvider.future);
    // Only once that read has taken its rows does the host's list change, so
    // the answer is stale by the time it finally arrives.
    await local.took.future;
    local.sessions.clear();
    local.seedSession('new-only', '新对话', DateTime.utc(2026, 10, 24, 6, 6));
    local.seedSession('hers', '她的旧对话', DateTime.utc(2026, 10, 24, 6, 4));

    c.read(activeHostProvider.notifier).select(HostRef.ssh('desk'));
    c.read(_connectionProvider.notifier).replace(remoteConn);
    final second = c.read(sessionsProvider.future);
    c.read(activeHostProvider.notifier).select(HostRef.local);
    c.read(_connectionProvider.notifier).replace(localConn);
    final third = c.read(sessionsProvider.future);
    // The answer of the read we left behind arrives last, with the rows it was
    // asked for: it names neither this host's current list nor its bindings.
    local.hold!.complete();
    local.hold = null;
    await first;
    await second;
    await third;
    await Future<void>.delayed(Duration.zero);

    expect(c.read(sessionsProvider).value!.map((row) => row.sessionId), ['new-only']);
    for (final rows in shown) {
      expect(rows, isNot(contains('old-only')));
      expect(rows, isNot(contains('hers')));
    }
  });

  test('a host whose bindings cannot be read hides nothing of its own', () async {
    SharedPreferences.setMockInitialValues({
      'companion_sessions': jsonEncode({'local:local': {'id': 'hers'}}),
    });

    final local = FakeWorkspaceHost();
    local.seedSession('plain', '普通对话', DateTime.utc(2026, 10, 24, 6, 5));
    local.seedSession('hers', '她的旧对话', DateTime.utc(2026, 10, 24, 6, 4));

    final remote = FakeWorkspaceHost();
    remote.seedSession('desk-a', '电脑上的对话', DateTime.utc(2026, 10, 24, 6, 3));
    // The same id as her local row: on this host it is a normal conversation.
    remote.seedSession('hers', '电脑上的对话', DateTime.utc(2026, 10, 24, 6, 2));

    final localConn = workspaceHost(local);
    final remoteConn = HostConnection(
      client: DshClient.withCarrier(remote),
      isLocal: false,
      kind: HostKind.ssh,
      hostId: 'desk',
    );
    final c = ProviderContainer(overrides: [
      activeHostProvider.overrideWith(_HostSwitch.new),
      _connectionProvider.overrideWith(() => _Connection(localConn)),
      activeConnectionProvider.overrideWith((ref) => ref.watch(_connectionProvider)),
      localRuntimeProvider.overrideWith(() => FakeRuntime(const LocalRuntimeState(loaded: true, status: runningStatus))),
      settingsProvider.overrideWith(() => FakeSettings(const AppSettings(loaded: true))),
    ]);
    addTearDown(() async {
      c.dispose();
      await localConn.client.close();
      await remoteConn.client.close();
    });

    await c.read(sessionsProvider.future);
    expect(c.read(sessionsProvider).value!.map((row) => row.sessionId), ['plain']);

    // The host we switch to has no binding that could be read: nothing is known
    // about its rows, so none of them is hidden — and the set read for the host
    // we left does not carry over to name one of them.
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('companion_sessions', 'not-json');
    c.read(activeHostProvider.notifier).select(HostRef.ssh('desk'));
    c.read(_connectionProvider.notifier).replace(remoteConn);
    await c.read(sessionsProvider.future);
    await Future<void>.delayed(Duration.zero);

    expect(c.read(sessionsProvider).value!.map((row) => row.sessionId), ['desk-a', 'hers']);
  });

  test('an unreadable store keeps the known set instead of dropping it', () async {
    SharedPreferences.setMockInitialValues({
      'companion_sessions': jsonEncode({'local:local': {'id': 'hers'}}),
    });

    final host = FakeWorkspaceHost();
    host.seedSession('plain', '普通对话', DateTime.utc(2026, 10, 24, 6, 5));
    host.seedSession('hers', '她的旧对话', DateTime.utc(2026, 10, 24, 6, 4));

    final c = ProviderContainer(overrides: workspaceOverrides(host, current: null));
    final client = c.read(activeConnectionProvider).value!.client;
    addTearDown(() async {
      c.dispose();
      await client.close();
    });

    await c.read(sessionsProvider.future);
    expect(c.read(sessionsProvider).value!.map((row) => row.sessionId), ['plain']);

    // A later refresh can't parse the value: the set read before stays, so
    // hers is not suddenly shown because the file broke.
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('companion_sessions', 'not-json');
    await c.read(sessionsProvider.notifier).refresh();
    expect(c.read(sessionsProvider).value!.map((row) => row.sessionId), ['plain']);
  });

  test('a store with no bindings hides nothing', () async {
    SharedPreferences.setMockInitialValues({});

    final host = FakeWorkspaceHost();
    host.seedSession('hers', '不是她的对话', DateTime.utc(2026, 10, 24, 6, 5));
    host.seedSession('plain', '普通对话', DateTime.utc(2026, 10, 24, 6, 4));

    final c = ProviderContainer(overrides: workspaceOverrides(host, current: null));
    final client = c.read(activeConnectionProvider).value!.client;
    addTearDown(() async {
      c.dispose();
      await client.close();
    });

    await c.read(sessionsProvider.future);
    expect(c.read(sessionsProvider).value!.map((row) => row.sessionId), ['hers', 'plain']);
  });
}
