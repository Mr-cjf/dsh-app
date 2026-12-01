import 'dart:async';

import 'package:dsh_app/rust_core/rust_core_bootstrap.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('并发请求共享同一个启动 Future，初始化只跑一次', () async {
    final gate = Completer<void>();
    var calls = 0;

    final bootstrap = RustCoreBootstrap(
      isAndroid: () => true,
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
      isAndroid: () => true,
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
      isAndroid: () => true,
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

  test('非 Android 不触 FFI，且直接完成', () async {
    var calls = 0;
    final bootstrap = RustCoreBootstrap(
      isAndroid: () => false,
      init: () async {
        calls++;
      },
    );

    await bootstrap.ensureInitialized();
    await bootstrap.ensureInitialized();

    expect(calls, 0, reason: '桌面/鸿蒙等宿主不得加载 dsh_core');
  });
}
