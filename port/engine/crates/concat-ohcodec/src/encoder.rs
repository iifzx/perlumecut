// SPDX-License-Identifier: AGPL-3.0-or-later

//! The platform's video encoder, in sync-buffer mode.
//!
//! The shape per picture: `query_input` for a free input buffer, write the
//! NV12 picture into it, `push_input`; then `query_output` for an encoded
//! packet, copy it out, and let [`OutputBuffer`] go - which returns the
//! buffer to the encoder. Each query takes a short timeout and answers
//! [`Error::TryAgain`] when the codec has nothing ready, so the caller
//! drives pacing and a wedged codec is a returned error, not a hang.
//!
//! The first output often arrives as a format change carrying the parameter
//! sets (SPS/PPS) under the `codec_config` key: read them with
//! [`VideoEncoder::output_description`] and send them ahead of the first
//! packet - an MP4 muxer builds its header from them.

use core::ffi::c_char;
use std::ffi::CString;
use core::fmt;
use core::ptr::{self, NonNull};

use crate::error::{ErrCode, Error};
use crate::ffi::{self, keys, OH_AVCodec, OH_AVCodecBufferAttr};

/// The video standard an encoder instance makes.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Mime {
    /// H.264 / AVC (`video/avc`).
    Avc,
    /// H.265 / HEVC (`video/hevc`).
    Hevc,
}

impl Mime {
    /// The MIME string the NDK takes.
    pub fn as_str(self) -> &'static str {
        match self {
            Mime::Avc => crate::ffi::mime::VIDEO_AVC,
            Mime::Hevc => crate::ffi::mime::VIDEO_HEVC,
        }
    }
}

impl fmt::Display for Mime {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            Mime::Avc => "h264",
            Mime::Hevc => "hevc",
        })
    }
}

/// How the encoder is steered: a target rate it holds, or the encoder's own
/// variable rate, or a fixed quality.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum BitrateMode {
    /// Constant bitrate: the target is a ceiling, not an average.
    Cbr,
    /// Variable bitrate: the target is a hint, quality the goal.
    Vbr,
    /// Constant quality: the quality setting is the goal and no bitrate is
    /// given - the platform refuses both together (`AV_ERR_INVALID_VAL`).
    Cq,
}

/// What an encoder is configured with, ahead of [`VideoEncoder::configure`].
#[derive(Clone, Debug)]
pub struct VideoConfig {
    /// The standard to encode.
    pub mime: Mime,
    /// Picture size, in pixels.
    pub width: u32,
    /// Picture height, in pixels.
    pub height: u32,
    /// Frames a second, as a hint for rate control.
    pub frame_rate: f64,
    /// Target rate, in bits a second. A hardware encoder is steered by a
    /// bitrate; the caller works out what the quality setting would come to.
    pub bitrate: u32,
    /// How the bitrate is steered. `None` is the encoder's own default,
    /// which is a variable rate.
    pub bitrate_mode: Option<BitrateMode>,
    /// The quality the encoder is asked for in [`BitrateMode::Cq`], on the
    /// platform's own scale - ask [`VideoEncoder::quality_range`] for its
    /// bounds. `None` leaves the codec's default (50).
    pub quality: Option<i32>,
    /// Seconds between keyframes. Two, where nothing else is said.
    pub i_frame_interval: i32,
    /// The profile, where the caller names one. `None` is the encoder's own.
    pub profile: Option<i32>,
    /// The picture layout the input buffers carry, as an `OH_AVPixelFormat`.
    /// NV12 unless the caller says otherwise; a ten-bit stream is written
    /// from `RGBA1010102`, the only ten-bit layout the NDK names (docs/13).
    /// Eight-bit `RGBA` came out of docs/20's push probe taking data, so
    /// it is a second honest input for an encoder, four bytes a pixel.
    pub pixel_format: i32,
}

impl Default for VideoConfig {
    fn default() -> Self {
        Self {
            mime: Mime::Avc,
            width: 0,
            height: 0,
            frame_rate: 30.0,
            bitrate: 0,
            bitrate_mode: None,
            quality: None,
            i_frame_interval: 2,
            profile: None,
            pixel_format: crate::ffi::pixel_format::AV_PIXEL_FORMAT_NV12,
        }
    }
}

/// What the capability query found for a codec on this device.
#[derive(Clone, Debug)]
pub struct HardwareInfo {
    /// The codec's own name, e.g. "OH.Media.Codec.Encoder.AVC.Hardware".
    pub name: String,
    /// The instances this codec may run at once.
    pub instances: i32,
}

/// A referenced `OH_NativeBuffer` that must outlive any Vulkan import.
pub struct OwnedNativeBuffer {
    raw: *mut ffi::OH_NativeBuffer,
}

// The reference-counted OH_NativeBuffer may move to wgpu's resource-drop
// callback; only its owning guard calls Unreference.
unsafe impl Send for OwnedNativeBuffer {}
unsafe impl Sync for OwnedNativeBuffer {}

impl OwnedNativeBuffer {
    fn from_av_buffer(buffer: *mut ffi::OH_AVBuffer) -> Result<Self, Error> {
        if buffer.is_null() {
            return Err(Error::Codec(ErrCode(3)));
        }
        // SAFETY: a live codec-owned AVBuffer; the NDK adds a native-buffer
        // reference which `Drop` releases.
        let raw = unsafe { ffi::OH_AVBuffer_GetNativeBuffer(buffer) };
        if raw.is_null() {
            return Err(Error::Codec(ErrCode(3)));
        }
        Ok(Self { raw })
    }

    /// The native buffer behind this reference.
    pub fn raw(&self) -> *mut ffi::OH_NativeBuffer {
        self.raw
    }

    /// The buffer's own geometry, as the allocator set it: `width`,
    /// `height`, the `NATIVEBUFFER_PIXEL_FMT_*` code and the row stride in
    /// bytes. An NV12 buffer's chroma plane starts at `stride * height`
    /// bytes into its memory.
    pub fn config(&self) -> ffi::OH_NativeBuffer_Config {
        let mut config = ffi::OH_NativeBuffer_Config::default();
        // SAFETY: a live reference of this buffer; the out-struct is plain.
        unsafe {
            ffi::OH_NativeBuffer_GetConfig(self.raw, &mut config);
        }
        config
    }
}

impl Drop for OwnedNativeBuffer {
    fn drop(&mut self) {
        // SAFETY: this reference came from an OHOS native-buffer getter.
        unsafe {
            let _ = ffi::OH_NativeBuffer_Unreference(self.raw);
        }
    }
}

/// The output buffer a query handed back. Its bytes are read with
/// [`OutputBuffer::bytes`]; dropping it returns the buffer to the encoder,
/// and the borrow that made it keeps any other call out until then.
pub struct OutputBuffer<'a> {
    encoder: &'a mut VideoEncoder,
    /// The index the buffer was handed out at.
    pub index: u32,
    /// The buffer's own description: pts in microseconds, size, offset, flags.
    pub attr: OH_AVCodecBufferAttr,
    addr: *mut u8,
}

impl OutputBuffer<'_> {
    /// The encoded bytes. They live no longer than the borrow.
    pub fn bytes(&self) -> &[u8] {
        if self.addr.is_null() || self.attr.size <= 0 {
            return &[];
        }
        let start = self.attr.offset.max(0) as usize;
        // SAFETY: the codec handed this buffer out at `index`; between
        // `GetOutputBuffer` and its return the buffer's bytes are the
        // packet, as the sync-mode contract reads.
        unsafe { core::slice::from_raw_parts(self.addr.add(start), self.attr.size as usize) }
    }

    /// Whether this buffer is codec-specific data rather than a packet:
    /// SPS/PPS ahead of the stream, or alone as its own buffer.
    pub fn is_codec_config(&self) -> bool {
        self.attr.flags & crate::ffi::buffer_flags::CODEC_DATA != 0
    }
}

impl Drop for OutputBuffer<'_> {
    fn drop(&mut self) {
        // The net under the contract: a buffer the caller forgot to return
        // would wedge the encoder, and the borrow makes the explicit path
        // (`drop(out)` before the next call) the normal one anyway.
        // SAFETY: `index` is a live output buffer of this encoder.
        unsafe {
            let _ = ffi::OH_VideoEncoder_FreeOutputBuffer(self.encoder.codec.as_ptr(), self.index);
        }
    }
}

/// The platform's video encoder. One instance, one caller: every call takes
/// `&mut self`, which is the whole of the concurrency contract.
pub struct VideoEncoder {
    codec: NonNull<OH_AVCodec>,
    mime: Mime,
    /// 推一次输入的四段累计，纳秒（docs/30 §三）：取缓冲与容量、写 attr、
    /// 校验 native buffer、把槽交回编码器。push 的固定成本落在哪一段，只有
    /// 拆到这里才看得见——外部纹理路径里它不在合成、也不在编码里。
    push_breakdown_ns: [u64; 4],
    push_count: u64,
}

// SAFETY: the handle is owned, and every entry point takes `&mut self`, so
// only one thread reaches the codec at a time. The NDK hands no callbacks
// in sync mode, so nothing calls back into us from another thread.
unsafe impl Send for VideoEncoder {}

impl VideoEncoder {
    /// Creates an encoder for `mime`, the device's hardware one when it has
    /// it. `None` when the platform has no codec for the standard at all.
    pub fn create(mime: Mime) -> Option<Self> {
        let c_mime = CString::new(mime.as_str()).ok()?;
        // SAFETY: a NUL-terminated string of the documented shape; the
        // returned handle, when not null, is destroyed in `Drop`.
        let codec = unsafe { ffi::OH_VideoEncoder_CreateByMime(c_mime.as_ptr()) };
        NonNull::new(codec).map(|codec| Self {
            codec,
            mime,
            push_breakdown_ns: [0; 4],
            push_count: 0,
        })
    }

    /// Creates the platform's named encoder instance, `name` being one of
    /// the capability list's own (`OMX.hisi.video.encoder.avc`), or `None`
    /// where the platform has no such instance.
    pub fn create_by_name(name: &str) -> Option<Self> {
        let c_name = CString::new(name).ok()?;
        // SAFETY: a NUL-terminated string of the documented shape; the
        // returned handle, when not null, is destroyed in `Drop`.
        let codec = unsafe { ffi::OH_VideoEncoder_CreateByName(c_name.as_ptr()) };
        // The MIME comes from the name's own spelling only for the logs;
        // the codec itself knows which standard it makes.
        let mime = if name.to_ascii_lowercase().contains("hevc") {
            Mime::Hevc
        } else {
            Mime::Avc
        };
        NonNull::new(codec).map(|codec| Self {
            codec,
            mime,
            push_breakdown_ns: [0; 4],
            push_count: 0,
        })
    }

    /// The open-box probe (docs/20): `create → configure → start → stop`,
    /// one line per step with the `OH_AVErrCode` of the step that failed.
    /// `name` asks the instance by its capability-list name rather than the
    /// platform's MIME pick, and `pixel_format` is the input layout to be
    /// asked for - the question docs/19 left open for the ten-bit encoder.
    pub fn probe(
        mime: Mime,
        width: u32,
        height: u32,
        name: Option<&str>,
        pixel_format: i32,
    ) -> String {
        let mut out = String::new();
        match Self::hardware_support(mime, width, height) {
            Some(info) => out.push_str(&format!(
                "hardware_support: {} x{}\n",
                info.name, info.instances
            )),
            None => out.push_str("hardware_support: none\n"),
        }
        let mut codec = match name {
            Some(name) => {
                out.push_str(&format!("create_by_name {name}: "));
                Self::create_by_name(name)
            }
            None => {
                out.push_str("create_by_mime: ");
                Self::create(mime)
            }
        };
        let Some(mut codec) = codec.take() else {
            out.push_str("null\n");
            return out;
        };
        out.push_str("ok\n");
        let config = VideoConfig {
            mime,
            width,
            height,
            frame_rate: 30.0,
            bitrate: 20_000_000,
            bitrate_mode: Some(BitrateMode::Cbr),
            quality: None,
            i_frame_interval: 2,
            profile: match (mime, pixel_format) {
                (Mime::Avc, _) => Some(ffi::avc_profile::BASELINE),
                // A ten-bit layout asks for Main 10; an eight-bit one Main.
                (Mime::Hevc, ffi::pixel_format::AV_PIXEL_FORMAT_RGBA1010102) => {
                    Some(ffi::hevc_profile::MAIN_10)
                }
                (Mime::Hevc, _) => Some(ffi::hevc_profile::MAIN),
            },
            pixel_format,
        };
        match codec.configure(&config) {
            Ok(()) => out.push_str("configure: ok\n"),
            Err(error) => {
                out.push_str(&format!("configure: {error}\n"));
                return out;
            }
        }
        match codec.start() {
            Ok(()) => out.push_str("start: ok\n"),
            Err(error) => {
                out.push_str(&format!("start: {error}\n"));
                return out;
            }
        }
        match codec.stop() {
            Ok(()) => out.push_str("stop: ok\n"),
            Err(error) => out.push_str(&format!("stop: {error}\n")),
        }
        out
    }

    /// Whether the encoder at `mime`, once open, takes a picture of the
    /// layout the capability table listed (docs/20): configure accepts a
    /// pixel format, but the data path may not - Kirin's HEVC encoder
    /// reported `AV_ERR_INPUT_DATA_ERROR` on the ten-bit layout that its
    /// own capability table advertises. Three synthetic pictures go in;
    /// what comes back (packets, or the error code of the step that
    /// refused) is the answer.
    pub fn push_probe(mime: Mime, width: u32, height: u32, pixel_format: i32) -> String {
        let mut out = String::new();
        let mut codec = match Self::create(mime) {
            Some(codec) => codec,
            None => return "create: null\n".to_owned(),
        };
        let config = VideoConfig {
            mime,
            width,
            height,
            frame_rate: 30.0,
            bitrate: 20_000_000,
            bitrate_mode: Some(BitrateMode::Cbr),
            quality: None,
            i_frame_interval: 2,
            profile: match (mime, pixel_format) {
                (Mime::Avc, _) => Some(ffi::avc_profile::BASELINE),
                (Mime::Hevc, ffi::pixel_format::AV_PIXEL_FORMAT_RGBA1010102) => {
                    Some(ffi::hevc_profile::MAIN_10)
                }
                (Mime::Hevc, _) => Some(ffi::hevc_profile::MAIN),
            },
            pixel_format,
        };
        if let Err(error) = codec.configure(&config) {
            return format!("configure: {error}\n");
        }
        out.push_str("configure: ok\n");
        if let Err(error) = codec.start() {
            return out + &format!("start: {error}\n");
        }
        out.push_str("start: ok\n");
        let frame = Self::synthetic_frame(width, height, pixel_format);
        for index in 0..3u32 {
            let mut waited = 0;
            let index_ok = loop {
                match codec.query_input(2_000) {
                    Ok(buffer) => break Some(buffer),
                    Err(Error::TryAgain) if waited < 50 => {
                        waited += 1;
                        std::thread::sleep(std::time::Duration::from_millis(1));
                    }
                    Err(error) => {
                        out.push_str(&format!("push {index}: query input {error}\n"));
                        break None;
                    }
                }
            };
            let Some(buffer) = index_ok else { break };
            let attr = input_attr(i64::from(index) * 33_333, ffi::buffer_flags::NONE);
            match codec.push_input(buffer, &frame, &attr) {
                Ok(()) => out.push_str(&format!("push {index}: ok\n")),
                Err(error) => {
                    out.push_str(&format!("push {index}: {error}\n"));
                    break;
                }
            }
        }
        let _ = codec.notify_end(2_000);
        let started = std::time::Instant::now();
        let mut packets = 0;
        let mut bytes = 0;
        let mut eos = false;
        while !eos && started.elapsed() < std::time::Duration::from_secs(5) {
            match codec.query_output(2_000) {
                Ok(OutputEvent::Buffer(index)) => {
                    if let Some(buffer) = codec.output(index) {
                        eos = buffer.attr.flags & ffi::buffer_flags::EOS != 0;
                        bytes += buffer.bytes().len();
                        packets += 1;
                    }
                }
                Ok(OutputEvent::StreamChanged) => continue,
                Err(Error::TryAgain) => std::thread::sleep(std::time::Duration::from_millis(1)),
                Err(error) => {
                    out.push_str(&format!("output: {error}\n"));
                    break;
                }
            }
        }
        out.push_str(&format!("packets: {packets} bytes: {bytes}\n"));
        let _ = codec.stop();
        out
    }

    /// The input surface, questioned (docs/21 §八.1, answered in docs/22).
    /// For each of the two modes a codec can run in - async/callback first,
    /// sync-buffer second - the encoder is configured with `pixel_format`
    /// and `GetSurface` is asked for the queue, and one buffer is dequeued to
    /// read the `BufferHandle` the platform really allocated: its format
    /// code, stride and size.
    ///
    /// `pixel_format` is a real `OH_AVPixelFormat`, *not* the surface one:
    /// the first run of this probe configured `AV_PIXEL_FORMAT_SURFACE_FORMAT`
    /// the way the decoder side uses it, and the encoder's own log said
    /// "user don't set VideoPixelFormat, use default" - it fell back to RGBA,
    /// `GetSurface` handed out a queue with no consumer, and every request
    /// came back `NATIVE_ERROR_UNKNOWN`. The platform's surface guide
    /// configures NV12 (or another real format) and then calls `GetSurface`;
    /// that is what this probe does now, and the handle says what the queue
    /// turned the request into.
    ///
    /// In sync mode the probe goes one step further: `frames` pictures are
    /// written through the surface and the packets counted, which answers
    /// whether a surface encoder still feeds the query API. Async mode stops
    /// at the handle - its packets would need callbacks, and the layout is
    /// already known by then.
    pub fn surface_probe(
        mime: Mime,
        width: u32,
        height: u32,
        profile: Option<i32>,
        pixel_format: i32,
        format_override: Option<i32>,
        usage: Option<u64>,
        frames: u32,
        sync_only: bool,
        sink: Option<&str>,
    ) -> String {
        let mut out = String::new();
        let modes: &[bool] = if sync_only { &[true] } else { &[false, true] };
        for &sync in modes {
            let mode = if sync { "sync" } else { "async" };
            out.push_str(&format!(
                "[{mime} {width}x{height} {} {mode}{}]\n",
                pixel_format_name(pixel_format),
                usage.map_or(String::new(), |value| format!(" usage {value:#x}")),
            ));
            let Some(mut codec) = Self::create(mime) else {
                out.push_str("  create: null\n");
                continue;
            };
            if !sync {
                match codec.register_noop_callbacks() {
                    Ok(()) => out.push_str("  callback: ok\n"),
                    Err(error) => {
                        out.push_str(&format!("  callback: {error}\n"));
                        continue;
                    }
                }
            }
            let config = VideoConfig {
                mime,
                width,
                height,
                frame_rate: 30.0,
                bitrate: 20_000_000,
                bitrate_mode: Some(BitrateMode::Cbr),
                quality: None,
                i_frame_interval: 2,
                profile,
                pixel_format,
            };
            match codec.configure_mode(&config, sync) {
                Ok(()) => out.push_str("  configure: ok\n"),
                Err(error) => {
                    out.push_str(&format!("  configure: {error}\n"));
                    continue;
                }
            }
            match codec.input_description() {
                Some(desc) => out.push_str(&format!(
                    "  input desc: {}x{} pixel_format={} stride={} slice_height={}\n",
                    desc.width,
                    desc.height,
                    desc.pixel_format.map_or("-".to_owned(), |value| value.to_string()),
                    desc.stride.map_or("-".to_owned(), |value| value.to_string()),
                    desc.slice_height.map_or("-".to_owned(), |value| value.to_string()),
                )),
                None => out.push_str("  input desc: none\n"),
            }
            let surface = match codec.get_surface() {
                Ok(surface) => surface,
                Err(error) => {
                    out.push_str(&format!("  get_surface: {error}\n"));
                    let _ = codec.stop();
                    continue;
                }
            };
            out.push_str("  get_surface: ok\n");
            // The queue arrives unsized (docs/22): give it the picture size
            // and the layout the encoder was configured with, then read both
            // back. A refused setting is the next failure's cause, and the
            // hilog would only say "width 0 height 0".
            let code = surface.set_geometry(width, height);
            let (read_code, got_width, got_height) = surface.geometry();
            out.push_str(&format!(
                "  geometry: set {} · get {} → {got_width}x{got_height}\n",
                code_text(code),
                code_text(read_code)
            ));
            let layout = format_override.map_or(surface_format(pixel_format), |value| value);
            if let Some(value) = usage {
                let code = surface.set_usage(value);
                let (read_code, got) = surface.usage();
                out.push_str(&format!(
                    "  usage: set {value:#x} {} · get {} → {got:#x}\n",
                    code_text(code),
                    code_text(read_code)
                ));
            }
            if let Some(value) = format_override {
                let code = surface.set_format(value);
                let (read_code, got_format) = surface.format();
                out.push_str(&format!(
                    "  format: set {} {} · get {} → {got_format} ({})\n",
                    value,
                    code_text(code),
                    code_text(read_code),
                    ffi::layout_name_for_format(got_format)
                ));
            } else {
                let (read_code, got_format) = surface.format();
                out.push_str(&format!(
                    "  format: queue's own {} → {got_format} ({}) · configure 说 {}\n",
                    code_text(read_code),
                    ffi::layout_name_for_format(got_format),
                    ffi::layout_name_for_format(layout),
                ));
            }
            if let Err(error) = codec.start() {
                out.push_str(&format!("  start: {error}\n"));
                continue;
            }
            let started = std::time::Instant::now();
            let mut frame = match surface.request(SURFACE_PATIENCE) {
                Ok(frame) => frame,
                Err(Error::Timeout) => {
                    out.push_str(&format!(
                        "  request: no buffer in {}s - the codec never pulled\n",
                        SURFACE_PATIENCE.as_secs()
                    ));
                    // The request thread is still blocked on this window;
                    // destroying the codec under it would free the queue it
                    // waits on. The encoder is leaked, deliberately.
                    std::mem::forget(codec);
                    continue;
                }
                Err(error) => {
                    out.push_str(&format!("  request: {}\n", describe_error(error)));
                    let _ = codec.stop();
                    continue;
                }
            };
            let handle = *frame.handle();
            out.push_str(&format!(
                "  request: ok {}ms · fd={} {}x{} stride={} size={} format={} ({}) row={:.2}B/px planes={:.2} usage={:#x} virAddr={}\n",
                started.elapsed().as_millis(),
                handle.fd,
                handle.width,
                handle.height,
                handle.stride,
                handle.size,
                handle.format,
                layout_name(&handle),
                bytes_per_pixel(&handle),
                plane_factor(&handle),
                handle.usage,
                if handle.vir_addr.is_null() { "null" } else { "present" },
            ));
            if sync {
                let mut pushed = 0u32;
                for index in 0..frames {
                    if index > 0 {
                        frame = match surface.request(SURFACE_PATIENCE) {
                            Ok(next) => next,
                            Err(error) => {
                                out.push_str(&format!(
                                    "  request {index}: {}\n",
                                    describe_error(error)
                                ));
                                break;
                            }
                        };
                    }
                    match frame.fill_synthetic(index) {
                        Ok(bytes) => out.push_str(&format!("  fill {index}: {bytes} bytes\n")),
                        Err(error) => {
                            out.push_str(&format!("  fill {index}: {error}\n"));
                            break;
                        }
                    }
                    match frame.flush() {
                        Ok(()) => {
                            out.push_str(&format!("  flush {index}: ok\n"));
                            pushed += 1;
                        }
                        Err(error) => {
                            out.push_str(&format!("  flush {index}: {error}\n"));
                            break;
                        }
                    }
                }
                if pushed > 0 {
                    match codec.notify_eos() {
                        Ok(()) => out.push_str("  eos: ok\n"),
                        Err(error) => out.push_str(&format!("  eos: {error}\n")),
                    }
                    let packets = drain_packets_to(
                        &mut codec,
                        std::time::Duration::from_secs(5),
                        sink,
                    );
                    out.push_str(&packets);
                }
            } else {
                frame.abort();
                out.push_str("  abort: ok\n");
            }
            match codec.stop() {
                Ok(()) => out.push_str("  stop: ok\n"),
                Err(error) => out.push_str(&format!("  stop: {error}\n")),
            }
        }
        out
    }


/// eight-bit RGBA and in packed ten-bit words. The content only has to be
/// valid, not meaningful.
fn synthetic_frame(width: u32, height: u32, pixel_format: i32) -> Vec<u8> {
    let pixels = (width as usize) * (height as usize);
    match pixel_format {
        ffi::pixel_format::AV_PIXEL_FORMAT_NV12 => {
            let mut frame = vec![128u8; pixels * 3 / 2];
            frame[..pixels].fill(128);
            frame
        }
        ffi::pixel_format::AV_PIXEL_FORMAT_RGBA => {
            let mut frame = Vec::with_capacity(pixels * 4);
            for y in 0..height {
                for x in 0..width {
                    let at = (y as usize) * (width as usize) + (x as usize);
                    frame.extend_from_slice(&[(at % 251) as u8, (at % 239) as u8, 128, 255]);
                }
            }
            frame
        }
        _ => {
            let mut frame = Vec::with_capacity(pixels * 4);
            for y in 0..height {
                for x in 0..width {
                    let r = (u32::from(x) * 8) & 0x3FF;
                    let g = (u32::from(y) * 8) & 0x3FF;
                    let word = r | (g << 10) | (512 << 20) | (3 << 30);
                    frame.extend_from_slice(&word.to_le_bytes());
                }
            }
            frame
        }
    }
}

    /// What the platform's hardware offers for `mime` at this size, or
    /// `None` where there is no hardware codec, or where the size is one it
    /// refuses. A cheap, synchronous probe: nothing is opened.
    pub fn hardware_support(mime: Mime, width: u32, height: u32) -> Option<HardwareInfo> {
        let c_mime = CString::new(mime.as_str()).ok()?;
        // SAFETY: strings and ints; the capability is the NDK's own, held
        // for the process's lifetime, not freed by us.
        let capability = unsafe {
            ffi::OH_AVCodec_GetCapabilityByCategory(
                c_mime.as_ptr(),
                true,
                ffi::OH_AVCAPABILITY_CATEGORY_HARDWARE,
            )
        };
        if capability.is_null() {
            return None;
        }
        // SAFETY: a capability pointer just handed back, non-null.
        let supported = unsafe {
            ffi::OH_AVCapability_IsHardware(capability)
                && ffi::OH_AVCapability_IsVideoSizeSupported(
                    capability,
                    width as i32,
                    height as i32,
                )
        };
        if !supported {
            return None;
        }
        // SAFETY: a capability pointer just handed back, non-null.
        let name = unsafe {
            let raw = ffi::OH_AVCapability_GetName(capability);
            if raw.is_null() {
                String::new()
            } else {
                core::ffi::CStr::from_ptr(raw).to_string_lossy().into_owned()
            }
        };
        // SAFETY: as above.
        let instances = unsafe { ffi::OH_AVCapability_GetMaxSupportedInstances(capability) };
        Some(HardwareInfo { name, instances })
    }

    /// Which bitrate modes the platform's hardware encoder offers for
    /// `mime` at this size: `[cbr, vbr, cq]`. `None` where there is no
    /// hardware codec or it refuses the size - the same probe
    /// [`VideoEncoder::hardware_support`] makes, one question further.
    /// 这一问决定"固定质量/固定 QP"能不能走公开 NDK：CQ 是唯一的质量档，
    /// 若它不支持，码控就只能停在 CBR/VBR 两档（docs/41 §六.2 的对照实验）。
    pub fn bitrate_modes(mime: Mime, width: u32, height: u32) -> Option<[bool; 3]> {
        let c_mime = CString::new(mime.as_str()).ok()?;
        // SAFETY: strings and ints; the capability is the NDK's own, held
        // for the process's lifetime, not freed by us.
        let capability = unsafe {
            ffi::OH_AVCodec_GetCapabilityByCategory(
                c_mime.as_ptr(),
                true,
                ffi::OH_AVCAPABILITY_CATEGORY_HARDWARE,
            )
        };
        if capability.is_null() {
            return None;
        }
        // SAFETY: a capability pointer just handed back, non-null.
        let supported = unsafe {
            ffi::OH_AVCapability_IsHardware(capability)
                && ffi::OH_AVCapability_IsVideoSizeSupported(
                    capability,
                    width as i32,
                    height as i32,
                )
        };
        if !supported {
            return None;
        }
        // SAFETY: as above; each question only reads the capability.
        Some(
            [
                ffi::bitrate_mode::CBR,
                ffi::bitrate_mode::VBR,
                ffi::bitrate_mode::CQ,
            ]
            .map(|mode| unsafe {
                ffi::OH_AVCapability_IsEncoderBitrateModeSupported(capability, mode)
            }),
        )
    }

    /// The quality range the platform's hardware encoder takes for `mime` at
    /// this size, as `(min, max)` - the scale [`VideoConfig::quality`] is on.
    /// `None` where there is no hardware codec, it refuses the size, or it
    /// answers no range.
    pub fn quality_range(mime: Mime, width: u32, height: u32) -> Option<(i32, i32)> {
        let c_mime = CString::new(mime.as_str()).ok()?;
        // SAFETY: strings and ints; the capability is the NDK's own, held
        // for the process's lifetime, not freed by us.
        let capability = unsafe {
            ffi::OH_AVCodec_GetCapabilityByCategory(
                c_mime.as_ptr(),
                true,
                ffi::OH_AVCAPABILITY_CATEGORY_HARDWARE,
            )
        };
        if capability.is_null() {
            return None;
        }
        // SAFETY: a capability pointer just handed back, non-null.
        let supported = unsafe {
            ffi::OH_AVCapability_IsHardware(capability)
                && ffi::OH_AVCapability_IsVideoSizeSupported(
                    capability,
                    width as i32,
                    height as i32,
                )
        };
        if !supported {
            return None;
        }
        let mut range = ffi::OH_AVRange::default();
        // SAFETY: the capability is live and the range is ours to write.
        let code = ErrCode(unsafe {
            ffi::OH_AVCapability_GetEncoderQualityRange(capability, &mut range)
        });
        if !code.is_ok() || range.max <= range.min {
            return None;
        }
        Some((range.min, range.max))
    }

    /// Configures the encoder. Every field of `config` is told to the codec
    /// in its own words; what it refuses is the error.
    pub fn configure(&mut self, config: &VideoConfig) -> Result<(), Error> {
        self.configure_mode(config, true)
    }

    /// Configures the encoder, with `sync` choosing the mode the codec runs
    /// in: sync-buffer mode (the query API, what every caller here uses) or
    /// the NDK's async/callback mode. Surface mode is the reason the second
    /// exists (docs/21 §八.1): `OH_VideoEncoder_GetSurface` is documented on
    /// the buffer-queue path, and the platform's own samples run it with
    /// callbacks. A codec with `sync` off answers no `Query*` call at all,
    /// so this is only for probes that do not need packets back.
    pub fn configure_mode(&mut self, config: &VideoConfig, sync: bool) -> Result<(), Error> {
        // SAFETY: a fresh format, destroyed before the return.
        let mut format = Format::new();
        format.set_int(keys::WIDTH, config.width as i32);
        format.set_int(keys::HEIGHT, config.height as i32);
        format.set_int(keys::PIXEL_FORMAT, config.pixel_format);
        format.set_double(keys::FRAME_RATE, config.frame_rate);
        // CQ takes no bitrate: the platform refuses a format carrying both
        // (`AV_ERR_INVALID_VAL`), so the target is left out entirely and
        // only the quality is sent.
        let cq = matches!(config.bitrate_mode, Some(BitrateMode::Cq));
        if config.bitrate > 0 && !cq {
            format.set_long(keys::BITRATE, i64::from(config.bitrate));
        }
        if let Some(mode) = config.bitrate_mode {
            format.set_int(
                keys::BITRATE_MODE,
                match mode {
                    BitrateMode::Cbr => ffi::bitrate_mode::CBR,
                    BitrateMode::Vbr => ffi::bitrate_mode::VBR,
                    BitrateMode::Cq => ffi::bitrate_mode::CQ,
                },
            );
        }
        if cq {
            if let Some(quality) = config.quality {
                // SAFETY: a static the NDK exports; reading a pointer is sound.
                format.set_int_by_symbol(unsafe { ffi::OH_MD_KEY_QUALITY }, quality);
            }
        }
        format.set_int(keys::I_FRAME_INTERVAL, config.i_frame_interval);
        if let Some(profile) = config.profile {
            format.set_int(keys::PROFILE, profile);
        }
        if sync {
            // The buffer-query mode this wrapper drives: without it the query
            // API answers "operation not permitted" (docs/06). The key comes
            // linked, not hard-coded - see the extern block in `ffi`.
            format.set_int_by_symbol(
                // SAFETY: a static the NDK exports; reading a pointer is sound.
                unsafe { ffi::OH_MD_KEY_ENABLE_SYNC_MODE },
                1,
            );
        }
        // SAFETY: a live codec handle and format.
        let code = ErrCode(unsafe {
            ffi::OH_VideoEncoder_Configure(self.codec.as_ptr(), format.as_mut_ptr())
        });
        code.is_ok().then_some(()).ok_or(Error::Codec(code))
    }

    /// Prepares and starts. Input buffers may be asked for after this.
    pub fn start(&mut self) -> Result<(), Error> {
        // SAFETY: a live codec handle.
        let code = ErrCode(unsafe { ffi::OH_VideoEncoder_Prepare(self.codec.as_ptr()) });
        if !code.is_ok() {
            return Err(Error::Codec(code));
        }
        // SAFETY: as above.
        let code = ErrCode(unsafe { ffi::OH_VideoEncoder_Start(self.codec.as_ptr()) });
        code.is_ok().then_some(()).ok_or(Error::Codec(code))
    }

    /// The codec handle, for the surfaces and callback registrations the
    /// NDK hands out through it. The pointer is the codec's own and lives
    /// exactly as long as this value.
    pub fn raw(&self) -> *mut ffi::OH_AVCodec {
        self.codec.as_ptr()
    }

    /// Registers a callback set that does nothing beyond keeping async mode
    /// legal: errors and stream changes are dropped, and every output buffer
    /// is freed unread so the encoder never stalls waiting for the reader.
    /// Surface mode's first question - what layout the queue wants - needs
    /// no packets, so this is only the price of asking it in async mode
    /// (docs/21 §八.1).
    pub fn register_noop_callbacks(&mut self) -> Result<(), Error> {
        let callback = ffi::OH_AVCodecCallback {
            on_error: Some(noop_error),
            on_stream_changed: Some(noop_stream_changed),
            on_need_input_buffer: None,
            on_new_output_buffer: Some(noop_new_output),
        };
        let code = ErrCode(unsafe {
            ffi::OH_VideoEncoder_RegisterCallback(
                self.codec.as_ptr(),
                callback,
                core::ptr::null_mut(),
            )
        });
        code.is_ok().then_some(()).ok_or(Error::Codec(code))
    }

    /// The encoder's own description of its input port, as the platform
    /// reports it after `Configure` (docs/21 §八.1): width, height, the
    /// pixel format it settled on, and the stride it expects. For a surface
    /// configuration the format is the surface one; the interesting number
    /// is what the queue does with it, which `get_surface` answers.
    pub fn input_description(&mut self) -> Option<InputDescription> {
        // SAFETY: a live codec handle; the format is ours to destroy.
        let raw = unsafe { ffi::OH_VideoEncoder_GetInputDescription(self.codec.as_ptr()) };
        if raw.is_null() {
            return None;
        }
        let format = Format { raw };
        Some(InputDescription {
            width: format.int(keys::WIDTH).unwrap_or(0),
            height: format.int(keys::HEIGHT).unwrap_or(0),
            pixel_format: format.int(keys::PIXEL_FORMAT),
            stride: format.int(keys::VIDEO_STRIDE),
            slice_height: format.int(keys::VIDEO_SLICE_HEIGHT),
        })
    }

    /// The input surface, for an encoder configured with
    /// `AV_PIXEL_FORMAT_SURFACE_FORMAT` and not yet started. The queue
    /// belongs to the codec: the surface must be gone before the encoder is
    /// destroyed, which is why it carries no borrow of its own.
    pub fn get_surface(&mut self) -> Result<InputSurface, Error> {
        let mut window: *mut ffi::OHNativeWindow = core::ptr::null_mut();
        // SAFETY: a live codec handle and a valid out-pointer.
        let code = ErrCode(unsafe {
            ffi::OH_VideoEncoder_GetSurface(self.codec.as_ptr(), &mut window)
        });
        if !code.is_ok() {
            return Err(Error::Codec(code));
        }
        if window.is_null() {
            return Err(Error::Codec(ErrCode(3)));
        }
        Ok(InputSurface { raw: window })
    }

    /// Tells a surface-mode encoder that the pictures end. Unlike
    /// [`VideoEncoder::notify_end`], which stages an empty input buffer, a
    /// codec reading from a queue has no input buffer to stage: this call is
    /// the only way to say the stream is over.
    pub fn notify_eos(&mut self) -> Result<(), Error> {
        // SAFETY: a live codec handle.
        let code = ErrCode(unsafe { ffi::OH_VideoEncoder_NotifyEndOfStream(self.codec.as_ptr()) });
        code.is_ok().then_some(()).ok_or(Error::Codec(code))
    }

    /// The index of a free input buffer, or [`Error::TryAgain`] once
    /// `timeout_us` has gone by. Zero asks and answers at once.
    pub fn query_input(&mut self, timeout_us: i64) -> Result<u32, Error> {
        let mut index = 0u32;
        // SAFETY: a live codec handle and a valid out-pointer.
        let code = ErrCode(unsafe {
            ffi::OH_VideoEncoder_QueryInputBuffer(self.codec.as_ptr(), &mut index, timeout_us)
        });
        if code.is_ok() {
            Ok(index)
        } else {
            Err(Error::from(code))
        }
    }

    /// Writes `data` into the input buffer `index` as the picture of `pts`
    /// microseconds, with `flags` (the end of the stream is an empty buffer
    /// with the EOS flag), and hands it to the encoder. The buffer's room
    /// bounds `data`.
    pub fn push_input(
        &mut self,
        index: u32,
        data: &[u8],
        attr: &OH_AVCodecBufferAttr,
    ) -> Result<(), Error> {
        self.push_parts(index, &[data], attr)
    }

    /// Writes `parts` one after another into the input buffer `index` as
    /// one picture - the luma and the chroma as two slices, so a tight
    /// YUV picture goes in without first being joined into one Vec
    /// (docs/21). The buffer's room bounds their total.
    pub fn push_parts(
        &mut self,
        index: u32,
        parts: &[&[u8]],
        attr: &OH_AVCodecBufferAttr,
    ) -> Result<(), Error> {
        // SAFETY: a live codec handle; the buffer is the codec's own until
        // pushed back.
        let buffer = unsafe { ffi::OH_VideoEncoder_GetInputBuffer(self.codec.as_ptr(), index) };
        if buffer.is_null() {
            return Err(Error::Codec(ErrCode(3)));
        }
        // SAFETY: the buffer is live until `PushInputBuffer`, and its first
        // `capacity` bytes are writable.
        let capacity = unsafe { ffi::OH_AVBuffer_GetCapacity(buffer) };
        let total: usize = parts.iter().map(|part| part.len()).sum();
        if capacity < 0 || total > capacity as usize {
            return Err(Error::Codec(ErrCode(3)));
        }
        // SAFETY: as above; each part is a caller slice of its own length,
        // and the parts are laid end to end inside the buffer's capacity.
        let addr = unsafe { ffi::OH_AVBuffer_GetAddr(buffer) };
        let mut at = 0usize;
        for part in parts {
            unsafe {
                ptr::copy_nonoverlapping(part.as_ptr(), addr.add(at), part.len());
            }
            at += part.len();
        }
        let attr = OH_AVCodecBufferAttr {
            pts: attr.pts,
            size: total as i32,
            offset: 0,
            flags: attr.flags,
        };
        // SAFETY: a live buffer and a plain struct pointer.
        let code = ErrCode(unsafe { ffi::OH_AVBuffer_SetBufferAttr(buffer, &attr) });
        if !code.is_ok() {
            return Err(Error::Codec(code));
        }
        // SAFETY: a live codec handle.
        let code = ErrCode(unsafe { ffi::OH_VideoEncoder_PushInputBuffer(self.codec.as_ptr(), index) });
        code.is_ok().then_some(()).ok_or(Error::Codec(code))
    }

    /// Writes one picture of `total` bytes into the input buffer `index`,
    /// with `fill` handed the buffer's own bytes to write: a readback that
    /// is already in rows goes straight into the codec's buffer instead of
    /// being gathered into a `Vec` of its own first (docs/23 §八.2), and is
    /// handed to the encoder. The buffer's room bounds `total`.
    pub fn push_filled(
        &mut self,
        index: u32,
        total: usize,
        attr: &OH_AVCodecBufferAttr,
        fill: &mut dyn FnMut(&mut [u8]),
    ) -> Result<(), Error> {
        // SAFETY: a live codec handle; the buffer is the codec's own until
        // pushed back.
        let buffer = unsafe { ffi::OH_VideoEncoder_GetInputBuffer(self.codec.as_ptr(), index) };
        if buffer.is_null() {
            return Err(Error::Codec(ErrCode(3)));
        }
        // SAFETY: the buffer is live until `PushInputBuffer`, and its first
        // `capacity` bytes are writable.
        let capacity = unsafe { ffi::OH_AVBuffer_GetCapacity(buffer) };
        if capacity < 0 || total > capacity as usize {
            return Err(Error::Codec(ErrCode(3)));
        }
        // SAFETY: as above; `total` is within the buffer's capacity.
        let addr = unsafe { ffi::OH_AVBuffer_GetAddr(buffer) };
        let dst = unsafe { std::slice::from_raw_parts_mut(addr, total) };
        fill(dst);
        let attr = OH_AVCodecBufferAttr {
            pts: attr.pts,
            size: total as i32,
            offset: 0,
            flags: attr.flags,
        };
        // SAFETY: a live buffer and a plain struct pointer.
        let code = ErrCode(unsafe { ffi::OH_AVBuffer_SetBufferAttr(buffer, &attr) });
        if !code.is_ok() {
            return Err(Error::Codec(code));
        }
        // SAFETY: a live codec handle.
        let code = ErrCode(unsafe { ffi::OH_VideoEncoder_PushInputBuffer(self.codec.as_ptr(), index) });
        code.is_ok().then_some(()).ok_or(Error::Codec(code))
    }

    /// The `OH_NativeBuffer` behind input buffer `index`. The returned guard
    /// holds the reference the NDK requires until the imported image is gone.
    pub fn input_native_buffer(&mut self, index: u32) -> Result<OwnedNativeBuffer, Error> {
        // SAFETY: a live codec handle and an index returned by `query_input`.
        let buffer = unsafe { ffi::OH_VideoEncoder_GetInputBuffer(self.codec.as_ptr(), index) };
        OwnedNativeBuffer::from_av_buffer(buffer)
    }

    /// The CPU address of input buffer `index`'s bytes. For an external
    /// native-buffer input this is the memory the GPU drew into, so a
    /// caller can read back what the encoder is about to consume.
    pub fn input_address(&mut self, index: u32) -> Result<*mut u8, Error> {
        // SAFETY: a live codec handle and an index returned by `query_input`.
        let buffer = unsafe { ffi::OH_VideoEncoder_GetInputBuffer(self.codec.as_ptr(), index) };
        if buffer.is_null() {
            return Err(Error::Codec(ErrCode(3)));
        }
        // SAFETY: the buffer is live until it is pushed back.
        let addr = unsafe { ffi::OH_AVBuffer_GetAddr(buffer) };
        if addr.is_null() {
            return Err(Error::Codec(ErrCode(3)));
        }
        Ok(addr)
    }

    /// The capacity of a free input buffer, in bytes.
    pub fn input_capacity(&mut self, index: u32) -> Result<usize, Error> {
        // SAFETY: a live codec handle and an index returned by `query_input`.
        let buffer = unsafe { ffi::OH_VideoEncoder_GetInputBuffer(self.codec.as_ptr(), index) };
        if buffer.is_null() {
            return Err(Error::Codec(ErrCode(3)));
        }
        // SAFETY: the buffer is live until it is pushed back.
        let capacity = unsafe { ffi::OH_AVBuffer_GetCapacity(buffer) };
        if capacity < 0 {
            return Err(Error::Codec(ErrCode(capacity)));
        }
        Ok(capacity as usize)
    }

    /// Hands an imported native-buffer image to the encoder without copying
    /// its pixels. The native-buffer reference must stay alive until the
    /// codec has finished with the pushed input.
    pub fn push_native_buffer(
        &mut self,
        index: u32,
        native: *mut ffi::OH_NativeBuffer,
        size: usize,
        attr: &OH_AVCodecBufferAttr,
    ) -> Result<(), Error> {
        // 四段各记一笔（docs/30 §三）：固定成本到底在取缓冲、写 attr、校验
        // native buffer，还是在把槽交回编码器那一下。
        let segment = std::time::Instant::now();
        // SAFETY: a live codec handle and an index returned by `query_input`.
        let buffer = unsafe { ffi::OH_VideoEncoder_GetInputBuffer(self.codec.as_ptr(), index) };
        if buffer.is_null() {
            return Err(Error::Codec(ErrCode(3)));
        }
        // SAFETY: the buffer is live until `PushInputBuffer`.
        let capacity = unsafe { ffi::OH_AVBuffer_GetCapacity(buffer) };
        if capacity < 0 || size > capacity as usize {
            return Err(Error::Codec(ErrCode(3)));
        }
        self.push_breakdown_ns[0] += segment.elapsed().as_nanos() as u64;
        let segment = std::time::Instant::now();
        let attr = OH_AVCodecBufferAttr {
            pts: attr.pts,
            size: size as i32,
            offset: 0,
            flags: attr.flags,
        };
        // SAFETY: a live buffer and a plain struct pointer.
        let code = ErrCode(unsafe { ffi::OH_AVBuffer_SetBufferAttr(buffer, &attr) });
        if !code.is_ok() {
            return Err(Error::Codec(code));
        }
        self.push_breakdown_ns[1] += segment.elapsed().as_nanos() as u64;
        let segment = std::time::Instant::now();
        // SAFETY: the buffer describes `native`, which the caller keeps alive
        // across the codec's use of this input.
        let attached = unsafe { ffi::OH_AVBuffer_GetNativeBuffer(buffer) };
        let matches = !attached.is_null() && attached == native;
        if !attached.is_null() {
            // SAFETY: the getter above added this temporary reference.
            unsafe {
                let _ = ffi::OH_NativeBuffer_Unreference(attached);
            }
        }
        if !matches {
            return Err(Error::Codec(ErrCode(3)));
        }
        self.push_breakdown_ns[2] += segment.elapsed().as_nanos() as u64;
        let segment = std::time::Instant::now();
        // SAFETY: a live codec handle.
        let code = ErrCode(unsafe { ffi::OH_VideoEncoder_PushInputBuffer(self.codec.as_ptr(), index) });
        if !code.is_ok() {
            return Err(Error::Codec(code));
        }
        self.push_breakdown_ns[3] += segment.elapsed().as_nanos() as u64;
        self.push_count += 1;
        Ok(())
    }

    /// 推输入的四段累计与次数，纳秒：`[取缓冲+容量, 写 attr, 校验 native,
    /// 交回编码器]`。见 [`VideoEncoder::push_native_buffer`]。
    pub fn push_breakdown_ns(&self) -> ([u64; 4], u64) {
        (self.push_breakdown_ns, self.push_count)
    }

    /// Tells the encoder the input stream ends, in buffer mode by pushing an
    /// empty buffer with the EOS flag on a free input buffer.
    pub fn notify_end(&mut self, timeout_us: i64) -> Result<(), Error> {
        let index = self.query_input(timeout_us)?;
        self.push_input(
            index,
            &[],
            &OH_AVCodecBufferAttr {
                pts: 0,
                size: 0,
                offset: 0,
                flags: crate::ffi::buffer_flags::EOS,
            },
        )
    }

    /// What an output query came to: a buffer to read, or the stream's
    /// format having changed (read [`VideoEncoder::output_description`],
    /// then ask again).
    pub fn query_output(&mut self, timeout_us: i64) -> Result<OutputEvent, Error> {
        let mut index = 0u32;
        // SAFETY: a live codec handle and a valid out-pointer.
        let code = ErrCode(unsafe {
            ffi::OH_VideoEncoder_QueryOutputBuffer(self.codec.as_ptr(), &mut index, timeout_us)
        });
        if code.is_ok() {
            Ok(OutputEvent::Buffer(index))
        } else if code.is_stream_changed() {
            Ok(OutputEvent::StreamChanged)
        } else {
            Err(Error::from(code))
        }
    }

    /// The output buffer for `index`, its bytes read via
    /// [`OutputBuffer::bytes`]. Dropping it returns the buffer to the
    /// encoder.
    pub fn output(&mut self, index: u32) -> Option<OutputBuffer<'_>> {
        // SAFETY: a live codec handle; the buffer is live until freed.
        let buffer = unsafe { ffi::OH_VideoEncoder_GetOutputBuffer(self.codec.as_ptr(), index) };
        if buffer.is_null() {
            return None;
        }
        let mut attr = OH_AVCodecBufferAttr::default();
        // SAFETY: a live buffer and a valid out-struct.
        let code = ErrCode(unsafe { ffi::OH_AVBuffer_GetBufferAttr(buffer, &mut attr) });
        if !code.is_ok() {
            return None;
        }
        // SAFETY: the buffer is live until freed; its addr is valid across
        // the borrow that `OutputBuffer` holds.
        let addr = unsafe { ffi::OH_AVBuffer_GetAddr(buffer) };
        Some(OutputBuffer {
            encoder: self,
            index,
            attr,
            addr,
        })
    }

    /// The stream's description, read on [`OutputEvent::StreamChanged`]: the
    /// parameter sets, under `codec_config`, live here.
    pub fn output_description(&mut self) -> Option<OutputDescription> {
        // SAFETY: a live codec handle; the format is ours to destroy.
        let raw = unsafe { ffi::OH_VideoEncoder_GetOutputDescription(self.codec.as_ptr()) };
        if raw.is_null() {
            return None;
        }
        let format = Format { raw };
        Some(OutputDescription {
            codec_config: format.buffer(keys::CODEC_CONFIG),
            profile: format.int(keys::PROFILE),
            width: format.int(keys::WIDTH),
            height: format.int(keys::HEIGHT),
        })
    }

    /// Stops the codec. Buffers outstanding are invalidated; call this only
    /// once every output buffer has been returned.
    pub fn stop(&mut self) -> Result<(), Error> {
        // SAFETY: a live codec handle.
        let code = ErrCode(unsafe { ffi::OH_VideoEncoder_Stop(self.codec.as_ptr()) });
        code.is_ok().then_some(()).ok_or(Error::Codec(code))
    }

    /// The standard this instance encodes.
    pub fn mime(&self) -> Mime {
        self.mime
    }
}

impl Drop for VideoEncoder {
    fn drop(&mut self) {
        // SAFETY: our own handle, released once; `Destroy` stops and frees
        // whatever the codec still holds.
        unsafe {
            ffi::OH_VideoEncoder_Destroy(self.codec.as_ptr());
        }
    }
}

impl fmt::Debug for VideoEncoder {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("VideoEncoder").field("mime", &self.mime).finish()
    }
}

/// What an output query came to; see [`VideoEncoder::query_output`].
#[derive(Debug, PartialEq, Eq)]
pub enum OutputEvent {
    /// An output buffer is ready at this index.
    Buffer(u32),
    /// The stream's format changed; read the description and ask again.
    StreamChanged,
}

/// What [`VideoEncoder::output_description`] read.
#[derive(Debug, Default)]
pub struct OutputDescription {
    /// The parameter sets (SPS/PPS, Annex B), when the stream's format
    /// carried them.
    pub codec_config: Option<Vec<u8>>,
    /// The profile the stream is encoded with, where the codec names it: for
    /// HEVC, 1 is Main and 2 Main 10.
    pub profile: Option<i32>,
    /// The stream's width, where the format names it.
    pub width: Option<i32>,
    /// The stream's height, where the format names it.
    pub height: Option<i32>,
}

/// The encoder's own description of its input port; see
/// [`VideoEncoder::input_description`].
#[derive(Clone, Copy, Debug, Default)]
pub struct InputDescription {
    /// The width the port takes.
    pub width: i32,
    /// The height the port takes.
    pub height: i32,
    /// The `OH_AVPixelFormat` the codec settled on.
    pub pixel_format: Option<i32>,
    /// The row stride it expects, in bytes, where it says.
    pub stride: Option<i32>,
    /// The plane stride it expects, where it says.
    pub slice_height: Option<i32>,
}

/// An `OH_AVFormat` alive as long as this value.
pub(crate) struct Format {
    raw: *mut ffi::OH_AVFormat,
}

impl Format {
    /// A fresh, empty format.
    pub(crate) fn new() -> Self {
        // SAFETY: the NDK hands a fresh handle, or null out of memory.
        let raw = unsafe { ffi::OH_AVFormat_Create() };
        assert!(!raw.is_null(), "out of memory creating an OH_AVFormat");
        Self { raw }
    }

    /// Wraps a format the NDK handed out (an `OH_AVFormat *` the codec
    /// owns until this value drops).
    pub(crate) fn from_raw(raw: *mut ffi::OH_AVFormat) -> Self {
        Self { raw }
    }

    pub(crate) fn as_mut_ptr(&mut self) -> *mut ffi::OH_AVFormat {
        self.raw
    }

    pub(crate) fn set_int(&mut self, key: &str, value: i32) {
        let Ok(key) = CString::new(key) else { return };
        // SAFETY: NUL-terminated strings and a live format.
        unsafe {
            ffi::OH_AVFormat_SetIntValue(self.raw, key.as_ptr(), value);
        }
    }

    pub(crate) fn set_long(&mut self, key: &str, value: i64) {
        let Ok(key) = CString::new(key) else { return };
        // SAFETY: as above.
        unsafe {
            ffi::OH_AVFormat_SetLongValue(self.raw, key.as_ptr(), value);
        }
    }

    pub(crate) fn set_double(&mut self, key: &str, value: f64) {
        let Ok(key) = CString::new(key) else { return };
        // SAFETY: as above.
        unsafe {
            ffi::OH_AVFormat_SetDoubleValue(self.raw, key.as_ptr(), value);
        }
    }

    /// Sets an int under an NDK-owned key symbol (its string lives in the
    /// device's own library).
    pub(crate) fn set_int_by_symbol(&mut self, key: *const c_char, value: i32) {
        if key.is_null() {
            return;
        }
        // SAFETY: the key is the NDK's own NUL-terminated constant, and the
        // format is live.
        unsafe {
            ffi::OH_AVFormat_SetIntValue(self.raw, key, value);
        }
    }

    /// The byte buffer a key holds, copied out.
    pub(crate) fn buffer(&self, key: &str) -> Option<Vec<u8>> {
        let Ok(key) = CString::new(key) else { return None };
        let mut addr = ptr::null_mut();
        let mut size = 0usize;
        // SAFETY: NUL-terminated key, live format, valid out-pointers.
        let found = unsafe { ffi::OH_AVFormat_GetBuffer(self.raw, key.as_ptr(), &mut addr, &mut size) };
        if !found || addr.is_null() || size == 0 {
            return None;
        }
        // SAFETY: the format owns `size` bytes at `addr` for the duration of
        // the call.
        Some(unsafe { core::slice::from_raw_parts(addr, size) }.to_vec())
    }

    /// The int value a key holds.
    pub(crate) fn int(&self, key: &str) -> Option<i32> {
        let Ok(key) = CString::new(key) else { return None };
        let mut out = 0i32;
        // SAFETY: NUL-terminated key, live format, valid out-pointer.
        let found = unsafe { ffi::OH_AVFormat_GetIntValue(self.raw, key.as_ptr(), &mut out) };
        found.then_some(out)
    }
}

impl Drop for Format {
    fn drop(&mut self) {
        // SAFETY: our own handle, released once.
        unsafe { ffi::OH_AVFormat_Destroy(self.raw) };
    }
}

/// The buffer attributes a caller stages an input picture with.
pub fn input_attr(pts_us: i64, flags: u32) -> OH_AVCodecBufferAttr {
    OH_AVCodecBufferAttr {
        pts: pts_us,
        size: 0,
        offset: 0,
        flags,
    }
}

// ---------------------------------------------------------------------------
// Surface mode (docs/21 §八.1): the queue, the buffers, and what they hold
// ---------------------------------------------------------------------------

/// How long a surface request may block before the probe gives up on it.
const SURFACE_PATIENCE: std::time::Duration = std::time::Duration::from_secs(5);

extern "C" fn noop_error(
    _codec: *mut ffi::OH_AVCodec,
    _error_code: i32,
    _user_data: *mut core::ffi::c_void,
) {
}

extern "C" fn noop_stream_changed(
    _codec: *mut ffi::OH_AVCodec,
    _format: *mut ffi::OH_AVFormat,
    _user_data: *mut core::ffi::c_void,
) {
}

extern "C" fn noop_new_output(
    codec: *mut ffi::OH_AVCodec,
    index: u32,
    _buffer: *mut ffi::OH_AVBuffer,
    _user_data: *mut core::ffi::c_void,
) {
    // SAFETY: the callback contract hands out a live codec and a live buffer
    // index; the buffer is freed unread, which is all the no-op needs.
    unsafe {
        let buffer = ffi::OH_VideoEncoder_GetOutputBuffer(codec, index);
        if !buffer.is_null() {
            let _ = ffi::OH_VideoEncoder_FreeOutputBuffer(codec, index);
        }
    }
}

/// The packets a sync-mode codec still holds, after the end of the stream.
/// Counted, not kept: the surface probe only needs to know whether the
/// pictures made it through the queue at all.
fn drain_packets(codec: &mut VideoEncoder, patience: std::time::Duration) -> String {
    drain_packets_to(codec, patience, None)
}

/// As [`drain_packets`], and when `sink` names a path the stream is written
/// there too: the parameter sets from the stream-changed event first (they
/// are Annex B already), then every packet in order. That file is the
/// `.h265` a desktop ffprobe reads, which is how a surface encode's real
/// profile and bit depth get checked rather than assumed (docs/22).
fn drain_packets_to(
    codec: &mut VideoEncoder,
    patience: std::time::Duration,
    sink: Option<&str>,
) -> String {
    let started = std::time::Instant::now();
    let mut packets = 0u32;
    let mut bytes = 0u64;
    let mut profile = None;
    let mut config: Option<Vec<u8>> = None;
    let mut body: Vec<u8> = Vec::new();
    let mut eos = false;
    while !eos && started.elapsed() < patience {
        match codec.query_output(2_000) {
            Ok(OutputEvent::Buffer(index)) => {
                if let Some(buffer) = codec.output(index) {
                    eos = buffer.attr.flags & ffi::buffer_flags::EOS != 0;
                    let data = buffer.bytes();
                    bytes += data.len() as u64;
                    packets += 1;
                    if sink.is_some() {
                        body.extend_from_slice(data);
                    }
                }
            }
            Ok(OutputEvent::StreamChanged) => {
                if let Some(description) = codec.output_description() {
                    profile = description.profile.or(profile);
                    if description.codec_config.is_some() {
                        config = description.codec_config;
                    }
                }
            }
            Err(Error::TryAgain) => std::thread::sleep(std::time::Duration::from_millis(2)),
            Err(error) => return format!("  output: {error}\n"),
        }
    }
    let mut line = format!(
        "  packets: {packets} · bytes: {bytes} · eos {eos} · profile {}\n",
        profile.map_or("-".to_owned(), |value| value.to_string())
    );
    if let Some(path) = sink {
        let mut all = Vec::new();
        if let Some(config) = config {
            all.extend_from_slice(&config);
        }
        all.extend_from_slice(&body);
        let head = all.get(..4.min(all.len())).unwrap_or(&[]);
        match std::fs::write(path, &all) {
            Ok(()) => line.push_str(&format!(
                "  sink: {path} · {} bytes · head 0x{:02X}{:02X}{:02X}{:02X}\n",
                all.len(),
                head.first().copied().unwrap_or(0),
                head.get(1).copied().unwrap_or(0),
                head.get(2).copied().unwrap_or(0),
                head.get(3).copied().unwrap_or(0),
            )),
            Err(error) => line.push_str(&format!("  sink: {path} · write failed: {error}\n")),
        }
    }
    line
}

/// A codec's input surface: the buffer queue a surface-mode encoder pulls
/// its pictures from. The queue belongs to the codec, so this carries no
/// borrow of it - the caller must let the surface go before the encoder is
/// destroyed.
pub struct InputSurface {
    raw: *mut ffi::OHNativeWindow,
}

impl InputSurface {
    /// The window pointer, for a caller that has to keep it in another
    /// structure.
    pub fn raw(&self) -> *mut ffi::OHNativeWindow {
        self.raw
    }

    /// Tells the queue how big its buffers are. A codec's input surface
    /// arrives with no geometry: without this its allocator is asked for a
    /// 0x0 buffer, `CheckBufferConfig` refuses, and every request comes back
    /// `NATIVE_ERROR_UNKNOWN` (docs/22, hilog's own words). The call is
    /// idempotent as far as this build can tell.
    pub fn set_geometry(&self, width: u32, height: u32) -> i32 {
        // SAFETY: a live window; the variadic arguments match the opcode's
        // documented pair of int32_t.
        unsafe {
            ffi::OH_NativeWindow_NativeWindowHandleOpt(
                self.raw,
                ffi::window_op::SET_BUFFER_GEOMETRY,
                width as i32,
                height as i32,
            )
        }
    }

    /// Reads the queue's geometry back, as `(code, width, height)`. The
    /// header puts the height pointer first; this wrapper puts the pair back
    /// in the order a report line wants.
    pub fn geometry(&self) -> (i32, i32, i32) {
        let mut height = 0i32;
        let mut width = 0i32;
        // SAFETY: as above, with two out-pointers.
        let code = unsafe {
            ffi::OH_NativeWindow_NativeWindowHandleOpt(
                self.raw,
                ffi::window_op::GET_BUFFER_GEOMETRY,
                &mut height,
                &mut width,
            )
        };
        (code, width, height)
    }

    /// Tells the queue which `PixelFormat` its buffers carry. The encoder's
    /// consumer takes the picture as it is, so the layout has to match the
    /// format the encoder was configured with.
    pub fn set_format(&self, format: i32) -> i32 {
        // SAFETY: a live window and one int32_t argument.
        unsafe {
            ffi::OH_NativeWindow_NativeWindowHandleOpt(
                self.raw,
                ffi::window_op::SET_FORMAT,
                format,
            )
        }
    }

    /// Reads the queue's `PixelFormat` back.
    pub fn format(&self) -> (i32, i32) {
        let mut format = 0i32;
        // SAFETY: a live window and one out-pointer.
        let code = unsafe {
            ffi::OH_NativeWindow_NativeWindowHandleOpt(
                self.raw,
                ffi::window_op::GET_FORMAT,
                &mut format,
            )
        };
        (code, format)
    }

    /// Tells the queue how the buffers will be used; a producer that writes
    /// from the CPU needs `CPU_WRITE`, and a mapped read needs `CPU_READ`.
    pub fn set_usage(&self, usage: u64) -> i32 {
        // SAFETY: a live window and one uint64_t argument.
        unsafe {
            ffi::OH_NativeWindow_NativeWindowHandleOpt(self.raw, ffi::window_op::SET_USAGE, usage)
        }
    }

    /// Reads the queue's usage flags back.
    pub fn usage(&self) -> (i32, u64) {
        let mut usage = 0u64;
        // SAFETY: a live window and one out-pointer.
        let code = unsafe {
            ffi::OH_NativeWindow_NativeWindowHandleOpt(
                self.raw,
                ffi::window_op::GET_USAGE,
                &mut usage,
            )
        };
        (code, usage)
    }

    /// Dequeues one free buffer, waiting at most `patience` for the codec
    /// to return one. The NDK's request has no timeout of its own and blocks
    /// until the consumer frees a buffer, so the wait runs on its own thread:
    /// a codec that never pulls (the sync-mode question this round asks)
    /// would otherwise hang the caller for good. When the wait runs out, the
    /// thread is left blocked and the encoder must not be destroyed - the
    /// error is the last word on that codec.
    pub fn request(&self, patience: std::time::Duration) -> Result<SurfaceFrame, Error> {
        let window = self.raw as usize;
        let (send, recv) = std::sync::mpsc::channel();
        std::thread::spawn(move || {
            let mut buffer: *mut ffi::OHNativeWindowBuffer = core::ptr::null_mut();
            let mut fence = -1i32;
            // SAFETY: the window outlives the codec, which the caller keeps
            // alive across the wait (see the type's own note).
            let code = unsafe {
                ffi::OH_NativeWindow_NativeWindowRequestBuffer(
                    window as *mut ffi::OHNativeWindow,
                    &mut buffer,
                    &mut fence,
                )
            };
            let _ = send.send((code, buffer as usize, fence));
        });
        match recv.recv_timeout(patience) {
            Ok((code, buffer, fence)) if code == 0 && buffer != 0 => {
                let buffer = buffer as *mut ffi::OHNativeWindowBuffer;
                // SAFETY: a buffer just dequeued; its handle lives until the
                // buffer is flushed or aborted.
                let handle_ptr = unsafe { ffi::OH_NativeWindow_GetBufferHandleFromNative(buffer) };
                let handle = if handle_ptr.is_null() {
                    ffi::BufferHandle::default()
                } else {
                    // SAFETY: as above; the struct is copied out, not held.
                    unsafe { *handle_ptr }
                };
                Ok(SurfaceFrame {
                    window: self.raw,
                    buffer,
                    handle,
                    handle_ptr,
                    native: core::ptr::null_mut(),
                    addr: core::ptr::null_mut(),
                    mapped: false,
                    fence,
                    done: false,
                })
            }
            Ok((code, _, _)) => Err(Error::Codec(ErrCode(code))),
            Err(_) => Err(Error::Timeout),
        }
    }
}

/// One buffer of a surface, dequeued and waiting to be filled.
pub struct SurfaceFrame {
    window: *mut ffi::OHNativeWindow,
    buffer: *mut ffi::OHNativeWindowBuffer,
    handle: ffi::BufferHandle,
    /// The platform's own handle for this buffer, as
    /// `OH_NativeWindow_GetBufferHandleFromNative` returned it. Kept as a
    /// pointer because Vulkan's `VkNativeBufferOHOS` wants the handle
    /// itself, not a copy (docs/25).
    handle_ptr: *const ffi::BufferHandle,
    native: *mut ffi::OH_NativeBuffer,
    addr: *mut u8,
    mapped: bool,
    fence: i32,
    done: bool,
}

impl SurfaceFrame {
    /// What the platform allocated: geometry, stride, layout code, size.
    pub fn handle(&self) -> &ffi::BufferHandle {
        &self.handle
    }

    /// The handle pointer the window handed out, for a Vulkan import
    /// (`VkNativeBufferOHOS.handle`). Valid until the buffer is flushed or
    /// aborted, like the handle itself.
    pub fn handle_ptr(&self) -> *const ffi::BufferHandle {
        self.handle_ptr
    }

    /// Adds a native-buffer reference for a Vulkan import that outlives this
    /// dequeued frame.
    pub fn retain_native_buffer(&self) -> Result<OwnedNativeBuffer, Error> {
        let mut raw = core::ptr::null_mut();
        // SAFETY: a live window buffer; the extra reference is dropped by the
        // returned guard after the imported image is destroyed.
        let code = unsafe {
            ffi::OH_NativeBuffer_FromNativeWindowBuffer(self.buffer, &mut raw)
        };
        if !ErrCode(code).is_ok() || raw.is_null() {
            return Err(Error::Codec(ErrCode(code)));
        }
        Ok(OwnedNativeBuffer { raw })
    }

    /// The `OH_NativeBuffer` behind this window buffer, referenced until the
    /// frame is released. This is the handle Vulkan's OHOS external-memory
    /// extensions take (`vkGetNativeBufferPropertiesOHOS`,
    /// `VkImportNativeBufferInfoOHOS`); no CPU mapping is made here, so a
    /// GPU importer can take the buffer with the CPU never touching it.
    pub fn native_buffer(&mut self) -> Result<*mut ffi::OH_NativeBuffer, Error> {
        if !self.native.is_null() {
            return Ok(self.native);
        }
        let mut native: *mut ffi::OH_NativeBuffer = core::ptr::null_mut();
        // SAFETY: a live window buffer; the native buffer is referenced until
        // this frame is released.
        let code = unsafe { ffi::OH_NativeBuffer_FromNativeWindowBuffer(self.buffer, &mut native) };
        if !ErrCode(code).is_ok() || native.is_null() {
            return Err(Error::Codec(ErrCode(code)));
        }
        self.native = native;
        Ok(native)
    }

    /// The CPU address of the picture. The handle's own address is used when
    /// the allocator already mapped the buffer; otherwise it is mapped
    /// through `OH_NativeBuffer`, which is the path a codec-owned surface
    /// normally needs.
    pub fn address(&mut self) -> Result<*mut u8, Error> {
        if !self.addr.is_null() {
            return Ok(self.addr);
        }
        if !self.handle.vir_addr.is_null() {
            self.addr = self.handle.vir_addr as *mut u8;
            return Ok(self.addr);
        }
        let native = self.native_buffer()?;
        let mut addr: *mut core::ffi::c_void = core::ptr::null_mut();
        // SAFETY: a live native buffer and a valid out-pointer.
        let code = unsafe { ffi::OH_NativeBuffer_Map(native, &mut addr) };
        if !ErrCode(code).is_ok() || addr.is_null() {
            return Err(Error::Codec(ErrCode(code)));
        }
        self.addr = addr as *mut u8;
        self.mapped = true;
        Ok(self.addr)
    }

    /// Fills the picture with a synthetic grey carrying a moving bright band
    /// - valid content in the layout the handle names, not a meaningful one.
    /// Answers the bytes written.
    pub fn fill_synthetic(&mut self, index: u32) -> Result<usize, Error> {
        let addr = self.address()?;
        Ok(fill_picture(addr, &self.handle, index))
    }

    /// Hands the filled buffer to the codec.
    pub fn flush(&mut self) -> Result<(), Error> {
        if self.done {
            return Ok(());
        }
        self.unmap();
        // SAFETY: the buffer is ours until this call; -1 says no release
        // fence, the region says the whole picture changed.
        let code = unsafe {
            ffi::OH_NativeWindow_NativeWindowFlushBuffer(
                self.window,
                self.buffer,
                -1,
                ffi::Region::default(),
            )
        };
        self.done = true;
        self.close_fence();
        self.unreference();
        ErrCode(code).is_ok().then_some(()).ok_or(Error::Codec(ErrCode(code)))
    }

    /// Returns the buffer without filling it.
    pub fn abort(&mut self) {
        if self.done {
            return;
        }
        // SAFETY: a live window buffer of this window.
        unsafe {
            let _ = ffi::OH_NativeWindow_NativeWindowAbortBuffer(self.window, self.buffer);
        }
        self.done = true;
        self.close_fence();
        self.unmap();
        self.unreference();
    }

    fn unmap(&mut self) {
        if self.mapped && !self.native.is_null() {
            // SAFETY: the mapping came from `OH_NativeBuffer_Map`.
            unsafe {
                let _ = ffi::OH_NativeBuffer_Unmap(self.native);
            }
            self.mapped = false;
        }
    }

    fn unreference(&mut self) {
        if !self.native.is_null() {
            // SAFETY: the reference came from
            // `OH_NativeBuffer_FromNativeWindowBuffer`.
            unsafe {
                let _ = ffi::OH_NativeBuffer_Unreference(self.native);
            }
            self.native = core::ptr::null_mut();
        }
    }

    fn close_fence(&mut self) {
        if self.fence >= 0 {
            // SAFETY: an fd the request handed out; closed once here.
            unsafe {
                let _ = ffi::close(self.fence);
            }
            self.fence = -1;
        }
    }
}

impl Drop for SurfaceFrame {
    fn drop(&mut self) {
        if !self.done {
            self.abort();
        }
        self.unmap();
        self.unreference();
        self.close_fence();
    }
}

/// The layout a `BufferHandle.format` names, or the one its bytes-per-pixel
/// count gives away where the code is not one this build knows.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Layout {
    Nv12,
    P010,
    Rgba10,
    Rgba8,
    Unknown,
}

fn bytes_per_pixel(handle: &ffi::BufferHandle) -> f64 {
    // The bytes one pixel takes in a row: stride over the visible width.
    if handle.width <= 0 {
        0.0
    } else {
        handle.stride as f64 / handle.width as f64
    }
}

/// The plane factor: `size` over one stride times the height. 1.5 for a
/// 420 semi-planar layout, 3 for P010, 1 for a packed RGBA.
fn plane_factor(handle: &ffi::BufferHandle) -> f64 {
    let area = (handle.stride.max(1) as f64) * (handle.height.max(1) as f64);
    if area <= 0.0 {
        0.0
    } else {
        handle.size.max(0) as f64 / area
    }
}

fn layout_of(handle: &ffi::BufferHandle) -> Layout {
    match handle.format {
        ffi::buffer_format::YCBCR_420_SP | ffi::buffer_format::YCRCB_420_SP => Layout::Nv12,
        // I420's planes sit at the same offsets a mid-grey fill writes to;
        // the chroma is neutral either way, so it shares the layout.
        ffi::buffer_format::YCBCR_420_P => Layout::Nv12,
        ffi::buffer_format::YCBCR_P010 | ffi::buffer_format::YCRCB_P010 => Layout::P010,
        ffi::buffer_format::RGBA_1010102 => Layout::Rgba10,
        ffi::buffer_format::RGBA_8888 => Layout::Rgba8,
        _ => {
            if (bytes_per_pixel(handle) - 4.0).abs() < 0.05 {
                Layout::Rgba8
            } else if (bytes_per_pixel(handle) - 2.0).abs() < 0.05
                && (plane_factor(handle) - 1.5).abs() < 0.05
            {
                Layout::P010
            } else if (bytes_per_pixel(handle) - 1.0).abs() < 0.05
                && (plane_factor(handle) - 1.5).abs() < 0.05
            {
                Layout::Nv12
            } else {
                Layout::Unknown
            }
        }
    }
}

/// The `OH_AVPixelFormat`'s short name, for a report line.
fn pixel_format_name(format: i32) -> &'static str {
    match format {
        ffi::pixel_format::AV_PIXEL_FORMAT_YUVI420 => "YUVI420",
        ffi::pixel_format::AV_PIXEL_FORMAT_NV12 => "NV12",
        ffi::pixel_format::AV_PIXEL_FORMAT_NV21 => "NV21",
        ffi::pixel_format::AV_PIXEL_FORMAT_SURFACE_FORMAT => "SURFACE",
        ffi::pixel_format::AV_PIXEL_FORMAT_RGBA => "RGBA",
        ffi::pixel_format::AV_PIXEL_FORMAT_RGBA1010102 => "RGBA1010102",
        _ => "?",
    }
}

/// An error with the window subsystem's own name where the number came from
/// it rather than from the codec. The two ranges do not overlap - codec
/// codes stay under a few thousand, window codes sit in the tens of
/// millions - so the number alone says who refused (docs/22).
fn describe_error(error: Error) -> String {
    match error {
        Error::Codec(code) if code.0 >= 30_000_000 => {
            format!("{} ({})", ffi::native_error_name(code.0), code.0)
        }
        other => other.to_string(),
    }
}

/// A return code with the window subsystem's name where the number came from
/// it: a report line can then say "unsupported (50102000)" instead of a bare
/// integer. Codec codes stay small; window codes sit in the tens of millions.
fn code_text(code: i32) -> String {
    if code == 0 {
        "ok".to_owned()
    } else if code >= 30_000_000 {
        format!("{} ({code})", ffi::native_error_name(code))
    } else {
        format!("{code}")
    }
}

/// The `NATIVEBUFFER_PIXEL_FMT` a surface buffer of `av_format` must carry.
/// The queue numbers its layouts its own way: `OH_AVPixelFormat` 2 is NV12,
/// the buffer format 28 is NV12, and 12 is RGBA8888 (docs/22).
fn surface_format(av_format: i32) -> i32 {
    match av_format {
        ffi::pixel_format::AV_PIXEL_FORMAT_NV12 => ffi::buffer_format::YCBCR_420_SP,
        ffi::pixel_format::AV_PIXEL_FORMAT_RGBA1010102 => ffi::buffer_format::RGBA_1010102,
        ffi::pixel_format::AV_PIXEL_FORMAT_RGBA => ffi::buffer_format::RGBA_8888,
        _ => ffi::buffer_format::YCBCR_420_SP,
    }
}

fn layout_name(handle: &ffi::BufferHandle) -> &'static str {
    match handle.format {
        ffi::buffer_format::YCBCR_420_SP => "NV12",
        ffi::buffer_format::YCRCB_420_SP => "NV21",
        ffi::buffer_format::YCBCR_P010 => "P010",
        ffi::buffer_format::YCRCB_P010 => "P010(V)",
        ffi::buffer_format::RGBA_1010102 => "RGBA1010102",
        ffi::buffer_format::RGBA_8888 => "RGBA8888",
        _ => match layout_of(handle) {
            Layout::Nv12 => "NV12*",
            Layout::P010 => "P010*",
            Layout::Rgba8 | Layout::Rgba10 => "RGBA*",
            Layout::Unknown => "?",
        },
    }
}

/// Writes `rows` rows of `row` into the buffer from `offset`, one `stride`
/// apart, stopping where the buffer ends. Answers the bytes written.
fn write_rows(
    addr: *mut u8,
    size: usize,
    offset: usize,
    rows: usize,
    stride: usize,
    row: &[u8],
) -> usize {
    let mut written = 0usize;
    for y in 0..rows {
        let at = offset + y * stride;
        if at + row.len() > size {
            break;
        }
        // SAFETY: `at + row.len()` is inside the buffer, checked above.
        unsafe {
            core::ptr::copy_nonoverlapping(row.as_ptr(), addr.add(at), row.len());
        }
        written += row.len();
    }
    written
}

/// Fills one picture of the layout `handle` names: a mid grey with a moving
/// bright band, in the sample depth the layout carries. Answers the bytes
/// written.
fn fill_picture(addr: *mut u8, handle: &ffi::BufferHandle, index: u32) -> usize {
    let width = handle.width.max(1) as usize;
    let height = handle.height.max(1) as usize;
    let stride = handle.stride.max(width as i32) as usize;
    let size = handle.size.max(0) as usize;
    if addr.is_null() || size == 0 {
        return 0;
    }
    let band = (index as usize * 96) % width.max(1);
    let bright = |x: usize| x >= band && x < band + 96;
    match layout_of(handle) {
        Layout::Nv12 => {
            let mut luma = vec![128u8; width];
            for (x, value) in luma.iter_mut().enumerate() {
                if bright(x) {
                    *value = 235;
                }
            }
            let mut written = write_rows(addr, size, 0, height, stride, &luma);
            let chroma = vec![128u8; width];
            written += write_rows(addr, size, stride * height, height / 2, stride, &chroma);
            written
        }
        Layout::P010 => {
            let mut luma = vec![0u8; width * 2];
            for x in 0..width {
                let value: u16 = if bright(x) { 1023 } else { 512 };
                luma[x * 2] = (value & 0xFF) as u8;
                luma[x * 2 + 1] = (value >> 8) as u8;
            }
            let mut written = write_rows(addr, size, 0, height, stride, &luma);
            // 512 in a ten-bit word, little-endian.
            let mut chroma = vec![0u8; width * 2];
            for x in 0..width {
                chroma[x * 2 + 1] = 0x02;
            }
            written += write_rows(addr, size, stride * height, height / 2, stride, &chroma);
            written
        }
        Layout::Rgba10 => {
            let mut row = vec![0u8; width * 4];
            for x in 0..width {
                let word: u32 = if bright(x) {
                    (3 << 30) | (1023 << 20) | (1023 << 10) | 1023
                } else {
                    (3 << 30) | (512 << 20) | (512 << 10) | 512
                };
                row[x * 4..x * 4 + 4].copy_from_slice(&word.to_le_bytes());
            }
            write_rows(addr, size, 0, height, stride, &row)
        }
        Layout::Rgba8 => {
            let mut row = vec![0u8; width * 4];
            for x in 0..width {
                let value: u8 = if bright(x) { 235 } else { 128 };
                row[x * 4..x * 4 + 4].copy_from_slice(&[value, value, value, 255]);
            }
            write_rows(addr, size, 0, height, stride, &row)
        }
        Layout::Unknown => {
            // An unnamed layout: mid grey, sized by the bytes one pixel
            // actually takes in a row (docs/22: the queue's own format beat
            // the encoder's, and its numbering is not PixelFormat's).
            let bytes = bytes_per_pixel(handle).round().clamp(1.0, 4.0) as usize;
            let row = vec![0x80u8; width * bytes];
            write_rows(addr, size, 0, height, stride, &row)
        }
    }
}
