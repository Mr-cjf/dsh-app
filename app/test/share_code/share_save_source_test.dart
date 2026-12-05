import 'dart:async';
import 'dart:io';

import 'package:dsh_app/share_code/share_codec.dart';
import 'package:dsh_app/share_code/share_models.dart';
import 'package:dsh_app/state/artifacts.dart';
import 'package:dsh_app/ui/common/pressable.dart';
import 'package:dsh_app/ui/share_code/share_code_panel.dart';
import 'package:dsh_app/ui/share_code/share_out.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../shell/golden_harness.dart';

void main() {
  testWidgets('reopened profile save cannot replace the pending native source', (tester) async {
    final cache = Directory.systemTemp.createTempSync('share-save-source-');
    addTearDown(() => cache.deleteSync(recursive: true));
    const channel = MethodChannel('test/share-save-source');
    final gates = (await tester.runAsync(() async => List.generate(4, (_) => Completer<void>())))!;
    final entered = gates[0], release = gates[1], firstDone = gates[2], secondDone = gates[3];
    var calls = 0;
    String? firstContent;
    final paths = <String>[];
    final names = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'saveToDownloads');
      final args = call.arguments as Map;
      final path = args['path'] as String;
      final name = args['name'] as String;
      paths.add(path);
      names.add(name);
      final first = calls++ == 0;
      if (first) {
        entered.complete();
        await release.future;
      }
      final content = await File(path).readAsString();
      if (first) {
        firstContent = content;
        firstDone.complete();
      } else {
        secondDone.complete();
      }
      return 'Download/DSH-Go/$name';
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
    final out = ShareOut(
      files: const FilesChannel(channel),
      cacheRoot: () async => cache,
      clock: () => DateTime(2026, 10, 24),
    );
    ProfileShare payload(String name) => ProfileShare(
      skills: [
        SharedSkill(name: name, files: {'SKILL.md': '$name content'}),
      ],
    );
    Future<void> show(String name) => tester.pumpWidget(
      goldenApp(
        brightness: Brightness.light,
        home: Scaffold(
          body: ShareCodePanel(key: ValueKey(name), payload: payload(name), title: name),
        ),
        overrides: [shareOutProvider.overrideWithValue(out)],
      ),
    );
    usePhoneSurface(tester);
    final saveKey = find.byKey(const ValueKey('share-code-save'));
    // The tap must leave runAsync: pointer down/up is fake-clock work. Encode is
    // async, so pump until its key enables, tap through the fake clock, then step
    // the real file round-trip on the real clock, pumping the fake continuations.
    Future<void> tapAndSettleUntil(Completer<void> gate, String reason) async {
      for (var i = 0; i < 100 && !tester.widget<Pressable>(saveKey).enabled; i++) {
        await tester.pump();
      }
      expect(tester.widget<Pressable>(saveKey).enabled, isTrue, reason: 'the save key never enabled');
      await tester.tap(saveKey);
      await tester.pump();
      for (var i = 0; i < 500 && !gate.isCompleted; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
        await tester.pump();
      }
      expect(gate.isCompleted, isTrue, reason: reason);
    }

    await show('first');
    // The first native save parks on [release]; only starting it is real work here.
    await tapAndSettleUntil(entered, 'the first native save never started');
    // Disposing/reopening resets the page-local busy flag, as dismissible profile sheets do.
    await show('second');
    await tapAndSettleUntil(secondDone, 'the second native save never finished');
    // The first native call is still parked. Release it only now: the finished
    // second save must not have overwritten the source the first call reads.
    release.complete();
    for (var i = 0; i < 500 && !firstDone.isCompleted; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
      await tester.pump();
    }
    expect(firstDone.isCompleted, isTrue, reason: 'the first native save never returned');
    await tester.pump();
    expect(names, ['dsh-go-profile-20261024.dshgo', 'dsh-go-profile-20261024.dshgo']);
    expect((decodeShareFile(firstContent!) as ProfileShare).skills.single.name, 'first');
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('backing out of the save window reads as neither saved nor failed', (tester) async {
    final cache = Directory.systemTemp.createTempSync('share-save-cancel-');
    addTearDown(() => cache.deleteSync(recursive: true));
    const channel = MethodChannel('test/share-save-cancel');
    Object failure = PlatformException(code: 'cancelled');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async => throw failure);
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
    final out = ShareOut(files: const FilesChannel(channel), cacheRoot: () async => cache);
    usePhoneSurface(tester);
    await tester.pumpWidget(
      goldenApp(
        brightness: Brightness.light,
        home: Scaffold(
          body: ShareCodePanel(
            payload: ProfileShare(
              skills: [
                SharedSkill(name: 'a', files: {'SKILL.md': 'x'}),
              ],
            ),
            title: 'a',
          ),
        ),
        overrides: [shareOutProvider.overrideWithValue(out)],
      ),
    );
    // The save does real file I/O: wait until its key is back, not a fixed time (a busy CI
    // runner can take longer than any guess).
    final key = find.byKey(const ValueKey('share-code-save'));
    Future<void> save() async {
      // Encode is async: pump until its key enables, then tap outside runAsync
      // (pointer down/up runs on the fake clock).
      for (var i = 0; i < 100 && !tester.widget<Pressable>(key).enabled; i++) {
        await tester.pump();
      }
      expect(tester.widget<Pressable>(key).enabled, isTrue, reason: 'the save key never enabled');
      await tester.tap(key);
      await tester.pump();
      for (var i = 0; i < 250 && !tester.widget<Pressable>(key).enabled; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump();
      }
      expect(tester.widget<Pressable>(key).enabled, isTrue, reason: 'the save never finished');
      await tester.pump(const Duration(milliseconds: 300));
    }

    await save();
    expect(find.text('没能保存，请重试'), findsNothing);
    expect(find.text('已保存'), findsNothing);

    failure = PlatformException(code: 'failed');
    await save();
    expect(find.text('没能保存，请重试'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  test('native failure removes only its owned save directory', () async {
    final cache = Directory.systemTemp.createTempSync('share-save-failure-');
    addTearDown(() => cache.deleteSync(recursive: true));
    const channel = MethodChannel('test/share-save-failure');
    String? source;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      source = (call.arguments as Map)['path'] as String;
      expect(await File(source!).readAsString(), 'original content');
      throw PlatformException(code: 'permission', message: 'controlled native refusal');
    });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null),
    );
    final out = ShareOut(files: const FilesChannel(channel), cacheRoot: () async => cache);
    final unrelated = await out.write('previous.dshgo', 'previous content');
    await expectLater(
      out.save('profile.dshgo', 'original content'),
      throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'permission')),
    );
    expect(source, isNotNull);
    expect(await File(source!).parent.exists(), false);
    expect(await unrelated.readAsString(), 'previous content');
  });
}
