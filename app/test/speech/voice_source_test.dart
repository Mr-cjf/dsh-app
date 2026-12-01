// An external voice, shared by 朗读 and her room: what is sent, what comes
// back, and how loud it is. Settings and fetching live in
// `lib/speech/voice_source.dart`; the tests here depend on nothing else.

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:dsh_app/speech/voice_source.dart';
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

  group('audio', () {
    test('kinds by their first bytes', () {
      expect(companionAudioKind(_wav()), 'wav');
      expect(companionAudioKind(Uint8List.fromList([...ascii.encode('ID3'), 3, 0])), 'mp3');
      expect(companionAudioKind(Uint8List.fromList([0xFF, 0xFB, 0x90, 0])), 'mp3');
      expect(companionAudioKind(Uint8List.fromList(ascii.encode('OggS....'))), 'ogg');
      expect(companionAudioKind(Uint8List.fromList(utf8.encode('{"error":1}'))), 'bin');
    });

    test('her mouth stays closed in silence and opens with the voice', () {
      final levels = companionLoudness(_wav())!;
      expect(levels, hasLength(10)); // 400 ms at 40 ms.
      expect(levels.take(5), everyElement(0));
      expect(levels.skip(5), everyElement(greaterThan(0.6)));
      expect(levels, everyElement(lessThanOrEqualTo(0.9)));
      expect(companionLoudness(Uint8List.fromList([0xFF, 0xFB, 0, 0])), isNull);
    });
  });

  group('fetch', () {
    test('OpenAI-compatible: the speech endpoint, the key, the voice, wav please', () async {
      late http.Request sent;
      final client = MockClient((request) async {
        sent = request;
        return http.Response.bytes(_wav(), 200);
      });
      const settings = CompanionVoiceSettings(
        source: CompanionVoiceSource.openai,
        openaiBase: 'https://api.siliconflow.cn/v1/',
        openaiKey: 'sk-test',
        openaiModel: 'FunAudioLLM/CosyVoice2-0.5B',
        openaiVoice: 'FunAudioLLM/CosyVoice2-0.5B:anna',
      );
      final audio = await fetchCompanionVoice(settings, '你好呀', client);
      expect(sent.url.toString(), 'https://api.siliconflow.cn/v1/audio/speech');
      expect(sent.headers['authorization'], 'Bearer sk-test');
      expect(jsonDecode(sent.body), {
        'model': 'FunAudioLLM/CosyVoice2-0.5B',
        'input': '你好呀',
        'voice': 'FunAudioLLM/CosyVoice2-0.5B:anna',
        'response_format': 'wav',
      });
      expect(audio.ext, 'wav');
    });

    test('custom POST: headers per line, the text escaped inside the template', () async {
      late http.Request sent;
      final client = MockClient((request) async {
        sent = request;
        return http.Response.bytes([0xFF, 0xFB, 0x90, 0x00], 200);
      });
      const settings = CompanionVoiceSettings(
        source: CompanionVoiceSource.custom,
        customUrl: 'http://192.168.1.5:9880/tts',
        customHeaders: 'X-Token: abc\nbroken line\nX-Speaker: 鲸鱼娘',
        customBody: '{"text": "{text}", "lang": "zh"}',
      );
      final audio = await fetchCompanionVoice(settings, '她说"你好"\n然后笑了', client);
      expect(sent.method, 'POST');
      expect(sent.headers['X-Token'], 'abc');
      expect(sent.headers['X-Speaker'], '鲸鱼娘');
      expect(jsonDecode(sent.body), {'text': '她说"你好"\n然后笑了', 'lang': 'zh'});
      expect(audio.ext, 'mp3');
    });

    test('custom GET with the text in the URL; JSON replies by field, base64 or link', () async {
      final wav = _wav(quiet: 0, loud: 40);
      final client = MockClient((request) async {
        if (request.url.path == '/speak') {
          expect(request.method, 'GET');
          expect(request.url.queryParameters['q'], '早上好');
          return http.Response(
            jsonEncode({
              'data': {'audio': base64.encode(wav)},
            }),
            200,
          );
        }
        if (request.url.path == '/link') {
          return http.Response(
            jsonEncode({
              'items': [
                {'url': 'https://cdn.example/a.wav'},
              ],
            }),
            200,
          );
        }
        if (request.url.host == 'cdn.example') return http.Response.bytes(wav, 200);
        return http.Response('', 404);
      });
      final b64 = await fetchCompanionVoice(
        const CompanionVoiceSettings(
          source: CompanionVoiceSource.custom,
          customUrl: 'https://tts.example/speak?q={text}',
          customPost: false,
          customField: 'data.audio',
        ),
        '早上好',
        client,
      );
      expect(b64.bytes, wav);
      final link = await fetchCompanionVoice(
        const CompanionVoiceSettings(
          source: CompanionVoiceSource.custom,
          customUrl: 'https://tts.example/link',
          customField: 'items.0.url',
        ),
        '早上好',
        client,
      );
      expect(link.ext, 'wav');
    });

    test('failures say why', () async {
      Future<String> why(http.Response response, {String field = ''}) async {
        try {
          await fetchCompanionVoice(
            CompanionVoiceSettings(
              source: CompanionVoiceSource.custom,
              customUrl: 'https://x.example',
              customField: field,
            ),
            'hi',
            MockClient((_) async => response),
          );
          return 'no error';
        } on CompanionVoiceError catch (error) {
          return error.reason;
        }
      }

      expect(await why(http.Response('{"error":"bad key"}', 401)), startsWith('HTTP 401'));
      expect(await why(http.Response('{"error":"quota"}', 200)), 'not audio');
      expect(await why(http.Response('{"data":{}}', 200), field: 'data.audio'), 'no field data.audio');
      expect(await why(http.Response('<html>', 200), field: 'data'), 'reply is not JSON');
    });
  });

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

    test('MiMo: chat completions, the line as the assistant, the style as the user, base64 WAV back', () async {
      const settings = CompanionVoiceSettings(
        source: CompanionVoiceSource.preset,
        presetKeys: {'mimo': 'mimo-key'},
        presetVoices: {'mimo': '茉莉'},
      );
      expect(settings.configured, isTrue);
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
      expect(sent.url.toString(), 'https://api.xiaomimimo.com/v1/chat/completions');
      expect(sent.headers['api-key'], 'mimo-key');
      expect(sent.headers['Authorization'], 'Bearer mimo-key');
      expect(jsonDecode(sent.body), {
        'model': 'mimo-v2.5-tts',
        'messages': [
          {'role': 'user', 'content': companionVoiceStyleDefault},
          {'role': 'assistant', 'content': '你好呀'},
        ],
        'audio': {'format': 'wav', 'voice': '茉莉'},
      });
    });

    test('OpenAI takes the style as instructions; SiliconFlow names its voices; Bailian links its audio', () async {
      final openai = await sentBy(
        const CompanionVoiceSettings(
          source: CompanionVoiceSource.preset,
          preset: 'openai',
          presetKeys: {'openai': 'sk-o'},
          presetStyle: '轻声细语',
        ),
        (_) => http.Response.bytes(_wav(quiet: 0, loud: 40), 200),
      );
      expect(openai.url.toString(), 'https://api.openai.com/v1/audio/speech');
      expect(jsonDecode(openai.body), containsPair('instructions', '轻声细语'));
      expect(jsonDecode(openai.body), containsPair('voice', 'coral'));

      final silicon = await sentBy(
        const CompanionVoiceSettings(
          source: CompanionVoiceSource.preset,
          preset: 'siliconflow',
          presetKeys: {'siliconflow': 'sk-s'},
          presetVoices: {'siliconflow': 'anna'},
        ),
        (_) => http.Response.bytes(_wav(quiet: 0, loud: 40), 200),
      );
      expect(silicon.url.toString(), 'https://api.siliconflow.cn/v1/audio/speech');
      expect(jsonDecode(silicon.body), containsPair('voice', 'FunAudioLLM/CosyVoice2-0.5B:anna'));
      expect(jsonDecode(silicon.body), isNot(contains('instructions')));

      final bailian = await sentBy(
        const CompanionVoiceSettings(
          source: CompanionVoiceSource.preset,
          preset: 'bailian',
          presetKeys: {'bailian': 'sk-b'},
        ),
        (_) => http.Response(
          jsonEncode({
            'output': {
              'audio': {'url': 'https://oss.example/a.wav'},
            },
          }),
          200,
        ),
      );
      expect(bailian.headers['Authorization'], 'Bearer sk-b');
      expect(jsonDecode(bailian.body), {
        'model': 'qwen3-tts-flash',
        'input': {'text': '你好呀', 'voice': 'Cherry'},
      });
    });

    test('a preset without its key is not set up; keys stay out of plain preferences', () {
      const settings = CompanionVoiceSettings(source: CompanionVoiceSource.preset, presetKeys: {'openai': 'sk-o'});
      expect(settings.configured, isFalse); // MiMo is chosen, its key is missing.
      expect(jsonEncode(settings.plain()), isNot(contains('sk-o')));
    });
  });

  group('settings', () {
    test('keys and headers stay out of plain preferences', () {
      const settings = CompanionVoiceSettings(openaiKey: 'sk-secret', customHeaders: 'Authorization: Bearer x');
      expect(jsonEncode(settings.plain()), isNot(contains('sk-secret')));
      expect(jsonEncode(settings.plain()), isNot(contains('Bearer')));
      final back = CompanionVoiceSettings.fromPlain(jsonDecode(jsonEncode(settings.plain())), on: true);
      expect(back.on, isTrue);
      expect(back.openaiKey, '');
      expect(back.source, CompanionVoiceSource.system);
    });
  });
}
