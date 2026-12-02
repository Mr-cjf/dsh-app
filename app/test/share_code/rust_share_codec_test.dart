// The share codec adapter: which path it takes, the core's one start, a
// failure that reaches the caller unchanged, and the limits on both paths.
//
//   flutter test test/share_code/rust_share_codec_test.dart

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dsh_app/rust_core/rust_core_bootstrap.dart';
import 'package:dsh_app/share_code/conversation_share.dart';
import 'package:dsh_app/share_code/rust_share_codec.dart';
import 'package:dsh_app/share_code/share_codec.dart';
import 'package:dsh_app/share_code/share_models.dart';
import 'package:flutter_test/flutter_test.dart';

String _code(Map<String, Object?> json) {
  final body = utf8.encode(jsonEncode(json));
  return '${base64Url.encode(ZLibEncoder(raw: true).convert(body)).replaceAll('=', '')}.${shareChecksum(body)}';
}

Map<String, Object?> _conversation({List<Object?> entries = const [], String title = '对话'}) => {
  'v': conversationBodyVersion,
  'kind': 'conversation',
  'schema': conversationSchema,
  'title': title,
  'start': '2026-10-25T03:00:00.000Z',
  'entries': entries,
};

/// A codec whose core never starts and whose native calls fail the test if
/// they are reached.
RustShareCodec _dartOnly({List<String>? calls}) => RustShareCodec(
  bootstrap: RustCoreBootstrap(init: () async {}, nativeAvailable: () => false),
  encode: ({required body}) async {
    calls?.add('encode');
    throw StateError('native encode on a Dart-only host');
  },
  decode: ({required code, required conversation}) async {
    calls?.add('decode');
    throw StateError('native decode on a Dart-only host');
  },
);

void main() {
  group('which path', () {
    test('the platform rule is Android only', () {
      expect(rustCoreAvailableOn(isWeb: false, operatingSystem: 'android'), isTrue);
      expect(rustCoreAvailableOn(isWeb: true, operatingSystem: 'android'), isFalse);
      expect(rustCoreAvailableOn(isWeb: false, operatingSystem: 'ios'), isFalse);
      expect(rustCoreAvailableOn(isWeb: false, operatingSystem: 'linux'), isFalse);
    });

    test('off Android the Dart codec runs and the core is never called', () async {
      final calls = <String>[];
      final codec = _dartOnly(calls: calls);
      final body = shareBodyBytes(const PluginShare(SharedPlugin(name: 'x', source: PluginSourceKind.official)));

      expect(await codec.encodeBody(body), encodeShareBytes(body));
      expect(await codec.decodeBody(encodeShareBytes(body)), body);
      expect(calls, isEmpty);
    });

    test('the core starts once, before the first native call', () async {
      final calls = <String>[];
      final codec = RustShareCodec(
        bootstrap: RustCoreBootstrap(init: () async => calls.add('init'), nativeAvailable: () => true),
        encode: ({required body}) async {
          calls.add('encode');
          return 'native';
        },
      );

      expect(await codec.encodeBody(utf8.encode('{}')), 'native');
      expect(calls, ['init', 'encode']);
    });

    test('a start that fails is thrown as it is, with no native call and no Dart fallback', () async {
      final failure = StateError('library missing');
      final calls = <String>[];
      final codec = RustShareCodec(
        bootstrap: RustCoreBootstrap(init: () async => throw failure, nativeAvailable: () => true),
        encode: ({required body}) async {
          calls.add('encode');
          return 'native';
        },
        decode: ({required code, required conversation}) async {
          calls.add('decode');
          return (body: null, error: null);
        },
      );

      await expectLater(codec.encodeBody(utf8.encode('{}')), throwsA(same(failure)));
      await expectLater(codec.decodeBody('x.y'), throwsA(same(failure)));
      expect(calls, isEmpty);
    });

    test('a native call that fails is thrown as it is', () async {
      final failure = StateError('bridge died');
      final codec = RustShareCodec(
        bootstrap: RustCoreBootstrap(init: () async {}, nativeAvailable: () => true),
        encode: ({required body}) async => throw failure,
      );

      await expectLater(codec.encodeBody(utf8.encode('{}')), throwsA(same(failure)));
    });
  });

  group('native calls', () {
    test('encode hands the bytes over unchanged and returns the core string', () async {
      List<int>? seen;
      final codec = RustShareCodec(
        bootstrap: RustCoreBootstrap(init: () async {}, nativeAvailable: () => true),
        encode: ({required body}) async {
          seen = body;
          return 'from-core';
        },
      );
      final body = utf8.encode('{"v":1,"kind":"plugin"}');

      expect(await codec.encodeBody(body), 'from-core');
      expect(seen, body);
    });

    test('decode passes the code trimmed, the flag through, and turns a reason into the exception', () async {
      final calls = <(String, bool)>[];
      final body = utf8.encode(jsonEncode(_conversation()));
      RustShareDecodeOutput reply = (body: Uint8List.fromList(body), error: null);
      final codec = RustShareCodec(
        bootstrap: RustCoreBootstrap(init: () async {}, nativeAvailable: () => true),
        decode: ({required code, required conversation}) async {
          calls.add((code, conversation));
          return reply;
        },
      );

      expect(await codec.decodeBody('  a.b\n', conversation: true), body);
      expect(calls.single, ('a.b', true));

      reply = (body: null, error: 'checksum mismatch');
      await expectLater(
        codec.decodeBody('a.b'),
        throwsA(isA<ShareDecodeException>().having((e) => e.reason, 'reason', 'checksum mismatch')),
      );
      expect(calls.last, ('a.b', false));
    });

    test('the body from the core is still measured against the code as written', () async {
      // The core gets the trimmed code and is happy; the ordinary-kind check
      // that follows measures the string the caller actually passed, so the
      // whitespace around it cannot buy the conversation allowance.
      final codec = RustShareCodec(
        bootstrap: RustCoreBootstrap(init: () async {}, nativeAvailable: () => true),
        decode: ({required code, required conversation}) async =>
            (body: Uint8List.fromList(utf8.encode('{"v":1,"kind":"plugin"}')), error: null),
      );
      final padded = '${' ' * maxShareCodeChars}a.b';

      await expectLater(
        codec.decodeJson(padded, conversation: true),
        throwsA(isA<ShareDecodeException>().having((e) => e.reason, 'reason', 'body too large')),
      );
    });
  });

  group('limits', () {
    test('ordinary codes keep the 1 MiB body limit; a conversation does not lift it for other kinds', () async {
      final codec = _dartOnly();
      final big = 'y' * (maxShareBodyBytes + 100);

      await expectLater(
        codec.decodeJson(_code({'v': 1, 'kind': 'plugin', 'plugin': {'name': big, 'source': 'official'}})),
        throwsA(isA<ShareDecodeException>().having((e) => e.reason, 'reason', 'body too large')),
      );
      await expectLater(
        codec.decodeJson(_code({'v': 1, 'kind': 'profile', 'name': big}), conversation: true),
        throwsA(isA<ShareDecodeException>().having((e) => e.reason, 'reason', 'body too large')),
      );
    });

    test('a conversation may exceed the ordinary body limit', () async {
      final codec = _dartOnly();
      final big = 'y' * (maxShareBodyBytes + 100);
      final decoded = await codec.decodeJson(
        _code(_conversation(entries: [UserEntry(t: 0, text: big).toJson()])),
        conversation: true,
      );

      expect((decoded['entries']! as List).single, containsPair('type', 'user'));
    });

    test('the code limit and the checksum are the Dart ones', () async {
      final codec = _dartOnly();
      final code = _code(_conversation());
      final broken = code.substring(0, code.length - 1) + (code.endsWith('A') ? 'B' : 'A');

      await expectLater(
        codec.decodeBody('${'a' * maxShareCodeChars}.${'b' * 8}'),
        throwsA(isA<ShareDecodeException>().having((e) => e.reason, 'reason', 'empty or too long')),
      );
      await expectLater(
        codec.decodeBody(broken),
        throwsA(isA<ShareDecodeException>().having((e) => e.reason, 'reason', 'checksum mismatch')),
      );
    });
  });

  group('models and assets', () {
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAYAAACp8Z5+AAAAEklEQVR4nGPwTt/yHxkzkC4AAAPnJlH/osXzAAAAAElFTkSuQmCC',
    );

    test('a decoded conversation keeps the pictures whose bytes match their names', () async {
      final asset = ConversationAsset.of(png, mediaType: 'image/png', width: 4, height: 4);
      final code = _code(
        _conversation(
          entries: [
            UserEntry(t: 0, text: '看图', images: [ImageRef(id: asset.id, width: 4, height: 4)]).toJson(),
          ],
        ),
      );

      final decoded = await _dartOnly().decodeConversation(
        code,
        assets: {asset.id: asset.toJson(), 'AAAAAAAAAAAA': asset.toJson()},
      );

      expect(decoded.share.entries.single, isA<UserEntry>());
      expect(decoded.assets.keys, [asset.id]);
      expect(decoded.assets[asset.id]!.bytes, png);
      expect(decoded.code, code);
    });

    test('a body that is not a conversation, or a broken one, is refused by the model', () async {
      final codec = _dartOnly();

      await expectLater(
        codec.decodeConversation(_code({'v': 1, 'kind': 'plugin'})),
        throwsA(isA<ShareFormatException>().having((e) => e.reason, 'reason', 'not a conversation')),
      );
      await expectLater(
        codec.decodeConversation(_code({..._conversation(), 'schema': 2})),
        throwsA(isA<ShareFormatException>().having((e) => e.reason, 'reason', 'newer format')),
      );
    });

    test('a payload decodes through the adapter', () async {
      final payload = await _dartOnly().decodePayload(
        _code({'v': 1, 'kind': 'plugin', 'plugin': {'name': 'dsh-writer', 'source': 'official'}}),
      );

      expect(payload, isA<PluginShare>());
      expect((payload as PluginShare).plugin.name, 'dsh-writer');
    });
  });
}
