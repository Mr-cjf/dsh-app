# 鸿蒙时区、回前台与深链通道

本文描述当前轻量 FlutterAbility/Page 远程 App 的源码边界，应用为 DSH App 原创终端，bundle 为 `com.mrcjf.dshapp`。事实来源是 `app/ohos/entry/src/main/ets/plugins/AppLinksPlugin.ets`、`entryability/EntryAbility.ets`、`app/ohos/entry/src/main/module.json5` 与 Dart 消费方；不沿用旧本机 Host、高刷或扫码方案的完成结论。

**当前未进行正式插件生成、ArkTS/HAP 编译、签名或真机验证。本轮仅收口文档，编译与测试留待后续 Wave。**

## 当前协议

| 通道 / 方法 | 当前源码行为 |
| --- | --- |
| `dsh/app.getTimeZoneId` | 调用公开 `i18n.getTimeZone().getID()`，返回系统时区字符串；失败返回 `ohos_timezone`。 |
| `dsh/app.bringToFront` | 仅启动绑定 UIAbility 自身的 bundle/name；没有 Ability 返回 `no_ability`，同步异常或系统异步拒绝返回 `ohos_foreground`。不承诺绕过后台拉起限制。 |
| `dsh/links.ready` | 返回 true，再按到达顺序交付等待中的事件；已交付事件不会因重复 ready 重放。 |
| `dsh/links` 原生调用 `link` | 参数为 Map `{uri: string}`；文件不可读时为 `{error: 'unreadable', name: null}`，不是裸字符串。 |

`scanQrCode`、`setRefreshRateMode`、`setFrameActive` 当前均未实现，落入 `result.notImplemented()`。配对页 `app/lib/ui/remote/pairing_page.dart` 对缺少扫码插件设置 `failed=true`，不能写成扫码可用。当前也没有高刷或 Thermal 通道实现。

Dart 链接消费方为 `app/lib/links/app_links.dart` 的 `AppLinks.parseNativeLink`：读取 Map 中的 URI，或将错误映射为不可读文件占位符。链接在首页 `LinkHost` 出现前等待，之后由现有注册处理器路由；原生接收不证明每个功能入口都已可用。

时区消费方是 `app/lib/state/time_zones.dart`：`detectDeviceTimeZone` 已包含 `Platform.operatingSystem == 'ohos'` 分支，复用 MethodChannel 查询并保留失败后的时差回退。旧的“仅 Android 接线”限制已不适用于当前源码；真实系统时区和切换行为仍未验证。

## 注册与生命周期

`EntryAbility` 的顺序固定为 `AppLinks → super.configureFlutterEngine → Connectivity → GeneratedPluginRegistrant → Secrets → Voice → Speech → CompanionVoice`。AppLinks 先注册以接收首次 Want，不自行替代 Flutter 的正式插件注册。

当前 `GeneratedPluginRegistrant.ets` 缺失。必须由固定版本的正式 Flutter OHOS 工具链在 `app/` 执行正式 `pub get` 生成，禁止手写或空壳替代。标准 Flutter 3.50.1 不能构建 HAP；`tooling/ohos/` 现有 `toolchain.py` 与薄封装 `build-hap.sh`、`check-arkts.sh`，本轮未运行，不据此宣称可构建。

`EntryAbility` 为 `singleton`，声明 `dshgo` scheme 的 viewData/browsable skill，保留论坛登录回调、分享码与页面入口。没有配置 https App Linking 的域名验证声明；若系统显式送来 http/https viewData，原生按原 URI 交给 Dart 路由器，不消费或记录登录凭证。

初始 Want 来自 `UIAbility.launchWant`，热启动来自 oh-flutter 的 `NewWantListener`。只接受 `ohos.want.action.viewData`、长度不超过 64 KiB 且有 scheme 的 URI；允许 `dshgo`、`https`、`http`、`file`、`content`，其中 `content` 仅产生 unreadable。按 Ability 弱引用记录已消费的冷启动 Want；有意重复到达的热链接不按 URL 去重。

等待队列保留在进程内，当前 ready 的接收者按顺序取走；更换引擎保留未交付与在途复制结果，不回放已交付事件。卸载插件时移除 Ability listener 和两条 MethodChannel handler；旧引擎 detach 不抹掉新接收者。没有磁盘持久队列，进程终止后的系统重放与多窗口路由仍需设备验证。

## 公开 viewData 单文件导入

仅处理单个 `Want.uri`，要求 `FLAG_AUTH_READ_URI_PERMISSION`；flag 不是授权证明，实际可读性由系统 `fs.open` 判定。不猜测 `Want.parameters`，不申请广泛文件/媒体权限或持久 URI 权限。

FileOpen 声明包括 `general.file`、`general.plain-text`、`application/octet-stream`、`application/pdf`、`image/*`。具体文件管理器对扩展名（尤其 `.dshgo`）及 UTD/MIME 的匹配仍未验证，不承诺全类型关联。清单另有 sendData 声明，但当前 `AppLinksPlugin.take` 拒绝非 viewData action；这些声明不代表系统分享面板载荷或 `dsh/share` 已实现。

外部文件的处理边界如下：

- 仅接受有外部 authority 的 `file://` URI，拒绝自身 bundle（含大小写变体）、空或点段 authority、百分号/凭据/端口 authority、点路径分量、NUL、query/fragment；不接受原始路径或 Android content URI。
- 按原始 URI 以 `READ_ONLY | NONBLOCK` 打开，随后对 FD 取 stat，必须为普通文件且不超过 30 MiB。授权寿命、provider 和挂载行为以设备结果为准。
- 最多 4 个在途复制，超出立即返回 unreadable，不额外持有 FD。每次通过 `mkdtemp` 建立独占私有 cache 目录，以 256 KiB 分块处理短读短写；零进展、提前 EOF、前后 size 不同或 fsync 失败均不交付成功，FD 关闭后才交付成功事件。
- 文件名按 UTF-8 完整码点限制为 240 字节，保留不超过 32 字节的扩展名。成功 URI 是供 Dart `File` 读取的空 authority `file:///` 私有副本，不用于跨 App 授权。
- 每次到达先占顺序位置；慢文件复制期间后来的链接等待，完成或失败后从队头交付。文件只读 FD 立即申请，不等待前一文件复制完成。

完成副本在原始文件或临时授权消失后仍可读取，生命周期交由系统 cache 管理；没有全局配额或持久回收账本，不承诺进程被杀后清理目录。失败时仅删除本次叶文件，确认目录仍为空且不是链接后才清理目录。同 UID 插件共享信任边界；源文件等长原地修改仍可能形成混合内容，不提供事务快照。异步 I/O 没有已证硬超时，4 个在途上限不代表操作时限。

## 关联能力与待验证项

已恢复的 `dsh/voice` 语音识别/录音及 `dsh/speech` PCM 通话不改变上述链接协议；`dsh/companion_voice`（`CompanionVoicePlugin.ets`）已提供基于 Core Speech Kit 的普通 TTS 与 AVPlayer 音频播放，PCM 通道仍是独立的播放路径。相关 HMS Kit 调用当前为 **UNCOMPILED_HMS**；后续即使通过 stub 编译，也不能写成真实 HMS SDK 或真机能力已验证。

`module.json5` 的 `audioPlayback`、`KEEP_BACKGROUND_RUNNING`、`MICROPHONE` 只是声明，当前没有 `backgroundTaskManager` 实现，不能称后台音频持续有效。新 bundle 不自动读取旧 bundle 的凭据；保留旧数据、不主动删除，用户需重新配置。

当前限定环境检查记录未发现 OHOS SDK、Flutter OHOS、hvigor、ohpm、hdc。正式生成、API 26 ArkTS/HAP 编译、签名、真实 StandardMessageCodec Map 往返，以及冷/热登录回调、onboarding 等待、引擎重建、图标重开不重放、后台回前台拒绝、系统时区切换、FileOpen 匹配和外部文件授权均未运行验证。历史替身测试记录不作为本次源码恢复后的通过结果。

## 接口来源

- [OpenHarmony interface_sdk-js 固定修订](https://github.com/openharmony/interface_sdk-js/tree/8a86234f0d542e5062e24e948652f5a484d90904/api)：i18n、UIAbility、UIAbilityContext 与 Want 公开声明。
- [oh-flutter 官方仓库](https://atomgit.com/oh-flutter/flutter_flutter)：FlutterAbility、AbilityAware、AbilityPluginBinding、MethodChannel 与 NewWantListener。实际生成及构建须使用统一固定的正式工具链版本。
- [公开文件处理启动说明](https://github.com/openharmony/docs/blob/f41b9345badd47c7ab0c263344cd7f4b5a549afb/zh-cn/application-dev/application-models/file-processing-apps-startup.md)与[文件分享说明](https://github.com/openharmony/docs/blob/f41b9345badd47c7ab0c263344cd7f4b5a549afb/zh-cn/application-dev/file-management/share-app-file.md)：Want.uri、只读授权、FileOpen 与跨应用 file URI 的接口背景，不构成当前工程编译或设备验证证据。
