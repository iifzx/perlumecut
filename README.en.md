# PerlumeCut

**A native video editor for HarmonyOS tablets.** Multi-track timeline, captions, color grading,
effects and 4K export — all done on the device.

![AppGallery](https://img.shields.io/badge/AppGallery-1.0.0-CF0A2C)
![HarmonyOS](https://img.shields.io/badge/HarmonyOS-6.0%2B-2E7D32)
![Rust](https://img.shields.io/badge/Rust-2024-DEA584?logo=rust&logoColor=white)
![Slint](https://img.shields.io/badge/UI-Slint%201.18-6E4AFF)
![License](https://img.shields.io/badge/license-AGPL--3.0--or--later-3DA639)

[简体中文](README.md) · English

![PerlumeCut 1.0.0](docs/screenshots/00-hero.webp)

## Download

PerlumeCut 1.0.0 is available on **Huawei AppGallery** (package `com.perlumecut.editor`,
HarmonyOS 6.0+ tablets). Search for “PerlumeCut” in AppGallery to install, or open the
[store page](https://appgallery.huawei.com/app/detail?id=com.perlumecut.editor) directly;
updates are handled by the store.

This repository contains the HarmonyOS port and build project behind that release, licensed
under AGPL-3.0-or-later. The store build corresponds to tag
[`v1.0.0`](https://github.com/iifzx/perlumecut/releases/tag/v1.0.0).

## Features

- **Multi-track timeline**: separate video, audio, text and sticker tracks; snapping, ripple delete, speed curves, keyframes, frame-accurate stepping.
- **Picture**: transitions, filters, curve-based color grading, masks and blend modes, picture-in-picture, stabilization, background removal.
- **Text and sound**: title presets, caption styles, on-device Whisper speech recognition, vocal separation, upscaling, voiceover recording, system TTS.
- **Export**: 1080p / 4K, H.264 / HEVC, adjustable bitrate and frame rate; hardware encode/decode, 4K / HDR decode with tone mapping.
- **Native HarmonyOS**: ArkUI shell, immersive glass materials, system status bar and Live View, system file and photo pickers.
- **Local first**: no account, ads, analytics or crash reporting; network is used only to download models or check the version.

| Home | Editor |
| --- | --- |
| ![Home](docs/screenshots/01-home.jpg) | ![Editor](docs/screenshots/02-editor.jpg) |
| **Export** | **Appearance** |
| ![Export](docs/screenshots/03-export.jpg) | ![Appearance](docs/screenshots/04-appearance.jpg) |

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

The UI ships with 26 languages, follows the system locale, and can be overridden in Settings.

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
machine-specific signing config (`.gitignore` already covers them).

The details and pitfalls are in `docs/` (Chinese): toolchain in `docs/02`, FFmpeg in `docs/03`,
engine on device in `docs/04`, hardware codecs in `docs/06`.

## Not in the repository

Only source is kept here. These are rebuilt or supplied locally:

| Missing | How to provide it |
| --- | --- |
| `concat-upstream/` (upstream Concat tree) | Clone the upstream repo to the repository root as `concat-upstream`; `[patch.crates-io]` in `port/engine/Cargo.toml` points at its `src/patches/` |
| `port/vendor/ffmpeg/` (OHOS FFmpeg prefix, ~190 MB) | Run `port/tools/ffmpeg-ohos.sh`; output goes to `port/vendor/ffmpeg/aarch64-linux-ohos`, point `FFMPEG_DIR` at it |
| `port/vendor/whisper/` (whisper.cpp source and static libs) | Put whisper.cpp under `port/vendor/whisper/whisper.cpp`, then run `port/tools/build-whisper-ohos.sh` |
| `projects/prebuilt/` (`libconcat_harmony.so`, `libconcat_ohos.so`, `ort/`) | Build from the Rust workspace; CMake copies them into the package |
| Test videos and onnx models under `port/testdata/` and `**/rawfile/` | Large test assets, unrelated to the source; use your own media |

## Privacy

Everything is edited on the device; media, projects and captions are never uploaded. The only
permissions are network (model download / version check), microphone (voiceover) and background
tasks (export). See [PRIVACY.md](PRIVACY.md) (Chinese).

## License

[AGPL-3.0-or-later](LICENSE). This repository contains and links Concat (Copyright (C) Jareer
Abdullah and Concat contributors, AGPL-3.0-or-later); Slint is combined under GPL-3.0-only;
FFmpeg is statically linked under LGPL-2.1-or-later. Third-party components and versions are
listed in [NOTICE](NOTICE); the full license text is in [LICENSE](LICENSE).

Under AGPL-3.0 section 13, anyone who uses this application (including over a network) is entitled
to the corresponding source: that source is this repository, and AppGallery 1.0.0 corresponds to
tag `v1.0.0`.

## Contributing

Please open an [issue](https://github.com/iifzx/perlumecut/issues) for bugs and ideas, and read
[CONTRIBUTING.md](CONTRIBUTING.md) before sending code. Report security issues privately as
described in [SECURITY.md](SECURITY.md).
