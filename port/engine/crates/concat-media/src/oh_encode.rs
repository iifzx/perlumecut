// SPDX-License-Identifier: AGPL-3.0-or-later

//! The ten-bit encode exit, measured (docs/20), and the encoder's input
//! port, A/B'd (docs/21).
//!
//! docs/19 found `OMX.hisi.video.encoder.hevc` advertising `RGBA1010102`
//! among its output formats - the ten-bit exit docs/13 had been waiting for,
//! since the NDK names no P010. What the capability table cannot say is
//! whether the encoder *takes* a ten-bit picture, what the packed words mean
//! (the headers document no channel order for `RGBA1010102`), and what it
//! costs. This module answers those three by running the real thing: a deep
//! decode (`RGBA64`, sixteen bits a channel, the shape the export's HDR
//! frames have), a pack into ten-bit words, and the platform's HEVC encoder
//! configured for `RGBA1010102` and Main 10.
//!
//! Two synthetic pictures lead the stream - solid red then solid blue - so
//! the packed layout can be read back from the decoder: if the channel order
//! were wrong, the decoded first frame would come back blue.
//!
//! docs/20 then found eight-bit RGBA taken by the same ports, which raised a
//! second question: what does the swscale RGBA→NV12 step in `encode.rs` buy,
//! and what does the codec's own converter cost in colour? `bench_inputs`
//! runs the two layouts over the same source and reads both streams back.

use std::collections::VecDeque;
use std::path::{Path, PathBuf};
use std::time::Instant;

use ffmpeg_the_third as ffmpeg;

use concat_core::frame::{Depth, Frame};
use concat_ohcodec as oh;

use crate::decode::{DecodeOptions, Decoder, FrameSource};
use crate::error::{Error, Result};

/// How long a query waits before the loop looks the other way.
const WAIT_US: i64 = 2_000;
/// How long one picture may take before the codec counts as wedged.
const PATIENCE: std::time::Duration = std::time::Duration::from_secs(10);
/// The pause between two asks.
const WAIT: std::time::Duration = std::time::Duration::from_millis(2);
/// The rate the bench stamps pictures at, frames a second.
const RATE: i64 = 30;

/// What one ten-bit encode run came to.
#[derive(Clone, Debug, Default)]
pub struct DepthBench {
    /// Pictures encoded.
    pub frames: u64,
    /// The source's size.
    pub width: u32,
    pub height: u32,
    /// Wall clock spent decoding the source, milliseconds.
    pub decode_ms: f64,
    /// Wall clock spent packing `RGBA64` into `RGBA1010102`, milliseconds.
    pub pack_ms: f64,
    /// Wall clock spent in the encoder, milliseconds.
    pub encode_ms: f64,
    /// Encoded bytes written, parameter sets included.
    pub bytes: u64,
    /// The rate those bytes come to over the stream's length, kb/s.
    pub measured_kbps: f64,
    /// The bitrate the encoder was asked for, kb/s.
    pub asked_kbps: u32,
    /// `general_profile_idc` read out of the stream's SPS: 2 is Main 10.
    pub profile_idc: i32,
    /// The largest ten-bit channel value in the first decoded source
    /// picture: past 255 means the source really carried more than eight
    /// bits, which an eight-bit export would have clipped.
    pub source_max: i32,
    /// The first word of the decoded synthetic red picture, hex.
    pub red_word: String,
    /// The first word of the decoded synthetic blue picture, hex.
    pub blue_word: String,
    /// Whether the decoded red picture still reads red: the packed layout
    /// matches the decoder's.
    pub layout_ok: bool,
    /// The decode-back's own notes.
    pub note: String,
    /// Where the stream was written.
    pub output: String,
}

/// Packs a deep `RGBA64LE` picture into `RGBA1010102` words: R in the low
/// ten bits, then G, then B, alpha's top two bits in 30..31 - the DRM
/// `RGBA1010102` order (`drm_fourcc.h`'s `RA30`), which is what the
/// platform's own buffers use. A full-scale sixteen-bit channel becomes
/// 1023; the two alpha bits take the top two of the source's alpha.
fn pack_1010102(source: &[u8], pixels: usize, out: &mut Vec<u8>) {
    out.clear();
    out.reserve(pixels * 4);
    for pixel in source.chunks_exact(8) {
        let channel = |at: usize| u16::from_le_bytes([pixel[at], pixel[at + 1]]) >> 6;
        let r = u32::from(channel(0));
        let g = u32::from(channel(2));
        let b = u32::from(channel(4));
        let a = u32::from(channel(6) >> 8) & 0x3;
        let word = r | (g << 10) | (b << 20) | (a << 30);
        out.extend_from_slice(&word.to_le_bytes());
    }
}

/// A solid `RGBA1010102` picture, for the layout probe.
fn solid_1010102(pixels: usize, (r, g, b): (u32, u32, u32)) -> Vec<u8> {
    let word = r | (g << 10) | (b << 20) | (3 << 30);
    let mut out = Vec::with_capacity(pixels * 4);
    for _ in 0..pixels {
        out.extend_from_slice(&word.to_le_bytes());
    }
    out
}

/// One encoded packet, waiting for the file.
struct Packet {
    data: Vec<u8>,
}

/// The platform's HEVC encoder, steered for the bench: same sync-buffer
/// shape as `encode::oh::Encoder`, minus the NV12-only contract, since the
/// picture here is `RGBA1010102` words at four bytes a pixel.
struct Sink {
    codec: oh::VideoEncoder,
    mime: oh::Mime,
    width: u32,
    height: u32,
    /// Bytes one picture is: four a pixel for RGBA and RGBA1010102, three
    /// for two for NV12 (docs/21).
    expected: usize,
    config: Option<Vec<u8>>,
    queue: VecDeque<Packet>,
    last_pts: Option<i64>,
    path: PathBuf,
}

impl Sink {
    fn open(
        mime: oh::Mime,
        width: u32,
        height: u32,
        pixel_format: i32,
        profile: Option<i32>,
        kbps: u32,
        cbr: bool,
        path: &Path,
    ) -> Result<Self> {
        let fail = |detail: String| Error::Ffi {
            operation: "oh ten-bit encoder",
            path: path.to_path_buf(),
            detail,
        };
        let mut codec =
            oh::VideoEncoder::create(mime).ok_or_else(|| fail(format!("no {mime} encoder")))?;
        let config = oh::VideoConfig {
            mime,
            width,
            height,
            frame_rate: RATE as f64,
            bitrate: kbps.saturating_mul(1000),
            bitrate_mode: Some(if cbr {
                oh::BitrateMode::Cbr
            } else {
                oh::BitrateMode::Vbr
            }),
            quality: None,
            i_frame_interval: 2,
            profile,
            pixel_format,
        };
        codec
            .configure(&config)
            .map_err(|error| fail(format!("configure: {error}")))?;
        codec.start().map_err(|error| fail(format!("start: {error}")))?;
        let pixels = width as usize * height as usize;
        let expected = if pixel_format == oh::ffi::pixel_format::AV_PIXEL_FORMAT_NV12 {
            pixels * 3 / 2
        } else {
            pixels * 4
        };
        Ok(Self {
            codec,
            mime,
            width,
            height,
            expected,
            config: None,
            queue: VecDeque::new(),
            last_pts: None,
            path: path.to_path_buf(),
        })
    }

    fn fail(&self, detail: String) -> Error {
        Error::Ffi {
            operation: "oh ten-bit encoder",
            path: self.path.clone(),
            detail,
        }
    }

    /// One picture, stamped in microseconds; what the encoder finished is
    /// left in the queue.
    fn push(&mut self, data: &[u8], pts_us: i64) -> Result<()> {
        if data.len() != self.expected {
            return Err(self.fail(format!(
                "the picture is {} bytes, not the {} its layout is at {}x{}",
                data.len(),
                self.expected,
                self.width,
                self.height
            )));
        }
        let started = Instant::now();
        loop {
            match self.codec.query_input(WAIT_US) {
                Ok(index) => {
                    let attr = oh::input_attr(pts_us, oh::ffi::buffer_flags::NONE);
                    return self
                        .codec
                        .push_input(index, data, &attr)
                        .map_err(|error| self.fail(format!("push input: {error}")));
                }
                Err(oh::Error::TryAgain) => {
                    self.drain(false)?;
                    if started.elapsed() >= PATIENCE {
                        return Err(Error::Stalled {
                            operation: "oh ten-bit encoder",
                            path: self.path.clone(),
                            detail: "the encoder took no picture in ten seconds".to_owned(),
                            hardware: true,
                        });
                    }
                    std::thread::sleep(WAIT);
                }
                Err(error) => return Err(self.fail(format!("query input: {error}"))),
            }
        }
    }

    /// Ends the stream and reads every packet still held.
    fn finish(&mut self) -> Result<()> {
        self.codec
            .notify_end(WAIT_US)
            .map_err(|error| self.fail(format!("eos: {error}")))?;
        self.drain(true)?;
        let _ = self.codec.stop();
        Ok(())
    }

    /// Reads what is ready, waiting for the end when `to_end`.
    fn drain(&mut self, to_end: bool) -> Result<()> {
        let started = Instant::now();
        let mut eos = false;
        loop {
            match self.codec.query_output(WAIT_US) {
                Ok(oh::OutputEvent::Buffer(index)) => {
                    eos |= self.take_output(index)?;
                }
                Ok(oh::OutputEvent::StreamChanged) => self.read_format()?,
                Err(oh::Error::TryAgain) => {
                    if !to_end || eos {
                        return Ok(());
                    }
                    if started.elapsed() >= PATIENCE {
                        return Err(Error::Stalled {
                            operation: "oh ten-bit encoder",
                            path: self.path.clone(),
                            detail: "the encoder held its last pictures".to_owned(),
                            hardware: true,
                        });
                    }
                    std::thread::sleep(WAIT);
                }
                Err(error) => return Err(self.fail(format!("output: {error}"))),
            }
            if !to_end || eos {
                return Ok(());
            }
        }
    }

    fn take_output(&mut self, index: u32) -> Result<bool> {
        let Some(buffer) = self.codec.output(index) else {
            return Err(self.fail("the output buffer would not come".to_owned()));
        };
        let pts_us = buffer.attr.pts;
        let config = buffer.is_codec_config();
        let eos = buffer.attr.flags & oh::ffi::buffer_flags::EOS != 0;
        let bytes = buffer.bytes().to_vec();
        drop(buffer);
        if bytes.is_empty() {
            // The end of the stream arrives with no bytes.
        } else if config || first_nal_type(&bytes, self.mime).is_some_and(|kind| {
            matches!((self.mime, kind), (oh::Mime::Hevc, 32 | 33 | 34))
        }) {
            if self.config.is_none() {
                self.config = Some(bytes);
            }
        } else {
            if let Some(last) = self.last_pts
                && pts_us <= last
            {
                return Ok(eos);
            }
            self.last_pts = Some(pts_us);
            self.queue.push_back(Packet { data: bytes });
        }
        Ok(eos)
    }

    fn read_format(&mut self) -> Result<()> {
        let Some(description) = self.codec.output_description() else {
            return Err(self.fail("the stream's format would not come".to_owned()));
        };
        if let Some(config) = description.codec_config
            && self.config.is_none()
            && !config.is_empty()
        {
            self.config = Some(config);
        }
        Ok(())
    }

    /// Writes every packet to `path`, the parameter sets ahead of the first
    /// one, and answers with the byte count.
    fn write(&mut self, path: &Path) -> Result<u64> {
        let mut out = Vec::new();
        let config = self.config.take();
        for (index, packet) in self.queue.drain(..).enumerate() {
            if index == 0 && let Some(config) = config.as_ref() {
                out.extend_from_slice(config);
            }
            out.extend_from_slice(&packet.data);
        }
        std::fs::write(path, &out).map_err(|error| Error::Io {
            path: path.to_path_buf(),
            source: error,
        })?;
        Ok(out.len() as u64)
    }
}

/// The type of the first NAL unit in `bytes`: `None` when they do not start
/// with a start code.
fn first_nal_type(bytes: &[u8], mime: oh::Mime) -> Option<u8> {
    let header = if bytes.starts_with(&[0, 0, 0, 1]) {
        bytes.get(4)?
    } else if bytes.starts_with(&[0, 0, 1]) {
        bytes.get(3)?
    } else {
        return None;
    };
    Some(match mime {
        oh::Mime::Avc => header & 0x1F,
        oh::Mime::Hevc => (header >> 1) & 0x3F,
    })
}

/// Reads `general_profile_idc` from the first SPS in an Annex B stream.
fn hevc_profile_idc(stream: &[u8]) -> i32 {
    let mut at = 0usize;
    while at + 4 < stream.len() {
        let sc = if stream[at..].starts_with(&[0, 0, 0, 1]) {
            4
        } else if stream[at..].starts_with(&[0, 0, 1]) {
            3
        } else {
            at += 1;
            continue;
        };
        let header = stream[at + sc];
        let kind = (header >> 1) & 0x3F;
        if kind == 33 {
            // The SPS's RBSP: one byte of vps/layers/nesting, then the
            // profile_tier_level's first byte carries profile_idc in its
            // low five bits.
            if let Some(profile) = stream.get(at + sc + 2) {
                let idc = i32::from(profile & 0x1F);
                if idc > 0 {
                    return idc;
                }
            }
        }
        at += sc + 1;
    }
    -1
}

/// Decodes `frames` pictures of the Annex B `path` with the platform's
/// decoder, asking for `RGBA1010102`, and reports the first word of each.
fn decode_words(path: &Path, width: u32, height: u32, frames: usize) -> Result<Vec<u32>> {
    let fail = |detail: String| Error::Ffi {
        operation: "decode back",
        path: path.to_path_buf(),
        detail,
    };
    let mut input = ffmpeg::format::input(path).map_err(|error| crate::ffi::fail("open", path, error))?;
    let index = input
        .streams()
        .best(ffmpeg::media::Type::Video)
        .ok_or_else(|| Error::NoVideoStream {
            path: path.to_path_buf(),
        })?
        .index();
    let mut codec = oh::VideoDecoder::create(oh::Mime::Hevc).ok_or_else(|| fail("no hevc decoder".to_owned()))?;
    codec
        .configure(&oh::DecoderConfig {
            mime: oh::Mime::Hevc,
            width,
            height,
            pixel_format: oh::ffi::pixel_format::AV_PIXEL_FORMAT_RGBA1010102,
        })
        .map_err(|error| fail(format!("configure: {error}")))?;
    codec.start().map_err(|error| fail(format!("start: {error}")))?;
    let mut words = Vec::new();
    let mut eos = false;
    let push = |codec: &mut oh::VideoDecoder, data: &[u8]| -> Result<()> {
        let started = Instant::now();
        loop {
            match codec.query_input(WAIT_US) {
                Ok(buffer) => {
                    return codec
                        .push_input(buffer, data, &oh::input_attr(0, oh::ffi::buffer_flags::NONE))
                        .map_err(|error| fail(format!("push: {error}")));
                }
                Err(oh::Error::TryAgain) if started.elapsed() < PATIENCE => {
                    std::thread::sleep(WAIT);
                }
                Err(error) => return Err(fail(format!("query input: {error}"))),
            }
        }
    };
    let read = |codec: &mut oh::VideoDecoder, words: &mut Vec<u32>, eos: &mut bool| -> Result<()> {
        let started = Instant::now();
        loop {
            match codec.query_output(WAIT_US) {
                Ok(oh::OutputEvent::StreamChanged) => continue,
                Ok(oh::OutputEvent::Buffer(buffer)) => {
                    let Some(picture) = codec.output(buffer) else {
                        continue;
                    };
                    let flag = picture.attr.flags;
                    let raw = picture.raw().to_vec();
                    drop(picture);
                    *eos = flag & oh::ffi::buffer_flags::EOS != 0;
                    if !raw.is_empty() {
                        words.push(u32::from_le_bytes([
                            raw[0], raw[1], raw[2], raw[3],
                        ]));
                    }
                    return Ok(());
                }
                Err(oh::Error::TryAgain) if started.elapsed() < PATIENCE => {
                    std::thread::sleep(WAIT);
                }
                Err(oh::Error::TryAgain) => return Ok(()),
                Err(error) => return Err(fail(format!("query output: {error}"))),
            }
        }
    };
    for item in input.packets() {
        if words.len() >= frames || eos {
            break;
        }
        let (stream, packet) = item.map_err(|error| crate::ffi::fail("read back", path, error))?;
        if stream.index() != index {
            continue;
        }
        let data = packet.data().unwrap_or_default().to_vec();
        push(&mut codec, &data)?;
        read(&mut codec, &mut words, &mut eos)?;
    }
    // The tail, for a parser that held the last unit back.
    if words.len() < frames && !eos {
        let _ = codec.notify_end(WAIT_US);
        let deadline = Instant::now() + std::time::Duration::from_secs(5);
        while words.len() < frames && !eos && Instant::now() < deadline {
            read(&mut codec, &mut words, &mut eos)?;
        }
    }
    let _ = codec.stop();
    if words.is_empty() {
        return Err(fail("no picture came back".to_owned()));
    }
    Ok(words)
}

/// The channel triple a packed word holds, read the way [`pack_1010102`]
/// writes it.
fn channels(word: u32) -> (u32, u32, u32) {
    (word & 0x3FF, (word >> 10) & 0x3FF, (word >> 20) & 0x3FF)
}

/// Runs the ten-bit encode: deep decode → pack → HEVC Main 10 encode →
/// write, then reads the stream back with the platform's own decoder to
/// check the layout and that the words really carry ten bits.
pub fn bench_encode_10bit(
    path: &Path,
    out: &Path,
    frames: u64,
    kbps: u32,
    cbr: bool,
) -> Result<DepthBench> {
    let mut bench = DepthBench {
        asked_kbps: kbps,
        output: out.display().to_string(),
        ..DepthBench::default()
    };
    let mut reader = Decoder::open(
        path,
        &DecodeOptions::default().deep(true).in_software(),
    )?;
    let (width, height) = (reader.width(), reader.height());
    if width == 0 || height == 0 {
        return Err(Error::Ffi {
            operation: "ten-bit bench",
            path: path.to_path_buf(),
            detail: "the source has no size".to_owned(),
        });
    }
    bench.width = width;
    bench.height = height;
    let pixels = width as usize * height as usize;
    let mut sink = Sink::open(
        oh::Mime::Hevc,
        width,
        height,
        oh::ffi::pixel_format::AV_PIXEL_FORMAT_RGBA1010102,
        Some(oh::ffi::hevc_profile::MAIN_10),
        kbps,
        cbr,
        out,
    )?;
    // Two synthetic pictures lead the stream: red, then blue. Their decoded
    // words say whether the packed layout is the one the platform reads.
    let mut packed = Vec::new();
    for (index, colour) in [(1023, 0, 0), (0, 0, 1023)].into_iter().enumerate() {
        packed = solid_1010102(pixels, colour);
        sink.push(&packed, index as i64 * 1_000_000 / RATE)?;
        bench.frames += 1;
    }
    let mut decoded_source = 0u64;
    for index in 0..frames {
        let started = Instant::now();
        let frame = reader
            .next_frame()?
            .ok_or_else(|| Error::Ffi {
                operation: "ten-bit bench",
                path: path.to_path_buf(),
                detail: "the source ended early".to_owned(),
            })?;
        bench.decode_ms += started.elapsed().as_secs_f64() * 1000.0;
        if frame.depth() != Depth::Sixteen {
            return Err(Error::Ffi {
                operation: "ten-bit bench",
                path: path.to_path_buf(),
                detail: "the source did not decode deep: no RGBA64 pictures".to_owned(),
            });
        }
        let started = Instant::now();
        pack_1010102(frame.pixels(), pixels, &mut packed);
        bench.pack_ms += started.elapsed().as_secs_f64() * 1000.0;
        if decoded_source == 0 {
            let words = (0..pixels.min(64))
                .map(|at| {
                    u32::from_le_bytes([
                        packed[at * 4],
                        packed[at * 4 + 1],
                        packed[at * 4 + 2],
                        packed[at * 4 + 3],
                    ])
                })
                .collect::<Vec<_>>();
            bench.source_max = words
                .iter()
                .flat_map(|word| {
                    let (r, g, b) = channels(*word);
                    [r, g, b]
                })
                .max()
                .unwrap_or(0) as i32;
        }
        decoded_source += 1;
        let started = Instant::now();
        sink.push(&packed, (index as i64 + 2) * 1_000_000 / RATE)?;
        bench.encode_ms += started.elapsed().as_secs_f64() * 1000.0;
        bench.frames += 1;
    }
    let started = Instant::now();
    sink.finish()?;
    bench.encode_ms += started.elapsed().as_secs_f64() * 1000.0;
    bench.profile_idc = sink
        .config
        .as_deref()
        .map(hevc_profile_idc)
        .unwrap_or(-1);
    bench.bytes = sink.write(out)?;
    if bench.profile_idc < 0 {
        // The parameter sets may have ridden the first packet instead.
        bench.profile_idc = std::fs::read(out)
            .map(|bytes| hevc_profile_idc(&bytes))
            .unwrap_or(-1);
    }
    let seconds = bench.frames as f64 / RATE as f64;
    bench.measured_kbps = if seconds > 0.0 {
        bench.bytes as f64 * 8.0 / seconds / 1000.0
    } else {
        0.0
    };
    // Read the stream back: the two synthetic pictures first, then the
    // source's own.
    match decode_words(out, width, height, 2) {
        Ok(words) => {
            let first = words.first().copied().unwrap_or(0);
            let second = words.get(1).copied().unwrap_or(0);
            bench.red_word = format!("{first:#010X}");
            bench.blue_word = format!("{second:#010X}");
            let (r, _, _) = channels(first);
            bench.layout_ok = r > 512;
            bench.note = format!(
                "red decoded r={} g={} b={} · blue decoded r={} g={} b={}",
                channels(first).0,
                channels(first).1,
                channels(first).2,
                channels(second).0,
                channels(second).1,
                channels(second).2
            );
        }
        Err(error) => bench.note = format!("read back failed: {error}"),
    }
    Ok(bench)
}

/// One layout's run in the encoder-input A/B (docs/21).
#[derive(Clone, Debug, Default)]
pub struct InputRun {
    /// "nv12" (swscale first) or "rgba" (the compositor's picture straight in).
    pub layout: String,
    /// RGBA frame → FFmpeg frame, milliseconds.
    pub stage_ms: f64,
    /// swscale RGBA → NV12, milliseconds.
    pub convert_ms: f64,
    /// NV12 planes repacked tight, milliseconds.
    pub pack_ms: f64,
    /// Into the codec's input buffer (copy + query), milliseconds.
    pub push_ms: f64,
    /// The three above, plus the end of the stream.
    pub encode_ms: f64,
    pub per_frame_ms: f64,
    pub bytes: u64,
    /// The decoded-back first picture at the probe patches, `r,g,b` each.
    pub patches: Vec<String>,
}

/// What the encoder-input A/B came to (docs/21): the same source pictures,
/// once through swscale into NV12 and once as RGBA straight into the
/// codec's own converter.
#[derive(Clone, Debug, Default)]
pub struct InputBench {
    pub width: u32,
    pub height: u32,
    pub frames: u64,
    pub runs: Vec<InputRun>,
    /// The source's own first picture at the same patches.
    pub source_patches: Vec<String>,
    /// Per channel, the mean absolute difference the decode-back showed
    /// between each layout and the source, and what it says.
    pub verdict: Vec<String>,
}

/// The probe patches: five points across the picture, as fractions.
const PATCHES: [(f64, f64); 5] = [
    (0.25, 0.25),
    (0.75, 0.25),
    (0.5, 0.5),
    (0.25, 0.75),
    (0.75, 0.75),
];

/// The RGB at each probe patch of a picture, as `r,g,b`.
fn patched(frame: &Frame) -> Vec<String> {
    let (width, height) = (frame.width(), frame.height());
    PATCHES
        .iter()
        .map(|(fx, fy)| {
            let x = ((width as f64 * fx) as u32).min(width - 1);
            let y = ((height as f64 * fy) as u32).min(height - 1);
            let [r, g, b, _] = frame.pixel(x, y).unwrap_or([0, 0, 0, 0]);
            format!("{r},{g},{b}")
        })
        .collect()
}

/// Reads the first picture of an Annex B stream back with the platform's
/// decoder, in software, as RGBA.
fn first_picture(path: &Path, width: u32, height: u32) -> Result<Frame> {
    let _ = (width, height);
    let mut reader = Decoder::open(path, &DecodeOptions::default().in_software())?;
    reader.next_frame()?.ok_or_else(|| Error::Ffi {
        operation: "read back",
        path: path.to_path_buf(),
        detail: "the stream had no picture".to_owned(),
    })
}

/// The mean absolute per-channel difference between two pictures' probe
/// patches, read as `r,g,b`.
fn patch_delta(source: &[String], other: &[String]) -> [f64; 3] {
    let mut sum = [0.0f64; 3];
    let mut count = 0.0f64;
    for (left, right) in source.iter().zip(other) {
        let parse = |text: &String| {
            let mut parts = text.split(',');
            [
                parts.next().and_then(|v| v.parse::<f64>().ok()).unwrap_or(0.0),
                parts.next().and_then(|v| v.parse::<f64>().ok()).unwrap_or(0.0),
                parts.next().and_then(|v| v.parse::<f64>().ok()).unwrap_or(0.0),
            ]
        };
        let (a, b) = (parse(left), parse(right));
        for channel in 0..3 {
            sum[channel] += (a[channel] - b[channel]).abs();
        }
        count += 1.0;
    }
    if count > 0.0 {
        [sum[0] / count, sum[1] / count, sum[2] / count]
    } else {
        [0.0; 3]
    }
}

/// The encoder-input A/B (docs/21): the same pictures, once the way
/// `encode.rs` has always done it - copied into an FFmpeg frame, converted
/// to NV12 by swscale in BT.709's coefficients, repacked tight - and once
/// as the compositor's RGBA handed to the codec's own converter. Each
/// stream is read back with the platform's decoder so the colour says what
/// the layout and the converter did.
pub fn bench_inputs(
    path: &Path,
    out_dir: &Path,
    frames: u64,
    kbps: u32,
    cbr: bool,
) -> Result<InputBench> {
    let mut bench = InputBench {
        frames,
        ..InputBench::default()
    };
    let (width, height) = {
        let info = crate::probe::probe(path)?;
        let video = info.require_video()?;
        (video.width, video.height)
    };
    bench.width = width;
    bench.height = height;
    let pixels = width as usize * height as usize;
    {
        let mut reader = Decoder::open(path, &DecodeOptions::default().deep(false))?;
        let frame = reader.next_frame()?.ok_or_else(|| Error::Ffi {
            operation: "encoder input bench",
            path: path.to_path_buf(),
            detail: "the source had no picture".to_owned(),
        })?;
        bench.source_patches = patched(&frame);
    }
    for (layout, pixel_format) in [
        ("nv12", oh::ffi::pixel_format::AV_PIXEL_FORMAT_NV12),
        ("rgba", oh::ffi::pixel_format::AV_PIXEL_FORMAT_RGBA),
    ] {
        let out = out_dir.join(format!("input-{layout}.h264"));
        let mut sink = Sink::open(
            oh::Mime::Avc,
            width,
            height,
            pixel_format,
            Some(oh::ffi::avc_profile::BASELINE),
            kbps,
            cbr,
            &out,
        )?;
        // The swscale path, set up exactly as `Encoder::open` sets it up.
        let mut scaler = (layout == "nv12")
            .then(|| {
                ffmpeg::software::scaling::Context::get(
                    ffmpeg::format::Pixel::RGBA,
                    width,
                    height,
                    ffmpeg::format::Pixel::NV12,
                    width,
                    height,
                    ffmpeg::software::scaling::Flags::BILINEAR,
                )
            })
            .transpose()
            .map_err(|error| crate::ffi::fail("scaler", path, error))?;
        if let Some(scaler) = &mut scaler {
            // SAFETY: `scaler` owns a live SwsContext; the tables are static.
            unsafe {
                let coefficients = ffmpeg::sys::sws_getCoefficients(ffmpeg::sys::SWS_CS_ITU709);
                ffmpeg::sys::sws_setColorspaceDetails(
                    scaler.as_mut_ptr(),
                    coefficients,
                    1,
                    coefficients,
                    0,
                    0,
                    1 << 16,
                    1 << 16,
                );
            }
        }
        let mut run = InputRun {
            layout: layout.to_owned(),
            ..InputRun::default()
        };
        let mut reader = Decoder::open(path, &DecodeOptions::default().deep(false))?;
        for index in 0..frames {
            let frame = reader.next_frame()?.ok_or_else(|| Error::Ffi {
                operation: "encoder input bench",
                path: path.to_path_buf(),
                detail: "the source ended early".to_owned(),
            })?;
            let pts = index as i64 * 1_000_000 / RATE;
            if let Some(scaler) = &mut scaler {
                let started = Instant::now();
                let mut rgba = ffmpeg::util::frame::video::Video::new(
                    ffmpeg::format::Pixel::RGBA,
                    width,
                    height,
                );
                {
                    let stride = rgba.stride(0);
                    let row = width as usize * 4;
                    let data = rgba.data_mut(0);
                    for (y, source) in frame.pixels().chunks_exact(row).enumerate() {
                        data[y * stride..y * stride + row].copy_from_slice(source);
                    }
                }
                run.stage_ms += started.elapsed().as_secs_f64() * 1000.0;
                let started = Instant::now();
                let mut converted = ffmpeg::util::frame::video::Video::empty();
                scaler
                    .run(&rgba, &mut converted)
                    .map_err(|error| crate::ffi::fail("convert", path, error))?;
                run.convert_ms += started.elapsed().as_secs_f64() * 1000.0;
                let started = Instant::now();
                let mut nv12 = Vec::with_capacity(pixels * 3 / 2);
                let luma = converted.data(0);
                let y_stride = converted.stride(0);
                for row in 0..height as usize {
                    nv12.extend_from_slice(&luma[row * y_stride..row * y_stride + width as usize]);
                }
                let chroma = converted.data(1);
                let uv_stride = converted.stride(1);
                for row in 0..height as usize / 2 {
                    nv12.extend_from_slice(&chroma[row * uv_stride..row * uv_stride + width as usize]);
                }
                run.pack_ms += started.elapsed().as_secs_f64() * 1000.0;
                let started = Instant::now();
                sink.push(&nv12, pts)?;
                run.push_ms += started.elapsed().as_secs_f64() * 1000.0;
            } else {
                let started = Instant::now();
                sink.push(frame.pixels(), pts)?;
                run.push_ms += started.elapsed().as_secs_f64() * 1000.0;
            }
        }
        let started = Instant::now();
        sink.finish()?;
        run.encode_ms = run.stage_ms + run.convert_ms + run.pack_ms + run.push_ms
            + started.elapsed().as_secs_f64() * 1000.0;
        run.per_frame_ms = if frames > 0 {
            run.encode_ms / frames as f64
        } else {
            0.0
        };
        run.bytes = sink.write(&out)?;
        match first_picture(&out, width, height) {
            Ok(frame) => {
                run.patches = patched(&frame);
                let direct = patch_delta(&bench.source_patches, &run.patches);
                // The same patches with red and blue exchanged: a wrong
                // layout shows up as a much smaller error that way.
                let swapped: Vec<String> = run
                    .patches
                    .iter()
                    .map(|text| {
                        let mut parts = text.split(',');
                        let r = parts.next().unwrap_or("0");
                        let g = parts.next().unwrap_or("0");
                        let b = parts.next().unwrap_or("0");
                        format!("{b},{g},{r}")
                    })
                    .collect();
                let crossed = patch_delta(&bench.source_patches, &swapped);
                let mean = (direct[0] + direct[1] + direct[2]) / 3.0;
                let crossed_mean = (crossed[0] + crossed[1] + crossed[2]) / 3.0;
                let verdict = if crossed_mean * 2.0 < mean {
                    format!(
                        "{layout}: 红蓝互换后误差从 {mean:.1} 掉到 {crossed_mean:.1} - 通道顺序反了"
                    )
                } else if mean < 6.0 {
                    format!("{layout}: 通道顺序一致，色差均值 {mean:.1}")
                } else {
                    format!(
                        "{layout}: 通道顺序一致，色差均值 {mean:.1}（R {:.1} G {:.1} B {:.1}）- 转换矩阵与 BT.709 有差",
                        direct[0], direct[1], direct[2]
                    )
                };
                bench.verdict.push(verdict);
            }
            Err(error) => bench.verdict.push(format!("{layout}: 回读失败 {error}")),
        }
        bench.runs.push(run);
    }
    Ok(bench)
}
