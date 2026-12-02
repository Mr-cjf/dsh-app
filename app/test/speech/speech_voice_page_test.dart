import 'dart:convert';

import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/secrets/secure_storage.dart';
import 'package:dsh_app/speech/speech_settings.dart';
import 'package:dsh_app/speech/voice_playback.dart' show companionVoiceClientProvider;
import 'package:dsh_app/state/android_features.dart';
import 'package:dsh_app/ui/settings/index/settings_pages.dart';
import 'package:dsh_app/ui/settings/settings_widgets.dart';
import 'package:dsh_app/ui/speech/speech_voice_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../chat/support/harness.dart';

void main() {
  setUpAll(loadTestFonts);
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  final zh = lookupL10n(AppLocale.zhCN);
  Finder source(String name) => find.byKey(ValueKey('voice-source-$name'));
  final preview = find.widgetWithText(FilledButton, zh.companionVoicePreview);

  Future<void> pumpReading(WidgetTester tester, {List<Override> overrides = const []}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(500, 2400);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      testApp(
        settingsPage(SettingsPageId.voiceReading),
        overrides: [operatingSystemProvider.overrideWithValue('android'), ...overrides],
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('Android reading settings open with DeepSeek and all five sources', (tester) async {
    await pumpReading(tester);

    expect(find.byType(SpeechVoicePage), findsOneWidget);
    // AppPage draws its title twice: the large header and the folded bar.
    expect(find.text(zh.speechVoiceTitle), findsWidgets);
    for (final name in ['deepseek', 'system', 'preset', 'openai', 'custom']) {
      expect(source(name), findsOneWidget);
    }
    expect(tester.widget<SettingsTile>(source('deepseek')).trailing, isA<Icon>());
    expect(find.byKey(const ValueKey('voice-deepseek-stella')), findsOneWidget);
    expect(find.byKey(const ValueKey('voice-deepseek-tide')), findsOneWidget);
    expect(find.text(zh.companionVoiceOn), findsNothing);
    expect(find.text(zh.speechVoiceFollow), findsNothing);
  });

  testWidgets('Android reads the sample on the system voice and shows an unavailable error', (tester) async {
    const channel = MethodChannel('dsh/companion_voice');
    final messenger = tester.binding.defaultBinaryMessenger;
    final spoken = <String>[];
    var ready = true;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'ready') return ready;
      if (call.method == 'speak') {
        spoken.add((call.arguments as Map)['text'] as String);
        return true;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await pumpReading(tester);

    await tester.tap(source('system'));
    await tester.pumpAndSettle();
    final prefs = await SharedPreferences.getInstance();
    expect(jsonDecode(prefs.getString('speech_voice_v1')!)['source'], 'system');
    await tester.tap(preview);
    await tester.pumpAndSettle();
    expect(spoken, [zh.speechVoiceHello]);
    expect(find.text(zh.companionVoicePreviewOk), findsOneWidget);

    ready = false;
    await tester.tap(preview);
    await tester.pumpAndSettle();
    expect(spoken, [zh.speechVoiceHello]);
    expect(find.text(zh.companionVoiceUnavailable), findsOneWidget);
  });

  testWidgets('legacy reading settings keep their keys and preview the preset voice', (tester) async {
    SharedPreferences.setMockInitialValues({
      'speech_voice_enabled': true,
      'speech_voice_v1': jsonEncode({
        'source': 'preset',
        'preset': 'mimo',
        'presetVoices': {'mimo': 'Mia'},
        'cloneOn': true,
        'cloneSample': 'legacy-sample.wav',
      }),
    });
    FlutterSecureStorage.setMockInitialValues({
      'speech_voice_openai_key': 'test-openai',
      'speech_voice_custom_headers': 'Authorization: Bearer test-custom',
      'speech_voice_preset_keys': '{"mimo":"test-preset"}',
    });
    final requests = <http.Request>[];
    await pumpReading(
      tester,
      overrides: [
        companionVoiceClientProvider.overrideWithValue(
          () => MockClient((request) async {
            requests.add(request);
            return http.Response('', 401);
          }),
        ),
      ],
    );

    final container = ProviderScope.containerOf(tester.element(find.byType(SpeechVoicePage)), listen: false);
    final stored = container.read(speechVoiceSettingsProvider)!;
    expect(stored.on, isTrue);
    expect(stored.openaiKey, 'test-openai');
    expect(stored.customHeaders, 'Authorization: Bearer test-custom');
    expect(stored.presetKey, 'test-preset');
    expect(find.text(zh.companionCloneMine), findsNothing);
    expect(find.text(zh.companionCloneRecording), findsNothing);

    final keyField = find.byWidgetPredicate((widget) => widget is TextField && widget.decoration?.hintText == 'sk-…');
    await tester.enterText(keyField, 'edited-preset');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    const secure = AppSecureStorage();
    expect(jsonDecode((await secure.read(key: 'speech_voice_preset_keys'))!)['mimo'], 'edited-preset');

    await tester.tap(preview);
    await tester.pumpAndSettle();
    final request = requests.single;
    final body = jsonDecode(request.body) as Map<String, dynamic>;
    expect(request.headers['api-key'], 'edited-preset');
    expect(body['model'], 'mimo-v2.5-tts');
    expect(body['audio']['voice'], 'Mia');
    expect(find.text(zh.companionVoicePreviewFailed('HTTP 401')), findsOneWidget);
  });
}
