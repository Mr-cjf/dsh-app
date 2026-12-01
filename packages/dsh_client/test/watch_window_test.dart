// The initial `session/follow` window: a turn-aligned window (the oldest
// loaded turn keeps its `turn/start`) of at most 120 messages, short enough for
// a phone's first screen. Older history stays reachable through `history()`,
// which this cap does not bound.

import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:test/test.dart';

import 'support/fake_dsh.dart';

const _fastMux = MuxOptions(readyTimeout: Duration(seconds: 2), retryCaps: [Duration(milliseconds: 20)]);

Map<String, Object?> _event(String type, Map<String, Object?> data, int seq) => {
  'type': 'event',
  'event': {'type': type, 'seq': seq, 'time': 1792700000000 + seq * 1000, 'data': data},
};

Map<String, Object?> _turnStart(int turn, int seq) => _event('turn/start', {'turn': turn}, seq);

Map<String, Object?> _message(int turn, int seq) => _event(
  'assistant/message',
  {
    'turn': turn,
    'step': 1,
    'message': {
      'role': 'assistant',
      'content': [
        {'type': 'text', 'text': 'reply $seq'},
      ],
    },
  },
  seq,
);

bool _isMessage(Map record) =>
    record['type'] == 'user/message' || record['type'] == 'assistant/message' || record['type'] == 'tool/result';

/// The Host's turn-aligned window: walk back from the end counting messages,
/// cut at the oldest `turn/start` that reaches both minima, or when
/// [maxMessages] messages come first (then mid-turn, losing that turn's
/// `turn/start`). Mirrors the real Host so a test can see which boundary the
/// client's options produce.
({List<Map<String, Object?>> records, bool hasMore, int start}) _window(
  List<Map<String, Object?>> log, {
  required int minMessages,
  required int minTurns,
  required int maxMessages,
}) {
  var start = log.length;
  var messages = 0;
  var turnsSeen = 0;
  while (start > 0) {
    final record = log[start - 1]['event']! as Map;
    if (_isMessage(record)) {
      if (messages >= maxMessages) break;
      messages++;
    }
    start--;
    if (record['type'] == 'turn/start') {
      turnsSeen++;
      if (messages >= minMessages && turnsSeen >= minTurns) break;
    }
  }
  return (records: log.sublist(start), hasMore: start > 0, start: start);
}

Map<String, Object?> _snapshot({
  required int cursor,
  required List<Map<String, Object?>> records,
  required bool hasMore,
}) => {
  'type': 'snapshot',
  'header': {'version': 4, 'id': 'session-1', 'createdAt': 0, 'isSeeded': false},
  'cursor': cursor,
  'records': records,
  'hasMore': hasMore,
  'projections': {'asOfSeq': cursor, 'values': <String, Object?>{}},
  'assistantStream': {'revision': 0},
};

void main() {
  test('the default window: at least 50 messages and two turns, capped at 120', () {
    const options = WatchOptions();
    expect(options.maxMessages, 120);
    expect(options.turnWindow?.toJson(), {'minMessages': 50, 'minTurns': 2});
  });

  test('watch sends maxMessages 120 with the turn window by default', () async {
    final opened = Completer<Map<String, Object?>>();
    final host = await FakeDsh.start();
    addTearDown(host.close);
    host.onOpen = (socket, streamId, endpoint, payload) {
      if (endpoint == 'session/follow' && !opened.isCompleted) opened.complete(payload);
    };
    final client = await DshClient.connect(baseUri: host.baseUri, token: FakeDsh.token, muxOptions: _fastMux);
    addTearDown(client.close);
    final sub = client.watch('session-1').listen((_) {}, onError: (_) {});
    addTearDown(sub.cancel);

    final payload = await opened.future.timeout(const Duration(seconds: 5));
    final request = (payload['args']! as Map)['request']! as Map;
    expect(request['maxMessages'], 120);
    expect(request['turnWindow'], {'minMessages': 50, 'minTurns': 2});
  });

  test('an explicit larger cap still reaches the Host unchanged', () async {
    final opened = Completer<Map<String, Object?>>();
    final host = await FakeDsh.start();
    addTearDown(host.close);
    host.onOpen = (socket, streamId, endpoint, payload) {
      if (endpoint == 'session/follow' && !opened.isCompleted) opened.complete(payload);
    };
    final client = await DshClient.connect(baseUri: host.baseUri, token: FakeDsh.token, muxOptions: _fastMux);
    addTearDown(client.close);
    final sub = client
        .watch('session-1', options: const WatchOptions(maxMessages: 500, turnWindow: TurnWindow(50, 2)))
        .listen((_) {}, onError: (_) {});
    addTearDown(sub.cancel);

    final payload = await opened.future.timeout(const Duration(seconds: 5));
    final request = (payload['args']! as Map)['request']! as Map;
    expect(request['maxMessages'], 500);
    expect(request['turnWindow'], {'minMessages': 50, 'minTurns': 2});
  });

  test('short turns still end the 120 window at a turn start', () {
    final log = <Map<String, Object?>>[];
    var seq = 0;
    for (var turn = 1; turn <= 6; turn++) {
      log.add(_turnStart(turn, seq++));
      for (var i = 0; i < 40; i++) {
        log.add(_message(turn, seq++));
      }
    }

    final window = _window(log, minMessages: 50, minTurns: 2, maxMessages: 120);
    expect((window.records.first['event']! as Map)['type'], 'turn/start');
    expect(window.hasMore, isTrue);
  });

  test('a single turn longer than the cap leaves hasMore and history() pages the rest back once', () async {
    final log = <Map<String, Object?>>[
      _turnStart(1, 0),
      for (var seq = 1; seq <= 200; seq++) _message(1, seq),
    ];
    final window = _window(log, minMessages: 50, minTurns: 2, maxMessages: 120);
    // 120 messages cannot reach this turn's start: the Host cuts mid-turn and
    // the client must learn that from `hasMore`, not guess a boundary.
    expect((window.records.first['event']! as Map)['type'], 'assistant/message');
    expect(window.hasMore, isTrue);

    final host = await FakeDsh.start();
    addTearDown(host.close);
    host.onOpen = (socket, streamId, endpoint, payload) {
      if (endpoint != 'session/follow') return;
      socket.item(streamId, _snapshot(cursor: 200, records: window.records, hasMore: window.hasMore));
    };
    host.handlers['session/page'] = (args) {
      final request = Map<String, Object?>.from(args['request']! as Map);
      final before = request['beforeSeq']! as int;
      final start = before - 120 < 0 ? 0 : before - 120;
      return {
        'ok': true,
        'value': {'records': log.sublist(start, before), 'hasMore': start > 0},
      };
    };
    final client = await DshClient.connect(baseUri: host.baseUri, token: FakeDsh.token, muxOptions: _fastMux);
    addTearDown(client.close);

    final transcript = ChatTranscript();
    final first = Completer<SessionSnapshotEvent>();
    final sub = client.watch('session-1').listen(
      (event) {
        transcript.apply(event);
        if (event is SessionSnapshotEvent && !first.isCompleted) first.complete(event);
      },
      onError: (Object error, StackTrace stack) {
        if (!first.isCompleted) first.completeError(error, stack);
      },
    );
    addTearDown(sub.cancel);
    await first.future.timeout(const Duration(seconds: 5));

    expect(transcript.hasMoreHistory, isTrue);
    expect(transcript.oldestSeq, window.start);

    final page = await client.history(
      'session-1',
      throughSeq: 200,
      beforeSeq: transcript.oldestSeq,
      maxMessages: 120,
      turnWindow: const TurnWindow(50, 2),
    );
    transcript.prependHistory(page);

    expect(transcript.events.map((e) => e.seq), List.generate(201, (i) => i));
    expect(transcript.events.first.type, 'turn/start');
    expect(transcript.hasMoreHistory, isFalse);
  });
}
