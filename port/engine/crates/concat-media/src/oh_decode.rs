// SPDX-License-Identifier: AGPL-3.0-or-later

//! HarmonyOS's own video decoder, through OH_AVCodec - the decode-side
//! mirror of [`crate::encode::oh`]. FFmpeg wraps a phone's video decoders
//! on Android through its own named ones and wraps none here, so a stream
//! the platform's silicon takes decodes by it directly: packets go in,
//! NV12 pictures come out, and everything past the codec in
//! [`crate::decode`] sees an ordinary software frame.
//!
//! ## The two shapes between
//!
//! An MP4's packets are length-prefixed NALUs, and OH_AVCodec's H.264 and
//! HEVC decoders take Annex B. FFmpeg's own bitstream filters
//! (`h264_mp4toannexb`, `hevc_mp4toannexb`) make the difference, and
//! re-insert the parameter sets the container keeps in `extradata` - which
//! is what lets a decoder that lost them to a flush be fed again, the way
//! the MediaCodec wrapper's own contract asks.
//!
//! ## The feed contract
//!
//! [`feed::Codec`](crate::feed::Codec) wants a send and a receive that say
//! "try again" when they have nothing. The chip's input queue holds a
//! handful of packets and its pipeline a few pictures, so `send` converts
//! and queues what fits and refuses with EAGAIN past a short queue, and
//! `receive` pushes what the queue holds before it asks for a picture -
//! both sides of the chip advancing every round, the way
//! [`feed::next_frame`] paces a MediaCodec decoder. A round that finds
//! nothing after the end of the stream waits inside the query, so the
//! drain costs a few of those rounds, not a thousand-round spin that reads
//! as stuck.

use std::collections::VecDeque;
use std::ptr;

use ffmpeg_the_third as ffmpeg;
use ffmpeg_the_third::codec::packet::traits::Ref as _;
use ffmpeg_the_third::sys;
use ffmpeg_the_third::util::frame::video::Video;

use concat_ohcodec as oh;

use crate::feed::Input;

/// How long a query waits before the loop looks the other way.
const WAIT_US: i64 = 2_000;
/// Converted packets waiting for the chip's input, at most: the pressure
/// that makes `send` refuse with EAGAIN while the chip catches up. A
/// hardware decoder's pipeline holds a few pictures; twice its depth and
/// the queue is full.
const QUEUE_LIMIT: usize = 8;
/// Empty output reads after the end of the stream, at most, before the
/// stream ends by decree: ~2s of paced waiting (2ms a round) for a chip
/// that never hands back its EOS buffer.
const DRAIN_LIMIT: u32 = 1000;

/// One of the annexb-making bitstream filters, alive as long as this value.
struct Bsf {
    context: *mut sys::AVBSFContext,
    /// The packet the filter's answer lands in, allocated once.
    out: *mut sys::AVPacket,
}

impl Bsf {
    /// `name` is `h264_mp4toannexb` or `hevc_mp4toannexb`, for a stream of
    /// `codec_id` whose container `extradata` (an MP4's avcC/hvcC) is handed
    /// over: the filter reads the NALU length size out of it and re-inserts
    /// the parameter sets it holds, without which the chip would receive a
    /// stream it can never start on. The codec id must be told too - the
    /// filter refuses a context whose codec id is not one it takes (see
    /// `av_bsf_init`).
    fn open(
        name: &str,
        codec_id: ffmpeg::codec::Id,
        time_base: ffmpeg::Rational,
        extradata: &[u8],
    ) -> Option<Self> {
        let Ok(c_name) = std::ffi::CString::new(name) else {
            return None;
        };
        // SAFETY: a NUL-terminated name of a filter linked in; the context
        // is ours from `alloc` on, and freed in `Drop`.
        let filter = unsafe { sys::av_bsf_get_by_name(c_name.as_ptr()) };
        if filter.is_null() {
            return None;
        }
        // SAFETY: a valid out-pointer; a null means out of memory, which
        // the caller reads as "no hardware decode" and falls back from.
        let mut context: *mut sys::AVBSFContext = ptr::null_mut();
        let allocated = unsafe { sys::av_bsf_alloc(filter, &mut context) };
        if allocated != 0 || context.is_null() {
            return None;
        }
        // SAFETY: the context is live and not yet initialized. The codec id
        // and type are what `av_bsf_init` checks; the extradata is the
        // container's own, copied into an FFmpeg-allocated buffer with the
        // padding its readers require; the time base a hint the filter
        // passes through on the packets.
        unsafe {
            (*context).time_base_in = time_base.into();
            (*context).time_base_out = time_base.into();
            (*(*context).par_in).codec_id = codec_id.into();
            (*(*context).par_in).codec_type = ffmpeg::media::Type::Video.into();
            let owned = sys::av_mallocz(extradata.len() + sys::AV_INPUT_BUFFER_PADDING_SIZE as usize)
                as *mut u8;
            if owned.is_null() {
                sys::av_bsf_free(&mut context);
                return None;
            }
            ptr::copy_nonoverlapping(extradata.as_ptr(), owned, extradata.len());
            (*(*context).par_in).extradata = owned;
            (*(*context).par_in).extradata_size = extradata.len() as i32;
        }
        // SAFETY: a freshly allocated context.
        if unsafe { sys::av_bsf_init(context) } != 0 {
            // SAFETY: still ours to free after a failed init.
            unsafe { sys::av_bsf_free(&mut context) };
            return None;
        }
        // SAFETY: a plain allocation, freed in `Drop`.
        let out = unsafe { sys::av_packet_alloc() };
        if out.is_null() {
            // SAFETY: the context is ours to free.
            unsafe { sys::av_bsf_free(&mut context) };
            return None;
        }
        Some(Self { context, out })
    }

    /// Feeds one packet in; its answers are read by [`Bsf::next`] until it
    /// says there are no more for now.
    fn send(&mut self, packet: &ffmpeg::Packet) -> Result<(), ffmpeg::Error> {
        // The filter takes the packet it is sent by reference: hand it a
        // fresh reference of ours, whose unref on receipt leaves ours so.
        // SAFETY: both packets are live; the reference made here is the
        // filter's to consume, and ours stays ours.
        let sent = unsafe { sys::av_packet_ref(self.out, packet.as_ptr()) };
        if sent != 0 {
            return Err(ffmpeg::Error::Other {
                errno: libc::ENOMEM,
            });
        }
        // SAFETY: the context is live; the packet reference just made is
        // the filter's to consume.
        let sent = unsafe { sys::av_bsf_send_packet(self.context, self.out) };
        if sent != 0 {
            // SAFETY: a refused packet's reference stays ours to drop.
            unsafe { sys::av_packet_unref(self.out) };
            return Err(ffmpeg::Error::Other {
                errno: libc::EIO,
            });
        }
        Ok(())
    }

    /// Tells the filter the stream is over, so its last packets come out.
    fn end(&mut self) {
        // SAFETY: a null packet means the end; the filter drains what it
        // holds into `next`.
        unsafe { sys::av_bsf_send_packet(self.context, ptr::null_mut()) };
    }

    /// The next converted packet, its data and its stamp in the stream's
    /// own time base. `None` is nothing for now, and `Err` the end of the
    /// filter's supply.
    fn next(&mut self) -> Result<Option<(Vec<u8>, i64)>, ffmpeg::Error> {
        // SAFETY: the context and the out-packet are live.
        let received = unsafe { sys::av_bsf_receive_packet(self.context, self.out) };
        if received == sys::AVERROR(libc::EAGAIN) {
            return Ok(None);
        }
        if received == sys::AVERROR_EOF {
            return Err(ffmpeg::Error::Eof);
        }
        if received != 0 {
            return Err(ffmpeg::Error::from(received));
        }
        // SAFETY: the out-packet holds the filter's answer, its data and
        // size valid until unref.
        let data = unsafe {
            let size = (*self.out).size.max(0) as usize;
            core::slice::from_raw_parts((*self.out).data, size).to_vec()
        };
        // SAFETY: a plain field of the packet in hand.
        let pts = unsafe { (*self.out).pts };
        // SAFETY: the answer is copied out; the packet is ours to reuse.
        unsafe { sys::av_packet_unref(self.out) };
        Ok(Some((data, pts)))
    }
}

impl Drop for Bsf {
    fn drop(&mut self) {
        // SAFETY: our own context and packet, released once.
        unsafe {
            sys::av_packet_free(&mut self.out);
            sys::av_bsf_free(&mut self.context);
        }
    }
}

// SAFETY: the filter context is moved between threads only through the
// decoder that owns it, which is itself `Send` by the same argument.
unsafe impl Send for Bsf {}

/// What one straight-from-the-chip decode run came to: the pictures asked
/// for and the time they took. The 10-bit evaluation's unit of evidence -
/// no graph, no conversion, just the codec and its output buffers.
#[derive(Clone, Debug, Default)]
pub struct PixelBench {
    /// Pictures read.
    pub frames: u64,
    /// Wall clock from start to the last picture, milliseconds.
    pub elapsed_ms: f64,
    /// Bytes copied out of the output buffers, in all.
    pub bytes: u64,
    /// The picture size the codec reported.
    pub width: u32,
    pub height: u32,
    /// The luma (or RGBA) stride the codec reported.
    pub stride: u32,
    /// The `OH_AVPixelFormat` asked for.
    pub pixel_format: i32,
}

/// Decodes `frames` pictures of `path` straight from the platform decoder,
/// asking it for `pixel_format` output, and reports what came out and how
/// long it took. Ten-bit HEVC cannot reach this crate's graph - the graph's
/// frames are NV12 and `takes` says so - so the 10-bit question is asked
/// here, where only the codec and its buffers are in the way.
pub fn bench_pixel_format(
    path: &std::path::Path,
    frames: u64,
    pixel_format: i32,
) -> crate::Result<PixelBench> {
    use crate::error::Error;
    let mut input =
        ffmpeg::format::input(path).map_err(|error| crate::ffi::fail("open", path, error))?;
    let stream = input
        .streams()
        .best(ffmpeg::media::Type::Video)
        .ok_or_else(|| Error::NoVideoStream {
            path: path.to_path_buf(),
        })?;
    let index = stream.index();
    let time_base = stream.time_base();
    let (codec_id, width, height, extradata) = {
        let parameters = stream.parameters();
        // SAFETY: a live stream's codec parameters; the extradata pointer is
        // FFmpeg-owned for the stream's lifetime, copied out here.
        let raw = parameters.as_ptr();
        let size = unsafe { (*raw).extradata_size };
        let pointer = unsafe { (*raw).extradata };
        let extradata = if size > 0 && !pointer.is_null() {
            // SAFETY: `size` valid bytes at `extradata`.
            unsafe { core::slice::from_raw_parts(pointer, size as usize).to_vec() }
        } else {
            Vec::new()
        };
        (parameters.id(), parameters.width(), parameters.height(), extradata)
    };
    let (mime, bsf_name) = match codec_id {
        ffmpeg::codec::Id::H264 => (oh::Mime::Avc, "h264_mp4toannexb"),
        ffmpeg::codec::Id::HEVC => (oh::Mime::Hevc, "hevc_mp4toannexb"),
        _ => {
            return Err(Error::Ffi {
                operation: "decode",
                path: path.to_path_buf(),
                detail: format!("{codec_id:?} is not a platform codec"),
            });
        }
    };
    if oh::VideoDecoder::hardware_support(mime, width, height).is_none() {
        return Err(Error::Ffi {
            operation: "decode",
            path: path.to_path_buf(),
            detail: format!("no hardware {mime} decoder for {width}x{height}"),
        });
    }
    let mut codec = oh::VideoDecoder::create(mime).ok_or_else(|| Error::Ffi {
        operation: "decode",
        path: path.to_path_buf(),
        detail: format!("no {mime} decoder"),
    })?;
    codec
        .configure(&oh::DecoderConfig {
            mime,
            width,
            height,
            pixel_format,
        })
        .map_err(|error| Error::Ffi {
            operation: "configure",
            path: path.to_path_buf(),
            detail: format!("pixel format {pixel_format}: {error}"),
        })?;
    codec.start().map_err(|error| Error::Ffi {
        operation: "start",
        path: path.to_path_buf(),
        detail: error.to_string(),
    })?;
    let mut bsf = Bsf::open(bsf_name, codec_id, time_base, &extradata).ok_or_else(|| {
        Error::Ffi {
            operation: "decode",
            path: path.to_path_buf(),
            detail: format!("no {bsf_name} bitstream filter"),
        }
    })?;

    let started = std::time::Instant::now();
    let mut frames_read = 0u64;
    let mut bytes = 0u64;
    let mut size = (width, height, width);
    let mut eos = false;
    let push = |codec: &mut oh::VideoDecoder, data: &[u8], ticks: i64| -> crate::Result<()> {
        let pts = if ticks > 0 {
            (i128::from(ticks) * i128::from(time_base.numerator()) * 1_000_000
                / i128::from(time_base.denominator().max(1))) as i64
        } else {
            0
        };
        let mut tries = 0;
        loop {
            match codec.query_input(WAIT_US) {
                Ok(buffer) => {
                    let attr = oh::input_attr(pts, oh::ffi::buffer_flags::NONE);
                    return codec.push_input(buffer, data, &attr).map_err(|error| Error::Ffi {
                        operation: "push",
                        path: path.to_path_buf(),
                        detail: error.to_string(),
                    });
                }
                Err(oh::Error::TryAgain) if tries < 500 => {
                    tries += 1;
                    std::thread::sleep(std::time::Duration::from_millis(1));
                }
                Err(error) => {
                    return Err(Error::Ffi {
                        operation: "push",
                        path: path.to_path_buf(),
                        detail: error.to_string(),
                    });
                }
            }
        }
    };
    let read_one = |codec: &mut oh::VideoDecoder,
                        frames_read: &mut u64,
                        bytes: &mut u64,
                        size: &mut (u32, u32, u32),
                        eos: &mut bool|
     -> crate::Result<()> {
        loop {
            match codec.query_output(WAIT_US) {
                Ok(oh::OutputEvent::StreamChanged) => {
                    if let Some(format) = codec.output_format() {
                        *size = (format.width, format.height, format.stride);
                    }
                    continue;
                }
                Ok(oh::OutputEvent::Buffer(buffer)) => {
                    let Some(picture) = codec.output(buffer) else {
                        continue;
                    };
                    let flag = picture.attr.flags;
                    *bytes += picture.raw().len() as u64;
                    drop(picture);
                    if let Some(format) = codec.output_format() {
                        *size = (format.width, format.height, format.stride);
                    }
                    *frames_read += 1;
                    *eos = flag & oh::ffi::buffer_flags::EOS != 0;
                    return Ok(());
                }
                Err(oh::Error::TryAgain) => return Ok(()),
                Err(error) => {
                    return Err(Error::Ffi {
                        operation: "query output",
                        path: path.to_path_buf(),
                        detail: error.to_string(),
                    });
                }
            }
        }
    };

    let mut described = false;
    for item in input.packets() {
        if frames_read >= frames {
            break;
        }
        let (stream, packet) = item.map_err(|error| crate::ffi::fail("read", path, error))?;
        if stream.index() != index {
            continue;
        }
        bsf.send(&packet)
            .map_err(|error| crate::ffi::fail("bitstream", path, error))?;
        while let Some((data, ticks)) = bsf
            .next()
            .map_err(|error| crate::ffi::fail("bitstream", path, error))?
        {
            push(&mut codec, &data, ticks)?;
            // One picture's worth of drain per packet: the chip's surface
            // pool is small, and a burst of input without an output read
            // wedges Kirin's decoder (docs/06 §七).
            read_one(&mut codec, &mut frames_read, &mut bytes, &mut size, &mut eos)?;
            described = true;
            if frames_read >= frames || eos {
                break;
            }
        }
        if eos {
            break;
        }
    }
    // The tail: the stream's end, then pictures until the count or EOS.
    if frames_read < frames && !eos {
        let _ = codec.notify_end(WAIT_US);
        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(10);
        while frames_read < frames && !eos && std::time::Instant::now() < deadline {
            read_one(&mut codec, &mut frames_read, &mut bytes, &mut size, &mut eos)?;
            std::thread::sleep(std::time::Duration::from_millis(1));
        }
    }
    let elapsed_ms = started.elapsed().as_secs_f64() * 1000.0;
    let _ = codec.stop();
    if !described && frames_read == 0 {
        return Err(Error::Ffi {
            operation: "decode",
            path: path.to_path_buf(),
            detail: "no picture came out".to_owned(),
        });
    }
    Ok(PixelBench {
        frames: frames_read,
        elapsed_ms,
        bytes,
        width: size.0,
        height: size.1,
        stride: size.2,
        pixel_format,
    })
}

/// The platform's video decoder, wearing the feed contract's clothes.
pub(crate) struct Decoder {
    codec: oh::VideoDecoder,
    bsf: Bsf,
    /// The stream's own time base: packets are stamped in it, pictures
    /// must come out stamped in it, and microseconds bridge the two.
    time_base: ffmpeg::Rational,
    /// Converted packets waiting for the chip's input.
    queue: VecDeque<(Vec<u8>, i64)>,
    /// Whether the end of the stream was seen, its conversions all queued.
    eos_seen: bool,
    /// Whether the end of the stream was pushed to the chip itself.
    eos_sent: bool,
    /// Consecutive empty output reads after the end was pushed: the drain
    /// bound below keeps a chip that never answers EOS from spinning the
    /// feed loop for ever (`send(End)` succeeding resets `next_frame`'s own
    /// stuck counter, which is exactly the one place it cannot).
    drain_rounds: u32,
    /// receive() calls so far, for the first-output timing note.
    receive_rounds: u64,
    /// Packets pushed to the chip, for the trace.
    pushed: u64,
    /// The MIME the codec runs for, for the logs.
    mime: &'static str,
    /// 诊断轨迹（真机 hilog 被门控时的可见通道，DecodeStats 带回宿主）。
    trace: Vec<String>,
    /// 外部轨迹汇（可选）：note() 同时写入，宿主线程超时后仍能读到
    /// 卡死时刻为止的轨迹——工作线程持有解码器不放时这是唯一出口。
    trace_sink: Option<std::sync::Arc<std::sync::Mutex<Vec<String>>>>,
}

// SAFETY: the codec handle and the filter context are owned, and every
// entry point takes `&mut self`; nothing calls back into us from another
// thread in sync mode.
unsafe impl Send for Decoder {}

/// Whether the annexb-making bitstream filter is in the linked FFmpeg:
/// without it an MP4's packets cannot reach the platform's decoder, and
/// every stream falls back to software. Exported for the engine face's
/// capability report.
pub fn annexb_filter_available() -> bool {
    // 一个 3 字节长的假 avcC 只为过 `av_bsf_init` 的 codec_id 校验：
    // 探测的是「过滤器在不在库里」，不是「这个流解不解得动」。
    Bsf::open(
        "h264_mp4toannexb",
        ffmpeg::codec::Id::H264,
        ffmpeg::Rational::new(1, 30),
        &[1, 0, 0],
    )
    .is_some()
}

/// Whether the platform's decoder takes a stream of `codec` in `format`:
/// the 8-bit 4:2:0 shapes of the codecs it has - planar as the containers
/// store it, semi-planar as the platform's own encoder writes it - and
/// everything else stays on the CPU.
pub(crate) fn takes(codec: ffmpeg::codec::Id, format: ffmpeg::format::Pixel) -> bool {
    use ffmpeg::codec::Id;
    if !matches!(
        format,
        ffmpeg::format::Pixel::YUV420P
            | ffmpeg::format::Pixel::YUVJ420P
            | ffmpeg::format::Pixel::NV12
    ) {
        return false;
    }
    matches!(codec, Id::H264 | Id::HEVC)
}

impl Decoder {
    /// Opens the platform's decoder for a stream of `codec_id`, `width` by
    /// `height`, whose packets are stamped in `time_base` and whose
    /// container `extradata` (an MP4's avcC) rides ahead of the packets.
    /// `None` where the platform has no hardware codec for it, or the size
    /// is one it refuses - the stream decodes in software, as it would
    /// without this.
    pub(crate) fn open(
        codec_id: ffmpeg::codec::Id,
        width: u32,
        height: u32,
        time_base: ffmpeg::Rational,
        extradata: &[u8],
    ) -> Option<Self> {
        let (mime, bsf_name) = match codec_id {
            ffmpeg::codec::Id::H264 => (oh::Mime::Avc, "h264_mp4toannexb"),
            ffmpeg::codec::Id::HEVC => (oh::Mime::Hevc, "hevc_mp4toannexb"),
            _ => return None,
        };
        // A size the chip refuses is a stream for the CPU: probed before
        // anything is opened, the way the export sheet's questions are.
        if oh::VideoDecoder::hardware_support(mime, width, height).is_none() {
            return None;
        }
        let mut codec = oh::VideoDecoder::create(mime)?;
        codec
            .configure(&oh::DecoderConfig {
                mime,
                width,
                height,
                pixel_format: oh::ffi::pixel_format::AV_PIXEL_FORMAT_NV12,
            })
            .ok()?;
        codec.start().ok()?;
        let bsf = Bsf::open(bsf_name, codec_id, time_base, extradata)?;
        log::info!("video decode on OH_AVCodec for {mime}");
        let mut this = Self {
            codec,
            bsf,
            time_base,
            queue: VecDeque::new(),
            eos_seen: false,
            eos_sent: false,
            drain_rounds: 0,
            receive_rounds: 0,
            pushed: 0,
            mime: match mime {
                oh::Mime::Avc => "h264",
                oh::Mime::Hevc => "hevc",
            },
            trace: Vec::new(),
            trace_sink: None,
        };
        this.note(format!(
            "open {mime} {width}x{height} extradata={}B bsf={bsf_name}",
            extradata.len()
        ));
        Some(this)
    }

    /// The diagnostic trail, in order.
    pub(crate) fn trace(&self) -> &[String] {
        &self.trace
    }

    /// Adds one line, capped so a long stream cannot grow it for ever.
    fn note(&mut self, line: String) {
        if self.trace.len() < 16 {
            self.trace.push(line.clone());
        }
        if let Some(sink) = &self.trace_sink
            && let Ok(mut held) = sink.lock()
        {
            held.push(line);
        }
    }

    /// 让 note() 同步写往外部轨迹汇。
    pub fn share_trace(&mut self, sink: std::sync::Arc<std::sync::Mutex<Vec<String>>>) {
        self.trace_sink = Some(sink);
    }

    /// A packet's stamp, in microseconds from the start of the stream.
    fn microseconds_of(&self, ticks: i64) -> i64 {
        // seconds = ticks * num / den; the multiply first, so a coarse
        // clock's rounding stays at a microsecond, not a tick.
        (i128::from(ticks) * i128::from(self.time_base.numerator()) * 1_000_000
            / i128::from(self.time_base.denominator().max(1)))
            .clamp(i128::from(i64::MIN), i128::from(i64::MAX)) as i64
    }

    /// A picture's stamp, back in the stream's own time base from the
    /// microseconds it was fed in. The rounding stays under half a tick
    /// for any clock a container uses.
    fn ticks_of(microseconds: i64, time_base: ffmpeg::Rational) -> i64 {
        let den = i128::from(time_base.denominator().max(1));
        let num = i128::from(time_base.numerator().max(1));
        ((i128::from(microseconds.max(0)) * den + 500_000 * num) / (1_000_000 * num)) as i64
    }

    /// Pushes ONE waiting packet into the chip per call (strict 1-in/1-out
    /// pacing with `receive`): Kirin's decoder wedges when a burst of input
    /// exhausts its surface pool before any output was read (docs/06).
    /// The queue keeps the backlog; the pressure is unchanged.
    fn push_waiting(&mut self) {
        if self.queue.front().is_some()
            && let Ok(index) = self.codec.query_input(WAIT_US)
        {
            let (data, ticks) = self.queue.pop_front().expect("front was just checked");
            let attr = oh::input_attr(self.microseconds_of(ticks), oh::ffi::buffer_flags::NONE);
            let pts = attr.pts;
            let bytes = data.len();
            if let Err(error) = self.codec.push_input(index, &data, &attr) {
                // A refusal here is a codec in a state it cannot be fed;
                // the stream carries on from the next keyframe, as a
                // player carries on from damage.
                self.note(format!("push #{index} pts={pts}us {bytes}B REFUSED: {error}"));
                log::warn!("OH_AVCodec refused a packet for {}: {error}", self.mime);
            } else {
                self.pushed += 1;
                self.note(format!("push #{} idx={index} pts={pts}us {bytes}B ok", self.pushed));
            }
        }
        if self.eos_seen && !self.eos_sent {
            let input_ok = self.codec.query_input(0);
            self.note(format!(
                "notify_end try: query_input(0)={input_ok:?}"
            ));
            if self.codec.notify_end(WAIT_US).is_ok() {
                self.eos_sent = true;
                self.note("eos sent".to_owned());
            }
        }
    }

    /// Hands the codec a packet, or tells it the stream is over - the
    /// `feed::Codec` shape, in libavcodec's own error currency.
    pub(crate) fn send(&mut self, input: &Input<ffmpeg::Packet>) -> Result<(), ffmpeg::Error> {
        match input {
            Input::Packet(packet) => {
                // The chip's input queue bounds the backlog: past a short
                // queue, refuse the packet and it is sent again when the
                // chip has caught up - what `feed::next_frame` asks of a
                // refusing codec.
                self.push_waiting();
                if self.queue.len() >= QUEUE_LIMIT {
                    return Err(eagain());
                }
                self.bsf.send(packet)?;
                while let Some(converted) = self.bsf.next()? {
                    if self.trace.len() < 16
                        && self
                            .trace
                            .iter()
                            .all(|line| !line.starts_with("bsf out"))
                    {
                        let head: Vec<String> = converted
                            .0
                            .iter()
                            .take(5)
                            .map(|byte| format!("{byte:02X}"))
                            .collect();
                        self.note(format!(
                            "bsf out {} len={}",
                            head.join(" "),
                            converted.0.len()
                        ));
                    }
                    self.queue.push_back(converted);
                }
                self.push_waiting();
                Ok(())
            }
            Input::End => {
                if self.eos_seen {
                    // Told twice the stream is over: it heard the first
                    // time. The tail keeps coming out of `receive`.
                    return Ok(());
                }
                self.note(format!(
                    "end: bsf drain from queue={}",
                    self.queue.len()
                ));
                self.bsf.end();
                loop {
                    // The drain's normal end is the filter's EOF - `next`
                    // maps it to an error for the mid-stream callers, but
                    // here it is the signal to stop. Propagating it left
                    // `eos_seen` unset and the feed re-sending End for
                    // ever (11k traces' worth on the device).
                    match self.bsf.next() {
                        Ok(Some(converted)) => self.queue.push_back(converted),
                        Ok(None) => break,
                        Err(ffmpeg::Error::Eof) => break,
                        Err(error) => return Err(error),
                    }
                }
                self.eos_seen = true;
                self.note("end: bsf drained, queue has tail".to_owned());
                self.push_waiting();
                Ok(())
            }
        }
    }

    /// Takes a decoded picture out of the codec - the `feed::Codec` shape.
    /// The picture's planes are copied out of the chip's own strides into
    /// a frame the graph takes as a software decoder's.
    pub(crate) fn receive(&mut self) -> Result<Video, ffmpeg::Error> {
        // 一次 receive 的轮数上限：健康的芯片在十轮内交出图片；风暴（格式
        // 变更反复、buffer 索引取不到、格式永远不就绪）到顶即按流结束处置，
        // 诊断轨迹随错误文本带回宿主——hilog 被门控时这是唯一可见通道。
        let mut rounds = 0u32;
        loop {
            self.receive_rounds += 1;
            rounds += 1;
            if rounds > 500 {
                self.note(format!(
                    "receive cap at {} rounds (queue={} eos_seen={} eos_sent={}); stream ends by decree",
                    rounds,
                    self.queue.len(),
                    self.eos_seen,
                    self.eos_sent
                ));
                return Err(ffmpeg::Error::Eof);
            }
            self.push_waiting();
            match self.codec.query_output(WAIT_US) {
                Ok(oh::OutputEvent::StreamChanged) => {
                    // The strides and cropped size the pictures read at;
                    // read before the first picture and kept.
                    if self.codec.output_format().is_none() {
                        return Err(ffmpeg::Error::InvalidData);
                    }
                    continue;
                }
                Ok(oh::OutputEvent::Buffer(index)) => {
                    let Some(picture) = self.codec.output(index) else {
                        self.note(format!(
                            "output {index}: GetOutputBuffer null (attr unavailable)"
                        ));
                        continue;
                    };
                    // A picture arrived while draining: the chip is alive,
                    // and the bound starts over.
                    self.drain_rounds = 0;
                    let pts_us = picture.attr.pts;
                    let eos = picture.attr.flags & oh::ffi::buffer_flags::EOS != 0;
                    let format = picture.format();
                    let attr_flags = picture.attr.flags;
                    let attr_size = picture.attr.size;
                    let luma = picture.luma().to_vec();
                    let chroma = picture.chroma().to_vec();
                    drop(picture);
                    if self.trace.len() < 16
                        && self
                            .trace
                            .iter()
                            .all(|line| !line.starts_with("first out"))
                    {
                        self.note(format!(
                            "first out pts={pts_us}us flags={attr_flags:#x} size={attr_size}B {}x{} stride={} slice_h={} after {} rounds",
                            format.width,
                            format.height,
                            format.stride,
                            format.slice_height,
                            self.receive_rounds
                        ));
                    }
                    if eos {
                        // The end of the stream, after the last picture.
                        return Err(ffmpeg::Error::Eof);
                    }
                    let mut frame =
                        Video::new(ffmpeg::format::Pixel::NV12, format.width, format.height);
                    let y_stride = frame.stride(0);
                    let uv_stride = frame.stride(1);
                    copy_plane(
                        frame.data_mut(0),
                        y_stride,
                        &luma,
                        format.stride as usize,
                        format.width as usize,
                        format.height as usize,
                    );
                    copy_plane(
                        frame.data_mut(1),
                        uv_stride,
                        &chroma,
                        format.stride as usize,
                        format.width as usize,
                        format.height as usize / 2,
                    );
                    frame.set_pts(Some(Self::ticks_of(pts_us, self.time_base)));
                    return Ok(frame);
                }
                Err(oh::Error::TryAgain) => {
                    // The chip has nothing yet: its input may want the
                    // packets the queue holds (pushed above), and past that
                    // the feed loop sends the next one or reads on. Draining
                    // the tail, where nobody will send again, waits here -
                    // paced, and bounded: a chip that never answers the EOS
                    // ends the stream by decree rather than hanging the
                    // reader (the feed's own stuck counter never trips,
                    // `send(End)` succeeding being the reset it reads).
                    if self.eos_sent {
                        self.drain_rounds += 1;
                        if self.drain_rounds > DRAIN_LIMIT {
                            log::warn!(
                                "OH_AVCodec never answered the end of the stream; \
                                 {mime} ends by decree",
                                mime = self.mime
                            );
                            return Err(ffmpeg::Error::Eof);
                        }
                        std::thread::sleep(std::time::Duration::from_millis(2));
                    }
                    return Err(eagain());
                }
                Err(error) => {
                    log::warn!("OH_AVCodec failed decoding {}: {error}", self.mime);
                    return Err(ffmpeg::Error::InvalidData);
                }
            }
        }
    }

    /// Drops everything the codec holds: what a seek asks for, with the
    /// packets of the old position gone and the new position's on their
    /// way. The parameter sets ride the next keyframe's packet, where the
    /// bitstream filter puts them.
    pub(crate) fn flush(&mut self) {
        self.queue.clear();
        self.eos_seen = false;
        self.eos_sent = false;
        self.drain_rounds = 0;
        self.receive_rounds = 0;
        let _ = self.codec.flush();
    }

    /// The codec the stream runs on, by its MIME short name: `h264` or
    /// `hevc`, for [`crate::decode::Decoder::codec_name`].
    pub(crate) fn mime(&self) -> &'static str {
        self.mime
    }
}

/// The EAGAIN of libavcodec's contract, built the way `feed` reads it.
fn eagain() -> ffmpeg::Error {
    ffmpeg::Error::Other {
        errno: libc::EAGAIN,
    }
}

/// Copies one plane row by row out of the chip's padded stride into the
/// frame's own.
fn copy_plane(into: &mut [u8], into_stride: usize, from: &[u8], from_stride: usize, width: usize, rows: usize) {
    for row in 0..rows {
        let Some(source) = from.get(row * from_stride..row * from_stride + width) else {
            break;
        };
        let at = row * into_stride;
        let Some(target) = into.get_mut(at..at + width) else {
            break;
        };
        target.copy_from_slice(source);
    }
}
