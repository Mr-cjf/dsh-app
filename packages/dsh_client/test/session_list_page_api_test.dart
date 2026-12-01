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

/// Scripted one-page reader that records every request it served.
final class _Reader {
  _Reader(this.responses);

  final List<Object?> responses;
  final List<({int limit, String? cursor})> calls = [];

  Future<Object?> call({required int limit, String? cursor}) async {
    calls.add((limit: limit, cursor: cursor));
    if (calls.length > responses.length) {
      throw StateError('page ${calls.length} requested but only ${responses.length} scripted');
    }
    return responses[calls.length - 1];
  }
}

SessionListPagination pagination(int? declaredVersion, _Reader reader) =>
    SessionListPagination(declaredVersion: declaredVersion, readPage: reader.call);

void main() {
  test('the first page asks for the page limit with no cursor', () async {
    final reader = _Reader([
      page([row('a'), row('b')], 'c1'),
    ]);

    final result = await pagination(1, reader).fetchPage();

    expect(result.sessions.map((s) => s.sessionId), ['a', 'b']);
    expect(result.nextCursor, 'c1');
    expect(result.hasMore, isTrue);
    expect(reader.calls, [(limit: SessionListPagination.limit, cursor: null)]);
  });

  test('a continuation page passes the cursor verbatim and only the reader once', () async {
    final reader = _Reader([
      page([row('c')], 'c2'),
    ]);

    final result = await pagination(1, reader).fetchPage(cursor: 'c1');

    expect(result.sessions.map((s) => s.sessionId), ['c']);
    expect(result.nextCursor, 'c2');
    expect(reader.calls, [(limit: SessionListPagination.limit, cursor: 'c1')]);
  });

  test('a last page has a null cursor and no more pages', () async {
    final reader = _Reader([
      page([row('z')], null),
    ]);

    final result = await pagination(1, reader).fetchPage(cursor: 'c1');

    expect(result.sessions.map((s) => s.sessionId), ['z']);
    expect(result.nextCursor, isNull);
    expect(result.hasMore, isFalse);
    expect(reader.calls, hasLength(1));
  });

  test('an empty page is a valid terminal page', () async {
    final reader = _Reader([
      page(const [], null),
    ]);

    final result = await pagination(1, reader).fetchPage(cursor: 'c1');

    expect(result.sessions, isEmpty);
    expect(result.hasMore, isFalse);
  });

  test('a single page is not limited by the readAll page or row budgets', () async {
    final rows = List<Object?>.generate(SessionListPagination.maxRows + 5, (i) => row('s$i'));
    final reader = _Reader([
      page(rows, 'c1'),
    ]);

    final result = await pagination(1, reader).fetchPage();

    expect(result.sessions, hasLength(SessionListPagination.maxRows + 5));
    expect(result.hasMore, isTrue);
    expect(reader.calls, hasLength(1));
  });

  test('duplicate ids inside one page are kept as the Host sent them', () async {
    final reader = _Reader([
      page([row('a', updatedAt: 1), row('a', updatedAt: 2)], null),
    ]);

    final result = await pagination(1, reader).fetchPage();

    expect(result.sessions.map((s) => s.sessionId), ['a', 'a']);
    expect(result.sessions.map((s) => s.updatedAt.millisecondsSinceEpoch), [1, 2]);
  });

  test('a 512 unit cursor is accepted verbatim and a 513 unit one is rejected', () async {
    final atLimit = List.filled(SessionListPagination.maxCursorLength, 'x').join();
    final accepted = await pagination(
      1,
      _Reader([page(const [], atLimit)]),
    ).fetchPage();
    expect(accepted.nextCursor, atLimit);

    final tooLong = List.filled(SessionListPagination.maxCursorLength + 1, 'x').join();
    final reader = _Reader([page(const [], tooLong)]);
    await expectLater(
      pagination(1, reader).fetchPage(),
      throwsA(isA<DshProtocolException>()),
    );
    expect(reader.calls, hasLength(1));
  });

  test('a 512 UTF-16 unit cursor of surrogate pairs is accepted', () async {
    // A surrogate pair is two UTF-16 units, so 256 emoji reach exactly 512.
    final emoji = '\u{1F600}';
    final atLimit = List.filled(256, emoji).join();
    expect(atLimit.length, SessionListPagination.maxCursorLength);

    final accepted = await pagination(
      1,
      _Reader([page(const [], atLimit)]),
    ).fetchPage();
    expect(accepted.nextCursor, atLimit);
  });

  test('an undeclared or non-1 version is refused before the reader is called', () async {
    for (final version in [null, 0, 2]) {
      final reader = _Reader([page([row('a')], null)]);
      await expectLater(
        pagination(version, reader).fetchPage(),
        throwsA(isA<DshProtocolException>()),
        reason: 'declared version $version',
      );
      await expectLater(
        pagination(version, reader).fetchPage(cursor: 'c1'),
        throwsA(isA<DshProtocolException>()),
        reason: 'declared version $version, cursor',
      );
      expect(reader.calls, isEmpty, reason: 'declared version $version');
    }
  });

  test('a bad request cursor is refused before the reader is called', () async {
    for (final cursor in ['', List.filled(SessionListPagination.maxCursorLength + 1, 'x').join()]) {
      final reader = _Reader([page(const [], null)]);
      await expectLater(
        pagination(1, reader).fetchPage(cursor: cursor),
        throwsA(isA<DshProtocolException>()),
      );
      expect(reader.calls, isEmpty);
    }
  });

  test('malformed responses fail with a typed exception and never call again', () async {
    final bad = <String, Object?>{
      'not an object': null,
      'not an object (string)': 'nope',
      'items missing': {'paginationVersion': 1, 'nextCursor': null},
      'items not a list': {'paginationVersion': 1, 'items': 'x', 'nextCursor': null},
      'version missing': {'items': const [], 'nextCursor': null},
      'version 2': {'paginationVersion': 2, 'items': const [], 'nextCursor': null},
      'version wrong type': {'paginationVersion': '1', 'items': const [], 'nextCursor': null},
      'nextCursor missing': {'paginationVersion': 1, 'items': const []},
      'nextCursor empty': {'paginationVersion': 1, 'items': const [], 'nextCursor': ''},
      'nextCursor wrong type': {'paginationVersion': 1, 'items': const [], 'nextCursor': 0},
    };
    for (final entry in bad.entries) {
      final reader = _Reader([entry.value]);
      await expectLater(
        pagination(1, reader).fetchPage(),
        throwsA(isA<DshProtocolException>()),
        reason: entry.key,
      );
      expect(reader.calls, hasLength(1), reason: entry.key);
    }
  });

  test('a reader that throws is not retried and nothing is fabricated', () async {
    var calls = 0;
    final paginationWithThrowingReader = SessionListPagination(
      declaredVersion: 1,
      readPage: ({required int limit, String? cursor}) async {
        calls++;
        throw StateError('backend down');
      },
    );

    await expectLater(
      paginationWithThrowingReader.fetchPage(),
      throwsA(isA<StateError>()),
    );
    expect(calls, 1);
  });
}