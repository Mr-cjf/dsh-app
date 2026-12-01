// Her own voice, only what belongs to her: cloning from a recording the person
// kept, and her persona. Everything a plain read-aloud voice shares (fetching,
// presets, settings, playback order) lives in test/speech/.

import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:dsh_app/companion/companion_state.dart';
import 'package:dsh_app/companion/companion_voice_source.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// 16-bit mono PCM: [quiet] ms of silence, then [loud] ms of a 440 Hz tone.
Uint8List _wav({int quiet = 200, int loud = 200, int rate = 16000}) {
  final samples = [
    for (var i = 0; i < rate * quiet ~/ 1000; i++) 0,
    for (var i = 0; i < rate * loud ~/ 1000; i++) (sin(2 * pi * 440 * i / rate) * 12000).round(),
  ];
  final data = ByteData(44 + samples.length * 2);
  void text(int at, String s) => s.codeUnits.asMap().forEach((i, c) => data.setUint8(at + i, c));
  text(0, 'RIFF');
  data.setUint32(4, 36 + samples.length * 2, Endian.little);
  text(8, 'WAVE');
  text(12, 'fmt ');
  data.setUint32(16, 16, Endian.little);
  data.setUint16(20, 1, Endian.little);
  data.setUint16(22, 1, Endian.little);
  data.setUint32(24, rate, Endian.little);
  data.setUint32(28, rate * 2, Endian.little);
  data.setUint16(32, 2, Endian.little);
  data.setUint16(34, 16, Endian.little);
  text(36, 'data');
  data.setUint32(40, samples.length * 2, Endian.little);
  for (var i = 0; i < samples.length; i++) {
    data.setInt16(44 + i * 2, samples[i], Endian.little);
  }
  return data.buffer.asUint8List();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('presets', () {
    Future<http.Request> sentBy(CompanionVoiceSettings settings, http.Response Function(http.Request) reply) async {
      late http.Request sent;
      await fetchCompanionVoice(
        settings,
        '你好呀',
        MockClient((request) async {
          if (request.url.host == 'oss.example') return http.Response.bytes(_wav(quiet: 0, loud: 40), 200);
          sent = request;
          return reply(request);
        }),
      );
      return sent;
    }

    test('MiMo cloning: the cloning model, the recording as the voice', () async {
      final folder = Directory.systemTemp.createTempSync('companion-clone');
      addTearDown(() => folder.deleteSync(recursive: true));
      final sample = File('${folder.path}/voice-sample.wav')..writeAsBytesSync(_wav(quiet: 0, loud: 200));
      final settings = CompanionVoiceSettings(
        source: CompanionVoiceSource.preset,
        presetKeys: const {'mimo': 'mimo-key'},
        cloneOn: true,
        cloneSample: sample.path,
      );
      expect(settings.cloning, isTrue);
      expect(settings.configured, isTrue);
      expect(settings.copyWith(cloneSample: '').configured, isFalse);
      final sent = await sentBy(
        settings,
        (_) => http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {
                  'audio': {'data': base64.encode(_wav(quiet: 0, loud: 40))},
                },
              },
            ],
          }),
          200,
        ),
      );
      final body = jsonDecode(sent.body) as Map;
      expect(body['model'], 'mimo-v2.5-tts-voiceclone');
      final voice = (body['audio'] as Map)['voice'] as String;
      expect(voice, startsWith('data:audio/wav;base64,'));
      expect(base64.decode(voice.substring(voice.indexOf(',') + 1)), sample.readAsBytesSync());
    });

    test('a kept recording: mp3 or wav only, 7 MB at most, nothing half-written left', () async {
      final folder = Directory.systemTemp.createTempSync('companion-keep');
      addTearDown(() => folder.deleteSync(recursive: true));
      final wav = _wav(quiet: 0, loud: 200);
      final kept = await companionKeepRecording(Stream.value(wav), folder);
      expect(kept.path, endsWith('voice-sample.wav'));
      expect(kept.readAsBytesSync(), wav);
      expect(
        companionRecordingLength(Uint8List.fromList(wav.take(44).toList()), wav.length),
        const Duration(milliseconds: 200),
      );

      Future<String> refused(Stream<List<int>> bytes) async {
        try {
          await companionKeepRecording(bytes, folder);
          return 'kept';
        } on CompanionVoiceError catch (error) {
          return error.reason;
        }
      }

      expect(await refused(Stream.value(utf8.encode('hello, not audio'))), 'not-audio');
      expect(await refused(Stream.fromIterable(List.generate(8, (_) => List.filled(1024 * 1024, 0)))), 'too-large');
      // The good one is still the one kept, and nothing else is lying around.
      expect(folder.listSync().map((f) => f.uri.pathSegments.last), ['voice-sample.wav']);
    });
  });

  group('settings', () {
    test('her persona: the person\'s part first, the app\'s rules always after', () {
      expect(companionPersona(), companionPersonaCore);
      expect(companionPersonaCore, startsWith(companionPersonaDefault));
      final own = companionPersona(custom: '你是一只猫娘。', name: '小蓝', callMe: '阿周');
      expect(own, startsWith('你的名字是「小蓝」。\n你是一只猫娘。\n称呼对方为「阿周」。'));
      expect(own, endsWith('你就去做。'));
      expect(own, contains(companionPersonaRules));
      expect(companionPersona(custom: '你是一只猫娘。', tools: true), isNot(contains('用不上工具')));
      expect(companionPersona(custom: '你是一只猫娘。', tools: true), endsWith('不念步骤、编号或工具名。'));
    });

    test('her persona under the name she was given', () {
      expect(companionPersona(name: null), companionPersonaCore);
      expect(companionPersona(name: '  '), companionPersonaCore);
      expect(companionPersona(name: '小蓝'), startsWith('你是小蓝，一只'));
    });
  });
}
