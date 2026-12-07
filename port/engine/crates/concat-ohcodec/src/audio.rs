// SPDX-License-Identifier: AGPL-3.0-or-later

//! The platform's audio encoder, in sync-buffer mode.
//!
//! The shape per block is the video encoder's: `query_input` for a free
//! input buffer, write the PCM into it, `push_input`; then `query_output`
//! for a coded packet, copy it out, and let [`AudioFrame`] go - which
//! returns the buffer to the codec. Each query takes a short timeout and
//! answers [`Error::TryAgain`] when the codec has nothing ready, so the
//! caller drives pacing and a wedged codec is a returned error, not a hang.
//!
//! The unified audio codec API (`OH_AudioCodec_*`, native_avcodec_audiocodec.h)
//! is used rather than the older `OH_AudioEncoder_*`: only the unified one
//! has the buffer-query calls sync mode needs (API 20+, the same key as the
//! video path).
//!
//! AAC is the one standard here. The mix is already 48 kHz stereo, and the
//! encoder takes 16-bit interleaved samples; its output is raw AAC (LATM
//! off) or ADTS, and the caller reads which from the first packet - the
//! MP4 muxer takes raw frames only.

use core::ffi::c_char;
use core::fmt;
use core::ptr::{self, NonNull};

use crate::encoder::{Format, OutputEvent};
use crate::error::{ErrCode, Error};
use crate::ffi::{self, keys, OH_AVCodec, OH_AVCodecBufferAttr};

/// What an audio encoder is configured with, ahead of
/// [`AudioEncoder::configure`].
#[derive(Clone, Debug)]
pub struct AudioConfig {
    /// Samples a second. The mix is 48,000.
    pub sample_rate: u32,
    /// Interleaved channels. The mix is two.
    pub channels: u32,
    /// Target rate, in bits a second.
    pub bitrate: u32,
    /// The profile, where the caller names one. `None` is the codec's own;
    /// AAC-LC is 0.
    pub profile: Option<i32>,
    /// The largest block a caller will push, in bytes. A hint for the
    /// codec's input buffers.
    pub max_input_size: i32,
}

impl Default for AudioConfig {
    fn default() -> Self {
        Self {
            sample_rate: 48_000,
            channels: 2,
            bitrate: 192_000,
            profile: Some(0),
            max_input_size: 8_192,
        }
    }
}

/// What the capability query found for the AAC encoder on this device.
#[derive(Clone, Debug)]
pub struct AudioInfo {
    /// The codec's own name, e.g. "OH.Media.Codec.Encoder.Audio.AAC".
    pub name: String,
    /// Instances the codec may run at once.
    pub instances: i32,
    /// Whether the platform calls it hardware. Most AAC encoders in media
    /// services are software; the field says what the device says.
    pub hardware: bool,
}

/// The output buffer a query handed back. Its bytes are read with
/// [`AudioFrame::bytes`]; dropping it returns the buffer to the encoder, and
/// the borrow that made it keeps any other call out until then.
pub struct AudioFrame<'a> {
    encoder: &'a mut AudioEncoder,
    /// The index the buffer was handed out at.
    pub index: u32,
    /// The buffer's own description: pts in microseconds, size, offset, flags.
    pub attr: OH_AVCodecBufferAttr,
    addr: *mut u8,
}

impl AudioFrame<'_> {
    /// The coded bytes. They live no longer than the borrow.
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
    /// for AAC, the AudioSpecificConfig.
    pub fn is_codec_config(&self) -> bool {
        self.attr.flags & ffi::buffer_flags::CODEC_DATA != 0
    }
}

impl Drop for AudioFrame<'_> {
    fn drop(&mut self) {
        // SAFETY: `index` is a live output buffer of this encoder.
        unsafe {
            let _ = ffi::OH_AudioCodec_FreeOutputBuffer(self.encoder.codec.as_ptr(), self.index);
        }
    }
}

/// The platform's audio encoder. One instance, one caller: every call takes
/// `&mut self`, which is the whole of the concurrency contract.
pub struct AudioEncoder {
    codec: NonNull<OH_AVCodec>,
}

// SAFETY: the handle is owned, and every entry point takes `&mut self`, so
// only one thread reaches the codec at a time. The NDK hands no callbacks
// in sync mode, so nothing calls back into us from another thread.
unsafe impl Send for AudioEncoder {}

impl AudioEncoder {
    /// Creates an AAC encoder. `None` when the platform has no audio codec
    /// for it at all.
    pub fn create() -> Option<Self> {
        // SAFETY: the NDK's own MIME string, and a live process-wide
        // pointer; the returned handle, when not null, is destroyed in
        // `Drop`.
        let mime = unsafe { ffi::OH_AVCODEC_MIMETYPE_AUDIO_AAC };
        let codec = unsafe { ffi::OH_AudioCodec_CreateByMime(mime, true) };
        NonNull::new(codec).map(|codec| Self { codec })
    }

    /// What the platform offers for AAC encoding, or `None` where it has no
    /// capability to report. A cheap, synchronous probe: nothing is opened.
    pub fn capability() -> Option<AudioInfo> {
        // SAFETY: the NDK's own MIME string.
        let mime = unsafe { ffi::OH_AVCODEC_MIMETYPE_AUDIO_AAC };
        // SAFETY: strings and ints; the capability is the NDK's own, held
        // for the process's lifetime, not freed by us.
        let capability = unsafe { ffi::OH_AVCodec_GetCapability(mime, true) };
        if capability.is_null() {
            return None;
        }
        // SAFETY: a capability pointer just handed back, non-null.
        let (name, instances, hardware) = unsafe {
            let raw = ffi::OH_AVCapability_GetName(capability);
            let name = if raw.is_null() {
                String::new()
            } else {
                core::ffi::CStr::from_ptr(raw).to_string_lossy().into_owned()
            };
            (
                name,
                ffi::OH_AVCapability_GetMaxSupportedInstances(capability),
                ffi::OH_AVCapability_IsHardware(capability),
            )
        };
        Some(AudioInfo {
            name,
            instances,
            hardware,
        })
    }

    /// Configures the encoder. Every field of `config` is told to the codec
    /// in its own words; what it refuses is the error.
    pub fn configure(&mut self, config: &AudioConfig) -> Result<(), Error> {
        // SAFETY: a fresh format, destroyed before the return.
        let mut format = Format::new();
        // The keys are the NDK's own symbols, not guessed strings: a wrong
        // key is a parameter the codec silently ignores.
        format.set_int_by_symbol(
            // SAFETY: statics the NDK exports; reading a pointer is sound.
            unsafe { ffi::OH_MD_KEY_AUD_SAMPLE_RATE },
            config.sample_rate as i32,
        );
        format.set_int_by_symbol(
            // SAFETY: as above.
            unsafe { ffi::OH_MD_KEY_AUD_CHANNEL_COUNT },
            config.channels as i32,
        );
        format.set_int_by_symbol(
            // SAFETY: as above.
            unsafe { ffi::OH_MD_KEY_AUDIO_SAMPLE_FORMAT },
            ffi::sample_format::S16LE,
        );
        if config.bitrate > 0 {
            format.set_long(keys::BITRATE, i64::from(config.bitrate));
        }
        if let Some(profile) = config.profile {
            format.set_int(keys::PROFILE, profile);
        }
        format.set_int(keys::MAX_INPUT_SIZE, config.max_input_size);
        // The buffer-query mode this wrapper drives: without it the query
        // API answers "operation not permitted", as on the video side.
        format.set_int_by_symbol(
            // SAFETY: a static the NDK exports; reading a pointer is sound.
            unsafe { ffi::OH_MD_KEY_ENABLE_SYNC_MODE },
            1,
        );
        // SAFETY: a live codec handle and format.
        let code = ErrCode(unsafe {
            ffi::OH_AudioCodec_Configure(self.codec.as_ptr(), format.as_mut_ptr())
        });
        code.is_ok().then_some(()).ok_or(Error::Codec(code))
    }

    /// Prepares and starts. Input buffers may be asked for after this.
    pub fn start(&mut self) -> Result<(), Error> {
        // SAFETY: a live codec handle.
        let code = ErrCode(unsafe { ffi::OH_AudioCodec_Prepare(self.codec.as_ptr()) });
        if !code.is_ok() {
            return Err(Error::Codec(code));
        }
        // SAFETY: as above.
        let code = ErrCode(unsafe { ffi::OH_AudioCodec_Start(self.codec.as_ptr()) });
        code.is_ok().then_some(()).ok_or(Error::Codec(code))
    }

    /// The index of a free input buffer, or [`Error::TryAgain`] once
    /// `timeout_us` has gone by. Zero asks and answers at once.
    pub fn query_input(&mut self, timeout_us: i64) -> Result<u32, Error> {
        let mut index = 0u32;
        // SAFETY: a live codec handle and a valid out-pointer.
        let code = ErrCode(unsafe {
            ffi::OH_AudioCodec_QueryInputBuffer(self.codec.as_ptr(), &mut index, timeout_us)
        });
        if code.is_ok() {
            Ok(index)
        } else {
            Err(Error::from(code))
        }
    }

    /// Writes `data` (interleaved 16-bit samples) into the input buffer
    /// `index` as the block stamped `pts_us` microseconds, with `flags`
    /// (the end of the stream is an empty buffer with the EOS flag), and
    /// hands it to the encoder. The buffer's room bounds `data`.
    pub fn push_input(
        &mut self,
        index: u32,
        data: &[u8],
        pts_us: i64,
        flags: u32,
    ) -> Result<(), Error> {
        // SAFETY: a live codec handle; the buffer is the codec's own until
        // pushed back.
        let buffer = unsafe { ffi::OH_AudioCodec_GetInputBuffer(self.codec.as_ptr(), index) };
        if buffer.is_null() {
            return Err(Error::Codec(ErrCode(3)));
        }
        // SAFETY: the buffer is live until `PushInputBuffer`, and its first
        // `capacity` bytes are writable.
        let capacity = unsafe { ffi::OH_AVBuffer_GetCapacity(buffer) };
        if capacity < 0 || data.len() > capacity as usize {
            return Err(Error::Codec(ErrCode(3)));
        }
        // SAFETY: as above; `data` is a caller slice of `data.len()` bytes.
        unsafe {
            ptr::copy_nonoverlapping(data.as_ptr(), ffi::OH_AVBuffer_GetAddr(buffer), data.len());
        }
        let attr = OH_AVCodecBufferAttr {
            pts: pts_us,
            size: data.len() as i32,
            offset: 0,
            flags,
        };
        // SAFETY: a live buffer and a plain struct pointer.
        let code = ErrCode(unsafe { ffi::OH_AVBuffer_SetBufferAttr(buffer, &attr) });
        if !code.is_ok() {
            return Err(Error::Codec(code));
        }
        // SAFETY: a live codec handle.
        let code = ErrCode(unsafe { ffi::OH_AudioCodec_PushInputBuffer(self.codec.as_ptr(), index) });
        code.is_ok().then_some(()).ok_or(Error::Codec(code))
    }

    /// Tells the encoder the input stream ends, in buffer mode by pushing an
    /// empty buffer with the EOS flag on a free input buffer.
    pub fn notify_end(&mut self, timeout_us: i64) -> Result<(), Error> {
        let index = self.query_input(timeout_us)?;
        self.push_input(index, &[], 0, ffi::buffer_flags::EOS)
    }

    /// What an output query came to: a buffer to read, or the stream's
    /// format having changed (read [`AudioEncoder::output_description`],
    /// then ask again).
    pub fn query_output(&mut self, timeout_us: i64) -> Result<OutputEvent, Error> {
        let mut index = 0u32;
        // SAFETY: a live codec handle and a valid out-pointer.
        let code = ErrCode(unsafe {
            ffi::OH_AudioCodec_QueryOutputBuffer(self.codec.as_ptr(), &mut index, timeout_us)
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
    /// [`AudioFrame::bytes`]. Dropping it returns the buffer to the encoder.
    pub fn output(&mut self, index: u32) -> Option<AudioFrame<'_>> {
        // SAFETY: a live codec handle; the buffer is live until freed.
        let buffer = unsafe { ffi::OH_AudioCodec_GetOutputBuffer(self.codec.as_ptr(), index) };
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
        // the borrow that `AudioFrame` holds.
        let addr = unsafe { ffi::OH_AVBuffer_GetAddr(buffer) };
        Some(AudioFrame {
            encoder: self,
            index,
            attr,
            addr,
        })
    }

    /// The stream's description, read on [`OutputEvent::StreamChanged`]: for
    /// AAC, the AudioSpecificConfig lives under `codec_config`.
    pub fn output_description(&mut self) -> Option<AudioDescription> {
        // SAFETY: a live codec handle; the format is ours to destroy.
        let raw = unsafe { ffi::OH_AudioCodec_GetOutputDescription(self.codec.as_ptr()) };
        if raw.is_null() {
            return None;
        }
        let format = Format::from_raw(raw);
        Some(AudioDescription {
            codec_config: format.buffer(keys::CODEC_CONFIG),
        })
    }

    /// Stops the codec. Buffers outstanding are invalidated; call this only
    /// once every output buffer has been returned.
    pub fn stop(&mut self) -> Result<(), Error> {
        // SAFETY: a live codec handle.
        let code = ErrCode(unsafe { ffi::OH_AudioCodec_Stop(self.codec.as_ptr()) });
        code.is_ok().then_some(()).ok_or(Error::Codec(code))
    }
}

impl Drop for AudioEncoder {
    fn drop(&mut self) {
        // SAFETY: our own handle, released once; `Destroy` stops and frees
        // whatever the codec still holds.
        unsafe {
            ffi::OH_AudioCodec_Destroy(self.codec.as_ptr());
        }
    }
}

impl fmt::Debug for AudioEncoder {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("AudioEncoder").finish()
    }
}

/// What [`AudioEncoder::output_description`] read.
#[derive(Debug, Default)]
pub struct AudioDescription {
    /// The AudioSpecificConfig, when the stream's format carried it.
    pub codec_config: Option<Vec<u8>>,
}

/// The MIME string of the AAC encoder, for logs.
pub fn aac_mime() -> &'static str {
    crate::ffi::mime::AUDIO_AAC
}

/// A `c_char` key's string, for logs; `None` when the symbol is null.
pub fn key_name(key: *const c_char) -> Option<String> {
    if key.is_null() {
        return None;
    }
    // SAFETY: the NDK's own NUL-terminated constants.
    Some(unsafe { core::ffi::CStr::from_ptr(key) }.to_string_lossy().into_owned())
}
