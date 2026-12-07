// SPDX-License-Identifier: AGPL-3.0-or-later

//! The platform's video decoder, in sync-buffer mode: the mirror of
//! [`crate::encoder`], fed packets and read pictures out of.
//!
//! The shape per packet: `query_input` for a free input buffer, write the
//! Annex B packet into it, `push_input`; then `query_output` for a decoded
//! picture, copy its planes out, and let [`OutputBuffer`] go. Output is
//! NV12, whose strides live in the stream description read on
//! [`OutputEvent::StreamChanged`] - a hardware decoder pads its planes,
//! and callers need [`OutputFormat::stride`] to read the picture properly.

use std::ffi::CString;
use core::fmt;
use core::ptr::{self, NonNull};

use crate::error::{ErrCode, Error};
use crate::ffi::{self, keys, OH_AVCodec, OH_AVCodecBufferAttr};
use crate::encoder::{Format, Mime, OutputEvent};

/// What a decoder is configured with, ahead of [`VideoDecoder::configure`].
#[derive(Clone, Debug)]
pub struct DecoderConfig {
    /// The standard to decode.
    pub mime: Mime,
    /// The stream's coded size, in pixels.
    pub width: u32,
    /// The stream's coded height, in pixels.
    pub height: u32,
    /// The pixel format the pictures come out in: NV12, where nothing else
    /// is said.
    pub pixel_format: i32,
}

impl Default for DecoderConfig {
    fn default() -> Self {
        Self {
            mime: Mime::Avc,
            width: 0,
            height: 0,
            pixel_format: ffi::pixel_format::AV_PIXEL_FORMAT_NV12,
        }
    }
}

/// What the capability query found for a decoder on this device.
#[derive(Clone, Debug)]
pub struct HardwareInfo {
    /// The codec's own name.
    pub name: String,
    /// The instances this codec may run at once.
    pub instances: i32,
}

/// The decoded picture an output buffer holds: NV12 planes at the stream's
/// own strides, read with [`DecodedPicture::luma`] and
/// [`DecodedPicture::chroma`].
pub struct DecodedPicture<'a> {
    decoder: &'a mut VideoDecoder,
    /// The index [`VideoDecoder::free_output`] takes back.
    pub index: u32,
    /// The buffer's own description: pts in microseconds, flags.
    pub attr: OH_AVCodecBufferAttr,
    addr: *mut u8,
    /// The stream's shape, read on the format change; the strides are the
    /// codec's own, often padded past the picture size.
    format: OutputFormat,
}

impl DecodedPicture<'_> {
    /// The luma plane, `width` wide at the codec's stride, `height` tall.
    pub fn luma(&self) -> &[u8] {
        let stride = self.format.stride as usize;
        let height = self.format.height as usize;
        let rows = stride * height;
        if self.addr.is_null() || self.attr.size < rows as i32 {
            return &[];
        }
        // SAFETY: the decoder handed this buffer out at `index`; between
        // `GetOutputBuffer` and its return the buffer holds the picture, as
        // the sync-mode contract reads.
        unsafe { core::slice::from_raw_parts(self.addr, rows) }
    }

    /// The chroma plane, interleaved UV: `width` pairs wide at the same
    /// stride, `height / 2` tall.
    pub fn chroma(&self) -> &[u8] {
        let stride = self.format.stride as usize;
        let height = self.format.height as usize;
        let rows = stride * (height / 2);
        // A codec that pads the luma plane's rows puts the chroma plane
        // `slice_height` rows in, not `height` rows in. Maleoon 920 报
        // `slice_h=0`，但 640x360 的 NV12 缓冲区是 368640B（= 640×384×1.5）：
        // 按 360 行取色度会提前 24 行，顶边绿带、彩虹渗色都是这个偏移。
        // 真实高度从 attr.size 推：size/stride 是 Y+UV 的总行数，色度在
        // 2/3 处开始；只有明显多出至少 8 行、且落在 8 行对齐上才算填充。
        let mut slice = self.format.slice_height.max(self.format.height) as usize;
        if self.format.slice_height == 0 && stride > 0 && self.attr.size > 0 {
            let total_rows = self.attr.size as usize / stride;
            let implied = total_rows * 2 / 3;
            if implied >= height + 8 && implied % 8 == 0 {
                slice = implied;
            }
        }
        let start = stride * slice;
        if self.addr.is_null() || self.attr.size < (start + rows) as i32 {
            return &[];
        }
        // SAFETY: as `luma`; the chroma plane follows the luma one.
        unsafe { core::slice::from_raw_parts(self.addr.add(start), rows) }
    }

    /// The strides and size the picture reads at; copy the planes out row
    /// by row, never as one block.
    pub fn format(&self) -> OutputFormat {
        self.format
    }

    /// The whole output buffer as the codec wrote it, `attr.size` bytes:
    /// the picture for formats whose layout [`Self::luma`] and
    /// [`Self::chroma`] do not describe - RGBA1010102's, where a ten-bit
    /// HDR decode lands. The units stay the codec's: ten-bit words for
    /// RGBA1010102, bytes for NV12.
    pub fn raw(&self) -> &[u8] {
        raw_picture(self)
    }

    /// Whether this buffer is codec-specific data rather than a picture.
    pub fn is_codec_config(&self) -> bool {
        self.attr.flags & crate::ffi::buffer_flags::CODEC_DATA != 0
    }
}

/// What a decoder advertises before it is opened: the profiles and output
/// pixel formats the capability API lists for it. The 10-bit question is
/// answered here first - a chip that lists no Main 10 profile, or no
/// RGBA1010102 output, has no HDR path to evaluate at all.
#[derive(Clone, Debug, Default)]
pub struct DecoderCapability {
    /// The codec's own name.
    pub name: String,
    /// Whether the platform calls it hardware.
    pub hardware: bool,
    /// The instances this codec may run at once.
    pub instances: i32,
    /// `OH_AVCProfile` / `OH_HEVCProfile` values, as listed.
    pub profiles: Vec<i32>,
    /// `OH_AVPixelFormat` values, as listed.
    pub pixel_formats: Vec<i32>,
}

/// The decoder's advertised capability for `mime`: the hardware one where
/// the device has it, the platform's other one otherwise. Cheap and
/// synchronous; nothing is opened.
pub fn decoder_capability(mime: Mime) -> Option<DecoderCapability> {
    let c_mime = CString::new(mime.as_str()).ok()?;
    // SAFETY: strings and ints; the capability is the NDK's own, held for
    // the process's lifetime, never freed by us.
    let hardware = unsafe {
        ffi::OH_AVCodec_GetCapabilityByCategory(
            c_mime.as_ptr(),
            false,
            ffi::OH_AVCAPABILITY_CATEGORY_HARDWARE,
        )
    };
    // SAFETY: as above.
    let capability = if hardware.is_null() {
        unsafe { ffi::OH_AVCodec_GetCapability(c_mime.as_ptr(), false) }
    } else {
        hardware
    };
    if capability.is_null() {
        return None;
    }
    // SAFETY: a capability pointer just handed back, non-null.
    let (name, is_hardware, instances) = unsafe {
        let raw = ffi::OH_AVCapability_GetName(capability);
        (
            if raw.is_null() {
                String::new()
            } else {
                core::ffi::CStr::from_ptr(raw).to_string_lossy().into_owned()
            },
            ffi::OH_AVCapability_IsHardware(capability),
            ffi::OH_AVCapability_GetMaxSupportedInstances(capability),
        )
    };
    let mut profiles_ptr: *const i32 = ptr::null();
    let mut profiles_count = 0u32;
    // SAFETY: a live capability and out-params; the array is the NDK's own,
    // read before anything could free it (nothing here does).
    let profiles = unsafe {
        if ErrCode(ffi::OH_AVCapability_GetSupportedProfiles(
            capability,
            &mut profiles_ptr,
            &mut profiles_count,
        ))
        .is_ok()
            && !profiles_ptr.is_null()
            && profiles_count > 0
        {
            core::slice::from_raw_parts(profiles_ptr, profiles_count as usize).to_vec()
        } else {
            Vec::new()
        }
    };
    let mut formats_ptr: *const i32 = ptr::null();
    let mut formats_count = 0u32;
    // SAFETY: as above.
    let pixel_formats = unsafe {
        if ErrCode(ffi::OH_AVCapability_GetVideoSupportedPixelFormats(
            capability,
            &mut formats_ptr,
            &mut formats_count,
        ))
        .is_ok()
            && !formats_ptr.is_null()
            && formats_count > 0
        {
            core::slice::from_raw_parts(formats_ptr, formats_count as usize).to_vec()
        } else {
            Vec::new()
        }
    };
    Some(DecoderCapability {
        name,
        hardware: is_hardware,
        instances,
        profiles,
        pixel_formats,
    })
}

/// The whole output buffer as the codec wrote it, `attr.size` bytes: the
/// picture for formats whose layout [`DecodedPicture::luma`] and
/// [`DecodedPicture::chroma`] do not describe - RGBA1010102's, where a
/// ten-bit HDR decode lands.
fn raw_picture<'a>(picture: &'a DecodedPicture<'_>) -> &'a [u8] {
    if picture.addr.is_null() || picture.attr.size <= 0 {
        return &[];
    }
    // SAFETY: as `luma`: the buffer is the decoder's own between
    // `GetOutputBuffer` and its return, and `attr.size` was read from it.
    unsafe { core::slice::from_raw_parts(picture.addr, picture.attr.size as usize) }
}

impl Drop for DecodedPicture<'_> {
    fn drop(&mut self) {
        // The net under the contract: a buffer the caller forgot to return
        // would wedge the decoder.
        // SAFETY: `index` is a live output buffer of this decoder.
        unsafe {
            let _ = ffi::OH_VideoDecoder_FreeOutputBuffer(self.decoder.codec.as_ptr(), self.index);
        }
    }
}

/// The stream's shape, as the decoder's format change carries it.
#[derive(Clone, Copy, Debug, Default)]
pub struct OutputFormat {
    /// The decoded picture's width, where the stream's cropped size
    /// differs from the coded one.
    pub width: u32,
    /// The decoded picture's height.
    pub height: u32,
    /// The luma plane's stride, in bytes. The chroma plane shares it.
    pub stride: u32,
    /// The plane stride in rows, where the codec pads the luma and chroma
    /// planes apart; the chroma plane starts `slice_height` rows into the
    /// buffer. Zero means it follows the luma plane directly.
    pub slice_height: u32,
}

/// The platform's video decoder. One instance, one caller: every call takes
/// `&mut self`, which is the whole of the concurrency contract.
pub struct VideoDecoder {
    codec: NonNull<OH_AVCodec>,
    mime: Mime,
    /// The stream's shape as last read, or the configured size before the
    /// first format change.
    format: OutputFormat,
}

// SAFETY: the handle is owned, and every entry point takes `&mut self`, so
// only one thread reaches the codec at a time. The NDK hands no callbacks
// in sync mode, so nothing calls back into us from another thread.
unsafe impl Send for VideoDecoder {}

impl VideoDecoder {
    /// Creates a decoder for `mime`, the device's hardware one when it has
    /// it. `None` when the platform has no codec for the standard at all.
    pub fn create(mime: Mime) -> Option<Self> {
        let c_mime = CString::new(mime.as_str()).ok()?;
        // SAFETY: a NUL-terminated string of the documented shape; the
        // returned handle, when not null, is destroyed in `Drop`.
        let codec = unsafe { ffi::OH_VideoDecoder_CreateByMime(c_mime.as_ptr()) };
        NonNull::new(codec).map(|codec| {
            Self {
                codec,
                mime,
                format: OutputFormat::default(),
            }
        })
    }

    /// Creates the decoder the platform publishes under `name`
    /// (`OH_VideoDecoder_CreateByName`). The capability list reports these
    /// names; `CreateByMime` only takes the platform's own pick, which on
    /// Kirin 9020 is not always the instance whose ranges allow the size
    /// (docs/19).
    pub fn create_by_name(name: &str, mime: Mime) -> Option<Self> {
        let c_name = CString::new(name).ok()?;
        // SAFETY: a NUL-terminated codec name from `OH_AVCapability_GetName`.
        let codec = unsafe { ffi::OH_VideoDecoder_CreateByName(c_name.as_ptr()) };
        NonNull::new(codec).map(|codec| {
            Self {
                codec,
                mime,
                format: OutputFormat::default(),
            }
        })
    }

    /// Opens `mime` at `width`x`height` step by step and writes down each
    /// answer: the capability query, create (by name or by MIME), configure
    /// (NV12), start and stop. The first failing step names itself, which
    /// `Decoder::open`'s `Option` cannot (docs/19 §六.1).
    pub fn probe(mime: Mime, width: u32, height: u32, name: Option<&str>) -> String {
        let mut out = String::new();
        match Self::hardware_support(mime, width, height) {
            Some(info) => {
                out.push_str(&format!("hardware_support: {} x{}\n", info.name, info.instances));
            }
            None => out.push_str("hardware_support: none\n"),
        }
        let mut codec = match name {
            Some(name) => {
                out.push_str(&format!("create_by_name {name}: "));
                Self::create_by_name(name, mime)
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
        match codec.configure(&DecoderConfig {
            mime,
            width,
            height,
            pixel_format: ffi::pixel_format::AV_PIXEL_FORMAT_NV12,
        }) {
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
                false,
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

    /// Configures the decoder: the stream's size and the output pixel
    /// format wanted.
    pub fn configure(&mut self, config: &DecoderConfig) -> Result<(), Error> {
        // SAFETY: a fresh format, destroyed before the return.
        let mut format = Format::new();
        format.set_int(keys::WIDTH, config.width as i32);
        format.set_int(keys::HEIGHT, config.height as i32);
        format.set_int(keys::PIXEL_FORMAT, config.pixel_format);
        // The buffer-query mode this wrapper drives: without it the query
        // API answers "operation not permitted" (docs/06). The key comes
        // linked, not hard-coded - see the extern block in `ffi`.
        format.set_int_by_symbol(
            // SAFETY: a static the NDK exports; reading a pointer is sound.
            unsafe { ffi::OH_MD_KEY_ENABLE_SYNC_MODE },
            1,
        );
        // The shape until the stream's own description says otherwise.
        self.format = OutputFormat {
            width: config.width,
            height: config.height,
            stride: config.width,
            slice_height: 0,
        };
        // SAFETY: a live codec handle and format.
        let code = ErrCode(unsafe {
            ffi::OH_VideoDecoder_Configure(self.codec.as_ptr(), format.as_mut_ptr())
        });
        code.is_ok().then_some(()).ok_or(Error::Codec(code))
    }

    /// Prepares and starts. Input buffers may be asked for after this.
    pub fn start(&mut self) -> Result<(), Error> {
        // SAFETY: a live codec handle.
        let code = ErrCode(unsafe { ffi::OH_VideoDecoder_Prepare(self.codec.as_ptr()) });
        if !code.is_ok() {
            return Err(Error::Codec(code));
        }
        // SAFETY: as above.
        let code = ErrCode(unsafe { ffi::OH_VideoDecoder_Start(self.codec.as_ptr()) });
        code.is_ok().then_some(()).ok_or(Error::Codec(code))
    }

    /// The index of a free input buffer, or [`Error::TryAgain`] once
    /// `timeout_us` has gone by. Zero asks and answers at once.
    pub fn query_input(&mut self, timeout_us: i64) -> Result<u32, Error> {
        let mut index = 0u32;
        // SAFETY: a live codec handle and a valid out-pointer.
        let code = ErrCode(unsafe {
            ffi::OH_VideoDecoder_QueryInputBuffer(self.codec.as_ptr(), &mut index, timeout_us)
        });
        if code.is_ok() {
            Ok(index)
        } else {
            Err(Error::from(code))
        }
    }

    /// Writes `data` into the input buffer `index` as the packet of `pts`
    /// microseconds, with `flags` (the end of the stream is an empty buffer
    /// with the EOS flag), and hands it to the decoder. The buffer's room
    /// bounds `data`.
    pub fn push_input(
        &mut self,
        index: u32,
        data: &[u8],
        attr: &OH_AVCodecBufferAttr,
    ) -> Result<(), Error> {
        // SAFETY: a live codec handle; the buffer is the codec's own until
        // pushed back.
        let buffer = unsafe { ffi::OH_VideoDecoder_GetInputBuffer(self.codec.as_ptr(), index) };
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
            pts: attr.pts,
            size: data.len() as i32,
            offset: 0,
            flags: attr.flags,
        };
        // SAFETY: a live buffer and a plain struct pointer.
        let code = ErrCode(unsafe { ffi::OH_AVBuffer_SetBufferAttr(buffer, &attr) });
        if !code.is_ok() {
            return Err(Error::Codec(code));
        }
        // SAFETY: a live codec handle.
        let code = ErrCode(unsafe { ffi::OH_VideoDecoder_PushInputBuffer(self.codec.as_ptr(), index) });
        code.is_ok().then_some(()).ok_or(Error::Codec(code))
    }

    /// Tells the decoder the input stream ends, in buffer mode by pushing an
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

    /// What an output query came to: a picture to read, or the stream's
    /// format having changed (read [`VideoDecoder::output_format`], then ask
    /// again).
    pub fn query_output(&mut self, timeout_us: i64) -> Result<OutputEvent, Error> {
        let mut index = 0u32;
        // SAFETY: a live codec handle and a valid out-pointer.
        let code = ErrCode(unsafe {
            ffi::OH_VideoDecoder_QueryOutputBuffer(self.codec.as_ptr(), &mut index, timeout_us)
        });
        if code.is_ok() {
            Ok(OutputEvent::Buffer(index))
        } else if code.is_stream_changed() {
            Ok(OutputEvent::StreamChanged)
        } else {
            Err(Error::from(code))
        }
    }

    /// The decoded picture for `index`, its planes read via
    /// [`DecodedPicture::luma`] and [`DecodedPicture::chroma`]. Dropping it
    /// returns the buffer to the decoder.
    pub fn output(&mut self, index: u32) -> Option<DecodedPicture<'_>> {
        // SAFETY: a live codec handle; the buffer is live until freed.
        let buffer = unsafe { ffi::OH_VideoDecoder_GetOutputBuffer(self.codec.as_ptr(), index) };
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
        // the borrow that `DecodedPicture` holds.
        let addr = unsafe { ffi::OH_AVBuffer_GetAddr(buffer) };
        let format = self.format;
        Some(DecodedPicture {
            decoder: self,
            index,
            attr,
            addr,
            format,
        })
    }

    /// The stream's shape, read on [`OutputEvent::StreamChanged`] and again
    /// whenever a picture is read: the strides are the codec's own.
    pub fn output_format(&mut self) -> Option<OutputFormat> {
        // SAFETY: a live codec handle; the format is ours to destroy.
        let raw = unsafe { ffi::OH_VideoDecoder_GetOutputDescription(self.codec.as_ptr()) };
        if raw.is_null() {
            return None;
        }
        let format = Format::from_raw(raw);
        let width = format.int(keys::VIDEO_PIC_WIDTH).unwrap_or(0).max(0) as u32;
        let height = format.int(keys::VIDEO_PIC_HEIGHT).unwrap_or(0).max(0) as u32;
        let stride = format.int(keys::VIDEO_STRIDE).unwrap_or(0).max(0) as u32;
        let slice_height = format.int(keys::VIDEO_SLICE_HEIGHT).unwrap_or(0).max(0) as u32;
        if width == 0 || height == 0 {
            return None;
        }
        self.format = OutputFormat {
            width,
            height,
            stride: if stride > 0 { stride } else { width },
            slice_height,
        };
        Some(self.format)
    }

    /// The stream's shape as last read, or the decoder's configured size
    /// before the first format change.
    pub fn format(&self) -> OutputFormat {
        self.format
    }

    /// Returns the output buffer `index` after its planes were copied.
    pub fn free_output(&mut self, index: u32) -> Result<(), Error> {
        // SAFETY: a live codec handle and an output buffer of its own.
        let code = ErrCode(unsafe { ffi::OH_VideoDecoder_FreeOutputBuffer(self.codec.as_ptr(), index) });
        code.is_ok().then_some(()).ok_or(Error::Codec(code))
    }

    /// Drops everything the decoder holds: packets inside and pictures out.
    /// What a seek asks for; the caller feeds the new position from here.
    pub fn flush(&mut self) -> Result<(), Error> {
        // SAFETY: a live codec handle.
        let code = ErrCode(unsafe { ffi::OH_VideoDecoder_Flush(self.codec.as_ptr()) });
        code.is_ok().then_some(()).ok_or(Error::Codec(code))
    }

    /// Stops the codec. Buffers outstanding are invalidated; call this only
    /// once every output buffer has been returned.
    pub fn stop(&mut self) -> Result<(), Error> {
        // SAFETY: a live codec handle.
        let code = ErrCode(unsafe { ffi::OH_VideoDecoder_Stop(self.codec.as_ptr()) });
        code.is_ok().then_some(()).ok_or(Error::Codec(code))
    }

    /// The standard this instance decodes.
    pub fn mime(&self) -> Mime {
        self.mime
    }
}

impl Drop for VideoDecoder {
    fn drop(&mut self) {
        // SAFETY: our own handle, released once; `Destroy` stops and frees
        // whatever the codec still holds.
        unsafe {
            ffi::OH_VideoDecoder_Destroy(self.codec.as_ptr());
        }
    }
}

impl fmt::Debug for VideoDecoder {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("VideoDecoder").field("mime", &self.mime).finish()
    }
}
