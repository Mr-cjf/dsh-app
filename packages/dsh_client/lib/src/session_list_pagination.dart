/// Aggregates `session/list` pages for callers whose Host declared
/// `sessionListPagination.version == 1`, and parses a single such page for a
/// caller that drives paging itself.
///
/// Not exported by `dsh_client.dart`: it is a building block for a future
/// wiring step, not a public API. The caller keeps the RPC call, the background
/// reader and the connection generation it already owns and hands in only a
/// page reader, so nothing here can change the existing `session/list` wire
/// request or fall back to an unpaginated read.
library;

import 'errors.dart';
import 'json.dart';
import 'models.dart';

/// Fetches exactly one page. [cursor] is null for the first request and an
/// exclusive Host cursor afterwards; [limit] is the requested page size.
typedef SessionListPageReader = Future<Object?> Function({required int limit, String? cursor});

/// One parsed `session/list` page: the typed rows plus the Host's explicit
/// continuation cursor.
final class SessionListPage {
  const SessionListPage({required this.sessions, required this.nextCursor});

  /// Typed rows of this page in Host order; duplicates are kept as the Host
  /// sent them.
  final List<SessionSummary> sessions;

  /// The Host's explicit `nextCursor`, or null when this is the last page.
  final String? nextCursor;

  /// Whether the Host handed out a cursor, i.e. another page exists.
  bool get hasMore => nextCursor != null;
}

/// Reads every page of one `session/list` listing and returns the rows in Host
/// order.
///
/// Guarantees:
/// * the first request asks for exactly [limit] rows; every later request
///   passes the previous page's explicit `nextCursor` verbatim;
/// * a page is accepted only when it is an object carrying `items`,
///   `paginationVersion == 1` (an int) and a `nextCursor` key whose value is
///   either null - the last page - or a non-empty cursor of at most
///   [maxCursorLength] UTF-16 units;
/// * a repeated id keeps the row where it was first seen, yet every raw row
///   still counts against [maxRows];
/// * a cursor that reappears anywhere in the chain (A→B→A, or a page that
///   returns its own cursor) fails the whole read;
/// * [maxPages] and [maxRows] are hard budgets: exceeding either throws
///   instead of truncating or asking again. Failures are [DshProtocolException]
///   and nothing is retried.
final class SessionListPagination {
  const SessionListPagination({required this.declaredVersion, required this.readPage});

  /// Host pages stay small enough for one phone screen's worth of rows while a
  /// 20-page budget still covers a few thousand sessions.
  static const int limit = 100;

  /// 20 pages of [limit] rows bound one listing at roughly 2,000 rows.
  static const int maxPages = 20;

  /// Hard cap on raw rows read, duplicates included; 20 * [limit].
  static const int maxRows = 2000;

  /// Cursors are opaque short tokens; anything longer is not a Host cursor.
  static const int maxCursorLength = 512;

  /// The caller's declared `RuntimeCapabilities.sessionListPaginationVersion`.
  /// Anything but the exact version 1 refuses to paginate.
  final int? declaredVersion;
  final SessionListPageReader readPage;

  Future<List<SessionSummary>> readAll() async {
    if (declaredVersion != 1) {
      throw const DshProtocolException(
        'session/list pagination requires a declared sessionListPagination.version 1',
      );
    }
    final sessions = <SessionSummary>[];
    final seenIds = <String>{};
    final seenCursors = <String>{};
    var rawRows = 0;
    String? cursor;
    for (var page = 0; page < maxPages; page++) {
      final parsed = _parseEnvelope(
        await readPage(limit: limit, cursor: cursor),
        'session/list page ${page + 1}',
      );
      rawRows += parsed.items.length;
      if (rawRows > maxRows) {
        throw DshProtocolException('session/list read exceeded $maxRows rows');
      }
      for (final item in parsed.items) {
        final session = SessionSummary.fromJson(item);
        if (seenIds.add(session.sessionId)) sessions.add(session);
      }
      final nextCursor = parsed.nextCursor;
      if (nextCursor == null) return sessions;
      if (!seenCursors.add(nextCursor)) {
        throw DshProtocolException('session/list cursor repeated ($nextCursor); the listing loops');
      }
      cursor = nextCursor;
    }
    throw const DshProtocolException('session/list read exceeded its page budget');
  }

  /// Reads exactly one page: one reader call, no prefetch, no fallback.
  ///
  /// [cursor] is null for the first page and the previous page's verbatim
  /// `nextCursor` afterwards. A bad caller input - an undeclared version or an
  /// unusable cursor - fails before the reader is called, and a malformed
  /// response fails with [DshProtocolException]. No page/row budget applies:
  /// the caller drives paging.
  Future<SessionListPage> fetchPage({String? cursor}) async {
    if (declaredVersion != 1) {
      throw const DshProtocolException(
        'session/list pagination requires a declared sessionListPagination.version 1',
      );
    }
    if (cursor != null && (cursor.isEmpty || cursor.length > maxCursorLength)) {
      throw const DshProtocolException('session/list request has an unusable cursor');
    }
    final parsed = _parseEnvelope(
      await readPage(limit: limit, cursor: cursor),
      'session/list page',
    );
    return SessionListPage(
      sessions: parsed.items.map(SessionSummary.fromJson).toList(growable: false),
      nextCursor: parsed.nextCursor,
    );
  }

  /// The single strict envelope both readers share: an object that declares
  /// exactly `paginationVersion == 1` (an int), an `items` list, and a present
  /// `nextCursor` key that is null (last page) or a non-empty string of at most
  /// [maxCursorLength] UTF-16 units, kept verbatim.
  static ({List<Object?> items, String? nextCursor}) _parseEnvelope(
    Object? response,
    String label,
  ) {
    final map = asMap(response);
    if (map == null) throw DshProtocolException('$label is not an object');
    final version = map['paginationVersion'];
    if (version is! int || version != 1) {
      throw DshProtocolException('$label did not declare pagination version 1');
    }
    final items = asList(map['items']);
    if (items == null) throw DshProtocolException('$label has no items list');
    if (!map.containsKey('nextCursor')) {
      throw DshProtocolException('$label has no nextCursor field');
    }
    final next = map['nextCursor'];
    if (next != null && next is! String) {
      throw DshProtocolException('$label has a non-string nextCursor');
    }
    final nextCursor = asString(next);
    if (nextCursor != null && (nextCursor.isEmpty || nextCursor.length > maxCursorLength)) {
      throw DshProtocolException('$label has an unusable nextCursor');
    }
    return (items: items, nextCursor: nextCursor);
  }
}