// The share codec as the app runs it: the Rust core on Android, the Dart codec
// (`share_codec.dart`) everywhere else. Both produce the same `<data>.<sum>`
// string and the same six decode reasons.
//
// The choice is made before the work starts (`RustCoreBootstrap.nativeAvailable`),
// the core is started once per process on the main isolate, and a failed start
// reaches the caller unchanged: there is no retry and no fallback to Dart.
// A `compute` worker must not use this class; it keeps calling the synchronous
// Dart functions.

import 'dart:convert';
import 'dart:typed_data';

import '../rust_core/rust_core_bootstrap.dart';
import '../src/rust/api/share_code_api.dart' as rust;
import 'conversation_share.dart';
import 'share_codec.dart';
import 'share_models.dart';

/// The generated `ShareDecodeOutput` as a record, so tests can inject a decode
/// without touching the bridge.
typedef RustShareDecodeOutput = ({Uint8List? body, String? error});

/// One native encode (`shareCodeEncode`), injectable for tests.
typedef RustShareEncode = Future<String> Function({required List<int> body});

/// One native decode (`shareCodeDecode`), injectable for tests.
typedef RustShareDecode = Future<RustShareDecodeOutput> Function({
  required String code,
  required bool conversation,
});

Future<String> _nativeEncode({required List<int> body}) => rust.shareCodeEncode(body: body);

Future<RustShareDecodeOutput> _nativeDecode({required String code, required bool conversation}) async {
  final out = await rust.shareCodeDecode(code: code, conversation: conversation);
  return (body: out.body, error: out.error);
}

/// Encodes and decodes share codes on the main isolate.
class RustShareCodec {
  RustShareCodec({RustCoreBootstrap? bootstrap, RustShareEncode? encode, RustShareDecode? decode})
    : _bootstrap = bootstrap ?? RustCoreBootstrap.instance,
      _encode = encode ?? _nativeEncode,
      _decode = decode ?? _nativeDecode;

  /// The app's codec: the core on Android, Dart elsewhere.
  static final RustShareCodec instance = RustShareCodec();

  final RustCoreBootstrap _bootstrap;
  final RustShareEncode _encode;
  final RustShareDecode _decode;

  /// `<data>.<sum>` for [body], already serialized as UTF-8 compact JSON.
  ///
  /// Off Android this is [encodeShareBytes]. On Android the one shared core
  /// start runs first, then the core deflates; a failed start or call is
  /// thrown as it is, never retried here and never sent to Dart instead.
  Future<String> encodeBody(List<int> body) async {
    if (!_bootstrap.nativeAvailable) return encodeShareBytes(body);
    await _bootstrap.ensureInitialized();
    return _encode(body: body);
  }

  /// The checked JSON bytes inside [code].
  ///
  /// [conversation] selects the conversation limits (16 MiB / 6 Mi characters)
  /// instead of the ordinary ones (1 MiB / 1 Mi characters), exactly like the
  /// core's flag. [code] is handed to the core trimmed, but the caller must
  /// keep it as written for [decodeShareBodyJson]: that check measures the
  /// original string, so the larger conversation limits cannot admit an
  /// oversized plugin or profile.
  Future<Uint8List> decodeBody(String code, {bool conversation = false}) async {
    if (!_bootstrap.nativeAvailable) {
      return decodeShareBody(
        code,
        maxBytes: conversation ? maxConversationBodyBytes : maxShareBodyBytes,
        maxChars: conversation ? maxConversationCodeChars : maxShareCodeChars,
      );
    }
    await _bootstrap.ensureInitialized();
    final out = await _decode(code: code.trim(), conversation: conversation);
    final error = out.error;
    if (error != null) throw ShareDecodeException(error);
    return out.body!;
  }

  /// `<data>.<sum>` for [payload].
  Future<String> encodePayload(SharePayload payload) => encodeBody(shareBodyBytes(payload));

  /// `<data>.<sum>` for any JSON body (a conversation, see
  /// `conversation_share.dart`).
  Future<String> encodeJson(Map<String, Object?> json) => encodeBody(utf8.encode(jsonEncode(json)));

  /// The checked JSON object inside [code]; [decodeShareBodyJson] measures
  /// [code] as written.
  Future<Map<Object?, Object?>> decodeJson(String code, {bool conversation = false}) async =>
      decodeShareBodyJson(await decodeBody(code, conversation: conversation), code);

  /// The plugin or profile [code] carries.
  Future<SharePayload> decodePayload(String code) async => SharePayload.fromJson(await decodeJson(code));

  /// The conversation [code] carries, with the pictures of its file.
  ///
  /// The production entry for the file and hosted-link readers: the body is
  /// decoded here (the core on Android), then the pure Dart
  /// [decodeConversationBody] builds the model and checks its assets.
  Future<DecodedConversation> decodeConversation(
    String code, {
    Map<Object?, Object?>? assets,
    String? fallbackTitle,
  }) async => decodeConversationBody(
    await decodeBody(code, conversation: true),
    code,
    assets: assets,
    fallbackTitle: fallbackTitle,
  );
}
