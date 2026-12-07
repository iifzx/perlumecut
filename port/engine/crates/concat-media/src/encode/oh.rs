// SPDX-License-Identifier: AGPL-3.0-or-later

//! HarmonyOS's own video encoder, through OH_AVCodec. FFmpeg wraps a phone's
//! video encoders on Android and not here, so an H.264 or HEVC export on
//! HarmonyOS is encoded by the platform's own hardware encoder - the one its
//! patent pools come with (docs/01) - and FFmpeg only muxes it, exactly as
//! `audio/android_aac.rs` does for AAC on Android.
//!
//! The contract with the muxer is the one FFmpeg's own MediaCodec encoders
//! keep: packets come out Annex B with the parameter sets in the first, and
//! the MP4 muxer builds its header from them (libavformat/movenc.c copies
//! the first packet of a headerless H.264/HEVC track into `extradata`, then
//! reformats every Annex B packet per packet). The parameter sets arrive
//! here as their own buffer (`AVCODEC_BUFFER_FLAGS_CODEC_DATA`) or in the
//! stream's format change; either way they ride ahead of the first packet.
//!
//! Rate control is the bitrate, never a CRF: a hardware encoder is steered
//! in bits a second, and the caller hands over what the quality setting
//! would have come to (see `implied_kbps`). The H.264 profile is Baseline,
//! which no B-frames can appear in - the OH_AVBuffer carries a presentation
//! time and no decode time, so a reordered stream could not be muxed - and
//! HEVC's is Main, whose B-frames the device's own defaults leave off.

use std::path::{Path, PathBuf};

use concat_ohcodec as oh;

// The types `Encoder` (encode.rs) names through this module: the local
// `oh::` is this file, and these pass the crate's own through.
pub(crate) use concat_ohcodec::Mime;

use crate::encode::{OhPacketQueue, PlaneRows};
use crate::error::{Error, Result};

/// How long a query waits before the loop looks the other way: a hardware
/// encoder answers within a frame's time, and this is only the pacing of a
/// busy one, never a busy spin.
const WAIT_US: i64 = 2_000;
/// How long a codec may keep answering "try again" for one picture, its
/// finished packets read out between asks, before it counts as stuck - the
/// same patience the FFmpeg encoders are held to (see `ENCODER_PATIENCE`).
const PATIENCE: std::time::Duration = std::time::Duration::from_secs(10);
/// 尾段节流对编码器的耐心：超过就放弃节流、把这一趟跑完（docs/42）。
const TAIL_PATIENCE: std::time::Duration = std::time::Duration::from_millis(250);
/// The pause between two asks, so a busy hardware encoder is waited for
/// rather than spun on.
const WAIT: std::time::Duration = std::time::Duration::from_millis(2);
const DEFAULT_EXTERNAL_DRAIN_EVERY: u64 = 4;

fn drain_due(frames_fed: u64, every: u64) -> bool {
    frames_fed % every.max(1) == 0
}

/// Which codec an OH encoder makes.
pub(crate) fn mime_of(codec: crate::encode::VideoCodec) -> Option<oh::Mime> {
    match codec {
        crate::encode::VideoCodec::H264 => Some(oh::Mime::Avc),
        crate::encode::VideoCodec::Hevc => Some(oh::Mime::Hevc),
        _ => None,
    }
}

/// Whether the platform's hardware encoder would take `codec` at `size`.
/// A cheap, synchronous probe: nothing is opened. Kept for the engine
/// face's export-sheet questions; the export itself opens the encoder to
/// find out, and remembers.
#[allow(dead_code)]
pub(crate) fn hardware_support(
    codec: crate::encode::VideoCodec,
    width: u32,
    height: u32,
) -> Option<oh::HardwareInfo> {
    oh::VideoEncoder::hardware_support(mime_of(codec)?, width, height)
}

/// The platform's video encoder, in sync-buffer mode: pictures go in as
/// NV12, packets come out in a queue the muxer reads between frames.
pub(crate) struct Encoder {
    codec: oh::VideoEncoder,
    mime: oh::Mime,
    width: u32,
    height: u32,
    /// The layout the codec's input buffers carry: NV12 (three bytes for
    /// two pixels) or RGBA (four a pixel). docs/20 found the eight-bit
    /// RGBA input口 takes data, and docs/21 measured what that is worth.
    pixel_format: i32,
    /// Frames per second, as the caller's rate; the timestamps are frame
    /// counts converted through it.
    rate: (i32, i32),
    /// Frames handed to the codec so far, which stamps the next picture.
    fed: u64,
    /// Whether the end of the stream was pushed and its packets all read.
    finished: bool,
    packets: OhPacketQueue,
    /// The name this encoder answers to: `oh_avc` or `oh_hevc`.
    name: &'static str,
    /// For the errors.
    path: PathBuf,
    /// 直写输入缓冲的拷贝累计，纳秒（docs/23 §八.2）：读回映射的字节按行
    /// 写进编码器的输入缓冲，这一段是 CPU 搬字节的全部成本，单独记出来，
    /// 才不会和 query/push 的等待混在一起。
    copy_ns: u64,
    /// 外部 RGBA 输入槽的两段开销，纳秒（docs/28 §三）：`slot_query_ns` 是
    /// 等编码器给出一个空闲输入槽（`query_input` 的循环，含被"再等等"打发
    /// 掉的次数），`slot_native_ns` 是取这个槽的 native buffer 与容量。外部
    /// 路径的"提"比读回多出来的那几百毫秒要拆成这两段，才分得清是编码器
    /// 背压还是 native buffer 的手续费。
    slot_query_ns: u64,
    slot_native_ns: u64,
    /// 外部输入"交回编码器"的两段（docs/30 §三）：`push_call_ns` 是
    /// `push_native_buffer` 本身（内部四段见 concat-ohcodec），`push_drain_ns`
    /// 是交回之后读已编码包的时间——1.9ms/帧的固定成本落在哪一段要用它拆。
    push_call_ns: u64,
    push_drain_ns: u64,
    external_drain_every: u64,
    output_queries: u64,
    drain_batches: u64,
    /// NV12 输入缓冲的真实行跨距（字节），0 表示还没问过（docs/31）。
    /// 编码器按它自己的 stride 解读输入缓冲：画面宽与它不等时（例如
    /// 2704 宽的槽 stride 2752），按画面宽紧凑写入会让每一行错位 48
    /// 字节，整幅斜切。读回、直写与 Vec 三条 NV12 口都要按这个跨距写。
    nv12_pitch: usize,
    /// 问过跨距的那个槽号，只为 diag 留一行记录。
    nv12_pitch_slot: u32,
    /// 诊断（docs/40）：打开后每帧记录编码前 NV12 的 CRC32（Y 与 UV 各一条），
    /// 用来证明串行与预取喂给编码器的像素完全一致。默认关。
    input_hash: bool,
    /// 已记录的 `(帧号, Y crc32, UV crc32)`，按提交顺序。
    input_hashes: Vec<(u64, u32, u32)>,
    /// 尾段节流（docs/42）：最后 `tail_pace` 帧按编码器的消费速率喂——推
    /// 一帧之前先等编码器吐出一帧，把 EOS 时刻的输入队列深度保持在与进入
    /// 尾段时相同的值。0 表示关；`tail_total` 是这条流的总帧数。
    tail_pace: u64,
    tail_total: u64,
    /// 进入尾段时量到的队列深度（`fed - out_count`），节流按它保持。
    tail_pending: Option<u64>,
    /// 已产出的图像包数，不含参数集与 EOS 的空包。
    out_count: u64,
    /// 尾段节流实际出手的次数与累计等待，纳秒。
    tail_waits: u64,
    tail_wait_ns: u64,
    /// 编码器在尾段迟迟不吐包时放弃节流，先把这一趟跑完（diag 记账）。
    tail_gave_up: bool,
}

impl Encoder {
    /// Opens the platform's encoder for `mime` at `size`, steered by
    /// `bitrate_kbps` (the caller's word on what the quality setting comes
    /// to; `cbr` holds it as a target instead of an average).
    pub(crate) fn open(
        mime: oh::Mime,
        width: u32,
        height: u32,
        rate: (i32, i32),
        bitrate_kbps: u32,
        cbr: bool,
        // CQ（docs/42 §七）：Some 即固定质量，`bitrate_kbps` 作废——平台
        // 拒绝同时带 bitrate 与 quality 的格式（`AV_ERR_INVALID_VAL`）。
        quality: Option<i32>,
        pixel_format: i32,
        path: &Path,
    ) -> Result<Self> {
        let fail = |detail: String| Error::Ffi {
            operation: "oh video encoder",
            path: path.to_path_buf(),
            detail,
        };
        let mut codec = oh::VideoEncoder::create(mime)
            .ok_or_else(|| fail(format!("no {mime} encoder on this device")))?;
        // A Baseline H.264 stream keeps its packets in presentation order:
        // the buffer carries a presentation time and no decode time, so a
        // reordered one could not be muxed. HEVC's Main is the device's own
        // low-latency shape, whose B-frames the defaults leave off.
        let profile = match mime {
            oh::Mime::Avc => Some(oh::ffi::avc_profile::BASELINE),
            oh::Mime::Hevc => Some(oh::ffi::hevc_profile::MAIN),
        };
        let config = oh::VideoConfig {
            mime,
            width,
            height,
            frame_rate: f64::from(rate.0) / f64::from(rate.1.max(1)),
            bitrate: if quality.is_some() {
                0
            } else {
                bitrate_kbps.saturating_mul(1000)
            },
            bitrate_mode: Some(match (quality, cbr) {
                (Some(_), _) => oh::BitrateMode::Cq,
                (None, true) => oh::BitrateMode::Cbr,
                (None, false) => oh::BitrateMode::Vbr,
            }),
            quality,
            i_frame_interval: 2,
            profile,
            pixel_format,
        };
        codec
            .configure(&config)
            .map_err(|error| fail(format!("configure: {error}")))?;
        codec.start().map_err(|error| fail(format!("start: {error}")))?;
        let name = match mime {
            oh::Mime::Avc => "oh_avc",
            oh::Mime::Hevc => "oh_hevc",
        };
        Ok(Self {
            codec,
            mime,
            width,
            height,
            pixel_format,
            rate,
            fed: 0,
            finished: false,
            packets: OhPacketQueue::default(),
            name,
            path: path.to_path_buf(),
            copy_ns: 0,
            slot_query_ns: 0,
            slot_native_ns: 0,
            push_call_ns: 0,
            push_drain_ns: 0,
            external_drain_every: DEFAULT_EXTERNAL_DRAIN_EVERY,
            output_queries: 0,
            drain_batches: 0,
            nv12_pitch: 0,
            nv12_pitch_slot: 0,
            input_hash: false,
            input_hashes: Vec::new(),
            tail_pace: 0,
            tail_total: 0,
            tail_pending: None,
            out_count: 0,
            tail_waits: 0,
            tail_wait_ns: 0,
            tail_gave_up: false,
        })
    }

    /// Encodes one NV12 picture: the luma plane's `width * height` bytes,
    /// then the interleaved chroma's `width * height / 2`. What the codec
    /// has finished by the time it answers is left in the queue.
    pub(crate) fn write(&mut self, nv12: Vec<u8>) -> Result<()> {
        let width = self.width as usize;
        let height = self.height as usize;
        let wanted = width * height * 3 / 2;
        // 紧凑 NV12 的 Vec 同样走按跨距写的口（docs/31）：编码器的输入
        // 缓冲可能带行填充，按画面宽铺进去会斜切。
        if nv12.len() == wanted && self.pixel_format == oh::ffi::pixel_format::AV_PIXEL_FORMAT_NV12 {
            let split = width * height;
            return self.write_planes(&nv12[..split], &nv12[split..]);
        }
        self.write_parts(&[&nv12], wanted)
    }

    /// Encodes one NV12 picture straight from its planes, the luma then the
    /// chroma, so a picture the compositor converted on the GPU goes into
    /// the codec's buffer without being joined into one Vec first (docs/21).
    pub(crate) fn write_planes(&mut self, luma: &[u8], chroma: &[u8]) -> Result<()> {
        let width = self.width as usize;
        let height = self.height as usize;
        let wanted = width * height * 3 / 2;
        if luma.len() != width * height || chroma.len() != wanted - width * height {
            return Err(Error::Ffi {
                operation: "oh video encoder",
                path: self.path.clone(),
                detail: format!(
                    "the planes are {} + {} bytes, not the {} its layout is at {}x{}",
                    luma.len(),
                    chroma.len(),
                    wanted,
                    self.width,
                    self.height
                ),
            });
        }
        // 两块平面在这里仍是"画面宽"的紧凑行；行间要不要填充由编码器
        // 输入缓冲的跨距决定（docs/31），交给 write_rows 一处处理。
        let planes = [
            PlaneRows {
                bytes: luma,
                padded_row: width,
                row_bytes: width,
                rows: height,
            },
            PlaneRows {
                bytes: chroma,
                padded_row: width,
                row_bytes: width,
                rows: height / 2,
            },
        ];
        self.write_rows(&planes)
    }

    /// Encodes one eight-bit RGBA picture - four bytes a pixel, the compositor's
    /// own output - and lets the codec's converter on the chip do the RGB to
    /// YUV step the swscale path paid for on the CPU (docs/20 §三, docs/21).
    pub(crate) fn write_rgba(&mut self, rgba: &[u8]) -> Result<()> {
        let wanted = self.width as usize * self.height as usize * 4;
        self.write_parts(&[rgba], wanted)
    }

    /// Encodes one NV12 picture straight out of the rows a compositor's
    /// readback is mapped in (docs/23 §八.2): each plane's rows are copied
    /// into the codec's own input buffer, so the picture never passes
    /// through an intermediate `Vec` - one memory traversal instead of two
    /// at 4K's 12.4MB a frame.
    pub(crate) fn write_rows(&mut self, rows: &[PlaneRows<'_>]) -> Result<()> {
        let wanted = self.width as usize * self.height as usize * 3 / 2;
        let total: usize = rows.iter().map(|plane| plane.row_bytes * plane.rows).sum();
        if total != wanted {
            return Err(Error::Ffi {
                operation: "oh video encoder",
                path: self.path.clone(),
                detail: format!(
                    "the picture is {} bytes, not the {} its layout is at {}x{}",
                    total, wanted, self.width, self.height
                ),
            });
        }
        if self.finished {
            return Err(Error::Ffi {
                operation: "oh video encoder",
                path: self.path.clone(),
                detail: "the stream was already ended".to_owned(),
            });
        }
        let pts_us = self.pts_of(self.fed);
        let attr = oh::input_attr(pts_us, oh::ffi::buffer_flags::NONE);
        self.pace_tail()?;
        self.push_rows(rows, wanted, &attr)?;
        self.fed += 1;
        self.drain(false, false)
    }

    pub(crate) fn begin_external_rgba(
        &mut self,
    ) -> Result<(u32, oh::OwnedNativeBuffer, usize)> {
        let wanted = self.width as usize * self.height as usize * 4;
        self.begin_external(oh::ffi::pixel_format::AV_PIXEL_FORMAT_RGBA, wanted, "RGBA")
    }

    /// The same slot for the codec's NV12 input: `width * height * 3 / 2`
    /// bytes, luma first, then interleaved chroma - one native buffer the
    /// GPU writes both planes into (docs/29).
    pub(crate) fn begin_external_nv12(
        &mut self,
    ) -> Result<(u32, oh::OwnedNativeBuffer, usize)> {
        let wanted = self.width as usize * self.height as usize * 3 / 2;
        self.begin_external(oh::ffi::pixel_format::AV_PIXEL_FORMAT_NV12, wanted, "NV12")
    }

    fn begin_external(
        &mut self,
        format: i32,
        wanted: usize,
        what: &str,
    ) -> Result<(u32, oh::OwnedNativeBuffer, usize)> {
        if self.finished || self.pixel_format != format {
            return Err(self.fail(format!("external {what} input is not available")));
        }
        let started = std::time::Instant::now();
        loop {
            match self.codec.query_input(WAIT_US) {
                Ok(index) => {
                    // 槽等到了：到这里为止是"编码器背压"，剩下的取 native
                    // buffer 是另一段账（docs/28 §三）。
                    self.slot_query_ns += started.elapsed().as_nanos() as u64;
                    let native_started = std::time::Instant::now();
                    let native = self
                        .codec
                        .input_native_buffer(index)
                        .map_err(|error| self.fail(format!("native input: {error}")))?;
                    let capacity = self
                        .codec
                        .input_capacity(index)
                        .map_err(|error| self.fail(format!("input capacity: {error}")))?;
                    self.slot_native_ns += native_started.elapsed().as_nanos() as u64;
                    if capacity < wanted {
                        return Err(self.fail(format!(
                            "the {what} input buffer has {capacity} bytes, not {wanted}"
                        )));
                    }
                    return Ok((index, native, capacity));
                }
                Err(oh::Error::TryAgain) => {
                    self.read_ready()?;
                    if started.elapsed() >= PATIENCE {
                        return Err(Error::Stalled {
                            operation: "oh video encoder",
                            path: self.path.clone(),
                            detail: format!(
                                "the encoder offered no external input for {} seconds",
                                PATIENCE.as_secs()
                            ),
                            hardware: true,
                        });
                    }
                    std::thread::sleep(WAIT);
                }
                Err(error) => return Err(self.fail(format!("query input: {error}"))),
            }
        }
    }

    pub(crate) fn push_external_rgba(
        &mut self,
        index: u32,
        native: *mut oh::ffi::OH_NativeBuffer,
        capacity: usize,
    ) -> Result<()> {
        self.push_external(
            index,
            native,
            capacity,
            oh::ffi::pixel_format::AV_PIXEL_FORMAT_RGBA,
            "RGBA",
        )
    }

    /// Hands the NV12 slot back: `size` covers the full strided picture,
    /// including any row padding, because the chroma plane starts at
    /// `stride * height` rather than `width * height`.
    pub(crate) fn push_external_nv12(
        &mut self,
        index: u32,
        native: *mut oh::ffi::OH_NativeBuffer,
        size: usize,
    ) -> Result<()> {
        // 诊断（docs/40）：GPU 已经把这一帧画进槽里，CPU 看到的字节就是
        // 编码器马上要读的字节。摘要按槽的真实跨距只取可见宽度，跳过行填充。
        if self.input_hash {
            let native_ref = self
                .codec
                .input_native_buffer(index)
                .map_err(|error| self.fail(format!("hash native input: {error}")))?;
            let reported = native_ref.config().stride;
            let pitch = if reported > 0 {
                reported as usize
            } else {
                self.width as usize
            };
            if pitch < self.width as usize {
                return Err(self.fail(format!(
                    "hash: the NV12 slot reports stride {pitch} for {}x{}",
                    self.width, self.height
                )));
            }
            let addr = self
                .codec
                .input_address(index)
                .map_err(|error| self.fail(format!("hash input address: {error}")))?;
            let total = pitch * self.height as usize * 3 / 2;
            // SAFETY: the slot is ours until it is pushed back; `total` is
            // the strided picture the encoder will read.
            let bytes = unsafe { std::slice::from_raw_parts(addr, total) };
            let (luma, chroma) = Self::nv12_digest(
                bytes,
                pitch,
                self.width as usize,
                self.height as usize,
            );
            self.input_hashes.push((self.fed, luma, chroma));
        }
        self.push_external(
            index,
            native,
            size,
            oh::ffi::pixel_format::AV_PIXEL_FORMAT_NV12,
            "NV12",
        )
    }

    fn push_external(
        &mut self,
        index: u32,
        native: *mut oh::ffi::OH_NativeBuffer,
        size: usize,
        format: i32,
        what: &str,
    ) -> Result<()> {
        if self.finished || self.pixel_format != format {
            return Err(self.fail(format!("external {what} input is not available")));
        }
        self.pace_tail()?;
        let attr = oh::input_attr(self.pts_of(self.fed), oh::ffi::buffer_flags::NONE);
        let push_started = std::time::Instant::now();
        self.codec
            .push_native_buffer(index, native, size, &attr)
            .map_err(|error| self.fail(format!("push external input: {error}")))?;
        self.push_call_ns += push_started.elapsed().as_nanos() as u64;
        self.fed += 1;
        if drain_due(self.fed, self.external_drain_every) {
            let drain_started = std::time::Instant::now();
            self.drain(false, true)?;
            self.push_drain_ns += drain_started.elapsed().as_nanos() as u64;
        }
        Ok(())
    }

    pub(crate) fn set_external_drain_every(&mut self, every: u32) {
        self.external_drain_every = u64::from(every.max(1));
    }

    /// 尾段节流（docs/42）：这条流共 `total` 帧，最后 `tail` 帧按编码器的
    /// 消费速率喂。0 即关。
    pub(crate) fn set_tail_pace(&mut self, total: u64, tail: u32) {
        self.tail_total = total;
        self.tail_pace = u64::from(tail).min(total);
    }

    /// 推尾段的一帧之前，先等编码器把队列吐回到进入尾段时的深度：一进
    /// 一出，EOS 到来时的输入队列状态就与流中间段相同，VENC 的 flush／
    /// 码控不再看到一个"突然灌满又突然断流"的尾巴（docs/42）。等不到就
    /// 放弃节流，先把这一趟跑完。
    fn pace_tail(&mut self) -> Result<()> {
        if self.tail_pace == 0 || self.tail_total == 0 || self.tail_gave_up {
            return Ok(());
        }
        if self.fed < self.tail_total.saturating_sub(self.tail_pace) {
            return Ok(());
        }
        let pending = match self.tail_pending {
            Some(pending) => pending,
            None => {
                let pending = self.fed.saturating_sub(self.out_count);
                self.tail_pending = Some(pending);
                pending
            }
        };
        if self.fed <= self.out_count + pending {
            return Ok(());
        }
        let began = std::time::Instant::now();
        self.tail_waits += 1;
        while self.fed > self.out_count + pending {
            match self.codec.query_output(WAIT_US) {
                Ok(oh::OutputEvent::Buffer(index)) => {
                    let _ = self.take_output(index)?;
                }
                Ok(oh::OutputEvent::StreamChanged) => self.read_format()?,
                Err(oh::Error::TryAgain) => {
                    if began.elapsed() >= TAIL_PATIENCE {
                        // 编码器把包攒到 EOS 才吐：节流换不来确定性，别把整趟拖死。
                        self.tail_gave_up = true;
                        break;
                    }
                    std::thread::sleep(WAIT);
                }
                Err(error) => return Err(self.fail(format!("pace output: {error}"))),
            }
        }
        self.tail_wait_ns += began.elapsed().as_nanos() as u64;
        Ok(())
    }

    /// 尾段节流的账：`(tail, pending, waits, wait_ns, gave_up)`。
    pub(crate) fn tail_pace_report(&self) -> (u64, u64, u64, u64, bool) {
        (
            self.tail_pace,
            self.tail_pending.unwrap_or(0),
            self.tail_waits,
            self.tail_wait_ns,
            self.tail_gave_up,
        )
    }

    /// 打开/关闭编码前像素摘要（docs/40）。
    pub(crate) fn set_input_hash(&mut self, on: bool) {
        self.input_hash = on;
    }

    /// 已记录的 `(帧号, Y crc32, UV crc32)`，按提交顺序。
    pub(crate) fn input_hashes(&self) -> &[(u64, u32, u32)] {
        &self.input_hashes
    }

    /// NV12 可见像素的摘要：Y 按 `width` 字节一行取 `height` 行，UV 从
    /// `pitch * height` 起同样取 `width` 字节一行、`height / 2` 行——行填充
    /// 不参与，两条出口的槽跨距不同也能逐字节比。
    fn nv12_digest(buf: &[u8], pitch: usize, width: usize, height: usize) -> (u32, u32) {
        let mut luma = crc32fast::Hasher::new();
        for row in 0..height {
            let at = row * pitch;
            luma.update(&buf[at..at + width]);
        }
        let mut chroma = crc32fast::Hasher::new();
        let base = pitch * height;
        for row in 0..height / 2 {
            let at = base + row * pitch;
            chroma.update(&buf[at..at + width]);
        }
        (luma.finalize(), chroma.finalize())
    }

    pub(crate) fn drain_schedule(&self) -> (u64, u64, u64) {
        (
            self.external_drain_every,
            self.output_queries,
            self.drain_batches,
        )
    }

    /// Nanoseconds spent copying planes into the codec's input buffers so
    /// far; see [`Encoder::write_rows`].
    pub(crate) fn copy_ns(&self) -> u64 {
        self.copy_ns
    }

    /// 外部 RGBA 槽的两段累计开销，纳秒：等槽（`query_input`）与取 native
    /// buffer（含容量查询）。见 [`Encoder::begin_external_rgba`]。
    pub(crate) fn slot_ns(&self) -> (u64, u64) {
        (self.slot_query_ns, self.slot_native_ns)
    }

    /// 交回编码器的两段，纳秒：`push_native_buffer` 本身与随后的读包
    /// （docs/30 §三）。四段细分在 `concat-ohcodec` 里另有计数。
    pub(crate) fn push_ns(&self) -> (u64, u64) {
        (self.push_call_ns, self.push_drain_ns)
    }

    /// `push_native_buffer` 内部的四段累计与次数（docs/30 §三）。
    pub(crate) fn push_breakdown_ns(&self) -> ([u64; 4], u64) {
        self.codec.push_breakdown_ns()
    }

    /// The layout this codec's input buffers carry, as an `OH_AVPixelFormat`.
    pub(crate) fn pixel_format(&self) -> i32 {
        self.pixel_format
    }

    /// Whether the pictures it takes are NV12, the layout the compositor
    /// can hand over from the GPU.
    pub(crate) fn takes_nv12(&self) -> bool {
        self.pixel_format == oh::ffi::pixel_format::AV_PIXEL_FORMAT_NV12
    }

    /// One picture as `parts` laid end to end, its total checked against the
    /// layout the codec was opened for.
    fn write_parts(&mut self, parts: &[&[u8]], wanted: usize) -> Result<()> {
        if self.finished {
            return Err(Error::Ffi {
                operation: "oh video encoder",
                path: self.path.clone(),
                detail: "the stream was already ended".to_owned(),
            });
        }
        let total: usize = parts.iter().map(|part| part.len()).sum();
        if total != wanted {
            return Err(Error::Ffi {
                operation: "oh video encoder",
                path: self.path.clone(),
                detail: format!(
                    "the picture is {} bytes, not the {} its layout is at {}x{}",
                    total, wanted, self.width, self.height
                ),
            });
        }
        let pts_us = self.pts_of(self.fed);
        let attr = oh::input_attr(pts_us, oh::ffi::buffer_flags::NONE);
        self.pace_tail()?;
        self.push(parts, &attr)?;
        self.fed += 1;
        self.drain(false, false)
    }

    /// Ends the stream and waits for every packet the codec still holds.
    pub(crate) fn finish(&mut self) -> Result<()> {
        if self.finished {
            return Ok(());
        }
        let started = std::time::Instant::now();
        loop {
            match self.codec.notify_end(WAIT_US) {
                Ok(()) => break,
                Err(oh::Error::TryAgain) => {
                    self.drain(false, true)?;
                    if started.elapsed() >= PATIENCE {
                        return Err(Error::Stalled {
                            operation: "oh video encoder",
                            path: self.path.clone(),
                            detail: format!(
                                "the encoder took no end-of-stream buffer for {} seconds",
                                PATIENCE.as_secs()
                            ),
                            hardware: true,
                        });
                    }
                    std::thread::sleep(WAIT);
                }
                Err(error) => return Err(self.fail(format!("eos: {error}"))),
            }
        }
        self.drain(true, true)?;
        self.finished = true;
        let _ = self.codec.stop();
        Ok(())
    }

    /// Hands out the packets that are ready, in order: bytes, the frame
    /// they came from, and whether they are a keyframe. The parameter
    /// sets ride ahead of the first packet's bytes, where the MP4 muxer
    /// builds its header from them.
    pub(crate) fn take_packets(&mut self, out: &mut Vec<(Vec<u8>, i64, bool)>) {
        let dropped = self.packets.take(out);
        if dropped > 0 {
            log::warn!("oh encoder: dropped {dropped} packet(s) with non-increasing PTS");
        }
    }

    /// Whether the end of the stream was pushed and every packet it held
    /// has been read: the muxer's sign that the file is complete.
    pub(crate) fn finished(&self) -> bool {
        self.finished && self.packets.is_empty()
    }

    /// The parameter sets, where the stream's format carried them: the
    /// first packet written to the file rides behind them.
    #[allow(dead_code)]
    pub(crate) fn codec_config(&self) -> Option<&[u8]> {
        self.packets.codec_config()
    }

    /// The name this encoder answers to.
    pub(crate) fn name(&self) -> &'static str {
        self.name
    }

    /// The standard this instance encodes.
    pub(crate) fn mime(&self) -> oh::Mime {
        self.mime
    }

    /// The picture size packets are encoded at.
    pub(crate) fn size(&self) -> (u32, u32) {
        (self.width, self.height)
    }

    /// Frame `frame`'s presentation time, in microseconds from the start.
    fn pts_of(&self, frame: u64) -> i64 {
        let (num, den) = (i64::from(self.rate.0), i64::from(self.rate.1.max(1)));
        (frame as i64 * 1_000_000 * den / num).max(0)
    }

    /// The frame `pts_us` came from, in the encoder's own time base: the
    /// microsecond stamp converted back to a frame count. A round trip
    /// through microseconds keeps a frame's own count exact for any rate a
    /// container uses (the error stays under half a microsecond).
    pub(crate) fn frame_of(&self, pts_us: i64) -> i64 {
        let (num, den) = (i64::from(self.rate.0), i64::from(self.rate.1.max(1)));
        ((pts_us.max(0) * num + 500_000 * den) / (1_000_000 * den)).max(0)
    }

    /// One push, waiting for a free input buffer no longer than the
    /// patience - its finished packets read out between asks, which is what
    /// frees them.
    fn push(&mut self, parts: &[&[u8]], attr: &oh::ffi::OH_AVCodecBufferAttr) -> Result<()> {
        let started = std::time::Instant::now();
        loop {
            match self.codec.query_input(WAIT_US) {
                Ok(index) => {
                    return self
                        .codec
                        .push_parts(index, parts, attr)
                        .map_err(|error| self.fail(format!("push input: {error}")));
                }
                Err(oh::Error::TryAgain) => {
                    self.read_ready()?;
                    if started.elapsed() >= PATIENCE {
                        return Err(Error::Stalled {
                            operation: "oh video encoder",
                            path: self.path.clone(),
                            detail: format!(
                                "the encoder took no picture for {} seconds",
                                PATIENCE.as_secs()
                            ),
                            hardware: true,
                        });
                    }
                    std::thread::sleep(WAIT);
                }
                Err(error) => {
                    return Err(self.fail(format!("query input: {error}")));
                }
            }
        }
    }

    /// [`Encoder::write_rows`]'s push: the input buffer's own bytes are
    /// filled row by row from the mapped planes, and only that copy is
    /// counted in `copy_ns` - the wait for a free buffer is not.
    ///
    /// 行距按编码器自己的 stride（docs/31）：读回的行是"画面宽"的，
    /// 编码器的槽可能更宽（2704 的画面、2752 的槽），按画面宽紧凑写
    /// 会让每行错位，整幅斜切。填充列写 0，与 GPU 直出的 Y 平面一致。
    fn push_rows(
        &mut self,
        rows: &[PlaneRows<'_>],
        total: usize,
        attr: &oh::ffi::OH_AVCodecBufferAttr,
    ) -> Result<()> {
        let started = std::time::Instant::now();
        loop {
            match self.codec.query_input(WAIT_US) {
                Ok(index) => {
                    let pitch = self.nv12_pitch(index)?;
                    let filled = pitch * self.height as usize * 3 / 2;
                    if filled < total {
                        return Err(self.fail(format!(
                            "the NV12 slot wants {pitch} bytes a row, {filled} a picture, \
                             less than the {total} the rows hold"
                        )));
                    }
                    let copy_started = std::time::Instant::now();
                    // 诊断（docs/40）：填完之后、交回编码器之前，对槽里的
                    // 可见像素取摘要——这是编码器真正要读的那一帧。
                    let hash_on = self.input_hash;
                    let hash_width = self.width as usize;
                    let hash_height = self.height as usize;
                    let mut digest: Option<(u32, u32)> = None;
                    let mut fill = |dst: &mut [u8]| {
                        let mut plane_at = 0usize;
                        for plane in rows {
                            let mut row_at = 0usize;
                            for row in 0..plane.rows {
                                let at = plane_at + row * pitch;
                                let from = &plane.bytes[row_at..row_at + plane.row_bytes];
                                dst[at..at + plane.row_bytes].copy_from_slice(from);
                                if plane.row_bytes < pitch {
                                    dst[at + plane.row_bytes..at + pitch].fill(0);
                                }
                                row_at += plane.padded_row;
                            }
                            plane_at += pitch * plane.rows;
                        }
                        if hash_on {
                            digest = Some(Self::nv12_digest(dst, pitch, hash_width, hash_height));
                        }
                    };
                    let pushed = self.codec.push_filled(index, filled, attr, &mut fill);
                    self.copy_ns += copy_started.elapsed().as_nanos() as u64;
                    if let Some((luma, chroma)) = digest {
                        self.input_hashes.push((self.fed, luma, chroma));
                    }
                    return pushed.map_err(|error| self.fail(format!("push input: {error}")));
                }
                Err(oh::Error::TryAgain) => {
                    self.read_ready()?;
                    if started.elapsed() >= PATIENCE {
                        return Err(Error::Stalled {
                            operation: "oh video encoder",
                            path: self.path.clone(),
                            detail: format!(
                                "the encoder took no picture for {} seconds",
                                PATIENCE.as_secs()
                            ),
                            hardware: true,
                        });
                    }
                    std::thread::sleep(WAIT);
                }
                Err(error) => {
                    return Err(self.fail(format!("query input: {error}")));
                }
            }
        }
    }

    /// 编码器 NV12 输入槽的行跨距（字节）：第一次问槽的 native buffer
    /// 几何，之后缓存（docs/31）。槽没有报 stride 时退回画面宽——旧行为。
    fn nv12_pitch(&mut self, index: u32) -> Result<usize> {
        if self.nv12_pitch != 0 {
            return Ok(self.nv12_pitch);
        }
        let native = self
            .codec
            .input_native_buffer(index)
            .map_err(|error| self.fail(format!("native input: {error}")))?;
        let reported = native.config().stride;
        let width = self.width as usize;
        let pitch = if reported > 0 {
            reported as usize
        } else {
            width
        };
        if pitch < width || pitch % 2 != 0 {
            return Err(self.fail(format!(
                "the NV12 input slot reports stride {pitch} for {}x{}",
                self.width, self.height
            )));
        }
        self.nv12_pitch = pitch;
        self.nv12_pitch_slot = index;
        Ok(pitch)
    }

    /// The NV12 input pitch found so far, 0 before the first picture: the
    /// diag prints it next to the summary (docs/31).
    pub(crate) fn nv12_pitch_seen(&self) -> (usize, u32) {
        (self.nv12_pitch, self.nv12_pitch_slot)
    }

    /// Reads what the codec has finished, without waiting; what has yet to
    /// come is left for the next ask.
    fn read_ready(&mut self) -> Result<()> {
        self.output_queries += 1;
        match self.codec.query_output(WAIT_US) {
            Ok(oh::OutputEvent::Buffer(index)) => self.take_output(index).map(|_| ()),
            Ok(oh::OutputEvent::StreamChanged) => self.read_format(),
            Err(oh::Error::TryAgain) => Ok(()),
            Err(error) => Err(self.fail(format!("output: {error}"))),
        }
    }

    /// Reads what the codec has finished. `all_ready` takes every event
    /// already queued; otherwise one event is read, as the row-copy path has
    /// always done. `to_end` waits for EOS within the patience.
    fn drain(&mut self, to_end: bool, all_ready: bool) -> Result<()> {
        let started = std::time::Instant::now();
        if !to_end {
            self.drain_batches += 1;
        }
        loop {
            self.output_queries += 1;
            let timeout_us = if all_ready && !to_end { 0 } else { WAIT_US };
            match self.codec.query_output(timeout_us) {
                Ok(oh::OutputEvent::Buffer(index)) => {
                    let eos = self.take_output(index)?;
                    if to_end && eos {
                        return Ok(());
                    }
                    if !to_end && !all_ready {
                        return Ok(());
                    }
                }
                Ok(oh::OutputEvent::StreamChanged) => {
                    self.read_format()?;
                    if !to_end && !all_ready {
                        return Ok(());
                    }
                }
                Err(oh::Error::TryAgain) => {
                    if !to_end {
                        return Ok(());
                    }
                    if started.elapsed() >= PATIENCE {
                        return Err(Error::Stalled {
                            operation: "oh video encoder",
                            path: self.path.clone(),
                            detail: format!(
                                "the encoder held its last frames for {} seconds",
                                PATIENCE.as_secs()
                            ),
                            hardware: true,
                        });
                    }
                    std::thread::sleep(WAIT);
                    continue;
                }
                Err(error) => return Err(self.fail(format!("output: {error}"))),
            }
        }
    }

    /// Takes one output buffer into the queue, and says whether it was the
    /// end of the stream. Parameter sets - flagged as such, or shaped like
    /// them - are kept for the first packet instead.
    fn take_output(&mut self, index: u32) -> Result<bool> {
        let Some(buffer) = self.codec.output(index) else {
            return Err(self.fail("the output buffer would not come".to_owned()));
        };
        let pts_us = buffer.attr.pts;
        let key = buffer.attr.flags & oh::ffi::buffer_flags::SYNC_FRAME != 0;
        let flagged_config = buffer.is_codec_config();
        let eos = buffer.attr.flags & oh::ffi::buffer_flags::EOS != 0;
        let bytes = buffer.bytes().to_vec();
        drop(buffer);
        if eos {
            log::info!("oh encoder: eos buffer at pts {pts_us}us, {} bytes", bytes.len());
        }
        if bytes.is_empty() {
            // The end of the stream arrives with no bytes.
        } else if flagged_config || buffer_is_config(&bytes, self.mime) {
            self.packets.add_codec_config(bytes);
        } else {
            self.packets.push(bytes, pts_us, key);
            // 尾段节流按"推出去的帧数 - 已吐出的图像包数"衡量队列深度（docs/42）。
            self.out_count += 1;
        }
        Ok(eos)
    }

    /// Reads the stream's format change, whose `codec_config` carries the
    /// parameter sets.
    fn read_format(&mut self) -> Result<()> {
        let Some(description) = self.codec.output_description() else {
            return Err(self.fail("the stream's format would not come".to_owned()));
        };
        if let Some(config) = description.codec_config {
            self.add_codec_config(config);
        }
        Ok(())
    }

    /// Keeps the parameter sets, first ones winning (a codec that hands
    /// them twice hands the same bytes).
    fn add_codec_config(&mut self, bytes: Vec<u8>) {
        self.packets.add_codec_config(bytes);
    }

    fn fail(&self, detail: String) -> Error {
        Error::Ffi {
            operation: "oh video encoder",
            path: self.path.clone(),
            detail,
        }
    }
}

/// Whether `bytes` is parameter sets rather than a picture: every H.264 and
/// HEVC NAL unit the encoders here open with starts with a start code, and
/// the first NAL's type says which kind. SPS is type 7 in H.264; VPS 32 and
/// SPS 33 in HEVC.
fn buffer_is_config(bytes: &[u8], mime: oh::Mime) -> bool {
    match (mime, first_nal_type(bytes, mime)) {
        (oh::Mime::Avc, Some(7)) => true,
        (oh::Mime::Hevc, Some(32 | 33)) => true,
        _ => false,
    }
}

/// The type of the first NAL unit in `bytes`, for `mime`: the header byte's
/// low five bits in H.264, and in HEVC the second byte's low six.
fn first_nal_type(bytes: &[u8], mime: oh::Mime) -> Option<u8> {
    if bytes.len() < 5 {
        return None;
    }
    let header = if bytes.starts_with(&[0, 0, 0, 1]) {
        bytes.get(4)?
    } else if bytes.starts_with(&[0, 0, 1]) {
        bytes.get(3)?
    } else {
        return None;
    };
    Some(match mime {
        oh::Mime::Avc => header & 0x1F,
        // A forbidden bit, then six type bits.
        oh::Mime::Hevc => (header >> 1) & 0x3F,
    })
}

#[cfg(test)]
mod tests {
    use super::drain_due;

    #[test]
    fn output_reads_follow_the_frame_interval() {
        for every in 1..=8 {
            let due: Vec<u64> = (1..=24).filter(|frame| drain_due(*frame, every)).collect();
            assert_eq!(due.len(), (24 / every) as usize);
            assert!(due.iter().all(|frame| frame % every == 0));
        }
        assert!(drain_due(1, 0));
        assert!(drain_due(4, 0));
    }
}
