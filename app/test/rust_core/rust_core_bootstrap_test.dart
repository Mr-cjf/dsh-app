import 'dart:async';

import 'package:dsh_app/rust_core/rust_core_bootstrap.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('rustCoreAvailableOn：只有真实 Android 且非 web', () {
    test('Android 原生可用', () {
      expect(rustCoreAvailableOn(isWeb: false, operatingSystem: 'android'), isTrue);
    });

    test('web 上不可用，即使 OS 报 android', () {
      expect(rustCoreAvailableOn(isWeb: true, operatingSystem: 'android'), isFalse);
    });

    test('iOS / OHOS / 桌面当前都不加载', () {
      for (final os in ['ios', 'ohos', 'windows', 'macos', 'linux']) {
        expect(rustCoreAvailableOn(isWeb: false, operatingSystem: os), isFalse, reason: os);
      }
    });
  });

  group('rustCoreNativeLibraryFor：各平台选哪个原生库（纯函数，不加载）', () {
    test('android 打开 APK 里的 libdsh_core.so', () {
      expect(
        rustCoreNativeLibraryFor(isWeb: false, operatingSystem: 'android'),
        RustCoreNativeLibrary.sharedObject,
      );
      expect(RustCoreNativeLibrary.sharedObject.sharedObjectPath, 'libdsh_core.so');
    });

    test('ios 走进程内符号：Cargokit 静态链接，没有 dylib 可开', () {
      expect(
        rustCoreNativeLibraryFor(isWeb: false, operatingSystem: 'ios'),
        RustCoreNativeLibrary.process,
      );
      expect(RustCoreNativeLibrary.process.sharedObjectPath, isNull);
    });

    test('ohos 打开 libdsh_core.so', () {
      expect(
        rustCoreNativeLibraryFor(isWeb: false, operatingSystem: 'ohos'),
        RustCoreNativeLibrary.sharedObject,
      );
      expect(RustCoreNativeLibrary.sharedObject.sharedObjectPath, 'libdsh_core.so');
    });

    test('web 与桌面不选任何库', () {
      expect(rustCoreNativeLibraryFor(isWeb: true, operatingSystem: 'android'), isNull);
      for (final os in ['windows', 'macos', 'linux']) {
        expect(rustCoreNativeLibraryFor(isWeb: false, operatingSystem: os), isNull, reason: os);
      }
    });

    test('iOS / OHOS 的 loader 已备好，但门禁仍关着（先有产物，再开门禁）', () {
      for (final os in ['ios', 'ohos']) {
        expect(rustCoreNativeLibraryFor(isWeb: false, operatingSystem: os), isNotNull, reason: os);
        expect(rustCoreAvailableOn(isWeb: false, operatingSystem: os), isFalse, reason: os);
      }
    });
  });

  test('并发请求共享同一个启动 Future，初始化只跑一次', () async {
    final gate = Completer<void>();
    var calls = 0;

    final bootstrap = RustCoreBootstrap(
      nativeAvailable: () => true,
      init: () {
        calls++;
        return gate.future;
      },
    );

    final first = bootstrap.ensureInitialized();
    final second = bootstrap.ensureInitialized();

    expect(identical(first, second), isTrue, reason: '同一实例的并发调用必须拿到同一个 Future');
    expect(calls, 1, reason: '第二次调用不得再进入 RustLib.init');

    gate.complete();
    await Future.wait([first, second]);
    expect(calls, 1);
  });

  test('完成后复用：再次调用不再初始化', () async {
    var calls = 0;
    final bootstrap = RustCoreBootstrap(
      nativeAvailable: () => true,
      init: () async {
        calls++;
      },
    );

    final first = bootstrap.ensureInitialized();
    await first;
    final second = bootstrap.ensureInitialized();

    expect(identical(first, second), isTrue);
    await second;
    expect(calls, 1);
  });

  test('失败传播：调用者拿到原错误，且不自动重试', () async {
    final failure = StateError('core init failed');
    var calls = 0;
    final bootstrap = RustCoreBootstrap(
      nativeAvailable: () => true,
      init: () async {
        calls++;
        throw failure;
      },
    );

    final first = bootstrap.ensureInitialized();
    await expectLater(first, throwsA(same(failure)));

    // 缓存的是失败的那个 Future：后续调用看到同一错误，不会重新初始化。
    final second = bootstrap.ensureInitialized();
    expect(identical(first, second), isTrue);
    await expectLater(second, throwsA(same(failure)));
    expect(calls, 1, reason: '失败后不得重试');
  });

  test('原生不可用时不触 FFI，且直接完成', () async {
    var calls = 0;
    final bootstrap = RustCoreBootstrap(
      nativeAvailable: () => false,
      init: () async {
        calls++;
      },
    );

    expect(bootstrap.nativeAvailable, isFalse);
    await bootstrap.ensureInitialized();
    await bootstrap.ensureInitialized();

    expect(calls, 0, reason: '桌面/鸿蒙/iOS 等宿主不得加载 dsh_core');
  });

  test('原生可用时 nativeAvailable 为真', () {
    final bootstrap = RustCoreBootstrap(
      nativeAvailable: () => true,
      init: () async {},
    );

    expect(bootstrap.nativeAvailable, isTrue);
  });
}
