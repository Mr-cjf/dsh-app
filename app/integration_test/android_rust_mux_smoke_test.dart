// Android 设备端冒烟：证明 Rust Mux 内核（不是 Dart 参考实现）真的在跑。
//
// 运行：
//   cd app && flutter test integration_test/android_rust_mux_smoke_test.dart \
//       -d <device-id> --flavor x64 --no-pub
//
// 区分 Rust / Dart 的可观测差异（见 app/lib/state/rust_mux_machine.dart
// `_actionFromApi` 与 packages/dsh_client/lib/src/dart_mux_machine.dart
// `_ensureAttempt`）：
//   * Rust 适配器把 OpenLink.ticket 填成 effect（非 null）；
//   * Dart 参考实现的 OpenLink.ticket 恒为 null。
// 因此「step 后 actions 里的 OpenLink.ticket 非 null」只可能来自 Rust。
//
// 本文件零 skip、零平台逃生门：在非 Android 上会直接失败，符合它有界用途。

import 'dart:io' show Platform;

import 'package:dsh_app/rust_core/rust_core_bootstrap.dart';
// ignore: invalid_use_of_internal_member
import 'package:dsh_app/src/rust/frb_generated.dart' show RustLib;
import 'package:dsh_app/src/rust/api/core_api.dart' show coreVersion;
import 'package:dsh_app/state/rust_mux_machine.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

/// `app/rust/Cargo.toml` 的 `[package] version`，`core_version()` 编译期内嵌。
const String _expectedCoreVersion = '0.1.0';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    // 真 FFI 启动：加载 libdsh_core.so，并在原生侧执行 Rust 初始化。
    await RustCoreBootstrap.instance.ensureInitialized();
  });

  testWidgets('Rust 核心在 Android 上真实可用', (_) async {
    // 0. 这个测试只该在 Android 设备/模拟器上跑；非 Android 直接失败。
    expect(Platform.operatingSystem, 'android', reason: '本测试只对 Android 设备有意义');

    // 1. 平台门禁真的开了：false 说明 Android 上门禁失效（要抓的 bug）。
    expect(
      RustCoreBootstrap.instance.nativeAvailable,
      isTrue,
      reason: 'nativeAvailable 在 Android 上必须为 true',
    );

    // 2. 工厂非 null（nativeAvailable 为 true 时不应为 null）。
    final MuxMachineFactory? factory = await newRustMuxMachineFactory();
    expect(factory, isNotNull, reason: 'Android 上 MuxMachineFactory 不应为 null');

    // 3. 打印版本与内容哈希，供与桌面已验证值对照。
    final String version = coreVersion();
    // rustContentHash 是编译期生成的 FRB 一致性常量（Rust 侧同值）。
    final int contentHash = RustLib.instance.rustContentHash;
    // ignore: avoid_print
    print('coreVersion=$version rustContentHash=$contentHash');
    expect(version, _expectedCoreVersion);

    // 4. 真正驱动内核：最小合法 config + 一次 ReadyRequested。
    final MuxMachine machine = factory!(
      MuxMachineConfig(
        readyTimeoutMicros: 15000000,
        pingIntervalMicros: 15000000,
        retryCapsMicros: const <int>[500000],
        autoReconnect: true,
        supportsUplink: false,
      ),
    );

    final MuxTurn turn = machine.step(
      const ReadyRequested(0, waiter: MuxWaiterId(1)),
    );
    expect(turn, isNotNull);
    expect(turn.actions, isNotEmpty, reason: 'ReadyRequested 应推动连接状态机');

    // 初始连接：PublishState(connecting) 后跟 OpenLink。
    final Iterable<PublishState> states = turn.actions.whereType<PublishState>();
    expect(
      states.map((PublishState s) => s.state),
      contains(MuxConnectionState.connecting),
    );

    final Iterable<OpenLink> links = turn.actions.whereType<OpenLink>();
    expect(links, isNotEmpty, reason: '连接启动必须发出 OpenLink');
    // 关键断言：Rust 侧 ticket == effect（非 null）；Dart 参考实现为 null。
    for (final OpenLink link in links) {
      expect(
        link.ticket,
        isNotNull,
        reason: 'OpenLink.ticket 非 null 证明来自 Rust 适配器，而非 Dart 参考实现',
      );
      expect(link.ticket, link.effect.value);
    }

    // 5. dispose 两次必须幂等、不抛。
    machine.dispose();
    expect(machine.dispose, returnsNormally, reason: '重复 dispose 必须幂等且不抛');
  });
}
