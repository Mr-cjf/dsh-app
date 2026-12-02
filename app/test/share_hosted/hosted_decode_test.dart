// Hosted link files: on a host where the core runs, the short code is the
// core's to read; elsewhere the whole file stays Dart's, exactly as before.
// The envelope, the code checks and the pictures are Dart's on both paths.
//
//   flutter test test/share_hosted/hosted_decode_test.dart

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dsh_app/rust_core/rust_core_bootstrap.dart';
import 'package:dsh_app/share_code/conversation_share.dart';
import 'package:dsh_app/share_code/rust_share_codec.dart';
import 'package:dsh_app/share_code/share_codec.dart';
import 'package:dsh_app/share_code/share_models.dart';
import 'package:dsh_app/ui/share_hosted/hosted_link_host.dart';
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

/// The file a hosted link carries: a readable header around the code.
Map<String, Object?> _file(String code, {Map<String, Object?>? assets}) => {
  'dshgo': shareFormatVersion,
  'kind': 'conversation',
  'name': '对话',
  'code': code,
  if (assets != null) 'assets': assets,
};

/// A codec that claims a native core and records every call it gets.
RustShareCodec _core({Uint8List? body, String? error, List<String>? calls}) => RustShareCodec(
  bootstrap: RustCoreBootstrap(init: () async {}, nativeAvailable: () => true),
  decode: ({required code, required conversation}) async {
    calls?.add('${conversation ? 'conversation' : 'payload'}|$code');
    return (body: body, error: error);
  },
);

Uint8List _bytes(Object? json) => Uint8List.fromList(utf8.encode(jsonEncode(json)));

void main() {
  final png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAYAAACp8Z5+AAAAEklEQVR4nGPwTt/yHxkzkC4AAAPnJlH/osXzAAAAAElFTkSuQmCC',
  );

  group('hosted file on a host with the core', () {
    test('the core reads the short code; the envelope and the pictures stay Dart\'s', () async {
      final asset = ConversationAsset.of(png, mediaType: 'image/png', width: 4, height: 4);
      final calls = <String>[];
      // The core's body: what the code it is handed was made from.
      final body = _bytes(
        _conversation(
          entries: [
            UserEntry(t: 0, text: '看图', images: [ImageRef(id: asset.id, width: 4, height: 4)]).toJson(),
          ],
        ),
      );
      final code = _code(_conversation());
      final decoded = await decodeHostedConversationFile(
        _bytes(_file(' $code ', assets: {asset.id: asset.toJson()})),
        '聊天',
        codec: _core(body: body, calls: calls),
        coreDecodes: true,
      );

      // The core gets the trimmed code, with the conversation limit.
      expect(calls, ['conversation|$code']);
      // Everything after that sees the code as written, as the Dart path does.
      expect(decoded.code, ' $code ');
      expect(decoded.share.title, '对话');
      expect(decoded.assets.keys, [asset.id]);
      expect(decoded.assets[asset.id]!.bytes, png);
    });

    test('a file that is not a share file is refused before the core runs', () async {
      final calls = <String>[];
      await expectLater(
        decodeHostedConversationFile(
          _bytes({'kind': 'conversation'}),
          '聊天',
          codec: _core(body: null, calls: calls),
          coreDecodes: true,
        ),
        throwsA(isA<ShareDecodeException>().having((e) => e.reason, 'reason', 'not a dsh-go file')),
      );
      expect(calls, isEmpty);
    });

    test('a broken code keeps the core\'s own reason', () async {
      await expectLater(
        decodeHostedConversationFile(
          _bytes(_file('x.y')),
          '聊天',
          codec: _core(error: 'checksum mismatch'),
          coreDecodes: true,
        ),
        throwsA(isA<ShareDecodeException>().having((e) => e.reason, 'reason', 'checksum mismatch')),
      );
    });

    test('the conversation checks are still the model\'s', () async {
      await expectLater(
        decodeHostedConversationFile(
          _bytes(_file('code.sum')),
          '聊天',
          codec: _core(body: _bytes({'v': 1, 'kind': 'plugin'})),
          coreDecodes: true,
        ),
        throwsA(isA<ShareFormatException>().having((e) => e.reason, 'reason', 'not a conversation')),
      );
    });
  });

  test('a Dart-only host reads the file exactly as before, with no native call', () async {
    final calls = <String>[];
    final code = _code(_conversation(title: '纯 Dart'));
    final decoded = await decodeHostedConversationFile(
      _bytes(_file(code)),
      '聊天',
      codec: _core(body: null, calls: calls),
      coreDecodes: false,
    );

    expect(calls, isEmpty);
    expect(decoded.code, code);
    expect(decoded.share.title, '纯 Dart');
  });
}
