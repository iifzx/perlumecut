<div align="center">
  <img src="AppIcon/PerlumeCut-AppIcon-store-1024.png" width="100" alt="PerlumeCut" />
  <h1>PerlumeCut</h1>
  <p><b>鸿蒙平板上的原生视频剪辑器。</b><br />多轨时间线、字幕、调色、特效与 4K 导出，全部在这台设备上完成。</p>
  <p>
    <a href="https://appgallery.huawei.com/app/detail?id=com.perlumecut.editor">应用市场</a> ·
    <a href="https://iifzx.github.io/perlumecut/">官网</a> ·
    <a href="#功能">功能</a> ·
    <a href="#海报">海报</a> ·
    <a href="#架构">架构</a> ·
    <a href="#从源码构建">构建</a> ·
    <a href="#模型">模型</a> ·
    <a href="docs/README.md">移植日志</a> ·
    <a href="docs/FAQ.md">FAQ</a> ·
    <a href="CONTRIBUTING.md">参与</a>
  </p>
  <p>
    <img src="https://img.shields.io/badge/AppGallery-1.0.0-CF0A2C" alt="AppGallery" />
    <a href="https://iifzx.github.io/perlumecut/"><img src="https://img.shields.io/badge/site-perlumecut-C9E45B?labelColor=07070B" alt="Website" /></a>
    <img src="https://img.shields.io/github/actions/workflow/status/iifzx/perlumecut/checks.yml?label=checks" alt="Checks" />
    <img src="https://img.shields.io/github/v/release/iifzx/perlumecut?label=release" alt="Release" />
    <img src="https://img.shields.io/github/stars/iifzx/perlumecut?style=flat" alt="Stars" />
    <img src="https://img.shields.io/github/issues/iifzx/perlumecut" alt="Issues" />
    <img src="https://img.shields.io/badge/HarmonyOS-6.0%2B-2E7D32" alt="HarmonyOS" />
    <img src="https://img.shields.io/github/license/iifzx/perlumecut" alt="License" />
  </p>
  <p><a href="README.en.md">English</a> · 简体中文</p>
</div>

> **状态**：1.0.0 已上架（2026-12-11），维护中。支持 HarmonyOS 6.0 及以上的平板。

<a href="https://iifzx.github.io/perlumecut/"><img src="docs/screenshots/hero-banner.webp" alt="PerlumeCut 1.0.0 — 把剪辑台，装进平板" /></a>

## 为什么是 PerlumeCut

- **完整工作流，不转场到电脑**：多轨时间线、字幕、调色、转场、蒙版、画中画与导出都在平板上完成，工程不用来回导出。
- **本地优先**：素材、工程、字幕不上传；没有账号、广告、埋点和崩溃上报。只有你主动导入模型或查看版本时才会联网。
- **原生鸿蒙，不是套壳**：ArkUI 外壳负责系统能力，Rust 引擎跑 Slint 界面与合成，编码解码走 `OH_AVCodec`，平板横屏、状态栏与刘海避让都按系统规范处理。

## 下载

PerlumeCut 1.0.0 已在 **华为应用市场（AppGallery）** 上架，包名 `com.perlumecut.editor`，
支持 HarmonyOS 6.0 及以上的平板。

- [打开应用市场详情页](https://appgallery.huawei.com/app/detail?id=com.perlumecut.editor)
- 或在平板的应用市场里搜索「PerlumeCut」

更新由应用市场负责。本仓库是与商店版本对应的鸿蒙移植源码与构建工程，按 AGPL-3.0-or-later
发布，发布快照见 tag [`v1.0.0`](https://github.com/iifzx/perlumecut/releases/tag/v1.0.0)。

## 模型

模型不随安装包分发，也不预置下载源。Whisper 的 6 个文件可从本仓库的
[`whisper-models-v1`](https://github.com/iifzx/perlumecut/releases/tag/whisper-models-v1) Release 直接下载，
把直链粘贴到应用的模型导入框即可。例如中文推荐的 Base (Multilingual)：

```text
https://github.com/iifzx/perlumecut/releases/download/whisper-models-v1/ggml-base.bin
```

其余模型的上游链接、大小、SHA-256 和安装方式统一放在 [模型下载](docs/MODELS.md)。

1.0.0 只有语音识别模型有“从这个地址下载 / 选择已下载的模型文件”的导入入口；其余模型
没有应用内导入行，详见该页的“1.0.0 里哪些能直接用”。

## 功能

- **多轨时间线**：视频、音频、文字、贴纸分轨编辑；吸附、ripple 删除、变速曲线、关键帧、逐帧步进。
- **画面**：转场、滤镜、曲线调色、蒙版与混合模式、画中画、防抖、移除背景。
- **文字与声音**：标题模板、字幕样式、Whisper 本地语音识别、人声分离、画质增强、旁白录制、系统 TTS。
- **导出**：1080p / 4K，H.264 / HEVC，码率与帧率可调；硬件编解码，4K / HDR 解码与色调映射。
- **原生鸿蒙**：ArkUI 外壳、沉浸光效材质、系统状态栏与实况窗、系统文件与相册选择器。
- **本地优先**：无账号、无广告、无埋点、无崩溃上报；模型按需导入。
- **26 种界面语言**：跟随系统语言，也可在设置里手选。

## 海报

<p align="center">
  <a href="https://iifzx.github.io/perlumecut/#posters"><img src="docs/screenshots/poster-01-home.webp" width="22%" alt="首页海报：从最近，接着剪" /></a>
  <a href="https://iifzx.github.io/perlumecut/#posters"><img src="docs/screenshots/poster-02-editor.webp" width="22%" alt="编辑器海报：一条时间线，装下整部片" /></a>
  <a href="https://iifzx.github.io/perlumecut/#posters"><img src="docs/screenshots/poster-04-color.webp" width="22%" alt="调色海报：轮盘一转，调出电影色" /></a>
  <a href="https://iifzx.github.io/perlumecut/#posters"><img src="docs/screenshots/poster-11-export.webp" width="22%" alt="导出海报：参数调好，一次成片" /></a>
</p>

<p align="center"><sub>首页 / 编辑器 / 调色 / 导出 —— 完整 20 张海报见 <a href="https://iifzx.github.io/perlumecut/#posters">宣传站</a></sub></p>

## 架构

界面主体是官方 [Concat](https://github.com/jub0t/Concat) 的 Rust / Slint 实现，鸿蒙移植层把它接到
OHOS 的窗口、输入与媒体接口上；ArkTS 负责应用外壳、系统能力与 XComponent 承载。

```
ArkTS 外壳（DevEco 工程 / ArkUI / 系统能力）
        │  XComponent + napi
        ▼
Rust 引擎
├─ concat            官方引擎 + Slint 界面（上游代码，AGPL-3.0-or-later）
├─ i-slint-backend-ohos  Slint 的 OHOS 后端：EGL + femtovg（GPU），软件渲染保底
├─ concat-ohos        napi cdylib：窗口、输入、选择器、TTS、录音、崩溃兜底
├─ concat-harmony     早期 HAP 集成入口（保留）
├─ OH_AVCodec         系统硬编解码
├─ FFmpeg             容器、混音、重采样、冷门格式软解（LGPL 构建）
├─ whisper.cpp        本地语音识别字幕
└─ ONNX Runtime       人声分离、抠像、画质增强
```

## 仓库结构

| 目录 | 是什么 |
| --- | --- |
| `port/engine/` | Rust 工作区：`crates/concat` 是官方引擎与全部 Slint UI；`crates/concat-harmony`、`crates/concat-ohos` 是两个 napi cdylib 入口；`patches/` 是 OHOS 适配的 crate 补丁（cpal 音频宿主、fontique 系统字体、软件渲染器等） |
| `port/hap-integration/` | 早期 HAP 集成暂存区与对接说明 |
| `projects/` | DevEco Studio 工程：ArkTS 壳、XComponent、权限、图标与安装包配置 |
| `docs/` | 156 篇移植日志，按阶段编号；索引见 [`docs/README.md`](docs/README.md) |
| `port/tools/` | 交叉构建与真机脚本：`ffmpeg-ohos.sh`、`build-whisper-ohos.sh`、`ohos-toolchain.cmake`、各轮回归驱动 |
| `AppIcon/`、`PerlumeCut-Logo/` | 应用图标与字标的设计源文件 |

## 从源码构建

前置：DevEco Studio 6.0（API 26 / stage 模型）、Rust 1.93 与 `aarch64-unknown-linux-ohos` 目标、
OHOS NDK（脚本默认 `D:/ohos-ndk`）、Git Bash、CMake + Ninja。

1. **FFmpeg**：跑 `port/tools/ffmpeg-ohos.sh`，导出 `FFMPEG_DIR`。构建是 LGPL（无 `--enable-gpl` / `--enable-nonfree`），编码与硬解走 `OH_AVCodec`，FFmpeg 只负责容器、混音、重采样与冷门格式软解。
2. **whisper.cpp**：跑 `port/tools/build-whisper-ohos.sh`，产出静态库到 `port/vendor/whisper/lib/ohos-arm64/`。
3. **Rust 两个 cdylib**：在 `port/engine/` 下
   `cargo build -p concat-harmony -p concat-ohos --target aarch64-unknown-linux-ohos --profile app`，
   把 `libconcat_harmony.so` 与 `libconcat_ohos.so` 拷进 `projects/prebuilt/`。
4. **HAP**：DevEco 打开 `projects/`，`hvigorw assembleHap`，或直接 Run 到设备。装了 DevEco CLI 也可以
   `devecocli build` / `devecocli run`，构建、装包、抓日志一条命令。

关于签名：仓库里的 `projects/build-profile.json5` 不含任何签名配置。首次打开工程时在
**File → Project Structure → Signing Configs** 里勾选自动签名，或填入自己的发布证书、Profile 与 `.p12`。
`.p12`、`.cer`、`.p7b` 和本机写回的签名配置都不要提交（`.gitignore` 已排除）。
完整流程与发布来源见 [docs/SIGNING.md](docs/SIGNING.md)。

细节与坑位都在 `docs/`：工具链见 `docs/02`，FFmpeg 见 `docs/03`，引擎上机见 `docs/04`，硬编解码见 `docs/06`。
构建或签名卡住时，先看 [FAQ](docs/FAQ.md) 与 [SUPPORT](SUPPORT.md)。

## 已知限制

| 限制 | 说明 |
| --- | --- |
| 设备 | 目前只声明平板（tablet），手机与 PC 布局尚未适配 |
| 系统 | HarmonyOS 6.0.0 及以上 |
| 分发 | 只通过华为应用市场；仓库不提供签名安装包 |
| 体积 | 安装包两百多 MB，包含引擎、FFmpeg、字体与运行时 |
| 模型 | 不随安装包分发，也不预置下载源；Whisper 6 个文件可从 [`whisper-models-v1`](https://github.com/iifzx/perlumecut/releases/tag/whisper-models-v1) 直接取，其余官方链接见 [模型下载](docs/MODELS.md)，1.0.0 只有语音识别模型有导入入口 |
| 云能力 | 没有账号、云同步与协作，工程只在本机 |

## 文档

- [宣传站](https://iifzx.github.io/perlumecut/)：20 张海报、界面、功能与下载入口。
- [移植日志索引](docs/README.md)：从架构评估到上架的 156 篇记录，含真机数据与踩坑。
- [常见问题](docs/FAQ.md)：设备、安装、模型、导出、构建与许可证。
- [模型下载](docs/MODELS.md)：Whisper 的 GitHub 下载源与全部模型的上游链接、大小、SHA-256 与安装方式。
- [键盘快捷键](docs/KEYBOARD_SHORTCUTS.md)：外接键盘的默认键位与改键方式。
- [签名与分发](docs/SIGNING.md)：应用市场发布、DevEco 签名、不要提交的文件。
- [翻译指南](TRANSLATING.md)：语言包结构、新增语言与检查脚本。
- [参与指南](CONTRIBUTING.md)：代码结构、提交约定、不要提交的文件。
- [安全说明](SECURITY.md)：漏洞报告方式与支持范围。
- [获取帮助](SUPPORT.md)：提问前先看什么、在哪里问、需要附哪些信息。

## 隐私

应用在本机完成全部剪辑，不上传素材、工程或字幕。权限只有网络（导入模型 / 查看版本）、
麦克风（旁白录制）与后台任务（导出期间）。完整说明见 [PRIVACY.md](PRIVACY.md)。

## 许可证

[AGPL-3.0-or-later](LICENSE)。本仓库包含并链接 Concat（Copyright (C) Jareer Abdullah and
Concat contributors，AGPL-3.0-or-later）；Slint 以 GPL-3.0-only 与本作品结合；FFmpeg 为
LGPL-2.1-or-later 静态链接。第三方组件、版本与对应源码见 [NOTICE](NOTICE)，完整许可证文本见 [LICENSE](LICENSE)。

依 AGPL-3.0 第 13 条，使用本应用（包括通过网络使用）的人有权获得对应源码：源码即本仓库，
商店发布的 1.0.0 对应 tag `v1.0.0`。

PerlumeCut 的**名称与图标不在 AGPL 授权范围内**；修改版分发、Fork 命名与图标使用见
[TRADEMARK.md](TRADEMARK.md)。上游 Concat 的名称与图标归 Jareer Abdullah 所有。

## 参与

问题与建议请开 [Issue](https://github.com/iifzx/perlumecut/issues)；提交代码前请读
[CONTRIBUTING.md](CONTRIBUTING.md)，改界面文字请看 [TRANSLATING.md](TRANSLATING.md)。
安全问题请按 [SECURITY.md](SECURITY.md) 私下报告。
也欢迎先看 [good first issue](https://github.com/iifzx/perlumecut/labels/good%20first%20issue) 标签。

如果 PerlumeCut 对你有用，点一个 **Star** 能让更多人看到它。

## 致谢

PerlumeCut 站在这些项目上：[Concat](https://github.com/jub0t/Concat)（Jareer Abdullah 与
contributors）、[Slint](https://github.com/slint-ui/slint)、[FFmpeg](https://ffmpeg.org/)、
[whisper.cpp](https://github.com/ggml-org/whisper.cpp)、
[ONNX Runtime](https://github.com/microsoft/onnxruntime)、[OpenCC](https://github.com/BYVoid/OpenCC)
与 HarmonyOS SDK。完整清单与版本见 [NOTICE](NOTICE)。
