# HarmonyOS 工程

当前工程是 **DSH App 原创终端**的轻量 Flutter/ArkTS 远程 App，bundle 为 `com.mrcjf.dshapp`。`EntryAbility` 继承 `FlutterAbility`，通过 Flutter 页面连接远程主机；本工程不包含 Node、本地 Host、鸿蒙引擎运行时、`libdsh_host.so`、CMake 构建或伙伴 Form。Android 不读取这个目录。

## 当前源码边界

`entry/src/main/ets/entryability/EntryAbility.ets` 的注册顺序是：

```text
AppLinks → super.configureFlutterEngine → Connectivity
         → 正式 GeneratedPluginRegistrant → Secrets → Voice → Speech
         → CompanionVoice
```

- `AppLinksPlugin.ets` 保留 `dsh/app` 的系统时区与回前台方法，以及 `dsh/links` 的深链和公开 viewData 单文件导入。协议与限制见 [深链与通道说明](../../docs/design/harmonyos/app-links-channels.md)。
- `ConnectivityPlugin.ets` 提供网络状态通道；正式依赖插件必须经 `GeneratedPluginRegistrant` 注册。
- `SecretsPlugin.ets` / `SecretVault.ets` 保留 HUKS AES-256-GCM 凭据存储。旧 alias `DSH.Go.Secrets.AES256.GCM.v1` 与 AAD `DSH-Go private secrets vault v1` 是兼容性常量，不随显示名称修改；密钥留在 HUKS，不覆盖已有密钥，无法验证或缺少密钥时保留原密文。新 bundle 不会自动取得旧 bundle 的私有数据或 HUKS 凭据；不主动删除旧数据，用户需要重新配置连接和凭据。
- 已恢复语音相关源码文件：`dsh/voice` / `dsh/voice/events` 用于语音识别、录音及 PCM 输入，`dsh/speech` 用于 PCM 播放和通话，`dsh/companion_voice`（`CompanionVoicePlugin.ets`）用于普通 TTS：由 Core Speech Kit 合成、AVPlayer 播放预取音频文件，不占用 `dsh/speech` 的 PCM 播放槽。源码落盘不代表 ArkTS 已编译或设备能力可用；TTS 相关 Kit 调用按 UNCOMPILED_HMS 记录。
- 扫码、高刷/帧率控制、Thermal 等能力已摘除。当前原生端没有 `scanQrCode`；Dart 配对页遇到 `MissingPluginException` 会设置 `failed=true`，不能宣称扫码已可用。

`module.json5` 声明了联网、网络状态、`KEEP_BACKGROUND_RUNNING` 和使用中的 `MICROPHONE` 权限，Ability 的 `backgroundModes` 仅有 `audioPlayback`。这些声明不等于后台任务实现；当前没有 `backgroundTaskManager` 接线，不能据此宣称后台音频或远程连接持续有效。麦克风授权、前后台切换及语音资源收尾仍须真机确认。

## 工具链与正式生成

工程配置的 `compatibleSdkVersion` / `targetSdkVersion` 为 `26.0.0`，`runtimeOS` 为 `HarmonyOS`。构建需要支持 OHOS 的正式 Flutter 工具链、匹配的 HarmonyOS SDK、JDK、hvigor、ohpm；安装调试还需要 hdc 和真实设备。标准 Flutter 3.50.1 不能构建 HAP。

当前缺少 `entry/src/main/ets/plugins/GeneratedPluginRegistrant.ets`。必须使用固定版本的正式 Flutter OHOS 工具链，在 `app/` 执行正式 `pub get` 生成注册文件和对应插件依赖；禁止手写注册表或用空壳绕过。正式生成前，当前入口的 import 尚不能闭合。

`tooling/ohos/` 现有 `toolchain.py` 及其薄封装 `build-hap.sh`、`check-arkts.sh`，分别承担构建与 ArkTS 检查；本轮未运行这些脚本，不据此宣称可构建。签名材料只放仓库外，不写入文档或仓库；当前不提供签名路径和安装成功承诺。

## 未闭合与验证状态

本轮只更新文档，不运行编译或测试。当前限定环境检查记录未发现可用 OHOS SDK、Flutter OHOS、hvigor、ohpm、hdc；没有执行正式插件生成、ArkTS/HAP 编译、签名或真机验证。后续 Wave 统一执行并记录实际结果。

HMS 相关实现当前标记为 **UNCOMPILED_HMS**。即使后续使用 HMS stub 编译通过，也只说明替身声明下的调用方检查结果，不能改写为真实 HMS SDK 编译通过或设备能力可用。历史测试包、桌面替身测试和其他 bundle 的设备记录不能作为本工程恢复后的成功证据。
