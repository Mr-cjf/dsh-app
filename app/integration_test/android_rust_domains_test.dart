// ignore_for_file: invalid_use_of_internal_member

// Android 端「已生成 Rust 域」的真实 FFI 探针（integration_test）。
//
// 运行：cd app && flutter test integration_test/android_rust_domains_test.dart -d <android-device-id>
//
// 覆盖范围（5 个基础项 + 4 个生产/边界项；全部走已生成的 FRB 接口或真实生产
// adapter，不注入 init、不伪造 handle、不用 defaultTargetPlatform 假装 Android）：
//   1. link       : 真实 libdsh_core.so 的 dlopen、FRB 导出符号，以及 Rust 二进制
//                   的 frb_get_rust_content_hash 与生成 getter 同源；
//   2. share-code : shareCodeEncode/Decode ↔ 纯 Dart share_codec 双向互解（含多字节
//                   UTF-8、空 body、畸形 code 的错误类别、conversation 限额）；
//   3. hosted     : hostedShareSeal/Open ↔ 纯 Dart hosted_crypto 互解，并验证
//                   app/test/share_hosted/fixtures/webcrypto_vectors.json 的既有向量；
//   4. backup     : backup_store 五入口在 App 沙盒临时目录里的真实文件行为；
//   5. noise      : 真实 Rust initiator ↔ 纯 Dart NoiseIkSession responder 的 Noise IK
//                   互通（握手、双向 transport、counter、篡改后终态、close 幂等）；
//   6. prod-share-adapter : 默认构造（无注入 encode/decode）的 RustShareCodec 与生成
//                          FFI 同源、与纯 Dart 互解，trim 先于上限、按 UTF-16 计数，
//                          share/conversation 正文与 code 字符上限的精确正负例；
//   7. prod-hosted-adapter: 默认构造（无注入 seal/open）的 RustHostedCrypto 与纯 Dart
//                          互解，认证有效但解压超 64 MiB 的 DSG1 报文 format（认证先于上限）；
//   8. prod-backup-business: SessionBackupStore.open(backend: RustBackupBackend.new) 的
//                          fresh/add/delete，经真实加密 catalog 与 blob 文件核验业务状态；
//   9. prod-secure-channel: SecureChannel.establish(noiseFactory: RustNoiseSessionFactory())
//                          与纯 Dart responder 的握手、双向消息与关闭。
//
// 明确不覆盖：SSH / Mux 的最新生产接入（mux_kernel.rs 等）、真机 arm64/Release/
// 16 KiB 运行、iOS / OHOS 平台、UI 接线，以及主 App provider 工厂（Riverpod
// relayBackendProvider / sessionBackupStoreProvider）的接线。SSH 与 Mux 域本次不
// 调用，是因为它们的生产接入还在变动中，不代表本探针对它们下过结论；主 App 工厂
// 由另一任务闭合，这里只证明 adapter 默认构造后的真实调用结果。
//
// 日志只打印阶段标记与稳定错误码；不打印 key / plaintext / ciphertext / 文件路径。
// 断言尽量用布尔比较，避免 expect 失败时把字节 dump 到日志。
//
// 非 Android 平台直接 fail（不是 skip），避免 CI 把「没跑」当「通过」。

import 'dart:convert' show ByteConversionSink, base64, base64Url, utf8;
import 'dart:ffi' as ffi;
import 'dart:io' show Directory, File, GZipCodec, Platform;
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:dsh_app/remote/relay/rust_noise_factory.dart';
import 'package:dsh_app/remote/secret_store.dart';
import 'package:dsh_app/remote/session_backup/backup_store.dart';
import 'package:dsh_app/remote/session_backup/rust_backup_backend.dart';
import 'package:dsh_app/rust_core/rust_core_bootstrap.dart';
import 'package:dsh_app/share_code/rust_share_codec.dart';
import 'package:dsh_app/share_code/share_codec.dart';
import 'package:dsh_app/share_hosted/hosted_crypto.dart';
import 'package:dsh_app/share_hosted/rust_hosted_crypto.dart';
import 'package:dsh_app/src/rust/api/backup_store_api.dart';
import 'package:dsh_app/src/rust/api/core_api.dart' as core;
import 'package:dsh_app/src/rust/api/hosted_share_api.dart';
import 'package:dsh_app/src/rust/api/noise_ik_api.dart' as rust_noise;
import 'package:dsh_app/src/rust/api/share_code_api.dart';
import 'package:dsh_app/src/rust/frb_generated.dart' show RustLib;
import 'package:dsh_app/src/rust/noise_ik.dart' show NoiseIkError;
import 'package:dsh_remote/dsh_remote.dart' as remote;
import 'package:flutter/foundation.dart' show debugPrint, listEquals;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';

// 生成代码常量（app/lib/src/rust/frb_generated.dart:75 / :78）。
// content hash 刻意不写成手写常量：探针直接把 Rust 二进制的 C 导出与生成 getter
// 对比，避免下次 codegen 变更被误报成产品故障。
const String _expectedCodegenVersion = '2.13.0';

// flutter_rust_bridge 2.13.0 自己导出的入口；必须在真实 .so 里可见。
const List<String> _requiredFrbExports = <String>[
  'store_dart_post_cobject',
  'frb_init_frb_dart_api_dl',
  'frb_get_rust_content_hash',
  'frb_pde_ffi_dispatcher_primary',
  'frb_pde_ffi_dispatcher_sync',
];

const String _sampleEcho = '中文 🐋 e\u0301 ǅ ᚠ \u{1F600} 👨‍👩‍👧‍👦';

// app/test/share_hosted/fixtures/webcrypto_vectors.json（generator "node v24.21.0
// crypto.subtle"）里 empty / short 两条向量。设备上没有仓库的 test/ 目录，所以
// 这里内联必要字段；key 是 base64url（无 padding），iv / blob 是 base64 standard。
const String _webcryptoEmptyKey = 'BxQhLjtIVWJvfImWo7C9ytfk8f4LGCUyP0xZZnOAjZo';
const String _webcryptoEmptyBlob = 'RFNHMQckQV57mLXS7wwpRgyklIFk2HrWuqvK3d46r4TL8CUgiDG1qN05Ie3omscvBgNNSA==';
const String _webcryptoShortKey = 'BxUjMT9NW2l3hZOhr73L2ef1AxEfLTtJV2VzgY-dq7k';
const String _webcryptoShortBlob =
    'RFNHMQclQ2F/nbvZ9xUzUVXDumItOKPUE7ewc+YypN+30X0XFoHy7PpfO/B7Yq51BcuIHWgGHMm+'
    'DXVs2Igz6Pl1e16n8x84MwktQeqp8QUwyVBOntgyYIY2SYB6xIS3pa/mmlL/KfbrHgc=';
const String _webcryptoShortText = '{"dshgo":2,"kind":"conversation","name":"你好 👋"}';

// packages/dsh_remote/test/fixtures/noise-ik.json 的 noise-ik-v1-deterministic
// 向量（suite Noise_IK_25519_ChaChaPoly_SHA256，base64url 无 padding）。设备上
// 读不到 test 目录，故内联静态身份与 prologue 字段；ephemeral 只给 Dart 侧
// responder 用，Rust initiator 的 ephemeral 仍由 OS 熵真实生成。
const String _initiatorStaticPrivate = 'AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8';
const String _initiatorStaticPublic = 'j0DFrbaPJWJK5bIU6nZ6bslNgp09e14a0bpvPiE4KF8';
const String _responderStaticPrivate = 'ICEiIyQlJicoKSorLC0uLzAxMjM0NTY3ODk6Ozw9Pj8';
const String _responderStaticPublic = 'NYBy1jZYgNGu6jKa35EhODhR7SGijjt16WXQ0s0WYlQ';
const String _responderEphemeralPrivate = 'YGFiY2RlZmdoaWprbG1ub3BxcnN0dXZ3eHl6e3x9fn8';
const String _fixturePrologue =
    'RFNILVJFTU9URQB2PTEAY29ubmVjdGlvbj1ub2lzZS12ZWN0b3ItY29ubmVjdGlvbgBob3N0PW5v'
    'aXNlLXZlY3Rvci1ob3N0AGNsaWVudD1ub2lzZS12ZWN0b3ItY2xpZW50';
const String _fixtureConnectionId = 'noise-vector-connection';
const String _fixtureHostId = 'noise-vector-host';
const String _fixtureClientId = 'noise-vector-client';
const String _clientInitPayload = 'client-init';
const String _hostAckPayload = 'host-ack';

// 一个多字节 UTF-8 + 嵌套 JSON 的分享正文。
const String _shareBody =
    '{"dshgo":2,"kind":"conversation","name":"你好 🐋 ǅ ᚠ",'
    '"messages":[{"role":"user","text":"多字节 ✓"},{"role":"assistant","text":"ok"}],'
    '"nested":{"空列表":[],"flag":true}}';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    _requireAndroid();
    // 生产同一个单例、同一个 loader：Android 上 nativeAvailable 为 true，
    // ensureInitialized() 会走 RustLib.init(ExternalLibrary.open('libdsh_core.so'))。
    // 失败直接抛出，没有 Dart fallback。
    await RustCoreBootstrap.instance.ensureInitialized();
  });

  testWidgets('link: the app process loads libdsh_core and the FRB ABI matches', (WidgetTester tester) async {
    _requireAndroid();

    expect(
      RustLib.instance.initialized,
      isTrue,
      reason: 'RustCoreBootstrap.ensureInitialized() must leave RustLib initialized',
    );
    expect(RustLib.instance.codegenVersion, _expectedCodegenVersion);

    // 打开进程里真实的 libdsh_core.so；不依赖任何注入的 handle。
    final ffi.DynamicLibrary library = _openCoreLibrary();
    for (final String symbol in _requiredFrbExports) {
      expect(library.providesSymbol(symbol), isTrue, reason: 'missing FRB export: $symbol');
    }

    // Rust 二进制里真正的 C 导出 vs FRB 生成 getter：同源才算加载正确。
    final int rustContentHash = library.lookupFunction<ffi.Int32 Function(), int Function()>(
      'frb_get_rust_content_hash',
    )();
    expect(rustContentHash == RustLib.instance.rustContentHash, isTrue, reason: 'Rust/Dart FRB content hash mismatch');

    final String coreVersion = core.coreVersion();
    expect(coreVersion.isNotEmpty, isTrue, reason: 'coreVersion() must not be empty');
    expect(core.echo(text: _sampleEcho), _sampleEcho);
    expect(core.echo(text: ''), '');

    _pass('link', detail: 'lib=libdsh_core.so core=$coreVersion codegen=$_expectedCodegenVersion hash=match');
  });

  testWidgets('share code: the Rust codec and the pure-Dart codec read each other', (WidgetTester tester) async {
    _requireAndroid();

    final List<int> body = utf8.encode(_shareBody);
    final String rustCode = await shareCodeEncode(body: body);
    expect(rustCode.contains('.'), isTrue, reason: 'encoded code must carry a checksum');

    // Rust -> Dart：原始字节必须完全一致（不比较编码字符串）。
    final Uint8List dartBody = decodeShareBody(rustCode);
    expect(listEquals(dartBody, body), isTrue, reason: 'Dart must decode a Rust-encoded code');
    expect(
      _checksumOf(rustCode) == shareChecksum(body),
      isTrue,
      reason: 'the checksum half must be a pure function of the body bytes',
    );

    // Dart -> Rust：同样只比较字节。
    final String dartCode = encodeShareBytes(body);
    final ShareDecodeOutput rustDecoded = await shareCodeDecode(code: dartCode, conversation: true);
    expect(rustDecoded.error, isNull);
    expect(rustDecoded.body != null, isTrue, reason: 'Rust must return data on success');
    expect(
      listEquals(rustDecoded.body!, body),
      isTrue,
      reason: 'Rust must decode a Dart-encoded code to the same bytes',
    );
    // 压缩实现不同，两条编码字符串允许不同；但 checksum 必须是同一份原始字节的。
    expect(_checksumOf(dartCode) == _checksumOf(rustCode), isTrue);

    // 空 body：编码与解码都应成功，且不把空字节当成错误。
    final String emptyRustCode = await shareCodeEncode(body: const <int>[]);
    expect(decodeShareBody(emptyRustCode).isEmpty, isTrue);
    final ShareDecodeOutput emptyRust = await shareCodeDecode(
      code: encodeShareBytes(const <int>[]),
      conversation: true,
    );
    expect(emptyRust.error, isNull);
    expect(emptyRust.body != null && emptyRust.body!.isEmpty, isTrue);

    // 同一畸形输入，Rust 与 Dart 必须报同一个 reason（错误类别是共享合同）。
    final Map<String, String> malformed = <String, String>{
      '': 'empty or too long',
      'abcdef': 'no checksum',
      'ab\$cd.AAAAAAAA': 'not base64url',
      '${_dataPart(rustCode)}.AAAAAAAA': 'checksum mismatch',
    };
    for (final MapEntry<String, String> entry in malformed.entries) {
      final ShareDecodeOutput nativeResult = await shareCodeDecode(code: entry.key, conversation: true);
      expect(nativeResult.body == null, isTrue, reason: 'malformed code must not decode');
      expect(nativeResult.error, entry.value);
      expect(_dartShareReason(entry.key), entry.value);
    }

    // conversation 限额：1 MiB + 16 的可压缩正文在 share 限额下报 body too large，
    // conversation 限额下成功。数据只有 1 MiB 级，不是 64 MiB 的压力测试。
    final List<int> overShareLimit = List<int>.filled(maxShareBodyBytes + 16, 0x61);
    final String bigCode = await shareCodeEncode(body: overShareLimit);
    final ShareDecodeOutput shareLimited = await shareCodeDecode(code: bigCode, conversation: false);
    expect(shareLimited.body == null, isTrue);
    expect(shareLimited.error, 'body too large');
    final ShareDecodeOutput conversationLimited = await shareCodeDecode(code: bigCode, conversation: true);
    expect(conversationLimited.error, isNull);
    expect(conversationLimited.body != null, isTrue);
    expect(
      conversationLimited.body!.length == overShareLimit.length,
      isTrue,
      reason: 'conversation limits must restore every byte of the body',
    );
    expect(
      shareChecksum(conversationLimited.body!) == shareChecksum(overShareLimit),
      isTrue,
      reason: 'conversation decode must restore the original bytes',
    );
    expect(_dartShareReason(bigCode), 'body too large');
    final Uint8List dartConversationBody = decodeShareBody(
      bigCode,
      maxBytes: maxConversationBodyBytes,
      maxChars: maxConversationCodeChars,
    );
    expect(dartConversationBody.length == overShareLimit.length, isTrue);
    expect(shareChecksum(dartConversationBody) == shareChecksum(overShareLimit), isTrue);

    _pass('share-code', detail: 'utf8=ok empty=ok errors=matched conversation-limit=ok');
  });

  testWidgets('hosted share: DSG1 blobs interoperate with the Dart sealer', (WidgetTester tester) async {
    _requireAndroid();

    final Uint8List emptyKey = _b64url(_webcryptoEmptyKey);
    final Uint8List emptyBlob = _b64(_webcryptoEmptyBlob);
    final Uint8List shortKey = _b64url(_webcryptoShortKey);
    final Uint8List shortBlob = _b64(_webcryptoShortBlob);
    final List<int> shortText = utf8.encode(_webcryptoShortText);
    expect(emptyKey.length, hostedKeyLength);
    expect(shortKey.length, hostedKeyLength);

    // 1) 既有 WebCrypto 向量：Rust 必须能开，且还原原文。
    final HostedShareOutput emptyOpen = await hostedShareOpen(blob: emptyBlob, key: emptyKey);
    expect(emptyOpen.failure, isNull);
    expect(emptyOpen.data != null && emptyOpen.data!.isEmpty, isTrue);
    final HostedShareOutput shortOpen = await hostedShareOpen(blob: shortBlob, key: shortKey);
    expect(shortOpen.failure, isNull);
    expect(shortOpen.data != null, isTrue);
    expect(
      listEquals(shortOpen.data!, shortText),
      isTrue,
      reason: 'the WebCrypto vector must open to its original text in Rust',
    );
    // 纯 Dart 端对同一向量也必须一致（这是比较端，不是 native 替代）。
    expect(openHosted(emptyBlob, emptyKey).isEmpty, isTrue);
    expect(listEquals(openHosted(shortBlob, shortKey), shortText), isTrue);

    // 2) Rust seal -> Dart open。
    final List<int> file = utf8.encode('android hosted share 探针 🐋');
    final HostedShareOutput sealed = await hostedShareSeal(file: file, key: shortKey);
    expect(sealed.failure, isNull);
    expect(sealed.data != null, isTrue);
    expect(sealed.data!.length > 4 + 12 + 16, isTrue);
    expect(listEquals(sealed.data!.sublist(0, 4), hostedMagic), isTrue, reason: 'Rust seal must emit the DSG1 magic');
    expect(listEquals(openHosted(sealed.data!, shortKey), file), isTrue, reason: 'Dart must open a Rust-sealed blob');

    // 空文件也是真实边界：Rust seal 后 Dart 开出来必须是空。
    final HostedShareOutput emptySealed = await hostedShareSeal(file: const <int>[], key: shortKey);
    expect(emptySealed.failure, isNull);
    expect(emptySealed.data != null && openHosted(emptySealed.data!, shortKey).isEmpty, isTrue);

    // 3) Dart seal -> Rust open。
    final Uint8List dartSealed = sealHosted(file, shortKey);
    final HostedShareOutput dartOpen = await hostedShareOpen(blob: dartSealed, key: shortKey);
    expect(dartOpen.failure, isNull);
    expect(dartOpen.data != null, isTrue);
    expect(listEquals(dartOpen.data!, file), isTrue, reason: 'Rust must open a Dart-sealed blob');

    // 4) 错 key / 篡改 = Authentication；短帧 / 坏 magic / 非 32 字节 key = Format。
    final List<int> wrongKey = List<int>.generate(32, (int i) => (i * 5 + 1) & 0xff);
    final HostedShareOutput wrongKeyOpen = await hostedShareOpen(blob: shortBlob, key: wrongKey);
    expect(wrongKeyOpen.data == null, isTrue, reason: 'wrong key must not yield data');
    expect(wrongKeyOpen.failure, HostedShareFailure.authentication);

    final Uint8List tampered = Uint8List.fromList(shortBlob);
    tampered[tampered.length - 1] ^= 0x01;
    final HostedShareOutput tamperedOpen = await hostedShareOpen(blob: tampered, key: shortKey);
    expect(tamperedOpen.data == null, isTrue, reason: 'tampered frame must not yield data');
    expect(tamperedOpen.failure, HostedShareFailure.authentication);

    final HostedShareOutput shortFrame = await hostedShareOpen(
      blob: Uint8List.fromList(shortBlob.sublist(0, 8)),
      key: shortKey,
    );
    expect(shortFrame.data == null, isTrue);
    expect(shortFrame.failure, HostedShareFailure.format);

    final Uint8List badMagic = Uint8List.fromList(shortBlob);
    badMagic[0] = 0x7b; // '{'
    final HostedShareOutput badMagicOpen = await hostedShareOpen(blob: badMagic, key: shortKey);
    expect(badMagicOpen.data == null, isTrue);
    expect(badMagicOpen.failure, HostedShareFailure.format);

    final HostedShareOutput shortKeySeal = await hostedShareSeal(
      file: file,
      key: List<int>.filled(hostedKeyLength - 1, 0x11),
    );
    expect(shortKeySeal.data == null, isTrue);
    expect(shortKeySeal.failure, HostedShareFailure.format);

    // Dart 端对同样的坏输入报同一类错误（reason 是共享合同的 Dart 侧文本）。
    expect(_hostedFormatReason(() => openHosted(shortBlob.sublist(0, 8), shortKey)), 'short');
    expect(_hostedFormatReason(() => openHosted(badMagic, shortKey)), 'magic');

    _pass('hosted-share', detail: 'webcrypto=ok rust->dart=ok dart->rust=ok auth=ok format=ok');
  });

  testWidgets('backup store: real files, fresh nonces and typed failures', (WidgetTester tester) async {
    _requireAndroid();

    // App 沙盒里的独占目录：不碰真实 session-backups / Keystore。
    final Directory base = await getTemporaryDirectory();
    final Directory dir = Directory(
      '${base.path}${Platform.pathSeparator}dsh-android-rust-probe-'
      '${DateTime.now().microsecondsSinceEpoch}',
    );
    expect(dir.existsSync(), isFalse, reason: 'probe must use a fresh exclusive directory');
    await dir.create(recursive: true);

    final File cwdCatalog = File('${Directory.current.path}${Platform.pathSeparator}catalog.enc');
    final bool cwdCatalogExisted = cwdCatalog.existsSync();
    final List<int> key = List<int>.generate(32, (int i) => (i * 7 + 3) & 0xff);
    final List<int> wrongKey = List<int>.generate(32, (int i) => (i * 11 + 5) & 0xff);
    final List<int> catalogPlaintext = utf8.encode('{"dshgo":2,"probe":"android-rust-domains"}');
    const String blobId = '0123456789abcdef0123456789abcdef';

    try {
      // fresh 目录：catalog 缺文件是 data/failure 双 null，不是错误。
      final BackupReadOutput freshCatalog = await backupStoreReadCatalog(directory: dir.path, key: key);
      expect(freshCatalog.data == null, isTrue, reason: 'fresh catalog must have no data');
      expect(freshCatalog.failure, isNull, reason: 'fresh catalog must not report a failure');

      _expectWriteCommitted(
        await backupStoreWriteCatalog(directory: dir.path, key: key, plaintext: catalogPlaintext),
        'catalog-write',
      );
      final BackupReadOutput catalogRead = await backupStoreReadCatalog(directory: dir.path, key: key);
      expect(catalogRead.failure, isNull);
      expect(catalogRead.data != null, isTrue, reason: 'catalog read must return data');
      expect(listEquals(catalogRead.data!, catalogPlaintext), isTrue, reason: 'catalog roundtrip mismatch');

      final List<int> blobPlaintext = utf8.encode('probe snapshot payload');
      final File blobFile = File('${dir.path}${Platform.pathSeparator}$blobId.enc');
      _expectWriteCommitted(
        await backupStoreWriteBlob(directory: dir.path, key: key, id: blobId, plaintext: blobPlaintext),
        'blob-write-1',
      );
      final Uint8List nonce1 = await _readNonce(blobFile);

      // 同一正文再写一次：帧头 nonce[12] 必须换新，否则 GCM 复用。
      _expectWriteCommitted(
        await backupStoreWriteBlob(directory: dir.path, key: key, id: blobId, plaintext: blobPlaintext),
        'blob-write-2',
      );
      final Uint8List frame2 = await blobFile.readAsBytes();
      expect(frame2.length > 12 + 16, isTrue, reason: 'sealed frame too short');
      final Uint8List nonce2 = Uint8List.fromList(frame2.sublist(0, 12));
      expect(listEquals(nonce1, nonce2), isFalse, reason: 'nonce reuse across writes');

      final BackupReadOutput blobRead = await backupStoreReadBlob(directory: dir.path, key: key, id: blobId);
      expect(blobRead.failure, isNull);
      expect(blobRead.data != null, isTrue, reason: 'blob read must return data');
      expect(listEquals(blobRead.data!, blobPlaintext), isTrue, reason: 'blob roundtrip mismatch');

      // 错 key 与篡改都必须报 Authentication，不能退化成空数据或 notFound。
      final BackupReadOutput wrongKeyRead = await backupStoreReadBlob(directory: dir.path, key: wrongKey, id: blobId);
      expect(wrongKeyRead.data == null, isTrue, reason: 'wrong key must not yield data');
      _expectFailure(wrongKeyRead.failure, BackupStoreFailure.authentication, 'wrong-key-read');

      final Uint8List tampered = Uint8List.fromList(frame2);
      tampered[tampered.length - 1] ^= 0x01;
      await blobFile.writeAsBytes(tampered, flush: true);
      final BackupReadOutput tamperedRead = await backupStoreReadBlob(directory: dir.path, key: key, id: blobId);
      expect(tamperedRead.data == null, isTrue, reason: 'tampered frame must not yield data');
      _expectFailure(tamperedRead.failure, BackupStoreFailure.authentication, 'tampered-read');

      // delete：第一次 true，重复 false，且都不是 failure。
      final BackupDeleteOutput firstDelete = await backupStoreDeleteBlob(directory: dir.path, id: blobId);
      expect(firstDelete.deleted, isTrue);
      expect(firstDelete.failure, isNull);
      final BackupDeleteOutput secondDelete = await backupStoreDeleteBlob(directory: dir.path, id: blobId);
      expect(secondDelete.deleted, isFalse);
      expect(secondDelete.failure, isNull);

      // 缺目录：逐项验证合同，不把异常吞成成功。
      final String missingDir = '${dir.path}${Platform.pathSeparator}missing-subdir';
      _expectFailure(
        await backupStoreWriteCatalog(directory: missingDir, key: key, plaintext: catalogPlaintext),
        BackupStoreFailure.io,
        'missing-dir-catalog-write',
      );
      _expectFailure(
        await backupStoreWriteBlob(directory: missingDir, key: key, id: blobId, plaintext: blobPlaintext),
        BackupStoreFailure.io,
        'missing-dir-blob-write',
      );
      final BackupReadOutput missingCatalog = await backupStoreReadCatalog(directory: missingDir, key: key);
      expect(missingCatalog.data == null, isTrue);
      expect(missingCatalog.failure, isNull, reason: 'absent catalog is not an error');
      final BackupReadOutput missingBlob = await backupStoreReadBlob(directory: missingDir, key: key, id: blobId);
      expect(missingBlob.data == null, isTrue);
      _expectFailure(missingBlob.failure, BackupStoreFailure.notFound, 'missing-dir-blob-read');
      final BackupDeleteOutput missingDelete = await backupStoreDeleteBlob(directory: missingDir, id: blobId);
      expect(missingDelete.deleted, isFalse);
      expect(missingDelete.failure, isNull);

      // 空 directory：四个入口都必须是 io，且不能落到进程 cwd。
      _expectFailure(
        await backupStoreWriteCatalog(directory: '', key: key, plaintext: catalogPlaintext),
        BackupStoreFailure.io,
        'empty-dir-catalog-write',
      );
      _expectFailure(
        await backupStoreWriteBlob(directory: '', key: key, id: blobId, plaintext: blobPlaintext),
        BackupStoreFailure.io,
        'empty-dir-blob-write',
      );
      final BackupReadOutput emptyCatalogRead = await backupStoreReadCatalog(directory: '', key: key);
      expect(emptyCatalogRead.data == null, isTrue);
      _expectFailure(emptyCatalogRead.failure, BackupStoreFailure.io, 'empty-dir-catalog-read');
      final BackupReadOutput emptyBlobRead = await backupStoreReadBlob(directory: '', key: key, id: blobId);
      expect(emptyBlobRead.data == null, isTrue);
      _expectFailure(emptyBlobRead.failure, BackupStoreFailure.io, 'empty-dir-blob-read');
      final BackupDeleteOutput emptyDelete = await backupStoreDeleteBlob(directory: '', id: blobId);
      expect(emptyDelete.deleted, isFalse);
      _expectFailure(emptyDelete.failure, BackupStoreFailure.io, 'empty-dir-delete');
      expect(cwdCatalog.existsSync(), cwdCatalogExisted, reason: 'empty directory must not write into the process cwd');

      _pass('backup-store', detail: 'fresh=ok roundtrip=ok nonce=fresh auth=ok delete=idempotent bases=rejected');
    } finally {
      // 只删自己的独占目录；清理失败不覆盖阶段错误，只留一个稳定码。
      try {
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      } catch (_) {
        debugPrint('ANDROID_RUST_DOMAINS CLEANUP code=PROBE_DIR_DELETE_FAILED');
      }
    }
  });

  testWidgets('noise: a real Rust initiator talks to a pure-Dart IK responder', (WidgetTester tester) async {
    _requireAndroid();

    final List<int> prologue = remote.createNoisePrologue(_fixtureConnectionId, _fixtureHostId, _fixtureClientId);
    expect(
      listEquals(prologue, _b64url(_fixturePrologue)),
      isTrue,
      reason: 'createNoisePrologue must reproduce the golden fixture prologue',
    );

    final List<rust_noise.NoiseIkSession> sessions = <rust_noise.NoiseIkSession>[];

    // 纯 Dart responder：静态身份同样取 golden 向量；只有 Dart 侧能固定
    // ephemeral（测试注入），生产不开放确定性 ephemeral。
    final remote.NoiseIkSession responder = remote.NoiseIkSession(
      role: remote.NoiseRole.responder,
      localPrivateKey: _responderStaticPrivate,
      localPublicKey: _responderStaticPublic,
      remotePublicKey: _initiatorStaticPublic,
      prologue: prologue,
      ephemeralPrivateKey: _b64url(_responderEphemeralPrivate),
    );
    try {
      // 真实 Rust initiator：ephemeral key 由 libdsh_core 从 OS 熵生成。
      final rust_noise.NoiseIkSession initiator = rust_noise.NoiseIkSession.createInitiator(
        localPrivateKey: _b64url(_initiatorStaticPrivate),
        localPublicKey: _b64url(_initiatorStaticPublic),
        remotePublicKey: _b64url(_responderStaticPublic),
        prologue: prologue,
      );
      sessions.add(initiator);

      final List<int> clientInit = utf8.encode(_clientInitPayload);
      final Uint8List first = initiator.writeHandshake(payload: clientInit);
      expect(first.length, 96 + clientInit.length, reason: 'initiator frame is e+s+tag');
      expect(listEquals(responder.readHandshake(first), clientInit), isTrue);
      expect(responder.complete, isFalse, reason: 'one IK message is not a complete handshake');

      final List<int> hostAck = utf8.encode(_hostAckPayload);
      final Uint8List reply = responder.writeHandshake(hostAck);
      expect(reply.length, 48 + hostAck.length, reason: 'responder reply is e+tag');
      final rust_noise.HandshakeRead read = initiator.readHandshake(message: reply);
      expect(listEquals(read.payload, hostAck), isTrue, reason: 'initiator must read the responder payload');
      expect(responder.complete, isTrue);
      expect(initiator.isReady(), isTrue);

      // 握手后 counter 从 0 开始，两条 transport 之后必须同步。
      expect(initiator.sendCounter().toInt(), 0);
      expect(initiator.receiveCounter().toInt(), 0);

      final List<int> rustPlain = utf8.encode('android-rust-probe-1');
      final Uint8List fromRust = initiator.encrypt(plaintext: rustPlain);
      expect(listEquals(responder.decrypt(fromRust), rustPlain), isTrue);
      expect(initiator.sendCounter().toInt(), 1);
      expect(responder.receivingCounter, 1);

      final List<int> dartPlain = utf8.encode('android-dart-probe-1');
      final Uint8List fromDart = responder.encrypt(dartPlain);
      expect(listEquals(initiator.decrypt(ciphertext: fromDart), dartPlain), isTrue);
      expect(responder.sendingCounter, 1);
      expect(initiator.receiveCounter().toInt(), 1);

      // 篡改 transport：Rust 必须报 Authentication，而且会话进入终态。
      final Uint8List forged = Uint8List.fromList(responder.encrypt(utf8.encode('tamper-target')));
      forged[forged.length - 1] ^= 0x01;
      NoiseIkError? openError;
      try {
        initiator.decrypt(ciphertext: forged);
      } on NoiseIkError catch (error) {
        openError = error;
      }
      expect(
        openError == NoiseIkError.authentication,
        isTrue,
        reason: 'tampered transport must fail Authentication, not a pin/identity error',
      );
      expect(initiator.isClosed(), isTrue, reason: 'a transport failure must be terminal');

      NoiseIkError? readyAfterFailure;
      try {
        initiator.isReady();
      } on NoiseIkError catch (error) {
        readyAfterFailure = error;
      }
      expect(readyAfterFailure == NoiseIkError.destroyed, isTrue);

      // close 幂等：另一个未握手的真实 initiator 关两次仍是 closed。
      final rust_noise.NoiseIkSession idle = rust_noise.NoiseIkSession.createInitiator(
        localPrivateKey: _b64url(_initiatorStaticPrivate),
        localPublicKey: _b64url(_initiatorStaticPublic),
        remotePublicKey: _b64url(_responderStaticPublic),
        prologue: prologue,
      );
      sessions.add(idle);
      idle.close();
      idle.close();
      expect(idle.isClosed(), isTrue);
      NoiseIkError? idleReady;
      try {
        idle.isReady();
      } on NoiseIkError catch (error) {
        idleReady = error;
      }
      expect(idleReady == NoiseIkError.destroyed, isTrue);

      // ephemeral 必须来自 OS 熵：同静态身份、同 prologue 建两个 initiator，
      // 各自的首帧前 32 字节（e）不能相同，否则说明 Rust 侧用了固定/可预测的 ephemeral。
      final rust_noise.NoiseIkSession ephA = rust_noise.NoiseIkSession.createInitiator(
        localPrivateKey: _b64url(_initiatorStaticPrivate),
        localPublicKey: _b64url(_initiatorStaticPublic),
        remotePublicKey: _b64url(_responderStaticPublic),
        prologue: prologue,
      );
      sessions.add(ephA);
      final rust_noise.NoiseIkSession ephB = rust_noise.NoiseIkSession.createInitiator(
        localPrivateKey: _b64url(_initiatorStaticPrivate),
        localPublicKey: _b64url(_initiatorStaticPublic),
        remotePublicKey: _b64url(_responderStaticPublic),
        prologue: prologue,
      );
      sessions.add(ephB);
      final Uint8List frameA = ephA.writeHandshake(payload: const <int>[]);
      final Uint8List frameB = ephB.writeHandshake(payload: const <int>[]);
      expect(frameA.length, 96, reason: 'a bare initiator frame is e+s+tag');
      expect(frameB.length, 96, reason: 'a bare initiator frame is e+s+tag');
      expect(
        listEquals(frameA.sublist(0, 32), frameB.sublist(0, 32)),
        isFalse,
        reason: 'each session must draw a fresh ephemeral key from OS entropy',
      );

      _pass(
        'noise-ik',
        detail: 'handshake=ok transport=bidirectional counters=ok tamper=destroyed ephemeral=fresh',
      );
    } finally {
      for (final rust_noise.NoiseIkSession session in sessions) {
        try {
          if (!session.isClosed()) {
            session.close();
          }
        } catch (_) {
          debugPrint('ANDROID_RUST_DOMAINS CLEANUP code=NOISE_CLOSE_FAILED');
        }
      }
      try {
        responder.destroy();
      } catch (_) {
        debugPrint('ANDROID_RUST_DOMAINS CLEANUP code=NOISE_DESTROY_FAILED');
      }
    }
  });

  // 6) 生产 adapter：默认构造（不注入任何 encode/decode）就是生成的原生调用。
  testWidgets('prod share adapter: the default RustShareCodec is the core, trims first and holds the real limits', (
    WidgetTester tester,
  ) async {
    _requireAndroid();
    expect(RustCoreBootstrap.instance.nativeAvailable, isTrue, reason: 'the default adapter must pick the core on Android');

    final RustShareCodec codec = RustShareCodec();
    final List<int> body = utf8.encode(_shareBody);
    final String fromAdapter = await codec.encodeBody(body);
    final String fromGenerated = await shareCodeEncode(body: body);
    expect(fromAdapter == fromGenerated, isTrue, reason: 'default encodeBody must be the generated native encode');
    expect(listEquals(await codec.decodeBody(fromAdapter), body), isTrue);
    expect(listEquals(await codec.decodeBody(encodeShareBytes(body)), body), isTrue, reason: 'default decodeBody must read a Dart code');

    // 生产适配器先 trim 再交给核心；生成入口本身不 trim。
    final String padded = '  \n$fromAdapter\t ';
    expect(listEquals(await codec.decodeBody(padded), body), isTrue, reason: 'decodeBody must hand the core a trimmed code');
    final ShareDecodeOutput rawPadded = await shareCodeDecode(code: padded, conversation: false);
    expect(rawPadded.body == null, isTrue, reason: 'the generated entry must not trim');
    expect(rawPadded.error, 'not base64url', reason: 'untrimmed padding reaches the data half and must be rejected');
    // UTF-16 代码单元计数：非 BMP 字符按 2 个单元，虽码点数在上限内也拒绝。
    final String wide = '😀' * (maxShareCodeChars ~/ 2 + 1);
    expect(wide.length > maxShareCodeChars, isTrue);
    expect(wide.runes.length <= maxShareCodeChars, isTrue);
    final ShareDecodeOutput wideNative = await shareCodeDecode(code: wide, conversation: false);
    expect(wideNative.body == null, isTrue);
    expect(wideNative.error, 'empty or too long');
    expect(_dartShareReason(wide), 'empty or too long');

    // share 正文上界：恰好 1 MiB 通过，多 1 字节 body too large，Rust 与 Dart 同口径。
    // 用 Uint8List 而不是 List<int>.filled，避免 8 字节/元素的整数表把内存放大。
    final Uint8List atLimit = Uint8List(maxShareBodyBytes)..fillRange(0, maxShareBodyBytes, 0x61);
    final String atLimitCode = await shareCodeEncode(body: atLimit);
    final ShareDecodeOutput atLimitNative = await shareCodeDecode(code: atLimitCode, conversation: false);
    expect(atLimitNative.error, isNull);
    expect(atLimitNative.body!.length == maxShareBodyBytes, isTrue);
    expect(_dartShareReason(atLimitCode), 'none');
    final Uint8List overShare = Uint8List(maxShareBodyBytes + 1)..fillRange(0, maxShareBodyBytes + 1, 0x61);
    final String overShareCode = await shareCodeEncode(body: overShare);
    expect((await shareCodeDecode(code: overShareCode, conversation: false)).error, 'body too large');
    expect(_dartShareReason(overShareCode), 'body too large');

    // conversation 正文上界：恰好 16 MiB 通过，多 1 字节拒绝；Dart 同限额同口径。
    final Uint8List convAtLimitBytes = Uint8List(maxConversationBodyBytes)
      ..fillRange(0, maxConversationBodyBytes, 0x61);
    final String convAtLimitCode = encodeShareBytes(convAtLimitBytes);
    final ShareDecodeOutput convAtLimit = await shareCodeDecode(code: convAtLimitCode, conversation: true);
    expect(convAtLimit.error, isNull);
    expect(convAtLimit.body!.length == maxConversationBodyBytes, isTrue);
    expect(
      decodeShareBody(convAtLimitCode, maxBytes: maxConversationBodyBytes, maxChars: maxConversationCodeChars).length ==
          maxConversationBodyBytes,
      isTrue,
    );
    final Uint8List convOverBytes = Uint8List(maxConversationBodyBytes + 1)
      ..fillRange(0, maxConversationBodyBytes + 1, 0x61);
    final String convOverCode = encodeShareBytes(convOverBytes);
    expect((await shareCodeDecode(code: convOverCode, conversation: true)).error, 'body too large');
    expect(
      _dartConversationReason(convOverCode),
      'body too large',
      reason: 'the Dart conversation limit must refuse the same +1 body',
    );

    // conversation code 字符上界：恰好 6 Mi 字符通过长度门（随后因无点失败），多 1 拒绝。
    final String convChars = 'a' * maxConversationCodeChars;
    expect((await shareCodeDecode(code: convChars, conversation: true)).error, 'no checksum');
    expect(_dartConversationReason(convChars), 'no checksum');
    final String convCharsOver = 'a' * (maxConversationCodeChars + 1);
    expect((await shareCodeDecode(code: convCharsOver, conversation: true)).error, 'empty or too long');
    expect(_dartConversationReason(convCharsOver), 'empty or too long');

    _pass('prod-share-adapter', detail: 'native=default trim=adapter utf16=ok share=1MiB conversation=16MiB chars=6Mi');
  });

  // 7) 生产 hosted adapter：默认真原生，认证先于 64 MiB 解压上限。
  testWidgets('prod hosted adapter: the default RustHostedCrypto is the core and caps after authentication', (
    WidgetTester tester,
  ) async {
    _requireAndroid();
    final RustHostedCrypto crypto = RustHostedCrypto();
    expect(crypto.nativeAvailable, isTrue, reason: 'the default crypto adapter must pick the core on Android');

    final Uint8List key = _b64url(_webcryptoShortKey);
    final List<int> vectorText = utf8.encode(_webcryptoShortText);
    expect(
      listEquals(await crypto.open(_b64(_webcryptoShortBlob), key), vectorText),
      isTrue,
      reason: 'the default open must be the native core and match the Dart reader',
    );

    final Uint8List file = Uint8List.fromList(utf8.encode('prod hosted adapter 探针 🐋'));
    final Uint8List sealed = await crypto.seal(file, key);
    expect(listEquals(sealed.sublist(0, 4), hostedMagic), isTrue, reason: 'the native seal must emit DSG1');
    expect(listEquals(openHosted(sealed, key), file), isTrue, reason: 'Dart must open a default-adapter sealed blob');
    expect(listEquals(await crypto.open(sealHosted(file, key), key), file), isTrue, reason: 'the core must open a Dart-sealed blob');

    // 认证有效但解压出 max+1 字节的 DSG1：小 blob、真实超限。
    final Uint8List bombGzip = _gzipStreamedZeros(hostedMaxPlainBytes + 1);
    final Uint8List bomb = sealHostedRaw(bombGzip, key, Uint8List(hostedIvLength));
    expect(bomb.length < 1024 * 1024, isTrue, reason: 'the cap probe must stay a small sealed blob');

    // 证明这条报文本身是「认证通过、解压恰好 max+1」的，而不是靠 Format 蒙对：
    // 用 Dart 认证同一 blob 并流式数解压字节，不在内存里留 64 MiB 明文。
    final Uint8List packed = openHostedRaw(bomb, key);
    expect(listEquals(packed, bombGzip), isTrue, reason: 'the right key must authenticate the bomb');
    expect(_gunzipCount(packed), hostedMaxPlainBytes + 1, reason: 'the bomb must decompress to exactly max+1 bytes');

    // 错 key 先撞认证：证明认证优先于解压上限，而不是拿认证失败冒充上限通过。
    final Uint8List wrongKey = Uint8List.fromList(List<int>.generate(32, (int i) => (i * 13 + 7) & 0xff));
    Object? authError;
    try {
      await crypto.open(bomb, wrongKey);
    } on HostedFormatException catch (error) {
      authError = error;
    }
    expect(authError is HostedFormatException && authError.reason == 'key', isTrue, reason: 'wrong key must be authentication');

    Object? capError;
    try {
      await crypto.open(bomb, key);
    } on HostedFormatException catch (error) {
      capError = error;
    }
    expect(capError is HostedFormatException, isTrue, reason: 'an authenticated over-cap blob must fail');
    expect((capError as HostedFormatException).reason, 'format', reason: 'the native cap maps to format, not authentication');

    _pass('prod-hosted-adapter', detail: 'native=default vector=ok roundtrip=ok auth-first=ok cap=format');
  });

  // 8) 生产 backup 业务：SessionBackupStore.open(backend: RustBackupBackend.new) 的 fresh/add/delete。
  testWidgets('prod backup business: SessionBackupStore over the Rust backend does fresh/add/delete', (
    WidgetTester tester,
  ) async {
    _requireAndroid();
    final Directory base = await getTemporaryDirectory();
    final Directory dir = Directory(
      '${base.path}${Platform.pathSeparator}dsh-android-rust-prod-backup-${DateTime.now().microsecondsSinceEpoch}',
    );
    expect(dir.existsSync(), isFalse, reason: 'the probe must use a fresh exclusive directory');
    final MemorySecretStore secrets = MemorySecretStore();
    final Uint8List marker = Uint8List.fromList(utf8.encode('PLAINTEXT-MARKER-should-not-leak'));
    const String title = 'TITLE-should-not-leak';
    final String digest = sha256.convert(marker).toString();
    final remote.SessionTransferData data = remote.SessionTransferData(
      gzipBytes: marker,
      totalBytes: marker.length,
      sha256: digest,
    );
    const String id = '0123456789abcdef0123456789abcdef';
    final SessionBackup entry = SessionBackup(
      id: id,
      source: const BackupPeer(server: 's', hostId: 'h', hostName: 'Host', fingerprint: 'fp', deviceId: 'd'),
      workspaceId: 'w',
      sessionId: 's1',
      title: title,
      throughSeq: 1,
      createdAt: DateTime.utc(2026, 1, 2, 3, 4, 5),
      totalBytes: marker.length,
      sha256: digest,
    );
    final File blobFile = File('${dir.path}${Platform.pathSeparator}$id.enc');
    final File catalogFile = File('${dir.path}${Platform.pathSeparator}catalog.enc');

    try {
      final SessionBackupStore store = await SessionBackupStore.open(dir, secrets, backend: RustBackupBackend.new);
      expect(store.backups.isEmpty, isTrue, reason: 'a fresh store must start empty');
      expect(catalogFile.existsSync(), isFalse, reason: 'a fresh store must not create a catalog');
      // 密钥来自 SecretStore（不是临时新建的旁路 key），并且是真实的 32 字节 AES key。
      final String? storedKey = secrets.values['session_backup.v1.key'];
      expect(storedKey != null, isTrue, reason: 'open must persist the generated key in the SecretStore');
      expect(base64.decode(storedKey!).length, 32, reason: 'the persisted key must be a 32-byte AES-256 key');

      // add：blob 先发布，catalog 后发布；两者都经真实 Rust 加密文件层。
      await store.add(entry, data);
      expect(store.backups.length == 1 && store.backups.first.id == id, isTrue);
      expect(blobFile.existsSync(), isTrue, reason: 'add must publish the blob through the core');
      expect(catalogFile.existsSync(), isTrue, reason: 'add must publish the catalog after the blob');

      // 真实加密落盘：正文标记与标题都不以明文出现；blob 帧长 = 12 nonce + 明文 + 16 tag。
      final Uint8List blobOnDisk = await blobFile.readAsBytes();
      final Uint8List catalogOnDisk = await catalogFile.readAsBytes();
      expect(blobOnDisk.length == 12 + marker.length + 16, isTrue, reason: 'the blob must be one sealed frame');
      expect(_contains(blobOnDisk, marker), isFalse, reason: 'the blob must be encrypted at rest');
      expect(_contains(catalogOnDisk, utf8.encode(title)), isFalse, reason: 'the catalog must be encrypted at rest');

      // 只用同一 SecretKey 重新打开：catalog→blob 必须互相指向真实业务数据。
      final SessionBackupStore reopened = await SessionBackupStore.open(dir, secrets, backend: RustBackupBackend.new);
      expect(reopened.backups.length == 1 && reopened.backups.first.id == id, isTrue, reason: 'the catalog must survive a reopen');
      final remote.SessionTransferData readBack = await reopened.read(reopened.backups.first);
      expect(listEquals(readBack.gzipBytes, marker), isTrue, reason: 'the blob must decrypt to the added bytes');

      // delete：catalog 先去引用，blob 后删除。
      await reopened.delete(reopened.backups.first);
      expect(reopened.backups.isEmpty, isTrue);
      expect(blobFile.existsSync(), isFalse, reason: 'delete must remove the blob file');
      final SessionBackupStore afterDelete = await SessionBackupStore.open(dir, secrets, backend: RustBackupBackend.new);
      expect(afterDelete.backups.isEmpty, isTrue, reason: 'the catalog must no longer reference the deleted blob');

      _pass('prod-backup-business', detail: 'fresh=empty add=blob+catalog delete=catalog+blob rest=encrypted');
    } finally {
      try {
        if (await dir.exists()) await dir.delete(recursive: true);
      } catch (_) {
        debugPrint('ANDROID_RUST_DOMAINS CLEANUP code=PROBE_DIR_DELETE_FAILED');
      }
    }
  });

  // 9) 生产 secure channel：真实 Rust Noise factory 经 SecureChannel.establish 与 Dart responder 互通。
  testWidgets('prod secure channel: SecureChannel.establish drives the Rust Noise factory', (WidgetTester tester) async {
    _requireAndroid();
    expect(RustCoreBootstrap.instance.nativeAvailable, isTrue);

    final List<int> prologue = remote.createNoisePrologue(_fixtureConnectionId, _fixtureHostId, _fixtureClientId);
    final remote.NoiseIkSession responder = remote.NoiseIkSession(
      role: remote.NoiseRole.responder,
      localPrivateKey: _responderStaticPrivate,
      localPublicKey: _responderStaticPublic,
      remotePublicKey: _initiatorStaticPublic,
      prologue: prologue,
      ephemeralPrivateKey: _b64url(_responderEphemeralPrivate),
    );
    final _LoopbackTransport transport = _LoopbackTransport(responder);
    remote.SecureChannel? channel;
    try {
      channel = await remote.SecureChannel.establish(
        transport: transport,
        clientDeviceId: _fixtureClientId,
        clientPrivateKey: _initiatorStaticPrivate,
        clientPublicKey: _initiatorStaticPublic,
        hostDeviceId: _fixtureHostId,
        hostIdentityKey: _responderStaticPublic,
        noiseFactory: RustNoiseSessionFactory(),
      );
      expect(channel.isClosed, isFalse);
      expect(responder.complete, isTrue, reason: 'the Dart responder must have completed the IK handshake');

      final List<Uint8List> inbox = <Uint8List>[];
      channel.listen(onMessage: inbox.add, onClosed: (remote.SecureChannelClosed reason) {});
      final Uint8List fromClient = Uint8List.fromList(utf8.encode('secure-channel-from-client'));
      await channel.send(fromClient);
      expect(
        transport.received.length == 1 && listEquals(transport.received.first, fromClient),
        isTrue,
        reason: 'the responder must decrypt the client message',
      );
      expect(transport.counters.single == 0, isTrue, reason: 'the first transport frame must use Noise counter 0');

      final Uint8List fromHost = Uint8List.fromList(utf8.encode('secure-channel-from-host'));
      transport.deliverToClient(fromHost);
      expect(
        inbox.length == 1 && listEquals(inbox.first, fromHost),
        isTrue,
        reason: 'the client must decrypt the responder message',
      );

      await channel.close();
      expect(channel.isClosed, isTrue);
      expect(transport.closed, isTrue, reason: 'closing the channel must close the transport it owns');
      _pass('prod-secure-channel', detail: 'handshake=ok client->host=ok host->client=ok close=ok');
    } finally {
      try {
        await channel?.close();
      } catch (_) {
        debugPrint('ANDROID_RUST_DOMAINS CLEANUP code=SECURE_CHANNEL_CLOSE_FAILED');
      }
      try {
        responder.destroy();
      } catch (_) {
        debugPrint('ANDROID_RUST_DOMAINS CLEANUP code=NOISE_DESTROY_FAILED');
      }
    }
  });
}

/// 打开真实共享库；失败用稳定错误码报告（不打印 dlopen 的路径细节）。
ffi.DynamicLibrary _openCoreLibrary() {
  try {
    return ffi.DynamicLibrary.open('libdsh_core.so');
  } catch (_) {
    fail('ANDROID_RUST_DOMAINS FAIL link code=LIBDSH_CORE_DLOPEN_FAILED');
  }
}

/// 只有真实 Android 才允许跑；其他平台直接失败，避免 skip 被当成通过。
void _requireAndroid() {
  if (Platform.operatingSystem != 'android') {
    fail(
      'android_rust_domains runs only on a real Android device; '
      'Platform.operatingSystem=${Platform.operatingSystem}',
    );
  }
}

/// base64url（无 padding）解码；用于 fixture 的 key 与 Noise 身份。
Uint8List _b64url(String text) {
  final String padded = text.padRight(text.length + ((-text.length) % 4), '=');
  return base64Url.decode(padded);
}

/// base64 standard 解码；用于 fixture 的 iv / blob。
Uint8List _b64(String text) {
  final String padded = text.padRight(text.length + ((-text.length) % 4), '=');
  return base64.decode(padded);
}

String _dataPart(String code) => code.substring(0, code.lastIndexOf('.'));

String _checksumOf(String code) => code.substring(code.lastIndexOf('.') + 1);

/// Dart 侧分享码解码的 reason；成功时返回 'none'。
String _dartShareReason(String code) {
  try {
    decodeShareBody(code);
    return 'none';
  } on ShareDecodeException catch (error) {
    return error.reason;
  }
}

/// Dart 侧对话（conversation）分享码的 reason；成功时返回 'none'。
String _dartConversationReason(String code) {
  try {
    decodeShareJson(code, large: true);
    return 'none';
  } on ShareDecodeException catch (error) {
    return error.reason;
  }
}

/// Dart 侧 DSG1 打开失败的 reason；成功时返回 'none'。
String _hostedFormatReason(Uint8List Function() open) {
  try {
    open();
    return 'none';
  } on HostedFormatException catch (error) {
    return error.reason;
  }
}

/// 读取密文帧头 12 字节 nonce；不打印任何字节内容。
Future<Uint8List> _readNonce(File file) async {
  final Uint8List frame = await file.readAsBytes();
  if (frame.length < 12 + 16) {
    fail('ANDROID_RUST_DOMAINS FAIL sealed-frame code=FRAME_TOO_SHORT bytes=${frame.length}');
  }
  return Uint8List.fromList(frame.sublist(0, 12));
}

/// 写入成功只接受 null；PublishedDurabilityUnknown 表示「已发布但持久化未确认」，
/// 既不能当成功，也不能当没写（本探针不做故障注入，只做真实返回值的判定）。
void _expectWriteCommitted(BackupStoreFailure? failure, String stage) {
  if (failure == BackupStoreFailure.publishedDurabilityUnknown) {
    fail('ANDROID_RUST_DOMAINS FAIL $stage code=PUBLISHED_DURABILITY_UNKNOWN');
  }
  if (failure != null) {
    fail('ANDROID_RUST_DOMAINS FAIL $stage code=${failure.name}');
  }
}

/// 失败必须是精确的变体；用稳定错误码报告，不 dump 其它内容。
void _expectFailure(BackupStoreFailure? actual, BackupStoreFailure expected, String stage) {
  if (actual != expected) {
    fail(
      'ANDROID_RUST_DOMAINS FAIL $stage code=${actual?.name ?? 'none'} '
      'expected=${expected.name}',
    );
  }
}

void _pass(String stage, {String? detail}) {
  debugPrint('ANDROID_RUST_DOMAINS PASS $stage${detail == null ? '' : ' $detail'}');
}

/// gzip 的 [total] 个零字节，按 64 KiB 重复 chunk 流式压缩：小 blob、大解压，
/// 不把 64 MiB 明文一次性铺在内存里，也不把它经 Dart→FFI 复制。
Uint8List _gzipStreamedZeros(int total) {
  final BytesBuilder out = BytesBuilder(copy: false);
  final ByteConversionSink sink = ByteConversionSink.withCallback((List<int> chunk) => out.add(chunk));
  final encoder = GZipCodec().encoder.startChunkedConversion(sink);
  final Uint8List chunk = Uint8List(64 * 1024);
  var written = 0;
  while (written < total) {
    final int remaining = total - written;
    final int n = remaining < chunk.length ? remaining : chunk.length;
    encoder.add(n == chunk.length ? chunk : Uint8List.sublistView(chunk, 0, n));
    written += n;
  }
  encoder.close();
  return out.takeBytes();
}

/// 流式解压 [packed] 只数总字节，不保留明文（避免为了验证上限把 64 MiB 铺在内存里）。
int _gunzipCount(Uint8List packed) {
  final _CountingSink counter = _CountingSink();
  final inflate = GZipCodec().decoder.startChunkedConversion(counter);
  const int step = 64 * 1024;
  for (var at = 0; at < packed.length; at += step) {
    final int end = at + step < packed.length ? at + step : packed.length;
    inflate.add(Uint8List.sublistView(packed, at, end));
  }
  inflate.close();
  return counter.total;
}

class _CountingSink implements Sink<List<int>> {
  int total = 0;

  @override
  void add(List<int> data) => total += data.length;

  @override
  void close() {}
}

/// [needle] 是否作为连续子串出现在 [haystack] 里（只在磁盘密文上找明文标记）。
bool _contains(List<int> haystack, List<int> needle) {
  if (needle.isEmpty) return true;
  if (haystack.length < needle.length) return false;
  for (var i = 0; i <= haystack.length - needle.length; i++) {
    if (haystack[i] != needle[0]) continue;
    var match = true;
    for (var j = 1; j < needle.length; j++) {
      if (haystack[i + j] != needle[j]) {
        match = false;
        break;
      }
    }
    if (match) return true;
  }
  return false;
}

/// 本地回环载体：模拟对端 Host 的传输层。握手走真实 Dart responder；数据面把
/// 客户端密文交给 responder 解密，把 responder 的密文回灌给客户端。
class _LoopbackTransport implements remote.SecureHandshakeTransport {
  _LoopbackTransport(this.responder);

  final remote.NoiseIkSession responder;

  final List<Uint8List> received = <Uint8List>[];
  final List<int> counters = <int>[];
  bool closed = false;

  remote.TransportDataHandler? _onData;
  remote.TransportHandshakeHandler? _onHandshake;

  @override
  remote.RemoteTransportMode get mode => remote.RemoteTransportMode.relay;

  @override
  final remote.RemoteConnectionInfo info = const remote.RemoteConnectionInfo(
    connectionId: _fixtureConnectionId,
    localDeviceId: _fixtureClientId,
    remoteDeviceId: _fixtureHostId,
  );

  @override
  void listen({
    required remote.TransportDataHandler onData,
    required remote.TransportHandshakeHandler onHandshake,
    required remote.TransportClosedHandler onClosed,
  }) {
    _onData = onData;
    _onHandshake = onHandshake;
  }

  @override
  Future<void> sendHandshake(int step, Uint8List data) async {
    if (step != 1 || closed) return;
    final Uint8List payload = responder.readHandshake(data);
    final Uint8List reply = responder.writeHandshake(payload);
    _onHandshake?.call(2, reply);
  }

  @override
  Future<void> send(Uint8List ciphertext, {required int counter}) async {
    counters.add(counter);
    received.add(responder.decrypt(ciphertext));
  }

  /// 让 responder 加密一条消息，按它自己的发送 nonce 作为 counter 回灌给客户端。
  void deliverToClient(Uint8List message) {
    if (closed) return;
    final int counter = responder.sendingCounter;
    final Uint8List frame = responder.encrypt(message);
    _onData?.call(frame, counter);
  }

  @override
  Future<void> close() async {
    closed = true;
  }
}
