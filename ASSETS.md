# 品牌与素材声明

本仓库的源码以 AGPL-3.0 发布（见 [LICENSE](LICENSE)）。上游 DSH-TUI 项目的品牌标识、吉祥物与美术素材**不在 AGPL-3.0 授权范围内**，版权归 ccch1mneyyy（DSH-TUI）所有，保留所有权利。

本项目以自有名称和素材发行：上游的品牌标识、吉祥物与美术素材**不随本仓库的发行内容提供，也不在 APK 里**。下表只说明它们来自哪里、归谁所有，便于溯源和排除。如需使用上游素材，请从上游仓库和上游渠道获取，并遵守其条款。

| 素材 | 上游来源 | 归属与条件 |
|---|---|---|
| DSH Go 品牌标识（鱼尾与气泡） | 上游 DSH-TUI / dsh-Go 仓库的品牌图形，以及由它生成的启动图标 | 版权归 ccch1mneyyy，保留所有权利；不在 AGPL-3.0 范围内 |
| Deepy 小鲸鱼（像素鲸鱼桌宠） | 上游 DSH-TUI 的吉祥物；桌宠包格式沿用 [Clawd on Desk](https://github.com/rullerzhou-afk/clawd-on-desk) 的主题包格式 | 同上；只沿用 Clawd on Desk 的格式 |
| 小粉鱼（半身桌宠） | 上游 DSH-TUI 中由 ccch1mneyyy 用 AI 生成的原创形象，动画帧由 GPT 生图在原图上逐帧绘制 | 同上 |
| 鲸娘（像素鲸鱼娘表情） | 上游 DSH-TUI 的吉祥物，最初发布在上游站点 | 同上 |

如果你以修改版或衍生作品的身份再发布，请换成自己的名称和素材，不要沿用上述品牌与吉祥物。

## 鲸鱼尾巴图形

上游素材中另有一组鲸鱼尾巴图形，其中一个是 DeepSeek 的官方图标，版权和商标归 DeepSeek 所有，仅用于表明应用连接的是 DeepSeek 服务；其余几张是基于它的二创。它们同样不在 AGPL-3.0 授权范围内，版权归各自的创作者；如果权利人提出要求，应替换。

这些鲸鱼形象是上游项目的非官方形象，和 DeepSeek 没有关系，也不代表 DeepSeek。

上述鲸鱼尾巴图形已不再随本应用分发（`app/assets/whale/`、`app/lib/ui/chat/widgets/whale_tail.dart` 与生成脚本 `app/tool/make_whale_sprites.py` 已移除，应用内改用原创终端标识）；本节只保留上游素材的出处与权属记录。

## 上游官网

上游项目的官网首页素材（`site/home/`，含品牌图形与功能展示图）由社区开发者 ClayGao233 / 采云师烧饼制作，网页本身的来源和使用条件见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。该站是上游项目的渠道，**不是本项目的官方渠道**；其中的品牌图形和吉祥物形象同样适用本页的条件。

## 展示素材

上游 README 曾使用的展示素材（首图、社交预览图、桌宠动图、社群二维码）已不再用于本项目的文档和发布页。它们只作为上游历史素材存在：可以随上游仓库一起查看和转载介绍，不要用在你自己发布的产品上。

## 伙伴小屋角色模型（第三方授权）

伙伴小屋（companion room）用的角色模型是第三方作品，不属于上游 DSH-TUI 的品牌与吉祥物，也不在 AGPL-3.0 授权范围内。唯一原始授权记录见 [docs/design/companion.md](docs/design/companion.md) §7「素材授权」（owner 2026-11-08）。

- **署名与来源。** 模型作者为哔哩哔哩（B 站）账号「Mao绒绒家园」。随包那份的 `character.json` 写 `author`: `Mao绒绒家园`、`source`: `哔哩哔哩`，`license` 写明经作者授权随 DSH Go 分发；菜单底部原样显示这份署名。原始记录只写了 B 站账号，没有记录作品链接和附加条件，引用时以该记录原文为准，不代为补全。
- **授权范围。** 该授权是模型作者对上游 DSH Go 历史版本给出的随包分发许可。它只覆盖被授权的那个版本，**不因此授予任何派生项目、修改版或其他发行方**使用该模型的权利；要使用请自行向作者取得授权。
- **本派生版。** 本仓库是品牌清理后的派生版，**不随包分发、也不在 APK 里包含**该角色模型，因此不依赖上述授权。本页保留它只是为了记下原始许可权属与可核来源，便于溯源和排除。
- **未验证。** 正式 APK 是否真的不含该模型尚未检查（本文落盘时还没有可核的正式 APK 结果）；等声明落盘并在正式 APK 上核实后，再决定历史源文档的去留。

## 第三方声明

第三方的代码、字体、图标和运行时组件见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。上游项目、作者与素材来源的归属不得删除。

## 端上语音模型

语音通话的判停模型放在 `app/android/app/src/main/assets/speech/`，随 APK 打包，按各自的许可证使用，不受上面的品牌素材限制。
要重新下载并校验，运行 `python3 app/tool/fetch_speech_models.py`。

| 文件 / 版本 | 固定来源 | SHA256 | 许可 |
|---|---|---|---|
| `silero_vad.onnx` / Silero VAD v6.2 | [snakers4/silero-vad, be95df9](https://raw.githubusercontent.com/snakers4/silero-vad/be95df9152c0d7618fa1edfeb296fc3dae32376f/src/silero_vad/data/silero_vad.onnx) | `1a153a22f4509e292a94e67d6f9b85e8deb25b4988682b7e174c65279d8788e3` | MIT；同目录 `silero-LICENSE.txt` |
| `smart-turn-v3.2-cpu.onnx` / smart-turn v3.2 int8 | [pipecat-ai/smart-turn-v3, f766f81](https://huggingface.co/pipecat-ai/smart-turn-v3/resolve/f766f81d3cfdf7737ac64aad813d91bbfd56bf93/smart-turn-v3.2-cpu.onnx) | `2bb026316b14a660486a75b1733cd3fbab8c2fd0314dc9af7be49f8cca967e4f` | BSD-2-Clause；同目录 `smart-turn-LICENSE.txt` |

前端按 [smart-turn 的官方推理示例](https://github.com/pipecat-ai/smart-turn/blob/main/inference.py)
使用 Whisper 8 秒特征，含补齐后的波形标准化 `do_normalize=True`。
Android / JVM 的 ONNX Runtime 均固定 1.27.0（MIT）。
