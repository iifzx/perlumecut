// SPDX-License-Identifier: AGPL-3.0-or-later
//! Phase 3 音频：把时间线的声音按窗口解码进环形缓冲，交给 OH_AudioRenderer 播。
//!
//! 分工（docs/11、docs/14）：
//!
//! ```text
//! 每个片段的音轨（FFmpeg AudioDecoder） → 按 2048 帧窗口混成 48kHz/2ch/s16
//!   → 写进一块固定 2s 的环形缓冲（与时间线长度无关）
//!   → OH_AudioRenderer 的写数据回调（音频线程按设备节拍取走）
//!   → OH_AudioRenderer_GetAudioTimestampInfo 的 framePosition = 播放时钟
//! ```
//!
//! 为什么不预混：docs/11 的 10s 演示面用"整段 PCM"换回调里零锁，但分钟级
//! 时间线要 23MB 以上，且起播前必须把所有音轨解完。这里改成生产者线程按
//! 窗口向前解码、消费者线程（回调）从环里取：内存是常数，起播只需预填
//! 0.35s，seek 也只重开解码器而不是重解整段。
//!
//! 回调里仍然不能有锁：环的读写靠 `head`/`tail` 两个原子做单生产者/单消费者
//! 发布，写锁只保护生产者之间的窗口提交与 seek 重置（两者都不在回调里）。
//! `framePosition` 仍是播放主时钟（docs/11 §三），这套口径与 `concat-host
//! playback` 的"设备采样计数"一致。
//!
//! libohaudio 用 dlopen 取符号：NDK 的 `libohaudio.so` 在设备上的实现库名
//! 随版本变化（与 native_window 同样的坑，docs/07），直链会让整个 .so 加载失败。
//! 拿不到符号时预览降级为无声，其余通路不受影响。

use std::cell::UnsafeCell;
use std::collections::VecDeque;
use std::ffi::{CString, c_char, c_void};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use concat_media::{AudioDecoder, AudioOptions, SampleFormat};

use crate::hlog;

const RATE: u32 = 48_000;
const CHANNELS: u16 = 2;
const CALLBACK_FRAMES: i32 = 1024;

/// 一个解码窗口：2048 帧 = 42.7ms。窗口越小起播越快，越大解码调用越少；
/// 42.7ms 与回调粒度（1024 帧）同一量级，环里始终有几窗口的余量。
const WINDOW_FRAMES: usize = 2048;
/// 环形缓冲的容量（秒）：分钟级时间线也只有这 2s 的 PCM（384KB）。
const RING_SECONDS: u64 = 2;
/// 起播/seek 之后至少先填这么多（0.35s），避免回调一开就欠载。
const PREFILL_FRAMES: u64 = (RATE as u64) * 35 / 100;
/// 切点提前量：下一片段进入这个窗口就先把解码器打开、预取一窗。
/// 打开 AAC 解码器（含 seek/参数集）是切点上唯一的百毫秒级开销，
/// 等窗口真正碰到切点再开会在环里挖一个洞（docs/15）。
const PREOPEN_FRAMES: u64 = RATE as u64;

/// 时间线上的一个有声音的片段：路径 + 时间线位置 + 源内窗口。
#[derive(Clone)]
pub struct MixClip {
    pub path: PathBuf,
    /// 时间线起点，秒。
    pub start: f64,
    /// 片段时长，秒。
    pub duration: f64,
    /// 源内起点，秒。
    pub source_start: f64,
    pub fade_in: f64,
    pub fade_out: f64,
}

impl MixClip {
    fn start_frame(&self) -> u64 {
        (self.start.max(0.0) * f64::from(RATE)) as u64
    }

    fn frames(&self) -> u64 {
        (self.duration.max(0.0) * f64::from(RATE)).ceil() as u64
    }

    fn fade_in_frames(&self) -> u64 {
        (self.fade_in.max(0.0) * f64::from(RATE)) as u64
    }

    fn fade_out_frames(&self) -> u64 {
        (self.fade_out.max(0.0) * f64::from(RATE)) as u64
    }
}

/// 一块单生产者/单消费者的 PCM 环。
///
/// 不变量：
/// - 只有生产者线程写 `data`，且只写 `[head, head + window)` 这段还没发布的数据；
/// - 生产者发布 `head`（Release）之前数据已经写完，消费者读 `head`（Acquire）
///   之后只读 `[tail, head)`；
/// - 容量保证生产者写入区不会覆盖消费者未读区（提交前检查 `head - tail + window <= capacity`）；
/// - seek 重置只在渲染器停掉（回调不再发生）时进行，并持有 `submit` 锁。
struct Ring {
    data: UnsafeCell<Vec<i16>>,
    capacity: u64,
    channels: usize,
    /// 已发布的绝对帧号（时间线口径，帧 = 样本组）。
    head: AtomicU64,
    /// 回调已取走的绝对帧号。
    tail: AtomicU64,
    total: u64,
    ended: AtomicBool,
    /// 回调要数据时环里不够（真欠载，不含片尾之后的正常静音）。
    underruns: AtomicU32,
    /// 生产者把一窗口写进环的互斥（与回调无关）。
    submit: Mutex<()>,
    /// 解码耗时累计（微秒）与窗口数，给状态面读。
    decode_us: AtomicU64,
    /// 单窗峰值（微秒）：切点打开解码器的那一窗会明显高于均值。
    decode_max_us: AtomicU64,
    windows: AtomicU32,
}

// SAFETY: `Ring` 的共享访问被上面四条不变量约束——生产者只写未发布区，
// 消费者只读已发布区，`submit` 把两个生产者侧的临界区（窗口提交与 seek 重置）
// 串行化；回调只碰原子与已发布的数据。
unsafe impl Sync for Ring {}
unsafe impl Send for Ring {}

impl Ring {
    fn new(capacity: u64, channels: usize, total: u64) -> Self {
        Self {
            data: UnsafeCell::new(vec![0i16; capacity as usize * channels]),
            capacity,
            channels,
            head: AtomicU64::new(0),
            tail: AtomicU64::new(0),
            total,
            ended: AtomicBool::new(false),
            underruns: AtomicU32::new(0),
            submit: Mutex::new(()),
            decode_us: AtomicU64::new(0),
            decode_max_us: AtomicU64::new(0),
            windows: AtomicU32::new(0),
        }
    }

    fn head(&self) -> u64 {
        self.head.load(Ordering::Acquire)
    }

    fn tail(&self) -> u64 {
        self.tail.load(Ordering::Acquire)
    }

    fn buffered_frames(&self) -> u64 {
        self.head().saturating_sub(self.tail())
    }

    fn buffered_ms(&self) -> f64 {
        self.buffered_frames() as f64 * 1000.0 / f64::from(RATE)
    }

    fn capacity_ms(&self) -> f64 {
        self.capacity as f64 * 1000.0 / f64::from(RATE)
    }

    fn ended(&self) -> bool {
        self.ended.load(Ordering::Acquire)
    }

    fn underruns(&self) -> u32 {
        self.underruns.load(Ordering::Relaxed)
    }

    fn decode_ms(&self) -> f64 {
        let windows = self.windows.load(Ordering::Relaxed);
        if windows == 0 {
            return 0.0;
        }
        self.decode_us.load(Ordering::Relaxed) as f64 / f64::from(windows) / 1000.0
    }

    fn decode_max_ms(&self) -> f64 {
        self.decode_max_us.load(Ordering::Relaxed) as f64 / 1000.0
    }

    /// 把一窗口样本提交到 `at`（必须仍是当前 head，否则是 seek 之后的陈旧窗口）。
    fn submit_window(&self, at: u64, samples: &[i16]) -> bool {
        let frames = (samples.len() / self.channels) as u64;
        if frames == 0 {
            return false;
        }
        let _gate = match self.submit.lock() {
            Ok(gate) => gate,
            Err(_) => return false,
        };
        if self.head.load(Ordering::Relaxed) != at {
            // seek 在解码期间重置了环：这一窗属于旧位置，丢掉。
            return false;
        }
        if at + frames > self.total {
            return false;
        }
        let capacity = self.capacity as usize;
        let start = (at % self.capacity) as usize;
        let first = (capacity - start).min(frames as usize);
        // SAFETY: 只有生产者写；`submit` 已拿，回调只读 `[tail, head)`，而
        // `head - wall + window <= capacity` 由调用方在提交前保证。
        unsafe {
            let data = &mut *self.data.get();
            data[start * self.channels..(start + first) * self.channels]
                .copy_from_slice(&samples[..first * self.channels]);
            if frames as usize > first {
                let rest = frames as usize - first;
                data[..rest * self.channels]
                    .copy_from_slice(&samples[first * self.channels..(first + rest) * self.channels]);
            }
        }
        self.head.store(at + frames, Ordering::Release);
        true
    }

    /// 回调：从 `tail` 取最多 `want_frames`，返回实际取到的帧数。
    ///
    /// 不足的样本由调用方补零；这里只负责推进。
    fn reset_to(&self, frame: u64) {
        let _gate = match self.submit.lock() {
            Ok(gate) => gate,
            Err(_) => return,
        };
        let frame = frame.min(self.total);
        self.head.store(frame, Ordering::Release);
        self.tail.store(frame, Ordering::Release);
        self.ended.store(false, Ordering::Release);
        self.underruns.store(0, Ordering::Relaxed);
    }

    fn note_decode(&self, elapsed: Duration) {
        let us = elapsed.as_micros() as u64;
        self.decode_us.fetch_add(us, Ordering::Relaxed);
        self.decode_max_us.fetch_max(us, Ordering::Relaxed);
        self.windows.fetch_add(1, Ordering::Relaxed);
    }
}

/// 生产者线程的闸门：停止与 seek 代次。
#[derive(Default)]
struct Control {
    stop: bool,
    /// 每次 seek 加一；生产者看到新代次就丢掉当前解码器、按 `head` 重开。
    epoch: u64,
}

/// 时间线音频的流式混合源。
pub struct MixStream {
    ring: Arc<Ring>,
    control: Arc<Mutex<Control>>,
    worker: Mutex<Option<std::thread::JoinHandle<()>>>,
    total_frames: u64,
    clips: usize,
}

impl MixStream {
    /// 打开时间线的音频流。没有可播音轨时返回 `Ok(None)`（预览照常无声）。
    pub fn open(clips: Vec<MixClip>, total_ms: f64) -> Result<Option<Self>, String> {
        if total_ms <= 0.0 || clips.is_empty() {
            return Ok(None);
        }
        let total_frames = ((total_ms / 1000.0) * f64::from(RATE)).ceil() as u64;
        // probe 一次：窗口循环里不再问媒体信息（docs/11 §二.1 的重复 probe 账）。
        let mut playable = Vec::new();
        for clip in clips {
            match concat_media::probe(&clip.path) {
                Ok(media) => {
                    if media.audio.is_some() {
                        playable.push(clip);
                    }
                }
                Err(error) => hlog(
                    1,
                    &format!("audio: probe {} failed: {error}", clip.path.display()),
                ),
            }
        }
        if playable.is_empty() {
            return Ok(None);
        }

        let capacity = RATE as u64 * RING_SECONDS;
        let ring = Arc::new(Ring::new(capacity, usize::from(CHANNELS), total_frames));
        let control = Arc::new(Mutex::new(Control::default()));
        let plan = Arc::new(playable);
        let clips_count = plan.len();

        let thread_ring = Arc::clone(&ring);
        let thread_control = Arc::clone(&control);
        let thread_plan = Arc::clone(&plan);
        let worker = std::thread::Builder::new()
            .name("concat-audio".to_owned())
            .spawn(move || produce(thread_ring, thread_control, thread_plan, total_frames))
            .map_err(|error| format!("spawn audio thread: {error}"))?;

        hlog(
            0,
            &format!(
                "audio: stream {:.1}s timeline / {clips_count} clips · ring {RING_SECONDS}s ({} frames) · window {:.0}ms",
                total_frames as f64 / f64::from(RATE),
                capacity,
                WINDOW_FRAMES as f64 / f64::from(RATE) * 1000.0
            ),
        );
        Ok(Some(Self {
            ring,
            control,
            worker: Mutex::new(Some(worker)),
            total_frames,
            clips: clips_count,
        }))
    }

    /// 起播前预填（最多等 `timeout`），把"回调一开就欠载"挡掉。
    pub fn prefill(&self, timeout: Duration) {
        let deadline = Instant::now() + timeout;
        while Instant::now() < deadline {
            if self.ring.buffered_frames() >= PREFILL_FRAMES || self.ring.ended() {
                break;
            }
            std::thread::sleep(Duration::from_millis(5));
        }
    }

    /// 跳到时间线 `position_ms`：重置环到该位置，生产者按新代次重开解码器。
    /// 调用前渲染器必须已停（否则回调可能在读被重置的区域）。
    pub fn seek_ms(&self, position_ms: f64) {
        let frame = ((position_ms.max(0.0) / 1000.0) * f64::from(RATE)) as u64;
        self.ring.reset_to(frame);
        if let Ok(mut control) = self.control.lock() {
            control.epoch += 1;
        }
    }

    pub fn duration_ms(&self) -> f64 {
        self.total_frames as f64 * 1000.0 / f64::from(RATE)
    }

    pub fn buffered_ms(&self) -> f64 {
        self.ring.buffered_ms()
    }

    pub fn ring_ms(&self) -> f64 {
        self.ring.capacity_ms()
    }

    pub fn decode_ms(&self) -> f64 {
        self.ring.decode_ms()
    }

    pub fn decode_max_ms(&self) -> f64 {
        self.ring.decode_max_ms()
    }

    pub fn underruns(&self) -> u32 {
        self.ring.underruns()
    }

    pub fn ended(&self) -> bool {
        self.ring.ended()
    }

    pub fn clips(&self) -> usize {
        self.clips
    }

    /// 状态面的一行：采样率/声道 + 环容量 + 段数。
    pub fn note(&self) -> String {
        format!(
            "{:.0}kHz/{CHANNELS}ch {:.1}s · 流式 {:.1}s 环 · {} 段",
            f64::from(RATE) / 1000.0,
            self.duration_ms() / 1000.0,
            self.ring_ms() / 1000.0,
            self.clips
        )
    }

    fn stop(&self) {
        if let Ok(mut control) = self.control.lock() {
            control.stop = true;
        }
        if let Ok(mut worker) = self.worker.lock()
            && let Some(handle) = worker.take()
        {
            let _ = handle.join();
        }
    }
}

impl Drop for MixStream {
    fn drop(&mut self) {
        self.stop();
    }
}

/// 生产者：按窗口向前解码，环满就睡一会儿。解码在锁外做，提交只占极短一段。
fn produce(
    ring: Arc<Ring>,
    control: Arc<Mutex<Control>>,
    plan: Arc<Vec<MixClip>>,
    total: u64,
) {
    let channels = usize::from(CHANNELS);
    let mut mixer = Mixer::new(plan.as_slice(), 0);
    let mut epoch = 0u64;
    let mut buf = vec![0f32; WINDOW_FRAMES * channels];
    let mut window = Vec::with_capacity(WINDOW_FRAMES * channels);

    loop {
        let current = match control.lock() {
            Ok(control) => (control.stop, control.epoch),
            Err(_) => break,
        };
        if current.0 {
            break;
        }
        if current.1 != epoch {
            epoch = current.1;
            let head = ring.head();
            mixer = Mixer::new(plan.as_slice(), head);
            continue;
        }

        let head = ring.head();
        let tail = ring.tail();
        if head >= total {
            ring.ended.store(true, Ordering::Release);
            std::thread::sleep(Duration::from_millis(20));
            continue;
        }
        // 环满：等回调取走；窗口提交需要 head 之后的空间。
        if head + WINDOW_FRAMES as u64 > tail + ring.capacity {
            std::thread::sleep(Duration::from_millis(4));
            continue;
        }

        let frames = ((total - head) as usize).min(WINDOW_FRAMES);
        let started = Instant::now();
        buf[..frames * channels].fill(0.0);
        mixer.fill(&mut buf[..frames * channels], head, frames);
        window.clear();
        window.extend(
            buf[..frames * channels]
                .iter()
                .map(|sample| (sample.clamp(-1.0, 1.0) * 32767.0).round() as i16),
        );
        if !ring.submit_window(head, &window) {
            // seek 恰好发生在解码期间：按新 head 重开混音器。
            let head = ring.head();
            mixer = Mixer::new(plan.as_slice(), head);
        }
        ring.note_decode(started.elapsed());
    }
}

/// 按窗口混音：每片段一个解码游标，打开后顺序读，不重复 seek。
struct Mixer<'a> {
    cursors: Vec<Cursor<'a>>,
}

struct Cursor<'a> {
    /// 片段序号（时间线顺序），日志与状态面用。
    id: usize,
    clip: &'a MixClip,
    start: u64,
    frames: u64,
    fade_in: u64,
    fade_out: u64,
    state: CursorState,
}

enum CursorState {
    Idle,
    Open {
        decoder: Box<AudioDecoder>,
        pending: VecDeque<i16>,
        done: bool,
    },
    Done,
}

impl<'a> Mixer<'a> {
    fn new(clips: &'a [MixClip], at: u64) -> Self {
        let cursors = clips
            .iter()
            .enumerate()
            .map(|(id, clip)| {
                let start = clip.start_frame();
                let frames = clip.frames();
                // 已经播完（或窗口在片段之前很久）的片段不再打开解码器。
                let state = if at >= start + frames {
                    CursorState::Done
                } else {
                    CursorState::Idle
                };
                Cursor {
                    id,
                    clip,
                    start,
                    frames,
                    fade_in: clip.fade_in_frames(),
                    fade_out: clip.fade_out_frames(),
                    state,
                }
            })
            .collect();
        Self { cursors }
    }

    fn fill(&mut self, out: &mut [f32], at: u64, frames: usize) {
        let channels = usize::from(CHANNELS);
        // 先给 1s 内要开始的片段开好解码器并预取一窗：切点上的打开开销
        // 由预读吸收，不会落进真正混音的那一窗（docs/15）。
        self.preopen(at);
        for cursor in &mut self.cursors {
            if matches!(&cursor.state, CursorState::Done) {
                continue;
            }
            let end = cursor.start + cursor.frames;
            let overlap_start = at.max(cursor.start);
            let overlap_end = (at + frames as u64).min(end);
            if overlap_start >= overlap_end {
                continue;
            }
            let offset = (overlap_start - at) as usize;
            let count = (overlap_end - overlap_start) as usize;
            let first_local = overlap_start - cursor.start;

            if matches!(&cursor.state, CursorState::Idle) {
                cursor.open(overlap_start);
                if matches!(&cursor.state, CursorState::Done) {
                    continue;
                }
            }
            let samples = cursor.read(count * channels);
            for index in 0..count {
                let local = first_local + index as u64;
                let mut gain = 1.0f32;
                if cursor.fade_in > 0 && local < cursor.fade_in {
                    gain *= local as f32 / cursor.fade_in as f32;
                }
                if cursor.fade_out > 0 {
                    let left = cursor.frames.saturating_sub(local);
                    if left < cursor.fade_out {
                        gain *= left as f32 / cursor.fade_out as f32;
                    }
                }
                let to = (offset + index) * channels;
                let from = index * channels;
                out[to] += f32::from(samples[from]) / 32768.0 * gain;
                out[to + 1] += f32::from(samples[from + 1]) / 32768.0 * gain;
            }
            if first_local + count as u64 >= cursor.frames {
                super::trace(format!(
                    "audio: clip {} closed at {:.0}ms",
                    cursor.id,
                    (cursor.start + cursor.frames) as f64 * 1000.0 / f64::from(RATE)
                ));
                cursor.state = CursorState::Done;
            }
        }
    }

    /// 切点前预开：`[at, at + 1s]` 内将开始的片段先 open + 预取一窗。
    fn preopen(&mut self, at: u64) {
        let horizon = at.saturating_add(PREOPEN_FRAMES);
        for cursor in &mut self.cursors {
            if !matches!(cursor.state, CursorState::Idle) {
                continue;
            }
            if cursor.start > at && cursor.start <= horizon {
                cursor.open(cursor.start);
            }
        }
    }
}

impl Cursor<'_> {
    fn open(&mut self, at: u64) {
        let missing = at.saturating_sub(self.start);
        let source = self.clip.source_start + missing as f64 / f64::from(RATE);
        let duration = (self.frames.saturating_sub(missing).max(1)) as f64 / f64::from(RATE);
        let options = AudioOptions {
            start: Some(source.max(0.0)),
            duration: Some(duration),
            filters: Vec::new(),
            rate: RATE,
            channels: CHANNELS,
            format: SampleFormat::I16,
            stream: None,
            stretch: None,
        };
        let started = Instant::now();
        match AudioDecoder::open(&self.clip.path, &options) {
            Ok(decoder) => {
                if decoder.rate() != RATE || decoder.channels() != CHANNELS {
                    hlog(
                        1,
                        &format!(
                            "audio: {} came back {}Hz/{}ch, expected {RATE}/{CHANNELS}",
                            self.clip.path.display(),
                            decoder.rate(),
                            decoder.channels()
                        ),
                    );
                    self.state = CursorState::Done;
                    return;
                }
                self.state = CursorState::Open {
                    decoder: Box::new(decoder),
                    pending: VecDeque::new(),
                    done: false,
                };
                // 预取一窗，切点那一窗直接从 pending 出，不再等解码。
                self.prefetch(WINDOW_FRAMES * usize::from(CHANNELS));
                super::trace(format!(
                    "audio: clip {} opened at {:.0}ms (setup {:.1}ms, source {:.2}s)",
                    self.id,
                    at as f64 * 1000.0 / f64::from(RATE),
                    started.elapsed().as_secs_f64() * 1000.0,
                    source.max(0.0)
                ));
            }
            Err(error) => {
                hlog(
                    1,
                    &format!("audio: decode {} failed: {error}", self.clip.path.display()),
                );
                self.state = CursorState::Done;
            }
        }
    }

    /// 解码到 pending 里攒够 `want` 个样本（交错，含左右）。
    fn prefetch(&mut self, want: usize) {
        let CursorState::Open { decoder, pending, done } = &mut self.state else {
            return;
        };
        while pending.len() < want && !*done {
            match decoder.next_i16() {
                Ok(Some(chunk)) => pending.extend(chunk),
                Ok(None) => *done = true,
                Err(error) => {
                    hlog(
                        1,
                        &format!("audio: decode {} failed mid-window: {error}", self.clip.path.display()),
                    );
                    *done = true;
                }
            }
        }
    }

    /// 取 `want` 个样本（交错，含左右）；不足补零，解码到尾巴就标记 done。
    fn read(&mut self, want: usize) -> Vec<i16> {
        self.prefetch(want);
        let CursorState::Open { pending, .. } = &mut self.state else {
            return vec![0; want];
        };
        let mut out = vec![0i16; want];
        let filled = want.min(pending.len());
        for sample in out.iter_mut().take(filled) {
            *sample = pending.pop_front().unwrap_or(0);
        }
        out
    }
}

/// 音频线程与预览线程共享的环句柄：回调只做拷贝与原子推进。
struct Feed {
    ring: Arc<Ring>,
}

impl Feed {
    fn new(stream: &MixStream) -> Box<Self> {
        Box::new(Self {
            ring: Arc::clone(&stream.ring),
        })
    }
}

/// 写数据回调：音频线程按设备节拍来取，返回 VALID(0)。
unsafe extern "C" fn write_data(
    _renderer: *mut c_void,
    user_data: *mut c_void,
    audio_data: *mut c_void,
    audio_data_size: i32,
) -> i32 {
    let feed = unsafe { &*(user_data as *const Feed) };
    let want_samples = (audio_data_size as usize) / 2;
    if want_samples == 0 || audio_data.is_null() {
        return 0;
    }
    let channels = usize::from(CHANNELS);
    let want_frames = want_samples / channels;
    let out = audio_data as *mut i16;
    let ring = &feed.ring;

    let head = ring.head();
    let tail = ring.tail();
    let available = head.saturating_sub(tail) as usize;
    let take = available.min(want_frames);
    if take > 0 {
        // SAFETY: 回调读 `[tail, head)`，生产者只写 `head` 之后；容量保证不重叠。
        unsafe {
            let data = &*ring.data.get();
            let capacity = ring.capacity as usize;
            let start = (tail % ring.capacity) as usize;
            let first = (capacity - start).min(take);
            std::ptr::copy_nonoverlapping(
                data.as_ptr().add(start * channels),
                out,
                first * channels,
            );
            if take > first {
                std::ptr::copy_nonoverlapping(
                    data.as_ptr(),
                    out.add(first * channels),
                    (take - first) * channels,
                );
            }
        }
        ring.tail.store(tail + take as u64, Ordering::Release);
    }
    let short = want_frames.saturating_sub(take);
    if short > 0 {
        unsafe {
            std::ptr::write_bytes(out.add(take * channels), 0, short * channels);
        }
        let consumed = tail + take as u64;
        if ring.ended() || consumed >= ring.total {
            ring.ended.store(true, Ordering::Release);
        } else {
            ring.underruns.fetch_add(1, Ordering::Relaxed);
        }
    }
    0
}

type BuilderCreate = unsafe extern "C" fn(*mut *mut c_void, i32) -> i32;
type BuilderDestroy = unsafe extern "C" fn(*mut c_void) -> i32;
type BuilderSetInt = unsafe extern "C" fn(*mut c_void, i32) -> i32;
type BuilderSetCallback =
    unsafe extern "C" fn(*mut c_void, Option<unsafe extern "C" fn(*mut c_void, *mut c_void, *mut c_void, i32) -> i32>, *mut c_void) -> i32;
type BuilderGenerate = unsafe extern "C" fn(*mut c_void, *mut *mut c_void) -> i32;
type RendererCall = unsafe extern "C" fn(*mut c_void) -> i32;
type RendererGetI64 = unsafe extern "C" fn(*mut c_void, *mut i64) -> i32;
type RendererGetTimestamp = unsafe extern "C" fn(*mut c_void, *mut i64, *mut i64) -> i32;
type RendererGetU32 = unsafe extern "C" fn(*mut c_void, *mut u32) -> i32;
type RendererGetLatency = unsafe extern "C" fn(*mut c_void, i32, *mut i32) -> i32;
type RendererSetVolume = unsafe extern "C" fn(*mut c_void, f32) -> i32;

/// libohaudio 里用到的整组符号。
struct AudioApi {
    builder_create: BuilderCreate,
    builder_destroy: BuilderDestroy,
    set_sampling_rate: BuilderSetInt,
    set_channel_count: BuilderSetInt,
    set_sample_format: BuilderSetInt,
    set_encoding_type: BuilderSetInt,
    set_renderer_info: BuilderSetInt,
    set_latency_mode: BuilderSetInt,
    set_frame_size: Option<BuilderSetInt>,
    set_write_callback: BuilderSetCallback,
    generate_renderer: BuilderGenerate,
    renderer_start: RendererCall,
    renderer_pause: RendererCall,
    renderer_stop: RendererCall,
    renderer_flush: RendererCall,
    renderer_release: RendererCall,
    renderer_set_volume: Option<RendererSetVolume>,
    renderer_frames_written: RendererGetI64,
    renderer_timestamp: Option<RendererGetTimestamp>,
    renderer_underflows: Option<RendererGetU32>,
    renderer_latency: Option<RendererGetLatency>,
}

fn load_audio_api() -> Result<AudioApi, String> {
    unsafe extern "C" {
        fn dlopen(filename: *const c_char, flag: i32) -> *mut c_void;
        fn dlsym(handle: *mut c_void, symbol: *const c_char) -> *mut c_void;
    }
    const RTLD_NOW: i32 = 2;
    const CANDIDATES: [&str; 3] = ["libohaudio.so", "libohaudio.z.so", "libohaudio.so.1"];
    let mut tried = String::new();
    for name in CANDIDATES {
        let Ok(name_c) = CString::new(name) else { continue };
        let handle = unsafe { dlopen(name_c.as_ptr(), RTLD_NOW) };
        if handle.is_null() {
            tried.push_str(&format!("{name}: no; "));
            continue;
        }
        macro_rules! sym {
            ($name:literal) => {{
                let pointer = unsafe { dlsym(handle, $name.as_ptr()) };
                if pointer.is_null() {
                    tried.push_str(&format!("{name}: {} missing; ", $name.to_string_lossy()));
                    continue;
                }
                unsafe { std::mem::transmute(pointer) }
            }};
        }
        let builder_create: BuilderCreate = sym!(c"OH_AudioStreamBuilder_Create");
        let builder_destroy: BuilderDestroy = sym!(c"OH_AudioStreamBuilder_Destroy");
        let set_sampling_rate: BuilderSetInt = sym!(c"OH_AudioStreamBuilder_SetSamplingRate");
        let set_channel_count: BuilderSetInt = sym!(c"OH_AudioStreamBuilder_SetChannelCount");
        let set_sample_format: BuilderSetInt = sym!(c"OH_AudioStreamBuilder_SetSampleFormat");
        let set_encoding_type: BuilderSetInt = sym!(c"OH_AudioStreamBuilder_SetEncodingType");
        let set_renderer_info: BuilderSetInt = sym!(c"OH_AudioStreamBuilder_SetRendererInfo");
        let set_latency_mode: BuilderSetInt = sym!(c"OH_AudioStreamBuilder_SetLatencyMode");
        let set_write_callback: BuilderSetCallback =
            sym!(c"OH_AudioStreamBuilder_SetRendererWriteDataCallback");
        let generate_renderer: BuilderGenerate = sym!(c"OH_AudioStreamBuilder_GenerateRenderer");
        let renderer_start: RendererCall = sym!(c"OH_AudioRenderer_Start");
        let renderer_pause: RendererCall = sym!(c"OH_AudioRenderer_Pause");
        let renderer_stop: RendererCall = sym!(c"OH_AudioRenderer_Stop");
        let renderer_flush: RendererCall = sym!(c"OH_AudioRenderer_Flush");
        let renderer_release: RendererCall = sym!(c"OH_AudioRenderer_Release");
        let renderer_frames_written: RendererGetI64 = sym!(c"OH_AudioRenderer_GetFramesWritten");
        let set_frame_size = {
            let pointer = unsafe { dlsym(handle, c"OH_AudioStreamBuilder_SetFrameSizeInCallback".as_ptr()) };
            (!pointer.is_null()).then(|| unsafe {
                std::mem::transmute::<*mut c_void, BuilderSetInt>(pointer)
            })
        };
        let renderer_set_volume = {
            let pointer = unsafe { dlsym(handle, c"OH_AudioRenderer_SetVolume".as_ptr()) };
            (!pointer.is_null()).then(|| unsafe {
                std::mem::transmute::<*mut c_void, RendererSetVolume>(pointer)
            })
        };
        let renderer_timestamp = {
            let pointer = unsafe { dlsym(handle, c"OH_AudioRenderer_GetAudioTimestampInfo".as_ptr()) };
            (!pointer.is_null()).then(|| unsafe {
                std::mem::transmute::<*mut c_void, RendererGetTimestamp>(pointer)
            })
        };
        let renderer_underflows = {
            let pointer = unsafe { dlsym(handle, c"OH_AudioRenderer_GetUnderflowCount".as_ptr()) };
            (!pointer.is_null()).then(|| unsafe {
                std::mem::transmute::<*mut c_void, RendererGetU32>(pointer)
            })
        };
        let renderer_latency = {
            let pointer = unsafe { dlsym(handle, c"OH_AudioRenderer_GetLatency".as_ptr()) };
            (!pointer.is_null()).then(|| unsafe {
                std::mem::transmute::<*mut c_void, RendererGetLatency>(pointer)
            })
        };
        hlog(0, &format!("preview: audio api from {name}"));
        return Ok(AudioApi {
            builder_create,
            builder_destroy,
            set_sampling_rate,
            set_channel_count,
            set_sample_format,
            set_encoding_type,
            set_renderer_info,
            set_latency_mode,
            set_frame_size,
            set_write_callback,
            generate_renderer,
            renderer_start,
            renderer_pause,
            renderer_stop,
            renderer_flush,
            renderer_release,
            renderer_set_volume,
            renderer_frames_written,
            renderer_timestamp,
            renderer_underflows,
            renderer_latency,
        });
    }
    Err(format!("no libohaudio ({tried})"))
}

/// 一路 OH_AudioRenderer：句柄 + 流式 PCM 环 + 设备时间戳。
pub struct AudioOutput {
    api: AudioApi,
    renderer: *mut c_void,
    feed: Box<Feed>,
    stream: Arc<MixStream>,
    /// 这次渲染器启动时对应的音频块位置（毫秒）：seek 后重建渲染器，位置重置。
    origin_ms: f64,
    playing: bool,
    /// 设备侧最近一次报上来的帧位置；渲染器没跑时为 None。
    last_frames: i64,
    /// 设备的采样位置有没有真的往前走（首帧之后才可信）。
    live: bool,
    /// 设备报告的输出延迟（毫秒）：framePosition 是"已进硬件"的帧，
    /// 真正听到还要再晚这么多，视频要按"听得见的位置"排队（docs/11 §三.2）。
    latency_ms: f64,
    /// 这条时间线的内容时长（毫秒）：片尾之后设备还在补静音，位置要夹住。
    content_ms: f64,
    rate: u32,
}

impl AudioOutput {
    /// `stream` 的 0ms 对应时间线的 `origin_ms`（通常是 0）。
    pub fn open(stream: Arc<MixStream>) -> Result<Self, String> {
        let api = load_audio_api()?;
        let content_ms = stream.duration_ms();
        let feed = Feed::new(&stream);
        let mut output = Self {
            api,
            renderer: std::ptr::null_mut(),
            feed,
            stream,
            origin_ms: 0.0,
            playing: false,
            last_frames: -1,
            live: false,
            latency_ms: 0.0,
            content_ms,
            rate: RATE,
        };
        output.stream.prefill(Duration::from_millis(500));
        output.build()?;
        Ok(output)
    }

    /// 建（或重建）渲染器。seek 走重建而不是 Flush：Flush 之后
    /// `framePosition` 是否归零在版本间不一致（docs/11 §五.2），重建的
    /// 语义最干净——新渲染器从 0 开始计数，位置 = origin + frames。
    fn build(&mut self) -> Result<(), String> {
        let api = &self.api;
        let mut builder: *mut c_void = std::ptr::null_mut();
        let created = unsafe { (api.builder_create)(&mut builder, 1) }; // AUDIOSTREAM_TYPE_RENDERER
        if created != 0 || builder.is_null() {
            return Err(format!("OH_AudioStreamBuilder_Create = {created}"));
        }
        let feed_ptr: *mut Feed = &mut *self.feed;
        let mut renderer: *mut c_void = std::ptr::null_mut();
        let result = (|| -> i32 {
            let check = |code: i32, what: &str| -> i32 {
                if code != 0 {
                    hlog(1, &format!("audio: {what} = {code}"));
                }
                code
            };
            check(unsafe { (api.set_sampling_rate)(builder, RATE as i32) }, "SetSamplingRate");
            check(unsafe { (api.set_channel_count)(builder, i32::from(CHANNELS)) }, "SetChannelCount");
            // AUDIOSTREAM_SAMPLE_S16LE = 1；AUDIOSTREAM_ENCODING_TYPE_RAW = 0。
            check(unsafe { (api.set_sample_format)(builder, 1) }, "SetSampleFormat");
            check(unsafe { (api.set_encoding_type)(builder, 0) }, "SetEncodingType");
            // AUDIOSTREAM_USAGE_MOVIE = 10；AUDIOSTREAM_LATENCY_MODE_NORMAL = 0。
            check(unsafe { (api.set_renderer_info)(builder, 10) }, "SetRendererInfo");
            check(unsafe { (api.set_latency_mode)(builder, 0) }, "SetLatencyMode");
            if let Some(set_frame_size) = api.set_frame_size {
                let code = unsafe { set_frame_size(builder, CALLBACK_FRAMES) };
                if code != 0 {
                    hlog(1, &format!("audio: SetFrameSizeInCallback = {code}"));
                }
            }
            let code = unsafe { (api.set_write_callback)(builder, Some(write_data), feed_ptr as *mut c_void) };
            if code != 0 {
                hlog(1, &format!("audio: SetRendererWriteDataCallback = {code}"));
                return code;
            }
            unsafe { (api.generate_renderer)(builder, &mut renderer) }
        })();
        unsafe {
            let _ = (api.builder_destroy)(builder);
        }
        if result != 0 || renderer.is_null() {
            return Err(format!("audio renderer build = {result}"));
        }
        if let Some(set_volume) = api.renderer_set_volume {
            let code = unsafe { set_volume(renderer, 1.0) };
            if code != 0 {
                hlog(1, &format!("audio: SetVolume = {code}"));
            }
        }
        self.renderer = renderer;
        self.last_frames = -1;
        self.live = false;
        hlog(
            0,
            &format!(
                "audio: renderer built {RATE}Hz/{CHANNELS}ch s16, callback {CALLBACK_FRAMES} frames"
            ),
        );
        Ok(())
    }

    pub fn start(&mut self) -> Result<(), String> {
        if self.renderer.is_null() {
            return Err("audio renderer missing".to_owned());
        }
        // 已经起跑就别再 Start：重复起播会把 framePosition 语义搞乱，
        // 预览开场会被判成"声音落后"（docs/14）。
        if self.playing {
            return Ok(());
        }
        self.stream.prefill(Duration::from_millis(300));
        let code = unsafe { (self.api.renderer_start)(self.renderer) };
        if code != 0 {
            return Err(format!("OH_AudioRenderer_Start = {code}"));
        }
        self.playing = true;
        // 延迟只在起播时取一次：文档明确说别频繁查（路由切换会阻塞）。
        if let Some(latency) = self.api.renderer_latency {
            let mut ms = 0i32;
            if unsafe { latency(self.renderer, 0, &mut ms) } == 0 && ms >= 0 {
                self.latency_ms = f64::from(ms);
                hlog(0, &format!("audio: device latency {ms}ms"));
            }
        }
        Ok(())
    }

    pub fn pause(&mut self) {
        if self.renderer.is_null() {
            return;
        }
        let code = unsafe { (self.api.renderer_pause)(self.renderer) };
        if code != 0 {
            hlog(1, &format!("audio: Pause = {code}"));
        }
        self.playing = false;
    }

    /// 跳到时间线 `position_ms`：重建渲染器（位置归零）+ 重置流到该位置。
    pub fn seek(&mut self, position_ms: f64) -> Result<(), String> {
        let was_playing = self.playing;
        if !self.renderer.is_null() {
            let _ = unsafe { (self.api.renderer_stop)(self.renderer) };
            let _ = unsafe { (self.api.renderer_flush)(self.renderer) };
            let _ = unsafe { (self.api.renderer_release)(self.renderer) };
            self.renderer = std::ptr::null_mut();
        }
        self.playing = false;
        self.origin_ms = position_ms.max(0.0).min(self.content_ms);
        self.stream.seek_ms(self.origin_ms);
        self.stream.prefill(Duration::from_millis(250));
        self.build()?;
        if was_playing {
            self.start()?;
        }
        Ok(())
    }

    /// 设备侧播到的时间线位置（毫秒）。优先用 framePosition（已送硬件的帧），
    /// 拿不到就退回 written frames；都没有则 None。
    pub fn position_ms(&mut self) -> Option<f64> {
        if self.renderer.is_null() {
            return None;
        }
        let mut frames = 0i64;
        let mut stamp = 0i64;
        let reported = if let Some(timestamp) = self.api.renderer_timestamp {
            let code = unsafe { timestamp(self.renderer, &mut frames, &mut stamp) };
            if code == 0 && frames >= 0 {
                self.live = true;
                Some(frames)
            } else {
                None
            }
        } else {
            None
        };
        let frames = match reported {
            Some(frames) => frames,
            None => {
                let mut written = 0i64;
                let code = unsafe { (self.api.renderer_frames_written)(self.renderer, &mut written) };
                if code != 0 {
                    return None;
                }
                written
            }
        };
        if frames != self.last_frames {
            self.last_frames = frames;
        }
        let raw = self.origin_ms + frames as f64 * 1000.0 / f64::from(self.rate);
        // 减去设备延迟，得到"耳朵听到"的位置；起播瞬间可能落到块起点之下，夹住。
        // 上界是内容时长：片尾之后回调补静音，framePosition 还在涨，不能算进去。
        Some((raw - self.latency_ms).clamp(self.origin_ms, self.content_ms))
    }

    pub fn latency_ms(&self) -> f64 {
        self.latency_ms
    }

    pub fn underruns(&self) -> u32 {
        let mut count = 0u32;
        if let Some(underflows) = self.api.renderer_underflows {
            let code = unsafe { underflows(self.renderer, &mut count) };
            if code == 0 {
                return count.max(self.stream.underruns());
            }
        }
        self.stream.underruns()
    }

    pub fn ended(&self) -> bool {
        self.stream.ended()
    }

    pub fn playing(&self) -> bool {
        self.playing
    }

    pub fn buffered_ms(&self) -> f64 {
        self.stream.buffered_ms()
    }

    pub fn ring_ms(&self) -> f64 {
        self.stream.ring_ms()
    }

    pub fn decode_ms(&self) -> f64 {
        self.stream.decode_ms()
    }

    pub fn decode_max_ms(&self) -> f64 {
        self.stream.decode_max_ms()
    }
}

impl Drop for AudioOutput {
    fn drop(&mut self) {
        if !self.renderer.is_null() {
            unsafe {
                let _ = (self.api.renderer_stop)(self.renderer);
                let _ = (self.api.renderer_release)(self.renderer);
            }
            self.renderer = std::ptr::null_mut();
        }
    }
}
