/// Live driver for the `session/list` capability probe and cursor pagination.
///
/// Reaches a real `dsh web` Host through `OWN_LAUNCH` and drives the wire with
/// [DshRpc] directly: the SDK exposes no paginated `session/list` API yet, so
/// this tool is the only place that speaks the new request shapes. The Node
/// harness owns the seeded corpus and the ordering oracle; this driver reports
/// what the Host answered, mutates the corpus once, and fails fast whenever a
/// response breaks the contract's shape.
///
/// Environment:
///   OWN_LAUNCH     launch URL printed by the Host
///   OWN_WORKSPACE  absolute directory handed to `session/create`
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_client/dsh_client.dart';

Never _fail(String message) => throw StateError(message);

/// Rejects a relative or empty workspace: `session/create` needs an absolute
/// directory, and a null `cwd` would make the Host invent one instead of
/// exercising the seeded workspace the Node harness created.
String _workspaceFromEnvironment() {
  final raw = Platform.environment['OWN_WORKSPACE'];
  if (raw == null || raw.isEmpty) _fail('OWN_WORKSPACE is not set');
  final drive = RegExp(r'^[A-Za-z]:[\\/]');
  final unc = raw.startsWith(r'\\');
  if (!(drive.hasMatch(raw) || unc || raw.startsWith('/'))) {
    _fail('OWN_WORKSPACE is not an absolute path: $raw');
  }
  return raw;
}

Map<String, Object?> _map(Object? value, String label) {
  if (value is! Map) _fail('$label is not an object');
  return value.cast<String, Object?>();
}

List<Object?> _list(Object? value, String label) {
  if (value is! List) _fail('$label is not a list');
  return value.cast<Object?>();
}

/// One pagination page, parsed strictly: `paginationVersion == 1`, a present
/// `nextCursor` (null or a non-empty token of at most 512 UTF-16 units), a
/// `listRevision`, and `items` rows carrying a string `sessionId` plus an
/// integer `updatedAt`.
({List<String> ids, List<int> updatedAt, String? nextCursor, String revision}) _page(Object? response) {
  final map = _map(response, 'session/list page');
  if (map['paginationVersion'] != 1) _fail('a paginated read did not declare paginationVersion 1');
  if (!map.containsKey('nextCursor')) _fail('a paginated read has no nextCursor field');
  final next = map['nextCursor'];
  if (next != null && (next is! String || next.isEmpty || next.length > 512)) {
    _fail('a paginated read has an unusable nextCursor');
  }
  final revision = map['listRevision'];
  if (revision is! String || revision.isEmpty) _fail('a paginated read has no listRevision');
  final ids = <String>[];
  final updatedAt = <int>[];
  for (final item in _list(map['items'], 'items')) {
    final row = _map(item, 'item');
    final id = row['sessionId'];
    if (id is! String || id.isEmpty) _fail('an item has no sessionId');
    final at = row['updatedAt'];
    if (at is! int) _fail('an item has no integer updatedAt');
    ids.add(id);
    updatedAt.add(at);
  }
  return (ids: ids, updatedAt: updatedAt, nextCursor: next as String?, revision: revision);
}

Future<RpcResult> _call(DshClient client, Map<String, Object?> request) =>
    client.rpc.callResult('session/list', <String, Object?>{'_request': request});

Future<String> _code(DshClient client, Map<String, Object?> request) async => switch (await _call(client, request)) {
      RpcOk() => 'success',
      RpcError(:final error) => error.code,
    };

Future<Object?> _value(DshClient client, Map<String, Object?> request) async => switch (await _call(client, request)) {
      RpcOk(:final value) => value,
      RpcError(:final error) => _fail('request failed with ${error.code}'),
    };

Future<({List<String> ids, List<int> updatedAt, String? nextCursor, String revision})> _readPage(
  DshClient client, {
  required int limit,
  String? cursor,
}) async =>
    _page(await _value(client, <String, Object?>{
      'paginationVersion': 1,
      'limit': limit,
      if (cursor != null) 'cursor': cursor,
    }));

/// Flips the first character of the MAC segment; base64url leaves no spare bits
/// in the leading character, so the decoded tag always changes.
String _tamperMac(String token) {
  final parts = token.split('.');
  if (parts.length != 3) _fail('cursor is not three segments');
  final mac = parts[2];
  final head = mac.substring(0, 1) == 'A' ? 'B' : 'A';
  return '${parts[0]}.${parts[1]}.$head${mac.substring(1)}';
}

bool _sameList(List<String> left, List<String> right) {
  if (left.length != right.length) return false;
  for (var index = 0; index < left.length; index += 1) {
    if (left[index] != right[index]) return false;
  }
  return true;
}

/// Drives `session/list` through the public mux stream carrier instead of the
/// unary RPC carrier and reports what the Host actually answered.
///
/// `session/list` is a unary Remote method, so the gateway may refuse to open
/// it as a stream. Nothing here fabricates a Host frame: the outcome is
/// `item`, `error`, `closed`, or `timeout` exactly as observed.
Future<Map<String, Object?>> _muxProbe(DshClient client, Map<String, Object?> request) async {
  final stream = client.mux.open('session/list', <String, Object?>{'_request': request});
  final completer = Completer<Map<String, Object?>>();
  void finish(Map<String, Object?> value) {
    if (!completer.isCompleted) completer.complete(value);
  }

  final subscription = stream.items.listen(
    (item) => finish(<String, Object?>{'outcome': 'item', 'value': item}),
    onError: (Object error) => finish(<String, Object?>{
      'outcome': 'error',
      'kind': error.runtimeType.toString(),
      'code': error is DshRemoteException ? error.code : null,
      'message': error is DshException ? error.message : '$error',
    }),
    onDone: () => finish(<String, Object?>{'outcome': 'closed'}),
    cancelOnError: true,
  );
  final outcome = await completer.future.timeout(
    const Duration(seconds: 20),
    onTimeout: () => <String, Object?>{'outcome': 'timeout'},
  );
  await subscription.cancel();
  await stream.cancel();
  return outcome;
}

Future<void> main() async {
  final launch = DshLaunchUrl.tryParse(Platform.environment['OWN_LAUNCH']!);
  if (launch == null) _fail('OWN_LAUNCH is not a launch URL');
  final workspace = _workspaceFromEnvironment();
  final client = await DshClient.connect(baseUri: launch.baseUri, token: launch.token);
  final out = <String, Object?>{};
  out['workspace'] = workspace;
  try {
    // A legacy `{ items }` body must never satisfy the pagination parser.
    var rejectedLegacyEnvelope = false;
    try {
      _page(<String, Object?>{'items': <Object?>[]});
    } on StateError {
      rejectedLegacyEnvelope = true;
    }
    if (!rejectedLegacyEnvelope) _fail('the pagination parser accepted a legacy envelope');
    out['rejectedLegacyEnvelope'] = rejectedLegacyEnvelope;

    // Capability probe: the same handler and codec answer it, without reading
    // persistence and without consulting bridge version or boot identity.
    final capability = _map(await _value(client, <String, Object?>{'capabilitiesVersion': 1}), 'capability');
    final pagination = _map(capability['sessionListPagination'], 'sessionListPagination');
    if (capability['capabilitiesVersion'] != 1) _fail('capability probe did not declare capabilitiesVersion 1');
    if (pagination['version'] != 1 ||
        pagination['maxLimit'] != 200 ||
        pagination['sort'] != 'updatedAt-desc,sessionId-utf8-asc' ||
        pagination['consistency'] != 'stable-enumeration-v1') {
      _fail('capability probe reported $pagination');
    }
    out['capability'] = capability;

    // Legacy request: the original envelope, no added fields, no re-sorting.
    final legacy = _map(await _value(client, <String, Object?>{}), 'legacy');
    final legacyKeys = legacy.keys.toList()..sort();
    if (legacyKeys.length != 1 || legacyKeys.single != 'items') {
      _fail('legacy response keys changed: $legacyKeys');
    }
    final legacyIds = <String>[];
    for (final item in _list(legacy['items'], 'legacy items')) {
      final id = _map(item, 'legacy item')['sessionId'];
      if (id is! String) _fail('a legacy item has no sessionId');
      legacyIds.add(id);
    }
    out['legacyIds'] = legacyIds;
    out['legacyKeys'] = legacyKeys;

    // Full scan at the page size the SDK will request by default.
    final pages = <List<String>>[];
    final pageUpdatedAt = <List<int>>[];
    final revisions = <String>{};
    final cursorsUsed = <String?>[];
    String? cursor;
    for (var index = 0; index < 32; index += 1) {
      cursorsUsed.add(cursor);
      final page = await _readPage(client, limit: 100, cursor: cursor);
      pages.add(page.ids);
      pageUpdatedAt.add(page.updatedAt);
      revisions.add(page.revision);
      cursor = page.nextCursor;
      if (cursor == null) break;
    }
    if (cursor != null) _fail('a limit=100 scan did not terminate');
    if (cursorsUsed.length < 2 || cursorsUsed[1] == null) _fail('the scan handed out no cursor');
    final secondCursor = cursorsUsed[1]!;
    out['pages'] = pages;
    out['pageUpdatedAt'] = pageUpdatedAt;
    out['cursorLengths'] = cursorsUsed.map((value) => value?.length).toList();
    out['revisions'] = revisions.toList();

    // Another limit must not reorder the corpus, must fill every page but the
    // last, and must end on a null cursor instead of an empty extra page.
    final widePages = <List<String>>[];
    final wideSizes = <int>[];
    String? wideCursor;
    for (var index = 0; index < 32; index += 1) {
      final page = await _readPage(client, limit: 126, cursor: wideCursor);
      widePages.add(page.ids);
      wideSizes.add(page.ids.length);
      wideCursor = page.nextCursor;
      if (wideCursor == null) break;
    }
    if (wideCursor != null) _fail('a limit=126 scan did not terminate');
    if (!_sameList(widePages.expand((page) => page).toList(), pages.expand((page) => page).toList())) {
      _fail('limit=126 and limit=100 disagree on the listing');
    }
    out['widePages'] = widePages;
    out['widePageSizes'] = wideSizes;

    // Re-reading the second page with its issued cursor must return those rows
    // while the authorized enumeration is unchanged.
    final replay = await _readPage(client, limit: 100, cursor: secondCursor);
    out['replayMatchesSecondPage'] = _sameList(replay.ids, pages[1]);

    // Same, real Host, over the public mux stream carrier. `session/list` is a
    // unary Remote method; the gateway is expected to refuse it as a stream.
    // Whatever it answers is reported verbatim, never replaced by a fake pass.
    out['muxCarrier'] = <String, Object?>{
      'capability': await _muxProbe(client, <String, Object?>{'capabilitiesVersion': 1}),
      'legacy': await _muxProbe(client, <String, Object?>{}),
      'page': await _muxProbe(client, <String, Object?>{'paginationVersion': 1, 'limit': 10}),
    };

    // Stable error vocabulary for malformed probes and cursors. The driver only
    // reports what the Host answered; the Node harness owns the expectations.
    final codes = <String, String>{};
    codes['limitZero'] = await _code(client, {'paginationVersion': 1, 'limit': 0});
    codes['limitTooLarge'] = await _code(client, {'paginationVersion': 1, 'limit': 201});
    codes['capabilitiesVersion2'] = await _code(client, {'capabilitiesVersion': 2});
    codes['paginationVersion2'] = await _code(client, {'paginationVersion': 2});
    codes['mixedProbeAndPage'] = await _code(client, {'capabilitiesVersion': 1, 'paginationVersion': 1});
    codes['probeWithLimit'] = await _code(client, {'capabilitiesVersion': 1, 'limit': 10});
    codes['probeWithCursor'] = await _code(client, {'capabilitiesVersion': 1, 'cursor': secondCursor});
    codes['limitOnly'] = await _code(client, {'limit': 10});
    codes['unknownField'] = await _code(client, {'paginationVersion': 1, 'limit': 10, 'extra': true});
    codes['garbageCursor'] = await _code(client, {'paginationVersion': 1, 'limit': 100, 'cursor': 'not-a-cursor'});
    codes['tamperedCursor'] = await _code(client, {'paginationVersion': 1, 'limit': 100, 'cursor': _tamperMac(secondCursor)});
    codes['oversizedCursor'] =
        await _code(client, {'paginationVersion': 1, 'limit': 100, 'cursor': List.filled(600, 'x').join()});
    codes['nonAsciiCursor'] = await _code(client, {'paginationVersion': 1, 'limit': 100, 'cursor': '中文'});
    codes['limitChanged'] = await _code(client, {'paginationVersion': 1, 'limit': 50, 'cursor': secondCursor});
    out['errorCodes'] = codes;

    // One corpus mutation: a new Session changes the authorized enumeration, so
    // the cursor issued before it must be withdrawn instead of skipping or
    // repeating a row.
    final created = _map(
      switch (await client.rpc.callResult('session/create', <String, Object?>{
        'request': <String, Object?>{'cwd': workspace},
      })) {
        RpcOk(:final value) => value,
        RpcError(:final error) => _fail('session/create failed with ${error.code}'),
      },
      'session/create',
    );
    final createdId = created['sessionId'];
    if (createdId is! String || createdId.isEmpty) _fail('session/create returned no sessionId');
    out['createdSessionId'] = createdId;
    out['staleReplay'] = <String, String>{
      'sameLimit': await _code(client, {'paginationVersion': 1, 'limit': 100, 'cursor': secondCursor}),
      'otherLimit': await _code(client, {'paginationVersion': 1, 'limit': 126, 'cursor': secondCursor}),
    };
    final fresh = await _readPage(client, limit: 100);
    out['firstPageAfterMutation'] = fresh.ids;
    out['revisionAfterMutation'] = fresh.revision;
    out['revisionChanged'] = !revisions.contains(fresh.revision);
  } finally {
    await client.close();
  }
  print(jsonEncode(out));
}
