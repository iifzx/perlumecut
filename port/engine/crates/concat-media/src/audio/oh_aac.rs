// SPDX-License-Identifier: AGPL-3.0-or-later

//! HarmonyOS's own AAC encoder, through the AVCodec Kit's unified audio
//! codec. FFmpeg wraps no audio encoder on this platform, so a mix to AAC
//! is encoded here - the platform's encoder, licensed with the system, the
//! way Android's `android_aac.rs` uses MediaCodec - and FFmpeg only muxes
//! it.
//!
//! The contract with the muxer is the Android path's: the encoder's frames
//! are raw AAC (LATM off), the MP4 carries AAC-LC's two-byte
//! AudioSpecificConfig as its extradata, and every packet is stamped in
//! samples of the 48 kHz mix. ADTS-wrapped output, if the codec chooses it,
//! is unwrapped here rather than handed to the muxer, which cannot take it.
//!
//! ## Priming
//!
//! An AAC encoder holds its first samples back (look-ahead) and stamps its
//! packets as if it did not; the decoder then plays the mix later than the
//! file says. Android's delay is 2048 samples and measured. The platform's
//! here is measured on the device by the same click test (a 1.000 s click
//! encoded and decoded back), and [`set_delay_samples`] carries the answer
//! into every export; the bench does the measuring and sets it, so the
//! figure is one number for the build rather than a guess per file.

use std::path::Path;
use std::sync::atomic::{AtomicI64, Ordering};
use std::time::{Duration, Instant};

use concat_ohcodec::{AudioConfig, AudioEncoder, OutputEvent};
use ffmpeg_the_third as ffmpeg;
use ffmpeg_the_third::codec::encoder;

use super::{AudioBus, AudioClip, MixReport, MIX_RATE, run_mix};
use crate::error::{Error, Result};
use crate::ffi;

/// Samples per channel in one AAC frame, and so in each block fed.
const FRAME: usize = 1024;
/// Interleaved channels: the mix is stereo.
const CHANNELS: usize = 2;
const BITRATE: i32 = 192_000;
/// How long a buffer query waits before the caller tries again.
const WAIT: i64 = 2_000;
/// How many queries a block may spend waiting for an input buffer before
/// the encoder is called wedged (~100 ms of 2 ms asks).
const INPUT_TRIES: u32 = 50;
/// How long the flush may wait for the encoder's end of stream.
const FLUSH: Duration = Duration::from_secs(10);

/// The encoder's look-ahead in samples, as measured on the device: 2049
/// samples (42.7 ms) by the click test on WEB-W00 / API 26, 2026-11-23
/// (docs/12 §4.2). A build-time constant, not a bench-only value: an
/// export that runs before any bench must still subtract it. The bench
/// keeps [`set_delay_samples`] to re-measure and overwrite.
const MEASURED_DELAY: i64 = 2049;

/// The look-ahead every export subtracts: the measured default, or what
/// the bench last set.
static DELAY_SAMPLES: AtomicI64 = AtomicI64::new(MEASURED_DELAY);

/// The look-ahead the AAC encoder holds, in samples. The bench measures it
/// and calls this before exporting.
pub fn set_delay_samples(samples: i64) {
    DELAY_SAMPLES.store(samples.max(0), Ordering::Relaxed);
}

/// The look-ahead the export is subtracting, in samples.
pub fn delay_samples() -> i64 {
    DELAY_SAMPLES.load(Ordering::Relaxed)
}

/// The two bytes an MP4 carries for AAC-LC at 48 kHz stereo: object type 2,
/// rate index 3, channel configuration 2.
fn audio_specific_config() -> [u8; 2] {
    const RATES: [u32; 13] = [
        96_000, 88_200, 64_000, 48_000, 44_100, 32_000, 24_000, 22_050, 16_000, 12_000, 11_025,
        8_000, 7_350,
    ];
    let index = RATES.iter().position(|rate| *rate == MIX_RATE).unwrap_or(3) as u16;
    let bits = (2u16 << 11) | (index << 7) | ((CHANNELS as u16) << 3);
    bits.to_be_bytes()
}

/// One coded frame, stamped in samples from the start of the mix.
struct Packet {
    data: Vec<u8>,
    pts: i64,
}

/// The ADTS header's length, when the packet starts with one.
fn adts_header(bytes: &[u8]) -> Option<usize> {
    if bytes.len() >= 7 && bytes[0] == 0xFF && (bytes[1] & 0xF0) == 0xF0 {
        // Bit 0 of the second byte says whether the CRC is absent.
        Some(if bytes[1] & 0x01 != 0 { 7 } else { 9 })
    } else {
        None
    }
}

fn codec_error(operation: &'static str, path: &Path, detail: String) -> Error {
    Error::Ffi {
        operation,
        path: path.to_path_buf(),
        detail,
    }
}

fn stalled(path: &Path, detail: String, hardware: bool) -> Error {
    Error::Stalled {
        operation: "encode",
        path: path.to_path_buf(),
        detail,
        hardware,
    }
}

/// Feeds one block of interleaved 16-bit stereo at `pts_samples`, padded to
/// a whole AAC frame when it is the mix's last, and drains what the encoder
/// has ready into `out`.
fn feed(
    encoder: &mut AudioEncoder,
    data: &[u8],
    pts_samples: i64,
    out: &mut Vec<Packet>,
    config: &mut Option<Vec<u8>>,
    adts: &mut bool,
    seq: &mut i64,
    destination: &Path,
    hardware: bool,
) -> Result<()> {
    let frame_bytes = FRAME * CHANNELS * 2;
    let padded;
    let block = if data.len() < frame_bytes {
        padded = {
            let mut bytes = data.to_vec();
            bytes.resize(frame_bytes, 0);
            bytes
        };
        padded.as_slice()
    } else {
        data
    };
    let pts_us = pts_samples * 1_000 / i64::from(MIX_RATE);
    let mut tries = 0;
    loop {
        match encoder.query_input(WAIT) {
            Ok(index) => {
                encoder
                    .push_input(index, block, pts_us, 0)
                    .map_err(|error| codec_error("encode", destination, error.to_string()))?;
                return drain(
                    encoder,
                    out,
                    config,
                    adts,
                    seq,
                    false,
                    destination,
                    hardware,
                );
            }
            Err(concat_ohcodec::Error::TryAgain) => {
                tries += 1;
                if tries >= INPUT_TRIES {
                    return Err(stalled(destination, "no input buffer in 100 ms".to_owned(), hardware));
                }
            }
            Err(error) => {
                return Err(codec_error("encode", destination, error.to_string()));
            }
        }
    }
}

/// Takes every packet the encoder has ready, or with `to_end` every one up
/// to its end of stream. Codec-specific data is kept in `config`, not
/// written as a packet.
fn drain(
    encoder: &mut AudioEncoder,
    out: &mut Vec<Packet>,
    config: &mut Option<Vec<u8>>,
    adts: &mut bool,
    seq: &mut i64,
    to_end: bool,
    destination: &Path,
    hardware: bool,
) -> Result<()> {
    let deadline = Instant::now() + FLUSH;
    loop {
        match encoder.query_output(0) {
            Ok(OutputEvent::Buffer(index)) => {
                let Some(frame) = encoder.output(index) else {
                    return Err(codec_error(
                        "encode",
                        destination,
                        "the output buffer would not come".to_owned(),
                    ));
                };
                // The end of the stream arrives as a buffer with no bytes
                // and the flag set; there is nothing more to wait for.
                let eos = frame.attr.flags & concat_ohcodec::ffi::buffer_flags::EOS != 0;
                if frame.is_codec_config() {
                    if !frame.bytes().is_empty() {
                        *config = Some(frame.bytes().to_vec());
                    }
                } else {
                    let bytes = frame.bytes();
                    if !bytes.is_empty() {
                        let header = adts_header(bytes);
                        if header.is_some() {
                            *adts = true;
                        }
                        let data = match header {
                            Some(length) if bytes.len() > length => bytes[length..].to_vec(),
                            Some(_) => Vec::new(),
                            None => bytes.to_vec(),
                        };
                        if !data.is_empty() {
                            // AAC frames come out one 1024-sample frame at
                            // a time, in order; the encoder's own stamps are
                            // not trusted (the media service stamps what it
                            // likes, and the muxer rejects a repeat).
                            let pts = *seq;
                            *seq += FRAME as i64;
                            if pts < 6 * FRAME as i64 {
                                log::info!(
                                    "oh aac packet {}: attrib {:.1}ms -> {} samples",
                                    pts / FRAME as i64,
                                    frame.attr.pts as f64 / 1000.0,
                                    pts
                                );
                            }
                            out.push(Packet { data, pts });
                        }
                    }
                }
                drop(frame);
                if eos {
                    return Ok(());
                }
            }
            Ok(OutputEvent::StreamChanged) => {
                if let Some(description) = encoder.output_description()
                    && let Some(bytes) = description.codec_config
                    && !bytes.is_empty()
                {
                    *config = Some(bytes);
                }
            }
            Err(concat_ohcodec::Error::TryAgain) => {
                if !to_end {
                    return Ok(());
                }
                if Instant::now() >= deadline {
                    return Err(stalled(
                        destination,
                        "the encoder gave no end of stream when flushed".to_owned(),
                        hardware,
                    ));
                }
                std::thread::sleep(Duration::from_millis(1));
            }
            Err(error) => {
                return Err(codec_error("encode", destination, error.to_string()));
            }
        }
    }
}

/// [`super::mix_to_file_with`] for an AAC file on HarmonyOS: the mix through
/// the platform's encoder into the file FFmpeg muxes, cut to the mix's
/// length to the sample as the FFmpeg path cuts it.
pub(super) fn mix(
    clips: &[AudioClip],
    buses: &[AudioBus],
    duration: f64,
    destination: &Path,
    cancelled: &dyn Fn() -> bool,
) -> Result<MixReport> {
    let info = AudioEncoder::capability();
    let name = info
        .as_ref()
        .map(|info| info.name.clone())
        .filter(|name| !name.is_empty())
        .unwrap_or_else(|| "oh_aac".to_owned());
    let hardware = info.as_ref().is_some_and(|info| info.hardware);
    let mut aac = AudioEncoder::create().ok_or_else(|| Error::Ffi {
        operation: "create",
        path: destination.to_path_buf(),
        detail: "no AAC encoder on this device".to_owned(),
    })?;
    let config = AudioConfig {
        sample_rate: MIX_RATE,
        channels: CHANNELS as u32,
        bitrate: BITRATE as u32,
        profile: Some(0),
        max_input_size: (FRAME * CHANNELS * 2 * 2) as i32,
    };
    aac.configure(&config)
        .map_err(|error| codec_error("configure", destination, error.to_string()))?;
    aac.start()
        .map_err(|error| codec_error("start", destination, error.to_string()))?;

    let mut output = ffmpeg::format::output(destination)
        .map_err(|error| ffi::fail("create", destination, error))?;
    {
        let mut stream = output
            .add_stream(encoder::find(ffmpeg::codec::Id::None))
            .map_err(|error| ffi::fail("add stream", destination, error))?;
        stream.set_time_base(ffmpeg::Rational::new(1, MIX_RATE as i32));
        let extradata = audio_specific_config();
        // SAFETY: the stream was just made and owns its parameters; the
        // extradata is allocated by FFmpeg with the padding it requires,
        // and the parameters free it with the stream.
        unsafe {
            let parameters = (*stream.as_mut_ptr()).codecpar;
            (*parameters).codec_type = ffmpeg::media::Type::Audio.into();
            (*parameters).codec_id = ffmpeg::codec::Id::AAC.into();
            (*parameters).sample_rate = MIX_RATE as i32;
            (*parameters).frame_size = FRAME as i32;
            (*parameters).bit_rate = i64::from(BITRATE);
            ffmpeg::sys::av_channel_layout_default(&mut (*parameters).ch_layout, CHANNELS as i32);
            let config = ffmpeg::sys::av_mallocz(
                extradata.len() + ffmpeg::sys::AV_INPUT_BUFFER_PADDING_SIZE as usize,
            ) as *mut u8;
            if config.is_null() {
                return Err(Error::Ffi {
                    operation: "extradata",
                    path: destination.to_path_buf(),
                    detail: "out of memory".to_owned(),
                });
            }
            std::ptr::copy_nonoverlapping(extradata.as_ptr(), config, extradata.len());
            (*parameters).extradata = config;
            (*parameters).extradata_size = extradata.len() as i32;
        }
    }
    output
        .write_header()
        .map_err(|error| ffi::fail("write header", destination, error))?;
    let stream_time_base = output
        .stream(0)
        .map(|stream| stream.time_base())
        .unwrap_or(ffmpeg::Rational::new(1, MIX_RATE as i32));
    let samples = (duration.max(0.0) * f64::from(MIX_RATE)).round() as i64;
    let mut packets: Vec<Packet> = Vec::new();
    let mut codec_config: Option<Vec<u8>> = None;
    let mut adts = false;
    let mut first_pts: Option<i64> = None;
    let mut last_end: i64 = 0;
    let mut written = 0u64;
    let mut encode_ns: f64 = 0.0;
    let mut seq = 0i64;
    log::info!(
        "oh aac: {} delay {} samples, mix {:.3}s",
        name,
        delay_samples(),
        duration
    );

    let write = |packets: &mut Vec<Packet>,
                 output: &mut ffmpeg::format::context::Output|
     -> Result<(u64, Option<i64>, i64)> {
        let mut count = 0u64;
        let mut first = None;
        let mut end = 0i64;
        for packet in packets.drain(..) {
            if first.is_none() {
                first = Some(packet.pts);
            }
            let out_pts = packet.pts - DELAY_SAMPLES.load(Ordering::Relaxed);
            end = end.max(packet.pts + FRAME as i64);
            // Padding alone past the last sample is dropped, and the frame
            // across it cut there, as the FFmpeg path does.
            if out_pts >= samples {
                continue;
            }
            let duration = (FRAME as i64).min(samples - out_pts);
            if count < 6 {
                log::info!(
                    "oh aac write {}: pts {} samples (raw {}), dur {}, end {}",
                    count,
                    out_pts,
                    packet.pts,
                    duration,
                    samples
                );
            }
            let mut written = ffmpeg::Packet::copy(&packet.data);
            written.set_pts(Some(out_pts));
            written.set_dts(Some(out_pts));
            written.set_duration(duration);
            written.set_stream(0);
            written.rescale_ts(ffmpeg::Rational::new(1, MIX_RATE as i32), stream_time_base);
            written
                .write_interleaved(output)
                .map_err(|error| ffi::fail("write packet", destination, error))?;
            count += 1;
        }
        Ok((count, first, end))
    };

    let mut fed = 0i64;
    run_mix(
        clips,
        buses,
        (0.0, duration),
        "s16",
        Some(FRAME as u32),
        destination,
        |mixed| {
            if cancelled() {
                return Err(Error::Cancelled);
            }
            let started = Instant::now();
            let bytes = mixed.samples() * CHANNELS * 2;
            let plane = mixed.data(0);
            let pts = mixed.pts().unwrap_or(fed);
            feed(
                &mut aac,
                &plane[..bytes.min(plane.len())],
                pts,
                &mut packets,
                &mut codec_config,
                &mut adts,
                &mut seq,
                destination,
                hardware,
            )?;
            fed = pts + mixed.samples() as i64;
            let (count, first, end) = write(&mut packets, &mut output)?;
            written += count;
            if first_pts.is_none() {
                first_pts = first;
            }
            last_end = last_end.max(end);
            encode_ns += started.elapsed().as_secs_f64();
            Ok(())
        },
    )?;

    // The encoder's delay and a frame more of silence, so the mix's last
    // samples come out of it before the end of the stream.
    let frame_bytes = FRAME * CHANNELS * 2;
    let tail = vec![0u8; (delay_samples() as usize + FRAME) * CHANNELS * 2];
    let mut tail_pts = fed;
    let tail_started = Instant::now();
    for chunk in tail.chunks(frame_bytes) {
        feed(
            &mut aac,
            chunk,
            tail_pts,
            &mut packets,
            &mut codec_config,
            &mut adts,
            &mut seq,
            destination,
            hardware,
        )?;
        tail_pts += (chunk.len() / (CHANNELS * 2)) as i64;
    }
    aac.notify_end(WAIT)
        .map_err(|error| codec_error("flush", destination, error.to_string()))?;
    drain(
        &mut aac,
        &mut packets,
        &mut codec_config,
        &mut adts,
        &mut seq,
        true,
        destination,
        hardware,
    )?;
    encode_ns += tail_started.elapsed().as_secs_f64();
    let (count, first, end) = write(&mut packets, &mut output)?;
    written += count;
    if first_pts.is_none() {
        first_pts = first;
    }
    last_end = last_end.max(end);
    output
        .write_trailer()
        .map_err(|error| ffi::fail("write trailer", destination, error))?;
    let _ = aac.stop();
    Ok(MixReport {
        encoder: name,
        hardware,
        packets: written,
        codec_config: codec_config.as_ref().map_or(0, Vec::len),
        adts,
        bit_rate: i64::from(BITRATE),
        first_pts: first_pts.unwrap_or(0),
        last_end,
        encode_ms: encode_ns * 1000.0,
    })
}
