<div align="center">
  <img src="AppIcon/PerlumeCut-AppIcon-store-1024.png" width="100" alt="PerlumeCut" />
  <h1>PerlumeCut</h1>
  <p><b>A native video editor for HarmonyOS tablets.</b><br />Multi-track timeline, captions, color grading, effects and 4K export — all done on the device.</p>
  <p>
    <a href="https://appgallery.huawei.com/app/detail?id=com.perlumecut.editor">AppGallery</a> ·
    <a href="https://iifzx.github.io/perlumecut/">Website</a> ·
    <a href="#features">Features</a> ·
    <a href="#posters">Posters</a> ·
    <a href="#architecture">Architecture</a> ·
    <a href="#building-from-source">Build</a> ·
    <a href="#models">Models</a> ·
    <a href="docs/README.md">Porting log</a> ·
    <a href="docs/FAQ.md">FAQ</a> ·
    <a href="CONTRIBUTING.md">Contributing</a>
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
  <p><a href="README.md">简体中文</a> · English</p>
</div>

> **Status**: 1.0.0 is live (2026-12-11) and maintained. HarmonyOS 6.0+ tablets.

<a href="https://iifzx.github.io/perlumecut/"><img src="docs/screenshots/hero-banner.webp" alt="PerlumeCut 1.0.0 — an editing desk inside a tablet" /></a>

## Why PerlumeCut

- **The whole workflow, no desktop detour**: multi-track timeline, captions, grading, transitions, masks, picture-in-picture and export all happen on the tablet.
- **Local first**: media, projects and captions never leave the device. No account, ads, analytics or crash reporting; the network is used only when you import a model or check the version.
- **Native HarmonyOS, not a web wrapper**: an ArkUI shell handles system capabilities, the Rust engine renders the Slint UI and composites, `OH_AVCodec` handles hardware codecs, and tablet orientation, status bar and cutout insets follow platform conventions.

## Download

PerlumeCut 1.0.0 is available on **Huawei AppGallery** (package `com.perlumecut.editor`,
HarmonyOS 6.0+ tablets).

- [Open the AppGallery page](https://appgallery.huawei.com/app/detail?id=com.perlumecut.editor)
- Or search for “PerlumeCut” in AppGallery on the tablet

Updates are handled by the store. This repository contains the HarmonyOS port and build project
behind that release, licensed under AGPL-3.0-or-later; the snapshot is tag
[`v1.0.0`](https://github.com/iifzx/perlumecut/releases/tag/v1.0.0).

## Models

Models are not bundled and no download source is preset. The six Whisper files are available from
the [`whisper-models-v1`](https://github.com/iifzx/perlumecut/releases/tag/whisper-models-v1) release;
paste a direct link into the app's model import field. For example, the recommended multilingual
Base model:

```text
https://github.com/iifzx/perlumecut/releases/download/whisper-models-v1/ggml-base.bin
```

Upstream links, sizes, SHA-256 values and install notes for the other models are collected in
[Model downloads](docs/MODELS.md) (Chinese).

In 1.0.0 only speech-recognition models have an in-app import row (“download from this address” /
“choose a downloaded model file”); the other models have no import UI. See the availability table
at the top of that page.

## Features

- **Multi-track timeline**: separate video, audio, text and sticker tracks; snapping, ripple delete, speed curves, keyframes, frame-accurate stepping.
- **Picture**: transitions, filters, curve-based color grading, masks and blend modes, picture-in-picture, stabilization, background removal.
- **Text and sound**: title presets, caption styles, on-device Whisper speech recognition, vocal separation, upscaling, voiceover recording, system TTS.
- **Export**: 1080p / 4K, H.264 / HEVC, adjustable bitrate and frame rate; hardware encode/decode, 4K / HDR decode with tone mapping.
- **Native HarmonyOS**: ArkUI shell, immersive glass materials, system status bar and Live View, system file and photo pickers.
- **Local first**: no account, ads, analytics or crash reporting; models are imported on demand.
- **26 UI languages**: follows the system locale, with a manual override in Settings.

## Posters

<p align="center">
  <a href="https://iifzx.github.io/perlumecut/#posters"><img src="docs/screenshots/poster-01-home.webp" width="22%" alt="Home poster: pick up where you left off" /></a>
  <a href="https://iifzx.github.io/perlumecut/#posters"><img src="docs/screenshots/poster-02-editor.webp" width="22%" alt="Editor poster: one timeline for the whole film" /></a>
  <a href="https://iifzx.github.io/perlumecut/#posters"><img src="docs/screenshots/poster-04-color.webp" width="22%" alt="Color poster: a turn of the wheel, a cinematic grade" /></a>
  <a href="https://iifzx.github.io/perlumecut/#posters"><img src="docs/screenshots/poster-11-export.webp" width="22%" alt="Export poster: set the numbers once, finish the film" /></a>
</p>

<p align="center"><sub>Home / Editor / Color / Export — all 20 posters are on the <a href="https://iifzx.github.io/perlumecut/#posters">website</a></sub></p>

## Architecture

The editor UI is the official [Concat](https://github.com/jub0t/Concat) Rust / Slint front end.
The HarmonyOS port connects it to OHOS windows, input and media APIs; ArkTS provides the app shell,
system capabilities and the XComponent host.

```
ArkTS shell (DevEco project / ArkUI / system capabilities)
        │  XComponent + napi
        ▼
Rust engine
├─ concat               upstream engine + Slint UI (AGPL-3.0-or-later)
├─ i-slint-backend-ohos  Slint backend for OHOS: EGL + femtovg (GPU), software fallback
├─ concat-ohos          napi cdylib: window, input, pickers, TTS, recording, crash handler
├─ concat-harmony       earlier HAP integration entry (kept)
├─ OH_AVCodec           platform hardware codecs
├─ FFmpeg               containers, mixing, resampling, software decode (LGPL build)
├─ whisper.cpp          on-device speech recognition
└─ ONNX Runtime         vocal separation, matting, upscaling
```

## Repository layout

| Path | What it is |
| --- | --- |
| `port/engine/` | Rust workspace: `crates/concat` is the upstream engine and all Slint UI; `crates/concat-harmony` and `crates/concat-ohos` are the two napi cdylib entries; `patches/` holds OHOS-specific crate patches |
| `port/hap-integration/` | Early HAP integration staging area and notes |
| `projects/` | DevEco Studio project: ArkTS shell, XComponent, permissions, icons, packaging |
| `docs/` | 156 porting log entries, numbered by stage; index in [`docs/README.md`](docs/README.md) |
| `port/tools/` | Cross-build and device scripts: `ffmpeg-ohos.sh`, `build-whisper-ohos.sh`, `ohos-toolchain.cmake`, regression drivers |
| `AppIcon/`, `PerlumeCut-Logo/` | Icon and wordmark design sources |

## Building from source

Prerequisites: DevEco Studio 6.0 (API 26 / stage model), Rust 1.93 with the
`aarch64-unknown-linux-ohos` target, the OHOS NDK (scripts default to `D:/ohos-ndk`),
Git Bash, CMake and Ninja.

1. **FFmpeg**: run `port/tools/ffmpeg-ohos.sh` and export `FFMPEG_DIR`. The build is LGPL (no `--enable-gpl` / `--enable-nonfree`); encoding and hardware decode use `OH_AVCodec`, FFmpeg handles containers, mixing, resampling and software fallback.
2. **whisper.cpp**: run `port/tools/build-whisper-ohos.sh`; static libraries land in `port/vendor/whisper/lib/ohos-arm64/`.
3. **Rust cdylibs**: in `port/engine/`, run
   `cargo build -p concat-harmony -p concat-ohos --target aarch64-unknown-linux-ohos --profile app`,
   then copy `libconcat_harmony.so` and `libconcat_ohos.so` into `projects/prebuilt/`.
4. **HAP**: open `projects/` in DevEco Studio and run `hvigorw assembleHap`, or Run to a device. With DevEco CLI installed, `devecocli build` / `devecocli run` does build, install and log capture in one command.

Signing: `projects/build-profile.json5` ships without any signing configuration. On first open,
go to **File → Project Structure → Signing Configs** and either generate an automatic signature
or fill in your own certificate, profile and `.p12`. Never commit `.p12`, `.cer`, `.p7b` or the
machine-specific signing config (`.gitignore` already covers them). The full flow and release
provenance are in [docs/SIGNING.md](docs/SIGNING.md).

The details and pitfalls are in `docs/` (Chinese): toolchain in `docs/02`, FFmpeg in `docs/03`,
engine on device in `docs/04`, hardware codecs in `docs/06`. If you get stuck, check the
[FAQ](docs/FAQ.md) and [SUPPORT](SUPPORT.md).

## Known limitations

| Limitation | Detail |
| --- | --- |
| Devices | Tablet only for now; phone and desktop layouts are not adapted |
| OS | HarmonyOS 6.0.0 or later |
| Distribution | AppGallery only; no signed package in this repository |
| Size | The install is a few hundred MB (engine, FFmpeg, fonts, runtimes) |
| Models | Not bundled and no download source is preset; the six Whisper files are in the [`whisper-models-v1`](https://github.com/iifzx/perlumecut/releases/tag/whisper-models-v1) release, and upstream links are in [Model downloads](docs/MODELS.md). 1.0.0 only has an import row for speech-recognition models |
| Cloud | No account, sync or collaboration; projects stay on the device |

## Documentation

- [Website](https://iifzx.github.io/perlumecut/): all 20 posters, interface, features and download links.
- [Porting log index](docs/README.md): 156 entries from architecture evaluation to release, with on-device data and pitfalls.
- [FAQ](docs/FAQ.md): devices, installation, models, export, building and licensing.
- [Model downloads](docs/MODELS.md): GitHub download source for Whisper plus upstream links, sizes, SHA-256 and install notes for all models (Chinese).
- [Keyboard shortcuts](docs/KEYBOARD_SHORTCUTS.md): defaults for an external keyboard and how to rebind.
- [Signing and distribution](docs/SIGNING.md): AppGallery, DevEco signing, files never to commit.
- [Translating](TRANSLATING.md): locale format, adding a language, checks.
- [Contributing](CONTRIBUTING.md): code layout, commit conventions, files not to commit.
- [Security](SECURITY.md): vulnerability reporting and supported versions.
- [Support](SUPPORT.md): what to read first, where to ask, what to include.

## Privacy

Everything is edited on the device; media, projects and captions are never uploaded. The only
permissions are network (model import / version check), microphone (voiceover) and background
tasks (export). See [PRIVACY.md](PRIVACY.md) (Chinese).

## License

[AGPL-3.0-or-later](LICENSE). This repository contains and links Concat (Copyright (C) Jareer
Abdullah and Concat contributors, AGPL-3.0-or-later); Slint is combined under GPL-3.0-only;
FFmpeg is statically linked under LGPL-2.1-or-later. Third-party components and versions are
listed in [NOTICE](NOTICE); the full license text is in [LICENSE](LICENSE).

Under AGPL-3.0 section 13, anyone who uses this application (including over a network) is entitled
to the corresponding source: that source is this repository, and AppGallery 1.0.0 corresponds to
tag `v1.0.0`.

The **PerlumeCut name and logo are not covered by AGPL**; see [TRADEMARK.md](TRADEMARK.md) for
forks, modified builds and icon use. The upstream Concat name and logo belong to Jareer Abdullah.

## Contributing

Please open an [issue](https://github.com/iifzx/perlumecut/issues) for bugs and ideas, and read
[CONTRIBUTING.md](CONTRIBUTING.md) before sending code; for UI text, read
[TRANSLATING.md](TRANSLATING.md). Report security issues privately as described in
[SECURITY.md](SECURITY.md). The
[good first issue](https://github.com/iifzx/perlumecut/labels/good%20first%20issue) label is a good
place to start.

If PerlumeCut is useful to you, a **star** helps more people find it.

## Acknowledgements

PerlumeCut stands on [Concat](https://github.com/jub0t/Concat) (Jareer Abdullah and contributors),
[Slint](https://github.com/slint-ui/slint), [FFmpeg](https://ffmpeg.org/),
[whisper.cpp](https://github.com/ggml-org/whisper.cpp),
[ONNX Runtime](https://github.com/microsoft/onnxruntime), [OpenCC](https://github.com/BYVoid/OpenCC)
and the HarmonyOS SDK. See [NOTICE](NOTICE) for the full list and versions.
