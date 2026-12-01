// Opening a conversation whose last turn is long: the follow snapshot is a
// window the Host cuts from the end. The client asks for the official web
// window (at least 50 messages and two turns, capped at 120 messages), and a
// 120-message cap still lands inside a long turn: its `turn/start` is not
// loaded, there is no TurnTrace for it and it can neither fold nor carry a
// footnote. The list asks for older history once that window is laid out
// (`app/lib/ui/chat/chat_list.dart` post-frame prefetch), the controller pages
// what is strictly before the oldest seq it holds (`app/lib/state/chat_state.dart`
// loadOlder), and only then does the turn fold. The fake Host below pages
// exactly as DSH does (dsh-api-session-controller `paginate`).

import 'dart:async';
import 'dart:convert';

import 'package:dsh_app/state/chat_state.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/ui/chat/chat_list.dart';
import 'package:dsh_app/ui/chat/chat_rows.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/harness.dart';

/// Tool steps in the long turn. Each one sends one `assistant/message`, so the
/// prompt, the 130 steps and the final reply come to 132 countable messages:
/// the client's 120-message window is used up inside the turn, not on a turn
/// start.
const _longTurnTools = 130;

/// The session log: a short turn, then one with [_longTurnTools] steps.
final _log = () {
  final log = <Map<String, Object?>>[];
  var time = DateTime(2026, 10, 25, 9).millisecondsSinceEpoch;
  void ev(String type, Map<String, Object?> data) =>
      log.add({'type': type, 'seq': log.length, 'time': time += 1000, 'data': data});
  void prompt(String text) => ev('user/message', {
    'role': 'user',
    'content': [
      {'type': 'text', 'text': text},
    ],
    'source': {'kind': 'user'},
  });
  void reply(int turn, int step, {String text = '', String? call}) {
    ev('assistant/message', {
      'turn': turn,
      'step': step,
      'message': {
        'role': 'assistant',
        'content': [
          if (call != null) ...[
            {'type': 'reasoning', 'text': '第 $step 步'},
            {
              'type': 'tool-call',
              'id': call,
              'name': 'bash',
              'arguments': jsonEncode({'command': call}),
            },
          ],
          if (text.isNotEmpty) {'type': 'text', 'text': text},
        ],
        'source': {'kind': 'llm', 'model': 'deepseek-flash'},
      },
    });
    if (call == null) return;
    ev('tool/call', {
      'turn': turn,
      'step': step,
      'callId': call,
      'name': 'bash',
      'arguments': jsonEncode({'command': call}),
    });
    ev('tool/result', {
      'turn': turn,
      'step': step,
      'message': {
        'role': 'tool',
        'toolCallId': call,
        'content': [
          {'type': 'text', 'text': 'ok'},
        ],
      },
    });
  }

  void end(int turn) => ev('turn/end', {
    'turn': turn,
    'reason': {'kind': 'completed'},
  });

  ev('turn/start', {'turn': 1});
  prompt('你好');
  reply(1, 1, text: '你好，有什么要做的？');
  end(1);
  ev('turn/start', {'turn': 2});
  prompt('把这个仓库的测试都跑一遍');
  for (var step = 1; step <= _longTurnTools; step++) {
    reply(2, step, call: 'c$step');
  }
  reply(2, _longTurnTools + 1, text: '全部通过。');
  end(2);
  return log;
}();

final int _longTurnStart = _log.lastWhere((e) => e['type'] == 'turn/start')['seq']! as int;

/// Index in [log] where a window ends: walking back from the end, cut at a
/// turn start once [window] is met, or at the message that reaches
/// [maxMessages] first. DSH's `session/page` does the same
/// (dsh-api-session-controller `paginate`).
int _cutOf(List<Map<String, Object?>> log, {required int maxMessages, required TurnWindow? window}) {
  var count = 0;
  var turns = 0;
  var cut = 0;
  for (var i = log.length - 1; i >= 0; i--) {
    final type = log[i]['type'];
    if (window != null && type == 'turn/start') {
      turns++;
      if (count >= window.minMessages && turns >= window.minTurns) {
        cut = i;
        break;
      }
    }
    if (type != 'user/message' && type != 'assistant/message') continue;
    if (++count >= maxMessages) {
      cut = i;
      break;
    }
  }
  return cut;
}

/// Where the client's own window (120 messages, `WatchOptions` defaults) stops.
final int _firstCut = _cutOf(
  _log,
  maxMessages: const WatchOptions().maxMessages!,
  window: const WatchOptions().turnWindow,
);

/// The follow snapshot for a window of [maxMessages] / [window], cut exactly as
/// the Host cuts it.
SessionSnapshotEvent _hostSnapshot(String sessionId, {required int maxMessages, required TurnWindow? window}) {
  final cut = _cutOf(
    _log,
    maxMessages: maxMessages,
    window: window,
  );
  return SessionSnapshotEvent.fromJson(sessionId, {
    'cursor': _log.last['seq'],
    'hasMore': cut > 0,
    'records': [
      for (final event in _log.sublist(cut)) {'type': 'event', 'event': event},
    ],
  });
}

/// The older page the Host answers `session/page` with: everything strictly
/// before [beforeSeq], paged the same way (`maxMessages` 500, the client's
/// `TurnWindow(50, 2)`).
HistoryPage _hostPage(int beforeSeq) {
  final older = [
    for (final event in _log)
      if ((event['seq']! as int) < beforeSeq) event,
  ];
  final cut = _cutOf(older, maxMessages: 500, window: const TurnWindow(50, 2));
  return HistoryPage([
    for (final event in older.sublist(cut)) SessionLogEvent.fromJson(event),
  ], cut > 0);
}

class _Mux extends DshMux {
  _Mux(super.carrier);
  final connection = StreamController<DshConnectionState>.broadcast();

  @override
  Stream<DshConnectionState> get states => connection.stream;
}

/// Answers `watch` with the Host's window for the options it was given, and
/// `history` with the page strictly before the oldest seq it holds.
class _Client extends DshClient {
  _Client() : super(DshConnection(Uri.parse('http://127.0.0.1:9')));
  late final _mux = _Mux(carrier);
  final requested = <WatchOptions>[];
  final historyReads = <({int? beforeSeq, int? maxMessages})>[];

  @override
  Stream<DshEvent> watch(String sessionId, {WatchOptions options = const WatchOptions()}) {
    requested.add(options);
    final stream = StreamController<DshEvent>()
      ..add(_hostSnapshot(sessionId, maxMessages: options.maxMessages ?? 50, window: options.turnWindow));
    return stream.stream;
  }

  @override
  Future<HistoryPage> history(
    String sessionId, {
    required int throughSeq,
    int? beforeSeq,
    int? maxMessages,
    TurnWindow? turnWindow,
  }) async {
    historyReads.add((beforeSeq: beforeSeq, maxMessages: maxMessages));
    return _hostPage(beforeSeq!);
  }

  @override
  _Mux get mux => _mux;
}

List<ChatItem> _filler() => [
  for (var i = 1; i <= 20; i++) ...[
    UserChatItem(seq: i * 2 - 1, time: DateTime.utc(2026), text: '第 $i 条', images: const [], files: const []),
    AssistantChatItem(
      id: 'a$i',
      seq: i * 2,
      time: DateTime.utc(2026),
      text: '回复 $i。${'内容。' * 40}',
      reasoning: '',
      streaming: false,
    ),
  ],
];

ScrollPosition _position(WidgetTester tester) =>
    tester.widget<CustomScrollView>(find.byType(CustomScrollView)).controller!.position;

Future<void> _dragToTop(WidgetTester tester) async {
  final p = _position(tester);
  await tester.drag(
    find.byType(CustomScrollView),
    Offset(0, p.pixels - p.minScrollExtent + p.viewportDimension * 2),
  );
  await pumpFrames(tester, 30);
}

void main() {
  test('the client default window (120 messages) cuts inside the long turn', () {
    final t = ChatTranscript()
      ..apply(
        _hostSnapshot('s', maxMessages: const WatchOptions().maxMessages!, window: const WatchOptions().turnWindow),
      );
    expect(t.hasMoreHistory, isTrue, reason: 'older history exists before the window');
    expect(t.oldestSeq, _firstCut);
    expect(_log[_firstCut]['type'], isNot('turn/start'));
    expect(t.events.any((e) => e.seq == _longTurnStart), isFalse);
    expect(t.turns, isEmpty, reason: 'no turn/start, no trace');
    final rows = deriveRows(items: t.items, turns: t.turns, foldTurns: true);
    expect(rows.whereType<TurnProcessRow>(), isEmpty);
  });

  // The controller side of the same story, without the widget: the first window
  // is truncated by the client's own cap, and paging strictly before the oldest
  // seq it holds restores the turn start so the turn folds. (`loadOlder` is
  // driven by hand here; the widget that normally asks for it is covered below.)
  testWidgets('a truncated first window reads older history and then folds', (tester) async {
    final client = _Client();
    final container = ProviderContainer(
      overrides: [
        activeConnectionProvider.overrideWithValue(
          AsyncData(HostConnection(client: client, label: '本机', isLocal: true)),
        ),
      ],
    );
    final sub = container.listen(chatProvider('s'), (_, _) {});
    await tester.pump(const Duration(milliseconds: 40));

    // The first window is the client's default; it stops inside the turn.
    expect(client.requested.single.maxMessages, 120);
    final truncated = sub.read();
    expect(truncated.loading, isFalse);
    expect(truncated.hasMoreHistory, isTrue);
    expect(truncated.turns, isEmpty);
    expect(truncated.items.whereType<ToolChatItem>(), isNotEmpty);

    await container.read(chatProvider('s').notifier).loadOlder();
    await tester.pump(const Duration(milliseconds: 40));

    // Older history is read strictly before what is loaded.
    expect(client.historyReads, hasLength(1));
    expect(client.historyReads.single.beforeSeq, _firstCut);
    expect(client.historyReads.single.maxMessages, 500);

    final state = sub.read();
    expect(state.hasMoreHistory, isFalse, reason: 'the page reached the first event');
    final long = state.turns.singleWhere((t) => t.startSeq == _longTurnStart);
    expect(long.endReason?.isCompleted, isTrue);

    final rows = deriveRows(items: state.items, turns: state.turns, foldTurns: true);
    final fold = rows.whereType<TurnProcessRow>().singleWhere((row) => row.trace.startSeq == _longTurnStart);
    expect(fold.key, 'tp$_longTurnStart');
    expect(fold.toolCalls, _longTurnTools);
    final answer = rows.whereType<AssistantRow>().last;
    expect(answer.item.text, '全部通过。');
    expect(answer.footnote, same(long));
    expect(rows.indexOf(answer), rows.indexOf(fold) + 1);

    // The prepend merged the older page into the first window without
    // duplicating what was already loaded: the 120-message window opens on one
    // tool step's `assistant/message` and the older page closes just before it,
    // so every step of the long turn is present exactly once, in order.
    expect(
      state.items
          .whereType<AssistantChatItem>()
          .map((item) => item.reasoning)
          .where((reasoning) => reasoning.endsWith(' 步')),
      [for (var step = 1; step <= _longTurnTools; step++) '第 $step 步'],
      reason: 'each tool step lands exactly once across the beforeSeq seam',
    );
    expect(
      state.items.whereType<UserChatItem>().where((item) => item.text == '把这个仓库的测试都跑一遍'),
      hasLength(1),
      reason: 'the prompt only came with the older page',
    );
    expect(
      state.items.whereType<AssistantChatItem>().where((item) => item.text == '全部通过。'),
      hasLength(1),
    );

    sub.close();
    container.dispose();
  });

  // The list half of it: a real ChatList on the test harness asks for older
  // history once the window sits near the top. The harness controller only
  // counts the asks, so this covers the trigger, not the page merge above.
  testWidgets('the list asks for older history once the window is at the top', (tester) async {
    usePhoneView(tester);
    final harness = ChatHarness(
      session: 's',
      states: {'s': ChatState(loading: false, hasMoreHistory: true, items: _filler())},
    );
    await tester.pumpWidget(
      testApp(
        const Scaffold(body: ChatList(sessionId: 's', topInset: 24, bottomInset: 6)),
        overrides: harness.overrides,
      ),
    );
    await pumpFrames(tester, 30);
    final chat = harness.controllers['s']!;
    // The reader opens pinned to the bottom, outside the prefetch band
    // (`chat_list.dart` asks only within 800px of the top).
    final settledAt = _position(tester);
    expect(
      settledAt.pixels - settledAt.minScrollExtent,
      greaterThan(800),
      reason: 'the list opens at the bottom, beyond the 800px prefetch band',
    );
    final settled = chat.loadOlderCalls;
    await pumpFrames(tester, 6);
    expect(chat.loadOlderCalls, settled, reason: 'no prefetch while the reader sits at the bottom');

    await _dragToTop(tester);
    expect(chat.loadOlderCalls, greaterThan(settled), reason: 'the post-frame prefetch asks near the top');
  });
}