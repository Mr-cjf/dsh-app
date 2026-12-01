import 'package:dsh_client/dsh_client.dart';
import 'package:dsh_client/src/session_list_pagination.dart';
import 'package:test/test.dart';

Map<String, Object?> row(String sessionId, {int updatedAt = 0}) => {
  'sessionId': sessionId,
  'updatedAt': updatedAt,
};

Map<String, Object?> page(List<Object?> items, String? nextCursor) => {
  'paginationVersion': 1,
  'items': items,
  'nextCursor': nextCursor,
};

/// Scripted page reader that records every request it served.
final class _Reader {
  _Reader(this.pages);

  final List<Object?> pages;
  final List<({int limit, String? cursor})> calls = [];

  Future<Object?> call({required int limit, String? cursor}) async {
    calls.add((limit: limit, cursor: cursor));
    if (calls.length > pages.length) {
      throw StateError('page ${calls.length} requested but only ${pages.length} scripted');
    }
    return pages[calls.length - 1];
  }
}

SessionListPagination aggregation(int? declaredVersion, _Reader reader) =>
    SessionListPagination(declaredVersion: declaredVersion, readPage: reader.call);

Future<List<SessionSummary>> runSingle(Object? response) =>
    SessionListPagination(
      declaredVersion: 1,
      readPage: ({required int limit, String? cursor}) async => response,
    ).readAll();

void main() {
  test('aggregates pages in Host order with the page limit and exclusive cursors', () async {
    final reader = _Reader([
      page([row('a'), row('b')], 'c1'),
      page([row('c')], 'c2'),
      page(const [], null),
    ]);

    final sessions = await aggregation(1, reader).readAll();

    expect(sessions.map((s) => s.sessionId), ['a', 'b', 'c']);
    expect(
      sessions.map((s) => s.updatedAt.millisecondsSinceEpoch),
      [0, 0, 0],
    );
    expect(reader.calls, [
      (limit: SessionListPagination.limit, cursor: null),
      (limit: SessionListPagination.limit, cursor: 'c1'),
      (limit: SessionListPagination.limit, cursor: 'c2'),
    ]);
  });

  test('a first page that already ends produces the single page', () async {
    final reader = _Reader([
      page([row('only')], null),
    ]);

    expect((await aggregation(1, reader).readAll()).map((s) => s.sessionId), ['only']);
    expect(reader.calls, hasLength(1));
  });

  test('an empty last page keeps the earlier rows and adds nothing', () async {
    final reader = _Reader([
      page([row('a')], 'c1'),
      page(const [], null),
    ]);

    expect((await aggregation(1, reader).readAll()).map((s) => s.sessionId), ['a']);
    expect(reader.calls, hasLength(2));
  });

  test('repeated ids keep the first row seen', () async {
    final reader = _Reader([
      page([row('a', updatedAt: 1), row('b', updatedAt: 2)], 'c1'),
      page([row('a', updatedAt: 3), row('c', updatedAt: 4)], null),
    ]);

    final sessions = await aggregation(1, reader).readAll();

    expect(sessions.map((s) => s.sessionId), ['a', 'b', 'c']);
    expect(sessions.first.updatedAt.millisecondsSinceEpoch, 1);
  });

  test('row budget counts raw rows, duplicates included', () async {
    final duplicates = List<Object?>.generate(SessionListPagination.maxRows + 1, (_) => row('a'));
    final reader = _Reader([page(duplicates, null)]);

    await expectLater(aggregation(1, reader).readAll(), throwsA(isA<DshProtocolException>()));
  });

  test('page budget stops a Host that keeps handing out fresh cursors', () async {
    final reader = _Reader([
      for (var i = 0; i < SessionListPagination.maxPages + 3; i++) page([row('s$i')], 'c$i'),
    ]);

    await expectLater(aggregation(1, reader).readAll(), throwsA(isA<DshProtocolException>()));
    expect(reader.calls, hasLength(SessionListPagination.maxPages));
  });

  test('a cursor chain that returns to an earlier cursor fails without retrying', () async {
    final reader = _Reader([
      page([row('a')], 'A'),
      page([row('b')], 'B'),
      page([row('c')], 'A'),
    ]);

    await expectLater(aggregation(1, reader).readAll(), throwsA(isA<DshProtocolException>()));
    expect(reader.calls, hasLength(3));
  });

  test('a cursor that repeats itself fails', () async {
    final reader = _Reader([
      page([row('a')], 'A'),
      page([row('b')], 'A'),
    ]);

    await expectLater(aggregation(1, reader).readAll(), throwsA(isA<DshProtocolException>()));
  });

  test('a caller that never declared version 1 is refused before any request', () async {
    for (final version in [null, 0, 2]) {
      final reader = _Reader([page([row('a')], null)]);
      await expectLater(aggregation(version, reader).readAll(), throwsA(isA<DshProtocolException>()));
      expect(reader.calls, isEmpty, reason: 'declared version $version');
    }
  });

  test('malformed pages fail with a typed exception and no follow-up request', () async {
    final bad = <String, Object?>{
      'not an object': null,
      'items missing': {'paginationVersion': 1, 'nextCursor': null},
      'items not a list': {'paginationVersion': 1, 'items': 'x', 'nextCursor': null},
      'version missing': {'items': const [], 'nextCursor': null},
      'version 2': {'paginationVersion': 2, 'items': const [], 'nextCursor': null},
      'version wrong type': {'paginationVersion': '1', 'items': const [], 'nextCursor': null},
      'nextCursor missing': {'paginationVersion': 1, 'items': const []},
      'nextCursor empty': {'paginationVersion': 1, 'items': const [], 'nextCursor': ''},
      'nextCursor wrong type': {'paginationVersion': 1, 'items': const [], 'nextCursor': 0},
      'nextCursor too long': {
        'paginationVersion': 1,
        'items': const [],
        'nextCursor': List.filled(SessionListPagination.maxCursorLength + 1, 'x').join(),
      },
    };
    for (final entry in bad.entries) {
      await expectLater(
        runSingle(entry.value),
        throwsA(isA<DshProtocolException>()),
        reason: entry.key,
      );
    }
  });

  test('an invalid later page fails the whole read instead of truncating it', () async {
    final reader = _Reader([
      page([row('a')], 'c1'),
      {'paginationVersion': 1, 'items': const []},
    ]);

    await expectLater(aggregation(1, reader).readAll(), throwsA(isA<DshProtocolException>()));
    expect(reader.calls, hasLength(2));
  });
}