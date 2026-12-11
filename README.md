# PerlumeCut

**鸿蒙平板上的原生视频剪辑器。** 多轨时间线、字幕、调色、特效与 4K 导出，全部在这台设备上完成。

![AppGallery](https://img.shields.io/badge/AppGallery-1.0.0-CF0A2C)
![HarmonyOS](https://img.shields.io/badge/HarmonyOS-6.0%2B-2E7D32)
![Rust](https://img.shields.io/badge/Rust-2024-DEA584?logo=rust&logoColor=white)
![Slint](https://img.shields.io/badge/UI-Slint%201.18-6E4AFF)
![License](https://img.shields.io/badge/license-AGPL--3.0--or--later-3DA639)

[简体中文](README.md) · [English](README.en.md)

![PerlumeCut 1.0.0](docs/screenshots/00-hero.webp)

## 下载

PerlumeCut 1.0.0 已在**华为应用市场（AppGallery）**上架，包名 `com.perlumecut.editor`，
支持 HarmonyOS 6.0 及以上的平板。在应用市场搜索「PerlumeCut」即可安装，或直接打开
[应用市场详情页](https://appgallery.huawei.com/app/detail?id=com.perlumecut.editor)；更新由应用市场负责。

本仓库是与商店版本对应的鸿蒙移植源码与构建工程，按 AGPL-3.0-or-later 发布。发布快照见 tag
[`v1.0.0`](https://github.com/iifzx/perlumecut/releases/tag/v1.0.0)。

## 功能

- **多轨时间线**：视频、音频、文字、贴纸分轨编辑；吸附、ripple 删除、变速曲线、关键帧、逐帧步进。
- **画面**：转场、滤镜、曲线调色、蒙版与混合模式、画中画、防抖、移除背景。
- **文字与声音**：标题模板、字幕样式、Whisper 本地语音识别、人声分离、画质增强、旁白录制、系统 TTS。
- **导出**：1080p / 4K，H.264 / HEVC，码率与帧率可调；硬件编解码，4K / HDR 解码与色调映射。
- **原生鸿蒙**：ArkUI 外壳、沉浸光效材质、系统状态栏与实况窗、系统文件与相册选择器。
- **本地优先**：无账号、无广告、无埋点、无崩溃上报；只有下载模型或查看版本时才会联网。

| 首页 | 编辑器 |
| --- | --- |
| ![首页](docs/screenshots/01-home.jpg) | ![编辑器](docs/screenshots/02-editor.jpg) |
| **导出** | **外观** |
| ![导出](docs/screenshots/03-export.jpg) | ![外观](docs/screenshots/04-appearance.jpg) |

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

界面支持 26 种语言，跟随系统语言，也可在设置里手选。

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

细节与坑位都在 `docs/`：工具链见 `docs/02`，FFmpeg 见 `docs/03`，引擎上机见 `docs/04`，硬编解码见 `docs/06`。

## 仓库里没有的东西

源码仓库只放源码。下面这些按需重新生成或自行准备：

| 缺什么 | 怎么补 |
| --- | --- |
| `concat-upstream/`（上游 Concat 源码树） | 把上游仓库克隆到仓库根、目录名用 `concat-upstream`：`port/engine/Cargo.toml` 的 `[patch.crates-io]` 直接引用它的 `src/patches/`（wgpu-hal、fontique、cpal 等），路径必须对得上 |
| `port/vendor/ffmpeg/`（OHOS 交叉构建的 FFmpeg prefix，约 190 MB） | 跑 `port/tools/ffmpeg-ohos.sh`，产物默认落在 `port/vendor/ffmpeg/aarch64-linux-ohos`；构建时用 `FFMPEG_DIR` 指过去 |
| `port/vendor/whisper/`（whisper.cpp 源码与静态库） | 把 whisper.cpp 源码放到 `port/vendor/whisper/whisper.cpp`，再跑 `port/tools/build-whisper-ohos.sh` |
| `projects/prebuilt/`（`libconcat_harmony.so`、`libconcat_ohos.so`、`ort/`） | 由 Rust 工作区编出，见上节；CMake 会把它们拷进安装包 |
| `port/testdata/`、`**/rawfile/` 里的测试视频与 onnx 模型 | 测试资产，体积大且与源码无关，用自备素材即可 |

## 隐私

应用在本机完成全部剪辑，不上传素材、工程或字幕。权限只有网络（下载模型 / 查看版本）、
麦克风（旁白录制）与后台任务（导出期间）。完整说明见 [PRIVACY.md](PRIVACY.md)。

## 许可证

[AGPL-3.0-or-later](LICENSE)。本仓库包含并链接 Concat（Copyright (C) Jareer Abdullah and
Concat contributors，AGPL-3.0-or-later）；Slint 以 GPL-3.0-only 与本作品结合；FFmpeg 为
LGPL-2.1-or-later 静态链接。第三方组件、版本与对应源码见 [NOTICE](NOTICE)，完整许可证文本见 [LICENSE](LICENSE)。

依 AGPL-3.0 第 13 条，使用本应用（包括通过网络使用）的人有权获得对应源码：源码即本仓库，
商店发布的 1.0.0 对应 tag `v1.0.0`。

## 参与

问题与建议请开 [Issue](https://github.com/iifzx/perlumecut/issues)；提交代码前请读
[CONTRIBUTING.md](CONTRIBUTING.md)。安全问题请按 [SECURITY.md](SECURITY.md) 私下报告。
