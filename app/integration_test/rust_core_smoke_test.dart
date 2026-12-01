// Android 冒烟测试：证明 Dart -> Rust -> Dart 的 FRB 链路在真实平台上跑得通。
//
// 运行（需要已连接的 Android 设备或模拟器）：
//   cd app && flutter test integration_test/rust_core_smoke_test.dart -d <device-id>
//
// 只覆盖 app/rust/src/api/core_api.rs 里那两个无副作用的同步函数；
// 它不启动主界面、不连接 Host/SSH、不读写任何设备数据。

import 'package:dsh_app/rust_core/rust_core_bootstrap.dart';
import 'package:dsh_app/src/rust/api/core_api.dart';
import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

/// dsh_core 的版本，来自 app/rust/Cargo.toml 的 `[package] version`：
/// `core_version()` 在编译期把 `CARGO_PKG_VERSION` 嵌进二进制，
/// 与 app/pubspec.yaml 的应用版本（1.5.0）不是同一个号。
const String _expectedCoreVersion = '0.1.0';

/// 绑定要加载 Cargokit 构建出来的 dsh_core 动态库，只有 Android 设备/模拟器
/// 上有这个库；桌面等宿主直接跳过并给出运行命令。
const String _skipReason =
    '需要 Android 设备/模拟器：'
    'flutter test integration_test/rust_core_smoke_test.dart -d <device-id>';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  final bool onAndroid = !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  setUpAll(() async {
    if (!onAndroid) return;
    // 真实的 FFI 初始化：走生产共享入口，加载 dsh_core 并执行 Rust 侧的 init_app()。
    await RustCoreBootstrap.instance.ensureInitialized();
  });

  testWidgets('coreVersion() 返回 Cargo.toml 声明的 crate 版本', (_) async {
    expect(coreVersion(), _expectedCoreVersion);
  }, skip: onAndroid ? null : _skipReason);

  testWidgets('echo() 把 Unicode 文本原样带回 Dart', (_) async {
    // 中日韩、emoji（含 ZWJ 家庭）、组合重音、希腊/拉丁扩展。
    const String sample = '中文 🐋 e\u0301 ǅ ᚠ \u{1F600} 👨‍👩‍👧‍👦';
    expect(echo(text: sample), sample);
    expect(echo(text: ''), '');
  }, skip: onAndroid ? null : _skipReason);
}
