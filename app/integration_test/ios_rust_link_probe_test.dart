// iOS Rust 链路探针：证明 iOS 上静态链接进 Runner 的 dsh_core 能被真实调用。
//
// 运行（需要已连接的 iOS 设备；模拟器也可以，只要有构建产物）：
//   cd app && flutter test integration_test/ios_rust_link_probe_test.dart -d <device-id>
//
// 本文件只在真实的 `Platform.isIOS` 上运行；其他平台会让测试失败而不是跳过，
// 因为「链路探针被跳过」会被误读成通过。Windows 上不编译、不运行本文件。
//
// 覆盖三件事，全部走真实的生成接口与真实文件系统：
// 1. `RustCoreBootstrap(nativeAvailable: () => true)` 的默认初始化路径
//    （ExternalLibrary.process）能加载 dsh_core；FRB 导出符号存在；
//    coreVersion/echo 与 Rust 侧一致。
// 2. 加密备份层：fresh catalog、roundtrip、每次写入不同的 nonce、
//    错 key/篡改的 Authentication、delete 幂等、缺目录/空目录的稳定失败。
// 3. Noise 握手：两个独立 initiator 的首帧来自真实 OS 熵（getrandom 0.4）。
//
// 日志只打印阶段 PASS、稳定错误码、版本与 content hash；不打印 key、
// plaintext、ciphertext 或测试目录路径。断言尽量用布尔比较，避免 matcher
// 把字节数组整体 dump 到日志。

// RustLib.instance 在生成代码里标了 @internal，测试要与生产同一个入口。
// ignore_for_file: invalid_use_of_internal_member

import 'dart:convert' show utf8;
import 'dart:ffi' as ffi;
import 'dart:io' show Directory, File, Platform;
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart' show SimpleKeyPair, SimplePublicKey;
import 'package:cryptography/dart.dart' show DartX25519;
import 'package:dsh_app/rust_core/rust_core_bootstrap.dart';
import 'package:dsh_app/src/rust/api/backup_store_api.dart';
import 'package:dsh_app/src/rust/api/core_api.dart' as core;
import 'package:dsh_app/src/rust/api/noise_ik_api.dart';
import 'package:dsh_app/src/rust/frb_generated.dart' show RustLib;
import 'package:flutter/foundation.dart' show debugPrint, listEquals;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';

/// dsh_core 的版本，来自 app/rust/Cargo.toml 的 `[package] version`；
/// `core_version()` 在编译期把 `CARGO_PKG_VERSION` 嵌进二进制。
const String _expectedCoreVersion = '0.1.0';

/// 生成代码在 app/lib/src/rust/frb_generated.dart 声明的 codegen 版本。
const String _expectedCodegenVersion = '2.13.0';

/// content hash 不在探针里写死常量：它随 flutter_rust_bridge codegen 变化，
/// 硬编码一个旧值会让真实构建失败，也会掩盖 Dart/Rust 不同源的问题。这里只
/// 读当前生成的 Dart 值（frb_generated.dart:78），运行时再与 Rust 二进制导出
/// 的 `frb_get_rust_content_hash()` 比对；两者必须同源。
int get _generatedContentHash => RustLib.instance.rustContentHash;

/// 由 flutter_rust_bridge 2.13.0 自己导出、`DynamicLibrary.process()` 应能
/// 查到的 C ABI 符号（见 frb 包 multi_package.dart 的 lookup 名）。
/// 只检查是否存在，不打印地址。
const List<String> _requiredFrbExports = <String>[
  'store_dart_post_cobject',
  'frb_init_frb_dart_api_dl',
  'frb_get_rust_content_hash',
  'frb_pde_ffi_dispatcher_primary',
  'frb_pde_ffi_dispatcher_sync',
];

const String _sampleEcho = '中文 🐋 e\u0301 ǅ ᚠ \u{1F600} 👨‍👩‍👧‍👦';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  // 真实初始化路径：不注入 init，nativeAvailable 强制为 true，于是
  // ensureInitialized() 会走 RustLib.init(externalLibrary: ExternalLibrary.process(...))。
  final RustCoreBootstrap bootstrap = RustCoreBootstrap(nativeAvailable: () => true);

  setUpAll(() async {
    _requireIos();
    await bootstrap.ensureInitialized();
  });

  testWidgets('bootstrap loads dsh_core and exposes the FRB exports', (_) async {
    _requireIos();

    expect(
      RustLib.instance.initialized,
      isTrue,
      reason: 'RustCoreBootstrap.ensureInitialized() must leave RustLib initialized',
    );
    expect(RustLib.instance.codegenVersion, _expectedCodegenVersion);
    // 不比对硬编码常量：Dart 生成值就是本轮构建的真实签名。
    final int dartContentHash = _generatedContentHash;

    final ffi.DynamicLibrary process = ffi.DynamicLibrary.process();
    for (final String symbol in _requiredFrbExports) {
      expect(process.providesSymbol(symbol), isTrue, reason: 'missing FRB export: $symbol');
    }
    // Dart 生成常量与 Rust 二进制必须同源；FRB 初始化也会做同样的校验。
    final int rustContentHash = process.lookupFunction<ffi.Int32 Function(), int Function()>(
      'frb_get_rust_content_hash',
    )();
    expect(
      rustContentHash,
      dartContentHash,
      reason: 'Rust frb_get_rust_content_hash() != generated Dart rustContentHash',
    );

    expect(core.coreVersion(), _expectedCoreVersion);
    expect(core.echo(text: _sampleEcho), _sampleEcho);
    expect(core.echo(text: ''), '');

    _pass(
      'link',
      detail:
          'core=$_expectedCoreVersion codegen=$_expectedCodegenVersion '
          'contentHash=$dartContentHash',
    );
  });

  testWidgets('backup store encrypts, authenticates and rejects bad bases', (_) async {
    _requireIos();

    final Directory tempRoot = await getTemporaryDirectory();
    final String tag = '${DateTime.now().microsecondsSinceEpoch}';
    final Directory dir = Directory(
      '${tempRoot.path}${Platform.pathSeparator}dsh-ios-rust-probe-$tag',
    );
    // 独占：拿到的目录名必须是新的，否则测试之间可能互相清理。
    expect(await dir.exists(), isFalse, reason: 'probe directory collision');
    await dir.create();

    final File cwdCatalog = File(
      '${Directory.current.path}${Platform.pathSeparator}catalog.enc',
    );
    final bool cwdCatalogExisted = cwdCatalog.existsSync();
    try {
      final List<int> key = List<int>.generate(32, (int i) => (i * 7 + 3) & 0xff);
      final List<int> wrongKey = List<int>.generate(32, (int i) => (i * 11 + 5) & 0xff);
      expect(listEquals(key, wrongKey), isFalse);

      // 新目录：catalog 缺失是 data/failure 双 null，不是错误。
      // data 一律用布尔比较：matcher 失败时只打印 bool，不会把字节数组 dump 进日志。
      final BackupReadOutput fresh = await backupStoreReadCatalog(directory: dir.path, key: key);
      expect(fresh.data == null, isTrue, reason: 'fresh catalog must have no data');
      expect(fresh.failure, isNull);

      // 非空 plaintext 的写入会走 getrandom 0.2 的 nonce 生成路径。
      final List<int> catalogPlaintext = utf8.encode('{"probe":1,"entries":[]}');
      _expectWriteCommitted(
        await backupStoreWriteCatalog(directory: dir.path, key: key, plaintext: catalogPlaintext),
        'catalog-write',
      );
      final BackupReadOutput catalogRead = await backupStoreReadCatalog(directory: dir.path, key: key);
      expect(catalogRead.failure, isNull);
      expect(catalogRead.data != null, isTrue, reason: 'catalog read must return data');
      expect(
        listEquals(catalogRead.data!, catalogPlaintext),
        isTrue,
        reason: 'catalog roundtrip mismatch',
      );

      const String blobId = '0123456789abcdef0123456789abcdef';
      final List<int> blobPlaintext = utf8.encode('probe snapshot payload');
      final File blobFile = File(
        '${dir.path}${Platform.pathSeparator}$blobId.enc',
      );

      _expectWriteCommitted(
        await backupStoreWriteBlob(
          directory: dir.path,
          key: key,
          id: blobId,
          plaintext: blobPlaintext,
        ),
        'blob-write-1',
      );
      final Uint8List nonce1 = await _readNonce(blobFile);

      // 同一 plaintext 再写一次：线格式是 nonce[12] || ciphertext || tag[16]，
      // 每次写入必须换新 nonce，所以密文头 12 字节必须不同。
      _expectWriteCommitted(
        await backupStoreWriteBlob(
          directory: dir.path,
          key: key,
          id: blobId,
          plaintext: blobPlaintext,
        ),
        'blob-write-2',
      );
      final Uint8List frame2 = await blobFile.readAsBytes();
      expect(frame2.length > 12 + 16, isTrue, reason: 'sealed frame too short');
      final Uint8List nonce2 = Uint8List.fromList(frame2.sublist(0, 12));
      expect(listEquals(nonce1, nonce2), isFalse, reason: 'nonce reuse across writes');

      final BackupReadOutput blobRead = await backupStoreReadBlob(
        directory: dir.path,
        key: key,
        id: blobId,
      );
      expect(blobRead.failure, isNull);
      expect(blobRead.data != null, isTrue, reason: 'blob read must return data');
      expect(
        listEquals(blobRead.data!, blobPlaintext),
        isTrue,
        reason: 'blob roundtrip mismatch',
      );

      // 错 key 与篡改都必须报 Authentication，不能退化成空数据或 NotFound。
      final BackupReadOutput wrongKeyRead = await backupStoreReadBlob(
        directory: dir.path,
        key: wrongKey,
        id: blobId,
      );
      expect(wrongKeyRead.data == null, isTrue, reason: 'wrong key must not yield data');
      _expectFailure(wrongKeyRead.failure, BackupStoreFailure.authentication, 'wrong-key-read');

      final Uint8List tampered = Uint8List.fromList(frame2);
      tampered[tampered.length - 1] ^= 0x01;
      await blobFile.writeAsBytes(tampered, flush: true);
      final BackupReadOutput tamperedRead = await backupStoreReadBlob(
        directory: dir.path,
        key: key,
        id: blobId,
      );
      expect(tamperedRead.data == null, isTrue, reason: 'tampered frame must not yield data');
      _expectFailure(tamperedRead.failure, BackupStoreFailure.authentication, 'tampered-read');

      // delete：第一次 true，重复 false，且都不是 failure。
      final BackupDeleteOutput firstDelete = await backupStoreDeleteBlob(
        directory: dir.path,
        id: blobId,
      );
      expect(firstDelete.deleted, isTrue);
      expect(firstDelete.failure, isNull);
      final BackupDeleteOutput secondDelete = await backupStoreDeleteBlob(
        directory: dir.path,
        id: blobId,
      );
      expect(secondDelete.deleted, isFalse);
      expect(secondDelete.failure, isNull);

      // 缺目录：按 app/rust/src/api/backup_store_api.rs 的合同逐项验证，
      // 不把异常吞成成功。
      final String missingDir =
          '${dir.path}${Platform.pathSeparator}missing-subdir';
      _expectFailure(
        await backupStoreWriteCatalog(directory: missingDir, key: key, plaintext: catalogPlaintext),
        BackupStoreFailure.io,
        'missing-dir-catalog-write',
      );
      _expectFailure(
        await backupStoreWriteBlob(
          directory: missingDir,
          key: key,
          id: blobId,
          plaintext: blobPlaintext,
        ),
        BackupStoreFailure.io,
        'missing-dir-blob-write',
      );
      final BackupReadOutput missingCatalog = await backupStoreReadCatalog(
        directory: missingDir,
        key: key,
      );
      expect(missingCatalog.data == null, isTrue, reason: 'absent catalog has no data');
      expect(missingCatalog.failure, isNull, reason: 'absent catalog is not an error');
      final BackupReadOutput missingBlob = await backupStoreReadBlob(
        directory: missingDir,
        key: key,
        id: blobId,
      );
      expect(missingBlob.data == null, isTrue, reason: 'missing blob has no data');
      _expectFailure(missingBlob.failure, BackupStoreFailure.notFound, 'missing-dir-blob-read');
      final BackupDeleteOutput missingDelete = await backupStoreDeleteBlob(
        directory: missingDir,
        id: blobId,
      );
      expect(missingDelete.deleted, isFalse);
      expect(missingDelete.failure, isNull);

      // 空目录必须在触碰文件系统前被拒，任何调用都不能落到进程 cwd。
      _expectFailure(
        await backupStoreWriteCatalog(directory: '', key: key, plaintext: catalogPlaintext),
        BackupStoreFailure.io,
        'empty-dir-catalog-write',
      );
      _expectFailure(
        await backupStoreWriteBlob(
          directory: '',
          key: key,
          id: blobId,
          plaintext: blobPlaintext,
        ),
        BackupStoreFailure.io,
        'empty-dir-blob-write',
      );
      final BackupReadOutput emptyCatalogRead = await backupStoreReadCatalog(directory: '', key: key);
      expect(emptyCatalogRead.data == null, isTrue, reason: 'empty dir must not read cwd catalog');
      _expectFailure(emptyCatalogRead.failure, BackupStoreFailure.io, 'empty-dir-catalog-read');
      final BackupReadOutput emptyBlobRead = await backupStoreReadBlob(
        directory: '',
        key: key,
        id: blobId,
      );
      expect(emptyBlobRead.data == null, isTrue, reason: 'empty dir must not read cwd blob');
      _expectFailure(emptyBlobRead.failure, BackupStoreFailure.io, 'empty-dir-blob-read');
      final BackupDeleteOutput emptyDelete = await backupStoreDeleteBlob(directory: '', id: blobId);
      expect(emptyDelete.deleted, isFalse);
      _expectFailure(emptyDelete.failure, BackupStoreFailure.io, 'empty-dir-delete');
      expect(
        cwdCatalog.existsSync(),
        cwdCatalogExisted,
        reason: 'empty directory must not write into the process cwd',
      );

      _pass(
        'backup-store',
        detail: 'fresh=ok roundtrip=ok nonce=fresh auth=ok delete=idempotent bases=rejected',
      );
    } finally {
      // 清理自身目录，但不覆盖阶段错误；清理失败只留一个稳定码。
      try {
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      } catch (_) {
        debugPrint('IOS_RUST_PROBE CLEANUP code=PROBE_DIR_DELETE_FAILED');
      }
    }
  });

  testWidgets('noise initiator draws real OS entropy for the first handshake', (_) async {
    _requireIos();

    final DartX25519 x25519 = DartX25519();
    final SimpleKeyPair local = await x25519.newKeyPairFromSeed(_seed(0x11));
    final List<int> localPrivate = await local.extractPrivateKeyBytes();
    final SimplePublicKey localPublicKey = await local.extractPublicKey();
    final SimpleKeyPair remote = await x25519.newKeyPairFromSeed(_seed(0x22));
    final SimplePublicKey remotePublicKey = await remote.extractPublicKey();
    expect(localPrivate.length, 32);
    expect(localPublicKey.bytes.length, 32);
    expect(remotePublicKey.bytes.length, 32);

    final List<int> prologue = utf8.encode('dsh-ios-rust-link-probe');
    final List<NoiseIkSession> sessions = <NoiseIkSession>[];
    try {
      // 两个独立 initiator 用同一对固定测试身份；真实 Rust 侧会各自生成
      // ephemeral key（getrandom 0.4）。
      final NoiseIkSession a = NoiseIkSession.createInitiator(
        localPrivateKey: localPrivate,
        localPublicKey: localPublicKey.bytes,
        remotePublicKey: remotePublicKey.bytes,
        prologue: prologue,
      );
      sessions.add(a);
      final NoiseIkSession b = NoiseIkSession.createInitiator(
        localPrivateKey: localPrivate,
        localPublicKey: localPublicKey.bytes,
        remotePublicKey: remotePublicKey.bytes,
        prologue: prologue,
      );
      sessions.add(b);

      final Uint8List messageA = a.writeHandshake(payload: const <int>[]);
      final Uint8List messageB = b.writeHandshake(payload: const <int>[]);
      // IK 首帧：e(32) + 加密的静态公钥(48) + payload tag(16) = 96 + payload。
      expect(messageA.length, 96, reason: 'initiator message length');
      expect(messageB.length, 96, reason: 'initiator message length');
      // 首帧前 32 字节就是 ephemeral public key；两次独立初始化必须不同。
      expect(
        listEquals(messageA.sublist(0, 32), messageB.sublist(0, 32)),
        isFalse,
        reason: 'two initiators reused the same ephemeral key',
      );

      // close 同步且幂等，close 之后 isClosed 仍可回答。
      a.close();
      a.close();
      expect(a.isClosed(), isTrue);
      b.close();
      b.close();
      expect(b.isClosed(), isTrue);

      _pass('noise-handshake', detail: 'length=96 ephemeral=fresh');
    } finally {
      // 兜底：尽力关闭每个 handle，但不覆盖阶段错误。
      for (final NoiseIkSession session in sessions) {
        try {
          if (!session.isClosed()) {
            session.close();
          }
        } catch (_) {
          debugPrint('IOS_RUST_PROBE CLEANUP code=NOISE_CLOSE_FAILED');
        }
      }
    }
  });
}

/// 只有真实 iOS 才允许跑；其他平台直接失败，避免 skip 被当成通过。
void _requireIos() {
  if (!Platform.isIOS) {
    fail(
      'ios_rust_link_probe runs only on a real iOS device; '
      'Platform.operatingSystem=${Platform.operatingSystem}',
    );
  }
}

/// 固定测试种子派生 32 字节 X25519 私钥输入；不读取任何设备真实身份。
List<int> _seed(int fill) =>
    List<int>.generate(32, (int i) => (fill + i * 13) & 0xff);

/// 读取密文帧头 12 字节 nonce；不打印任何字节内容。
Future<Uint8List> _readNonce(File file) async {
  final Uint8List frame = await file.readAsBytes();
  if (frame.length < 12 + 16) {
    fail('IOS_RUST_PROBE FAIL sealed-frame code=FRAME_TOO_SHORT bytes=${frame.length}');
  }
  return Uint8List.fromList(frame.sublist(0, 12));
}

/// 写入成功只接受 null；PublishedDurabilityUnknown 表示「已发布但持久化
/// 未确认」，不能当成功，也不能当没写。
void _expectWriteCommitted(BackupStoreFailure? failure, String stage) {
  if (failure == BackupStoreFailure.publishedDurabilityUnknown) {
    fail('IOS_RUST_PROBE FAIL $stage code=PUBLISHED_DURABILITY_UNKNOWN');
  }
  if (failure != null) {
    fail('IOS_RUST_PROBE FAIL $stage code=${failure.name}');
  }
}

/// 失败必须是精确的变体；用稳定错误码报告，不 dump 其它内容。
void _expectFailure(BackupStoreFailure? actual, BackupStoreFailure expected, String stage) {
  if (actual != expected) {
    fail(
      'IOS_RUST_PROBE FAIL $stage code=${actual?.name ?? 'none'} '
      'expected=${expected.name}',
    );
  }
}

void _pass(String stage, {String? detail}) {
  debugPrint('IOS_RUST_PROBE PASS $stage${detail == null ? '' : ' $detail'}');
}
