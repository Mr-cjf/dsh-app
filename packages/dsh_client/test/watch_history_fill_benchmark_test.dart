import 'dart:convert';

import 'package:test/test.dart';

import 'support/history_fill_harness.dart';

void main() {
  var globalSample = 0;
  for (final pageSize in [20, 100]) {
    for (final pageCount in [20, 50, 100]) {
      for (var sample = 1; sample <= 3; sample++) {
        final sampleInScale = sample;
        final sampleId = ++globalSample;
        test('replacement window measurement: $pageCount pages of $pageSize records sample $sampleInScale', () async {
          // Construct all fixed server records before the stopwatch. This is a
          // server dataset, not an implementation of the client's collection.
          final count = pageCount * pageSize;
          final h = await HistoryFillHarness.start(cursor: count, pages: {});
          try {
            h.replacementCursor = count;
            h.replacementRecords = [for (var seq = 1; seq <= count; seq++) historyFrame(seq)];
            final watch = Stopwatch()..start();
            h.reconnect();
            final result = await h.guard(h.recovered.future);
            watch.stop();
            expect(result.events.map((e) => e.seq), List.generate(count, (i) => i + 1));
            expect(h.requests, isEmpty, reason: 'a new connection replaces the window; it never repairs across connections');
            // Informational sample: no machine-dependent speed assertion.
            print(
              jsonEncode({
                'measurement': 'watch_window_replacement_end_to_end',
                'globalSample': sampleId,
                'sampleInScale': sampleInScale,
                'pageCount': pageCount,
                'pageSize': pageSize,
                'windowRecords': count,
                'elapsedMicros': watch.elapsedMicroseconds,
                'includes': 'mux reconnect, loopback follow open, JSON decode, DTOs, snapshot publication',
              }),
            );
          } finally {
            await h.close();
          }
          expect(h.errors, isEmpty);
        });
      }
    }
  }
}