// SPDX-License-Identifier: AGPL-3.0-or-later
//! Concat 引擎的鸿蒙 NAPI 入口（Phase 1 点亮 + Phase 2 硬编解码基准切片）。
//!
//! render 切片移植自 concat-cli 的 `render` 子命令（AGPL-3.0-or-later，本仓库 fork）：
//! probe → 单片段时间线 → 顺序解码（导出形态）→ GPU 合成（wgpu）→ 编码。
//!
//! Phase 2：编码候选由引擎自选——`VideoCodec::WORKING` 在 ohos 上是 H.264，
//! 走 OH_AVCodec 硬编（encode/oh.rs，专利规避：编码是平台的生意）；解码走
//! OH_AVCodec 硬解（oh_decode.rs），`set_hardware_decode(true)` 打开进程级偏好。
//! 分段计时（解码/合成/编码）+ 能力探测 + 软/硬解码基准，为 docs/06 供数。

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::time::Instant;

use concat_core::animate::Track;
use concat_core::frame::Frame;
use concat_core::time::{FrameRate, Rational};
use concat_core::timeline::{Clip, ClipId, MediaRef, Timeline, Track as TimelineTrack, TrackKind};
use concat_media::audio::{AacChoice, AudioClip, mix_to_file_report};
use concat_media::encode::OhInput;
use concat_media::{
    AudioDecoder, AudioOptions, DecodeOptions, Decoder, EncodeOptions, Encoder, FrameSink,
    FrameSource, RateMode, SampleFormat, VideoCodec, set_hardware_decode,
};
use concat_render::{Compositor, Drawn, WgpuCompositor, plan_frame};
use napi_derive_ohos::napi;

/// 真机诊断：hilog 被门控，panic 与阶段轨迹落到沙箱文件（`docs/06` §M3）。
mod diag;

/// Phase 3 预览通路：XComponent surface + wgpu（docs/07）。
/// 只在 ohos 目标编译——raw-window-handle 的 OhosNdk 句柄与 OHNativeWindow
/// 都是设备侧形态，宿主构建没有它们。
#[cfg(all(target_os = "linux", target_env = "ohos"))]
mod preview;
/// VK_OHOS_native_buffer 的手写 FFI（docs/25）：把编码器的 surface buffer
/// 当外部显存导入 Vulkan，GPU 直接写进去。
#[cfg(all(target_os = "linux", target_env = "ohos"))]
mod vulkan_surface;
// AsyncTask 在 bindgen_prelude（re-export bindgen_runtime），不在根 js_values——
// napi-ohos 的根 js_values 还是 napi-rs 1.x 风格的 JsXxx 兼容层
use napi_ohos::bindgen_prelude::AsyncTask;
use napi_ohos::{Error, ScopedTask, Status};

// hilog：引擎侧错误直达系统日志（`hdc shell hilog | grep ConcutHarmony` 可查），
// 不依赖 JS 侧转发——JS 的 JSON.stringify(Error) 会吞掉 message（不可枚举）。
#[link(name = "hilog_ndk.z")]
unsafe extern "C" {
    // 注意 c_char：AArch64 ABI 的 char 是 unsigned，必须用 core::ffi::c_char
    // 而不是手写 i8（ohos target 上 c_char = u8）
    fn OH_LOG_Print(
        t: u32,
        level: u32,
        domain: u32,
        tag: *const core::ffi::c_char,
        fmt: *const core::ffi::c_char,
        ...
    ) -> i32;
}

const LOG_APP: u32 = 3;
const LOG_INFO: u32 = 4;
const LOG_ERROR: u32 = 6;

pub(crate) fn hlog(level: u32, message: &str) {
    let Ok(c_msg) = std::ffi::CString::new(message.replace('\n', " | ")) else {
        return;
    };
    let tag = c"ConcutHarmony";
    let _ = unsafe {
        OH_LOG_Print(
            LOG_APP,
            if level == 0 { LOG_INFO } else { LOG_ERROR },
            0xC0C0,
            tag.as_ptr(),
            c"%{public}s".as_ptr(),
            c_msg.as_ptr(),
        )
    };
}

fn fail(context: &str, error: impl std::fmt::Display) -> Error {
    // [v3] 部署探针：确认设备运行的是当前构建（docs/06 调试轮次）。
    let message = format!("[v3] {context}: {error}");
    hlog(1, &message);
    Error::new(Status::GenericFailure, message)
}

/// 引擎全程 `log` crate 输出接到 hilog：concat-media 的解码/编码决策日志
/// （"video decode on OH_AVCodec"）真机可见，docs/06 基准留痕全靠它。
/// napi-ohos 无内置 logger，这里装一个直通 OH_LOG_Print 的实现。
static LOGGER: HilogLogger = HilogLogger;

struct HilogLogger;

impl log::Log for HilogLogger {
    fn enabled(&self, metadata: &log::Metadata) -> bool {
        metadata.level() <= log::Level::Info
    }

    fn log(&self, record: &log::Record) {
        if self.enabled(record.metadata()) {
            let level = match record.level() {
                log::Level::Error => 1,
                _ => 0,
            };
            hlog(level, &format!("[{}] {}", record.target(), record.args()));
        }
    }

    fn flush(&self) {}
}

fn ensure_logger() {
    use std::sync::Once;
    static ONCE: Once = Once::new();
    ONCE.call_once(|| {
        // 竞争失败方用默认实现即可，set_boxed_logger 只允许一次。
        let _ = log::set_logger(&LOGGER).map(|_| log::set_max_level(log::LevelFilter::Info));
    });
    diag::install();
}

/// 进程级的硬件解码偏好：打开一次，此后每个 reader（预览、导出、缩略图）
/// 走 [`concat_media::HwPolicy::Preference`]——`hardware_wins` 按流决定：
/// 8-bit H.264 交给 FFmpeg 软解（docs/08 实测芯片慢 2.3~9.6×），
/// HEVC 等芯片更快的流才走 OH_AVCodec（硬解）。幂等，入口处调用。
fn ensure_hardware_decode() {
    ensure_logger();
    set_hardware_decode(true);
}

/// probe 的结果摘要（ArkTS 侧直接消费）。
#[napi(object)]
pub struct MediaSummary {
    /// 编解码器短名，例如 "h264"。
    pub codec: String,
    pub width: u32,
    pub height: u32,
    /// 帧率（f64，仅展示用；引擎内部全程 Rational，不回转——防帧漂移）。
    pub frame_rate: f64,
    /// 容器时长，毫秒；容器不报时为 -1。
    pub duration_ms: f64,
}

/// 打开一个媒体文件并汇总其视频流（FFmpeg 静态库在真机上的第一口呼吸）。
#[napi]
pub fn probe_media(path: String) -> Result<MediaSummary, Error> {
    ensure_hardware_decode();
    hlog(0, &format!("probe begin: {path}"));
    let info = concat_media::probe(Path::new(&path)).map_err(|e| fail("probe", e))?;
    let video = info.require_video().map_err(|e| fail("video", e))?;
    let fps = 1.0 / video.frame_rate.frame_duration().as_f64();
    let duration_ms = info.duration.map(|d| d.as_f64() * 1000.0).unwrap_or(-1.0);
    let summary = MediaSummary {
        codec: video.codec.clone(),
        width: video.width,
        height: video.height,
        frame_rate: fps,
        duration_ms,
    };
    hlog(
        0,
        &format!(
            "probe ok: {} {}x{} {}fps {}ms",
            summary.codec, summary.width, summary.height, summary.frame_rate, summary.duration_ms
        ),
    );
    Ok(summary)
}

/// OH_AVCodec 硬编/硬解的能力探测结果（Kirin 9020 真机枚举，docs/06 供数）。
#[napi(object)]
pub struct CodecCapability {
    /// 硬编 H.264 可用（尺寸被芯片接受）。
    pub encode_h264: bool,
    /// 硬编 HEVC 可用。
    pub encode_hevc: bool,
    /// 硬解 H.264 可用。
    pub decode_h264: bool,
    /// 硬解 HEVC 可用。
    pub decode_hevc: bool,
    /// 硬编 H.264 的芯片侧名字（探测成功时非空）。
    pub encoder_name: String,
    /// 单编解码器实例上限（同芯片可并发会话数）。
    pub max_instances: i32,
    /// 硬解路径的 mp4toannexb 码流过滤器是否在 FFmpeg 静态库里
    /// （OH 解码器只吃 Annex B；缺它则 MP4 流全部回落软解）。
    pub annexb_filter: bool,
    /// 探测尺寸，像素。
    pub width: u32,
    pub height: u32,
}

/// 枚举平台硬编解码对 H.264/HEVC 在 `width`x`height` 下的支持。
/// 纯能力查询，不打开任何编码器。
#[napi]
pub fn codec_capability(width: u32, height: u32) -> CodecCapability {
    let encode = |codec| concat_ohcodec_probe_encode(codec, width, height);
    let (encode_h264, encoder_name, max_instances) = encode(concat_ohcodec::Mime::Avc);
    let (encode_hevc, _, _) = encode(concat_ohcodec::Mime::Hevc);
    let decode = |mime: concat_ohcodec::Mime| {
        concat_ohcodec::VideoDecoder::hardware_support(mime, width, height).is_some()
    };
    let report = CodecCapability {
        encode_h264,
        encode_hevc,
        decode_h264: decode(concat_ohcodec::Mime::Avc),
        decode_hevc: decode(concat_ohcodec::Mime::Hevc),
        encoder_name,
        max_instances,
        annexb_filter: concat_media::annexb_filter_available(),
        width,
        height,
    };
    hlog(
        0,
        &format!(
            "capability {}x{}: enc h264={} hevc={} dec h264={} hevc={} annexb={} ({}, {} instances)",
            width,
            height,
            report.encode_h264,
            report.encode_hevc,
            report.decode_h264,
            report.decode_hevc,
            report.annexb_filter,
            report.encoder_name,
            report.max_instances
        ),
    );
    report
}

/// 能力全枚举（docs/19）：`codec_capability` 只问平台"为这个 MIME 挑的
/// 那一个实例"，4K 在 Kirin 9020 上因此被判成不支持（docs/18 §六.2）。
/// 这里改用 `OH_AVCodec_GetCapabilityList` 把每个 MIME 的所有实例摊开，
/// 逐个报尺寸/帧率范围、profile→level、输出像素格式，并对 4K/1440p/1080p
/// 三档做 `IsVideoSizeSupported` 与 `AreVideoSizeAndFrameRateSupported` 探针。
fn capability_report(label: &str, codec_type: core::ffi::c_int) -> (String, usize, usize) {
    let list = concat_ohcodec::capability_list(codec_type);
    let hardware = list.iter().filter(|cap| cap.hardware).count();
    let mut out = format!(
        "[{label}] {} 个（HW {hardware} / SW {}）\n",
        list.len(),
        list.len() - hardware
    );
    for (index, cap) in list.iter().enumerate() {
        let kind = if cap.hardware { "HW" } else { "SW" };
        out.push_str(&format!(
            "#{} {} · {} · secure={} · inst={}\n",
            index + 1,
            cap.name,
            kind,
            cap.secure,
            cap.instances
        ));
        if cap.width.1 == 0 && cap.height.1 == 0 {
            out.push_str("    非视频能力（无尺寸范围）\n");
            continue;
        }
        out.push_str(&format!(
            "    mime={} 尺寸 {}..{}×{}..{}(对齐 {}×{}) 帧率 {}..{}\n",
            cap.mime,
            cap.width.0,
            cap.width.1,
            cap.height.0,
            cap.height.1,
            cap.width_alignment,
            cap.height_alignment,
            cap.frame_rate.0,
            cap.frame_rate.1
        ));
        let levels = cap
            .levels
            .iter()
            .map(|(profile, levels)| {
                format!(
                    "{profile}[{}]",
                    if levels.is_empty() {
                        "—".to_owned()
                    } else {
                        levels
                            .iter()
                            .map(ToString::to_string)
                            .collect::<Vec<_>>()
                            .join(",")
                    }
                )
            })
            .collect::<Vec<_>>()
            .join(" ");
        out.push_str(&format!(
            "    profiles {}\n    out {}\n",
            if levels.is_empty() {
                "—".to_owned()
            } else {
                levels
            },
            pixel_format_names(&cap.pixel_formats)
        ));
        let probes = cap
            .probes
            .iter()
            .map(|probe| {
                format!(
                    "{}x{}@{} 尺寸{}/帧率{}{}",
                    probe.width,
                    probe.height,
                    probe.fps,
                    if probe.size_ok { "✓" } else { "✗" },
                    if probe.size_fps_ok {
                        "✓"
                    } else if probe.size_ok {
                        "仅尺寸"
                    } else {
                        "✗"
                    },
                    if probe.fps_max > 0 {
                        format!("(fr {}..{})", probe.fps_min, probe.fps_max)
                    } else {
                        String::new()
                    }
                )
            })
            .collect::<Vec<_>>()
            .join(" | ");
        out.push_str(&format!("    探针 {probes}\n"));
    }
    (out, list.len(), hardware)
}

/// 平台所有编解码实例的能力清单，供基准页落文件（`capability-dump.txt`）。
/// 纯查询：不打开任何编解码器，也不改变引擎状态。
#[napi]
pub fn capability_dump() -> String {
    let mut out = String::from("OH_AVCodec 能力全枚举（GetCapabilityList，API 24）\n");
    let mut headline = String::new();
    for (label, codec_type) in [
        ("视频解码器", concat_ohcodec::TYPE_VIDEO_DECODER),
        ("视频编码器", concat_ohcodec::TYPE_VIDEO_ENCODER),
        ("音频解码器", concat_ohcodec::TYPE_AUDIO_DECODER),
        ("音频编码器", concat_ohcodec::TYPE_AUDIO_ENCODER),
    ] {
        let (section, total, hardware) = capability_report(label, codec_type);
        if label == "视频解码器" {
            let four_k = concat_ohcodec::capability_list(codec_type)
                .iter()
                .filter(|cap| {
                    cap.probes
                        .iter()
                        .any(|probe| probe.width == 3840 && probe.size_fps_ok)
                })
                .count();
            headline = format!(
                "capability list: 解码器 {total} 个（HW {hardware}），4K@30 可用 {four_k} 个"
            );
        }
        out.push_str(&section);
    }
    // `GetCapabilityByCategory` / `GetCapability` 到底指向谁：docs/18 的
    // "4K 无硬解"是从这单个指针读出来的，和列表并排才看得出差在哪。
    out.push_str("\n[单实例接口对照]\n");
    for mime in ["video/avc", "video/hevc"] {
        for (label, picked) in [
            ("ByCategory(HW)", concat_ohcodec::picked(mime, true)),
            ("ByCategory(SW)", concat_ohcodec::picked(mime, false)),
            ("默认", concat_ohcodec::picked_default(mime)),
        ] {
            let Some(picked) = picked else {
                out.push_str(&format!("{mime} {label}: <null>\n"));
                continue;
            };
            let sizes = ["4K", "1440p", "1080p"]
                .iter()
                .enumerate()
                .map(|(index, tag)| {
                    format!(
                        "{tag} 尺寸{}/帧率{}",
                        if picked.size_ok[index] { "✓" } else { "✗" },
                        if picked.size_fps_ok[index] {
                            "✓"
                        } else {
                            "✗"
                        }
                    )
                })
                .collect::<Vec<_>>()
                .join(" | ");
            out.push_str(&format!(
                "{mime} {label}: {} hw={} 范围 {}..{}×{}..{}\n    {sizes}\n",
                picked.name,
                picked.hardware,
                picked.width.0,
                picked.width.1,
                picked.height.0,
                picked.height.1
            ));
        }
    }
    hlog(0, &headline);
    out
}

/// 解码器开箱探针（docs/19）：同样的 4K/1080p，分别按 MIME 与按能力列表
/// 里的名字创建，逐步骤（create/configure/start）报错误码。预览侧
/// `oh_decode::Decoder::open` 把失败压成 `None`，看不出是"没实例"还是
/// "配置被拒"；这一步把两者分开。
#[napi]
pub fn decoder_probe() -> String {
    let mut out = String::from("decoder open probe（NV12，30fps 流尺寸）\n");
    for (mime, label, name) in [
        (
            concat_ohcodec::Mime::Avc,
            "avc",
            "OMX.hisi.video.decoder.avc",
        ),
        (
            concat_ohcodec::Mime::Hevc,
            "hevc",
            "OMX.hisi.video.decoder.hevc",
        ),
    ] {
        for (tag, width, height) in [("1080p", 1920u32, 1080u32), ("4K", 3840u32, 2160u32)] {
            out.push_str(&format!("\n== {label} {tag} byMime ==\n"));
            out.push_str(&concat_ohcodec::VideoDecoder::probe(
                mime, width, height, None,
            ));
            out.push_str(&format!("== {label} {tag} byName {name} ==\n"));
            out.push_str(&concat_ohcodec::VideoDecoder::probe(
                mime,
                width,
                height,
                Some(name),
            ));
        }
    }
    hlog(0, "decoder probe done");
    out
}

/// 10-bit / HDR 解码评估（docs/13）：先报平台解码器列出的 profile 与输出
/// 像素格式，再绕过图的 8-bit 门禁直接把 10-bit HEVC 流交给芯片，量
/// RGBA1010102 与 NV12 两种输出的帧数与耗时。**能力是问出来的，速度是量
/// 出来的**——两者缺一，HDR 进不进主线都只是猜。
#[napi(object)]
pub struct HdrDecodeStats {
    /// HEVC 解码器列出的 profile，名字带编号。
    pub hevc_profiles: String,
    /// HEVC 解码器列出的输出像素格式。
    pub hevc_pixel_formats: String,
    /// H.264 解码器列出的 profile（对照）。
    pub h264_profiles: String,
    /// H.264 解码器列出的输出像素格式。
    pub h264_pixel_formats: String,
    /// RGBA1010102 输出解出的帧数。
    pub rgba_frames: f64,
    /// RGBA1010102 输出总耗时，毫秒。
    pub rgba_ms: f64,
    /// RGBA1010102 每帧毫秒。
    pub rgba_per_frame_ms: f64,
    /// RGBA1010102 每帧字节（整段平均）。
    pub rgba_bytes: f64,
    /// RGBA1010102 这一路是否跑通。
    pub rgba_ok: bool,
    /// 该路的失败原因或说明。
    pub rgba_note: String,
    /// NV12 输出解出的帧数。
    pub nv12_frames: f64,
    /// NV12 输出总耗时，毫秒。
    pub nv12_ms: f64,
    /// NV12 每帧毫秒。
    pub nv12_per_frame_ms: f64,
    /// NV12 每帧字节。
    pub nv12_bytes: f64,
    /// NV12 这一路是否跑通。
    pub nv12_ok: bool,
    /// 该路的失败原因或说明。
    pub nv12_note: String,
    /// 码流尺寸。
    pub width: u32,
    pub height: u32,
    /// 结论一行。
    pub note: String,
}

fn profile_names(mime: concat_ohcodec::Mime, profiles: &[i32]) -> String {
    let name = |id: i32| -> String {
        let word = match mime {
            concat_ohcodec::Mime::Avc => match id {
                0 => "baseline",
                4 => "high",
                8 => "main",
                _ => "?",
            },
            concat_ohcodec::Mime::Hevc => match id {
                0 => "main",
                1 => "main10",
                2 => "mainstill",
                3 => "hdr10",
                4 => "hdr10+",
                _ => "?",
            },
        };
        format!("{word}({id})")
    };
    if profiles.is_empty() {
        "—".to_owned()
    } else {
        profiles
            .iter()
            .map(|id| name(*id))
            .collect::<Vec<_>>()
            .join(", ")
    }
}

fn pixel_format_names(formats: &[i32]) -> String {
    let name = |id: i32| -> String {
        match id {
            1 => "YUV420P".to_owned(),
            2 => "NV12".to_owned(),
            3 => "NV21".to_owned(),
            4 => "SURFACE".to_owned(),
            5 => "RGBA".to_owned(),
            6 => "RGBA1010102".to_owned(),
            other => format!("fmt{other}"),
        }
    };
    if formats.is_empty() {
        "—".to_owned()
    } else {
        formats
            .iter()
            .map(|id| name(*id))
            .collect::<Vec<_>>()
            .join(", ")
    }
}

struct HdrDecodeTask {
    input: PathBuf,
    frames: u64,
}

impl ScopedTask<'_> for HdrDecodeTask {
    type Output = HdrDecodeStats;
    type JsValue = HdrDecodeStats;

    fn compute(&mut self) -> Result<Self::Output, Error> {
        let hevc = concat_ohcodec::decoder_capability(concat_ohcodec::Mime::Hevc);
        let avc = concat_ohcodec::decoder_capability(concat_ohcodec::Mime::Avc);
        let (hevc_profiles, hevc_formats) = hevc
            .as_ref()
            .map(|cap| {
                (
                    profile_names(concat_ohcodec::Mime::Hevc, &cap.profiles),
                    pixel_format_names(&cap.pixel_formats),
                )
            })
            .unwrap_or_else(|| ("—".to_owned(), "—".to_owned()));
        let (avc_profiles, avc_formats) = avc
            .as_ref()
            .map(|cap| {
                (
                    profile_names(concat_ohcodec::Mime::Avc, &cap.profiles),
                    pixel_format_names(&cap.pixel_formats),
                )
            })
            .unwrap_or_else(|| ("—".to_owned(), "—".to_owned()));
        let main10 = hevc.as_ref().is_some_and(|cap| cap.profiles.contains(&1));
        let rgba = hevc
            .as_ref()
            .is_some_and(|cap| cap.pixel_formats.contains(&6));

        let hlog_note = format!(
            "hdr capability: hevc [{}] out [{}] main10={} rgba1010102={}",
            hevc_profiles, hevc_formats, main10, rgba
        );
        hlog(0, &hlog_note);

        let mut run = |format: i32| -> (bool, f64, f64, f64, f64, u32, u32, String) {
            match concat_media::bench_pixel_format(&self.input, self.frames, format) {
                Ok(bench) => (
                    bench.frames > 0,
                    bench.frames as f64,
                    bench.elapsed_ms,
                    if bench.frames > 0 {
                        bench.elapsed_ms / bench.frames as f64
                    } else {
                        0.0
                    },
                    if bench.frames > 0 {
                        bench.bytes as f64 / bench.frames as f64
                    } else {
                        0.0
                    },
                    bench.width,
                    bench.height,
                    format!(
                        "{} 帧 · {}x{} stride {} · 共 {:.1}MB",
                        bench.frames,
                        bench.width,
                        bench.height,
                        bench.stride,
                        bench.bytes as f64 / 1_048_576.0
                    ),
                ),
                Err(error) => (false, 0.0, 0.0, 0.0, 0.0, 0, 0, error.to_string()),
            }
        };
        // RGBA1010102 = 6, NV12 = 2 (OH_AVPixelFormat). The 10-bit decode
        // is asked first: if the chip refuses the format, that refusal is
        // the answer, and NV12 says whether the stream decodes at all.
        let (rgba_ok, rgba_frames, rgba_ms, rgba_per, rgba_bytes, w1, h1, rgba_note) =
            run(concat_ohcodec::ffi::pixel_format::AV_PIXEL_FORMAT_RGBA1010102);
        let (nv12_ok, nv12_frames, nv12_ms, nv12_per, nv12_bytes, w2, h2, nv12_note) =
            run(concat_ohcodec::ffi::pixel_format::AV_PIXEL_FORMAT_NV12);
        let (width, height) = if w1 > 0 { (w1, h1) } else { (w2, h2) };
        let mut notes = Vec::new();
        if !main10 {
            notes.push("HEVC 解码器未列 main10：芯片侧无 10-bit 解码路径".to_owned());
        }
        if !rgba {
            notes.push("HEVC 未列 RGBA1010102 输出：10-bit 只能经 NV12 落 8 位".to_owned());
        }
        if rgba_ok && nv12_ok {
            notes.push(format!(
                "RGBA1010102 {:.2} ms/帧 vs NV12 {:.2} ms/帧",
                rgba_per, nv12_per
            ));
        }
        // 10-bit 流走 NV12 时，芯片并不按 8-bit NV12 出缓冲：实测每帧
        // 1920×1088×3B，正是 P010 的排布（16-bit 样本），格式键却仍报
        // NV12。8-bit 的图若照 NV12 解读会错位，HDR 不能悄悄进主线。
        if nv12_ok && width > 0 && height > 0 {
            let eight_bit = width as f64 * height as f64 * 1.5;
            if nv12_bytes > eight_bit * 1.2 {
                notes.push(format!(
                    "NV12 缓冲 {:.2}MB/帧 = 8-bit NV12 的 {:.2}×（P010 排布，格式键仍报 NV12）",
                    nv12_bytes / 1_048_576.0,
                    nv12_bytes / eight_bit
                ));
            }
        }
        if notes.is_empty() {
            notes.push("能力查询与实测均无异常".to_owned());
        }
        let note = notes.join(" · ");
        Ok(HdrDecodeStats {
            hevc_profiles,
            hevc_pixel_formats: hevc_formats,
            h264_profiles: avc_profiles,
            h264_pixel_formats: avc_formats,
            rgba_frames: if rgba_ok { rgba_frames } else { 0.0 },
            rgba_ms,
            rgba_per_frame_ms: rgba_per,
            rgba_bytes,
            rgba_ok,
            rgba_note,
            nv12_frames: if nv12_ok { nv12_frames } else { 0.0 },
            nv12_ms,
            nv12_per_frame_ms: nv12_per,
            nv12_bytes,
            nv12_ok,
            nv12_note,
            width,
            height,
            note,
        })
    }

    fn resolve(
        &mut self,
        _env: &napi_ohos::Env,
        output: Self::Output,
    ) -> Result<Self::JsValue, Error> {
        Ok(output)
    }
}

/// 10-bit HEVC 直通解码（异步）：公开能力 + RGBA1010102/NV12 两路实测。
#[napi(ts_return_type = "Promise<HdrDecodeStats>")]
pub fn decode_hdr_bench(input: String, frames: u32) -> Result<AsyncTask<HdrDecodeTask>, Error> {
    hlog(0, &format!("decode_hdr_bench: {input} frames={frames}"));
    Ok(AsyncTask::new(HdrDecodeTask {
        input: PathBuf::from(input),
        frames: (frames.max(1)) as u64,
    }))
}

/// [`concat_ohcodec::VideoEncoder::hardware_support`] 的三件套打包。
fn concat_ohcodec_probe_encode(
    mime: concat_ohcodec::Mime,
    width: u32,
    height: u32,
) -> (bool, String, i32) {
    match concat_ohcodec::VideoEncoder::hardware_support(mime, width, height) {
        Some(info) => (true, info.name, info.instances),
        None => (false, String::new(), 0),
    }
}

/// 编码器开箱探针（docs/20）：docs/19 只把能力表摊开（avc/hevc 都到
/// 4096×4096，HEVC 还列了 RGBA1010102），但没有证明"表里列的 4K 与
/// 10-bit 输入真能开"。这里对 avc/hevc × 1080p/4K × NV12/RGBA/
/// RGBA1010102 逐档走 create → configure → start → stop，按 MIME 与按
/// 能力实例名两条路都试——配置被拒时错误码落在出错的那一步上。
#[napi]
pub fn encoder_probe() -> String {
    let mut out = String::from("encoder open probe（30fps，CBR 20Mbps）\n");
    let list = concat_ohcodec::capability_list(concat_ohcodec::TYPE_VIDEO_ENCODER);
    for (mime, label) in [
        (concat_ohcodec::Mime::Avc, "avc"),
        (concat_ohcodec::Mime::Hevc, "hevc"),
    ] {
        let instance = list
            .iter()
            .find(|cap| cap.mime == mime.as_str() && cap.hardware)
            .map(|cap| cap.name.clone())
            .unwrap_or_default();
        for (tag, width, height) in [("1080p", 1920u32, 1080u32), ("4K", 3840u32, 2160u32)] {
            for (format, format_label) in [
                (
                    concat_ohcodec::ffi::pixel_format::AV_PIXEL_FORMAT_NV12,
                    "NV12",
                ),
                (
                    concat_ohcodec::ffi::pixel_format::AV_PIXEL_FORMAT_RGBA,
                    "RGBA",
                ),
                (
                    concat_ohcodec::ffi::pixel_format::AV_PIXEL_FORMAT_RGBA1010102,
                    "RGBA1010102",
                ),
            ] {
                out.push_str(&format!("\n== {label} {tag} {format_label} byMime ==\n"));
                out.push_str(&concat_ohcodec::VideoEncoder::probe(
                    mime, width, height, None, format,
                ));
                if !instance.is_empty() {
                    out.push_str(&format!(
                        "== {label} {tag} {format_label} byName {instance} ==\n"
                    ));
                    out.push_str(&concat_ohcodec::VideoEncoder::probe(
                        mime,
                        width,
                        height,
                        Some(&instance),
                        format,
                    ));
                }
            }
        }
    }
    hlog(0, "encoder probe done");
    out
}

/// 编码器**吃数据**探针（docs/20）：上一步只证明 configure/start 接受这些
/// 像素格式；这一步每档推三帧合成画面，看输入口是否真收。Kirin 的 HEVC
/// 在 RGBA1010102 上 configure 通过、推第一帧就回 `input data error (10)`，
/// 与能力表的说法相反——所以"表里列了"与"能用"必须分开记。
#[napi]
pub fn encoder_push_probe() -> String {
    let mut out = String::from("encoder push probe（3 帧合成，1080p）\n");
    for (mime, label) in [
        (concat_ohcodec::Mime::Avc, "avc"),
        (concat_ohcodec::Mime::Hevc, "hevc"),
    ] {
        for (format, format_label) in [
            (
                concat_ohcodec::ffi::pixel_format::AV_PIXEL_FORMAT_NV12,
                "NV12",
            ),
            (
                concat_ohcodec::ffi::pixel_format::AV_PIXEL_FORMAT_RGBA,
                "RGBA",
            ),
            (
                concat_ohcodec::ffi::pixel_format::AV_PIXEL_FORMAT_RGBA1010102,
                "RGBA1010102",
            ),
        ] {
            out.push_str(&format!("\n== {label} 1080p {format_label} ==\n"));
            out.push_str(&concat_ohcodec::VideoEncoder::push_probe(
                mime, 1920, 1080, format,
            ));
        }
    }
    hlog(0, "encoder push probe done");
    out
}

/// 编码器 **surface 输入口** 探针（docs/21 §八.1，答案见 docs/22）：开箱
/// 只问了 configure 收不收某个像素格式，这里问的是输入口的另一头——平台
/// 实际分配的那块 buffer 是什么布局。每档按 async/sync 两种模式各走一遍
/// `configure(真实像素格式) → GetInputDescription → GetSurface →
/// Prepare/Start → RequestBuffer`，读 `BufferHandle` 的 format/stride/size；
/// sync 模式再写三帧、收包，看 surface 口能不能喂饱查询 API。
///
/// 像素格式填真实格式而不是 `SURFACE_FORMAT`：第一跑按解码侧的用法填了
/// 4，编码器日志回 "user don't set VideoPixelFormat, use default"，落到
/// RGBA，surface 是个没有消费者的队列，请求全回 NATIVE_ERROR_UNKNOWN。
/// 十位的答案在 Main10 + RGBA1010102 两档：surface 会不会收十位 RGBA。
#[napi]
pub fn encoder_surface_probe() -> String {
    let mut out = String::from("encoder surface probe（surface 布局 × 模式）\n");
    for (mime, width, height, profile, format, label) in [
        (
            concat_ohcodec::Mime::Avc,
            1920,
            1080,
            Some(concat_ohcodec::ffi::avc_profile::BASELINE),
            concat_ohcodec::ffi::pixel_format::AV_PIXEL_FORMAT_NV12,
            "H.264 1080p Baseline NV12",
        ),
        (
            concat_ohcodec::Mime::Hevc,
            1920,
            1080,
            Some(concat_ohcodec::ffi::hevc_profile::MAIN),
            concat_ohcodec::ffi::pixel_format::AV_PIXEL_FORMAT_NV12,
            "HEVC 1080p Main NV12",
        ),
        (
            concat_ohcodec::Mime::Hevc,
            1920,
            1080,
            Some(concat_ohcodec::ffi::hevc_profile::MAIN),
            concat_ohcodec::ffi::pixel_format::AV_PIXEL_FORMAT_RGBA,
            "HEVC 1080p Main RGBA8888",
        ),
        (
            concat_ohcodec::Mime::Hevc,
            1920,
            1080,
            Some(concat_ohcodec::ffi::hevc_profile::MAIN_10),
            concat_ohcodec::ffi::pixel_format::AV_PIXEL_FORMAT_RGBA1010102,
            "HEVC 1080p Main10 RGBA1010102",
        ),
        (
            concat_ohcodec::Mime::Hevc,
            3840,
            2160,
            Some(concat_ohcodec::ffi::hevc_profile::MAIN),
            concat_ohcodec::ffi::pixel_format::AV_PIXEL_FORMAT_NV12,
            "HEVC 4K Main NV12",
        ),
        (
            concat_ohcodec::Mime::Hevc,
            3840,
            2160,
            Some(concat_ohcodec::ffi::hevc_profile::MAIN_10),
            concat_ohcodec::ffi::pixel_format::AV_PIXEL_FORMAT_RGBA1010102,
            "HEVC 4K Main10 RGBA1010102",
        ),
    ] {
        out.push_str(&format!("\n==== {label} ====\n"));
        out.push_str(&concat_ohcodec::VideoEncoder::surface_probe(
            mime, width, height, profile, format, None, None, 3, false, None,
        ));
        hlog(0, &format!("surface probe {label} done"));
    }
    // 第二段：用**正确编号**覆盖格式的对照组。buffer 的格式码是
    // NATIVEBUFFER_PIXEL_FMT（RGBA_8888=12、YCBCR_420_SP=28、
    // RGBA_1010102=38、YCBCR_P010=39），不是 PixelFormat 的 3/9/10/11——
    // 上一跑把 3 当成 RGBA8888，实际是 RGB_565，拿到的 2 字节/像素就是它。
    // 这一跑看队列是否肯按 configure 的布局分配，十位在 39 那一档。
    out.push_str("\n\n==== 覆盖格式对照（正确编号）====\n");
    for (profile, width, height, label) in [
        (
            concat_ohcodec::ffi::hevc_profile::MAIN_10,
            1920u32,
            1080u32,
            "HEVC 1080p Main10",
        ),
        (
            concat_ohcodec::ffi::hevc_profile::MAIN_10,
            3840u32,
            2160u32,
            "HEVC 4K Main10",
        ),
    ] {
        for (format, format_label) in [
            (
                concat_ohcodec::ffi::buffer_format::YCBCR_420_SP,
                "NV12（24）",
            ),
            (concat_ohcodec::ffi::buffer_format::YCBCR_P010, "P010（35）"),
            (
                concat_ohcodec::ffi::buffer_format::RGBA_1010102,
                "RGBA1010102（34）",
            ),
        ] {
            out.push_str(&format!("\n---- {label} · {format_label} ----\n"));
            out.push_str(&concat_ohcodec::VideoEncoder::surface_probe(
                concat_ohcodec::Mime::Hevc,
                width,
                height,
                Some(profile),
                concat_ohcodec::ffi::pixel_format::AV_PIXEL_FORMAT_NV12,
                Some(format),
                None,
                3,
                false,
                None,
            ));
        }
    }
    out
}

/// 十位真出口（docs/22）：surface 口在 configure 与 buffer 格式**同口径**
/// 时，到底编不编得出十位。五档对照——八位基线、十位错口径（两档尺寸）、
/// 十位同口径（先 360p 后 1080p，后者单独放最后）。每档把码流写进 `dir`
/// 下的 `.h265`：合成画面只有 512 与 1023 两档灰，解回来还分不分得清就是
/// 位深的答案，不必信 configure 的自述。
///
/// 报告是**逐档落盘**的：十位同口径那一档在真机上把平台的
/// `libsurface.so` 打崩（`ProducerSurface::AddCacheLocked` 空指针，
/// docs/22 §三），进程死时函数还没返回，只有先写盘才留得下前几档。
#[napi]
pub fn encoder_surface_10bit(dir: String) -> String {
    let report = format!("{dir}/surface-10bit.txt");
    let mut out = String::from("surface 十位出口（configure 与 buffer 同口径，码流落盘）\n");
    let _ = std::fs::write(&report, &out);
    for (width, height, profile, pixel, format, slug, label) in [
        (
            1920u32,
            1080u32,
            concat_ohcodec::ffi::hevc_profile::MAIN,
            concat_ohcodec::ffi::pixel_format::AV_PIXEL_FORMAT_RGBA,
            concat_ohcodec::ffi::buffer_format::RGBA_8888,
            "8bit-1080",
            "1080p 八位基线（RGBA8888）",
        ),
        (
            1920,
            1080,
            concat_ohcodec::ffi::hevc_profile::MAIN_10,
            concat_ohcodec::ffi::pixel_format::AV_PIXEL_FORMAT_RGBA1010102,
            concat_ohcodec::ffi::buffer_format::RGBA_8888,
            "10bit-buf8-1080",
            "1080p 十位错口径（configure 十位·buffer 八位）",
        ),
        (
            3840,
            2160,
            concat_ohcodec::ffi::hevc_profile::MAIN_10,
            concat_ohcodec::ffi::pixel_format::AV_PIXEL_FORMAT_RGBA1010102,
            concat_ohcodec::ffi::buffer_format::RGBA_8888,
            "10bit-buf8-4k",
            "4K 十位错口径（configure 十位·buffer 八位）",
        ),
        (
            640,
            360,
            concat_ohcodec::ffi::hevc_profile::MAIN_10,
            concat_ohcodec::ffi::pixel_format::AV_PIXEL_FORMAT_RGBA1010102,
            concat_ohcodec::ffi::buffer_format::RGBA_1010102,
            "10bit-360p",
            "360p 十位同口径（RGBA1010102·小尺寸先探）",
        ),
        (
            1920,
            1080,
            concat_ohcodec::ffi::hevc_profile::MAIN_10,
            concat_ohcodec::ffi::pixel_format::AV_PIXEL_FORMAT_RGBA1010102,
            concat_ohcodec::ffi::buffer_format::RGBA_1010102,
            "10bit-1080",
            "1080p 十位同口径（RGBA1010102）",
        ),
    ] {
        out.push_str(&format!("\n==== {label} ====\n"));
        let _ = std::fs::write(&report, &out);
        hlog(0, &format!("surface 10-bit {slug} begin"));
        let sink = format!("{dir}/surface-{slug}.h265");
        out.push_str(&concat_ohcodec::VideoEncoder::surface_probe(
            concat_ohcodec::Mime::Hevc,
            width,
            height,
            Some(profile),
            pixel,
            Some(format),
            None,
            8,
            true,
            Some(&sink),
        ));
        let _ = std::fs::write(&report, &out);
        hlog(0, &format!("surface 10-bit {slug} done"));
    }
    out
}

/// Vulkan 扩展探测（docs/24 §二）：第 1 项要问的第一件事是"这台机器的
/// Vulkan 驱动有没有把 OH_NativeBuffer 当外部显存的口子"。ash 的绑定里
/// 没有 OHOS 扩展的结构体，但扩展名与 `vkGetDeviceProcAddr` 都能照名字
/// 查——查得到就说明驱动给了门，查不到就只剩 CPU 直写这一条退路。
#[cfg(all(target_os = "linux", target_env = "ohos"))]
#[napi]
pub fn vulkan_ext_probe() -> String {
    use ash::vk;
    let mut out = String::new();
    unsafe {
        let entry = match ash::Entry::load().or_else(|_| ash::Entry::load_from("libvulkan.so")) {
            Ok(entry) => entry,
            Err(error) => return format!("loader: {error}\n"),
        };
        out.push_str("loader: ok\n");
        let app = vk::ApplicationInfo::default().api_version(vk::make_api_version(0, 1, 1, 0));
        let create = vk::InstanceCreateInfo::default().application_info(&app);
        let instance = match entry.create_instance(&create, None) {
            Ok(instance) => instance,
            Err(error) => return out + &format!("instance: {error:?}\n"),
        };
        match entry.enumerate_instance_extension_properties(None) {
            Ok(properties) => {
                out.push_str(&format!("instance extensions: {}\n", properties.len()));
                for property in properties {
                    let name = property
                        .extension_name_as_c_str()
                        .map(|c| c.to_string_lossy().into_owned())
                        .unwrap_or_default();
                    if name.contains("OHOS") || name.contains("ohos") {
                        out.push_str(&format!("  {name}\n"));
                    }
                }
            }
            Err(error) => out.push_str(&format!("instance extensions: {error:?}\n")),
        }
        let devices = match instance.enumerate_physical_devices() {
            Ok(devices) => devices,
            Err(error) => {
                instance.destroy_instance(None);
                return out + &format!("devices: {error:?}\n");
            }
        };
        for device in devices {
            let properties = instance.get_physical_device_properties(device);
            out.push_str(&format!(
                "device: {} api {}.{}.{}\n",
                properties
                    .device_name_as_c_str()
                    .map(|c| c.to_string_lossy())
                    .unwrap_or_default(),
                vk::api_version_major(properties.api_version),
                vk::api_version_minor(properties.api_version),
                vk::api_version_patch(properties.api_version),
            ));
            let extensions = instance
                .enumerate_device_extension_properties(device)
                .unwrap_or_default();
            out.push_str(&format!("device extensions: {}\n", extensions.len()));
            for property in &extensions {
                let name = property
                    .extension_name_as_c_str()
                    .map(|c| c.to_string_lossy().into_owned())
                    .unwrap_or_default();
                if name.contains("OHOS")
                    || name.contains("ohos")
                    || name.contains("external_memory")
                    || name.contains("drm")
                {
                    out.push_str(&format!("  {name}\n"));
                }
            }
        }
        instance.destroy_instance(None);
    }
    out
}

/// surface buffer / input buffer → Vulkan 导入探针（docs/25、docs/25 §九）。
///
/// 35 整幅 native-buffer 写；36 只导入；37 写 64×64；38/39 强制
/// external-memory 整幅/局部写；40 写后 DeviceWaitIdle；41 改用编码器输入
/// buffer，绕开 surface 队列；42/43 只差导入期间是否额外持有 native-buffer 引用。
#[cfg(all(target_os = "linux", target_env = "ohos"))]
#[napi]
pub fn vulkan_surface_probe(dir: String, write: bool, probe_id: u32) -> String {
    use concat_ohcodec::ffi::{buffer_flags, hevc_profile, pixel_format};
    use concat_ohcodec::{
        BitrateMode, InputSurface, Mime, OutputEvent, OwnedNativeBuffer, SurfaceFrame, VideoConfig,
        VideoEncoder,
    };
    use std::time::Duration;

    if probe_id == 41 {
        return vulkan_input_buffer_probe(dir);
    }
    if !(35..=40).contains(&probe_id) && !matches!(probe_id, 42 | 43) {
        return format!("unknown vulkan surface probe: {probe_id}\n");
    }

    const W: u32 = 1920;
    const H: u32 = 1080;
    let partial = matches!(probe_id, 37 | 39);
    let force_external = matches!(probe_id, 38 | 39);
    let wait_idle = probe_id == 40;
    let retain_native = force_external || probe_id == 42;
    let frames: u32 = if probe_id == 35 { 7 } else { 12 };

    let mut out = String::new();
    let stem = format!("{dir}/vulkan-surface-{probe_id}");
    let report = format!("{stem}.txt");
    let sink = format!("{stem}.h265");
    let patience = Duration::from_secs(5);

    let Some(mut codec) = VideoEncoder::create(Mime::Hevc) else {
        return "create: null\n".to_owned();
    };
    let config = VideoConfig {
        mime: Mime::Hevc,
        width: W,
        height: H,
        frame_rate: 30.0,
        bitrate: 20_000_000,
        bitrate_mode: Some(BitrateMode::Cbr),
        quality: None,
        i_frame_interval: 2,
        profile: Some(hevc_profile::MAIN),
        pixel_format: pixel_format::AV_PIXEL_FORMAT_RGBA,
    };
    out.push_str(&format!(
        "[probe {probe_id} hevc {W}x{H} RGBA surface → Vulkan import partial={partial} external={force_external} wait_idle={wait_idle} retain_native={retain_native}]\n"
    ));
    if let Err(error) = codec.configure_mode(&config, true) {
        out.push_str(&format!("  configure: {error}\n"));
        return out;
    }
    out.push_str("  configure: ok\n");
    let surface: InputSurface = match codec.get_surface() {
        Ok(surface) => surface,
        Err(error) => {
            out.push_str(&format!("  get_surface: {error}\n"));
            return out;
        }
    };
    out.push_str("  get_surface: ok\n");
    let code = surface.set_geometry(W, H);
    let (read_code, got_w, got_h) = surface.geometry();
    out.push_str(&format!(
        "  geometry: set {code} · get {read_code} → {got_w}x{got_h}\n"
    ));
    let code = surface.set_format(concat_ohcodec::ffi::buffer_format::RGBA_8888);
    out.push_str(&format!("  format: set 12 (RGBA8888) · {code}\n"));
    if let Err(error) = codec.start() {
        out.push_str(&format!("  start: {error}\n"));
        return out;
    }
    out.push_str("  start: ok\n");

    let probe = unsafe { vulkan_surface::Probe::new() };
    let probe = match probe {
        Ok(probe) => probe,
        Err(error) => {
            out.push_str(&format!("  vulkan: {error}\n"));
            let _ = std::fs::write(&report, &out);
            return out;
        }
    };
    out.push_str(&format!("  vulkan: {}\n", probe.extension_note));
    if !write {
        out.push_str("  control: 只导入、不清屏（docs/25 §四 对照 a）\n");
    }
    if partial {
        out.push_str("  write: 左上 64×64，其余区域不写\n");
    }

    let mut frame: SurfaceFrame = match surface.request(patience) {
        Ok(frame) => frame,
        Err(error) => {
            out.push_str(&format!("  request: {error}\n"));
            std::mem::forget(codec);
            let _ = std::fs::write(&report, &out);
            return out;
        }
    };
    let mut profile: Option<i32> = None;
    let mut config_bytes: Option<Vec<u8>> = None;
    let mut body: Vec<u8> = Vec::new();
    let mut packets = 0u32;
    let mut bytes = 0u64;
    let mut eos = false;

    let mut total_import_ns = 0u64;
    let mut total_clear_ns = 0u64;
    let mut total_idle_ns = 0u64;
    let mut completed = 0u32;
    let mut imported_via = String::new();
    let mut images: std::collections::HashMap<i32, vulkan_surface::Imported> =
        std::collections::HashMap::new();
    let mut retained: std::collections::HashMap<i32, OwnedNativeBuffer> =
        std::collections::HashMap::new();
    let (mut imports, mut cache_hits) = (0u32, 0u32);
    for index in 0..frames {
        if index > 0 {
            out.push_str(&format!("  request {index}: begin\n"));
            let _ = std::fs::write(&report, &out);
            frame = match surface.request(patience) {
                Ok(next) => next,
                Err(error) => {
                    out.push_str(&format!("  request {index}: {error}\n"));
                    break;
                }
            };
        }
        let handle = *frame.handle();
        if index == 0 {
            out.push_str(&format!(
                "  buffer: fd={} {}x{} stride={} size={} format={} usage={:#x}\n",
                handle.fd,
                handle.width,
                handle.height,
                handle.stride,
                handle.size,
                handle.format,
                handle.usage,
            ));
        }
        let handle_ptr = frame.handle_ptr() as *mut core::ffi::c_void;
        let native = match frame.native_buffer() {
            Ok(native) => native as *mut core::ffi::c_void,
            Err(error) => {
                out.push_str(&format!("  native {index}: {error}\n"));
                break;
            }
        };
        let properties = match unsafe { probe.properties(native) } {
            Ok(properties) => properties,
            Err(error) => {
                out.push_str(&format!("  properties {index}: {error}\n"));
                break;
            }
        };
        if index == 0 {
            out.push_str(&format!(
                "  properties: allocationSize={} memoryTypeBits={:#x}\n",
                properties.allocation_size, properties.memory_type_bits
            ));
        }
        // 一块 surface buffer 只导一次：队列在固定的一圈 buffer 上轮转，
        // 每帧重新造 VkImage 既贵又会在第六次 request 时把平台的
        // ProducerSurface 打崩（docs/25 §四）。镜像留到整条流跑完再拆。
        let fd = handle.fd;
        let import_started = Instant::now();
        if !images.contains_key(&fd) {
            if retain_native {
                match frame.retain_native_buffer() {
                    Ok(native) => {
                        retained.insert(fd, native);
                    }
                    Err(error) => {
                        out.push_str(&format!("  retain {index}: {error}\n"));
                        break;
                    }
                }
            }
            let imported = unsafe {
                probe.import(
                    handle_ptr,
                    native,
                    handle.width as u32,
                    handle.height as u32,
                    ash::vk::Format::R8G8B8A8_UNORM,
                    &properties,
                    force_external,
                )
            };
            match imported {
                Ok(imported) => {
                    if images.is_empty() {
                        imported_via = imported.via.to_owned();
                        out.push_str(&format!(
                            "  import: {} · image ok · req size={} typeBits={:#x} · allocSize={} · first route {}\n",
                            imported.via,
                            imported.memory_requirements.size,
                            imported.memory_requirements.memory_type_bits,
                            imported.allocation_size,
                            imported
                                .first_refusal
                                .map_or("ok".to_owned(), |code| format!("refused {code}")),
                        ));
                    }
                    images.insert(fd, imported);
                }
                Err(error) => {
                    out.push_str(&format!("  import {index}: {error}\n"));
                    break;
                }
            }
            imports += 1;
        } else {
            cache_hits += 1;
        }
        let import_ns = import_started.elapsed().as_nanos() as u64;
        let imported = &images[&fd];
        let (clear_ns, idle_ns, sample) = if write {
            let shade = 0.10 + (index as f32) * 0.10;
            let color = [shade, 0.45, 0.80 - shade * 0.5, 1.0];
            let cleared = unsafe {
                if partial {
                    probe.clear_region(
                        imported.image,
                        handle.width as u32,
                        handle.height as u32,
                        color,
                        0,
                        0,
                        64,
                        64,
                    )
                } else {
                    probe.clear(
                        imported.image,
                        handle.width as u32,
                        handle.height as u32,
                        color,
                    )
                }
            };
            let clear_ns = match cleared {
                Ok(ns) => ns,
                Err(error) => {
                    out.push_str(&format!("  clear {index}: {error}\n"));
                    break;
                }
            };
            let idle_ns = if wait_idle {
                match unsafe { probe.wait_idle() } {
                    Ok(ns) => ns,
                    Err(error) => {
                        out.push_str(&format!("  idle {index}: {error}\n"));
                        break;
                    }
                }
            } else {
                0
            };
            // 35 保留 CPU 抽样；新增对照不映射 buffer，避免把 CPU 缓存操作
            // 混进“GPU 写是否会破坏 surface 记账”的实验。
            let sample = if probe_id == 35 {
                match frame.address() {
                    Ok(addr) => {
                        let stride = handle.stride as usize;
                        let pixel = |x: usize, y: usize| {
                            let at = unsafe { addr.add(y * stride + x * 4) };
                            let bytes = unsafe { core::slice::from_raw_parts(at, 4) };
                            format!("[{},{},{},{}]", bytes[0], bytes[1], bytes[2], bytes[3])
                        };
                        format!(
                            "{}{}{}",
                            pixel(10, 10),
                            pixel(W as usize / 2, H as usize / 2),
                            pixel(W as usize - 20, H as usize - 20)
                        )
                    }
                    Err(error) => format!("map: {error}"),
                }
            } else {
                "-".to_owned()
            };
            (clear_ns, idle_ns, sample)
        } else {
            (0, 0, "-".to_owned())
        };
        total_import_ns += import_ns;
        total_clear_ns += clear_ns;
        total_idle_ns += idle_ns;
        match frame.flush() {
            Ok(()) => {
                completed += 1;
                out.push_str(&format!(
                    "  frame {index}: import {:.2}ms · clear+wait {:.2}ms · device-idle {:.2}ms · sample {sample} · flush ok\n",
                    import_ns as f64 / 1_000_000.0,
                    clear_ns as f64 / 1_000_000.0,
                    idle_ns as f64 / 1_000_000.0,
                ));
            }
            Err(error) => {
                out.push_str(&format!("  frame {index}: flush {error}\n"));
                break;
            }
        }
        out.push('\n');
        let _ = std::fs::write(&report, &out);
        // 这一版**不在流中间取输出**。surface_probe 的 8 帧 CPU 填写能把
        // 八帧全推完，靠的就是"编码器还没开始吐包"；一取输出，consumer
        // 释放输入 buffer 的动作就会和下一次 RequestBuffer 撞上，平台的
        // ProducerSurface 在第六次请求里直接崩（docs/25 §四）。真实导出
        // 管线本来也是整段推完再在 finish 里收包，所以这里照它的形态走。
    }

    if let Err(error) = codec.notify_eos() {
        out.push_str(&format!("  eos: {error}\n"));
    }
    let drain_started = Instant::now();
    while !eos && drain_started.elapsed() < Duration::from_secs(5) {
        match codec.query_output(2_000) {
            Ok(OutputEvent::Buffer(index)) => {
                if let Some(buffer) = codec.output(index) {
                    eos = buffer.attr.flags & buffer_flags::EOS != 0;
                    let data = buffer.bytes();
                    bytes += data.len() as u64;
                    packets += 1;
                    body.extend_from_slice(data);
                }
            }
            Ok(OutputEvent::StreamChanged) => {
                if let Some(description) = codec.output_description() {
                    profile = description.profile.or(profile);
                    if description.codec_config.is_some() {
                        config_bytes = description.codec_config;
                    }
                }
            }
            Err(concat_ohcodec::Error::TryAgain) => std::thread::sleep(Duration::from_millis(2)),
            Err(error) => {
                out.push_str(&format!("  output: {error}\n"));
                break;
            }
        }
    }
    let mut all = Vec::new();
    if let Some(config) = config_bytes {
        all.extend_from_slice(&config);
    }
    all.extend_from_slice(&body);
    let file_note = match std::fs::write(&sink, &all) {
        Ok(()) => format!("{} bytes", all.len()),
        Err(error) => format!("write failed: {error}"),
    };
    let measured = completed.max(1) as f64;
    out.push_str(&format!(
        "\n  probe {probe_id}: {} · 完成 {completed}/{frames} 帧 · 导入 {imports} 块 · 复用 {cache_hits} 次 · 平均 import {:.2}ms/帧 · clear+wait {:.2}ms/帧 · device-idle {:.2}ms/帧\n  packets: {packets} · bytes: {bytes} · eos {eos} · profile {} · sink {sink} ({file_note})\n",
        if imported_via.is_empty() { "-" } else { &imported_via },
        total_import_ns as f64 / 1_000_000.0 / measured,
        total_clear_ns as f64 / 1_000_000.0 / measured,
        total_idle_ns as f64 / 1_000_000.0 / measured,
        profile.map_or("-".to_owned(), |value| value.to_string()),
    ));
    let _ = codec.stop();
    drop(frame);
    drop(surface);
    let _ = std::fs::write(&report, &out);
    // 先拆 Vulkan 视图，再放掉为导入额外持有的 native-buffer 引用。
    for (_, imported) in images.drain() {
        unsafe { probe.drop_image(&imported) };
    }
    retained.clear();
    hlog(0, &format!("vulkan surface probe: {} packets", packets));
    out
}

#[cfg(all(target_os = "linux", target_env = "ohos"))]
unsafe fn wrap_wgpu_input(
    device: &concat_render::wgpu::Device,
    probe: &vulkan_surface::Probe,
    imported: vulkan_surface::Imported,
    native: concat_ohcodec::OwnedNativeBuffer,
    width: u32,
    height: u32,
    format: concat_render::wgpu::TextureFormat,
) -> Result<concat_render::wgpu::Texture, String> {
    let Some(hal_device) = (unsafe { device.as_hal::<wgpu_hal::api::Vulkan>() }) else {
        let vk_device = probe.device.clone();
        unsafe {
            vk_device.destroy_image(imported.image, None);
            if let Some(memory) = imported.memory {
                vk_device.free_memory(memory, None);
            }
        }
        drop(native);
        return Err("wgpu: not a Vulkan device".to_owned());
    };
    let desc = concat_render::wgpu::TextureDescriptor {
        label: Some("concat encoder input"),
        size: concat_render::wgpu::Extent3d {
            width,
            height,
            depth_or_array_layers: 1,
        },
        mip_level_count: 1,
        sample_count: 1,
        dimension: concat_render::wgpu::TextureDimension::D2,
        format,
        usage: concat_render::wgpu::TextureUsages::RENDER_ATTACHMENT,
        view_formats: &[],
    };
    let hal_desc = wgpu_hal::TextureDescriptor {
        label: Some("concat encoder input"),
        size: desc.size,
        mip_level_count: desc.mip_level_count,
        sample_count: desc.sample_count,
        dimension: desc.dimension,
        format: desc.format,
        usage: wgpu_types::TextureUses::COLOR_TARGET,
        memory_flags: wgpu_hal::MemoryFlags::empty(),
        view_formats: Vec::new(),
    };
    let image = imported.image;
    let memory = imported.memory;
    let vk_device = probe.device.clone();
    let drop: wgpu_hal::DropCallback = Box::new(move || {
        // SAFETY: wgpu calls this only after its last use of the image; the
        // borrowed Vulkan device remains alive in the compositor.
        unsafe {
            vk_device.destroy_image(image, None);
            if let Some(memory) = memory {
                vk_device.free_memory(memory, None);
            }
        }
        drop(native);
    });
    let hal_texture = unsafe {
        hal_device.texture_from_raw(
            image,
            &hal_desc,
            Some(drop),
            wgpu_hal::vulkan::TextureMemory::External,
        )
    };
    let texture = unsafe {
        device.create_texture_from_hal::<wgpu_hal::api::Vulkan>(
            hal_texture,
            &desc,
            concat_render::wgpu::TextureUses::UNINITIALIZED,
        )
    };
    Ok(texture)
}

#[cfg(all(target_os = "linux", target_env = "ohos"))]
struct SharedNv12Import {
    device: ash::Device,
    y_image: ash::vk::Image,
    uv_image: ash::vk::Image,
    memory: ash::vk::DeviceMemory,
    native: Option<concat_ohcodec::OwnedNativeBuffer>,
}

#[cfg(all(target_os = "linux", target_env = "ohos"))]
impl Drop for SharedNv12Import {
    fn drop(&mut self) {
        unsafe {
            self.device.destroy_image(self.y_image, None);
            self.device.destroy_image(self.uv_image, None);
            self.device.free_memory(self.memory, None);
        }
        let _ = self.native.take();
    }
}

#[cfg(all(target_os = "linux", target_env = "ohos"))]
unsafe fn wrap_wgpu_nv12_inputs(
    device: &concat_render::wgpu::Device,
    probe: &vulkan_surface::Probe,
    imported: vulkan_surface::ImportedNv12,
    native: concat_ohcodec::OwnedNativeBuffer,
    stride: u32,
    height: u32,
) -> Result<(concat_render::wgpu::Texture, concat_render::wgpu::Texture), String> {
    let Some(hal_device) = (unsafe { device.as_hal::<wgpu_hal::api::Vulkan>() }) else {
        unsafe {
            probe.device.destroy_image(imported.y_image, None);
            probe.device.destroy_image(imported.uv_image, None);
            probe.device.free_memory(imported.memory, None);
        }
        drop(native);
        return Err("wgpu: not a Vulkan device".to_owned());
    };
    let shared = std::sync::Arc::new(SharedNv12Import {
        device: probe.device.clone(),
        y_image: imported.y_image,
        uv_image: imported.uv_image,
        memory: imported.memory,
        native: Some(native),
    });
    let storage = device
        .features()
        .contains(concat_render::wgpu::Features::TEXTURE_ADAPTER_SPECIFIC_FORMAT_FEATURES);
    let wrap = |image: ash::vk::Image,
                width: u32,
                height: u32,
                format: concat_render::wgpu::TextureFormat| {
        let desc = concat_render::wgpu::TextureDescriptor {
            label: Some("concat encoder NV12 plane"),
            size: concat_render::wgpu::Extent3d {
                width,
                height,
                depth_or_array_layers: 1,
            },
            mip_level_count: 1,
            sample_count: 1,
            dimension: concat_render::wgpu::TextureDimension::D2,
            format,
            usage: concat_render::wgpu::TextureUsages::RENDER_ATTACHMENT
                | if storage {
                    concat_render::wgpu::TextureUsages::STORAGE_BINDING
                } else {
                    concat_render::wgpu::TextureUsages::empty()
                },
            view_formats: &[],
        };
        let hal_desc = wgpu_hal::TextureDescriptor {
            label: Some("concat encoder NV12 plane"),
            size: desc.size,
            mip_level_count: desc.mip_level_count,
            sample_count: desc.sample_count,
            dimension: desc.dimension,
            format: desc.format,
            usage: wgpu_types::TextureUses::COLOR_TARGET
                | if storage {
                    wgpu_types::TextureUses::STORAGE_WRITE_ONLY
                } else {
                    wgpu_types::TextureUses::empty()
                },
            memory_flags: wgpu_hal::MemoryFlags::empty(),
            view_formats: Vec::new(),
        };
        let held = std::sync::Arc::clone(&shared);
        let drop: wgpu_hal::DropCallback = Box::new(move || drop(held));
        let hal_texture = unsafe {
            hal_device.texture_from_raw(
                image,
                &hal_desc,
                Some(drop),
                wgpu_hal::vulkan::TextureMemory::External,
            )
        };
        unsafe {
            device.create_texture_from_hal::<wgpu_hal::api::Vulkan>(
                hal_texture,
                &desc,
                concat_render::wgpu::TextureUses::UNINITIALIZED,
            )
        }
    };
    let y = wrap(
        imported.y_image,
        stride,
        height,
        concat_render::wgpu::TextureFormat::R8Unorm,
    );
    let uv = wrap(
        imported.uv_image,
        stride / 2,
        height / 2,
        concat_render::wgpu::TextureFormat::Rg8Unorm,
    );
    Ok((y, uv))
}

#[cfg(all(target_os = "linux", target_env = "ohos"))]
/// 一帧已经交给 GPU、还没交给编码器的外部输入槽（docs/28 §一）：流水化时
/// 它留在飞，下一帧提交后再等、再推。
struct PendingExternal {
    frame_index: u64,
    index: u32,
    native: *mut concat_ohcodec::ffi::OH_NativeBuffer,
    /// 推给编码器的字节数：RGBA 是槽的容量，NV12 是画面本身（docs/29）。
    bytes: usize,
    submission: concat_render::wgpu::SubmissionIndex,
}

#[cfg(all(target_os = "linux", target_env = "ohos"))]
/// 编码器的一路外部输入：RGBA（四字节一像素）或 NV12（Y 与 UV 两个平面
/// 挂在同一块 native buffer 上，GPU 一次画进去，docs/29）。
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum ExternalFormat {
    Rgba,
    Nv12,
}

#[cfg(all(target_os = "linux", target_env = "ohos"))]
/// 一个输入槽导入的纹理。NV12 的槽导入成 Y(R8) 与 UV(Rg8) 两块图像，
/// 共用同一块 native buffer 内存；槽换了缓冲就要重新导入。
struct CachedExternal {
    texture: concat_render::wgpu::Texture,
    texture_uv: Option<concat_render::wgpu::Texture>,
    /// NV12：导入时用的 native buffer。
    native: *mut concat_ohcodec::ffi::OH_NativeBuffer,
    /// NV12：行跨距（字节），即 Y 图像的宽。
    stride: u32,
    /// NV12：推给编码器的画面字节数（`w * h * 3 / 2`）。
    bytes: usize,
}

#[cfg(all(target_os = "linux", target_env = "ohos"))]
struct ExternalRenderer {
    probe: vulkan_surface::Probe,
    images: std::collections::HashMap<u32, CachedExternal>,
    /// 流水化时留在飞的上一帧：下一帧提交后再结账（docs/28 §一）。
    pending: Option<PendingExternal>,
    /// 是否把 `poll(Wait)` 挪到下一帧开头。假即旧行为：提交后当场等。
    pipeline: bool,
    /// 喂的是 RGBA 还是 NV12。
    format: ExternalFormat,
    /// NV12 的两块平面是否可走单次 compute dispatch。设备不支持 R8/Rg8
    /// storage texture 时是 false，保留两次 render pass；A/B 也可强制它为
    /// false，在同一台设备上把两条转换路径并排比（docs/37）。
    nv12_storage: bool,
}

#[cfg(all(target_os = "linux", target_env = "ohos"))]
struct ExternalFrameTiming {
    submit_ms: f64,
    /// 等 GPU 的时间。流水化后它记的是"上一帧"的等待，落在这一帧的账上，
    /// 总量不变（docs/28 §二）。
    wait_ms: f64,
    encode_ms: f64,
    /// "提"里等编码器给出空闲输入槽的时间（`query_input`）。
    slot_query_ms: f64,
    /// "提"里取这个槽 native buffer 与容量的时间。
    slot_native_ms: f64,
}

#[cfg(all(target_os = "linux", target_env = "ohos"))]
impl ExternalRenderer {
    fn new(
        compositor: &WgpuCompositor,
        encoder: &Encoder,
        pipeline: bool,
        format: ExternalFormat,
        force_compute: bool,
    ) -> Result<Self, String> {
        let available = match format {
            ExternalFormat::Rgba => encoder.external_rgba_available(),
            ExternalFormat::Nv12 => encoder.external_nv12_available(),
        };
        if !available {
            return Err(match format {
                ExternalFormat::Rgba => "the encoder does not take external RGBA".to_owned(),
                ExternalFormat::Nv12 => "the encoder does not take external NV12".to_owned(),
            });
        }
        let probe = unsafe { vulkan_surface::Probe::from_wgpu(compositor.device()) }?;
        let nv12_storage = matches!(format, ExternalFormat::Nv12)
            && force_compute
            && compositor.supports_nv12_storage_textures();
        Ok(Self {
            probe,
            images: std::collections::HashMap::new(),
            pending: None,
            pipeline,
            format,
            nv12_storage,
        })
    }

    /// 把留在飞的那一帧等掉并推给编码器，返回 `(等 GPU, push, 帧号)`。
    ///
    /// 流水化之后这是唯一一处 `poll(Wait)`：它发生在下一帧提交之前，GPU 画
    /// 上一帧的时间被这一帧的解码盖住（docs/28 §一）。任何一次失败都意味着
    /// 上一帧已经丢在飞里——文件会少一帧，所以这里只报错，不退回读回。
    fn settle(
        &mut self,
        device: &concat_render::wgpu::Device,
        encoder: &mut Encoder,
    ) -> Result<Option<(f64, f64, u64)>, String> {
        let Some(pending) = self.pending.take() else {
            return Ok(None);
        };
        let wait_started = Instant::now();
        match device.poll(concat_render::wgpu::PollType::Wait {
            submission_index: Some(pending.submission),
            timeout: Some(std::time::Duration::from_secs(5)),
        }) {
            Ok(concat_render::wgpu::PollStatus::WaitSucceeded)
            | Ok(concat_render::wgpu::PollStatus::QueueEmpty) => {}
            Ok(status) => {
                diag::mark(format!(
                    "frame {}: poll status {status:?}",
                    pending.frame_index
                ));
                return Err(format!(
                    "frame {}: the GPU answered {status:?} instead of finishing",
                    pending.frame_index
                ));
            }
            Err(error) => {
                diag::mark(format!("frame {}: poll error {error}", pending.frame_index));
                return Err(format!("frame {}: poll {error}", pending.frame_index));
            }
        }
        let wait_ms = wait_started.elapsed().as_secs_f64() * 1000.0;
        let push_started = Instant::now();
        match self.format {
            ExternalFormat::Rgba => encoder
                .push_external_rgba(pending.index, pending.native, pending.bytes)
                .map_err(|error| format!("frame {}: push {error}", pending.frame_index))?,
            ExternalFormat::Nv12 => encoder
                .push_external_nv12(pending.index, pending.native, pending.bytes)
                .map_err(|error| format!("frame {}: push {error}", pending.frame_index))?,
        }
        let push_ms = push_started.elapsed().as_secs_f64() * 1000.0;
        diag::mark(format!(
            "frame {}: pushed after {wait_ms:.1}ms wait + {push_ms:.1}ms push",
            pending.frame_index
        ));
        Ok(Some((wait_ms, push_ms, pending.frame_index)))
    }

    /// 收尾：把最后一帧等掉、推给编码器。不调用就会少一帧（`written()`
    /// 对不上帧数）。
    fn flush(
        &mut self,
        device: &concat_render::wgpu::Device,
        encoder: &mut Encoder,
    ) -> Result<Option<(f64, f64)>, String> {
        Ok(self
            .settle(device, encoder)?
            .map(|(wait_ms, push_ms, _)| (wait_ms, push_ms)))
    }

    fn render(
        &mut self,
        compositor: &mut WgpuCompositor,
        encoder: &mut Encoder,
        plan: &concat_render::FramePlan,
        frame_index: u64,
    ) -> Result<Option<ExternalFrameTiming>, String> {
        let mut wait_ms = 0.0;
        let mut encode_ms = 0.0;
        // 流水化：先把上一帧结账。此刻这一帧已经解码完（调用方在本帧渲染
        // 前就解了码），GPU 画上一帧的时间就落在解码里。
        if self.pipeline
            && let Some((wait, push, settled)) = self.settle(compositor.device(), encoder)?
        {
            wait_ms += wait;
            encode_ms += push;
            diag::mark(format!(
                "frame {frame_index}: frame {settled} settled on arrival"
            ));
        }
        diag::mark(format!(
            "frame {frame_index}: begin external {:?} slot query",
            self.format
        ));
        let slot_before = encoder.external_slot_ns();
        let submit_started = Instant::now();
        let input = match self.format {
            ExternalFormat::Rgba => encoder.begin_external_rgba(),
            ExternalFormat::Nv12 => encoder.begin_external_nv12(),
        }
        .map_err(|error| error.to_string())?;
        let slot_after = encoder.external_slot_ns();
        let slot_query_ms = slot_after.0.saturating_sub(slot_before.0) as f64 / 1e6;
        let slot_native_ms = slot_after.1.saturating_sub(slot_before.1) as f64 / 1e6;
        let index = input.index;
        let capacity = input.capacity;
        let native_raw = input.native.raw();
        // 两种输入的画面几何：RGBA 是整幅四字节；NV12 的 Y 图像按 native
        // buffer 的行跨距导入，UV 图像宽为 stride/2、高为 height/2，两块图像
        // 共用同一块导入内存（docs/31）。
        let (tex_w, tex_h, tex_format, push_bytes) = match self.format {
            ExternalFormat::Rgba => (
                plan.width,
                plan.height,
                concat_render::wgpu::TextureFormat::Rgba8Unorm,
                capacity,
            ),
            ExternalFormat::Nv12 => {
                let config = input.native.config();
                let stride = if config.stride > 0 {
                    config.stride as u32
                } else {
                    plan.width
                };
                let push_bytes = stride as usize * plan.height as usize * 3 / 2;
                if stride < plan.width || !stride.is_multiple_of(2) {
                    return Err(format!(
                        "frame {frame_index}: the NV12 slot's stride {stride} does not fit {}x{}",
                        plan.width, plan.height
                    ));
                }
                if capacity < push_bytes {
                    return Err(format!(
                        "frame {frame_index}: the NV12 slot has {capacity} bytes, not {push_bytes}"
                    ));
                }
                diag::mark(format!(
                    "frame {frame_index}: nv12 slot {index} buffer {}x{} fmt {} stride {stride} cap {capacity}",
                    config.width, config.height, config.format
                ));
                (
                    stride,
                    plan.height,
                    concat_render::wgpu::TextureFormat::R8Unorm,
                    push_bytes,
                )
            }
        };
        diag::mark(format!(
            "frame {frame_index}: slot {index} capacity {capacity} native {native_raw:p} (query {slot_query_ms:.1}ms native {slot_native_ms:.1}ms)"
        ));
        let cached = self
            .images
            .get(&index)
            .is_some_and(|held| held.native == native_raw && held.stride == tex_w);
        if !cached {
            if self.images.remove(&index).is_some() {
                diag::mark(format!(
                    "frame {frame_index}: slot {index} changed buffer, re-importing"
                ));
            }
            diag::mark(format!("frame {frame_index}: properties"));
            let properties = unsafe { self.probe.properties(native_raw as *mut core::ffi::c_void) }
                .map_err(|error| format!("properties: {error}"))?;
            diag::mark(format!(
                "frame {frame_index}: properties alloc={} bits={:#x}",
                properties.allocation_size, properties.memory_type_bits
            ));
            let (texture, texture_uv) = match self.format {
                ExternalFormat::Rgba => {
                    let imported = unsafe {
                        self.probe.import(
                            core::ptr::null_mut(),
                            native_raw as *mut core::ffi::c_void,
                            tex_w,
                            tex_h,
                            ash::vk::Format::R8G8B8A8_UNORM,
                            &properties,
                            true,
                        )
                    }
                    .map_err(|error| format!("import: {error}"))?;
                    diag::mark(format!(
                        "frame {frame_index}: imported via {} image {:?} memory {:?} req={} first_refusal={:?}",
                        imported.via,
                        imported.image,
                        imported.memory,
                        imported.memory_requirements.size,
                        imported.first_refusal
                    ));
                    let texture = unsafe {
                        wrap_wgpu_input(
                            compositor.device(),
                            &self.probe,
                            imported,
                            input.native,
                            tex_w,
                            tex_h,
                            tex_format,
                        )
                    }
                    .map_err(|error| format!("wrap: {error}"))?;
                    (texture, None)
                }
                ExternalFormat::Nv12 => {
                    let storage = self.nv12_storage;
                    diag::mark(format!(
                        "frame {frame_index}: NV12 conversion {}",
                        if storage {
                            "single compute dispatch"
                        } else {
                            "two render passes"
                        }
                    ));
                    let imported = unsafe {
                        self.probe.import_nv12(
                            native_raw as *mut core::ffi::c_void,
                            tex_w,
                            tex_h,
                            &properties,
                            storage,
                        )
                    }
                    .map_err(|error| format!("import NV12: {error}"))?;
                    diag::mark(format!(
                        "frame {frame_index}: imported NV12 Y {:?} UV {:?} memory {:?} uv_offset={} Y={} UV={}",
                        imported.y_image,
                        imported.uv_image,
                        imported.memory,
                        imported.uv_offset,
                        imported.y_requirements.size,
                        imported.uv_requirements.size
                    ));
                    let (y, uv) = unsafe {
                        wrap_wgpu_nv12_inputs(
                            compositor.device(),
                            &self.probe,
                            imported,
                            input.native,
                            tex_w,
                            tex_h,
                        )
                    }
                    .map_err(|error| format!("wrap NV12: {error}"))?;
                    (y, Some(uv))
                }
            };
            diag::mark(format!("frame {frame_index}: wrapped as wgpu texture(s)"));
            self.images.insert(
                index,
                CachedExternal {
                    texture,
                    texture_uv,
                    native: native_raw,
                    stride: tex_w,
                    bytes: push_bytes,
                },
            );
        }
        let held = &self.images[&index];
        let submission = match self.format {
            ExternalFormat::Rgba => compositor.render_into(plan, &held.texture),
            ExternalFormat::Nv12 => {
                let full_range = encoder
                    .yuv_layout()
                    .map(|layout| layout.full_range)
                    .unwrap_or(false);
                let uv = held
                    .texture_uv
                    .as_ref()
                    .ok_or_else(|| "NV12 slot has no UV texture".to_owned())?;
                compositor.render_into_nv12(plan, &held.texture, uv, full_range)
            }
        };
        let Some(submission) = submission else {
            diag::mark(format!(
                "frame {frame_index}: render_into refused the frame"
            ));
            return Ok(None);
        };
        diag::mark(format!(
            "frame {frame_index}: render_into submitted {submission:?}"
        ));
        let submit_ms = submit_started.elapsed().as_secs_f64() * 1000.0;
        self.pending = Some(PendingExternal {
            frame_index,
            index,
            native: native_raw,
            bytes: push_bytes,
            submission,
        });
        // 旧行为：提交后当场等（对照组，docs/28 §四）。
        if !self.pipeline
            && let Some((wait, push, settled)) = self.settle(compositor.device(), encoder)?
        {
            wait_ms += wait;
            encode_ms += push;
            diag::mark(format!("frame {settled}: polled and pushed immediately"));
        }
        Ok(Some(ExternalFrameTiming {
            submit_ms,
            wait_ms,
            encode_ms,
            slot_query_ms,
            slot_native_ms,
        }))
    }
}

#[cfg(all(target_os = "linux", target_env = "ohos"))]
/// 外部 NV12 槽"交回编码器"的独立探针（docs/30 §三）：没有 GPU、没有解码，
/// 只有 query_input → native buffer → push。用来回答 docs/29 §六.2 的两个
/// 问题——1.9ms/帧的固定成本落在哪一段，以及 `size` 用画面字节还是槽容量
/// 有没有差别。两种口径各跑一趟，写 `push-nv12-{picture,capacity}.txt`。
fn nv12_push_probe(dir: String, frames: u32, by_capacity: bool, drain_every: u32) -> String {
    use concat_ohcodec::{
        BitrateMode, Error, Mime, OutputEvent, VideoConfig, VideoEncoder, ffi, input_attr,
    };
    use std::time::{Duration, Instant};

    const W: u32 = 3840;
    const H: u32 = 2160;
    let drain_every = drain_every.clamp(1, 32);
    let tag = format!(
        "{}-drain{drain_every}",
        if by_capacity { "capacity" } else { "picture" }
    );
    let report = format!("{dir}/push-nv12-{tag}.txt");
    let sink = format!("{dir}/push-nv12-{tag}.h264");
    let mut out = format!(
        "push probe 4K NV12 · size = {} · drain every {drain_every} frames · {frames} frames\n",
        if by_capacity {
            "slot capacity"
        } else {
            "picture bytes"
        }
    );
    let save = |out: &String| {
        let _ = std::fs::write(&report, out);
    };
    fn drain_ready(
        codec: &mut VideoEncoder,
        body: &mut Vec<u8>,
        packets: &mut u64,
        bytes: &mut u64,
        eos: &mut bool,
        queries: &mut u64,
    ) -> std::result::Result<(), String> {
        loop {
            *queries += 1;
            match codec.query_output(0) {
                Ok(OutputEvent::Buffer(slot)) => {
                    let Some(buffer) = codec.output(slot) else {
                        return Err(format!("output buffer {slot} would not come"));
                    };
                    *eos = buffer.attr.flags & ffi::buffer_flags::EOS != 0;
                    *bytes += buffer.bytes().len() as u64;
                    *packets += 1;
                    body.extend_from_slice(buffer.bytes());
                    if *eos {
                        return Ok(());
                    }
                }
                Ok(OutputEvent::StreamChanged) => continue,
                Err(Error::TryAgain) => return Ok(()),
                Err(error) => return Err(error.to_string()),
            }
        }
    }
    let Some(mut codec) = VideoEncoder::create(Mime::Avc) else {
        return "create: null\n".to_owned();
    };
    let config = VideoConfig {
        mime: Mime::Avc,
        width: W,
        height: H,
        frame_rate: 30.0,
        bitrate: 40_000_000,
        bitrate_mode: Some(BitrateMode::Cbr),
        quality: None,
        i_frame_interval: 2,
        profile: Some(ffi::avc_profile::BASELINE),
        pixel_format: ffi::pixel_format::AV_PIXEL_FORMAT_NV12,
    };
    if let Err(error) = codec.configure(&config) {
        out.push_str(&format!("configure: {error}\n"));
        save(&out);
        return out;
    }
    if let Err(error) = codec.start() {
        out.push_str(&format!("start: {error}\n"));
        save(&out);
        return out;
    }
    out.push_str("configure: ok\nstart: ok\n");
    let mut retained: Vec<concat_ohcodec::OwnedNativeBuffer> = Vec::new();
    let (mut query_ns, mut native_ns, mut call_ns, mut drain_ns) = (0u64, 0u64, 0u64, 0u64);
    let mut segments = [0u64; 4];
    let (mut packets, mut bytes, mut completed) = (0u64, 0u64, 0u32);
    let (mut output_queries, mut drain_batches) = (0u64, 0u64);
    let mut body = Vec::new();
    let mut eos = false;
    for index in 0..frames {
        let started = Instant::now();
        let slot = loop {
            match codec.query_input(2_000) {
                Ok(slot) => break Some(slot),
                Err(Error::TryAgain) => {
                    if let Err(error) = drain_ready(
                        &mut codec,
                        &mut body,
                        &mut packets,
                        &mut bytes,
                        &mut eos,
                        &mut output_queries,
                    ) {
                        out.push_str(&format!("frame {index}: output {error}\n"));
                        break None;
                    }
                    if started.elapsed() >= Duration::from_secs(3) {
                        break None;
                    }
                    std::thread::sleep(Duration::from_millis(1));
                }
                Err(error) => {
                    out.push_str(&format!("frame {index}: query input {error}\n"));
                    break None;
                }
            }
        };
        let Some(slot) = slot else { break };
        query_ns += started.elapsed().as_nanos() as u64;
        let native_started = Instant::now();
        let native = match codec.input_native_buffer(slot) {
            Ok(native) => native,
            Err(error) => {
                out.push_str(&format!("frame {index}: native {error}\n"));
                break;
            }
        };
        let capacity = match codec.input_capacity(slot) {
            Ok(capacity) => capacity,
            Err(error) => {
                out.push_str(&format!("frame {index}: capacity {error}\n"));
                break;
            }
        };
        native_ns += native_started.elapsed().as_nanos() as u64;
        let size = if by_capacity {
            capacity
        } else {
            W as usize * H as usize * 3 / 2
        };
        let attr = input_attr(i64::from(index) * 33_333, ffi::buffer_flags::NONE);
        let before = codec.push_breakdown_ns();
        let push_started = Instant::now();
        match codec.push_native_buffer(slot, native.raw(), size, &attr) {
            Ok(()) => {}
            Err(error) => {
                out.push_str(&format!("frame {index}: push {error}\n"));
                break;
            }
        }
        call_ns += push_started.elapsed().as_nanos() as u64;
        let after = codec.push_breakdown_ns();
        for segment in 0..4 {
            segments[segment] += after.0[segment].saturating_sub(before.0[segment]);
        }
        retained.push(native);
        completed += 1;
        if completed % drain_every == 0 {
            let drain_started = Instant::now();
            if let Err(error) = drain_ready(
                &mut codec,
                &mut body,
                &mut packets,
                &mut bytes,
                &mut eos,
                &mut output_queries,
            ) {
                out.push_str(&format!("frame {index}: output {error}\n"));
                break;
            }
            drain_ns += drain_started.elapsed().as_nanos() as u64;
            drain_batches += 1;
        }
        if index < 5 || (index + 1) % 20 == 0 {
            let done = index as f64 + 1.0;
            out.push_str(&format!(
                "  frame {index}: avg so far query {:.2}ms native {:.2}ms call {:.2}ms drain {:.2}ms\n",
                query_ns as f64 / 1e6 / done,
                native_ns as f64 / 1e6 / done,
                call_ns as f64 / 1e6 / done,
                drain_ns as f64 / 1e6 / done,
            ));
        }
        if completed >= frames {
            break;
        }
    }
    if completed > 0 && completed % drain_every != 0 {
        let drain_started = Instant::now();
        if let Err(error) = drain_ready(
            &mut codec,
            &mut body,
            &mut packets,
            &mut bytes,
            &mut eos,
            &mut output_queries,
        ) {
            out.push_str(&format!("tail output: {error}\n"));
        }
        drain_ns += drain_started.elapsed().as_nanos() as u64;
        drain_batches += 1;
    }
    if let Err(error) = codec.notify_eos() {
        out.push_str(&format!("eos: {error}\n"));
    }
    let drain_started = Instant::now();
    while !eos && drain_started.elapsed() < Duration::from_secs(10) {
        output_queries += 1;
        match codec.query_output(2_000) {
            Ok(OutputEvent::Buffer(slot)) => {
                if let Some(buffer) = codec.output(slot) {
                    eos = buffer.attr.flags & ffi::buffer_flags::EOS != 0;
                    bytes += buffer.bytes().len() as u64;
                    packets += 1;
                    body.extend_from_slice(buffer.bytes());
                }
            }
            Ok(OutputEvent::StreamChanged) => continue,
            Err(Error::TryAgain) => std::thread::sleep(Duration::from_millis(2)),
            Err(error) => {
                out.push_str(&format!("output: {error}\n"));
                break;
            }
        }
    }
    let measured = completed.max(1) as f64;
    let per = |ns: u64| ns as f64 / 1e6 / measured;
    out.push_str(&format!(
        "\n  {completed}/{frames} 帧 · drain every {drain_every} · 每帧 query {:.2}ms native {:.2}ms call {:.2}ms drain {:.2}ms\n  push 四段/帧：取缓冲 {:.3}ms · 写 attr {:.3}ms · 校验 native {:.3}ms · 交回 {:.3}ms\n  合计 push {:.2}ms/帧 · packets {packets} · bytes {bytes} · eos {eos}\n  output queries {output_queries} · drain batches {drain_batches}\n",
        per(query_ns),
        per(native_ns),
        per(call_ns),
        per(drain_ns),
        per(segments[0]),
        per(segments[1]),
        per(segments[2]),
        per(segments[3]),
        per(call_ns) + per(drain_ns),
    ));
    let file_note = match std::fs::write(&sink, &body) {
        Ok(()) => format!("{} bytes", body.len()),
        Err(error) => format!("write failed: {error}"),
    };
    out.push_str(&format!("  sink {sink} ({file_note})\n"));
    let _ = codec.stop();
    drop(retained);
    let _ = std::fs::write(&report, &out);
    out
}

#[cfg(all(target_os = "linux", target_env = "ohos"))]
fn vulkan_input_buffer_probe(dir: String) -> String {
    use concat_ohcodec::ffi::{OH_NativeBuffer_Config, buffer_flags, hevc_profile, pixel_format};
    use concat_ohcodec::{
        BitrateMode, Error, Mime, OutputEvent, OwnedNativeBuffer, VideoConfig, VideoEncoder,
        input_attr,
    };
    use std::collections::HashMap;
    use std::time::Duration;

    const W: u32 = 1920;
    const H: u32 = 1080;
    const FRAMES: u32 = 12;
    let report = format!("{dir}/vulkan-surface-41.txt");
    let sink = format!("{dir}/vulkan-surface-41.h265");
    let mut out = String::new();
    let save = |out: &String| {
        let _ = std::fs::write(&report, out);
    };
    let Some(mut codec) = VideoEncoder::create(Mime::Hevc) else {
        return "create: null\n".to_owned();
    };
    let config = VideoConfig {
        mime: Mime::Hevc,
        width: W,
        height: H,
        frame_rate: 30.0,
        bitrate: 20_000_000,
        bitrate_mode: Some(BitrateMode::Cbr),
        quality: None,
        i_frame_interval: 2,
        profile: Some(hevc_profile::MAIN),
        pixel_format: pixel_format::AV_PIXEL_FORMAT_RGBA,
    };
    out.push_str(&format!(
        "[probe 41 hevc {W}x{H} RGBA input buffer → Vulkan external-memory]\n"
    ));
    if let Err(error) = codec.configure(&config) {
        out.push_str(&format!("  configure: {error}\n"));
        save(&out);
        return out;
    }
    if let Err(error) = codec.start() {
        out.push_str(&format!("  start: {error}\n"));
        save(&out);
        return out;
    }
    out.push_str("  configure: ok\n  start: ok\n");
    let probe = match unsafe { vulkan_surface::Probe::new() } {
        Ok(probe) => probe,
        Err(error) => {
            out.push_str(&format!("  vulkan: {error}\n"));
            save(&out);
            let _ = codec.stop();
            return out;
        }
    };
    out.push_str(&format!("  vulkan: {}\n", probe.extension_note));
    save(&out);

    let mut images: std::collections::HashMap<u32, vulkan_surface::Imported> =
        std::collections::HashMap::new();
    let mut retained: HashMap<u32, OwnedNativeBuffer> = HashMap::new();
    let mut config_bytes = None;
    let mut profile = None;
    let mut body = Vec::new();
    let (mut packets, mut bytes, mut completed, mut clear_total) = (0u32, 0u64, 0u32, 0u64);
    let mut eos = false;

    for index in 0..FRAMES {
        out.push_str(&format!("  query {index}: begin\n"));
        save(&out);
        let input = match codec.query_input(2_000_000) {
            Ok(input) => input,
            Err(error) => {
                out.push_str(&format!("  query {index}: {error}\n"));
                break;
            }
        };
        let native = match codec.input_native_buffer(input) {
            Ok(native) => native,
            Err(error) => {
                out.push_str(&format!("  native {index}: {error}\n"));
                break;
            }
        };
        let mut native_config = OH_NativeBuffer_Config::default();
        // SAFETY: the guard owns a live native buffer and the config is an out-pointer.
        unsafe {
            concat_ohcodec::ffi::OH_NativeBuffer_GetConfig(native.raw(), &mut native_config);
        }
        let properties = match unsafe { probe.properties(native.raw() as *mut core::ffi::c_void) } {
            Ok(properties) => properties,
            Err(error) => {
                out.push_str(&format!("  properties {index}: {error}\n"));
                break;
            }
        };
        if !images.contains_key(&input) {
            out.push_str(&format!(
                "  buffer {input}: {}x{} stride={} format={} usage={} capacity={} allocationSize={} memoryTypeBits={:#x}\n",
                native_config.width,
                native_config.height,
                native_config.stride,
                native_config.format,
                native_config.usage,
                unsafe { concat_ohcodec::ffi::OH_AVBuffer_GetCapacity(concat_ohcodec::ffi::OH_VideoEncoder_GetInputBuffer(codec.raw(), input)) },
                properties.allocation_size,
                properties.memory_type_bits,
            ));
            let imported = unsafe {
                probe.import(
                    core::ptr::null_mut(),
                    native.raw() as *mut core::ffi::c_void,
                    W,
                    H,
                    ash::vk::Format::R8G8B8A8_UNORM,
                    &properties,
                    true,
                )
            };
            match imported {
                Ok(imported) => {
                    out.push_str(&format!(
                        "  import {input}: {} · req size={} typeBits={:#x}\n",
                        imported.via,
                        imported.memory_requirements.size,
                        imported.memory_requirements.memory_type_bits,
                    ));
                    images.insert(input, imported);
                    retained.insert(input, native);
                }
                Err(error) => {
                    out.push_str(&format!("  import {index}: {error}\n"));
                    break;
                }
            }
        } else {
            retained.insert(input, native);
        }
        let shade = 0.10 + index as f32 * 0.10;
        let clear_ns = match unsafe {
            probe.clear(
                images[&input].image,
                W,
                H,
                [shade, 0.45, 0.80 - shade * 0.5, 1.0],
            )
        } {
            Ok(ns) => ns,
            Err(error) => {
                out.push_str(&format!("  clear {index}: {error}\n"));
                break;
            }
        };
        let capacity = unsafe {
            concat_ohcodec::ffi::OH_AVBuffer_GetCapacity(
                concat_ohcodec::ffi::OH_VideoEncoder_GetInputBuffer(codec.raw(), input),
            )
        };
        if capacity <= 0 {
            out.push_str(&format!("  capacity {index}: {capacity}\n"));
            break;
        }
        let attr = input_attr(i64::from(index) * 33_333, buffer_flags::NONE);
        match codec.push_native_buffer(input, retained[&input].raw(), capacity as usize, &attr) {
            Ok(()) => {
                completed += 1;
                clear_total += clear_ns;
                out.push_str(&format!(
                    "  frame {index}: buffer {input} · clear+wait {:.2}ms · push ok\n",
                    clear_ns as f64 / 1_000_000.0
                ));
            }
            Err(error) => {
                out.push_str(&format!("  push {index}: {error}\n"));
                break;
            }
        }
        save(&out);
        loop {
            match codec.query_output(0) {
                Ok(OutputEvent::Buffer(output)) => {
                    if let Some(buffer) = codec.output(output) {
                        eos = buffer.attr.flags & buffer_flags::EOS != 0;
                        bytes += buffer.bytes().len() as u64;
                        packets += 1;
                        body.extend_from_slice(buffer.bytes());
                    }
                }
                Ok(OutputEvent::StreamChanged) => {
                    if let Some(description) = codec.output_description() {
                        profile = description.profile.or(profile);
                        if description.codec_config.is_some() {
                            config_bytes = description.codec_config;
                        }
                    }
                }
                Err(Error::TryAgain) => break,
                Err(error) => {
                    out.push_str(&format!("  output {index}: {error}\n"));
                    break;
                }
            }
        }
    }

    if completed > 0 {
        if let Err(error) = codec.notify_end(2_000_000) {
            out.push_str(&format!("  eos: {error}\n"));
        }
    }
    let started = std::time::Instant::now();
    while !eos && started.elapsed() < Duration::from_secs(5) {
        match codec.query_output(2_000) {
            Ok(OutputEvent::Buffer(output)) => {
                if let Some(buffer) = codec.output(output) {
                    eos = buffer.attr.flags & buffer_flags::EOS != 0;
                    bytes += buffer.bytes().len() as u64;
                    packets += 1;
                    body.extend_from_slice(buffer.bytes());
                }
            }
            Ok(OutputEvent::StreamChanged) => {
                if let Some(description) = codec.output_description() {
                    profile = description.profile.or(profile);
                    if description.codec_config.is_some() {
                        config_bytes = description.codec_config;
                    }
                }
            }
            Err(Error::TryAgain) => std::thread::sleep(Duration::from_millis(2)),
            Err(error) => {
                out.push_str(&format!("  output: {error}\n"));
                break;
            }
        }
    }
    let mut all = config_bytes.unwrap_or_default();
    all.extend_from_slice(&body);
    let file_note = match std::fs::write(&sink, &all) {
        Ok(()) => format!("{} bytes", all.len()),
        Err(error) => format!("write failed: {error}"),
    };
    let measured = completed.max(1) as f64;
    out.push_str(&format!(
        "  probe 41: 完成 {completed}/{FRAMES} 帧 · 导入 {} 块 · clear+wait 平均 {:.2}ms/帧\n  packets: {packets} · bytes: {bytes} · eos {eos} · profile {} · sink {sink} ({file_note})\n",
        images.len(),
        clear_total as f64 / 1_000_000.0 / measured,
        profile.map_or("-".to_owned(), |value| value.to_string()),
    ));
    let _ = codec.stop();
    for imported in images.into_values() {
        unsafe { probe.drop_image(&imported) };
    }
    retained.clear();
    save(&out);
    hlog(0, &format!("vulkan input buffer probe: {packets} packets"));
    out
}

/// 外部 NV12 输入槽的 push 拆账探针（docs/30 §三）：`by_capacity=true` 时
/// 推槽容量、false 时推画面字节；`drain_every` 控制输出查询间隔，1 为旧
/// 行为，4 为批量读包。240 帧要跑十几秒，必须走 AsyncTask。
#[cfg(all(target_os = "linux", target_env = "ohos"))]
struct Nv12PushTask {
    dir: String,
    frames: u32,
    by_capacity: bool,
    drain_every: u32,
}

#[cfg(all(target_os = "linux", target_env = "ohos"))]
impl ScopedTask<'_> for Nv12PushTask {
    type Output = String;
    type JsValue = String;

    fn compute(&mut self) -> Result<Self::Output, Error> {
        Ok(nv12_push_probe(
            self.dir.clone(),
            self.frames,
            self.by_capacity,
            self.drain_every,
        ))
    }

    fn resolve(
        &mut self,
        _env: &napi_ohos::Env,
        output: Self::Output,
    ) -> Result<Self::JsValue, Error> {
        Ok(output)
    }
}

#[cfg(all(target_os = "linux", target_env = "ohos"))]
/// Benchmarks external NV12 pushes with a chosen output-drain interval.
#[napi(ts_return_type = "Promise<string>")]
pub fn nv12_push_bench(
    dir: String,
    frames: u32,
    by_capacity: bool,
    drain_every: u32,
) -> Result<AsyncTask<Nv12PushTask>, Error> {
    Ok(AsyncTask::new(Nv12PushTask {
        dir,
        frames: frames.clamp(1, 240),
        by_capacity,
        drain_every: drain_every.clamp(1, 32),
    }))
}

/// wgpu 合成 → OH 输入 buffer 的外部纹理探针（docs/25 §十）。
#[cfg(all(target_os = "linux", target_env = "ohos"))]
#[napi]
pub fn wgpu_input_probe(dir: String, frames: u32) -> String {
    use concat_core::frame::Frame;
    use concat_ohcodec::ffi::{buffer_flags, hevc_profile, pixel_format};
    use concat_ohcodec::{
        BitrateMode, Error, Mime, OutputEvent, VideoConfig, VideoEncoder, input_attr,
    };
    use concat_render::{FramePlan, PlannedLayer, WgpuCompositor};
    use std::collections::HashMap;
    use std::sync::Arc;
    use std::time::Duration;

    const W: u32 = 1920;
    const H: u32 = 1080;
    let frames = frames.clamp(1, 120);
    let report = format!("{dir}/wgpu-input.txt");
    let sink = format!("{dir}/wgpu-input.h265");
    let mut out = String::new();
    let save = |out: &String| {
        let _ = std::fs::write(&report, out);
    };
    let total_started = std::time::Instant::now();
    out.push_str(&format!(
        "[wgpu input probe {W}x{H} RGBA · {frames} frames]\n"
    ));
    let compositor_started = std::time::Instant::now();
    let Some(mut compositor) = WgpuCompositor::new() else {
        out.push_str("  compositor: none\n");
        save(&out);
        return out;
    };
    let adapter = compositor.device().adapter_info();
    out.push_str(&format!(
        "  compositor: {} · {:?} · built {:.2}ms\n",
        adapter.name,
        adapter.backend,
        compositor_started.elapsed().as_secs_f64() * 1000.0,
    ));
    let Some(mut codec) = VideoEncoder::create(Mime::Hevc) else {
        out.push_str("  codec: null\n");
        save(&out);
        return out;
    };
    let config = VideoConfig {
        mime: Mime::Hevc,
        width: W,
        height: H,
        frame_rate: 30.0,
        bitrate: 20_000_000,
        bitrate_mode: Some(BitrateMode::Cbr),
        quality: None,
        i_frame_interval: 2,
        profile: Some(hevc_profile::MAIN),
        pixel_format: pixel_format::AV_PIXEL_FORMAT_RGBA,
    };
    if let Err(error) = codec.configure(&config) {
        out.push_str(&format!("  configure: {error}\n"));
        save(&out);
        return out;
    }
    if let Err(error) = codec.start() {
        out.push_str(&format!("  start: {error}\n"));
        save(&out);
        return out;
    }
    out.push_str("  configure: ok\n  start: ok\n");
    let probe = match unsafe { vulkan_surface::Probe::from_wgpu(compositor.device()) } {
        Ok(probe) => probe,
        Err(error) => {
            out.push_str(&format!("  vulkan: {error}\n"));
            let _ = codec.stop();
            save(&out);
            return out;
        }
    };
    out.push_str(&format!("  vulkan: {}\n", probe.extension_note));
    save(&out);

    let mut images: HashMap<u32, concat_render::wgpu::Texture> = HashMap::new();
    let mut config_bytes = None;
    let mut profile = None;
    let mut body = Vec::new();
    let mut output_lines: Vec<String> = Vec::new();
    let (mut packets, mut bytes, mut completed, mut imports) = (0u32, 0u64, 0u32, 0u32);
    let (mut render_ns, mut gpu_wait_ns, mut duplicate_pts) = (0u64, 0u64, 0u32);
    let mut last_out_pts: Option<i64> = None;
    let mut eos = false;
    let mut failed = false;

    let mut drain = |codec: &mut VideoEncoder, wait: bool| -> Result<bool, String> {
        loop {
            match codec.query_output(if wait { 2_000 } else { 0 }) {
                Ok(OutputEvent::Buffer(index)) => {
                    let Some(buffer) = codec.output(index) else {
                        return Err("the output buffer would not come".to_owned());
                    };
                    let pts = buffer.attr.pts;
                    let flags = buffer.attr.flags;
                    let is_config = buffer.is_codec_config();
                    let data = buffer.bytes().to_vec();
                    let ended = flags & buffer_flags::EOS != 0;
                    drop(buffer);
                    bytes += data.len() as u64;
                    packets += 1;
                    output_lines.push(format!("{pts}:{}:{flags}:{}", data.len(), u8::from(ended)));
                    if is_config {
                        if config_bytes.is_none() {
                            config_bytes = Some(data);
                        }
                    } else {
                        if !data.is_empty() {
                            if last_out_pts.is_some_and(|last| pts <= last) {
                                duplicate_pts += 1;
                            } else {
                                last_out_pts = Some(pts);
                            }
                            body.extend_from_slice(&data);
                        }
                    }
                    if ended {
                        return Ok(true);
                    }
                }
                Ok(OutputEvent::StreamChanged) => {
                    if let Some(description) = codec.output_description() {
                        profile = description.profile.or(profile);
                        if description.codec_config.is_some() {
                            config_bytes = description.codec_config;
                        }
                    }
                }
                Err(Error::TryAgain) => return Ok(false),
                Err(error) => return Err(error.to_string()),
            }
        }
    };

    for index in 0..frames {
        let query_started = std::time::Instant::now();
        let input = loop {
            match codec.query_input(2_000_000) {
                Ok(input) => break input,
                Err(Error::TryAgain) => {
                    if let Err(error) = drain(&mut codec, false) {
                        out.push_str(&format!("  output {index}: {error}\n"));
                        failed = true;
                        break 0;
                    }
                    if query_started.elapsed() > Duration::from_secs(10) {
                        out.push_str(&format!("  query {index}: stalled\n"));
                        failed = true;
                        break 0;
                    }
                    std::thread::sleep(Duration::from_millis(2));
                }
                Err(error) => {
                    out.push_str(&format!("  query {index}: {error}\n"));
                    failed = true;
                    break 0;
                }
            }
        };
        if failed {
            break;
        }
        let native = match codec.input_native_buffer(input) {
            Ok(native) => native,
            Err(error) => {
                out.push_str(&format!("  native {index}: {error}\n"));
                break;
            }
        };
        let capacity = match codec.input_capacity(input) {
            Ok(capacity) => capacity,
            Err(error) => {
                out.push_str(&format!("  capacity {index}: {error}\n"));
                break;
            }
        };
        let native_raw = native.raw();
        if !images.contains_key(&input) {
            let properties =
                match unsafe { probe.properties(native.raw() as *mut core::ffi::c_void) } {
                    Ok(properties) => properties,
                    Err(error) => {
                        out.push_str(&format!("  properties {index}: {error}\n"));
                        break;
                    }
                };
            let imported = match unsafe {
                probe.import(
                    core::ptr::null_mut(),
                    native.raw() as *mut core::ffi::c_void,
                    W,
                    H,
                    ash::vk::Format::R8G8B8A8_UNORM,
                    &properties,
                    true,
                )
            } {
                Ok(imported) => imported,
                Err(error) => {
                    out.push_str(&format!("  import {index}: {error}\n"));
                    break;
                }
            };
            out.push_str(&format!(
                "  import {input}: {} · req size={} typeBits={:#x} · allocSize={}\n",
                imported.via,
                imported.memory_requirements.size,
                imported.memory_requirements.memory_type_bits,
                imported.allocation_size,
            ));
            let wrapped = match unsafe {
                wrap_wgpu_input(
                    compositor.device(),
                    &probe,
                    imported,
                    native,
                    W,
                    H,
                    concat_render::wgpu::TextureFormat::Rgba8Unorm,
                )
            } {
                Ok(wrapped) => wrapped,
                Err(error) => {
                    out.push_str(&format!("  wrap {index}: {error}\n"));
                    break;
                }
            };
            images.insert(input, wrapped);
            imports += 1;
        }

        let shade = 0.05 + index as f32 * 0.05;
        let rgba = [
            (shade * 255.0).round() as u8,
            ((0.45 + shade * 0.10) * 255.0).round() as u8,
            ((0.85 - shade * 0.50) * 255.0).round() as u8,
            255,
        ];
        let mut picture = Frame::transparent(W, H);
        picture.fill(rgba);
        let plan = FramePlan {
            layers: vec![PlannedLayer::picture(
                concat_render::detached_clip(),
                Arc::new(picture),
            )],
            ..FramePlan::empty(W, H)
        };
        let render_started = std::time::Instant::now();
        let Some(submission) = compositor.render_into(&plan, &images[&input]) else {
            out.push_str(&format!("  render {index}: failed\n"));
            break;
        };
        render_ns += render_started.elapsed().as_nanos() as u64;
        let wait_started = std::time::Instant::now();
        match compositor
            .device()
            .poll(concat_render::wgpu::PollType::Wait {
                submission_index: Some(submission),
                timeout: Some(Duration::from_secs(5)),
            }) {
            Ok(concat_render::wgpu::PollStatus::WaitSucceeded)
            | Ok(concat_render::wgpu::PollStatus::QueueEmpty) => {}
            Ok(status) => {
                out.push_str(&format!("  poll {index}: {status:?}\n"));
                break;
            }
            Err(error) => {
                out.push_str(&format!("  poll {index}: {error}\n"));
                break;
            }
        }
        gpu_wait_ns += wait_started.elapsed().as_nanos() as u64;
        let attr = input_attr(i64::from(index) * 33_333, buffer_flags::NONE);
        if let Err(error) = codec.push_native_buffer(input, native_raw, capacity, &attr) {
            out.push_str(&format!("  push {index}: {error}\n"));
            break;
        }
        completed += 1;
        out.push_str(&format!(
            "  frame {index}: buffer {input} · rgba {rgba:?} · render+submit {:.2}ms · gpu-wait {:.2}ms · push ok\n",
            render_ns as f64 / 1_000_000.0 / f64::from(completed),
            gpu_wait_ns as f64 / 1_000_000.0 / f64::from(completed),
        ));
        save(&out);
        if let Err(error) = drain(&mut codec, false) {
            out.push_str(&format!("  output {index}: {error}\n"));
            break;
        }
    }

    if completed > 0 {
        if let Err(error) = codec.notify_end(2_000_000) {
            out.push_str(&format!("  eos: {error}\n"));
        }
    }
    let drain_started = std::time::Instant::now();
    while !eos && drain_started.elapsed() < Duration::from_secs(5) {
        match drain(&mut codec, true) {
            Ok(true) => {
                eos = true;
                break;
            }
            Ok(false) => {}
            Err(error) => {
                out.push_str(&format!("  output: {error}\n"));
                break;
            }
        }
    }
    drop(drain);
    let mut all = config_bytes.unwrap_or_default();
    all.extend_from_slice(&body);
    let file_note = match std::fs::write(&sink, &all) {
        Ok(()) => format!("{} bytes", all.len()),
        Err(error) => format!("write failed: {error}"),
    };
    let measured = completed.max(1) as f64;
    out.push_str(&format!(
        "  wgpu input: 完成 {completed}/{frames} · 导入 {imports} 块 · render+submit {:.2}ms/帧 · gpu-wait {:.2}ms/帧\n  packets: {packets} · bytes: {bytes} · duplicate-pts {duplicate_pts} · eos {eos} · profile {} · sink {sink} ({file_note})\n",
        render_ns as f64 / 1_000_000.0 / measured,
        gpu_wait_ns as f64 / 1_000_000.0 / measured,
        profile.map_or("-".to_owned(), |value| value.to_string()),
    ));
    out.push_str(&format!(
        "  output pts:size:flags:eos: {}\n",
        output_lines.join(" ")
    ));
    out.push_str(&format!(
        "  total: {:.2}ms\n",
        total_started.elapsed().as_secs_f64() * 1000.0
    ));
    let _ = codec.stop();
    images.clear();
    save(&out);
    hlog(
        0,
        &format!("wgpu input probe: {completed} frames, {packets} packets"),
    );
    out
}

/// 渲染统计（ArkTS 侧展示 + Phase 2 分段性能基线采集）。
#[napi(object)]
pub struct RenderStats {
    pub frames: f64,
    pub width: u32,
    pub height: u32,
    /// 编码器最终落到哪个候选（Phase 2 预期 "oh_avc"/"oh_hevc"，
    /// 软路径兜底时为 "mpeg4"）。
    pub encoder: String,
    /// 是否平台硬件在编码（ohos 上即 OH_AVCodec 硬编）。
    pub hardware: bool,
    /// 总耗时，毫秒。
    pub elapsed_ms: f64,
    /// 分段：解码累计，毫秒。
    pub decode_ms: f64,
    /// 分段：GPU 合成累计，毫秒。
    pub composite_ms: f64,
    /// 分段：合成里交帧（`submit`：备帧、上传、录命令）累计，毫秒。
    pub composite_submit_ms: f64,
    /// 分段：合成里等读回（`collect`）累计，毫秒。
    pub composite_wait_ms: f64,
    /// 分段：等读回里的设备栅栏（poll 与 map 回答），毫秒。
    pub composite_poll_ms: f64,
    /// 分段：等读回里的读回拷贝（映射缓冲 → Frame/YUV），毫秒。
    pub composite_copy_ms: f64,
    /// 分段：外部纹理路径里"提"的两段（docs/28 §三）——等编码器给出空闲
    /// 输入槽（`query_input`）累计，毫秒；其余通路为 0。
    pub composite_slot_ms: f64,
    /// 分段：外部纹理路径里取该槽 native buffer 与容量的累计，毫秒。
    pub composite_slot_native_ms: f64,
    /// 分段：`submit` 里的上传（write_texture 与 upload pass 的提交），毫秒。
    pub upload_ms: f64,
    /// 分段：`submit` 里的错误域解析（push/pop 的同步点），毫秒。
    pub scope_ms: f64,
    /// 分段：编码累计，毫秒。
    pub encode_ms: f64,
    /// 输出文件大小，字节。
    pub output_bytes: f64,
    pub output: String,
    /// 这一趟走的通路（docs/21）：gpu-nv12（GPU 出 NV12）· gpu-rgba（RGBA
    /// 读回，编码器直喂）· cpu-sws-nv12（RGBA 读回 + CPU swscale）。
    pub path: String,
}

/// 视频切片：probe → 单片段顺序解码 → GPU 合成（含淡入）→ 平台硬编。
/// 纯视频渲染与带音频导出共用这一段，导出侧只多混音、封装两步。
///
/// 第十五轮（docs/21）起合成与编码之间换成人字形流水：合成器 `submit`
/// 把一帧丢给 GPU，`collect` 取回上一帧的同时编码，读回与编码重叠；
/// `planar` 让 GPU 在合成这一趟里直接出 NV12（12MB/帧）而不是 RGBA
/// （33MB/帧），编码器那边也就没有 swscale 可付。`oh_input` 是编码器
/// 输入口的 A/B（NV12 对 RGBA 直喂）。
/// 自动出口的分界线（docs/30 §二）：一帧 NV12 的字节数到这里以上走
/// GPU 直出，以下走读回直写。docs/29 的账本给的是 4K（12.4MB）直出赢
/// 29%、1080p（3.1MB）计入 push 反而慢 25%，两条成本线在 4–6MB 之间交叉
/// （读回按字节 ~0.8ms/MB，直出是 1.9ms/帧固定 + ~0.26ms/MB）。
/// docs/31 的中间档实测把分界从 6MiB 降到 5.5MiB：1440p（5.27MiB）留在
/// 读回，2.7K（5.88MiB）改为直出——它在 6MiB 下被误判到读回侧，直出
/// 结构耗时反而少 167ms（11%）；2880×1620（6.67MiB）与 4K 的直出优势不变。
const AUTO_DIRECT_BYTES: u64 = 5_767_168;

fn auto_exit_bytes(width: u32, height: u32) -> u64 {
    u64::from(width) * u64::from(height) * 3 / 2
}

/// 解码线程与有界队列（docs/38）：把“读一帧”从合成线程挪走，让 VDEC 与
/// GPU 并行。生产导出在 `concat-export` 的 `ahead.rs` 里本来就是每个 run
/// 一个 Feed；这条基准切片此前是串行读一帧、画一帧，解码的 2.2s 与合成的
/// 0.9s 完全相加。队列预算照抄 ahead.rs：48MiB / 4 帧，4K 一帧 12.4MB 即 3 帧。
struct DecodeFeed {
    frames: Option<std::sync::mpsc::Receiver<FeedItem>>,
    thread: Option<std::thread::JoinHandle<(u64, f64)>>,
    depth: usize,
}

enum FeedItem {
    /// 一帧，以及解码线程为它花的毫秒（不含主线程的等待）。
    Frame(Frame, f64),
    End,
    Failed(String),
}

impl DecodeFeed {
    fn open(media: &Path, bytes_per_frame: usize) -> Result<Self, Error> {
        let depth = ((48usize << 20) / bytes_per_frame.max(1)).clamp(1, 4);
        let (send, frames) = std::sync::mpsc::sync_channel(depth);
        let media = media.to_path_buf();
        let named = media.display().to_string();
        let thread = std::thread::Builder::new()
            .name("concat render read".to_owned())
            .spawn(move || {
                let mut decoder =
                    match Decoder::open(&media, &DecodeOptions::default().deep(false)) {
                        Ok(decoder) => decoder,
                        Err(error) => {
                            let _ = send.send(FeedItem::Failed(error.to_string()));
                            return (0, 0.0);
                        }
                    };
                let (mut count, mut took_ms) = (0u64, 0.0f64);
                loop {
                    let began = Instant::now();
                    let next = decoder.next_frame();
                    let took = began.elapsed().as_secs_f64() * 1000.0;
                    match next {
                        Ok(Some(frame)) => {
                            count += 1;
                            took_ms += took;
                            // 没人接了就是整趟结束：丢掉这一帧、退出。
                            if send.send(FeedItem::Frame(frame, took)).is_err() {
                                break;
                            }
                        }
                        Ok(None) => {
                            let _ = send.send(FeedItem::End);
                            break;
                        }
                        Err(error) => {
                            let _ = send.send(FeedItem::Failed(error.to_string()));
                            break;
                        }
                    }
                }
                (count, took_ms)
            })
            .map_err(|error| {
                fail(
                    "decode thread",
                    format!("could not start reading {named}: {error}"),
                )
            })?;
        Ok(Self {
            frames: Some(frames),
            thread: Some(thread),
            depth,
        })
    }

    /// 下一帧与它在解码线程上的耗时；主线程等了多久由调用方自己量。
    fn next(&mut self) -> Result<(Frame, f64), Error> {
        let item = self.frames.as_ref().map(std::sync::mpsc::Receiver::recv);
        match item {
            Some(Ok(FeedItem::Frame(frame, took))) => Ok((frame, took)),
            Some(Ok(FeedItem::End)) => Err(fail("decode", "the stream ended early")),
            Some(Ok(FeedItem::Failed(error))) => Err(fail("decode", error)),
            Some(Err(_)) | None => Err(fail("decode", "the decoding thread stopped")),
        }
    }

    /// 放掉队列、等线程退出；回报它一共解了多少帧、花了多少毫秒。
    fn finish(&mut self) -> (u64, f64) {
        self.frames = None;
        if let Some(thread) = self.thread.take() {
            return thread.join().unwrap_or((0, 0.0));
        }
        (0, 0.0)
    }
}

impl Drop for DecodeFeed {
    fn drop(&mut self) {
        let _ = self.finish();
    }
}

/// CQ 的质量点（docs/42 §七）：`asked` 大于 0 即显式值，-1/-2/-3 依次取
/// 平台质量范围的 min/mid/max，0 即关。没有硬件编码器或问不到范围时回
/// `None`，调用方沿用原来的 CBR/VBR。
fn resolve_cq_quality(codec: VideoCodec, width: u32, height: u32, asked: i32) -> Option<i32> {
    if asked == 0 {
        return None;
    }
    #[cfg(all(target_os = "linux", target_env = "ohos"))]
    {
        let mime = match codec {
            VideoCodec::H264 => Some(concat_ohcodec::Mime::Avc),
            VideoCodec::Hevc => Some(concat_ohcodec::Mime::Hevc),
            _ => None,
        };
        let range = mime
            .and_then(|mime| concat_ohcodec::VideoEncoder::quality_range(mime, width, height));
        match range {
            Some((min, max)) => {
                diag::mark(format!("encoder quality range: {min}..{max}"));
                let value = match asked {
                    q if q > 0 => q,
                    -1 => min,
                    -2 => min + (max - min) / 2,
                    _ => max,
                };
                Some(value.clamp(min, max))
            }
            None => {
                diag::mark("encoder quality range: none".to_owned());
                None
            }
        }
    }
    #[cfg(not(all(target_os = "linux", target_env = "ohos")))]
    {
        let _ = (codec, width, height);
        None
    }
}

#[allow(clippy::too_many_arguments)]
fn render_video_slice(
    input: &Path,
    output: &Path,
    frames: u64,
    fade: u64,
    codec: VideoCodec,
    scale: Option<(u32, u32)>,
    // 码率控制（docs/20）：None 走引擎自选（CRF 推算的 VBR），Some 由调用方
    // 指定目标 kbps 与 CBR/VBR——4K 硬编的码率控制验证要从这条口子进。
    bitrate: Option<(u32, bool)>,
    // GPU 侧直接出 NV12（docs/21 §二）：true 即合成器按编码器的 YUV
    // 布局出图，false 为旧的 RGBA 读回 + CPU swscale。
    planar: bool,
    // 编码器输入口（docs/21 §三）：NV12（可来自 GPU）或 RGBA 直喂。
    oh_input: OhInput,
    // 读回直写编码器输入缓冲（docs/23 §八.2）：true 即映射出来的行直接写进
    // OH 输入缓冲，不再先攒一个 12.4MB 的 Vec。
    direct: bool,
    external: bool,
    // 外部纹理的 poll 是否流水化（docs/28 §一）：true 即留一帧在飞，下一帧
    // 提交后再等、再推；false 即旧行为（提交后当场等），做同轮对照。
    external_pipeline: bool,
    // 外部输入是不是 NV12：true 即 GPU 把 Y 与 UV 直接画进编码器的 native
    // buffer（docs/29），false 沿 docs/26–28 的 RGBA 外部纹理。
    external_nv12: bool,
    // 出口按尺寸自动选（docs/30）：true 时上面几个开关只作废纸，函数自己
    // 按每帧 NV12 的字节数在直出与读回之间挑一条。
    auto_route: bool,
    external_drain_every: u32,
    // NV12 转换的 A/B（docs/37）：true 时才走单次 compute dispatch；默认
    // 保留两次 render pass——真机实测两条路径逐字节相同，compute 没有
    // 可测收益，默认就不多背 VkImage 的 storage usage。
    force_compute: bool,
    // 解码放到独立线程、用有界队列交给合成（docs/38）。默认关，入口 74 开。
    decode_ahead: bool,
    // 诊断（docs/40）：每帧记录编码前 NV12 的 CRC32，写进 diag。默认关。
    hash_input: bool,
    // 尾段节流（docs/42）：最后 N 帧按编码器消费速率喂，0 即关。
    tail_pace: u32,
    // CQ 固定质量（docs/42 §七）：0 关；正数为显式质量；-1/-2/-3 取平台
    // 质量范围的 min/mid/max。开 CQ 时 bitrate 不再下发。
    quality: i32,
    project_json: Option<&str>,
) -> std::result::Result<(RenderStats, FrameRate), Error> {
    ensure_hardware_decode();
    // 诊断报告写在输出旁边：报告文件可由 `hdc file recv` 直接取回，
    // hilog 被门控时它是唯一能看到 panic 文本与阶段轨迹的通道。
    let report = output.with_extension("diag.txt");
    diag::set_report(&report);
    diag::mark(format!(
        "render_video_slice begin: input={} output={} frames={frames} fade={fade} codec={} scale={scale:?} bitrate={bitrate:?} planar={planar} oh_input={oh_input:?} direct={direct} external={external} nv12={external_nv12} drain_every={external_drain_every} compute={force_compute} decode_ahead={decode_ahead} tail_pace={tail_pace} quality={quality}",
        input.display(),
        output.display(),
        codec.name()
    ));
    diag::mark(format!("input hash requested: {hash_input}"));
    diag::mark(format!("tail pace requested: {tail_pace} frames"));
    let start = Instant::now();
    let (mut decode_ms, mut composite_ms, mut encode_ms) = (0.0f64, 0.0f64, 0.0f64);
    // docs/38：开预取时，解码耗时由解码线程报，主线程只量"等下一帧"的时间。
    let mut decode_wait_ms = 0.0f64;
    // docs/23：把 composite 拆成"交帧"与"等读回"，再把交帧里的上传与
    // 错误域解析单列——4K 每帧 19.6ms 到底花在 CPU 还是等 GPU 上。
    let (mut composite_submit_ms, mut composite_wait_ms) = (0.0f64, 0.0f64);
    // docs/23 §八.2：直写路径的拷贝由编码器自己计时，这一份是它报上来的。
    let mut composite_copy_ms = 0.0f64;
    // docs/28 §三：外部纹理的"提"里，等编码器给槽与取 native buffer 各记
    // 一段，才分得清那几百毫秒是背压还是手续费。
    let (mut composite_slot_ms, mut composite_slot_native_ms) = (0.0f64, 0.0f64);
    hlog(
        0,
        &format!(
            "render begin: {} frames={} fade={} codec={} scale={:?}",
            input.display(),
            frames,
            fade,
            codec.name(),
            scale
        ),
    );

    let project = if let Some(json) = project_json {
        let (width, height) = scale.unwrap_or((1920, 1080));
        if width == 0 || height == 0 {
            return Err(fail("project", "output dimensions must be non-zero"));
        }
        diag::mark(format!("project timeline export: {width}x{height}"));
        Some(
            preview::build_export_timeline(json, width, height)
                .map_err(|error| fail("project timeline", error))?,
        )
    } else {
        None
    };
    let (source_width, source_height, width, height, rate, timeline, effect_chains, frames) =
        if let Some(built) = project {
            let (width, height) = scale.unwrap_or((1920, 1080));
            (
                width,
                height,
                width,
                height,
                built.rate,
                built.timeline,
                built.effects,
                built.frame_count,
            )
        } else {
            let info = concat_media::probe(input).map_err(|e| fail("probe", e))?;
            let video = info.require_video().map_err(|e| fail("video", e))?;
            let (source_width, source_height) = (video.width, video.height);
            let (width, height) = scale.unwrap_or((source_width, source_height));
            let rate = video.frame_rate;
            diag::mark(format!(
                "probe ok: source {source_width}x{source_height} → target {width}x{height}"
            ));
            (
                source_width,
                source_height,
                width,
                height,
                rate,
                single_clip_timeline(input, width, height, rate, frames),
                HashMap::new(),
                frames,
            )
        };

    // 自动出口（docs/30 §二）：docs/29 §六.1 的账本说明"直出还是读回"不该
    // 由调用方猜。每帧 NV12 到 5.5MiB 以上走直出（GPU 画进编码器的 native
    // buffer），以下走读回直写（`gpu-nv12-direct`）——两条都是已经验证过的
    // 通路，这里只做选择。显式开关仍然保留给 A/B（49/50/51 与 31）。
    let mut planar = planar;
    let mut oh_input = oh_input;
    let mut direct = direct;
    let mut external = external;
    let mut external_nv12 = external_nv12;
    if auto_route {
        if auto_exit_bytes(width, height) >= AUTO_DIRECT_BYTES {
            external_nv12 = true;
            external = false;
            planar = false;
            direct = false;
            oh_input = OhInput::Nv12;
            diag::mark(format!(
                "auto route: {width}x{height} ({} bytes/frame) → external NV12 straight-out",
                auto_exit_bytes(width, height)
            ));
        } else {
            external_nv12 = false;
            external = false;
            planar = true;
            direct = true;
            oh_input = OhInput::Nv12;
            diag::mark(format!(
                "auto route: {width}x{height} ({} bytes/frame) → NV12 readback direct",
                auto_exit_bytes(width, height)
            ));
        }
    }

    // 单片段导出保留顺序解码/预取；工程导出按 plan_frame 打开每条活跃视频轨。
    let mut project_sources: HashMap<ClipId, preview::LayerSession> = HashMap::new();
    let mut feed = if project_json.is_none() && decode_ahead {
        let bytes = auto_exit_bytes(source_width, source_height) as usize;
        let feed = DecodeFeed::open(input, bytes)?;
        diag::mark(format!(
            "decode ahead on: queue depth {} ({} bytes/frame)",
            feed.depth, bytes
        ));
        Some(feed)
    } else {
        None
    };
    let mut reader = if project_json.is_none() && feed.is_none() {
        Some(
            Decoder::open(input, &DecodeOptions::default().deep(false))
                .map_err(|e| fail("open decoder", e))?,
        )
    } else {
        None
    };
    diag::mark(if feed.is_some() {
        "decoder thread started"
    } else {
        "decoder open ok"
    });
    // Phase 2：编码候选引擎自选。ohos 上 H264/HEVC 走 OH_AVCodec 硬编
    // （encode/oh.rs），被拒则落到 FFmpeg 候选（此处为 mpeg4 软编）。
    let mut options = EncodeOptions {
        codec,
        oh_input,
        ..EncodeOptions::default()
    };
    // 平台硬编的 NV12 输入口按全范围读（docs/21 §三回读：limited 的 16/235
    // 被当成 0/255 落地，黑场抬到 19、白切到 234）。给它全范围样本，流也标
    // 全范围，两端才对得上。
    #[cfg(all(target_os = "linux", target_env = "ohos"))]
    if (planar || external_nv12) && oh_input == OhInput::Nv12 {
        options.color_range = concat_media::ColorRange::Full;
    }
    if let Some((kbps, cbr)) = bitrate {
        options.bitrate_kbps = kbps;
        options.rate_mode = if cbr { RateMode::Cbr } else { RateMode::Vbr };
    }
    // CQ（docs/42 §七）：固定质量，bitrate 不下发——平台拒绝同时带两者的格式。
    let cq_quality = resolve_cq_quality(codec, width, height, quality);
    if let Some(value) = cq_quality {
        options.quality = Some(value);
        diag::mark(format!("encoder quality: CQ {value} (bitrate dropped)"));
    } else if quality != 0 {
        diag::mark(format!(
            "encoder quality: {quality} requested but no CQ range; keeping rate control"
        ));
    }
    let mut encoder =
        Encoder::create(output, width, height, rate, &options).map_err(|e| fail("encoder", e))?;
    #[cfg(all(target_os = "linux", target_env = "ohos"))]
    encoder.set_external_drain_every(external_drain_every);
    #[cfg(not(all(target_os = "linux", target_env = "ohos")))]
    let _ = external_drain_every;
    #[cfg(all(target_os = "linux", target_env = "ohos"))]
    if hash_input {
        encoder.set_input_hash(true);
        diag::mark("input hash on: every frame's NV12 digest before encode");
    }
    #[cfg(not(all(target_os = "linux", target_env = "ohos")))]
    let _ = hash_input;
    // 尾段节流（docs/42）：把最后几帧按编码器的消费速率喂，等 EOS 时输入
    // 队列的深浅与流中间一致——VENC 的 flush 决策才有机会固定住。
    #[cfg(all(target_os = "linux", target_env = "ohos"))]
    if tail_pace > 0 {
        let tail = tail_pace.min(frames as u32);
        encoder.set_tail_pace(frames, tail);
        diag::mark(format!(
            "tail pace on: last {tail} frames fed one in one out"
        ));
    }
    #[cfg(not(all(target_os = "linux", target_env = "ohos")))]
    let _ = tail_pace;
    let encoder_name = encoder.encoder_name().to_owned();
    let hardware = encoder.on_hardware();
    diag::mark(format!(
        "encoder ok: {encoder_name} hw={hardware} {width}x{height} input={oh_input:?}"
    ));
    // 码控能力（docs/42）：平台是否给这个 mime/尺寸提供 CQ（固定质量）——
    // 若不提供，"固定 QP/CQP 对照"这条路在公开 NDK 上就是关的，只剩 CBR/VBR。
    #[cfg(all(target_os = "linux", target_env = "ohos"))]
    {
        let mime = match codec {
            VideoCodec::H264 => Some(concat_ohcodec::Mime::Avc),
            VideoCodec::Hevc => Some(concat_ohcodec::Mime::Hevc),
            _ => None,
        };
        match mime.and_then(|mime| concat_ohcodec::VideoEncoder::bitrate_modes(mime, width, height))
        {
            Some(modes) => diag::mark(format!(
                "encoder bitrate modes: cbr={} vbr={} cq={}",
                modes[0], modes[1], modes[2]
            )),
            None => diag::mark("encoder bitrate modes: none (no hardware encoder at this size)"),
        }
    }
    // GPU（wgpu），或无 GPU 时的软件适配器——真机上预期走 Vulkan（麒麟 9020）。
    let mut compositor = WgpuCompositor::new().ok_or_else(|| {
        fail(
            "gpu",
            "no GPU or software renderer is available to draw with",
        )
    })?;
    diag::mark("compositor ok");
    // 编码器要不要 YUV 出图：要，就让合成这一趟里顺带把 RGB 变成 NV12，
    // 读回从 33MB/帧 降到 12MB/帧（4K）。
    let yuv_layout = encoder.yuv_layout();
    let plane = planar && yuv_layout.is_some();
    if plane {
        compositor.planar(yuv_layout);
    }
    #[cfg(all(target_os = "linux", target_env = "ohos"))]
    let mut external_renderer = if (external || external_nv12) && !plane && !direct {
        let format = if external_nv12 {
            ExternalFormat::Nv12
        } else {
            ExternalFormat::Rgba
        };
        match ExternalRenderer::new(
            &compositor,
            &encoder,
            external_pipeline,
            format,
            force_compute,
        ) {
            Ok(renderer) => Some(renderer),
            Err(error) => {
                log::warn!("external texture unavailable, keeping RGBA readback: {error}");
                None
            }
        }
    } else {
        None
    };
    #[cfg(not(all(target_os = "linux", target_env = "ohos")))]
    let external_renderer: Option<()> = None;
    #[cfg(not(all(target_os = "linux", target_env = "ohos")))]
    {
        let _ = external;
        let _ = external_pipeline;
        let _ = external_nv12;
    }
    let external_active = external_renderer.is_some();
    diag::mark(format!(
        "external renderer: {} (pipeline {})",
        if external_active {
            "active"
        } else if (external || external_nv12) && !plane && !direct {
            "requested but unavailable (RGBA readback fallback)"
        } else {
            "not requested"
        },
        if external_pipeline { "on" } else { "off" }
    ));
    let mut path_kind = if external_active && external_nv12 {
        if external_pipeline {
            "gpu-nv12-external-pipelined".to_owned()
        } else {
            "gpu-nv12-external".to_owned()
        }
    } else if external_active {
        if external_pipeline {
            "gpu-rgba-external-pipelined".to_owned()
        } else {
            "gpu-rgba-external".to_owned()
        }
    } else if plane && direct {
        "gpu-nv12-direct".to_owned()
    } else if plane {
        "gpu-nv12".to_owned()
    } else if oh_input == OhInput::Rgba {
        if external {
            "gpu-rgba-external-fallback".to_owned()
        } else {
            "gpu-rgba".to_owned()
        }
    } else {
        "cpu-sws-nv12".to_owned()
    };
    if auto_route {
        path_kind.push_str("-auto");
    }
    if external_active {
        path_kind.push_str(&format!("-drain{}", external_drain_every.max(1)));
        if external_nv12 {
            if force_compute && compositor.supports_nv12_storage_textures() {
                path_kind.push_str("-planes125-compute");
            } else {
                path_kind.push_str("-planes125");
            }
        }
    }

    // 合成与编码重叠：submit 丢给 GPU 一帧，collect 取回更早的一帧再编码，
    // 两帧在飞时读回等待被上一帧的编码盖住。
    let mut in_flight: Vec<()> = Vec::new();
    // 读回这一侧的行跨距（docs/32）：`(padded_row, row_bytes, rows)`，第一帧
    // 记一次。它和编码器槽的 stride 是两个独立的对齐约定（wgpu 的
    // `COPY_BYTES_PER_ROW_ALIGNMENT` 256 对编码器的 64），把两个数并排打进
    // diag 才能说清为什么读回的拷贝是"两段跨距流"而不是一条顺序流。
    let mut readback_stride: Option<(usize, usize, usize)> = None;
    // 解码状态的标定样本（docs/33）：设备有两种可切换的解码状态，差 2 倍，
    // 只有设备重启能清，应用层看不出来。这里把前 16 帧的单帧解码耗时留下，
    // finish 之后取中位数打进 diag——每份账本自带"当时是快态还是慢态"，不用
    // 再靠事后回忆。
    let mut decode_probe_ms: Vec<f64> = Vec::new();
    for index in 0..frames {
        let mut plan = plan_frame(&timeline, rate.time_of_frame(index as i64));
        let mut decode_one_ms = 0.0f64;
        if project_json.is_some() {
            for layer in &mut plan.layers {
                if !project_sources.contains_key(&layer.clip) {
                    let session = preview::LayerSession::open(
                        &layer.media,
                        width,
                        height,
                        true,
                        false,
                        true,
                        preview::PROXY_FULL,
                        1000.0 / (1.0 / rate.frame_duration().as_f64()),
                    )
                    .map_err(|error| fail("project decode", error))?;
                    project_sources.insert(layer.clip, session);
                }
                let session = project_sources
                    .get_mut(&layer.clip)
                    .expect("inserted just above");
                let (frame, took) = session
                    .frame_at_timed(layer.source_time)
                    .map_err(|error| fail("project decode", error))?;
                decode_one_ms += took;
                layer.source = Some(frame);
                if let Some(chain) = effect_chains.get(&layer.clip) {
                    let at = timeline
                        .clip(layer.clip)
                        .map(|clip| clip.fraction_at(plan.time))
                        .unwrap_or(0.0);
                    layer.effects = concat_effects::Catalogue::builtin()
                        .shader_passes_at(chain, at, None);
                }
            }
        } else {
            for layer in &mut plan.layers {
                let frame = match feed.as_mut() {
                    Some(feed) => {
                        let waited = Instant::now();
                        let (frame, took) = feed.next()?;
                        decode_wait_ms += waited.elapsed().as_secs_f64() * 1000.0;
                        decode_one_ms += took;
                        frame
                    }
                    None => {
                        let began = Instant::now();
                        let frame = reader
                            .as_mut()
                            .expect("reader is open when no feed is")
                            .next_frame()
                            .map_err(|e| fail("decode", e))?
                            .ok_or_else(|| fail("decode", "the stream ended early"))?;
                        decode_one_ms += began.elapsed().as_secs_f64() * 1000.0;
                        frame
                    }
                };
                layer.source = Some(std::sync::Arc::new(frame));
            }
        }
        decode_ms += decode_one_ms;
        if index < 16 {
            decode_probe_ms.push(decode_one_ms);
        }
        if external_renderer.is_some() {
            diag::mark(format!("frame {index}: decoded"));
        }
        for layer in &mut plan.layers {
            layer.opacity *= fade_in(index, fade);
        }
        #[cfg(all(target_os = "linux", target_env = "ohos"))]
        {
            let result = external_renderer
                .as_mut()
                .map(|renderer| renderer.render(&mut compositor, &mut encoder, &plan, index));
            match result {
                Some(Ok(Some(timing))) => {
                    composite_ms += timing.submit_ms + timing.wait_ms;
                    composite_submit_ms += timing.submit_ms;
                    composite_wait_ms += timing.wait_ms;
                    composite_slot_ms += timing.slot_query_ms;
                    composite_slot_native_ms += timing.slot_native_ms;
                    encode_ms += timing.encode_ms;
                    continue;
                }
                Some(Ok(None)) => {
                    // 走到这里说明这一帧还没占到槽就被拒了：此前推过的帧
                    // 都在文件里，接着用读回补完剩下的帧，文件仍然完整。
                    log::warn!("external texture frame {index} fell back to RGBA readback");
                    external_renderer = None;
                    compositor = WgpuCompositor::new().ok_or_else(|| {
                        fail("gpu fallback", "could not recreate the GPU compositor")
                    })?;
                    // NV12 的槽没占到，读回的是 RGBA：编码器仍在 NV12 口，
                    // 由要帧那条路径自己转（`write_frame` 的 scaler）。
                    path_kind = if external_nv12 {
                        "gpu-nv12-external-fallback".to_owned()
                    } else {
                        "gpu-rgba-external-fallback".to_owned()
                    };
                }
                Some(Err(error)) => return Err(fail("external encode", error)),
                None => {}
            }
        }
        let composite_started = Instant::now();
        if compositor.submit(&plan) {
            in_flight.push(());
            let elapsed = composite_started.elapsed().as_secs_f64() * 1000.0;
            composite_ms += elapsed;
            composite_submit_ms += elapsed;
        } else {
            // 合成器不收流水（软件适配器或已在飞的太满）：当场画完再编码。
            let composed = compositor.render(&plan);
            composite_ms += composite_started.elapsed().as_secs_f64() * 1000.0;
            let encode_started = Instant::now();
            encoder
                .write_frame(&composed)
                .map_err(|e| fail("encode", e))?;
            encode_ms += encode_started.elapsed().as_secs_f64() * 1000.0;
            continue;
        }
        // docs/23：把在飞窗口从 2 试到 3（`READBACKS` 的上限）并没有让
        // 读回等待变小——解码与 GPU 不并行，排队更深的帧也等不到 GPU 先
        // 做完（见报告 §四）。窗口留在 2：少一帧延迟与 12MB 常驻。
        while in_flight.len() >= 2 {
            if direct {
                // 直写（docs/23 §八.2）：映射出来的行直接写进编码器的输入
                // 缓冲，不再先攒一个 12.4MB 的 Vec；拷贝的耗时由编码器自己
                // 计（`Encoder::copy_ms`），这里只把它的账接过来。
                let collect_started = Instant::now();
                let copy_before = encoder.copy_ms();
                let mut put_ms = 0.0f64;
                let result = compositor.collect_mapped(|mapped| {
                    let put_started = Instant::now();
                    let written = match mapped {
                        Some(picture) => match picture.yuv_layout() {
                            Some(layout) => {
                                if readback_stride.is_none()
                                    && let Some(first) = picture.planes.first()
                                {
                                    readback_stride =
                                        Some((first.padded_row, first.row_bytes, first.rows));
                                }
                                let planes: Vec<concat_media::encode::PlaneRows<'_>> = picture
                                    .planes
                                    .iter()
                                    .map(|plane| concat_media::encode::PlaneRows {
                                        bytes: &picture.data[plane.offset
                                            ..plane.offset + plane.padded_row * plane.rows],
                                        padded_row: plane.padded_row,
                                        row_bytes: plane.row_bytes,
                                        rows: plane.rows,
                                    })
                                    .collect();
                                encoder.write_yuv_planes(layout, &planes)
                            }
                            None => match picture.drawn() {
                                Some(Drawn::Yuv(picture)) => encoder.write_yuv(&picture),
                                Some(Drawn::Rgba(frame)) => encoder.write_frame(&frame),
                                None => encoder.write_frame(&Frame::black(width, height)),
                            },
                        },
                        None => encoder.write_frame(&Frame::black(width, height)),
                    };
                    put_ms = put_started.elapsed().as_secs_f64() * 1000.0;
                    written
                });
                let elapsed = collect_started.elapsed().as_secs_f64() * 1000.0;
                in_flight.remove(0);
                let copied = encoder.copy_ms() - copy_before;
                let encoded = (put_ms - copied).max(0.0);
                // 合 = 交帧 + 等读回（含直写的拷贝）；编只算编码器自己的
                // query/push/drain，不再把拷贝那一段算两遍。
                composite_ms += (elapsed - encoded).max(0.0);
                composite_wait_ms += (elapsed - put_ms).max(0.0);
                composite_copy_ms += copied;
                encode_ms += encoded;
                match result {
                    Some(Ok(())) => {}
                    Some(Err(error)) => return Err(fail("encode", error)),
                    None => break,
                }
            } else {
                let collect_started = Instant::now();
                let Some(drawn) = compositor.collect() else {
                    break;
                };
                in_flight.remove(0);
                let elapsed = collect_started.elapsed().as_secs_f64() * 1000.0;
                composite_ms += elapsed;
                composite_wait_ms += elapsed;
                let encode_started = Instant::now();
                match drawn {
                    Drawn::Yuv(picture) => encoder.write_yuv(&picture),
                    Drawn::Rgba(frame) => encoder.write_frame(&frame),
                }
                .map_err(|e| fail("encode", e))?;
                encode_ms += encode_started.elapsed().as_secs_f64() * 1000.0;
            }
        }
    }
    while let Some(drawn) = compositor.collect() {
        if !in_flight.is_empty() {
            in_flight.remove(0);
        }
        let encode_started = Instant::now();
        match drawn {
            Drawn::Yuv(picture) => encoder.write_yuv(&picture),
            Drawn::Rgba(frame) => encoder.write_frame(&frame),
        }
        .map_err(|e| fail("encode", e))?;
        encode_ms += encode_started.elapsed().as_secs_f64() * 1000.0;
    }

    // 流水化的最后一帧还在飞：把它等掉、推给编码器，否则会少一帧
    // （docs/28 §一）。这里失败即整趟失败——那一帧已经没法补了。
    #[cfg(all(target_os = "linux", target_env = "ohos"))]
    if let Some(renderer) = external_renderer.as_mut()
        && let Some((wait_ms, push_ms)) = renderer
            .flush(compositor.device(), &mut encoder)
            .map_err(|error| fail("external encode", error))?
    {
        composite_ms += wait_ms;
        composite_wait_ms += wait_ms;
        encode_ms += push_ms;
    }

    if (external || external_nv12) && encoder.written() != frames {
        return Err(fail(
            "encode",
            format!("accepted {} of {frames} frames", encoder.written()),
        ));
    }
    let finish_started = Instant::now();
    encoder.finish().map_err(|e| fail("finish", e))?;
    encode_ms += finish_started.elapsed().as_secs_f64() * 1000.0;
    // docs/30 §三：外部输入交回编码器的 1.9ms/帧固定成本，拆成取缓冲、
    // 写 attr、校验 native、交回与读包五段——只有拆开才知道该省哪一段。
    #[cfg(all(target_os = "linux", target_env = "ohos"))]
    {
        let (segments, count, call, drain) = encoder.push_breakdown_ns();
        let (every, output_queries, drain_batches) = encoder.external_drain_schedule();
        let (pitch, pitch_slot) = encoder.nv12_pitch_seen();
        if !decode_probe_ms.is_empty() {
            let mut sorted = decode_probe_ms.clone();
            sorted.sort_by(|a, b| a.partial_cmp(b).unwrap_or(std::cmp::Ordering::Equal));
            let median = sorted[sorted.len() / 2];
            let megapixels = (source_width as f64 * source_height as f64) / 1.0e6;
            let per_mp = median / megapixels.max(0.01);
            // 标定只对 4K 级的源有意义：docs/33 的两个状态是在 4K 源上量的
            // （快 2.2ms/百万像素、慢 4.4ms/百万像素）。小源不判，只记数。
            let verdict = if megapixels >= 4.0 {
                if per_mp < 3.0 {
                    " · fast state"
                } else {
                    " · SLOW state"
                }
            } else {
                ""
            };
            diag::mark(format!(
                "decode state: {median:.1}ms/frame ({per_mp:.1}ms per megapixel) over the first {} decoded frames{verdict}",
                sorted.len()
            ));
        }
        if pitch > 0 {
            diag::mark(format!(
                "nv12 input pitch {pitch} for {width}x{height} (slot {pitch_slot}, {} bytes of row padding)",
                pitch.saturating_sub(width as usize)
            ));
        }
        if let Some((padded_row, row_bytes, rows)) = readback_stride {
            diag::mark(format!(
                "nv12 readback row stride {padded_row} for {row_bytes}x{rows} ({} bytes of row padding, wgpu 256-byte alignment)",
                padded_row.saturating_sub(row_bytes)
            ));
        }
        if count > 0 {
            diag::mark(format!(
                "push breakdown: get {:.2}ms attr {:.2}ms native {:.2}ms queue {:.2}ms · call {:.2}ms · drain {:.2}ms over {count} pushes · every {every} frames · {output_queries} output queries · {drain_batches} drain batches",
                segments[0] as f64 / 1e6,
                segments[1] as f64 / 1e6,
                segments[2] as f64 / 1e6,
                segments[3] as f64 / 1e6,
                call as f64 / 1e6,
                drain as f64 / 1e6,
            ));
        }
        let (tail, pending, waits, wait_ns, gave_up) = encoder.tail_pace_report();
        if tail > 0 {
            diag::mark(format!(
                "tail pace: last {tail} frames, queue depth {pending}, waits {waits}, {:.1}ms waited{}",
                wait_ns as f64 / 1e6,
                if gave_up {
                    " (gave up: the encoder held its packets)"
                } else {
                    ""
                }
            ));
        }
    }
    // 诊断（docs/40）：编码前 NV12 的逐帧摘要。串行与预取两次导出比这张表，
    // 就能回答“像素输入是否完全一致”——MP4 哈希会因编码器变体而不同，
    // 这张表不会。
    #[cfg(all(target_os = "linux", target_env = "ohos"))]
    {
        let hashes = encoder.input_hashes();
        for (frame, luma, chroma) in hashes {
            diag::mark(format!(
                "input hash frame {frame}: y {luma:08x} uv {chroma:08x}"
            ));
        }
        diag::mark(format!("input hash total: {} frames", hashes.len()));
    }
    // 预取线程收尾（docs/38）：等它退出。总耗时若明显小于 解+合+编，差值
    // 就是解码与合成真正重叠掉的部分——这一行是判断"预取有没有用"的直接证据。
    if let Some(feed) = feed.as_mut() {
        let (fed_frames, fed_ms) = feed.finish();
        diag::mark(format!(
            "decode ahead: {fed_frames} frames on thread, {fed_ms:.1}ms decoded, main waited {decode_wait_ms:.1}ms"
        ));
    }
    let output_bytes = std::fs::metadata(output)
        .map(|m| m.len() as f64)
        .unwrap_or(0.0);
    let (_prepare_ms, upload_ms, scope_ms, poll_ms, copy_ms) = compositor.breakdown_ms();
    let stats = RenderStats {
        frames: frames as f64,
        width,
        height,
        encoder: encoder_name,
        hardware,
        elapsed_ms: start.elapsed().as_secs_f64() * 1000.0,
        decode_ms,
        composite_ms,
        composite_submit_ms,
        composite_wait_ms,
        composite_poll_ms: poll_ms,
        composite_copy_ms: if direct { composite_copy_ms } else { copy_ms },
        composite_slot_ms,
        composite_slot_native_ms,
        upload_ms,
        scope_ms,
        encode_ms,
        output_bytes,
        output: output.display().to_string(),
        path: path_kind.to_owned(),
    };
    hlog(
        0,
        &format!(
            "render ok: {} frames {}x{} {} hw={} path={} {:.1}ms (dec {:.1} comp {:.1} [submit {:.1} wait {:.1} poll {:.1} copy {:.1} slot {:.1}+{:.1} upload {:.1} scope {:.1}] enc {:.1}) {} bytes",
            stats.encoder,
            stats.width,
            stats.height,
            stats.output,
            stats.hardware,
            stats.path,
            stats.elapsed_ms,
            stats.decode_ms,
            stats.composite_ms,
            stats.composite_submit_ms,
            stats.composite_wait_ms,
            stats.composite_poll_ms,
            stats.composite_copy_ms,
            stats.composite_slot_ms,
            stats.composite_slot_native_ms,
            stats.upload_ms,
            stats.scope_ms,
            stats.encode_ms,
            stats.output_bytes
        ),
    );
    Ok((stats, rate))
}

/// AsyncTask 的载荷：渲染跑在 libuv 线程池（compute），不阻塞 ArkTS 主线程
/// ——90 帧渲染如果同步占住主线程会触发 ohos 的 appfreeze 看门狗。
/// napi-ohos 惯用法：实现 ScopedTask，#[napi] 函数直接返回 AsyncTask（→ JS Promise）。
struct RenderTask {
    input: PathBuf,
    output: PathBuf,
    frames: u64,
    fade: u64,
    codec: VideoCodec,
    /// 输出尺寸：None 即源尺寸；有值时合成器按此分辨率重采样（基准放大用）。
    scale: Option<(u32, u32)>,
    /// 码率控制（docs/20）：None 引擎自选，Some(kbps, cbr) 指定目标。
    bitrate: Option<(u32, bool)>,
}

impl ScopedTask<'_> for RenderTask {
    type Output = RenderStats;
    type JsValue = RenderStats;

    fn compute(&mut self) -> Result<Self::Output, Error> {
        let (stats, _) = render_video_slice(
            &self.input,
            &self.output,
            self.frames,
            self.fade,
            self.codec,
            self.scale,
            self.bitrate,
            true,
            OhInput::Nv12,
            false,
            false,
            false,
            false,
            false,
            1,
            false,
            false,
            false,
            0,
            0,
            None,
        )?;
        Ok(stats)
    }

    fn resolve(
        &mut self,
        _env: &napi_ohos::Env,
        output: Self::Output,
    ) -> Result<Self::JsValue, Error> {
        Ok(output)
    }
}

/// 端到端切片（异步）：解码 → GPU 合成（含淡入）→ 编码 → 容器封装。
/// `codec`："h264"/"hevc"（ohos 上走 OH_AVCodec 硬编）或 "mpeg4"（软编对照），
/// 空串取引擎自选（WORKING）。`scale_width`/`scale_height` 为 0 时按源尺寸。
/// ArkTS 侧拿到 Promise<RenderStats>。
#[napi(ts_return_type = "Promise<RenderStats>")]
pub fn render_clip(
    input: String,
    output: String,
    frames: u32,
    fade: u32,
    codec: String,
    scale_width: u32,
    scale_height: u32,
) -> Result<AsyncTask<RenderTask>, Error> {
    let codec = if codec.trim().is_empty() {
        VideoCodec::WORKING
    } else if codec.trim().eq_ignore_ascii_case("mpeg4") {
        // 软编对照：FFmpeg 原生 MPEG-4 Part 2（parse 不含它——它不是导出候选）。
        VideoCodec::Mpeg4
    } else {
        VideoCodec::parse(&codec).ok_or_else(|| fail("codec", format!("unknown codec {codec}")))?
    };
    let scale = (scale_width > 0 && scale_height > 0).then_some((scale_width, scale_height));
    Ok(AsyncTask::new(RenderTask {
        input: PathBuf::from(input),
        output: PathBuf::from(output),
        frames: frames as u64,
        fade: fade as u64,
        codec,
        scale,
        bitrate: None,
    }))
}

/// 指定码率的渲染（docs/20）：与 [`render_clip`] 同一条管线，只把编码器
/// 的码率控制改成调用方给的目标——4K 硬编是 CBR 还是 VBR、实测码率落不落
/// 在目标上，都要从这条单独的入口量，不能靠引擎默认。
struct RenderRateTask {
    input: PathBuf,
    output: PathBuf,
    frames: u64,
    fade: u64,
    codec: VideoCodec,
    scale: Option<(u32, u32)>,
    kbps: u32,
    cbr: bool,
    /// 合成器是否按编码器的 YUV 出图（docs/21 §二）。
    planar: bool,
    /// 编码器输入口（docs/21 §三）。
    oh_input: OhInput,
    /// 读回直写编码器输入缓冲（docs/23 §八.2）。
    direct: bool,
    external: bool,
    /// 外部纹理的 poll 是否流水化（docs/28 §一）。
    external_pipeline: bool,
    /// 外部输入是不是 NV12（文档 docs/29）：GPU 直接把 Y 与 UV 画进编码器
    /// 的 native buffer，不再喂 RGBA。
    external_nv12: bool,
    /// 自动出口（docs/30）：按输出尺寸选直出或读回，调用方只给尺寸。
    auto_route: bool,
    external_drain_every: u32,
    /// NV12 转换强制走单次 compute dispatch（docs/37 的同机 A/B 开关）。
    force_compute: bool,
    /// 解码放到独立线程（docs/38）：入口 74 打开，其余保持串行。
    decode_ahead: bool,
    /// 编码前逐帧 NV12 摘要（docs/40）：只给证据入口开。
    hash_input: bool,
    /// 尾段节流（docs/42）：最后 N 帧按编码器消费速率喂，0 即关。
    tail_pace: u32,
    /// CQ 固定质量（docs/42 §七）：0 关；正数显式；-1/-2/-3 取范围的
    /// min/mid/max。
    quality: i32,
}

impl ScopedTask<'_> for RenderRateTask {
    type Output = RenderStats;
    type JsValue = RenderStats;

    fn compute(&mut self) -> Result<Self::Output, Error> {
        let (stats, _) = render_video_slice(
            &self.input,
            &self.output,
            self.frames,
            self.fade,
            self.codec,
            self.scale,
            Some((self.kbps, self.cbr)),
            self.planar,
            self.oh_input,
            self.direct,
            self.external,
            self.external_pipeline,
            self.external_nv12,
            self.auto_route,
            self.external_drain_every,
            self.force_compute,
            self.decode_ahead,
            self.hash_input,
            self.tail_pace,
            self.quality,
            None,
        )?;
        Ok(stats)
    }

    fn resolve(
        &mut self,
        _env: &napi_ohos::Env,
        output: Self::Output,
    ) -> Result<Self::JsValue, Error> {
        Ok(output)
    }
}

/// 指定码率的切片渲染（异步）：`kbps` 是目标码率，`cbr` 决定恒定还是可变；
/// 其余参数同 [`render_clip`]。ArkTS 侧拿到 Promise<RenderStats>。
#[napi(ts_return_type = "Promise<RenderStats>")]
pub fn render_clip_rate(
    input: String,
    output: String,
    frames: u32,
    fade: u32,
    codec: String,
    scale_width: u32,
    scale_height: u32,
    kbps: u32,
    cbr: bool,
) -> Result<AsyncTask<RenderRateTask>, Error> {
    let codec = if codec.trim().is_empty() {
        VideoCodec::WORKING
    } else {
        VideoCodec::parse(&codec).ok_or_else(|| fail("codec", format!("unknown codec {codec}")))?
    };
    let scale = (scale_width > 0 && scale_height > 0).then_some((scale_width, scale_height));
    Ok(AsyncTask::new(RenderRateTask {
        input: PathBuf::from(input),
        output: PathBuf::from(output),
        frames: frames as u64,
        fade: fade as u64,
        codec,
        scale,
        kbps,
        cbr,
        planar: true,
        oh_input: OhInput::Nv12,
        direct: false,
        external: false,
        external_pipeline: false,
        external_nv12: false,
        auto_route: false,
        external_drain_every: 1,
        force_compute: false,
        decode_ahead: false,
        hash_input: false,
        tail_pace: 0,
        quality: 0,
    }))
}

/// 合成/输入口 A/B 的切片渲染（docs/21）：和 [`render_clip_rate`] 同一条
/// 管线，只多两个开关——`planar` 让 GPU 在合成这趟里直接出 NV12（false 走
/// 旧的 RGBA 读回 + CPU swscale），`input` 选编码器输入口（"rgba" 为 RGBA
/// 直喂，其余按 NV12）。两条开关同屏对照，才知道 4K 的合成段和编码段各
/// 省在哪里。
#[napi(ts_return_type = "Promise<RenderStats>")]
pub fn render_clip_ex(
    input: String,
    output: String,
    frames: u32,
    fade: u32,
    codec: String,
    scale_width: u32,
    scale_height: u32,
    kbps: u32,
    cbr: bool,
    planar: bool,
    input_format: String,
) -> Result<AsyncTask<RenderRateTask>, Error> {
    let codec = if codec.trim().is_empty() {
        VideoCodec::WORKING
    } else {
        VideoCodec::parse(&codec).ok_or_else(|| fail("codec", format!("unknown codec {codec}")))?
    };
    let scale = (scale_width > 0 && scale_height > 0).then_some((scale_width, scale_height));
    let oh_input = if input_format.trim().eq_ignore_ascii_case("rgba") {
        OhInput::Rgba
    } else {
        OhInput::Nv12
    };
    Ok(AsyncTask::new(RenderRateTask {
        input: PathBuf::from(input),
        output: PathBuf::from(output),
        frames: frames as u64,
        fade: fade as u64,
        codec,
        scale,
        kbps,
        cbr,
        planar,
        oh_input,
        direct: false,
        external: false,
        external_pipeline: false,
        external_nv12: false,
        auto_route: false,
        external_drain_every: 1,
        force_compute: false,
        decode_ahead: false,
        hash_input: false,
        tail_pace: 0,
        quality: 0,
    }))
}

/// 直写编码器输入缓冲的切片渲染（docs/23 §八.2）：与 [`render_clip_rate`]
/// 同一条管线（GPU 出 NV12），只把读回的那一步换成"映射出来的行直接写进
/// OH 输入缓冲"——不再先攒一个 12.4MB 的 Vec，4K 每帧少一次内存往返。
#[napi(ts_return_type = "Promise<RenderStats>")]
pub fn render_clip_direct(
    input: String,
    output: String,
    frames: u32,
    fade: u32,
    codec: String,
    scale_width: u32,
    scale_height: u32,
    kbps: u32,
    cbr: bool,
) -> Result<AsyncTask<RenderRateTask>, Error> {
    let codec = if codec.trim().is_empty() {
        VideoCodec::WORKING
    } else {
        VideoCodec::parse(&codec).ok_or_else(|| fail("codec", format!("unknown codec {codec}")))?
    };
    let scale = (scale_width > 0 && scale_height > 0).then_some((scale_width, scale_height));
    Ok(AsyncTask::new(RenderRateTask {
        input: PathBuf::from(input),
        output: PathBuf::from(output),
        frames: frames as u64,
        fade: fade as u64,
        codec,
        scale,
        kbps,
        cbr,
        planar: true,
        oh_input: OhInput::Nv12,
        direct: true,
        external: false,
        external_pipeline: false,
        external_nv12: false,
        auto_route: false,
        external_drain_every: 1,
        force_compute: false,
        decode_ahead: false,
        hash_input: false,
        tail_pace: 0,
        quality: 0,
    }))
}

/// 零拷贝外部纹理的切片渲染（docs/26、docs/28）：`pipeline` 决定 GPU 的
/// `poll(Wait)` 放在哪——true 即留一帧在飞、下一帧提交后再等（docs/28 §一），
/// false 即提交后当场等，作为同轮 A/B 的对照。
#[napi(ts_return_type = "Promise<RenderStats>")]
pub fn render_clip_external(
    input: String,
    output: String,
    frames: u32,
    fade: u32,
    codec: String,
    scale_width: u32,
    scale_height: u32,
    kbps: u32,
    cbr: bool,
    pipeline: bool,
) -> Result<AsyncTask<RenderRateTask>, Error> {
    let codec = if codec.trim().is_empty() {
        VideoCodec::WORKING
    } else {
        VideoCodec::parse(&codec).ok_or_else(|| fail("codec", format!("unknown codec {codec}")))?
    };
    let scale = (scale_width > 0 && scale_height > 0).then_some((scale_width, scale_height));
    Ok(AsyncTask::new(RenderRateTask {
        input: PathBuf::from(input),
        output: PathBuf::from(output),
        frames: frames as u64,
        fade: fade as u64,
        codec,
        scale,
        kbps,
        cbr,
        planar: false,
        oh_input: OhInput::Rgba,
        direct: false,
        external: true,
        external_pipeline: pipeline,
        external_nv12: false,
        auto_route: false,
        external_drain_every: 1,
        force_compute: false,
        decode_ahead: false,
        hash_input: false,
        tail_pace: 0,
        quality: 0,
    }))
}

/// GPU 直出 YUV 到编码器的 native buffer（docs/29）：合成目标不再是
/// RGBA，而是编码器那块 NV12 输入缓冲——按它的行跨距导入成一块 R8 图，
/// 一次画进 Y 与 UV 两个平面。编码器不再做 RGBA→NV12，也没有 33MB/帧的
/// 上传；`pipeline` 同 [`render_clip_external`]，决定 poll 放在哪。
#[napi(ts_return_type = "Promise<RenderStats>")]
pub fn render_clip_external_nv12(
    input: String,
    output: String,
    frames: u32,
    fade: u32,
    codec: String,
    scale_width: u32,
    scale_height: u32,
    kbps: u32,
    cbr: bool,
    pipeline: bool,
    drain_every: u32,
) -> Result<AsyncTask<RenderRateTask>, Error> {
    let codec = if codec.trim().is_empty() {
        VideoCodec::WORKING
    } else {
        VideoCodec::parse(&codec).ok_or_else(|| fail("codec", format!("unknown codec {codec}")))?
    };
    let scale = (scale_width > 0 && scale_height > 0).then_some((scale_width, scale_height));
    Ok(AsyncTask::new(RenderRateTask {
        input: PathBuf::from(input),
        output: PathBuf::from(output),
        frames: frames as u64,
        fade: fade as u64,
        codec,
        scale,
        kbps,
        cbr,
        planar: false,
        oh_input: OhInput::Nv12,
        direct: false,
        external: false,
        external_pipeline: pipeline,
        external_nv12: true,
        auto_route: false,
        external_drain_every: drain_every.clamp(1, 32),
        force_compute: false,
        decode_ahead: false,
        hash_input: false,
        tail_pace: 0,
        quality: 0,
    }))
}

/// 自动出口（docs/30 §二）：调用方只给尺寸与码率，通路由 `render_video_slice`
/// 按每帧 NV12 的字节数选——≥ 6MiB 走 GPU 直出（外部 NV12），以下走读回
/// 直写。docs/29 §六.1 要的就是这一步：出口策略写进管线，不再让调用方猜。
#[napi(ts_return_type = "Promise<RenderStats>")]
pub fn render_clip_auto(
    input: String,
    output: String,
    frames: u32,
    fade: u32,
    codec: String,
    scale_width: u32,
    scale_height: u32,
    kbps: u32,
    cbr: bool,
    pipeline: bool,
    drain_every: u32,
    force_compute: bool,
    // 解码放到独立线程（docs/38）：入口 74 打开，其余保持串行。
    decode_ahead: bool,
    // 诊断（docs/40）：每帧记录编码前 NV12 摘要，写进 diag。
    hash_input: bool,
    // 尾段节流（docs/42）：最后 N 帧按编码器消费速率喂，0 即关。
    tail_pace: u32,
    // CQ 固定质量（docs/42 §七）：0 关；正数显式；-1/-2/-3 取平台质量
    // 范围的 min/mid/max。开 CQ 时 bitrate 不下发。
    quality: i32,
) -> Result<AsyncTask<RenderRateTask>, Error> {
    let codec = if codec.trim().is_empty() {
        VideoCodec::WORKING
    } else {
        VideoCodec::parse(&codec).ok_or_else(|| fail("codec", format!("unknown codec {codec}")))?
    };
    let scale = (scale_width > 0 && scale_height > 0).then_some((scale_width, scale_height));
    Ok(AsyncTask::new(RenderRateTask {
        input: PathBuf::from(input),
        output: PathBuf::from(output),
        frames: frames as u64,
        fade: fade as u64,
        codec,
        scale,
        kbps,
        cbr,
        planar: false,
        oh_input: OhInput::Nv12,
        direct: false,
        external: false,
        external_pipeline: pipeline,
        external_nv12: false,
        auto_route: true,
        external_drain_every: drain_every.clamp(1, 32),
        force_compute,
        decode_ahead,
        hash_input,
        tail_pace,
        quality,
    }))
}
#[napi(object)]
pub struct DepthEncodeStats {
    /// 编码的帧数（含两张合成色卡）。
    pub frames: f64,
    pub width: u32,
    pub height: u32,
    /// 源解码累计，毫秒。
    pub decode_ms: f64,
    /// RGBA64 → RGBA1010102 打包累计，毫秒。
    pub pack_ms: f64,
    /// 编码累计（含 EOS 收尾），毫秒。
    pub encode_ms: f64,
    /// 编码均值 ms/帧。
    pub encode_per_frame_ms: f64,
    /// 产出的码流字节数。
    pub bytes: f64,
    /// 实测码率 kb/s。
    pub measured_kbps: f64,
    /// 请求的目标 kb/s。
    pub asked_kbps: u32,
    /// SPS 里的 general_profile_idc：2 即 Main 10。
    pub profile_idc: i32,
    /// 源首帧里最大的 10-bit 通道值：>255 说明源确实超过 8 位。
    pub source_max: i32,
    /// 解码回来的第一张红色色卡首像素字（十六进制）。
    pub red_word: String,
    /// 解码回来的第一张蓝色色卡首像素字。
    pub blue_word: String,
    /// 红色色卡是否仍读成红色：即打包的通道顺序与解码器一致。
    pub layout_ok: bool,
    pub note: String,
    pub output: String,
}

struct DepthEncodeTask {
    input: PathBuf,
    output: PathBuf,
    frames: u64,
    kbps: u32,
    cbr: bool,
}

impl ScopedTask<'_> for DepthEncodeTask {
    type Output = DepthEncodeStats;
    type JsValue = DepthEncodeStats;

    fn compute(&mut self) -> Result<Self::Output, Error> {
        let bench = concat_media::bench_encode_10bit(
            &self.input,
            &self.output,
            self.frames,
            self.kbps,
            self.cbr,
        )
        .map_err(|e| fail("10-bit encode", e))?;
        hlog(
            0,
            &format!(
                "10-bit encode: {}x{} {} frames profile={} {:.2}ms/帧 {:.0}KB {:.0}kbps layout={}",
                bench.width,
                bench.height,
                bench.frames,
                bench.profile_idc,
                if bench.frames > 0 {
                    bench.encode_ms / bench.frames as f64
                } else {
                    0.0
                },
                bench.bytes as f64 / 1024.0,
                bench.measured_kbps,
                bench.layout_ok
            ),
        );
        Ok(DepthEncodeStats {
            frames: bench.frames as f64,
            width: bench.width,
            height: bench.height,
            decode_ms: bench.decode_ms,
            pack_ms: bench.pack_ms,
            encode_ms: bench.encode_ms,
            encode_per_frame_ms: if bench.frames > 0 {
                bench.encode_ms / bench.frames as f64
            } else {
                0.0
            },
            bytes: bench.bytes as f64,
            measured_kbps: bench.measured_kbps,
            asked_kbps: bench.asked_kbps,
            profile_idc: bench.profile_idc,
            source_max: bench.source_max,
            red_word: bench.red_word,
            blue_word: bench.blue_word,
            layout_ok: bench.layout_ok,
            note: bench.note,
            output: bench.output,
        })
    }

    fn resolve(
        &mut self,
        _env: &napi_ohos::Env,
        output: Self::Output,
    ) -> Result<Self::JsValue, Error> {
        Ok(output)
    }
}

/// 10-bit 编码出口实测（异步）：`input` 是 10-bit HEVC 源，`frames` 帧深帧
/// 解码后打包进 HEVC 编码器（RGBA1010102 / Main 10），码流写到 `output`
/// （Annex B，`.h265`）。
#[napi(ts_return_type = "Promise<DepthEncodeStats>")]
pub fn encode_10bit_bench(
    input: String,
    output: String,
    frames: u32,
    kbps: u32,
    cbr: bool,
) -> Result<AsyncTask<DepthEncodeTask>, Error> {
    Ok(AsyncTask::new(DepthEncodeTask {
        input: PathBuf::from(input),
        output: PathBuf::from(output),
        frames: (frames.max(1)) as u64,
        kbps,
        cbr,
    }))
}

/// 编码器输入口 A/B 的结果（docs/21）。
#[napi(object)]
pub struct InputBenchStats {
    pub width: u32,
    pub height: u32,
    pub frames: f64,
    /// NV12（swscale 先转）一条的 ms/帧。
    pub nv12_per_frame_ms: f64,
    /// RGBA 直喂一条的 ms/帧。
    pub rgba_per_frame_ms: f64,
    pub nv12_bytes: f64,
    pub rgba_bytes: f64,
    /// 全文（落 input-bench.txt，屏幕只显示前几行）。
    pub report: String,
}

struct InputBenchTask {
    input: PathBuf,
    dir: PathBuf,
    frames: u64,
    kbps: u32,
    cbr: bool,
}

impl ScopedTask<'_> for InputBenchTask {
    type Output = InputBenchStats;
    type JsValue = InputBenchStats;

    fn compute(&mut self) -> Result<Self::Output, Error> {
        let bench =
            concat_media::bench_inputs(&self.input, &self.dir, self.frames, self.kbps, self.cbr)
                .map_err(|e| fail("input bench", e))?;
        let mut report = format!(
            "encoder input A/B · {}x{} · {} 帧 · 目标 {}kbps {}\n",
            bench.width,
            bench.height,
            bench.frames,
            self.kbps,
            if self.cbr { "CBR" } else { "VBR" }
        );
        for run in &bench.runs {
            report.push_str(&format!(
                "[{}] 编码 {:.1} ms/帧（总 {:.0}ms）· 取帧 {:.0} 转换 {:.0} 打包 {:.0} 推入 {:.0} ms · {}KB\n",
                run.layout,
                run.per_frame_ms,
                run.encode_ms,
                run.stage_ms,
                run.convert_ms,
                run.pack_ms,
                run.push_ms,
                run.bytes as f64 / 1024.0
            ));
        }
        report.push_str(&format!("源色卡 {}\n", bench.source_patches.join(" | ")));
        for (run, verdict) in bench.runs.iter().zip(&bench.verdict) {
            report.push_str(&format!(
                "[{}] 回读 {}\n     {}\n",
                run.layout,
                run.patches.join(" | "),
                verdict
            ));
        }
        hlog(0, &format!("input bench done: {report}"));
        let nv12 = bench.runs.iter().find(|run| run.layout == "nv12");
        let rgba = bench.runs.iter().find(|run| run.layout == "rgba");
        Ok(InputBenchStats {
            width: bench.width,
            height: bench.height,
            frames: bench.frames as f64,
            nv12_per_frame_ms: nv12.map_or(0.0, |run| run.per_frame_ms),
            rgba_per_frame_ms: rgba.map_or(0.0, |run| run.per_frame_ms),
            nv12_bytes: nv12.map_or(0.0, |run| run.bytes as f64),
            rgba_bytes: rgba.map_or(0.0, |run| run.bytes as f64),
            report,
        })
    }

    fn resolve(
        &mut self,
        _env: &napi_ohos::Env,
        output: Self::Output,
    ) -> Result<Self::JsValue, Error> {
        Ok(output)
    }
}

/// 编码器输入口 A/B（异步，docs/21）：同一段源、同一个 4K AVC 编码器，
/// 一次走 RGBA→Video→swscale→NV12→推入，一次 RGBA 直接推入；两条码流都
/// 回读首帧比对色卡，通道顺序和转换矩阵一起看。码流落在 `dir` 下。
#[napi(ts_return_type = "Promise<InputBenchStats>")]
pub fn encode_input_bench(
    input: String,
    dir: String,
    frames: u32,
    kbps: u32,
    cbr: bool,
) -> Result<AsyncTask<InputBenchTask>, Error> {
    Ok(AsyncTask::new(InputBenchTask {
        input: PathBuf::from(input),
        dir: PathBuf::from(dir),
        frames: (frames.max(1)) as u64,
        kbps,
        cbr,
    }))
}

/// 带音频导出的统计：视频三段时间 + 混音/封装 + 回读校验。
#[napi(object)]
pub struct AudioRenderStats {
    /// 视频帧数。
    pub frames: f64,
    /// 输出宽高。
    pub width: u32,
    /// 输出宽高。
    pub height: u32,
    /// 视频编码器（"oh_avc"/"oh_hevc"）。
    pub encoder: String,
    /// 视频是否平台硬件编码。
    pub hardware: bool,
    /// 整条导出墙钟，毫秒。
    pub elapsed_ms: f64,
    /// 解码累计，毫秒。
    pub decode_ms: f64,
    /// 合成累计，毫秒。
    pub composite_ms: f64,
    /// 编码累计，毫秒。
    pub encode_ms: f64,
    /// 视频临时文件大小，字节。
    pub video_bytes: f64,
    /// 最终文件大小，字节。
    pub output_bytes: f64,
    /// 最终文件路径。
    pub output: String,
    /// 音频编码器名（平台编码器的系统名，或 "aac"）。
    pub audio_encoder: String,
    /// 音频是否平台硬件编码（AAC 通常为系统软件编码器，如实上报）。
    pub audio_hardware: bool,
    /// 混音+音频编码墙钟，毫秒。
    pub audio_mix_ms: f64,
    /// 音频编码器自身计时，毫秒。
    pub audio_encode_ms: f64,
    /// 音频轨（m4a）大小，字节。
    pub audio_bytes: f64,
    /// 写进音频轨的 AAC 包数。
    pub audio_packets: f64,
    /// 编码器是否输出了 ADTS 头（已剥离）。
    pub audio_adts: bool,
    /// 导出时减掉的编码器预读，毫秒。
    pub audio_delay_ms: f64,
    /// 最终文件里的音频编码名。
    pub audio_codec: String,
    /// 最终文件里的音频声道数。
    pub audio_channels: u32,
    /// 最终文件里的音频采样率。
    pub audio_rate: u32,
    /// 回读到的音频时长，毫秒。
    pub audio_duration_ms: f64,
    /// 回读到的样本数（单声道 48kHz）。
    pub audio_samples: f64,
    /// 回读峰值绝对值（0..1）。
    pub audio_peak: f64,
    /// 回读 RMS，dBFS。
    pub audio_rms_dbfs: f64,
    /// 封装耗时，毫秒。
    pub mux_ms: f64,
    /// 诊断一行。
    pub note: String,
}

/// 解码回读：样本数、峰值绝对值、RMS(dBFS)、峰值位置（样本）。
fn decode_audio_stats(
    path: &Path,
    seconds: f64,
) -> std::result::Result<(f64, f64, f64, f64), Error> {
    let mut decoder = AudioDecoder::open(
        path,
        &AudioOptions {
            duration: Some(seconds.max(0.05)),
            channels: 1,
            format: SampleFormat::F32,
            ..Default::default()
        },
    )
    .map_err(|e| fail("audio readback", e))?;
    let samples = decoder
        .collect_f32()
        .map_err(|e| fail("audio readback", e))?;
    if samples.is_empty() {
        return Ok((0.0, 0.0, 0.0, 0.0));
    }
    let (mut peak, mut peak_index, mut energy) = (0.0f64, 0usize, 0.0f64);
    for (index, sample) in samples.iter().enumerate() {
        let value = f64::from(*sample);
        if value.abs() > peak {
            peak = value.abs();
            peak_index = index;
        }
        energy += value * value;
    }
    let rms = (energy / samples.len() as f64).sqrt();
    let dbfs = if rms > 0.0 {
        20.0 * rms.log10()
    } else {
        -120.0
    };
    Ok((samples.len() as f64, peak, dbfs, peak_index as f64))
}

/// 带音频导出：视频切片 → 时间线混音（平台 AAC / FFmpeg AAC）→ 封装 →
/// 回读校验。两个编码器共用同一段音轨与同一条视频，输出可直接对照。
/// `with_audio=false` 时只渲视频、输出无音轨，作为主观听感的静音对照。
struct RenderAudioTask {
    input: PathBuf,
    audio: PathBuf,
    output: PathBuf,
    frames: u64,
    fade: u64,
    codec: VideoCodec,
    scale: Option<(u32, u32)>,
    choice: AacChoice,
    with_audio: bool,
    /// 视频段是否用解码预取（docs/38）；音频段不受影响。
    decode_ahead: bool,
    /// 非空时导出 Player 的同一份多轨时间线；input/audio 仅单片段路径使用。
    timeline_json: Option<String>,
    /// 工程导出的目标码率（kbps）；0 走引擎默认 VBR（docs/45 §六.4）。
    bitrate_kbps: u32,
    /// 工程导出是否 CBR；仅 `bitrate_kbps > 0` 时生效。
    cbr: bool,
    /// 工程导出的 CQ 固定质量；0 关闭，正数为平台质量值（docs/44 §13）。
    quality: i32,
}

impl ScopedTask<'_> for RenderAudioTask {
    type Output = AudioRenderStats;
    type JsValue = AudioRenderStats;

    fn compute(&mut self) -> Result<Self::Output, Error> {
        ensure_hardware_decode();
        let started = Instant::now();
        let video_path = if self.with_audio {
            PathBuf::from(format!("{}.video.mp4", self.output.display()))
        } else {
            self.output.clone()
        };
        let audio_path = PathBuf::from(format!("{}.audio.m4a", self.output.display()));
        let (video, rate) = if let Some(json) = self.timeline_json.as_deref() {
            let target = self.bitrate_kbps > 0;
            render_video_slice(
                Path::new(""),
                &video_path,
                0,
                0,
                self.codec,
                self.scale,
                target.then_some((self.bitrate_kbps, self.cbr)),
                true,
                OhInput::Nv12,
                false,
                false,
                false,
                false,
                true,
                4,
                false,
                false,
                true,
                0,
                self.quality,
                Some(json),
            )?
        } else {
            render_video_slice(
                &self.input,
                &video_path,
                self.frames,
                self.fade,
                self.codec,
                self.scale,
                None,
                true,
                OhInput::Nv12,
                false,
                false,
                false,
                false,
                false,
                1,
                false,
                self.decode_ahead,
                false,
                0,
                0,
                None,
            )?
        };
        let duration = rate.time_of_frame(video.frames as i64).as_f64();
        let clips = if self.with_audio {
            if let Some(json) = self.timeline_json.as_deref() {
                preview::export_audio_clips(json).map_err(|error| fail("project audio", error))?
            } else {
                vec![AudioClip {
                    path: self.audio.clone(),
                    stream: None,
                    start: 0.0,
                    duration,
                    source_start: 0.0,
                    speed: 1.0,
                    tempo: Vec::new(),
                    preserve_pitch: true,
                    volume: 1.0,
                    volume_curve: Track::new(Vec::new()),
                    fade_in: 0.0,
                    fade_out: 0.0,
                    filter_chain: String::new(),
                }]
            }
        } else {
            Vec::new()
        };
        let mix_audio = self.with_audio && !clips.is_empty();
        if self.with_audio && !mix_audio {
            std::fs::rename(&video_path, &self.output).map_err(|error| fail("silent output", error))?;
        }
        let report = if mix_audio {
            let mix_started = Instant::now();
            let report =
                mix_to_file_report(&clips, &[], duration, &audio_path, self.choice, &|| false)
                    .map_err(|e| fail("audio mix", e))?;
            let mix_ms = mix_started.elapsed().as_secs_f64() * 1000.0;
            Some((report, mix_ms))
        } else {
            None
        };
        let mux_started = Instant::now();
        let mux_ms = if mix_audio {
            concat_media::audio::mux(&video_path, &audio_path, &self.output)
                .map_err(|e| fail("mux", e))?;
            mux_started.elapsed().as_secs_f64() * 1000.0
        } else {
            0.0
        };
        let audio_bytes = if mix_audio {
            std::fs::metadata(&audio_path)
                .map(|meta| meta.len() as f64)
                .unwrap_or(0.0)
        } else {
            0.0
        };
        let output_bytes = std::fs::metadata(&self.output)
            .map(|meta| meta.len() as f64)
            .unwrap_or(0.0);
        let info = concat_media::probe(&self.output).map_err(|e| fail("probe output", e))?;
        let (audio_codec, audio_channels, audio_rate) = info
            .audio
            .as_ref()
            .map(|audio| (audio.codec.clone(), audio.channels, audio.sample_rate))
            .unwrap_or_default();
        let (samples, peak, dbfs, _) = if mix_audio {
            decode_audio_stats(&self.output, duration)?
        } else {
            (0.0, 0.0, -120.0, 0.0)
        };
        // 静音导出的 video_path 就是最终产物：只在带音路径删中间文件，
        // 否则会把交付片一起删掉（本轮实测踩到：文件在、沙箱列表里没了）。
        if mix_audio {
            let _ = std::fs::remove_file(&video_path);
            let _ = std::fs::remove_file(&audio_path);
        }
        let mut notes = Vec::new();
        if !mix_audio {
            notes.push("静音导出 · 无音轨".to_owned());
        }
        let (
            audio_encoder,
            audio_hardware,
            audio_mix_ms,
            audio_encode_ms,
            audio_packets,
            audio_adts,
            audio_delay_ms,
        ) = match &report {
            Some((report, mix_ms)) => {
                if report.adts {
                    notes.push("ADTS 头已剥离".to_owned());
                }
                if report.codec_config > 0 {
                    notes.push(format!("编码器 ASC {} 字节", report.codec_config));
                }
                notes.push(format!(
                    "包 {} · 首 {}ms · 尾 {}ms · 预读 {} 样本 · 目标 {}kbps",
                    report.packets,
                    report.first_pts * 1000 / 48_000,
                    report.last_end * 1000 / 48_000,
                    concat_media::audio::delay_samples(),
                    report.bit_rate / 1000
                ));
                (
                    report.encoder.clone(),
                    report.hardware,
                    *mix_ms,
                    report.encode_ms,
                    report.packets as f64,
                    report.adts,
                    concat_media::audio::delay_samples() as f64 * 1000.0 / 48_000.0,
                )
            }
            None => (String::new(), false, 0.0, 0.0, 0.0, false, 0.0),
        };
        let stats = AudioRenderStats {
            frames: video.frames,
            width: video.width,
            height: video.height,
            encoder: video.encoder.clone(),
            hardware: video.hardware,
            elapsed_ms: started.elapsed().as_secs_f64() * 1000.0,
            decode_ms: video.decode_ms,
            composite_ms: video.composite_ms,
            encode_ms: video.encode_ms,
            video_bytes: video.output_bytes,
            output_bytes,
            output: self.output.display().to_string(),
            audio_encoder,
            audio_hardware,
            audio_mix_ms,
            audio_encode_ms,
            audio_bytes,
            audio_packets,
            audio_adts,
            audio_delay_ms,
            audio_codec,
            audio_channels,
            audio_rate,
            audio_duration_ms: samples * 1000.0 / 48_000.0,
            audio_samples: samples,
            audio_peak: peak,
            audio_rms_dbfs: dbfs,
            mux_ms,
            note: notes.join(" · "),
        };
        hlog(
            0,
            &format!(
                "audio export ok: {} + {} {:.1}s · mix {:.1}ms · mux {:.1}ms · peak {:.3} rms {:.1}dBFS · {} bytes",
                stats.encoder,
                stats.audio_encoder,
                stats.audio_duration_ms / 1000.0,
                stats.audio_mix_ms,
                stats.mux_ms,
                stats.audio_peak,
                stats.audio_rms_dbfs,
                stats.output_bytes
            ),
        );
        Ok(stats)
    }

    fn resolve(
        &mut self,
        _env: &napi_ohos::Env,
        output: Self::Output,
    ) -> Result<Self::JsValue, Error> {
        Ok(output)
    }
}

/// 带音频导出（异步）：`input` 视频、`audio` 音轨、`output` 最终 mp4；
/// `audio_encoder` = "ffmpeg" 走 FFmpeg AAC 对照，其余走平台 AAC；
/// `with_audio` = false 只渲视频，输出无音轨（静音对照）。
#[napi(ts_return_type = "Promise<AudioRenderStats>")]
pub fn render_clip_with_audio(
    input: String,
    audio: String,
    output: String,
    frames: u32,
    fade: u32,
    codec: String,
    scale_width: u32,
    scale_height: u32,
    audio_encoder: String,
    with_audio: bool,
    // 视频段是否用解码预取（docs/38）；入口 79 打开。
    decode_ahead: bool,
) -> Result<AsyncTask<RenderAudioTask>, Error> {
    hlog(
        0,
        &format!(
            "render_clip_with_audio: in={input} audio={audio} out={output} frames={frames} \
             codec={codec} encoder={audio_encoder} with_audio={with_audio}"
        ),
    );
    let codec = if codec.trim().is_empty() {
        VideoCodec::WORKING
    } else if codec.trim().eq_ignore_ascii_case("mpeg4") {
        VideoCodec::Mpeg4
    } else {
        VideoCodec::parse(&codec).ok_or_else(|| fail("codec", format!("unknown codec {codec}")))?
    };
    let scale = (scale_width > 0 && scale_height > 0).then_some((scale_width, scale_height));
    let choice = if audio_encoder.trim().eq_ignore_ascii_case("ffmpeg") {
        AacChoice::Ffmpeg
    } else {
        AacChoice::Platform
    };
    Ok(AsyncTask::new(RenderAudioTask {
        input: PathBuf::from(input),
        audio: PathBuf::from(audio),
        output: PathBuf::from(output),
        frames: frames as u64,
        fade: fade as u64,
        codec,
        scale,
        choice,
        with_audio,
        decode_ahead,
        timeline_json: None,
        bitrate_kbps: 0,
        cbr: false,
        quality: 0,
    }))
}

/// 导出 Player 的同一份工程时间线：GPU 多轨合成 → H.264/HEVC 硬编 → 平台 AAC 混音/封装。
#[napi]
pub fn render_project_with_audio(
    timeline_json: String,
    output: String,
    codec: String,
    scale_width: u32,
    scale_height: u32,
    with_audio: bool,
    bitrate_kbps: u32,
    cbr: bool,
    quality: i32,
) -> Result<AsyncTask<RenderAudioTask>, Error> {
    let codec = if codec.trim().is_empty() {
        VideoCodec::WORKING
    } else {
        VideoCodec::parse(&codec).ok_or_else(|| fail("codec", format!("unknown codec {codec}")))?
    };
    if scale_width == 0 || scale_height == 0 {
        return Err(fail("project", "output dimensions must be non-zero"));
    }
    hlog(
        0,
        &format!("render_project_with_audio: out={output} codec={} with_audio={with_audio}", codec.name()),
    );
    if bitrate_kbps > 0 {
        hlog(
            0,
            &format!(
                "render_project_with_audio rate control: {bitrate_kbps}kbps {}",
                if cbr { "CBR" } else { "VBR" }
            ),
        );
    }
    if quality != 0 {
        hlog(0, &format!("render_project_with_audio quality: CQ {quality}"));
    }
    Ok(AsyncTask::new(RenderAudioTask {
        input: PathBuf::new(),
        audio: PathBuf::new(),
        output: PathBuf::from(output),
        frames: 0,
        fade: 0,
        codec,
        scale: Some((scale_width, scale_height)),
        choice: AacChoice::Platform,
        with_audio,
        decode_ahead: false,
        timeline_json: Some(timeline_json),
        bitrate_kbps,
        cbr,
        quality,
    }))
}

/// AAC 对照统计：同一 10s 音轨、同一构建，平台编码器 vs FFmpeg 原生。
#[napi(object)]
pub struct AacBenchStats {
    /// 平台编码器系统名。
    pub platform_encoder: String,
    /// 平台是否把它标成硬件。
    pub platform_hardware: bool,
    /// 平台编码 10s 音轨的墙钟，毫秒。
    pub platform_mix_ms: f64,
    /// 平台编码器自身计时，毫秒。
    pub platform_encode_ms: f64,
    /// 平台 AAC 文件大小，字节。
    pub platform_bytes: f64,
    /// 平台写出的包数。
    pub platform_packets: f64,
    /// 平台输出是否 ADTS（已剥离）。
    pub platform_adts: bool,
    /// 点击法测得的平台编码器预读，毫秒。
    pub platform_delay_ms: f64,
    /// 平台输出回读峰值。
    pub platform_peak: f64,
    /// 平台输出回读 RMS，dBFS。
    pub platform_rms_dbfs: f64,
    /// 平台输出回读时长，毫秒。
    pub platform_duration_ms: f64,
    /// 平台输出回读样本数。
    pub platform_samples: f64,
    /// FFmpeg 编码 10s 音轨的墙钟，毫秒。
    pub ffmpeg_mix_ms: f64,
    /// FFmpeg 编码器打开时声明的目标码率，kbps；证明 `bit_rate` 是否传到。
    pub ffmpeg_target_kbps: f64,
    /// 平台编码 10s 音轨的实际码率，kbps。
    pub platform_kbps: f64,
    /// FFmpeg 编码 10s 音轨的实际码率，kbps。
    pub ffmpeg_kbps: f64,
    /// 密集噪声 5s：平台编码实际码率，kbps。
    pub noise_platform_kbps: f64,
    /// 密集噪声 5s：FFmpeg 编码实际码率，kbps。
    pub noise_ffmpeg_kbps: f64,
    /// FFmpeg AAC 文件大小，字节。
    pub ffmpeg_bytes: f64,
    /// FFmpeg 写出的包数。
    pub ffmpeg_packets: f64,
    /// FFmpeg 输出回读峰值。
    pub ffmpeg_peak: f64,
    /// FFmpeg 输出回读 RMS，dBFS。
    pub ffmpeg_rms_dbfs: f64,
    /// FFmpeg 输出回读时长，毫秒。
    pub ffmpeg_duration_ms: f64,
    /// FFmpeg 输出回读样本数。
    pub ffmpeg_samples: f64,
    /// 诊断：预读校正、ADTS、异常。
    pub note: String,
}

/// 写一段 6s 立体声 16-bit WAV，1.000s 处有 1ms 的点击——编码器的预读
/// 只有点击能测：它在文件里的位置与回读位置之差就是预读样本数。
fn write_click_wav(path: &Path, seconds: f64) -> std::result::Result<(), Error> {
    let frames = (seconds * 48_000.0).round() as usize;
    let bytes = (frames * 4) as u32;
    let mut data = Vec::with_capacity(44 + bytes as usize);
    data.extend_from_slice(b"RIFF");
    data.extend_from_slice(&(36 + bytes).to_le_bytes());
    data.extend_from_slice(b"WAVEfmt ");
    data.extend_from_slice(&16u32.to_le_bytes());
    data.extend_from_slice(&1u16.to_le_bytes());
    data.extend_from_slice(&2u16.to_le_bytes());
    data.extend_from_slice(&48_000u32.to_le_bytes());
    data.extend_from_slice(&(48_000u32 * 4).to_le_bytes());
    data.extend_from_slice(&4u16.to_le_bytes());
    data.extend_from_slice(&16u16.to_le_bytes());
    data.extend_from_slice(b"data");
    data.extend_from_slice(&bytes.to_le_bytes());
    for index in 0..frames {
        let value: i16 = if (48_000..48_048).contains(&index) {
            20_000
        } else {
            0
        };
        data.extend_from_slice(&value.to_le_bytes());
        data.extend_from_slice(&value.to_le_bytes());
    }
    std::fs::write(path, data)
        .map_err(|error| fail("click wav", format!("{}: {error}", path.display())))
}

/// 一段稠密的立体声噪声 WAV：AAC 的码率自适应只在有内容的信号上走到
/// 目标，稀疏的音调会让软件编码器主动降码率——A/B 的体积差异要在这里
/// 分开「设置没传到」和「内容不需要那些比特」。
fn write_noise_wav(path: &Path, seconds: f64) -> std::result::Result<(), Error> {
    let frames = (seconds * 48_000.0).round() as usize;
    let bytes = (frames * 4) as u32;
    let mut data = Vec::with_capacity(44 + bytes as usize);
    data.extend_from_slice(b"RIFF");
    data.extend_from_slice(&(36 + bytes).to_le_bytes());
    data.extend_from_slice(b"WAVEfmt ");
    data.extend_from_slice(&16u32.to_le_bytes());
    data.extend_from_slice(&1u16.to_le_bytes());
    data.extend_from_slice(&2u16.to_le_bytes());
    data.extend_from_slice(&48_000u32.to_le_bytes());
    data.extend_from_slice(&(48_000u32 * 4).to_le_bytes());
    data.extend_from_slice(&4u16.to_le_bytes());
    data.extend_from_slice(&16u16.to_le_bytes());
    data.extend_from_slice(b"data");
    data.extend_from_slice(&bytes.to_le_bytes());
    let mut state: u32 = 0x1234_5678;
    for _ in 0..frames {
        state = state.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
        // -1..1, then 0.6 of full scale: dense enough to want bits.
        let value = ((state >> 8) as f32 / 8_388_608.0 - 1.0) * 0.6;
        let sample = (value * 32_767.0) as i16;
        data.extend_from_slice(&sample.to_le_bytes());
        data.extend_from_slice(&sample.to_le_bytes());
    }
    std::fs::write(path, data)
        .map_err(|error| fail("noise wav", format!("{}: {error}", path.display())))
}

/// 一个从 `path` 起、整段铺在 0 的音轨。
fn whole_clip(path: &Path, duration: f64) -> AudioClip {
    AudioClip {
        path: path.to_path_buf(),
        stream: None,
        start: 0.0,
        duration,
        source_start: 0.0,
        speed: 1.0,
        tempo: Vec::new(),
        preserve_pitch: true,
        volume: 1.0,
        volume_curve: Track::new(Vec::new()),
        fade_in: 0.0,
        fade_out: 0.0,
        filter_chain: String::new(),
    }
}

struct AacBenchTask {
    tone: PathBuf,
    dir: PathBuf,
}

impl ScopedTask<'_> for AacBenchTask {
    type Output = AacBenchStats;
    type JsValue = AacBenchStats;

    fn compute(&mut self) -> Result<Self::Output, Error> {
        ensure_hardware_decode();
        let click_path = self.dir.join("aac-click.wav");
        write_click_wav(&click_path, 6.0)?;
        let clip = whole_clip(&click_path, 6.0);
        // 1) 平台编码器、预读置 0：点击落在哪，差多少就是预读。
        concat_media::audio::set_delay_samples(0);
        let raw = self.dir.join("aac-click-raw.m4a");
        let _report = mix_to_file_report(
            &[clip.clone()],
            &[],
            6.0,
            &raw,
            AacChoice::Platform,
            &|| false,
        )
        .map_err(|e| fail("aac click", e))?;
        let (_, _, _, index) = decode_audio_stats(&raw, 6.2)?;
        let measured = index.round() as i64 - 48_000;
        let delay = measured.clamp(0, 4_096);
        let mut notes = vec![format!(
            "点击 {:.0} 样本（{:.1}ms），校正 {} 样本",
            index,
            index * 1000.0 / 48_000.0,
            delay
        )];
        concat_media::audio::set_delay_samples(delay);
        // 2) 校正后再测一次：点击应回到 1.000s。
        let fixed = self.dir.join("aac-click-fixed.m4a");
        mix_to_file_report(&[clip], &[], 6.0, &fixed, AacChoice::Platform, &|| false)
            .map_err(|e| fail("aac click", e))?;
        let (_, _, _, fixed_index) = decode_audio_stats(&fixed, 6.2)?;
        notes.push(format!(
            "校正后点击 {:.1}ms",
            fixed_index * 1000.0 / 48_000.0
        ));

        // 3) 10s 音轨：时间、体积、质量。
        let tone_duration = concat_media::probe(&self.tone)
            .ok()
            .and_then(|info| info.duration)
            .map(|duration| duration.as_f64())
            .unwrap_or(10.0)
            .max(0.1);
        let tone_clip = whole_clip(&self.tone, tone_duration);
        let platform_path = self.dir.join("aac-tone-oh.m4a");
        let platform_started = Instant::now();
        let platform = mix_to_file_report(
            &[tone_clip.clone()],
            &[],
            tone_duration,
            &platform_path,
            AacChoice::Platform,
            &|| false,
        )
        .map_err(|e| fail("aac tone", e))?;
        let platform_mix_ms = platform_started.elapsed().as_secs_f64() * 1000.0;
        let (platform_samples, platform_peak, platform_dbfs, _) =
            decode_audio_stats(&platform_path, tone_duration + 0.2)?;
        let platform_bytes = std::fs::metadata(&platform_path)
            .map(|meta| meta.len() as f64)
            .unwrap_or(0.0);

        let ffmpeg_path = self.dir.join("aac-tone-ffmpeg.m4a");
        let ffmpeg_started = Instant::now();
        let ffmpeg = mix_to_file_report(
            &[tone_clip],
            &[],
            tone_duration,
            &ffmpeg_path,
            AacChoice::Ffmpeg,
            &|| false,
        )
        .map_err(|e| fail("aac tone ffmpeg", e))?;
        let ffmpeg_mix_ms = ffmpeg_started.elapsed().as_secs_f64() * 1000.0;
        let (ffmpeg_samples, ffmpeg_peak, ffmpeg_dbfs, _) =
            decode_audio_stats(&ffmpeg_path, tone_duration + 0.2)?;
        let ffmpeg_bytes = std::fs::metadata(&ffmpeg_path)
            .map(|meta| meta.len() as f64)
            .unwrap_or(0.0);
        if platform.adts {
            notes.push("平台输出 ADTS 已剥离".to_owned());
        }
        let platform_kbps = platform_bytes * 8.0 / tone_duration / 1000.0;
        let ffmpeg_kbps = ffmpeg_bytes * 8.0 / tone_duration / 1000.0;
        let ffmpeg_target_kbps = ffmpeg.bit_rate as f64 / 1000.0;
        // 4) 同一对编码器再吃一段稠密噪声：区分「码率没传进去」与
        //    「音调内容不需要那些比特」。5s 足够看出趋势，也够快。
        let noise_duration = 5.0;
        let noise_path = self.dir.join("aac-noise.wav");
        write_noise_wav(&noise_path, noise_duration)?;
        let noise_clip = whole_clip(&noise_path, noise_duration);
        let noise_platform_path = self.dir.join("aac-noise-oh.m4a");
        mix_to_file_report(
            &[noise_clip.clone()],
            &[],
            noise_duration,
            &noise_platform_path,
            AacChoice::Platform,
            &|| false,
        )
        .map_err(|e| fail("aac noise", e))?;
        let noise_platform_bytes = std::fs::metadata(&noise_platform_path)
            .map(|meta| meta.len() as f64)
            .unwrap_or(0.0);
        let noise_ffmpeg_path = self.dir.join("aac-noise-ffmpeg.m4a");
        mix_to_file_report(
            &[noise_clip],
            &[],
            noise_duration,
            &noise_ffmpeg_path,
            AacChoice::Ffmpeg,
            &|| false,
        )
        .map_err(|e| fail("aac noise ffmpeg", e))?;
        let noise_ffmpeg_bytes = std::fs::metadata(&noise_ffmpeg_path)
            .map(|meta| meta.len() as f64)
            .unwrap_or(0.0);
        let noise_platform_kbps = noise_platform_bytes * 8.0 / noise_duration / 1000.0;
        let noise_ffmpeg_kbps = noise_ffmpeg_bytes * 8.0 / noise_duration / 1000.0;
        notes.push(format!(
            "10s 音调 {}kbps vs {}kbps（目标 {}kbps）· 5s 噪声 {}kbps vs {}kbps",
            platform_kbps.round(),
            ffmpeg_kbps.round(),
            ffmpeg_target_kbps.round(),
            noise_platform_kbps.round(),
            noise_ffmpeg_kbps.round()
        ));
        for (name, samples) in [("平台", platform_samples), ("FFmpeg", ffmpeg_samples)] {
            let want = tone_duration * 48_000.0;
            if (samples - want).abs() > 4_800.0 {
                notes.push(format!(
                    "{name} 回读 {:.3}s，时间线 {:.3}s",
                    samples / 48_000.0,
                    tone_duration
                ));
            }
        }
        let note = notes.join(" · ");
        hlog(
            0,
            &format!(
                "aac bench: platform {} hw={} {:.0}ms {:.0}KB delay {:.1}ms · ffmpeg {:.0}ms {:.0}KB · {}",
                platform.encoder,
                platform.hardware,
                platform_mix_ms,
                platform_bytes / 1024.0,
                delay as f64 * 1000.0 / 48_000.0,
                ffmpeg_mix_ms,
                ffmpeg_bytes / 1024.0,
                note
            ),
        );
        Ok(AacBenchStats {
            platform_encoder: platform.encoder.clone(),
            platform_hardware: platform.hardware,
            platform_mix_ms,
            platform_encode_ms: platform.encode_ms,
            platform_bytes,
            platform_packets: platform.packets as f64,
            platform_adts: platform.adts,
            platform_delay_ms: delay as f64 * 1000.0 / 48_000.0,
            platform_peak,
            platform_rms_dbfs: platform_dbfs,
            platform_duration_ms: platform_samples * 1000.0 / 48_000.0,
            platform_samples,
            ffmpeg_mix_ms,
            ffmpeg_target_kbps,
            platform_kbps,
            ffmpeg_kbps,
            noise_platform_kbps,
            noise_ffmpeg_kbps,
            ffmpeg_bytes,
            ffmpeg_packets: ffmpeg.packets as f64,
            ffmpeg_peak,
            ffmpeg_rms_dbfs: ffmpeg_dbfs,
            ffmpeg_duration_ms: ffmpeg_samples * 1000.0 / 48_000.0,
            ffmpeg_samples,
            note,
        })
    }

    fn resolve(
        &mut self,
        _env: &napi_ohos::Env,
        output: Self::Output,
    ) -> Result<Self::JsValue, Error> {
        Ok(output)
    }
}

/// AAC 编码器对照（异步）：同一段 click 与 10s 音轨，平台编码器 vs
/// FFmpeg 原生；顺带把测到的预读写进进程（之后的导出都用它）。
#[napi(ts_return_type = "Promise<AacBenchStats>")]
pub fn audio_aac_bench(tone: String, dir: String) -> Result<AsyncTask<AacBenchTask>, Error> {
    hlog(0, &format!("audio_aac_bench: tone={tone} dir={dir}"));
    Ok(AsyncTask::new(AacBenchTask {
        tone: PathBuf::from(tone),
        dir: PathBuf::from(dir),
    }))
}

/// 解码基准统计（软/硬路径各跑一遍，docs/06 供数）。
#[napi(object)]
pub struct DecodeStats {
    /// 实际跑在哪个解码器上（"oh_avcodec" 或 FFmpeg 的软解名）。
    pub decoder: String,
    /// 是否平台硬件。
    pub hardware: bool,
    /// 解码的帧数。
    pub frames: f64,
    /// 总耗时，毫秒。
    pub elapsed_ms: f64,
    /// 每帧毫秒。
    pub per_frame_ms: f64,
    /// OH 解码器诊断轨迹（hilog 被门控时的可见通道）。
    pub trace: String,
}

/// 顺序解码基准：从文件头拉 `frames` 帧（上限），硬解或软解对照。
#[napi(ts_return_type = "Promise<DecodeStats>")]
pub fn decode_bench(
    input: String,
    frames: u32,
    hardware: bool,
) -> Result<AsyncTask<DecodeTask>, Error> {
    Ok(AsyncTask::new(DecodeTask {
        input: PathBuf::from(input),
        frames: frames as u64,
        hardware,
    }))
}

struct DecodeTask {
    input: PathBuf,
    frames: u64,
    hardware: bool,
}

impl ScopedTask<'_> for DecodeTask {
    type Output = DecodeStats;
    type JsValue = DecodeStats;

    fn compute(&mut self) -> Result<Self::Output, Error> {
        ensure_hardware_decode();
        let started = Instant::now();
        hlog(
            0,
            &format!(
                "decode bench begin: {} frames={} hardware={}",
                self.input.display(),
                self.frames,
                self.hardware
            ),
        );
        // 工作线程 + 超时：芯片握手卡死时线程持有解码器不放（OH 会话不能强
        // 杀），主线程超时后经共享轨迹汇拿回卡死前的诊断轨迹，不再无限等待。
        let sink: std::sync::Arc<std::sync::Mutex<Vec<String>>> =
            std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        let (tx, rx) = std::sync::mpsc::channel();
        let input = self.input.clone();
        let frames = self.frames;
        let hardware = self.hardware;
        let sink_for_thread = sink.clone();
        std::thread::spawn(move || {
            let outcome = (|| -> Result<DecodeStats, Error> {
                let started = Instant::now();
                // 基准语义：hardware=true 强制平台解码器（不受 hardware_wins
                // 的默认策略影响），false 强制软解——两组数据才可比。
                let mut options = DecodeOptions::default();
                if hardware {
                    #[cfg(all(target_os = "linux", target_env = "ohos"))]
                    {
                        options.hardware =
                            concat_media::HwPolicy::Device(concat_media::HwDevice::Ohos);
                    }
                } else {
                    options = options.in_software();
                }
                let mut reader =
                    Decoder::open(&input, &options).map_err(|e| fail("open decoder", e))?;
                reader.share_oh_trace(sink_for_thread.clone());
                let mut decoded = 0u64;
                loop {
                    if decoded >= frames {
                        break;
                    }
                    let Some(_frame) = reader.next_frame().map_err(|e| fail("decode", e))? else {
                        break;
                    };
                    decoded += 1;
                }
                let elapsed_ms = started.elapsed().as_secs_f64() * 1000.0;
                let on_device = reader.hardware().is_some();
                let name = reader.codec_name();
                Ok(DecodeStats {
                    decoder: name,
                    hardware: on_device,
                    frames: decoded as f64,
                    elapsed_ms,
                    per_frame_ms: if decoded > 0 {
                        elapsed_ms / decoded as f64
                    } else {
                        0.0
                    },
                    trace: reader.oh_decode_trace(),
                })
            })();
            let _ = tx.send(outcome);
        });
        let stats = match rx.recv_timeout(std::time::Duration::from_secs(25)) {
            Ok(outcome) => outcome?,
            Err(_) => {
                let held = sink.lock().map(|held| held.join("\n")).unwrap_or_default();
                DecodeStats {
                    decoder: "timeout after 25s".to_owned(),
                    hardware: self.hardware,
                    frames: 0.0,
                    elapsed_ms: started.elapsed().as_secs_f64() * 1000.0,
                    per_frame_ms: 0.0,
                    trace: held,
                }
            }
        };
        hlog(
            0,
            &format!(
                "decode bench ok: {} hw={} {} frames {:.1}ms ({:.2} ms/frame)",
                stats.decoder, stats.hardware, stats.frames, stats.elapsed_ms, stats.per_frame_ms
            ),
        );
        Ok(stats)
    }

    fn resolve(
        &mut self,
        _env: &napi_ohos::Env,
        output: Self::Output,
    ) -> Result<Self::JsValue, Error> {
        Ok(output)
    }
}

/// 硬解 vs 软解的像素一致性（docs/07 §五 P0-1 的回归项）。
#[napi(object)]
pub struct DecodeCompareStats {
    /// 硬解路径实际用的解码器名。
    pub hard_decoder: String,
    pub soft_decoder: String,
    /// 两边各自解出的帧数（取较小者为比较基准）。
    pub frames: f64,
    pub width: u32,
    pub height: u32,
    pub hard_ms: f64,
    pub soft_ms: f64,
    /// 末帧逐通道平均绝对差（0-255 刻度）。
    pub mean_diff: f64,
    pub max_diff: f64,
    /// 任一通道差值 > 24 的像素占比（%）。
    pub large_pct: f64,
    /// 硬解首帧的 stride/slice_height 等诊断行。
    pub trace: String,
    /// 判定/异常说明（尺寸不一致、硬解静默回落等）。
    pub note: String,
}

/// 同一文件分别硬解/软解 `frames` 帧，比较末帧像素：色度平面偏移这类
/// 「帧数全通但颜色错」的 bug，只有像素比对能抓到（docs/07 §四.5）。
#[napi(ts_return_type = "Promise<DecodeCompareStats>")]
pub fn decode_compare(input: String, frames: u32) -> Result<AsyncTask<DecodeCompareTask>, Error> {
    Ok(AsyncTask::new(DecodeCompareTask {
        input: PathBuf::from(input),
        frames: (frames.max(1)) as u64,
    }))
}

struct DecodeCompareTask {
    input: PathBuf,
    frames: u64,
}

impl ScopedTask<'_> for DecodeCompareTask {
    type Output = DecodeCompareStats;
    type JsValue = DecodeCompareStats;

    fn compute(&mut self) -> Result<Self::Output, Error> {
        ensure_hardware_decode();
        let sink: std::sync::Arc<std::sync::Mutex<Vec<String>>> =
            std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        let (tx, rx) = std::sync::mpsc::channel();
        let input = self.input.clone();
        let frames = self.frames;
        let sink_for_thread = sink.clone();
        std::thread::spawn(move || {
            let outcome = (|| -> Result<DecodeCompareStats, Error> {
                let (hard_last, hard_frames, hard_ms, hard_name, hard_hw, hard_trace) =
                    decode_last_frames(&input, frames, true, Some(sink_for_thread))?;
                let (soft_last, soft_frames, soft_ms, soft_name, _soft_hw, _soft_trace) =
                    decode_last_frames(&input, frames, false, None)?;
                let (Some(hard), Some(soft)) = (hard_last, soft_last) else {
                    return Err(fail(
                        "pixel compare",
                        "one of the paths produced no frame at all",
                    ));
                };
                let (width, height) = (
                    hard.width().min(soft.width()),
                    hard.height().min(soft.height()),
                );
                let (mean, max, large) = compare_rgba(&hard, &soft);
                let mut note = String::new();
                if hard.width() != soft.width() || hard.height() != soft.height() {
                    note.push_str(&format!(
                        "尺寸不一致 hard {}x{} vs soft {}x{}；",
                        hard.width(),
                        hard.height(),
                        soft.width(),
                        soft.height()
                    ));
                }
                if !hard_hw {
                    note.push_str("硬解路径静默回落软解；");
                }
                if hard_frames != soft_frames {
                    note.push_str(&format!("两边帧数不同 {hard_frames}/{soft_frames}；"));
                }
                if mean <= 2.0 && large <= 0.5 {
                    note.push_str("PASS：色度/亮度与软解一致");
                } else if mean <= 8.0 {
                    note.push_str("WARN：有差异，需肉眼复核一帧");
                } else {
                    note.push_str("FAIL：差异过大，疑似色度平面/色彩矩阵问题");
                }
                Ok(DecodeCompareStats {
                    hard_decoder: hard_name,
                    soft_decoder: soft_name,
                    frames: hard_frames.min(soft_frames) as f64,
                    width,
                    height,
                    hard_ms,
                    soft_ms,
                    mean_diff: mean,
                    max_diff: max,
                    large_pct: large,
                    trace: hard_trace,
                    note,
                })
            })();
            let _ = tx.send(outcome);
        });
        match rx.recv_timeout(std::time::Duration::from_secs(60)) {
            Ok(outcome) => outcome,
            Err(_) => {
                let held = sink.lock().map(|held| held.join("\n")).unwrap_or_default();
                Err(fail(
                    "pixel compare",
                    format!("timeout after 60s; trace:\n{held}"),
                ))
            }
        }
    }

    fn resolve(
        &mut self,
        _env: &napi_ohos::Env,
        output: Self::Output,
    ) -> Result<Self::JsValue, Error> {
        Ok(output)
    }
}

type DecodedTail = (Option<Frame>, u64, f64, String, bool, String);

/// 顺序解码 `frames` 帧（或到流尾），返回末帧、帧数、耗时、解码器名、
/// 是否硬件、以及 OH 解码器诊断轨迹。
fn decode_last_frames(
    input: &Path,
    frames: u64,
    hardware: bool,
    trace_sink: Option<std::sync::Arc<std::sync::Mutex<Vec<String>>>>,
) -> Result<DecodedTail, Error> {
    let started = Instant::now();
    let mut options = DecodeOptions::default().deep(false);
    if hardware {
        // 像素校验的「硬」必须真的走芯片（H.264 默认策略已判软解更快）。
        #[cfg(all(target_os = "linux", target_env = "ohos"))]
        {
            options.hardware = concat_media::HwPolicy::Device(concat_media::HwDevice::Ohos);
        }
    } else {
        options = options.in_software();
    }
    let mut reader = Decoder::open(input, &options).map_err(|e| fail("open decoder", e))?;
    if let Some(sink) = trace_sink {
        reader.share_oh_trace(sink);
    }
    let mut last = None;
    let mut decoded = 0u64;
    while decoded < frames {
        match reader.next_frame().map_err(|e| fail("decode", e))? {
            Some(frame) => {
                last = Some(frame);
                decoded += 1;
            }
            None => break,
        }
    }
    Ok((
        last,
        decoded,
        started.elapsed().as_secs_f64() * 1000.0,
        reader.codec_name(),
        reader.hardware().is_some(),
        reader.oh_decode_trace(),
    ))
}

/// 两张 RGBA8 帧的逐通道绝对差：均值、最大值、显著差异像素占比（%）。
fn compare_rgba(a: &Frame, b: &Frame) -> (f64, f64, f64) {
    let width = a.width().min(b.width());
    let height = a.height().min(b.height());
    let (a_pixels, b_pixels) = (a.pixels(), b.pixels());
    let a_stride = a.width() as usize * 4;
    let b_stride = b.width() as usize * 4;
    let mut sum = 0u64;
    let mut max = 0u16;
    let mut large = 0u64;
    let mut pixels = 0u64;
    for y in 0..height as usize {
        for x in 0..width as usize {
            let ia = y * a_stride + x * 4;
            let ib = y * b_stride + x * 4;
            let mut pixel_large = false;
            for channel in 0..4 {
                let diff =
                    (a_pixels[ia + channel] as i16 - b_pixels[ib + channel] as i16).unsigned_abs();
                sum += diff as u64;
                max = max.max(diff);
                if diff > 24 {
                    pixel_large = true;
                }
            }
            if pixel_large {
                large += 1;
            }
            pixels += 1;
        }
    }
    let channels = (pixels * 4).max(1) as f64;
    (
        sum as f64 / channels,
        max as f64,
        if pixels > 0 {
            large as f64 * 100.0 / pixels as f64
        } else {
            0.0
        },
    )
}

/// 单片段时间线（与 concat-cli 的 render 切片一致）。
fn single_clip_timeline(
    input: &Path,
    width: u32,
    height: u32,
    rate: concat_core::time::FrameRate,
    frames: u64,
) -> Timeline {
    let mut timeline = Timeline::new(width, height, rate);
    let track = timeline.add_track(TimelineTrack::new("V1", TrackKind::Video));
    let duration = rate.time_of_frame(frames as i64);
    timeline
        .add_clip(
            track,
            Clip::new(MediaRef::new(input), Rational::ZERO, duration),
        )
        .expect("the track was just added");
    timeline
}

/// 前 `fade` 帧从 0.0 升到 1.0（与 concat-cli 一致）。
fn fade_in(index: u64, fade: u64) -> f32 {
    if fade == 0 || index >= fade {
        1.0
    } else {
        index as f32 / fade as f32
    }
}
