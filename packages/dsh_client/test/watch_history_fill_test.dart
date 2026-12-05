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

  test('a held live-gap fill withholds the gap seq until the page returns', () async {
    final h = await HistoryFillHarness.start(cursor: 11, pages: _unequalPages(), includeSyncEvents: false);
    try {
      h.client.holdNext = true;
      h.emitLiveGap();
      // The page for the gap is in flight; nothing may be published ahead of it,
      // not even the seq that triggered the fill.
      await h.guard(h.client.entered.future);
      expect(h.logs, isEmpty, reason: 'the gap seq is not emitted before its fill completes');
      expect(h.requests.map((r) => r['beforeSeq']), [11]);
      h.client.release.complete();
      await h.guard(h.liveLast.future);
      expect(h.logs.map((e) => e.seq), List.generate(11, (i) => i + 1));
      expect(h.requests.map((r) => r['beforeSeq']), [11, 7, 5]);
    } finally {
      await h.close();
    }
    expect(h.errors, isEmpty);
  });

  test('hasMore false stops a live gap repair at the supplied page', () async {
    // 原用例测的是已放弃的「部分补齐也发布」契约：连接内从 _lastSeq=0 补齐 1..10
    // 只取到 5..10 时仍发布 [5..11]。现改写为连续链：先交付 live 事件 1..4，使
    // _lastSeq=4、补齐恰好从 5 起步，hasMore=false 落在补齐终点自然终止，断言
    // 完整连续链 [1..11]，且补齐请求到第 2 页（before=7）为止、不再向下请求。
    final h = await HistoryFillHarness.start(
      cursor: 11,
      pages: _unequalPages(),
      includeSyncEvents: false,
      lastPages: {7},
    );
    try {
      for (var seq = 1; seq <= 4; seq++) {
        h.followSocket!.item(h.followId!, historyFrame(seq));
      }
      await h.guard(h.awaitLog(4));
      h.emitLiveGap();
      await h.guard(h.liveLast.future);
      expect(h.logs.map((e) => e.seq), List.generate(11, (i) => i + 1));
      // 只发 2 次请求：before=11 一页，before=7（hasMore=false）一页后终止，
      // 不会继续请求 before=5。
      expect(h.requests.map((r) => r['beforeSeq']), [11, 7]);
      expect(h.requests.map((r) => r['beforeSeq']), isNot(contains(5)));
    } finally {
      await h.close();
    }
    expect(h.errors, isEmpty);
  });

  test('an empty usable page ends the existing non-sync live repair without another request', () async {
    final pages = _unequalPages();
    pages[7] = [historyFrame(0), historyFrame(7), historyFrame(12)];
    final h = await HistoryFillHarness.start(cursor: 11, pages: pages, includeSyncEvents: false);
    // 原用例断言部分补齐 [7..11] 也能发布，那正是已放弃的契约。现改写为：
    // 第 2 页 usable 为空时，修补立即终止（不再请求更旧的一页 before=5），
    // 因补齐不完整（首段不是 1）而触发 _Resync，重开 follow 并替换整窗。
    try {
      h.emitLiveGap();
      final result = await h.guard(h.recovered.future);
      // 空页终止：只发了 before=11、before=7 两次请求，没有下一次请求。
      expect(h.requests.map((r) => r['beforeSeq']), [11, 7]);
      expect(h.requests.map((r) => r['beforeSeq']), isNot(contains(5)),
          reason: 'usable 为空即终止本次修补，不再请求更旧的一页');
      // 部分补齐不可发布，触发 resync 重开 follow、替换整窗。
      expect(h.opens, 2, reason: '不完整的修补触发 _Resync，重开 follow 替换整窗');
      expect(h.logs, isEmpty, reason: '修补不完整时不会发布任何 live 日志');
      expect(result.cursor, 11);
      expect(result.events.map((e) => e.seq), List.generate(11, (i) => i + 1));
      expect(result.followEpoch?.isCurrent, isTrue);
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
    // 原用例用默认 includeSyncEvents:true，:1324 会在 _fill 之前直接 _Resync，
    // history 从未被调用，HeldHistoryClient.entered 永不完成 → 超时。现改用
    // includeSyncEvents:false 让路径真正走到 _fill→history，保留「cancel 后不发布、
    // 不请求下一页」的核心断言（快照仍只有初始那个，请求与 attempts 各 1 次）。
    final h = await HistoryFillHarness.start(cursor: 11, pages: _unequalPages(), includeSyncEvents: false);
    try {
      h.client.holdNext = true;
      h.emitLiveGap();
      await h.guard(h.client.entered.future);
      expect(h.requests, hasLength(1));
      await h.subscription!.cancel();
      h.client.release.complete();
      await h.client.returned.future;
      await h.client.close();
      expect(h.snapshots.map((s) => s.cursor), [0], reason: 'cancel 后不会发布任何新快照');
      expect(h.logs, isEmpty, reason: 'cancel 后 held 的修补结果不会发布');
      expect(h.requests, hasLength(1), reason: 'cancel 后不会请求下一页');
    } finally {
      await h.close();
    }
    expect(h.client.attempts, hasLength(1));
    expect(h.requests, hasLength(1));
    expect(h.errors, isEmpty);
  });

  test('a held old-generation repair is not published after replacement becomes ready', () async {
    // 原用例用默认 includeSyncEvents:true，gap 直接 _Resync 而不走 _fill，
    // held/entered/release 全不生效 → 超时。现改用 includeSyncEvents:false 让
    // 旧代次 repair 真正卡在被 hold 的 history 上：reconnect 使旧 epoch 退休，
    // release 后 _checkHistoryOwner 拒绝发布旧代次修补结果，只由新代次快照替换整窗。
    final h = await HistoryFillHarness.start(cursor: 11, pages: _unequalPages(), includeSyncEvents: false);
    try {
      h.client.holdNext = true;
      h.emitLiveGap();
      await h.guard(h.client.entered.future);
      h.reconnect();
      // _fill 被 hold 时 _loop 阻塞在老 _onFrame 上，重连的新代次只有在旧修补
      // 释放并因代次换代被拒绝后才会重开 follow；因此先 release 再等 recovered。
      h.client.release.complete();
      await h.client.returned.future;
      final result = await h.guard(h.recovered.future);
      await h.guard(h.secondOpen.future);
      expect(h.opens, 2);
      expect(result.events.map((e) => e.seq), List.generate(11, (i) => i + 1));
      // 旧代次被 hold 的修补结果不发布：只有两条快照（初始 + 替换），没有额外的
      // live 修补事件插进来。
      expect(h.snapshots, hasLength(2));
      expect(result.followEpoch?.isCurrent, isTrue);
      expect(h.requests, hasLength(1), reason: '旧代次只发过一次历史请求，替换不修补跨连接');
    } finally {
      await h.close();
    }
    expect(h.errors, isEmpty);
  });

  test('sync mode resyncs on a live gap without calling history', () async {
    // 固化契约：includeSyncEvents:true 遇连接内 gap 时 :1324 直接抛 _Resync，
    // 永不调用 history/session/page，重开 follow 用替换快照补齐全窗。
    final h = await HistoryFillHarness.start(cursor: 11, pages: _unequalPages(), includeSyncEvents: true);
    try {
      h.emitLiveGap();
      final result = await h.guard(h.recovered.future);
      expect(h.client.attempts, isEmpty, reason: 'sync 模式遇 gap 直接 resync，不调用 history');
      expect(h.requests, isEmpty, reason: 'sync 模式不发出任何 session/page 请求');
      expect(h.opens, 2, reason: 'resync 重开 follow，得到替换整窗快照');
      expect(h.snapshots, hasLength(2));
      expect(result.events.map((e) => e.seq), List.generate(11, (i) => i + 1),
          reason: '替换快照携带完整 1..11 窗口');
      expect(result.followEpoch?.isCurrent, isTrue);
    } finally {
      await h.close();
    }
    expect(h.errors, isEmpty);
  });
}