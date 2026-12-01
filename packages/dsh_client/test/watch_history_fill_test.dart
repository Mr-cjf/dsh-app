import 'package:test/test.dart';

import 'support/history_fill_harness.dart';

Map<int, List<Map<String, Object?>>> _unequalPages() => {
  11: [
    for (final seq in [7, 8, 9, 10, 11, 12]) historyFrame(seq),
  ],
  7: [
    for (final seq in [5, 6, 7]) historyFrame(seq),
  ],
  5: [
    for (final seq in [0, 1, 2, 3, 4, 5]) historyFrame(seq),
  ],
};

void main() {
  for (final sync in [false, true]) {
    test('a new connection replaces the window instead of repairing it (sync: $sync)', () async {
      final h = await HistoryFillHarness.start(cursor: 11, pages: _unequalPages(), includeSyncEvents: sync);
      try {
        h.reconnect();
        final result = await h.guard(h.recovered.future);
        expect(result.events.map((e) => e.seq), List.generate(11, (i) => i + 1));
        expect(h.requests, isEmpty, reason: 'the snapshot is the whole window; no cross-connection repair');
        expect(h.snapshots, hasLength(2));
      } finally {
        await h.close();
      }
      expect(h.errors, isEmpty);
    });
  }

  test('a replacement window that trails the last delivered seq still replaces', () async {
    final h = await HistoryFillHarness.start(cursor: 11, pages: _unequalPages());
    try {
      for (var seq = 1; seq <= 11; seq++) {
        h.followSocket!.item(h.followId!, historyFrame(seq));
      }
      await h.guard(h.awaitLog(11));
      h.replacementCursor = 4;
      h.replacementRecords = [for (final seq in [2, 3, 4]) historyFrame(seq)];
      h.replacementHasMore = true;
      h.reconnect();
      final result = await h.guard(h.recovered.future);
      expect(result.cursor, 4);
      expect(result.events.map((e) => e.seq), [2, 3, 4], reason: 'the trailing window wins over 5..11 delivered earlier');
      expect(result.hasMore, isTrue, reason: 'older history stays reachable through the window it declared');
      expect(h.requests, isEmpty);
      expect(h.snapshots, hasLength(2));
    } finally {
      await h.close();
    }
    expect(h.errors, isEmpty);
  });

  test('a replacement window with the same cursor but different contents wins', () async {
    final h = await HistoryFillHarness.start(cursor: 11, pages: _unequalPages());
    try {
      for (var seq = 1; seq <= 11; seq++) {
        h.followSocket!.item(h.followId!, historyFrame(seq));
      }
      await h.guard(h.awaitLog(11));
      h.replacementCursor = 11;
      h.replacementRecords = [for (final seq in [9, 10, 11]) historyFrame(seq)];
      h.reconnect();
      final result = await h.guard(h.recovered.future);
      expect(result.cursor, 11);
      expect(result.events.map((e) => e.seq), [9, 10, 11]);
      expect(h.requests, isEmpty);
    } finally {
      await h.close();
    }
    expect(h.errors, isEmpty);
  });

  test('a replacement window behind the previous cursor replaces and keeps its own hasMore', () async {
    final h = await HistoryFillHarness.start(cursor: 11, pages: _unequalPages());
    try {
      h.replacementCursor = 4;
      h.replacementRecords = [for (final seq in [2, 3, 4]) historyFrame(seq)];
      h.replacementHasMore = true;
      h.reconnect();
      final result = await h.guard(h.recovered.future);
      expect(result.cursor, 4);
      expect(result.events.map((e) => e.seq), [2, 3, 4]);
      expect(result.hasMore, isTrue, reason: 'older history stays reachable through the window it declared');
      expect(h.requests, isEmpty);
    } finally {
      await h.close();
    }
    expect(h.errors, isEmpty);
  });

  test('a replacement window with the same cursor but different contents wins', () async {
    final h = await HistoryFillHarness.start(cursor: 11, pages: _unequalPages());
    try {
      h.replacementCursor = 11;
      h.replacementRecords = [for (final seq in [9, 10, 11]) historyFrame(seq)];
      h.reconnect();
      final result = await h.guard(h.recovered.future);
      expect(result.cursor, 11);
      expect(result.events.map((e) => e.seq), [9, 10, 11]);
    } finally {
      await h.close();
    }
    expect(h.errors, isEmpty);
  });

  test('live events after a replacement continue from its own cursor', () async {
    final h = await HistoryFillHarness.start(cursor: 11, pages: _unequalPages());
    try {
      h.replacementCursor = 4;
      h.replacementRecords = [for (final seq in [2, 3, 4]) historyFrame(seq)];
      h.reconnect();
      final result = await h.guard(h.recovered.future);
      expect(result.cursor, 4);
      h.followSocket!.item(h.followId!, historyFrame(5));
      await h.guard(h.awaitLog(5));
      expect(h.logs.map((e) => e.seq), [5]);
      expect(h.requests, isEmpty);
    } finally {
      await h.close();
    }
    expect(h.errors, isEmpty);
  });

  test('default watch fills a live log gap without another snapshot', () async {
    final h = await HistoryFillHarness.start(cursor: 11, pages: _unequalPages(), includeSyncEvents: false);
    try {
      h.emitLiveGap();
      await h.guard(h.liveLast.future);
      expect(h.logs.map((e) => e.seq), List.generate(11, (i) => i + 1));
      expect(h.requests.map((r) => r['beforeSeq']), [11, 7, 5]);
      expect(h.requests.every((r) => r['throughSeq'] == 10), isTrue);
      expect(h.opens, 1);
      expect(h.snapshots, hasLength(1));
    } finally {
      await h.close();
    }
    expect(h.errors, isEmpty);
  });

  test('hasMore false stops a live gap repair at the supplied page', () async {
    final h = await HistoryFillHarness.start(
      cursor: 11,
      pages: _unequalPages(),
      includeSyncEvents: false,
      lastPages: {7},
    );
    try {
      h.emitLiveGap();
      await h.guard(h.liveLast.future);
      expect(h.logs.map((e) => e.seq), [5, 6, 7, 8, 9, 10, 11]);
      expect(h.requests.map((r) => r['beforeSeq']), [11, 7]);
    } finally {
      await h.close();
    }
    expect(h.errors, isEmpty);
  });

  test('an empty usable page ends the existing non-sync live repair without another request', () async {
    final pages = _unequalPages();
    pages[7] = [historyFrame(0), historyFrame(7), historyFrame(12)];
    final h = await HistoryFillHarness.start(cursor: 11, pages: pages, includeSyncEvents: false);
    try {
      h.emitLiveGap();
      await h.guard(h.liveLast.future);
      expect(h.logs.map((e) => e.seq), [7, 8, 9, 10, 11]);
      expect(h.requests.map((r) => r['beforeSeq']), [11, 7]);
    } finally {
      await h.close();
    }
    expect(h.errors, isEmpty);
  });

  test('a contiguous replacement window does not request history', () async {
    final h = await HistoryFillHarness.start(cursor: 1, pages: {});
    try {
      h.reconnect();
      final result = await h.guard(h.recovered.future);
      expect(result.events.map((e) => e.seq), [1]);
      expect(h.requests, isEmpty);
    } finally {
      await h.close();
    }
    expect(h.errors, isEmpty);
  });

  test('a window-scoped draft is rebuilt from the replacement snapshot', () async {
    final h = await HistoryFillHarness.start(cursor: 11, pages: {});
    try {
      h.replacementCursor = 4;
      h.replacementRecords = [for (final seq in [2, 3, 4]) historyFrame(seq)];
      h.replacementAttempt = {
        'attemptId': 'outside-window',
        'startedAfterSeq': 1,
        'turn': 1,
        'step': 1,
        'nextIndex': 3,
        'stream': [
          {
            'type': 'chunk',
            'time': 1,
            'chunk': {
              'type': 'text',
              'index': 0,
              'text': 'outside',
            },
          },
        ],
      };
      h.reconnect();
      final result = await h.guard(h.recovered.future);
      expect(result.events.map((e) => e.seq), [2, 3, 4]);
      final draft = result.activeAttempt;
      expect(draft, isNotNull);
      expect(draft!.attemptId, 'outside-window');
      expect(draft.nextIndex, 3);
      expect(draft.chunks, hasLength(1));
      expect(h.requests, isEmpty);
    } finally {
      await h.close();
    }
    expect(h.errors, isEmpty);
  });

  test('cancel while a decoded history result is held does not publish or fetch another page', () async {
    final h = await HistoryFillHarness.start(cursor: 11, pages: _unequalPages());
    try {
      h.client.holdNext = true;
      h.emitLiveGap();
      await h.guard(h.client.entered.future);
      expect(h.requests, hasLength(1));
      await h.subscription!.cancel();
      h.client.release.complete();
      await h.client.returned.future;
      await h.client.close();
      expect(h.snapshots.map((s) => s.cursor), [0]);
      expect(h.requests, hasLength(1));
    } finally {
      await h.close();
    }
    expect(h.client.attempts, hasLength(1));
    expect(h.requests, hasLength(1));
    expect(h.errors, isEmpty);
  });

  test('a held old-generation repair is not published after replacement becomes ready', () async {
    final h = await HistoryFillHarness.start(cursor: 11, pages: _unequalPages());
    try {
      h.client.holdNext = true;
      h.emitLiveGap();
      await h.guard(h.client.entered.future);
      h.reconnect();
      await h.guard(h.secondOpen.future);
      h.client.release.complete();
      await h.client.returned.future;
      final result = await h.guard(h.recovered.future);
      expect(h.opens, 2);
      expect(result.events.map((e) => e.seq), List.generate(11, (i) => i + 1));
      expect(h.snapshots, hasLength(2));
      expect(result.followEpoch?.isCurrent, isTrue);
    } finally {
      await h.close();
    }
    expect(h.errors, isEmpty);
  });
}