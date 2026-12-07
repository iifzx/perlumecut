// SPDX-License-Identifier: AGPL-3.0-or-later
//! Phase 3 预览通路：ArkUI XComponent 的 surface → OHNativeWindow → wgpu(GL) 表面。
//!
//! 数据流（docs/01 的"预览帧不出 GPU"目标；第一期合成到 GPU 纹理再全屏 blit）：
//!
//! ```text
//! Decoder（OH/FFmpeg 顺序解码） → WgpuCompositor::render_texture（GPU 合成）
//!   → 全屏三角形 blit → SurfaceTexture → present()
//! ```
//!
//! 线程模型：NAPI 调用只投递命令（Play/Pause/Seek/Stop）并读状态快照；
//! 解码、合成、上屏全在一条专用线程上（EGL 上下文与 Surface 同线程，
//! 与 wgpu-hal 的 GLES 实现一致）。ArkTS 侧轮询 `previewStatus()`。
//!
//! XComponent 的 surfaceId 是十进制字符串（ArkTS `getXComponentSurfaceId()`），
//! 原生侧 `OH_NativeWindow_CreateNativeWindowFromSurfaceId` 拿到 OHNativeWindow，
//! 再作为 raw-window-handle 的 `OhosNdk` 句柄交给 wgpu。

use std::collections::{HashMap, HashSet};
use std::ffi::{CString, c_char, c_void};
use std::path::{Path, PathBuf};
use std::ptr::NonNull;
use std::sync::atomic::{AtomicBool, AtomicU8, Ordering};
use std::sync::{Arc, Condvar, Mutex};
use std::time::{Duration, Instant};

use concat_core::animate::{Ease, Key as AnimKey, MaskTracks, RidingMask, Track as AnimTrack};
use concat_core::mask::{MaskMode, MaskShape, ShapeMask, StackedMask};
use concat_core::frame::{Depth, Frame, Signal};
use concat_core::time::{FrameRate, Rational};
use concat_core::timeline::{
    Blend, Clip, ClipId, MediaRef, Timeline, Track, TrackKind, Transform,
};
use concat_effects::Catalogue;
use concat_media::{DecodeOptions, Decoder, FrameSource, SeekableSource};
use concat_project::model::AppliedFilter;
use concat_render::{plan_frame, wgpu, WgpuCompositor};
use napi_derive_ohos::napi;

use crate::hlog;

/// Phase 3 音频（docs/11）：OH_AudioRenderer + 预解码 PCM + 设备采样时钟。
mod audio;
use audio::{AudioOutput, MixClip};

/// 预览线程的诊断轨迹（最近 120 行）。hilog 在部分零售机上不可读，
/// 预览页直接把最后几行画出来——也方便把真机踩坑写进 docs/07。
static TRACE: Mutex<Vec<String>> = Mutex::new(Vec::new());

/// HDR/宽色域源走 16 位深帧交给合成器做 BT.2390 色调映射（docs/14）。
/// 关掉就是旧行为：8 位 RGBA、swscale 默认矩阵（画面发灰），用于 A/B。
static HDR_DEEP: AtomicBool = AtomicBool::new(true);

/// 深帧代理的三条路（docs/16）：
/// - `PROXY_FULL`：解全尺寸，交给 GPU 缩；1080p 深帧每帧 16MB 上传。
/// - `PROXY_SURFACE`：解码端直接缩到表面大小（docs/15 的默认）。
/// - `PROXY_SMALL`：表面大于 720p 时解码缩到 1280x720（8.3MB/帧），GPU 再放大；
///   1080p 表面 + 1080p HDR 源也能省掉一半上传与 swscale。
/// - `PROXY_HALF`：解到 960x540（1080p 的一半，docs/17 §三 的 SDR 评估档）。
///   小代理/半代理不只作用于深帧：8bit SDR 1080p 的上传成本同样在（docs/16 §七 第 2 项）。
/// - `PROXY_MID`：解到 1600x900（docs/18 §八 第 2 项的中间档）。4K→1080p 用
///   720p 已经肉眼可见地软；900p 是"比 720p 清楚、比全尺便宜"的折中，留待
///   真机 A/B 决定默认档。
pub(super) const PROXY_FULL: u8 = 0;
const PROXY_SURFACE: u8 = 1;
const PROXY_SMALL: u8 = 2;
const PROXY_HALF: u8 = 3;
const PROXY_MID: u8 = 4;
/// "小代理"的解码目标尺寸：1080p 表面用它换解码时间（docs/16 §七 第 4 项）。
const SMALL_PROXY: (u32, u32) = (1280, 720);
/// "半代理"的解码目标尺寸：1080p 的一半（docs/17 §三）。
const HALF_PROXY: (u32, u32) = (960, 540);
/// "中代理"的解码目标尺寸：1600x900（docs/19 新增档）。
const MID_PROXY: (u32, u32) = (1600, 900);
/// 默认小代理（docs/16）：1080p 表面 + 1080p HDR 源若解全尺寸，真机上
/// 绿通道会丢（同帧实测 0,255,0 → 0,1,58），而且 27–31ms/帧贴着预算；
/// 720p→GPU 放大既 30fps 又颜色正确。全尺寸保留给 A/B 与排查。
static DEEP_PROXY_MODE: AtomicU8 = AtomicU8::new(PROXY_SMALL);

/// 兼容旧布尔接口：true = 缩到表面，false = 全尺寸。下一次 `previewOpen` 生效。
#[napi]
pub fn preview_deep_proxy(enabled: bool) {
    preview_deep_proxy_mode(if enabled {
        PROXY_SURFACE as u32
    } else {
        PROXY_FULL as u32
    });
}

/// 切换深帧代理模式（0 全尺 / 1 代理到表面 / 2 小代理到 720p / 3 半代理到
/// 540p / 4 中代理到 1600x900）。下一次 `previewOpen` 生效（Player 的五态按钮）。
#[napi]
pub fn preview_deep_proxy_mode(mode: u32) {
    let mode = mode.min(PROXY_MID as u32) as u8;
    DEEP_PROXY_MODE.store(mode, Ordering::SeqCst);
    trace(format!("preview: deep proxy mode {mode}"));
}

/// 解码跟不上音频时钟时，丢"展示"不丢解码（docs/16 §二.3）：
/// 音频领先 ≥2 帧时这一帧仍顺序解码（不 seek），只是不上屏。
static DROP_LATE: AtomicBool = AtomicBool::new(true);

/// 切换"按音频时钟丢展示帧"。下一次判断立即生效。
#[napi]
pub fn preview_drop_late(enabled: bool) {
    DROP_LATE.store(enabled, Ordering::SeqCst);
    trace(format!("preview: drop late set to {enabled}"));
}

/// 代理目标：返回解码端 `scaled_to` 的尺寸；None 表示解全尺寸。
/// 所有模式都先夹到源尺寸——解码放大没有意义。8bit 源也走这条（docs/17）：
/// 1080p 表面下 8bit 全尺寸仍是 8MB/帧，上屏成本与深帧同源。
fn proxy_target(mode: u8, surface: (u32, u32), source: (u32, u32)) -> Option<(u32, u32)> {
    let wanted = match mode {
        PROXY_SMALL => {
            // 小代理正是给"表面=源"的 1080p 准备的：源与表面一样大也要缩到 720p。
            if surface.0 > SMALL_PROXY.0 || surface.1 > SMALL_PROXY.1 {
                SMALL_PROXY
            } else {
                surface
            }
        }
        PROXY_HALF => {
            if surface.0 > HALF_PROXY.0 || surface.1 > HALF_PROXY.1 {
                HALF_PROXY
            } else {
                surface
            }
        }
        PROXY_MID => {
            if surface.0 > MID_PROXY.0 || surface.1 > MID_PROXY.1 {
                MID_PROXY
            } else {
                surface
            }
        }
        PROXY_SURFACE => {
            if source == surface {
                return None;
            }
            surface
        }
        _ => return None,
    };
    let target = (wanted.0.min(source.0), wanted.1.min(source.1));
    (target != source).then_some(target)
}

/// 切换 HDR 深帧路径；下一次 `previewOpen` 生效（Player 的 8bit 对照）。
#[napi]
pub fn preview_hdr_deep(deep: bool) {
    HDR_DEEP.store(deep, Ordering::SeqCst);
    trace(format!("preview: hdr deep set to {deep}"));
}

fn trace(message: impl Into<String>) {
    let message = message.into();
    hlog(0, &message);
    if let Ok(mut lines) = TRACE.lock() {
        lines.push(message);
        if lines.len() > 120 {
            lines.remove(0);
        }
    }
}

/// 诊断轨迹（换行分隔）；ArkTS 预览页轮询显示最后几行。
#[napi]
pub fn preview_trace() -> String {
    TRACE
        .lock()
        .map(|lines| lines.join("\n"))
        .unwrap_or_default()
}

/// `OH_NativeWindow_CreateNativeWindowFromSurfaceId` 的函数指针。
type CreateNativeWindow = unsafe extern "C" fn(u64, *mut *mut c_void) -> i32;
/// `OH_NativeWindow_DestroyNativeWindow` 的函数指针。
type DestroyNativeWindow = unsafe extern "C" fn(*mut c_void);

/// 运行时加载 native_window 符号。
///
/// NDK 的 `libnative_window.so` 只是链接桩（所有符号同一空地址），设备上的
/// 真实实现所在库名/路径随版本变化——用 NEEDED 直链会在某些 HarmonyOS 版本
/// 上让整个 HAP 加载失败。dlopen 按候选表试，失败只影响预览，不影响其余 NAPI。
fn load_native_window_api() -> Result<(CreateNativeWindow, DestroyNativeWindow), String> {
    unsafe extern "C" {
        fn dlopen(filename: *const c_char, flag: i32) -> *mut c_void;
        fn dlsym(handle: *mut c_void, symbol: *const c_char) -> *mut c_void;
    }
    const RTLD_NOW: i32 = 2;
    const CANDIDATES: [&str; 4] = [
        "libnative_window.so",
        "libnative_window_manager.so",
        "libnative_window_adapter.so",
        "libnative_window.z.so",
    ];
    let mut tried = String::new();
    for name in CANDIDATES {
        let Ok(name_c) = CString::new(name) else { continue };
        let handle = unsafe { dlopen(name_c.as_ptr(), RTLD_NOW) };
        if handle.is_null() {
            tried.push_str(&format!("{name}: no; "));
            continue;
        }
        let create = unsafe {
            dlsym(
                handle,
                c"OH_NativeWindow_CreateNativeWindowFromSurfaceId".as_ptr(),
            )
        };
        let destroy = unsafe { dlsym(handle, c"OH_NativeWindow_DestroyNativeWindow".as_ptr()) };
        if create.is_null() || destroy.is_null() {
            tried.push_str(&format!("{name}: symbol missing; "));
            continue;
        }
        let create: CreateNativeWindow = unsafe { std::mem::transmute(create) };
        let destroy: DestroyNativeWindow = unsafe { std::mem::transmute(destroy) };
        hlog(0, &format!("preview: native window api from {name}"));
        trace(format!("preview: native window api from {name}"));
        return Ok((create, destroy));
    }
    Err(format!("no native_window library ({tried})"))
}

/// OHNativeWindow 的 RAII 包装：在 wgpu Surface 之后释放。
struct NativeWindow {
    handle: *mut c_void,
    destroy: DestroyNativeWindow,
}

impl Drop for NativeWindow {
    fn drop(&mut self) {
        unsafe { (self.destroy)(self.handle) };
    }
}

const PRESENT_WGSL: &str = r#"
struct Out {
  @builtin(position) position: vec4<f32>,
  @location(0) uv: vec2<f32>,
};

@vertex
fn vs_main(@builtin(vertex_index) index: u32) -> Out {
  var positions = array<vec2<f32>, 3>(
    vec2<f32>(-1.0, -1.0),
    vec2<f32>(3.0, -1.0),
    vec2<f32>(-1.0, 3.0),
  );
  var uvs = array<vec2<f32>, 3>(
    vec2<f32>(0.0, 1.0),
    vec2<f32>(2.0, 1.0),
    vec2<f32>(0.0, -1.0),
  );
  var out: Out;
  out.position = vec4<f32>(positions[index], 0.0, 1.0);
  out.uv = uvs[index];
  return out;
}

@group(0) @binding(0) var src: texture_2d<f32>;
@group(0) @binding(1) var samp: sampler;

@fragment
fn fs_main(in: Out) -> @location(0) vec4<f32> {
  return textureSample(src, samp, in.uv);
}
"#;

/// 预览命令（ArkTS → 播放线程）。
#[derive(Clone, Debug)]
enum Command {
    Play,
    Pause,
    Seek(f64),
    Stop,
}

/// 播放线程与 NAPI 侧共享的状态。
struct Shared {
    state: Mutex<State>,
    cv: Condvar,
    stop: AtomicBool,
}

#[derive(Default)]
struct State {
    status: String,
    playing: bool,
    width: u32,
    height: u32,
    position_ms: f64,
    duration_ms: f64,
    frames: u64,
    /// 最近窗口的实测上屏帧率（不是源帧率）。
    fps: f64,
    decode_ms: f64,
    composite_ms: f64,
    present_ms: f64,
    adapter: String,
    backend: String,
    /// 实际走的上屏通路："direct"（解码帧直接上传）或 "gpu"（合成器出图）。
    mode: String,
    /// 当前帧的图层数（多轨合成证据：同一时刻 1/2/3 层）。
    layers: u32,
    /// 当前帧实际交给合成器的效果 pass 数（含多 pass 包展开）。
    effects: u32,
    /// 当前帧有没有蒙版在裁剪画面。
    masked: bool,
    /// 效果包在 Maleoon 上的试编译结果（docs/10 §三）。
    trial: String,
    /// 音频：时间线里有没有可播的音轨（PCM 已混好、渲染器已建）。
    audio: bool,
    /// 设备时间戳换算出的播放位置（毫秒，时间线口径）。
    audio_position_ms: f64,
    /// 音频时钟与画面位置的差（毫秒）；正=声音领先。
    audio_drift_ms: f64,
    /// 音频回调欠载次数（真欠载，不含片尾补静音）。
    audio_underflows: u32,
    /// 设备报告的输出延迟（毫秒）。
    audio_latency_ms: f64,
    /// 混音说明：采样率/声道/时长/解码耗时。
    audio_note: String,
    /// 流式音频环里已经备好的时长（毫秒）。
    audio_buffered_ms: f64,
    /// 流式音频环的容量（毫秒）：与时间线长度无关（docs/14）。
    audio_ring_ms: f64,
    /// 生产者一窗口（2048 帧）的平均解码耗时。
    audio_decode_ms: f64,
    /// 生产者一窗口的峰值耗时（切点打开解码器时才会明显抬起来，docs/15）。
    audio_decode_max_ms: f64,
    /// 画面解码策略一行：8bit/HDR 深帧、软解、抽帧倍数与实测 ms/帧。
    video_note: String,
    /// 画面单帧解码峰值（所有图层取最大，docs/16）。
    video_decode_max_ms: f64,
    /// 画面解码超过帧预算 1.5 倍的帧数（区分首帧/seek 与持续）。
    video_decode_spikes: u32,
    /// 真正上屏的帧数（`frames` 是时间轴推进的帧数；丢展示帧后两者不同）。
    presented_frames: u64,
    /// 因为音频领先而被丢弃的展示帧数（docs/16 §二.3）。
    frames_dropped: u64,
    /// 音频时钟领先画面的峰值（毫秒，绝对值；seek 后重置）。
    audio_drift_max_ms: f64,
    /// 起播 1s 内的 A/V 峰值（毫秒，绝对值）：设备 preroll 是一次性的，
    /// 单独标出来才能和稳态漂移分开看（docs/16 §七 第 3 项）。
    audio_drift_startup_max_ms: f64,
    error: String,
    commands: Vec<Command>,
    /// 最近 30 帧的上屏时刻，算实测 fps。
    presents: Vec<Instant>,
}

impl Shared {
    fn new() -> Arc<Self> {
        Arc::new(Self {
            state: Mutex::new(State::default()),
            cv: Condvar::new(),
            stop: AtomicBool::new(false),
        })
    }

    fn push(&self, command: Command) {
        if let Ok(mut state) = self.state.lock() {
            state.commands.push(command);
        }
        self.cv.notify_all();
    }
}

/// ArkTS 侧读到的状态快照（字段到 JS 是 camelCase）。
#[napi(object)]
pub struct PreviewStatus {
    /// "opening" / "playing" / "paused" / "ended" / "error" / "stopped" / "idle"。
    pub status: String,
    pub playing: bool,
    pub width: u32,
    pub height: u32,
    pub position_ms: f64,
    pub duration_ms: f64,
    pub frames: f64,
    pub fps: f64,
    pub decode_ms: f64,
    pub composite_ms: f64,
    pub present_ms: f64,
    pub adapter: String,
    pub backend: String,
    /// "direct"（解码帧直传）或 "gpu"（WgpuCompositor 出图）。
    pub mode: String,
    /// 当前帧的图层数（多轨/淡入淡出时 >1）。
    pub layers: u32,
    /// 当前帧的效果 pass 数（多 pass 包按展开后的条数计）。
    pub effects: u32,
    /// 当前帧是否有蒙版在裁剪画面（wipe/画中画形状）。
    pub masked: bool,
    /// 本轮打开时效果包的试编译摘要；空串表示没有效果或没有合成器。
    pub trial: String,
    /// 时间线是否带可播音轨（PCM 混好、OH_AudioRenderer 已建）。
    pub audio: bool,
    /// 设备采样时钟换算的播放位置（毫秒）。
    pub audio_position_ms: f64,
    /// 音频时钟与画面位置差（毫秒）；正=声音领先。
    pub audio_drift_ms: f64,
    /// 音频回调欠载次数。
    pub audio_underflows: u32,
    /// 设备报告的输出延迟（毫秒）。
    pub audio_latency_ms: f64,
    /// 混音说明（采样率/声道/时长/解码耗时）。
    pub audio_note: String,
    /// 流式音频环里已备好的时长（毫秒）。
    pub audio_buffered_ms: f64,
    /// 流式音频环的容量（毫秒）。
    pub audio_ring_ms: f64,
    /// 音频窗口解码的平均耗时（毫秒）。
    pub audio_decode_ms: f64,
    /// 音频窗口解码的峰值耗时（毫秒）；切点那一窗才看得见。
    pub audio_decode_max_ms: f64,
    /// 画面解码策略一行（8-bit/10-bit、软解、抽帧、ms/帧）。
    pub video_note: String,
    /// 画面单帧解码峰值（毫秒）。
    pub video_decode_max_ms: f64,
    /// 画面解码超过帧预算 1.5 倍的帧数。
    pub video_decode_spikes: u32,
    /// 真正上屏的帧数。
    pub presented_frames: f64,
    /// 被丢弃的展示帧数（音频领先时不上屏，但顺序解码）。
    pub frames_dropped: f64,
    /// 音频领先画面的峰值（毫秒）。
    pub audio_drift_max_ms: f64,
    /// 起播 1s 内的 A/V 峰值（毫秒）；设备和缓存的 preroll 只在这一段里出现。
    pub audio_drift_startup_max_ms: f64,
    pub error: String,
}

impl PreviewStatus {
    fn idle() -> Self {
        Self {
            status: "idle".to_owned(),
            playing: false,
            width: 0,
            height: 0,
            position_ms: 0.0,
            duration_ms: 0.0,
            frames: 0.0,
            fps: 0.0,
            decode_ms: 0.0,
            composite_ms: 0.0,
            present_ms: 0.0,
            adapter: String::new(),
            backend: String::new(),
            mode: String::new(),
            layers: 0,
            effects: 0,
            masked: false,
            trial: String::new(),
            audio: false,
            audio_position_ms: 0.0,
            audio_drift_ms: 0.0,
            audio_underflows: 0,
            audio_latency_ms: 0.0,
            audio_note: String::new(),
            audio_buffered_ms: 0.0,
            audio_ring_ms: 0.0,
            audio_decode_ms: 0.0,
            audio_decode_max_ms: 0.0,
            video_note: String::new(),
            video_decode_max_ms: 0.0,
            video_decode_spikes: 0,
            presented_frames: 0.0,
            frames_dropped: 0.0,
            audio_drift_max_ms: 0.0,
            audio_drift_startup_max_ms: 0.0,
            error: String::new(),
        }
    }

    fn snapshot(shared: &Shared) -> Self {
        let Ok(state) = shared.state.lock() else {
            return Self::idle();
        };
        Self {
            status: state.status.clone(),
            playing: state.playing,
            width: state.width,
            height: state.height,
            position_ms: state.position_ms,
            duration_ms: state.duration_ms,
            frames: state.frames as f64,
            fps: state.fps,
            decode_ms: state.decode_ms,
            composite_ms: state.composite_ms,
            present_ms: state.present_ms,
            adapter: state.adapter.clone(),
            backend: state.backend.clone(),
            mode: state.mode.clone(),
            layers: state.layers,
            effects: state.effects,
            masked: state.masked,
            trial: state.trial.clone(),
            audio: state.audio,
            audio_position_ms: state.audio_position_ms,
            audio_drift_ms: state.audio_drift_ms,
            audio_underflows: state.audio_underflows,
            audio_latency_ms: state.audio_latency_ms,
            audio_note: state.audio_note.clone(),
            audio_buffered_ms: state.audio_buffered_ms,
            audio_ring_ms: state.audio_ring_ms,
            audio_decode_ms: state.audio_decode_ms,
            audio_decode_max_ms: state.audio_decode_max_ms,
            video_note: state.video_note.clone(),
            video_decode_max_ms: state.video_decode_max_ms,
            video_decode_spikes: state.video_decode_spikes,
            presented_frames: state.presented_frames as f64,
            frames_dropped: state.frames_dropped as f64,
            audio_drift_max_ms: state.audio_drift_max_ms,
            audio_drift_startup_max_ms: state.audio_drift_startup_max_ms,
            error: state.error.clone(),
        }
    }
}

struct PreviewHandle {
    shared: Arc<Shared>,
    thread: std::thread::JoinHandle<()>,
}

/// 进程级单实例：同一时刻只开一个预览（XComponent 也只有一个）。
static PREVIEW: Mutex<Option<PreviewHandle>> = Mutex::new(None);

fn stop_slot(timeout: Duration) {
    let taken = PREVIEW.lock().ok().and_then(|mut slot| slot.take());
    let Some(handle) = taken else { return };
    handle.shared.stop.store(true, Ordering::SeqCst);
    handle.shared.cv.notify_all();
    let deadline = Instant::now() + timeout;
    while !handle.thread.is_finished() && Instant::now() < deadline {
        std::thread::sleep(Duration::from_millis(20));
    }
    if handle.thread.is_finished() {
        let _ = handle.thread.join();
    } else {
        // 持芯片会话的线程不能强杀（docs/06 的代价）；泄漏一个线程优于
        // 阻塞 UI 线程。下一次 open 会先停旧槽位。
        hlog(1, "preview: old render thread did not stop in time; detached");
        trace("preview: old render thread did not stop in time; detached");
    }
}

/// 预览时间线上的一个片段（ArkTS 传 JSON，字段单位毫秒）。
///
/// 与 `concat-core` 的 `Clip` 一一对应：时间线起点/时长、源内起点、透明度、
/// 淡入淡出、画面变换与混合模式。多轨预览就是把这组片段各放一条轨道，
/// `plan_frame` 每帧算出图层，合成器按轨道顺序叠加。
/// 片段上的一个形状蒙版（docs/10 §四）。形状的几何与 `concat-core` 的
/// `ShapeMask` 一一对应；`keys` 里的数值按片段内进度 0..1 插值，用来做
/// 线性擦除：`rotation=-90` 时 `x` 从 -0.5 走到 0.5，遮罩边缘从左扫到右。
#[derive(Clone, Debug)]
struct MaskSpec {
    shape: ShapeMask,
    mode: MaskMode,
    opacity: f64,
    expand: f64,
    keys: MaskTracks,
}

impl MaskSpec {
    fn riding(&self) -> RidingMask {
        RidingMask {
            base: StackedMask {
                shape: self.shape,
                mode: self.mode,
                opacity: self.opacity,
                expand: self.expand,
            },
            // 形状的 box 已按画面短边给出；缩放轨道单独在 `tracks.scale`。
            scale: 1.0,
            tracks: self.keys.clone(),
        }
    }
}

#[derive(Clone, Debug)]
struct ClipSpec {
    path: PathBuf,
    /// 片段在时间线上的起点，秒。
    start: f64,
    /// 片段在时间线上占的时长，秒。
    duration: f64,
    /// 从源媒体的第几秒开始取画面，秒。
    source_start: f64,
    opacity: f32,
    fade_in: f64,
    fade_out: f64,
    /// 相对适配尺寸的缩放；1 表示铺满画面（保持宽高比）。
    scale: f64,
    /// 画面中心相对帧中心的偏移，帧宽/帧高的比例。
    offset_x: f64,
    offset_y: f64,
    blend: Blend,
    /// 该片段的效果链；每帧按片段内进度解析成 `ShaderPass`。
    effects: Vec<AppliedFilter>,
    /// 该片段的一个形状蒙版；None 表示不裁。
    mask: Option<MaskSpec>,
}

impl ClipSpec {
    fn single(path: impl Into<PathBuf>) -> Self {
        Self {
            path: path.into(),
            start: 0.0,
            duration: f64::INFINITY,
            source_start: 0.0,
            opacity: 1.0,
            fade_in: 0.0,
            fade_out: 0.0,
            scale: 1.0,
            offset_x: 0.0,
            offset_y: 0.0,
            blend: Blend::Normal,
            effects: Vec::new(),
            mask: None,
        }
    }
}

/// 一个预览用的时间线描述：片段列表与可选输出帧率（默认取首片段源帧率）。
struct TimelineSpec {
    clips: Vec<ClipSpec>,
    fps: Option<f64>,
}

fn number_of(value: &serde_json::Value, key: &str, default: f64) -> f64 {
    value
        .get(key)
        .and_then(serde_json::Value::as_f64)
        .unwrap_or(default)
}

fn bool_of(value: &serde_json::Value, key: &str, default: bool) -> bool {
    value
        .get(key)
        .and_then(serde_json::Value::as_bool)
        .unwrap_or(default)
}

fn ease_of(value: &serde_json::Value) -> Ease {
    match value.as_str().unwrap_or("linear") {
        "in" => Ease::IN,
        "out" => Ease::OUT,
        "inout" | "in-out" => Ease::IN_OUT,
        _ => Ease::LINEAR,
    }
}

/// 一条蒙版数值轨道：`{"x":[{"at":0,"value":-0.5,"ease":"linear"},…]}`。
fn mask_track(mask: &serde_json::Value, key: &str) -> Result<AnimTrack, String> {
    let Some(keys) = mask
        .get("keys")
        .and_then(|keys| keys.get(key))
        .and_then(serde_json::Value::as_array)
    else {
        return Ok(AnimTrack::default());
    };
    let mut out = Vec::with_capacity(keys.len());
    for (index, key_value) in keys.iter().enumerate() {
        let at = key_value
            .get("at")
            .and_then(serde_json::Value::as_f64)
            .ok_or_else(|| format!("mask key {key}[{index}]: missing at"))?;
        let value = key_value
            .get("value")
            .and_then(serde_json::Value::as_f64)
            .ok_or_else(|| format!("mask key {key}[{index}]: missing value"))?;
        out.push(AnimKey {
            at,
            value,
            ease: key_value.get("ease").map(ease_of).unwrap_or(Ease::LINEAR),
        });
    }
    Ok(AnimTrack::new(out))
}

fn parse_mask(mask: &serde_json::Value) -> Result<MaskSpec, String> {
    let shape_name = mask
        .get("shape")
        .and_then(serde_json::Value::as_str)
        .unwrap_or("circle");
    let shape = MaskShape::parse(shape_name)
        .ok_or_else(|| format!("mask shape unknown: {shape_name}"))?;
    let mode_name = mask
        .get("mode")
        .and_then(serde_json::Value::as_str)
        .unwrap_or("add");
    let mode = MaskMode::parse(mode_name)
        .ok_or_else(|| format!("mask mode unknown: {mode_name}"))?;
    Ok(MaskSpec {
        shape: ShapeMask {
            shape,
            x: number_of(mask, "x", 0.0),
            y: number_of(mask, "y", 0.0),
            // 形状盒按画面短边计；默认铺满短边。
            width: number_of(mask, "width", 1.0),
            height: number_of(mask, "height", 1.0),
            rotation: number_of(mask, "rotation", 0.0),
            roundness: number_of(mask, "roundness", 0.0),
            feather: number_of(mask, "feather", 0.0),
            invert: bool_of(mask, "invert", false),
        },
        mode,
        opacity: number_of(mask, "opacity", 1.0).clamp(0.0, 1.0),
        expand: number_of(mask, "expand", 0.0).clamp(-0.5, 0.5),
        keys: MaskTracks {
            x: mask_track(mask, "x")?,
            y: mask_track(mask, "y")?,
            width: mask_track(mask, "width")?,
            height: mask_track(mask, "height")?,
            rotation: mask_track(mask, "rotation")?,
            roundness: mask_track(mask, "roundness")?,
            feather: mask_track(mask, "feather")?,
            scale: mask_track(mask, "scale")?,
            opacity: mask_track(mask, "opacity")?,
            expand: mask_track(mask, "expand")?,
        },
    })
}

/// 解析 ArkTS 侧的时间线 JSON：
/// `{"fps":30,"clips":[{"path":…,"startMs":0,"durationMs":10000,
/// "sourceStartMs":0,"opacity":1,"fadeInMs":500,"fadeOutMs":0,
/// "scale":1,"offsetX":0,"offsetY":0,"blend":"normal"}]}`。
fn parse_timeline(json: &str) -> Result<TimelineSpec, String> {
    let root: serde_json::Value =
        serde_json::from_str(json).map_err(|e| format!("timeline json: {e}"))?;
    let clips = root
        .get("clips")
        .and_then(serde_json::Value::as_array)
        .ok_or_else(|| "timeline json has no clips array".to_owned())?;
    if clips.is_empty() {
        return Err("timeline has no clips".to_owned());
    }
    let mut specs = Vec::with_capacity(clips.len());
    for (index, clip) in clips.iter().enumerate() {
        let path = clip
            .get("path")
            .and_then(serde_json::Value::as_str)
            .ok_or_else(|| format!("clip {index}: missing path"))?;
        let source_start = number_of(clip, "sourceStartMs", 0.0) / 1000.0;
        let mut duration = number_of(clip, "durationMs", 0.0) / 1000.0;
        if duration <= 0.0 {
            // 未给时长 = 读到源尾；大值让 plan_frame 按片段从源起点起算，
            // 真正的终点由时间线 duration() 的 max 决定，播放循环另有帧数上限。
            duration = 1_000_000.0;
        }
        let effects = match clip.get("effects") {
            Some(effects) => serde_json::from_value::<Vec<AppliedFilter>>(effects.clone())
                .map_err(|e| format!("clip {index}: effects: {e}"))?,
            None => Vec::new(),
        };
        let mask = clip.get("mask").map(parse_mask).transpose()?;
        specs.push(ClipSpec {
            path: PathBuf::from(path),
            start: number_of(clip, "startMs", 0.0) / 1000.0,
            duration,
            source_start,
            opacity: number_of(clip, "opacity", 1.0) as f32,
            fade_in: number_of(clip, "fadeInMs", 0.0) / 1000.0,
            fade_out: number_of(clip, "fadeOutMs", 0.0) / 1000.0,
            scale: number_of(clip, "scale", 1.0),
            offset_x: number_of(clip, "offsetX", 0.0),
            offset_y: number_of(clip, "offsetY", 0.0),
            blend: clip
                .get("blend")
                .and_then(serde_json::Value::as_str)
                .map(Blend::parse)
                .unwrap_or_default(),
            effects,
            mask,
        });
    }
    Ok(TimelineSpec {
        clips: specs,
        fps: root.get("fps").and_then(serde_json::Value::as_f64),
    })
}

/// 打开预览：绑定 `surfaceId` 的 XComponent 表面并播放 `path`。
/// `compose = true` 时用 WgpuCompositor 在该 GL 设备上合成后上屏（多轨/淡入淡出），
/// false 走解码帧直传（MVP 兜底形态）。立即返回 "opening" 快照。
#[napi]
pub fn preview_open(
    surface_id: String,
    path: String,
    width: u32,
    height: u32,
    hardware: bool,
    compose: bool,
    audio: bool,
) -> PreviewStatus {
    open_impl(
        surface_id,
        TimelineSpec {
            clips: vec![ClipSpec::single(path)],
            fps: None,
        },
        width,
        height,
        hardware,
        compose,
        audio,
    )
}

/// 打开多片段/多轨预览：`clipsJson` 见 [`parse_timeline`]。
/// 每个片段一条视频轨（自下而上），片段内的淡入淡出/透明度/变换/混合模式
/// 由 `concat-core` 的 `plan_frame` 解算，合成器在 GPU 上叠加上屏。
#[napi]
pub fn preview_open_timeline(
    surface_id: String,
    clips_json: String,
    width: u32,
    height: u32,
    hardware: bool,
    compose: bool,
    audio: bool,
) -> PreviewStatus {
    match parse_timeline(&clips_json) {
        Ok(spec) => open_impl(surface_id, spec, width, height, hardware, compose, audio),
        Err(error) => {
            hlog(1, &format!("preview timeline parse: {error}"));
            trace(format!("preview timeline parse: {error}"));
            PreviewStatus {
                status: "error".to_owned(),
                error,
                ..PreviewStatus::idle()
            }
        }
    }
}

fn open_impl(
    surface_id: String,
    spec: TimelineSpec,
    width: u32,
    height: u32,
    hardware: bool,
    compose: bool,
    audio: bool,
) -> PreviewStatus {
    crate::ensure_hardware_decode();
    stop_slot(Duration::from_secs(3));

    let shared = Shared::new();
    {
        let Ok(mut state) = shared.state.lock() else {
            return PreviewStatus::idle();
        };
        state.status = "opening".to_owned();
        state.width = width;
        state.height = height;
        state.mode = if compose { "gpu".to_owned() } else { "direct".to_owned() };
    }
    let config = PreviewConfig {
        surface_id,
        clips: spec.clips,
        fps: spec.fps,
        width,
        height,
        hardware,
        compose,
        audio,
    };
    let thread_shared = Arc::clone(&shared);
    let thread = match std::thread::Builder::new()
        .name("concat-preview".to_owned())
        .spawn(move || preview_thread(thread_shared, config))
    {
        Ok(thread) => thread,
        Err(error) => {
            if let Ok(mut state) = shared.state.lock() {
                state.status = "error".to_owned();
                state.error = format!("spawn preview thread: {error}");
            }
            return PreviewStatus::snapshot(&shared);
        }
    };
    if let Ok(mut slot) = PREVIEW.lock() {
        *slot = Some(PreviewHandle { shared: Arc::clone(&shared), thread });
    }
    PreviewStatus::snapshot(&shared)
}

/// 继续播放（从暂停处）。
#[napi]
pub fn preview_play() -> PreviewStatus {
    if let Ok(slot) = PREVIEW.lock()
        && let Some(handle) = slot.as_ref()
    {
        handle.shared.push(Command::Play);
        return PreviewStatus::snapshot(&handle.shared);
    }
    PreviewStatus::idle()
}

/// 暂停，保留当前画面。
#[napi]
pub fn preview_pause() -> PreviewStatus {
    if let Ok(slot) = PREVIEW.lock()
        && let Some(handle) = slot.as_ref()
    {
        handle.shared.push(Command::Pause);
        return PreviewStatus::snapshot(&handle.shared);
    }
    PreviewStatus::idle()
}

/// 跳到 `positionMs`（毫秒）。MVP 用重开解码器 + 顺序丢弃实现。
#[napi]
pub fn preview_seek(position_ms: f64) -> PreviewStatus {
    if let Ok(slot) = PREVIEW.lock()
        && let Some(handle) = slot.as_ref()
    {
        handle.shared.push(Command::Seek(position_ms.max(0.0)));
        return PreviewStatus::snapshot(&handle.shared);
    }
    PreviewStatus::idle()
}

/// 停止并释放表面（页面隐藏/关闭时调用）。
#[napi]
pub fn preview_stop() -> PreviewStatus {
    if let Ok(slot) = PREVIEW.lock()
        && let Some(handle) = slot.as_ref()
    {
        handle.shared.stop.store(true, Ordering::SeqCst);
        handle.shared.cv.notify_all();
    }
    stop_slot(Duration::from_secs(3));
    PreviewStatus::idle()
}

/// 状态快照（ArkTS 每 ~300ms 轮询一次）。
#[napi]
pub fn preview_status() -> PreviewStatus {
    if let Ok(slot) = PREVIEW.lock()
        && let Some(handle) = slot.as_ref()
    {
        return PreviewStatus::snapshot(&handle.shared);
    }
    PreviewStatus::idle()
}

struct PreviewConfig {
    surface_id: String,
    /// 时间线片段；`preview_open` 是单片段，`preview_open_timeline` 可多片段。
    clips: Vec<ClipSpec>,
    /// 输出帧率；None 取首个片段源帧率。
    fps: Option<f64>,
    width: u32,
    height: u32,
    /// `true` 走 OH 硬解偏好；`false` 强制 FFmpeg 软解，用于对照排查。
    hardware: bool,
    /// `true` 时用 WgpuCompositor 合成（GPU 全程）；false 直传解码帧。
    compose: bool,
    /// `true` 时解码时间线上的音轨并用 OH_AudioRenderer 播（docs/11）。
    audio: bool,
}

/// 上屏所需的设备侧对象（同一条线程持有）。
struct Presenter {
    surface: wgpu::Surface<'static>,
    config: wgpu::SurfaceConfiguration,
    pipeline: wgpu::RenderPipeline,
    layout: wgpu::BindGroupLayout,
    sampler: wgpu::Sampler,
    /// 当前解码帧的 GPU 副本（Rgba8Unorm），直传路径用。
    frame_texture: wgpu::Texture,
    frame_view: wgpu::TextureView,
    /// 合成器（Phase 3 P0）：与表面同一 GL 设备，`render_texture` 留在 GPU。
    compositor: Option<WgpuCompositor>,
}

fn preview_thread(shared: Arc<Shared>, config: PreviewConfig) {
    let outcome = run_preview(&shared, &config);
    if let Err(error) = outcome {
        trace(format!("preview error: {error}"));
        if let Ok(mut state) = shared.state.lock() {
            state.status = "error".to_owned();
            state.error = error;
            state.playing = false;
        }
    }
    shared.stop.store(true, Ordering::SeqCst);
}

fn run_preview(shared: &Arc<Shared>, config: &PreviewConfig) -> Result<(), String> {
    trace(format!(
        "preview: setup start (surface {} {}x{})",
        config.surface_id, config.width, config.height
    ));
    let surface_id: u64 = config
        .surface_id
        .trim()
        .parse()
        .map_err(|e| format!("surface id {:?}: {e}", config.surface_id))?;
    if config.width == 0 || config.height == 0 {
        return Err(format!(
            "surface size {}x{} is empty",
            config.width, config.height
        ));
    }

    // 1. surfaceId → OHNativeWindow（运行时解析符号，见 load_native_window_api）。
    let (create_window, destroy_window) = load_native_window_api()?;
    let mut raw_window: *mut c_void = std::ptr::null_mut();
    let created = unsafe { create_window(surface_id, &mut raw_window) };
    if created != 0 || raw_window.is_null() {
        return Err(format!(
            "CreateNativeWindowFromSurfaceId({surface_id}) failed: {created}"
        ));
    }
    let window = NativeWindow {
        handle: raw_window,
        destroy: destroy_window,
    };
    trace(format!(
        "preview: window {raw_window:p} from surface {surface_id} ({}x{})",
        config.width, config.height
    ));

    // 2. wgpu 实例 + 表面。ohos 上只有 GLES 后端实现了 OHNativeWindow 表面
    //    （wgpu-hal egl.rs 的 Rwh::OhosNdk；Vulkan 路径没有 OHOS surface 扩展）。
    let mut descriptor = wgpu::InstanceDescriptor::new_without_display_handle();
    descriptor.backends = wgpu::Backends::GL;
    let instance = wgpu::Instance::new(descriptor);
    trace("preview: wgpu instance created (GL)");
    let display_handle = raw_window_handle::DisplayHandle::ohos().as_raw();
    let window_handle = raw_window_handle::RawWindowHandle::OhosNdk(
        raw_window_handle::OhosNdkWindowHandle::new(
            NonNull::new(raw_window).expect("checked non-null above"),
        ),
    );
    let surface: wgpu::Surface<'static> = unsafe {
        instance
            .create_surface_unsafe(wgpu::SurfaceTargetUnsafe::RawHandle {
                raw_display_handle: Some(display_handle),
                raw_window_handle: window_handle,
            })
            .map_err(|e| format!("wgpu create_surface: {e}"))?
    };
    trace("preview: surface created");

    // 3. 适配器 + 设备（必须与表面兼容：GL 后端 + EGL）。
    let adapter = pollster::block_on(instance.request_adapter(&wgpu::RequestAdapterOptions {
        power_preference: wgpu::PowerPreference::HighPerformance,
        compatible_surface: Some(&surface),
        force_fallback_adapter: false,
        apply_limit_buckets: false,
    }))
    .map_err(|e| format!("request_adapter: {e}"))?;
    let info = adapter.get_info();
    trace(format!("preview: adapter {} ({:?})", info.name, info.backend));
    let capabilities = surface.get_capabilities(&adapter);
    // 非 sRGB 格式让合成器的 8 位像素原样通过（合成器在 Rgba8Unorm 里画，
    // sRGB 目标会再编码一次，画面发白）。
    let format = capabilities
        .formats
        .iter()
        .copied()
        .find(|format| !format.is_srgb())
        .unwrap_or(capabilities.formats[0]);
    let adapter_limits = adapter.limits();
    let required_limits = wgpu::Limits::default()
        .or_worse_values_from(&adapter_limits)
        .using_resolution(adapter_limits);
    let (device, queue) = pollster::block_on(adapter.request_device(&wgpu::DeviceDescriptor {
        label: Some("concat preview"),
        required_limits,
        ..Default::default()
    }))
    .map_err(|e| format!("request_device: {e}"))?;
    trace("preview: device created");
    let mut surface_config = surface
        .get_default_config(&adapter, config.width, config.height)
        .ok_or_else(|| "surface has no default configuration".to_owned())?;
    surface_config.format = format;
    surface_config.present_mode = wgpu::PresentMode::Fifo;
    surface_config.desired_maximum_frame_latency = 2;
    surface.configure(&device, &surface_config);
    trace(format!(
        "preview: {} ({:?}) surface {}x{} {:?}",
        info.name, info.backend, config.width, config.height, format
    ));

    // 4. 合成器（compose=true）：与表面同一 GL 设备。构造阶段经
    //    concat-render 的轨迹钩子回填——Maleoon GLES 上曾表现为不返回，
    //    这条轨迹是唯一能定位到具体阶段的通道（docs/07 §四.3）。
    //    先建上屏管线，保证直传兜底可用。

    // 5. 上屏管线：全屏三角形采样帧纹理。
    let shader = device.create_shader_module(wgpu::ShaderModuleDescriptor {
        label: Some("concat preview present"),
        source: wgpu::ShaderSource::Wgsl(PRESENT_WGSL.into()),
    });
    let present_layout = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
        label: Some("concat preview present"),
        entries: &[
            wgpu::BindGroupLayoutEntry {
                binding: 0,
                visibility: wgpu::ShaderStages::FRAGMENT,
                ty: wgpu::BindingType::Texture {
                    sample_type: wgpu::TextureSampleType::Float { filterable: true },
                    view_dimension: wgpu::TextureViewDimension::D2,
                    multisampled: false,
                },
                count: None,
            },
            wgpu::BindGroupLayoutEntry {
                binding: 1,
                visibility: wgpu::ShaderStages::FRAGMENT,
                ty: wgpu::BindingType::Sampler(wgpu::SamplerBindingType::Filtering),
                count: None,
            },
        ],
    });
    let present_pipeline_layout = device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
        label: Some("concat preview present"),
        bind_group_layouts: &[Some(&present_layout)],
        immediate_size: 0,
    });
    let present_pipeline = device.create_render_pipeline(&wgpu::RenderPipelineDescriptor {
        label: Some("concat preview present"),
        layout: Some(&present_pipeline_layout),
        vertex: wgpu::VertexState {
            module: &shader,
            entry_point: Some("vs_main"),
            compilation_options: Default::default(),
            buffers: &[],
        },
        fragment: Some(wgpu::FragmentState {
            module: &shader,
            entry_point: Some("fs_main"),
            compilation_options: Default::default(),
            targets: &[Some(wgpu::ColorTargetState {
                format,
                blend: None,
                write_mask: wgpu::ColorWrites::ALL,
            })],
        }),
        primitive: wgpu::PrimitiveState::default(),
        depth_stencil: None,
        multisample: wgpu::MultisampleState::default(),
        multiview_mask: None,
        cache: None,
    });
    let sampler = device.create_sampler(&wgpu::SamplerDescriptor {
        label: Some("concat preview present"),
        mag_filter: wgpu::FilterMode::Linear,
        min_filter: wgpu::FilterMode::Linear,
        ..Default::default()
    });
    let frame_texture = device.create_texture(&wgpu::TextureDescriptor {
        label: Some("concat preview frame"),
        size: wgpu::Extent3d {
            width: config.width,
            height: config.height,
            depth_or_array_layers: 1,
        },
        mip_level_count: 1,
        sample_count: 1,
        dimension: wgpu::TextureDimension::D2,
        format: wgpu::TextureFormat::Rgba8Unorm,
        usage: wgpu::TextureUsages::TEXTURE_BINDING | wgpu::TextureUsages::COPY_DST,
        view_formats: &[],
    });
    let frame_view = frame_texture.create_view(&wgpu::TextureViewDescriptor::default());
    trace("preview: present pipeline ready");

    let compositor = if config.compose {
        let hook: concat_render::gpu::GpuTrace =
            std::sync::Arc::new(|line: &str| trace(line.to_owned()));
        concat_render::gpu::set_gpu_trace(Some(hook));
        trace("preview: compositor build begin");
        let started = Instant::now();
        let built =
            WgpuCompositor::with_device_adaptive(device.clone(), queue.clone(), &adapter);
        trace(format!(
            "preview: compositor built in {:.0}ms",
            started.elapsed().as_secs_f64() * 1000.0
        ));
        concat_render::gpu::set_gpu_trace(None);
        Some(built)
    } else {
        None
    };

    let mut presenter = Presenter {
        surface,
        config: surface_config,
        pipeline: present_pipeline,
        layout: present_layout,
        sampler,
        frame_texture,
        frame_view,
        compositor,
    };
    trace("preview: presenter ready");

    // 6. 时间线：每个片段一条视频轨（自下而上），帧率取首片段或 spec。
    let built = build_timeline(config)?;
    let rate = built.rate;
    let fps = 1.0 / rate.frame_duration().as_f64();
    let duration_ms = built.duration_ms;
    let frame_count = built.frame_count;
    let timeline = built.timeline;
    let effect_chains = built.effects;
    let mut sources: HashMap<ClipId, LayerSession> = HashMap::new();
    trace(format!(
        "preview: timeline {} clips / {} tracks · {:.3}fps {:.0}ms, {} frames expected, decode={}",
        config.clips.len(),
        config.clips.len(),
        fps,
        duration_ms,
        frame_count,
        if config.hardware { "preference" } else { "software" }
    ));

    // 6.5 效果包在 Maleoon 上的试编译（docs/09 §七 的 P0-1）：
    // 每个包的 pipeline 先 `trial` 一次 16x16，结果进状态面；驱动拒绝的包
    // 会被合成器记住并跳过（`render_texture` 里画原片），不拖垮整条预览。
    let trial_note = trial_effects(presenter.compositor.as_mut(), &effect_chains);
    if let Ok(mut state) = shared.state.lock() {
        state.trial = trial_note.clone();
    }
    {
        let mut state = shared.state.lock().map_err(|_| "state poisoned".to_owned())?;
        state.status = "playing".to_owned();
        state.playing = true;
        state.width = config.width;
        state.height = config.height;
        state.duration_ms = duration_ms;
        state.adapter = info.name.clone();
        state.backend = format!("{:?}", info.backend);
        state.mode = if presenter.compositor.is_some() {
            "gpu".to_owned()
        } else {
            "direct".to_owned()
        };
    }
    trace(format!(
        "preview: {} clips {}x{} {:.3}fps {:.0}ms, {} frames expected, mode={}",
        config.clips.len(),
        config.width,
        config.height,
        fps,
        duration_ms,
        frame_count,
        if presenter.compositor.is_some() {
            "gpu"
        } else {
            "direct"
        }
    ));

    // 6.6 音频（docs/11、docs/14）：时间线里有音轨的片段进流式混音——
    // 生产者按 2048 帧窗口解码，写进固定 2s 的环；回调从环里取。
    // 失败只降级为无声，不挡预览。
    let mut audio_output: Option<AudioOutput> = None;
    if config.audio {
        let mix_started = Instant::now();
        let mix_clips: Vec<MixClip> = config
            .clips
            .iter()
            .map(|spec| MixClip {
                path: spec.path.clone(),
                start: spec.start,
                duration: if spec.duration.is_finite() {
                    spec.duration
                } else {
                    (duration_ms / 1000.0 - spec.start).max(0.05)
                },
                source_start: spec.source_start,
                fade_in: spec.fade_in,
                fade_out: spec.fade_out,
            })
            .collect();
        match audio::MixStream::open(mix_clips, duration_ms) {
            Ok(Some(stream)) => {
                let open_ms = mix_started.elapsed().as_secs_f64() * 1000.0;
                let stream = Arc::new(stream);
                let note = stream.note();
                trace(format!(
                    "preview: audio stream ready ({note} · setup {open_ms:.0}ms)"
                ));
                match AudioOutput::open(Arc::clone(&stream)) {
                    Ok(output) => {
                        audio_output = Some(output);
                        if let Ok(mut state) = shared.state.lock() {
                            state.audio = true;
                            state.audio_note = note.clone();
                            state.audio_ring_ms = stream.ring_ms();
                        }
                    }
                    Err(error) => {
                        hlog(1, &format!("preview: audio output unavailable: {error}"));
                        trace(format!("preview: audio output unavailable: {error}"));
                        if let Ok(mut state) = shared.state.lock() {
                            state.audio_note = format!("音频不可用: {error}");
                        }
                    }
                }
            }
            Ok(None) => {
                trace("preview: timeline has no audio stream; silent preview");
            }
            Err(error) => {
                hlog(1, &format!("preview: audio stream failed: {error}"));
                trace(format!("preview: audio stream failed: {error}"));
                if let Ok(mut state) = shared.state.lock() {
                    state.audio_note = format!("音频流失败: {error}");
                }
            }
        }
    }
    // 音频不在这里 Start：第一帧解码/合成可能很慢（8bit 降格的 10-bit 源
    // 首帧实测 1.2s），先开声会让音频时钟抢跑一整段（docs/15）。
    // 第一帧上屏之后再 Start，A/V 从 0 对齐。

    // 7. 播放循环。
    let frame_interval = Duration::from_secs_f64(1.0 / fps.max(1.0));
    let mut index: u64 = 0;
    let mut clock = Instant::now();
    let mut clock_index: u64 = 0;
    // 起播/跳转之后的那一刻：A/V 峰要分"起播 1s 内"与稳态两段（docs/17 §四）。
    let mut play_started = Instant::now();
    let mut playing = true;
    let mut audio_started = false;
    let mut decode_total = 0.0f64;
    let mut composite_total = 0.0f64;
    let mut present_total = 0.0f64;
    let mut presented: u64 = 0;
    let mut decoded: u64 = 0;
    let mut dropped: u64 = 0;
    // 最近一次真正上屏的时间轴帧号：丢展示帧时 A/V 差要跟"屏幕上的那帧"比。
    let mut last_presented_index: u64 = 0;
    // 上一帧是不是丢的：不允许连续丢（见 §7 的丢帧闸门）。
    let mut last_drop = false;

    loop {
        if shared.stop.load(Ordering::SeqCst) {
            break;
        }
        // 命令先于节奏等待处理：暂停/跳转不用等下一帧。
        let commands = {
            let mut state = shared.state.lock().map_err(|_| "state poisoned".to_owned())?;
            std::mem::take(&mut state.commands)
        };
        for command in commands {
            match command {
                Command::Play => {
                    playing = true;
                    clock = Instant::now();
                    clock_index = index;
                    play_started = Instant::now();
                    if let Some(audio) = audio_output.as_mut()
                        && let Err(error) = audio.start()
                    {
                        trace(format!("preview: audio start: {error}"));
                    }
                    if let Ok(mut state) = shared.state.lock() {
                        state.status = "playing".to_owned();
                        state.playing = true;
                        state.audio_drift_startup_max_ms = 0.0;
                    }
                }
                Command::Pause => {
                    playing = false;
                    if let Some(audio) = audio_output.as_mut() {
                        audio.pause();
                    }
                    if let Ok(mut state) = shared.state.lock() {
                        state.status = "paused".to_owned();
                        state.playing = false;
                    }
                }
                Command::Seek(position_ms) => {
                    let target = ((position_ms / 1000.0) * fps).round().max(0.0) as u64;
                    let target = target.min(frame_count.saturating_sub(1));
                    // P1：解码器统一走 SeekableSource（容器 seek + 解码器 flush，
                    // OH 后端把参数集重新注入）。多轨时每个图层按自己的源时间
                    // 重开——片段少且都到目标附近，比逐个顺序丢帧便宜。
                    let seek_started = Instant::now();
                    sources.clear();
                    // 音频同步跳：重建渲染器把 framePosition 归零，
                    // 位置 = 目标毫秒 + 已播帧（docs/11 §三）。
                    if let Some(audio) = audio_output.as_mut()
                        && let Err(error) = audio.seek(position_ms)
                    {
                        trace(format!("preview: audio seek: {error}"));
                    }
                    trace(format!(
                        "preview: seek {position_ms:.0}ms (frame {target}) in {:.1}ms",
                        seek_started.elapsed().as_secs_f64() * 1000.0
                    ));
                    index = target;
                    clock = Instant::now();
                    clock_index = index;
                    play_started = Instant::now();
                    if let Ok(mut state) = shared.state.lock() {
                        state.position_ms = (index as f64) * 1000.0 / fps;
                        state.frames = index;
                        state.presents.clear();
                        // 峰值按段统计：跳一次清一次，才能分辨"首帧/seek"与"持续"。
                        state.audio_drift_max_ms = 0.0;
                        state.audio_drift_startup_max_ms = 0.0;
                    }
                    // 暂停时跳转也要把目标帧画出来，然后继续停在暂停态。
                    if !playing {
                        present_one(
                            shared,
                            &mut sources,
                            &mut presenter,
                            &device,
                            &queue,
                            &timeline,
                            &effect_chains,
                            rate,
                            config.width,
                            config.height,
                            config.hardware,
                            fps,
                            &mut index,
                            &mut decode_total,
                            &mut composite_total,
                            &mut present_total,
                            &mut presented,
                            &mut decoded,
                            &mut dropped,
                            true,
                        )?;
                    }
                }
                Command::Stop => {
                    shared.stop.store(true, Ordering::SeqCst);
                }
            }
        }

        if shared.stop.load(Ordering::SeqCst) {
            break;
        }
        if !playing {
            let _guard = shared
                .cv
                .wait_timeout_while(
                    shared.state.lock().map_err(|_| "state poisoned".to_owned())?,
                    Duration::from_millis(20),
                    |state| !state.commands.is_empty(),
                )
                .map_err(|_| "state poisoned".to_owned())?;
            continue;
        }

        // 节奏：有音频就跟着设备的 framePosition 走（音频是主时钟），
        // 没有音频或设备还没起跑时退回墙上时钟。
        let audio_now = if let Some(audio) = audio_output.as_mut() {
            if audio.playing() {
                audio.position_ms()
            } else {
                None
            }
        } else {
            None
        };
        // 画面已经走到声音前面：这一帧先不上屏，屏幕保持上一帧，等声音。
        // 旧实现"最多等 40ms 然后照常 present 下一帧"会让 15fps 的时间线
        // 按 25fps 往前跑，越跑越超前（docs/14 的回归修复）。
        // 反过来（声音领先 ≥2 帧）是"解码跟不上"：按 docs/16 的策略只丢展示、
        // 不丢解码——顺序解码保持源帧号连续，不会像 docs/14 的抽帧那样触发 seek。
        let mut display = true;
        if let Some(ms) = audio_now.filter(|ms| *ms > 1.0) {
            let due_frame = (ms * fps / 1000.0).floor() as u64;
            if index > due_frame {
                let ahead = (index - due_frame) as f64 * 1000.0 / fps;
                let wait = Duration::from_secs_f64((ahead / 1000.0).min(0.04));
                let (state, _timeout) = shared
                    .cv
                    .wait_timeout_while(
                        shared.state.lock().map_err(|_| "state poisoned".to_owned())?,
                        wait,
                        |state| !state.commands.is_empty(),
                    )
                    .map_err(|_| "state poisoned".to_owned())?;
                if !state.commands.is_empty() {
                    continue;
                }
                drop(state);
                continue;
            }
            // 领先 2 帧以上才丢（1 帧以内当正常抖动，继续上屏）。
            // 三个闸门（docs/16 §五）：
            // - 只修 2–4 帧的小落后：解码留 15% 余量时，丢一两帧能立刻追上；
            // - 落后 >4 帧说明解码本身跑不满（每帧只省 2–3ms 上屏钱，追不上），
            //   此时丢帧只会把画面冻住，改回"允许漂移 + 报 ≤fps"；
            // - 连续两帧都丢会把上屏率打到 15fps 以下；丢一帧后强制上一帧。
            if DROP_LATE.load(Ordering::Relaxed)
                && ms > 100.0
                && !last_drop
            {
                let behind = due_frame.saturating_sub(index);
                let min_ceiling = sources
                    .values()
                    .map(|session| session.ceiling_fps)
                    .fold(f64::INFINITY, f64::min);
                if behind >= 2 && behind <= 4 && min_ceiling >= fps * 1.15 {
                    display = false;
                }
            }
        }
        let due = match audio_now.filter(|ms| *ms > 1.0) {
            Some(_) => Instant::now(),
            None => clock + frame_interval.mul_f64((index - clock_index) as f64),
        };
        loop {
            if shared.stop.load(Ordering::SeqCst) {
                break;
            }
            let now = Instant::now();
            if now >= due {
                break;
            }
            let wait = (due - now).min(Duration::from_millis(10));
            // 取回 guard 后直接用，不能再 lock 一次——std::Mutex 不可重入，
            // 第二次 lock 会在这条线程里自锁死（docs/07 的 ANR 踩坑）。
            let (state, _timeout) = shared
                .cv
                .wait_timeout_while(
                    shared.state.lock().map_err(|_| "state poisoned".to_owned())?,
                    wait,
                    |state| !state.commands.is_empty(),
                )
                .map_err(|_| "state poisoned".to_owned())?;
            if !state.commands.is_empty() {
                break;
            }
        }
        if shared.stop.load(Ordering::SeqCst) {
            break;
        }

        if index >= frame_count {
            if let Ok(mut state) = shared.state.lock() {
                state.status = "ended".to_owned();
                state.playing = false;
                state.position_ms = duration_ms;
            }
            break;
        }
        present_one(
            shared,
            &mut sources,
            &mut presenter,
            &device,
            &queue,
            &timeline,
            &effect_chains,
            rate,
            config.width,
            config.height,
            config.hardware,
            fps,
            &mut index,
            &mut decode_total,
            &mut composite_total,
            &mut present_total,
            &mut presented,
            &mut decoded,
            &mut dropped,
            display,
        )?;

        if display {
            last_presented_index = index.saturating_sub(1);
        }
        last_drop = !display;

        // 第一帧已经上屏：这时才起播音频，避免解码/合成首帧的耗时被算成
        // "声音已经跑在前面"（docs/15 §五）。
        if !audio_started {
            audio_started = true;
            if let Some(audio) = audio_output.as_mut()
                && playing
                && let Err(error) = audio.start()
            {
                hlog(1, &format!("preview: audio start failed: {error}"));
                trace(format!("preview: audio start failed: {error}"));
            }
        }

        // 音频诊断：设备帧位置、与刚上屏那帧的差、欠载计数、环里备好的时长
        // （docs/11 的数据面 + docs/14 的流式账）。
        if let Some(audio) = audio_output.as_mut() {
            let position = audio.position_ms();
            let underflows = audio.underruns();
            let latency = audio.latency_ms();
            let buffered = audio.buffered_ms();
            let decode = audio.decode_ms();
            let decode_max = audio.decode_max_ms();
            if let Ok(mut state) = shared.state.lock() {
                state.audio_underflows = underflows;
                state.audio_latency_ms = latency;
                state.audio_buffered_ms = buffered;
                state.audio_decode_ms = decode;
                state.audio_decode_max_ms = decode_max;
                if let Some(ms) = position {
                    state.audio_position_ms = ms;
                    state.audio_drift_ms =
                        ms - last_presented_index as f64 * 1000.0 / fps;
                    state.audio_drift_max_ms =
                        state.audio_drift_max_ms.max(state.audio_drift_ms.abs());
                    // 起播/跳转后 1s 内的峰单独记：设备 preroll 只在这一段出现。
                    if play_started.elapsed() < Duration::from_secs(1) {
                        state.audio_drift_startup_max_ms = state
                            .audio_drift_startup_max_ms
                            .max(state.audio_drift_ms.abs());
                    }
                }
            }
        }
    }

    if let Ok(mut state) = shared.state.lock() {
        if state.status != "error" && state.status != "ended" {
            state.status = "stopped".to_owned();
        }
        state.playing = false;
        state.decode_ms = avg(decode_total, decoded);
        state.composite_ms = avg(composite_total, presented);
        state.present_ms = avg(present_total, presented);
        state.presented_frames = presented;
        state.frames_dropped = dropped;
    }
    if let Some(audio) = audio_output.as_mut() {
        let position = audio.position_ms();
        let underflows = audio.underruns();
        let latency = audio.latency_ms();
        let decode = audio.decode_ms();
        let decode_max = audio.decode_max_ms();
        if let Ok(mut state) = shared.state.lock() {
            state.audio_underflows = underflows;
            state.audio_latency_ms = latency;
            state.audio_decode_ms = decode;
            state.audio_decode_max_ms = decode_max;
            if let Some(ms) = position {
                state.audio_position_ms = ms;
            }
        }
        trace(format!(
            "preview: audio closed at {:.1}ms (underflows {underflows}, latency {latency:.0}ms, window decode {decode:.1}ms)",
            position.unwrap_or(0.0)
        ));
    }
    drop(audio_output);
    let peak = sources
        .values()
        .map(|session| session.decode_max_ms)
        .fold(0.0_f64, f64::max);
    let spikes: u32 = sources.values().map(|session| session.spikes).sum();
    // 表面大于屏幕时状态面会被裁掉（docs/16 的 1440p）：收尾把每层的最终
    // 策略一行（含实测 ms/帧、代理尺寸）也落进 trace，取证不依赖截图。
    for session in sources.values() {
        trace(format!("preview: layer final {}", session.note()));
    }
    // A/V 峰分两段：起播/跳转后 1s 内（设备 preroll）与整段峰值（docs/17 §四）。
    let (drift_max, drift_startup) = match shared.state.lock() {
        Ok(state) => (state.audio_drift_max_ms, state.audio_drift_startup_max_ms),
        Err(_) => (0.0, 0.0),
    };
    trace(format!(
        "preview: {presented} presented / {decoded} decoded · {dropped} dropped · decode avg {:.1}ms · peak {peak:.1}ms · spikes {spikes} · A/V peak {drift_max:.1}ms (startup {drift_startup:.1}ms)",
        avg(decode_total, decoded)
    ));
    drop(presenter);
    drop(window);
    hlog(
        0,
        &format!(
            "preview: closed after {presented} presented / {decoded} decoded frames, {dropped} dropped (dec {:.1} comp {:.1} pres {:.1} ms/frame)",
            avg(decode_total, decoded),
            avg(composite_total, presented),
            avg(present_total, presented),
        ),
    );
    Ok(())
}

fn avg(total: f64, frames: u64) -> f64 {
    if frames > 0 { total / frames as f64 } else { 0.0 }
}

/// 一个图层的解码器：按源时间顺序解码，跳变时 seek（SeekableSource）。
/// 同一片段只开一次；多轨时每层各持一个解码器（软件 360p 每层 <1ms）。
pub(super) struct LayerSession {
    reader: Decoder,
    /// 源媒体的帧率：`source_time` → 源帧号用它换算。
    rate: FrameRate,
    path: PathBuf,
    /// 上一次交出的源帧号与画面（输出帧率高于源帧率时复用同一帧）。
    last_index: Option<i64>,
    last_frame: Option<Arc<Frame>>,
    /// 源信号：宽色域/HDR 才走深帧（docs/14）。
    signal: Signal,
    /// 这一路解出来的帧是不是 16 位（深帧只能进合成器）。
    deep: bool,
    hardware: bool,
    /// 一帧解码耗时的滑动均值（状态面读）。
    decode_ema_ms: f64,
    /// 解码速度上限 = 1000 / ema：能不能跑满输出帧率一眼可见。
    ceiling_fps: f64,
    /// 单帧解码耗时的峰值（docs/16）：均值看不到 2–3 帧的毛刺。
    decode_max_ms: f64,
    /// 超过帧预算 1.5 倍的帧数（首帧/seek 还是持续，靠计数区分）。
    spikes: u32,
    /// 输出帧间隔（毫秒）：判断"这一帧是不是毛刺"的尺子。
    budget_ms: f64,
    /// 深帧走的代理尺寸（解码直接缩到目标，省 swscale 与 16MB 上传）。
    proxy: Option<(u32, u32)>,
    /// 表面尺寸（小代理要比"源"和"表面"两个尺寸）。
    surface: (u32, u32),
    /// 源尺寸与表面是否不同（状态面在"全尺寸"模式下要把它标出来）。
    scaled: bool,
    source: (u32, u32),
}

impl LayerSession {
    pub(super) fn open(
        path: &Path,
        width: u32,
        height: u32,
        hardware: bool,
        scale_to_surface: bool,
        deep: bool,
        proxy_mode: u8,
        budget_ms: f64,
    ) -> Result<Self, String> {
        let media =
            concat_media::probe(path).map_err(|e| format!("probe {}: {e}", path.display()))?;
        let video = media
            .require_video()
            .map_err(|e| format!("video {}: {e}", path.display()))?;
        // 宽色域/HDR 且调用方允许（有合成器、且没关掉深帧）才走 16 位：
        // 深帧的色调映射在合成器的上传 pass（BT.2390），不在 CPU 上。
        let wide = video.signal != Signal::Sdr;
        let deep = deep && wide;
        // 深帧一帧 16 字节/像素（1080p 就是 16MB），8bit 也有 4 字节（8MB）。
        // 缩到代理有两条路：
        // - 代理（默认）：解码端 `scaled_to` 目标，swscale 出 rgba64le/rgba；
        // - 全尺寸：解完原样上传，GPU 在合成时缩（docs/15 的 A/B）。
        // 1080p 表面 + 1080p HDR 源新增"小代理"：解 1280x720、GPU 放大（docs/16）。
        // docs/17 起小代理/半代理对 8bit 源同样生效（SDR 1080p 的评估档）。
        let surface = (width, height);
        let source = (video.width, video.height);
        let same_size = source == surface;
        // `scale_to_surface` 为真就是直传（帧必须等于表面尺寸，直接 blit）：
        // 那时不做代理，只把解码缩到表面。代理只在合成器路径成立——GPU 会放大。
        // 8bit 源默认不缩（docs/17 §三 实测：SDR 1080p 全尺 7.9ms/帧、30.1fps、
        // 0 丢，缩到 540 只省 1.8ms 却明显变软）；但源明显大于表面（≥2 倍面积）时
        // 例外：4K→1080p 的 swscale 一帧要 20ms 以上（docs/18 实测 31.2 vs 10.8），
        // 代理的收益远大于清晰度损失。`PROXY_HALF` 仍对任何尺寸生效。
        let composited = !scale_to_surface;
        let square = |size: (u32, u32)| (size.0 as u64) * (size.1 as u64);
        let oversized = square(source) >= square(surface).saturating_mul(2);
        let proxy = if composited {
            if deep || proxy_mode == PROXY_HALF || oversized {
                proxy_target(proxy_mode, surface, source)
            } else {
                None
            }
        } else if !same_size {
            Some(surface)
        } else {
            None
        };
        let mut options = DecodeOptions::default().deep(deep);
        if let Some((target_w, target_h)) = proxy {
            options = options.scaled_to(target_w, target_h);
        }
        if !hardware {
            options = options.in_software();
        }
        let reader =
            Decoder::open(path, &options).map_err(|e| format!("open decoder {}: {e}", path.display()))?;
        let hardware = reader.hardware().is_some();
        Ok(Self {
            reader,
            rate: video.frame_rate,
            path: path.to_owned(),
            last_index: None,
            last_frame: None,
            signal: video.signal,
            deep,
            hardware,
            decode_ema_ms: 0.0,
            ceiling_fps: 0.0,
            decode_max_ms: 0.0,
            spikes: 0,
            budget_ms,
            proxy,
            surface,
            scaled: !same_size,
            source: (video.width, video.height),
        })
    }

    /// 这一路的策略行（状态面 `videoNote`）：信号、位深、软/硬解、ms/帧与速度上限。
    fn note(&self) -> String {
        let signal = match self.signal {
            Signal::Pq => "HDR10/PQ",
            Signal::Hlg => "HLG",
            Signal::SdrWide => "BT.2020",
            Signal::Sdr => "SDR",
        };
        let depth = if self.deep {
            "16bit 深帧"
        } else if self.signal != Signal::Sdr {
            "8bit 降格"
        } else {
            "8bit"
        };
        let unit = if self.hardware { "硬解" } else { "软解" };
        // 源尺寸也要写出来（docs/18）：4K 源缩到 1080p 表面时，只看
        // `小代理 1280x720→1920x1080` 不知道源是 4K，回归表会缺一列。
        let source = format!("{}x{}", self.source.0, self.source.1);
        let proxy = match self.proxy {
            Some((width, height)) if (width, height) == self.surface => {
                format!(" · 代理 {source}→{width}x{height}")
            }
            Some((width, height)) => format!(
                " · {} {source}→{width}x{height}",
                if width <= HALF_PROXY.0 {
                    "半代理"
                } else if width <= SMALL_PROXY.0 {
                    "小代理"
                } else if width <= MID_PROXY.0 {
                    "中代理"
                } else {
                    "代理"
                },
            ),
            None if self.deep && self.scaled => {
                format!(" · 深帧全尺 {source}→GPU {}x{}", self.surface.0, self.surface.1)
            }
            None if self.scaled => {
                format!(" · 源 {source}→GPU {}x{}", self.surface.0, self.surface.1)
            }
            None => format!(" · 源 {source}"),
        };
        let peak = if self.decode_max_ms > 0.0 {
            format!(" · 峰 {:.1}ms", self.decode_max_ms)
        } else {
            String::new()
        };
        let ceiling = if self.ceiling_fps > 0.0 {
            format!(" · ≤{:.0}fps", self.ceiling_fps)
        } else {
            String::new()
        };
        format!(
            "{signal} · {depth} · {unit} · {:.1}ms/帧{peak}{ceiling}{proxy}",
            self.decode_ema_ms
        )
    }

    pub(super) fn frame_at_timed(
        &mut self,
        source_time: Rational,
    ) -> Result<(Arc<Frame>, f64), String> {
        let started = Instant::now();
        let frame = self.frame_at(source_time)?;
        Ok((frame, started.elapsed().as_secs_f64() * 1000.0))
    }

    fn frame_at(&mut self, source_time: Rational) -> Result<Arc<Frame>, String> {
        let expected = self.rate.frame_at(source_time);
        if let Some(index) = self.last_index
            && let Some(frame) = &self.last_frame
        {
            if index == expected {
                return Ok(Arc::clone(frame));
            }
        }
        let sequential = self.last_index == Some(expected - 1);
        if !sequential && (self.last_index.is_some() || source_time > Rational::ZERO) {
            self.reader
                .seek(source_time)
                .map_err(|e| format!("seek {}: {e}", self.path.display()))?;
            self.last_index = None;
        }
        let started = Instant::now();
        let frame = self
            .reader
            .next_frame()
            .map_err(|e| format!("decode {}: {e}", self.path.display()))?
            .ok_or_else(|| format!("{} ended early", self.path.display()))?;
        let elapsed = started.elapsed().as_secs_f64() * 1000.0;
        self.decode_ema_ms = if self.decode_ema_ms <= 0.0 {
            elapsed
        } else {
            self.decode_ema_ms * 0.8 + elapsed * 0.2
        };
        self.ceiling_fps = if self.decode_ema_ms > 0.0 {
            1000.0 / self.decode_ema_ms
        } else {
            0.0
        };
        // 峰值与毛刺（docs/16）：均值 0.8/0.2 会把 2–3 帧的落后摊平，
        // 1080p 深帧 27.4ms 贴着 33.3ms 预算，只有单帧峰值能说明问题出在哪。
        if elapsed > self.decode_max_ms {
            self.decode_max_ms = elapsed;
        }
        if self.budget_ms > 0.0 && elapsed > self.budget_ms * 1.5 {
            self.spikes += 1;
            trace(format!(
                "preview: decode spike {elapsed:.1}ms / budget {:.1}ms at src {:.2}s ({})",
                self.budget_ms,
                source_time.as_f64(),
                self.path.file_name().and_then(|n| n.to_str()).unwrap_or("?")
            ));
        }
        // 不做跳帧：跳帧只能靠 seek（容器 seek + decoder flush 比顺序解码贵一个
        // 数量级），实测会把每帧推到 600ms（docs/14）。解不动就少出帧，
        // `ceiling_fps` 把上限直接摆到状态面上。
        let frame = Arc::new(frame);
        self.last_index = Some(expected);
        self.last_frame = Some(Arc::clone(&frame));
        Ok(frame)
    }
}

/// 在真机合成器上把时间线用到的每个效果包试编译一次（16x16 一帧）。
/// 结果串给页面显示：`包名 ok 12ms` / `包名 FAIL …`。失败不会静默——
/// 合成器自己会把它列入 refused，后续帧画原片（docs/10 §三）。
fn trial_effects(
    compositor: Option<&mut WgpuCompositor>,
    chains: &HashMap<ClipId, Vec<AppliedFilter>>,
) -> String {
    let Some(compositor) = compositor else {
        return String::new();
    };
    if chains.is_empty() {
        return String::new();
    }
    let catalogue = Catalogue::builtin();
    let mut seen = HashSet::new();
    let mut notes = Vec::new();
    for chain in chains.values() {
        for pass in catalogue.shader_passes(chain, None) {
            if !seen.insert(pass.key.clone()) {
                continue;
            }
            let started = Instant::now();
            let result = compositor.trial(&pass, Duration::from_secs(15));
            let ms = started.elapsed().as_secs_f64() * 1000.0;
            let note = match result {
                Ok(()) => format!("{} ok {ms:.0}ms", pass.package),
                Err(error) => format!("{} FAIL {ms:.0}ms ({error})", pass.package),
            };
            trace(format!("preview: effect trial {note}"));
            notes.push(note);
        }
    }
    notes.join(" · ")
}

/// 调试（docs/17）：深帧第一次出现某个尺寸时，把三段的样本写进
/// `deep-probe.txt`（与预览 trace 同目录）：CPU 解码出来的 rgba64 像素、
/// 上传后的 Rgba16Uint staging、以及着色器写出的 Rgba16Float 工作纹理。
/// 全尺寸 1080p 深帧在真机上丢绿通道，这三行能指出是哪一段丢的。
fn probe_deep_frame(presenter: &mut Presenter, frame: &Arc<Frame>, dir: Option<&Path>) {
    static PROBED: Mutex<Vec<(u32, u32)>> = Mutex::new(Vec::new());
    if frame.depth() != Depth::Sixteen {
        return;
    }
    let size = (frame.width(), frame.height());
    match PROBED.lock() {
        Ok(mut done) => {
            if done.contains(&size) {
                return;
            }
            done.push(size);
        }
        Err(_) => return,
    }
    // 六条色带的中线（参考帧里色带到 x 的分布）在 30% 高度取样；与
    // `hdr10-ref-raw2020.png` 的色带位置一致。
    let fractions = [0.083_f64, 0.25, 0.415, 0.58, 0.75, 0.916];
    let points: Vec<(u32, u32)> = fractions
        .iter()
        .map(|x| {
            (
                (size.0 as f64 * x) as u32,
                (size.1 as f64 * 0.30) as u32,
            )
        })
        .collect();
    let mut cpu = format!("probe deep {}x{} cpu", size.0, size.1);
    for &(x, y) in &points {
        let at = (y as usize * size.0 as usize + x as usize) * 8;
        match frame.pixels().get(at..at + 8) {
            Some(bytes) => {
                let channel = |i: usize| u16::from_le_bytes([bytes[i], bytes[i + 1]]);
                cpu.push_str(&format!(
                    " ({x},{y})=[{},{},{},{}]",
                    channel(0),
                    channel(2),
                    channel(4),
                    channel(6)
                ));
            }
            None => cpu.push_str(&format!(" ({x},{y})=out-of-range")),
        }
    }
    let mut gpu = String::new();
    if let Some(compositor) = presenter.compositor.as_mut() {
        gpu = compositor.debug_deep_upload(frame, &points);
    }
    trace(cpu.clone());
    trace(format!("probe deep {}x{} gpu {gpu}", size.0, size.1));
    if let Some(dir) = dir {
        use std::io::Write;
        if let Ok(mut file) = std::fs::OpenOptions::new()
            .create(true)
            .append(true)
            .open(dir.join("deep-probe.txt"))
        {
            let _ = writeln!(file, "{cpu}");
            let _ = writeln!(file, "probe deep {}x{} gpu {gpu}", size.0, size.1);
        }
        // 整帧落盘（16MB/1080p，只一次/尺寸），PC 侧可以直接看这段数据。
        let _ = std::fs::write(
            dir.join(format!("deep-{}x{}.rgba64", size.0, size.1)),
            frame.pixels(),
        );
    }
}

#[allow(clippy::too_many_arguments)]
fn present_one(
    shared: &Arc<Shared>,
    sources: &mut HashMap<ClipId, LayerSession>,
    presenter: &mut Presenter,
    device: &wgpu::Device,
    queue: &wgpu::Queue,
    timeline: &Timeline,
    effect_chains: &HashMap<ClipId, Vec<AppliedFilter>>,
    rate: FrameRate,
    width: u32,
    height: u32,
    hardware: bool,
    fps: f64,
    index: &mut u64,
    decode_total: &mut f64,
    composite_total: &mut f64,
    present_total: &mut f64,
    presented: &mut u64,
    decoded: &mut u64,
    dropped: &mut u64,
    display: bool,
) -> Result<(), String> {
    let decode_started = Instant::now();
    let mut plan = plan_frame(timeline, rate.time_of_frame(*index as i64));
    let composited = presenter.compositor.is_some();
    // 每个源帧的预算是输出帧间隔——现在只用来记录"能不能跑满"，不再决定抽帧。
    let deep_ok = composited && HDR_DEEP.load(Ordering::Relaxed);
    let mut notes: Vec<String> = Vec::new();
    for layer in &mut plan.layers {
        if !sources.contains_key(&layer.clip) {
            // 直传路径必须与表面同尺寸；合成器路径保留源尺寸，
            // 由 GPU 缩放（360p 样片升到 1080p 表面省掉每帧 swscale）。
            // 深帧只能进合成器：HDR 源的色调映射在 GPU 的上传 pass。
            let session = LayerSession::open(
                &layer.media,
                width,
                height,
                hardware,
                !composited,
                deep_ok,
                DEEP_PROXY_MODE.load(Ordering::Relaxed),
                1000.0 / fps.max(1.0),
            )?;
            trace(format!(
                "preview: layer clip {:?} opened {} ({} fps, hardware={}, {})",
                layer.clip,
                layer.media.display(),
                session.rate,
                session.hardware,
                session.note()
            ));
            sources.insert(layer.clip, session);
        }
        let session = sources
            .get_mut(&layer.clip)
            .expect("inserted just above");
        layer.source = Some(session.frame_at(layer.source_time)?);
        notes.push(session.note());
        // 只在深帧上生效（probe_deep_frame 自己判断位深）。
        if let Some(frame) = layer.source.clone() {
            probe_deep_frame(presenter, &frame, layer.media.parent());
        }
        // 效果链每帧按片段内进度解析：带关键帧的旋钮（saturation 等）
        // 在预览里与导出读到同一个值。
        if let Some(chain) = effect_chains.get(&layer.clip) {
            let at = timeline
                .clip(layer.clip)
                .map(|clip| clip.fraction_at(plan.time))
                .unwrap_or(0.0);
            layer.effects = Catalogue::builtin().shader_passes_at(chain, at, None);
        }
    }
    *decode_total += decode_started.elapsed().as_secs_f64() * 1000.0;

    if plan.layers.is_empty() {
        // 时间线的空隙：这一帧没有画面，跳过（不倒退时间轴）。
        *index += 1;
        return Ok(());
    }
    *decoded += 1;

    // 音频领先 ≥2 帧：这一帧照样顺序解码（保持位置连续），只是不上屏。
    // 丢"展示"不丢"解码"——docs/14 的抽帧之所以变成每分钟 30 次 seek，
    // 是因为复用帧让源帧号跳变；这里 index 与源帧号同步推进，不会触发 seek。
    // 省下来的是合成 + 上屏那几毫秒，正好把 8bit 路径拉回预算内（docs/16 §四）。
    if !display {
        *dropped += 1;
        *index += 1;
        let max = sources
            .values()
            .map(|session| session.decode_max_ms)
            .fold(0.0_f64, f64::max);
        let spikes: u32 = sources.values().map(|session| session.spikes).sum();
        let mut state = shared.state.lock().map_err(|_| "state poisoned".to_owned())?;
        state.frames = *index;
        state.position_ms = (*index as f64) * 1000.0 / fps;
        state.presented_frames = *presented;
        state.frames_dropped = *dropped;
        state.video_decode_max_ms = max;
        state.video_decode_spikes = spikes;
        state.decode_ms = avg(*decode_total, *decoded);
        return Ok(());
    }

    // 合成：有合成器就走 GPU（输出纹理留在 GPU，零读回）；否则解码帧直传。
    let composite_started = Instant::now();
    let mut composed: Option<wgpu::TextureView> = None;
    if let Some(compositor) = presenter.compositor.as_mut() {
        if let Some(texture) = compositor.render_texture(&plan) {
            composed = Some(texture.create_view(&wgpu::TextureViewDescriptor::default()));
        } else {
            trace("preview: compositor returned no texture; direct upload");
        }
    }
    if composed.is_none() {
        if plan.layers.len() != 1 {
            return Err(format!(
                "{} layers without the compositor; open preview with compose=true",
                plan.layers.len()
            ));
        }
        let frame = plan.layers[0]
            .source
            .as_ref()
            .ok_or_else(|| "the only layer has no picture".to_owned())?;
        if frame.depth() != Depth::Eight {
            // 深帧没有合成器就没法上屏（这里按 8 位读会错位）。
            return Err("a deep HDR frame needs the compositor; open preview with compose=true"
                .to_owned());
        }
        if frame.width() != presenter.config.width || frame.height() != presenter.config.height {
            return Err(format!(
                "decoded frame {}x{} does not match surface {}x{}",
                frame.width(),
                frame.height(),
                presenter.config.width,
                presenter.config.height
            ));
        }
        queue.write_texture(
            wgpu::TexelCopyTextureInfo {
                texture: &presenter.frame_texture,
                mip_level: 0,
                origin: wgpu::Origin3d::ZERO,
                aspect: wgpu::TextureAspect::All,
            },
            frame.pixels(),
            wgpu::TexelCopyBufferLayout {
                offset: 0,
                bytes_per_row: Some(frame.width() * 4),
                rows_per_image: Some(frame.height()),
            },
            wgpu::Extent3d {
                width: frame.width(),
                height: frame.height(),
                depth_or_array_layers: 1,
            },
        );
    }
    *composite_total += composite_started.elapsed().as_secs_f64() * 1000.0;

    let present_started = Instant::now();
    let bind_group = device.create_bind_group(&wgpu::BindGroupDescriptor {
        label: Some("concat preview present"),
        layout: &presenter.layout,
        entries: &[
            wgpu::BindGroupEntry {
                binding: 0,
                resource: wgpu::BindingResource::TextureView(
                    composed.as_ref().unwrap_or(&presenter.frame_view),
                ),
            },
            wgpu::BindGroupEntry {
                binding: 1,
                resource: wgpu::BindingResource::Sampler(&presenter.sampler),
            },
        ],
    });
    let surface_texture = match presenter.surface.get_current_texture() {
        wgpu::CurrentSurfaceTexture::Success(texture)
        | wgpu::CurrentSurfaceTexture::Suboptimal(texture) => texture,
        wgpu::CurrentSurfaceTexture::Outdated => {
            presenter.surface.configure(device, &presenter.config);
            hlog(1, "preview: surface outdated; reconfigured, frame skipped");
            return Ok(());
        }
        // 队列满/不可见：这一帧来不及上屏，跳过（下一帧继续，时间轴不倒退）。
        wgpu::CurrentSurfaceTexture::Timeout | wgpu::CurrentSurfaceTexture::Occluded => {
            return Ok(());
        }
        wgpu::CurrentSurfaceTexture::Lost => {
            return Err("surface lost; reopen preview".to_owned());
        }
        wgpu::CurrentSurfaceTexture::Validation => {
            return Err("surface validation error; reopen preview".to_owned());
        }
    };
    let view = surface_texture
        .texture
        .create_view(&wgpu::TextureViewDescriptor::default());
    let mut encoder = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
        label: Some("concat preview present"),
    });
    {
        let mut pass = encoder.begin_render_pass(&wgpu::RenderPassDescriptor {
            label: Some("concat preview present"),
            color_attachments: &[Some(wgpu::RenderPassColorAttachment {
                view: &view,
                depth_slice: None,
                resolve_target: None,
                ops: wgpu::Operations {
                    load: wgpu::LoadOp::Clear(wgpu::Color::BLACK),
                    store: wgpu::StoreOp::Store,
                },
            })],
            depth_stencil_attachment: None,
            timestamp_writes: None,
            occlusion_query_set: None,
            multiview_mask: None,
        });
        pass.set_pipeline(&presenter.pipeline);
        pass.set_bind_group(0, &bind_group, &[]);
        pass.draw(0..3, 0..1);
    }
    queue.submit([encoder.finish()]);
    queue.present(surface_texture);
    *present_total += present_started.elapsed().as_secs_f64() * 1000.0;
    *presented += 1;
    *index += 1;
    if *presented == 1 {
        // 硬解诊断（docs/07）：首帧读出 codec 自报的 stride/slice_height，
        // 颜色/斜切问题靠这一行定位。
        if let Some(session) = sources.values().next() {
            let notes = session.reader.oh_decode_trace();
            trace(format!("oh decode: {notes}"));
        }
    }

    let mut state = shared.state.lock().map_err(|_| "state poisoned".to_owned())?;
    state.frames = *index;
    state.position_ms = (*index as f64) * 1000.0 / fps;
    state.layers = plan.layers.len() as u32;
    state.video_note = notes.join(" | ");
    state.effects = plan
        .layers
        .iter()
        .map(|layer| layer.effects.len() as u32)
        .sum();
    state.masked = plan
        .layers
        .iter()
        .any(|layer| layer.mask.is_some() || layer.masks.cuts());
    state.presented_frames = *presented;
    state.frames_dropped = *dropped;
    state.video_decode_max_ms = sources
        .values()
        .map(|session| session.decode_max_ms)
        .fold(0.0_f64, f64::max);
    state.video_decode_spikes = sources.values().map(|session| session.spikes).sum();
    // 播放中就能看到平均耗时，而不是等到结束才回填。
    state.decode_ms = avg(*decode_total, *decoded);
    state.composite_ms = avg(*composite_total, *presented);
    state.present_ms = avg(*present_total, *presented);
    state.presents.push(Instant::now());
    while state.presents.len() > 30 {
        state.presents.remove(0);
    }
    if state.presents.len() >= 2 {
        let span = state.presents[state.presents.len() - 1]
            .duration_since(state.presents[0])
            .as_secs_f64();
        if span > 0.0 {
            state.fps = (state.presents.len() - 1) as f64 / span;
        }
    }
    Ok(())
}

pub(super) struct BuiltTimeline {
    pub(super) timeline: Timeline,
    pub(super) rate: FrameRate,
    pub(super) duration_ms: f64,
    pub(super) frame_count: u64,
    /// 每个片段的原始效果链；`present_one` 每帧按片段内进度解析成 pass。
    pub(super) effects: HashMap<ClipId, Vec<AppliedFilter>>,
}

/// 把片段描述铺成时间线：每片段一条视频轨（自下而上），源时长兜底裁剪。
fn build_timeline(config: &PreviewConfig) -> Result<BuiltTimeline, String> {
    let first = config.clips.first().ok_or("timeline has no clip")?;
    let first_media =
        concat_media::probe(&first.path).map_err(|e| format!("probe {}: {e}", first.path.display()))?;
    let first_video = first_media
        .require_video()
        .map_err(|e| format!("video {}: {e}", first.path.display()))?;
    let rate = config
        .fps
        .and_then(FrameRate::approximated)
        .unwrap_or(first_video.frame_rate);
    let mut timeline = Timeline::new(config.width, config.height, rate);
    let mut effects = HashMap::new();
    for (index, spec) in config.clips.iter().enumerate() {
        let media =
            concat_media::probe(&spec.path).map_err(|e| format!("probe {}: {e}", spec.path.display()))?;
        let media_seconds = media
            .duration
            .map(|duration| duration.as_f64())
            .unwrap_or(f64::INFINITY);
        let available = (media_seconds - spec.source_start).max(0.05);
        let duration = spec.duration.min(available);
        let start = Rational::approximate(spec.start.max(0.0)).unwrap_or(Rational::ZERO);
        let duration = Rational::approximate(duration)
            .filter(|value| !value.is_zero())
            .ok_or_else(|| format!("clip {index}: zero duration"))?;
        let mut clip = Clip::new(MediaRef::new(&spec.path), start, duration);
        clip.source_start = Rational::approximate(spec.source_start.max(0.0))
            .unwrap_or(Rational::ZERO);
        clip.opacity = spec.opacity.clamp(0.0, 1.0);
        clip.video_fade_in = Rational::approximate(spec.fade_in.max(0.0))
            .unwrap_or(Rational::ZERO);
        clip.video_fade_out = Rational::approximate(spec.fade_out.max(0.0))
            .unwrap_or(Rational::ZERO);
        clip.transform = Transform {
            scale: spec.scale.max(0.001),
            offset_x: spec.offset_x,
            offset_y: spec.offset_y,
            ..Transform::IDENTITY
        };
        clip.blend = spec.blend;
        // 只接一个形状蒙版：演示面（wipe/形状画中画）够用，复杂堆叠留给工程时间线。
        if let Some(mask) = &spec.mask {
            clip.masks.push(mask.riding());
        }
        let track = timeline.add_track(Track::new(format!("V{}", index + 1), TrackKind::Video));
        let clip_id = timeline
            .add_clip(track, clip)
            .ok_or_else(|| format!("clip {index}: track missing"))?;
        if !spec.effects.is_empty() {
            effects.insert(clip_id, spec.effects.clone());
        }
    }
    let duration = timeline.duration();
    let frame_count = timeline.frame_count().max(1) as u64;
    Ok(BuiltTimeline {
        timeline,
        rate,
        duration_ms: duration.as_f64() * 1000.0,
        frame_count,
        effects,
    })
}

pub(super) fn build_export_timeline(
    json: &str,
    width: u32,
    height: u32,
) -> Result<BuiltTimeline, String> {
    let spec = parse_timeline(json)?;
    build_timeline(&PreviewConfig {
        surface_id: String::new(),
        clips: spec.clips,
        fps: spec.fps,
        width,
        height,
        hardware: true,
        compose: true,
        audio: true,
    })
}

pub(super) fn export_audio_clips(json: &str) -> Result<Vec<concat_media::audio::AudioClip>, String> {
    let spec = parse_timeline(json)?;
    let mut clips = Vec::with_capacity(spec.clips.len());
    for (index, clip) in spec.clips.iter().enumerate() {
        let media = concat_media::probe(&clip.path)
            .map_err(|error| format!("probe clip {index}: {error}"))?;
        if media.audio.is_none() {
            continue;
        }
        let mut duration = clip.duration;
        if !duration.is_finite() {
            duration = media
                .duration
                .map(|value| value.as_f64() - clip.source_start)
                .unwrap_or(duration)
                .max(0.05);
        }
        clips.push(concat_media::audio::AudioClip {
            path: clip.path.clone(),
            stream: None,
            start: clip.start,
            duration,
            source_start: clip.source_start,
            speed: 1.0,
            tempo: Vec::new(),
            preserve_pitch: true,
            volume: 1.0,
            volume_curve: AnimTrack::new(Vec::new()),
            fade_in: clip.fade_in,
            fade_out: clip.fade_out,
            filter_chain: String::new(),
        });
    }
    Ok(clips)
}

