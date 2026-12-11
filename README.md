# PerlumeCut

鸿蒙（HarmonyOS NEXT）上的视频剪辑器。引擎与界面是 [Concat](https://github.com/jub0t/Concat) 的官方 Rust / Slint 实现，
本仓库是它的鸿蒙移植：Slint 跑在 OHOS 软件渲染后端上，ArkTS 只做 XComponent 承载体，
媒体读写在 Rust 侧直通 OHOS 的编解码、文件与音频接口。

仓库目前**私有**，上架准备中；按 AGPL-3.0-or-later 发布，公开后源码与商店版本一一对应。
AppGallery 的提交材料（文案、截图、图标、隐私政策、签名步骤、检查清单）在
[`dist/agc-perlumecut/`](dist/agc-perlumecut/)。

## 仓库结构

| 目录 | 是什么 |
| --- | --- |
| `port/engine/` | Rust 工作区。`crates/concat` 是官方引擎与全部 UI（Slint），`crates/concat-harmony`、`crates/concat-ohos` 是两个 napi cdylib 入口，`patches/` 是 ohos 适配的 crate 补丁（cpal 音频宿主、fontique 系统字体、软件渲染器等） |
| `port/hap-integration/` | 早期 HAP 集成暂存区与对接说明 |
| `projects/` | DevEco Studio 工程（ArkTS 壳、XComponent、权限、图标与安装包配置） |
| `docs/` | 156 篇移植日志，按阶段编号（架构评估 → 工具链 → FFmpeg → 引擎上机 → 硬编解码 → 预览 → 特效 → 上架） |
| `port/tools/` | 交叉构建与真机脚本：`ffmpeg-ohos.sh`、`build-whisper-ohos.sh`、`ohos-toolchain.cmake`、各轮 `drive*.ps1` 回归驱动 |
| `port/assets/` | 图标与术语表 |

## 没有进仓库的东西

源码仓库只放源码。下面这些按需重新生成或自行准备：

| 缺什么 | 怎么补 |
| --- | --- |
| `concat-upstream/`（上游 Concat 源码树） | 把上游仓库克隆到仓库根、目录名用 `concat-upstream`：`port/engine/Cargo.toml` 的 `[patch.crates-io]` 直接引用它的 `src/patches/`（wgpu-hal、fontique、cpal 等），路径必须对得上 |
| `port/vendor/ffmpeg/`（ohos 交叉构建的 FFmpeg prefix，约 190 MB） | 跑 `port/tools/ffmpeg-ohos.sh`，产物默认落在 `port/vendor/ffmpeg/aarch64-linux-ohos`；构建时用 `FFMPEG_DIR` 指过去 |
| `port/vendor/whisper/`（whisper.cpp 源码与静态库） | 把 whisper.cpp 源码放到 `port/vendor/whisper/whisper.cpp`，再跑 `port/tools/build-whisper-ohos.sh` |
| `projects/prebuilt/`（`libconcat_harmony.so`、`libconcat_ohos.so`、`ort/`） | 由 Rust 工作区编出，见下节；CMake 会把它们拷进安装包 |
| `port/testdata/`、`**/rawfile/` 里的测试视频与 onnx 模型 | 测试资产，体积大且与源码无关，用自备素材即可 |

## 构建

前置：DevEco Studio（API 26 / stage 模型）、Rust 1.93 与 `aarch64-unknown-linux-ohos` 目标、
OHOS NDK（脚本默认 `D:/ohos-ndk`）、Git Bash、cmake + ninja。

1. **FFmpeg**：`port/tools/ffmpeg-ohos.sh`，导出 `FFMPEG_DIR`。构建是 LGPL（无 `--enable-gpl` / `--enable-nonfree`），
   编码与硬解走 `OH_AVCodec`，FFmpeg 只负责容器、混音、重采样与冷门格式软解。
2. **whisper.cpp**：`port/tools/build-whisper-ohos.sh`，产出静态库到 `port/vendor/whisper/lib/ohos-arm64/`。
3. **Rust 两个 cdylib**：在 `port/engine/` 下
   `cargo build -p concat-harmony -p concat-ohos --target aarch64-unknown-linux-ohos --profile app`，
   把 `libconcat_harmony.so` 与 `libconcat_ohos.so` 拷进 `projects/prebuilt/`。
4. **HAP**：DevEco 打开 `projects/`，`hvigorw assembleHap`，或直接 Run 到设备。
   本机也装了 DevEco CLI（`devecocli`），命令行方便时可以用 `devecocli build` / `devecocli run`，
   构建、装包、抓日志一条命令；换机器没装的话 `npm i -g @deveco/deveco-cli@stable`。

细节与坑位都在 `docs/`：工具链见 `docs/02`，FFmpeg 见 `docs/03`，引擎上机见 `docs/04`，硬编解码见 `docs/06`。

## 许可证

AGPL-3.0-or-later。本仓库包含并链接 Concat（Copyright (C) Jareer Abdullah and Concat contributors，
AGPL-3.0-or-later）；Slint 以 GPL-3.0-only 与本作品结合；FFmpeg 为 LGPL-2.1-or-later 静态链接。
第三方组件、版本与对应源码见 [NOTICE](NOTICE)，完整许可证文本见 [LICENSE](LICENSE)。
