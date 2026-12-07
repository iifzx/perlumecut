// SPDX-License-Identifier: AGPL-3.0-or-later

//! The raw OH_AVCodec C API, hand-bound from the NDK's headers
//! (`multimedia/player_framework/`). Hand-written rather than bindgen: the
//! surface is a few dozen functions over four opaque handles, and skipping
//! bindgen skips its resource-dir dance on the ohos NDK entirely (docs/04
//! 坑 6-9). Everything here mirrors one header function; the safe wrappers
//! in [`crate::encoder`] and [`crate::decoder`] are the ones to call.
//!
//! ## Documented key strings
//!
//! The format keys (`OH_MD_KEY_WIDTH` and friends) are `extern const char *`
//! globals in the NDK. Their values are stable documented strings, so they
//! are hard-coded here as the NDK's samples do, which keeps the link surface
//! to the four media libraries and nothing more.

#![allow(non_camel_case_types, missing_docs, dead_code)]

use core::ffi::{c_char, c_int};

/// `OH_AVCodec *` - an encoder or decoder instance. Opaque.
#[repr(C)]
pub struct OH_AVCodec {
    _private: [u8; 0],
}

/// `OH_AVFormat *` - a media format, key/value typed. Opaque.
#[repr(C)]
pub struct OH_AVFormat {
    _private: [u8; 0],
}

/// `OH_AVBuffer *` - a codec-owned data buffer. Opaque.
#[repr(C)]
pub struct OH_AVBuffer {
    _private: [u8; 0],
}

/// `OH_AVCapability *` - a codec capability, read-only. Opaque.
#[repr(C)]
pub struct OH_AVCapability {
    _private: [u8; 0],
}

/// `OHNativeWindow *` (external_window.h): the buffer queue an encoder pulls
/// its input pictures from in surface mode. Opaque; the codec owns the one
/// `OH_VideoEncoder_GetSurface` hands out.
#[repr(C)]
pub struct OHNativeWindow {
    _private: [u8; 0],
}

/// `OHNativeWindowBuffer *` (external_window.h): one buffer of that queue,
/// dequeued with `OH_NativeWindow_NativeWindowRequestBuffer` and handed back
/// with `OH_NativeWindow_NativeWindowFlushBuffer`. Opaque.
#[repr(C)]
pub struct OHNativeWindowBuffer {
    _private: [u8; 0],
}

/// `OH_NativeBuffer *` (native_buffer.h): the graphics buffer behind a window
/// buffer, the handle `OH_NativeBuffer_Map` maps for the CPU. Opaque.
#[repr(C)]
pub struct OH_NativeBuffer {
    _private: [u8; 0],
}

/// `Rect` (external_window.h): one dirty rectangle of a flush.
#[repr(C)]
#[derive(Clone, Copy, Debug, Default)]
pub struct Rect {
    pub x: i32,
    pub y: i32,
    pub w: u32,
    pub h: u32,
}

/// `Region` (external_window.h): the dirty area of a flushed buffer. A null
/// `rects` with a zero count says "all of it", which is what a producer
/// writing the whole picture means.
#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct Region {
    pub rects: *mut Rect,
    pub rect_number: i32,
}

impl Default for Region {
    fn default() -> Self {
        Self {
            rects: core::ptr::null_mut(),
            rect_number: 0,
        }
    }
}

/// `BufferHandle` (buffer_handle.h): the geometry of a dequeued surface
/// buffer, read through `OH_NativeWindow_GetBufferHandleFromNative`. This is
/// the one place the platform says which pixel layout its surface really
/// wants - docs/21 §八.1's question, since the capability table only lists
/// what the encoder can be *configured* with.
#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct BufferHandle {
    /// The dma-buf fd, or -1 where the buffer has none.
    pub fd: i32,
    /// The visible width, in pixels.
    pub width: i32,
    /// The row stride, in bytes (not pixels).
    pub stride: i32,
    /// The visible height, in rows.
    pub height: i32,
    /// The buffer's size, in bytes.
    pub size: i32,
    /// A `PixelFormat` code (see [`buffer_format`]).
    pub format: i32,
    /// A `NATIVEBUFFER_USAGE_*` bit set.
    pub usage: u64,
    /// The CPU address, when the allocator already mapped it; null otherwise.
    pub vir_addr: *mut core::ffi::c_void,
    /// The shared-memory key.
    pub key: i32,
    /// The physical address, where the allocator knows it.
    pub phy_addr: u64,
    /// Reserved fds following the struct.
    pub reserve_fds: u32,
    /// Reserved ints following the struct.
    pub reserve_ints: u32,
    /// The reserved tail itself (a flexible array in C).
    pub reserve: [i32; 0],
}

impl Default for BufferHandle {
    fn default() -> Self {
        Self {
            fd: -1,
            width: 0,
            stride: 0,
            height: 0,
            size: 0,
            format: 0,
            usage: 0,
            vir_addr: core::ptr::null_mut(),
            key: 0,
            phy_addr: 0,
            reserve_fds: 0,
            reserve_ints: 0,
            reserve: [],
        }
    }
}

/// `OH_NativeBuffer_Config` (native_buffer.h).
#[repr(C)]
#[derive(Clone, Copy, Debug, Default)]
pub struct OH_NativeBuffer_Config {
    pub width: i32,
    pub height: i32,
    pub format: i32,
    pub usage: i32,
    pub stride: i32,
}

/// The layout codes a `BufferHandle.format` carries: `NATIVEBUFFER_PIXEL_FMT`
/// from native_buffer/buffer_common.h. **Not** `PixelFormat`'s numbering and
/// **not** `OH_AVPixelFormat`'s - docs/22 got there the hard way: a queue
/// told 9 (which is RGBA_5551 here, not NV12) allocates a 2-byte pixel, and
/// a queue told 3 (RGB_565) allocates exactly what docs/22 first mistook for
/// "RGBA_8888 working". The window's `SET_FORMAT` takes the same codes.
pub mod buffer_format {
    /// RGB565.
    pub const RGB_565: i32 = 3;
    /// RGBA8888, four bytes a pixel. (Counted from `CLUT8 = 0` in the
    /// header, and confirmed on the device: format 12 allocates stride =
    /// width x 4.)
    pub const RGBA_8888: i32 = 12;
    /// YCbCr 422 semi-planar, eight bits.
    pub const YCBCR_422_SP: i32 = 22;
    /// YCbCr 420 semi-planar, eight bits - what every other header calls NV12.
    pub const YCBCR_420_SP: i32 = 24;
    /// YCrCb 420 semi-planar, eight bits - NV21.
    pub const YCRCB_420_SP: i32 = 25;
    /// YCbCr 420 planar, eight bits - I420. (docs/22's first corrected
    /// attempt used this one by mistake: it allocates 1.5 planes like NV12.)
    pub const YCBCR_420_P: i32 = 28;
    /// RGBA 10:10:10:2, four bytes a pixel.
    pub const RGBA_1010102: i32 = 34;
    /// YCbCr 420 semi-planar, ten bits in sixteen-bit words - P010.
    pub const YCBCR_P010: i32 = 35;
    /// YCrCb 420 semi-planar, ten bits in sixteen-bit words.
    pub const YCRCB_P010: i32 = 36;
    /// RGBA half float, eight bytes a pixel. (What format 39 turns out to
    /// be; docs/22's second corrected attempt asked for P010 with that
    /// number and got a 16.6 MB buffer.)
    pub const RGBA16_FLOAT: i32 = 39;
}

/// `NativeErrorCode` (native_window/graphic_error_code.h): the codes the
/// window's producer calls answer with. They are not `OH_AVErrCode`s, and
/// their numbers live in the 30..60 million range - which is how the probe
/// tells "the codec refused" from "the queue refused" (docs/22).
pub mod native_error {
    /// The call completed.
    pub const OK: i32 = 0;
    /// No free buffer right now.
    pub const NO_BUFFER: i32 = 40601000;
    /// The queue has no consumer attached.
    pub const NO_CONSUMER: i32 = 41202000;
    /// The queue's buffers are all out.
    pub const BUFFER_QUEUE_FULL: i32 = 41209000;
    /// The codec has not set the queue up.
    pub const NOT_INIT: i32 = 41203000;
    /// The request makes no sense in this state.
    pub const INVALID_OPERATION: i32 = 41201000;
    /// The layout is not one the window supports.
    pub const UNSUPPORTED: i32 = 50102000;
    /// Anything else the window subsystem hit.
    pub const UNKNOWN: i32 = 50002000;
}

/// The window subsystem's own name for a `NativeErrorCode`, for a report
/// that has to say who refused.
pub fn native_error_name(code: i32) -> &'static str {
    match code {
        native_error::OK => "ok",
        native_error::NO_BUFFER => "no buffer",
        native_error::NO_CONSUMER => "no consumer",
        native_error::BUFFER_QUEUE_FULL => "buffer queue full",
        native_error::NOT_INIT => "not init",
        native_error::INVALID_OPERATION => "invalid operation",
        native_error::UNSUPPORTED => "unsupported",
        native_error::UNKNOWN => "unknown",
        _ => "window error",
    }
}

/// The `NATIVEBUFFER_PIXEL_FMT`'s short name, for a report line.
pub fn layout_name_for_format(format: i32) -> &'static str {
    match format {
        buffer_format::RGB_565 => "RGB565",
        buffer_format::RGBA_8888 => "RGBA8888",
        buffer_format::YCBCR_422_SP => "YUV422SP",
        buffer_format::YCBCR_420_SP => "NV12",
        buffer_format::YCRCB_420_SP => "NV21",
        buffer_format::YCBCR_420_P => "I420",
        buffer_format::RGBA_1010102 => "RGBA1010102",
        buffer_format::YCBCR_P010 => "P010",
        buffer_format::YCRCB_P010 => "P010(V)",
        buffer_format::RGBA16_FLOAT => "RGBA16F",
        _ => "?",
    }
}

/// `NativeWindowOperation` (external_window.h), in the header's order -
/// [`OH_NativeWindow_NativeWindowHandleOpt`] takes these as its opcode.
pub mod window_op {
    /// `SET_BUFFER_GEOMETRY`: `int32_t width, int32_t height`.
    pub const SET_BUFFER_GEOMETRY: i32 = 0;
    /// `GET_BUFFER_GEOMETRY`: `int32_t *height, int32_t *width` (height first).
    pub const GET_BUFFER_GEOMETRY: i32 = 1;
    /// `GET_FORMAT`: `int32_t *format`, a `PixelFormat`.
    pub const GET_FORMAT: i32 = 2;
    /// `SET_FORMAT`: `int32_t format`, a `PixelFormat`.
    pub const SET_FORMAT: i32 = 3;
    /// `GET_USAGE`: `uint64_t *usage`.
    pub const GET_USAGE: i32 = 4;
    /// `SET_USAGE`: `uint64_t usage`.
    pub const SET_USAGE: i32 = 5;
}

// The async-mode callbacks (`OH_AVCodecCallback`, native_avcodec_base.h), the
// shape a codec reports through when it is *not* in sync-buffer mode. Surface
// mode is the reason they are here: docs/21 §八.1's minimal check only needs
// the surface itself, but a surface encoder that is asked to produce packets
// has to be run the way the platform's own samples run it - callbacks in,
// buffers out.

/// `OH_AVCodecOnError`: the codec reports a failure.
pub type OH_AVCodecOnError =
    extern "C" fn(codec: *mut OH_AVCodec, error_code: i32, user_data: *mut core::ffi::c_void);

/// `OH_AVCodecOnStreamChanged`: the stream's description changed.
pub type OH_AVCodecOnStreamChanged = extern "C" fn(
    codec: *mut OH_AVCodec,
    format: *mut OH_AVFormat,
    user_data: *mut core::ffi::c_void,
);

/// `OH_AVCodecOnNeedInputBuffer`: an input buffer wants data.
pub type OH_AVCodecOnNeedInputBuffer = extern "C" fn(
    codec: *mut OH_AVCodec,
    index: u32,
    buffer: *mut OH_AVBuffer,
    user_data: *mut core::ffi::c_void,
);

/// `OH_AVCodecOnNewOutputBuffer`: an output buffer is ready.
pub type OH_AVCodecOnNewOutputBuffer = extern "C" fn(
    codec: *mut OH_AVCodec,
    index: u32,
    buffer: *mut OH_AVBuffer,
    user_data: *mut core::ffi::c_void,
);

/// `OH_AVCodecCallback` (native_avcodec_base.h): all four pointers, in the
/// header's order. `#[repr(C)]` matters: the NDK reads this by field offset.
#[repr(C)]
pub struct OH_AVCodecCallback {
    pub on_error: Option<OH_AVCodecOnError>,
    pub on_stream_changed: Option<OH_AVCodecOnStreamChanged>,
    pub on_need_input_buffer: Option<OH_AVCodecOnNeedInputBuffer>,
    pub on_new_output_buffer: Option<OH_AVCodecOnNewOutputBuffer>,
}

/// `OH_AVCodecBufferAttr` (native_avbuffer_info.h): the pts is microseconds.
#[repr(C)]
#[derive(Clone, Copy, Debug, Default)]
pub struct OH_AVCodecBufferAttr {
    pub pts: i64,
    pub size: i32,
    pub offset: i32,
    pub flags: u32,
}

/// `OH_AVRange` (native_avcapability.h).
#[repr(C)]
#[derive(Clone, Copy, Debug, Default)]
pub struct OH_AVRange {
    pub min: i32,
    pub max: i32,
}

/// `OH_AVCodecCategory`: hardware or software.
pub const OH_AVCAPABILITY_CATEGORY_HARDWARE: c_int = 0;
/// See [`OH_AVCAPABILITY_CATEGORY_HARDWARE`].
pub const OH_AVCAPABILITY_CATEGORY_SOFTWARE: c_int = 1;

/// `OH_AVCodecType::OH_AVCODEC_TYPE_VIDEO_ENCODER` (API 24).
pub const OH_AVCODEC_TYPE_VIDEO_ENCODER: c_int = 0;
/// `OH_AVCodecType::OH_AVCODEC_TYPE_VIDEO_DECODER` (API 24).
pub const OH_AVCODEC_TYPE_VIDEO_DECODER: c_int = 1;
/// `OH_AVCodecType::OH_AVCODEC_TYPE_AUDIO_ENCODER` (API 24).
pub const OH_AVCODEC_TYPE_AUDIO_ENCODER: c_int = 2;
/// `OH_AVCodecType::OH_AVCODEC_TYPE_AUDIO_DECODER` (API 24).
pub const OH_AVCODEC_TYPE_AUDIO_DECODER: c_int = 3;

/// `OH_AVCodecBufferFlags` (native_avbuffer_info.h).
pub mod buffer_flags {
    /// A common frame.
    pub const NONE: u32 = 0;
    /// The end of the input stream.
    pub const EOS: u32 = 1 << 0;
    /// A key frame.
    pub const SYNC_FRAME: u32 = 1 << 1;
    /// Part of a frame.
    pub const INCOMPLETE_FRAME: u32 = 1 << 2;
    /// Codec-specific data: SPS/PPS and friends.
    pub const CODEC_DATA: u32 = 1 << 3;
    /// A packet a decoder may drop.
    pub const DISCARD: u32 = 1 << 4;
    /// A non-reference frame, droppable.
    pub const DISPOSABLE: u32 = 1 << 5;
}

/// `OH_AVErrCode` (native_averrors.h), the values this crate's calls meet.
pub mod av_err {
    /// The operation completed.
    pub const AV_ERR_OK: i32 = 0;
    /// Out of memory.
    pub const AV_ERR_NO_MEMORY: i32 = 1;
    /// Operation not permitted.
    pub const AV_ERR_OPERATE_NOT_PERMIT: i32 = 2;
    /// Invalid value.
    pub const AV_ERR_INVALID_VAL: i32 = 3;
    /// I/O error.
    pub const AV_ERR_IO: i32 = 4;
    /// Timed out.
    pub const AV_ERR_TIMEOUT: i32 = 5;
    /// Unknown error.
    pub const AV_ERR_UNKNOWN: i32 = 6;
    /// The codec service died.
    pub const AV_ERR_SERVICE_DIED: i32 = 7;
    /// The call is not allowed in the codec's current state.
    pub const AV_ERR_INVALID_STATE: i32 = 8;
    /// The format or value is unsupported.
    pub const AV_ERR_UNSUPPORT: i32 = 9;
    /// The input data is damaged.
    pub const AV_ERR_INPUT_DATA_ERROR: i32 = 10;
    /// The format is unsupported.
    pub const AV_ERR_UNSUPPORTED_FORMAT: i32 = 11;
    /// The stream's format changed: read the new description.
    pub const AV_ERR_STREAM_CHANGED: i32 = 541_0005;
    /// Nothing ready yet; ask again shortly.
    pub const AV_ERR_TRY_AGAIN_LATER: i32 = 541_0006;
}

/// `OH_AVPixelFormat` (native_avformat.h), the values the codecs here take
/// and give.
pub mod pixel_format {
    /// YUV 420 planar (I420).
    pub const AV_PIXEL_FORMAT_YUVI420: i32 = 1;
    /// YUV 420 semi-planar: the layout Kirin's codecs prefer.
    pub const AV_PIXEL_FORMAT_NV12: i32 = 2;
    /// YVU 420 semi-planar.
    pub const AV_PIXEL_FORMAT_NV21: i32 = 3;
    /// Not a layout: asks the codec for a surface to render into, the input
    /// port docs/21 §八.1 wanted opened. `OH_VideoEncoder_GetSurface` only
    /// answers an encoder configured with this.
    pub const AV_PIXEL_FORMAT_SURFACE_FORMAT: i32 = 4;
    /// RGBA 8888.
    pub const AV_PIXEL_FORMAT_RGBA: i32 = 5;
    /// RGBA 10:10:10:2, the 10-bit output OH_AVCodec added at API 20 - the
    /// only nameable ten-bit format the NDK has: there is no P010.
    pub const AV_PIXEL_FORMAT_RGBA1010102: i32 = 6;
}

/// Format keys (native_avcodec_base.h, `OH_MD_KEY_*`).
pub mod keys {
    /// `OH_MD_KEY_WIDTH`
    pub const WIDTH: &str = "width";
    /// `OH_MD_KEY_HEIGHT`
    pub const HEIGHT: &str = "height";
    /// `OH_MD_KEY_PIXEL_FORMAT`
    pub const PIXEL_FORMAT: &str = "pixel_format";
    /// `OH_MD_KEY_FRAME_RATE`
    pub const FRAME_RATE: &str = "frame_rate";
    /// `OH_MD_KEY_BITRATE`
    pub const BITRATE: &str = "bitrate";
    /// `OH_MD_KEY_VIDEO_ENCODE_BITRATE_MODE`
    pub const BITRATE_MODE: &str = "video_encoder_bitrate_mode";
    /// `OH_MD_KEY_I_FRAME_INTERVAL`: seconds between keyframes, or -1/0
    /// meaning one per frame; a float in newer APIs.
    pub const I_FRAME_INTERVAL: &str = "i_frame_interval";
    /// `OH_MD_KEY_MAX_INPUT_SIZE`
    pub const MAX_INPUT_SIZE: &str = "max_input_size";
    /// `OH_MD_KEY_PROFILE`
    pub const PROFILE: &str = "profile";
    /// The sync-mode key comes linked (see the extern block below), not
    /// hard-coded: a wrong guess here silently leaves the codec in
    /// callback mode, where every query answers "operation not permitted".
    /// Configuration phase only, and a codec in it has no callbacks.
    /// `OH_MD_KEY_CODEC_CONFIG`: the parameter sets, as a byte buffer.
    pub const CODEC_CONFIG: &str = "codec_config";
    /// `OH_MD_KEY_VIDEO_PIC_WIDTH`: the decoded picture's width, where the
    /// stream's cropped size differs from the coded one.
    pub const VIDEO_PIC_WIDTH: &str = "video_pic_width";
    /// `OH_MD_KEY_VIDEO_PIC_HEIGHT`
    pub const VIDEO_PIC_HEIGHT: &str = "video_pic_height";
    /// `OH_MD_KEY_VIDEO_STRIDE`: the decoder output's luma stride.
    pub const VIDEO_STRIDE: &str = "video_stride";
    /// `OH_MD_KEY_VIDEO_SLICE_HEIGHT`: the decoder output's plane stride.
    pub const VIDEO_SLICE_HEIGHT: &str = "video_slice_height";
}

/// MIME types (`OH_AVCODEC_MIMETYPE_*`).
pub mod mime {
    /// `OH_AVCODEC_MIMETYPE_VIDEO_AVC`
    pub const VIDEO_AVC: &str = "video/avc";
    /// `OH_AVCODEC_MIMETYPE_VIDEO_HEVC`
    pub const VIDEO_HEVC: &str = "video/hevc";
    /// `OH_AVCODEC_MIMETYPE_AUDIO_AAC`, taken from the linked symbol in
    /// [`OH_AVCODEC_MIMETYPE_AUDIO_AAC`] rather than guessed.
    pub const AUDIO_AAC: &str = "audio/mp4a-latm";
}

/// `OH_BitsPerSample` (native_avcodec_base.h), the sample format an audio
/// encoder is configured with.
pub mod sample_format {
    /// 8-bit unsigned.
    pub const U8: i32 = 0;
    /// 16-bit signed little-endian: what the mix hands over.
    pub const S16LE: i32 = 1;
    /// 24-bit signed little-endian.
    pub const S24LE: i32 = 2;
    /// 32-bit signed little-endian.
    pub const S32LE: i32 = 3;
    /// 32-bit float little-endian.
    pub const F32LE: i32 = 4;
}

/// H.264 profiles (`OH_AVCProfile`), as the `profile` key takes them.
pub mod avc_profile {
    /// Baseline: no B-frames, the safest timing contract.
    pub const BASELINE: i32 = 0;
    /// Main.
    pub const MAIN: i32 = 1;
    /// High.
    pub const HIGH: i32 = 2;
}

/// HEVC profiles (`OH_HEVCProfile`).
pub mod hevc_profile {
    /// Main.
    pub const MAIN: i32 = 0;
    /// Main 10: ten bits.
    pub const MAIN_10: i32 = 1;
}

/// `OH_BitrateMode`.
pub mod bitrate_mode {
    /// Constant bitrate.
    pub const CBR: i32 = 0;
    /// Variable bitrate.
    pub const VBR: i32 = 1;
    /// Constant quality.
    pub const CQ: i32 = 2;
}

// ---------------------------------------------------------------------------
// libnative_media_core.so - formats and buffers
// ---------------------------------------------------------------------------

unsafe extern "C" {
    // native_avformat.h
    // The NDK's own constant for the sync-mode key: linked rather than
    // hard-coded, because a wrong guess here silently leaves the codec in
    // callback mode, where every query answers "operation not permitted".
    pub static OH_MD_KEY_ENABLE_SYNC_MODE: *const c_char;

    pub fn OH_AVFormat_Create() -> *mut OH_AVFormat;
    pub fn OH_AVFormat_CreateVideoFormat(
        mime: *const c_char,
        width: i32,
        height: i32,
    ) -> *mut OH_AVFormat;
    pub fn OH_AVFormat_Destroy(format: *mut OH_AVFormat);
    pub fn OH_AVFormat_SetIntValue(format: *mut OH_AVFormat, key: *const c_char, value: i32) -> bool;
    pub fn OH_AVFormat_SetLongValue(
        format: *mut OH_AVFormat,
        key: *const c_char,
        value: i64,
    ) -> bool;
    pub fn OH_AVFormat_SetDoubleValue(
        format: *mut OH_AVFormat,
        key: *const c_char,
        value: f64,
    ) -> bool;
    pub fn OH_AVFormat_SetStringValue(
        format: *mut OH_AVFormat,
        key: *const c_char,
        value: *const c_char,
    ) -> bool;
    pub fn OH_AVFormat_SetBuffer(
        format: *mut OH_AVFormat,
        key: *const c_char,
        addr: *const u8,
        size: usize,
    ) -> bool;
    pub fn OH_AVFormat_GetIntValue(
        format: *const OH_AVFormat,
        key: *const c_char,
        out: *mut i32,
    ) -> bool;
    pub fn OH_AVFormat_GetLongValue(
        format: *const OH_AVFormat,
        key: *const c_char,
        out: *mut i64,
    ) -> bool;
    pub fn OH_AVFormat_GetDoubleValue(
        format: *const OH_AVFormat,
        key: *const c_char,
        out: *mut f64,
    ) -> bool;
    pub fn OH_AVFormat_GetBuffer(
        format: *const OH_AVFormat,
        key: *const c_char,
        addr: *mut *mut u8,
        size: *mut usize,
    ) -> bool;

    // native_avbuffer.h
    pub fn OH_AVBuffer_GetBufferAttr(buffer: *mut OH_AVBuffer, attr: *mut OH_AVCodecBufferAttr) -> i32;
    pub fn OH_AVBuffer_SetBufferAttr(
        buffer: *mut OH_AVBuffer,
        attr: *const OH_AVCodecBufferAttr,
    ) -> i32;
    pub fn OH_AVBuffer_GetAddr(buffer: *mut OH_AVBuffer) -> *mut u8;
    pub fn OH_AVBuffer_GetCapacity(buffer: *mut OH_AVBuffer) -> i32;
    pub fn OH_AVBuffer_GetNativeBuffer(buffer: *mut OH_AVBuffer) -> *mut OH_NativeBuffer;

    // native_avcapability.h - libnative_media_codecbase.so
    // `OH_MD_KEY_QUALITY` (native_avcodec_base.h): the CQ mode's quality, an
    // int32. Linked like the sync-mode key - a guessed string is a silently
    // ignored parameter. This symbol lives in the same library.
    pub static OH_MD_KEY_QUALITY: *const c_char;
    pub fn OH_AVCodec_GetCapability(mime: *const c_char, is_encoder: bool) -> *mut OH_AVCapability;
    pub fn OH_AVCodec_GetCapabilityByCategory(
        mime: *const c_char,
        is_encoder: bool,
        category: c_int,
    ) -> *mut OH_AVCapability;
    pub fn OH_AVCapability_IsHardware(capability: *mut OH_AVCapability) -> bool;
    pub fn OH_AVCapability_GetName(capability: *mut OH_AVCapability) -> *const c_char;
    pub fn OH_AVCapability_GetMaxSupportedInstances(capability: *mut OH_AVCapability) -> i32;
    pub fn OH_AVCapability_IsVideoSizeSupported(
        capability: *mut OH_AVCapability,
        width: i32,
        height: i32,
    ) -> bool;
    pub fn OH_AVCapability_GetVideoSupportedPixelFormats(
        capability: *mut OH_AVCapability,
        formats: *mut *const i32,
        count: *mut u32,
    ) -> i32;
    pub fn OH_AVCapability_GetSupportedProfiles(
        capability: *mut OH_AVCapability,
        profiles: *mut *const i32,
        count: *mut u32,
    ) -> i32;
    pub fn OH_AVCapability_IsEncoderBitrateModeSupported(
        capability: *mut OH_AVCapability,
        mode: i32,
    ) -> bool;
    pub fn OH_AVCapability_GetEncoderBitrateRange(
        capability: *mut OH_AVCapability,
        range: *mut OH_AVRange,
    ) -> i32;
    /// The quality range CQ can be asked for (native_avcapability.h, API 10);
    /// the value goes to `OH_MD_KEY_QUALITY` in the configure format.
    pub fn OH_AVCapability_GetEncoderQualityRange(
        capability: *mut OH_AVCapability,
        range: *mut OH_AVRange,
    ) -> i32;
    pub fn OH_AVCodec_GetCapabilityList(
        codec_type: c_int,
        count: *mut u32,
    ) -> *mut *mut OH_AVCapability;
    pub fn OH_AVCapability_GetMimeType(capability: *mut OH_AVCapability) -> *const c_char;
    pub fn OH_AVCapability_IsSecure(capability: *mut OH_AVCapability) -> bool;
    pub fn OH_AVCapability_GetVideoWidthAlignment(
        capability: *mut OH_AVCapability,
        alignment: *mut i32,
    ) -> i32;
    pub fn OH_AVCapability_GetVideoHeightAlignment(
        capability: *mut OH_AVCapability,
        alignment: *mut i32,
    ) -> i32;
    pub fn OH_AVCapability_GetVideoWidthRange(
        capability: *mut OH_AVCapability,
        range: *mut OH_AVRange,
    ) -> i32;
    pub fn OH_AVCapability_GetVideoHeightRange(
        capability: *mut OH_AVCapability,
        range: *mut OH_AVRange,
    ) -> i32;
    pub fn OH_AVCapability_GetVideoFrameRateRange(
        capability: *mut OH_AVCapability,
        range: *mut OH_AVRange,
    ) -> i32;
    pub fn OH_AVCapability_GetVideoFrameRateRangeForSize(
        capability: *mut OH_AVCapability,
        width: i32,
        height: i32,
        range: *mut OH_AVRange,
    ) -> i32;
    pub fn OH_AVCapability_AreVideoSizeAndFrameRateSupported(
        capability: *mut OH_AVCapability,
        width: i32,
        height: i32,
        frame_rate: i32,
    ) -> bool;
    pub fn OH_AVCapability_GetSupportedLevelsForProfile(
        capability: *mut OH_AVCapability,
        profile: i32,
        levels: *mut *const i32,
        count: *mut u32,
    ) -> i32;

    // ---------------------------------------------------------------------------
    // libnative_media_venc.so
    // ---------------------------------------------------------------------------

    pub fn OH_VideoEncoder_CreateByMime(mime: *const c_char) -> *mut OH_AVCodec;
    pub fn OH_VideoEncoder_CreateByName(name: *const c_char) -> *mut OH_AVCodec;
    pub fn OH_VideoEncoder_Destroy(codec: *mut OH_AVCodec) -> i32;
    pub fn OH_VideoEncoder_Configure(codec: *mut OH_AVCodec, format: *mut OH_AVFormat) -> i32;
    pub fn OH_VideoEncoder_Prepare(codec: *mut OH_AVCodec) -> i32;
    pub fn OH_VideoEncoder_Start(codec: *mut OH_AVCodec) -> i32;
    pub fn OH_VideoEncoder_Stop(codec: *mut OH_AVCodec) -> i32;
    pub fn OH_VideoEncoder_Flush(codec: *mut OH_AVCodec) -> i32;
    pub fn OH_VideoEncoder_Reset(codec: *mut OH_AVCodec) -> i32;
    pub fn OH_VideoEncoder_GetOutputDescription(codec: *mut OH_AVCodec) -> *mut OH_AVFormat;
    /// The encoder's own description of its input port (docs/21 §八.1): read
    /// after `Configure`, before `Prepare`. The caller destroys the format.
    pub fn OH_VideoEncoder_GetInputDescription(codec: *mut OH_AVCodec) -> *mut OH_AVFormat;
    /// Hands out the input surface - only for an encoder configured with
    /// `AV_PIXEL_FORMAT_SURFACE_FORMAT`, between `Configure` and `Prepare`.
    pub fn OH_VideoEncoder_GetSurface(
        codec: *mut OH_AVCodec,
        window: *mut *mut OHNativeWindow,
    ) -> i32;
    /// Switches the codec to async mode: every event arrives on a callback.
    /// Must be called before `Prepare`.
    pub fn OH_VideoEncoder_RegisterCallback(
        codec: *mut OH_AVCodec,
        callback: OH_AVCodecCallback,
        user_data: *mut core::ffi::c_void,
    ) -> i32;
    pub fn OH_VideoEncoder_SetParameter(codec: *mut OH_AVCodec, format: *mut OH_AVFormat) -> i32;
    pub fn OH_VideoEncoder_NotifyEndOfStream(codec: *mut OH_AVCodec) -> i32;
    pub fn OH_VideoEncoder_PushInputBuffer(codec: *mut OH_AVCodec, index: u32) -> i32;
    pub fn OH_VideoEncoder_FreeOutputBuffer(codec: *mut OH_AVCodec, index: u32) -> i32;
    pub fn OH_VideoEncoder_QueryInputBuffer(
        codec: *mut OH_AVCodec,
        index: *mut u32,
        timeout_us: i64,
    ) -> i32;
    pub fn OH_VideoEncoder_GetInputBuffer(codec: *mut OH_AVCodec, index: u32) -> *mut OH_AVBuffer;
    pub fn OH_VideoEncoder_QueryOutputBuffer(
        codec: *mut OH_AVCodec,
        index: *mut u32,
        timeout_us: i64,
    ) -> i32;
    pub fn OH_VideoEncoder_GetOutputBuffer(codec: *mut OH_AVCodec, index: u32) -> *mut OH_AVBuffer;

    // ---------------------------------------------------------------------------
    // libnative_media_vdec.so
    // ---------------------------------------------------------------------------

    pub fn OH_VideoDecoder_CreateByMime(mime: *const c_char) -> *mut OH_AVCodec;
    pub fn OH_VideoDecoder_CreateByName(name: *const c_char) -> *mut OH_AVCodec;
    pub fn OH_VideoDecoder_Destroy(codec: *mut OH_AVCodec) -> i32;
    pub fn OH_VideoDecoder_Configure(codec: *mut OH_AVCodec, format: *mut OH_AVFormat) -> i32;
    pub fn OH_VideoDecoder_Prepare(codec: *mut OH_AVCodec) -> i32;
    pub fn OH_VideoDecoder_Start(codec: *mut OH_AVCodec) -> i32;
    pub fn OH_VideoDecoder_Stop(codec: *mut OH_AVCodec) -> i32;
    pub fn OH_VideoDecoder_Flush(codec: *mut OH_AVCodec) -> i32;
    pub fn OH_VideoDecoder_Reset(codec: *mut OH_AVCodec) -> i32;
    pub fn OH_VideoDecoder_GetOutputDescription(codec: *mut OH_AVCodec) -> *mut OH_AVFormat;
    pub fn OH_VideoDecoder_SetParameter(codec: *mut OH_AVCodec, format: *mut OH_AVFormat) -> i32;
    pub fn OH_VideoDecoder_PushInputBuffer(codec: *mut OH_AVCodec, index: u32) -> i32;
    pub fn OH_VideoDecoder_FreeOutputBuffer(codec: *mut OH_AVCodec, index: u32) -> i32;
    pub fn OH_VideoDecoder_QueryInputBuffer(
        codec: *mut OH_AVCodec,
        index: *mut u32,
        timeout_us: i64,
    ) -> i32;
    pub fn OH_VideoDecoder_GetInputBuffer(codec: *mut OH_AVCodec, index: u32) -> *mut OH_AVBuffer;
    pub fn OH_VideoDecoder_QueryOutputBuffer(
        codec: *mut OH_AVCodec,
        index: *mut u32,
        timeout_us: i64,
    ) -> i32;
    pub fn OH_VideoDecoder_GetOutputBuffer(codec: *mut OH_AVCodec, index: u32) -> *mut OH_AVBuffer;

    // ---------------------------------------------------------------------------
    // libnative_media_acodec.so - the unified audio codec (sync mode)
    // ---------------------------------------------------------------------------

    pub fn OH_AudioCodec_CreateByMime(mime: *const c_char, is_encoder: bool) -> *mut OH_AVCodec;
    pub fn OH_AudioCodec_Destroy(codec: *mut OH_AVCodec) -> i32;
    pub fn OH_AudioCodec_Configure(codec: *mut OH_AVCodec, format: *const OH_AVFormat) -> i32;
    pub fn OH_AudioCodec_Prepare(codec: *mut OH_AVCodec) -> i32;
    pub fn OH_AudioCodec_Start(codec: *mut OH_AVCodec) -> i32;
    pub fn OH_AudioCodec_Stop(codec: *mut OH_AVCodec) -> i32;
    pub fn OH_AudioCodec_Flush(codec: *mut OH_AVCodec) -> i32;
    pub fn OH_AudioCodec_Reset(codec: *mut OH_AVCodec) -> i32;
    pub fn OH_AudioCodec_GetOutputDescription(codec: *mut OH_AVCodec) -> *mut OH_AVFormat;
    pub fn OH_AudioCodec_SetParameter(codec: *mut OH_AVCodec, format: *const OH_AVFormat) -> i32;
    pub fn OH_AudioCodec_PushInputBuffer(codec: *mut OH_AVCodec, index: u32) -> i32;
    pub fn OH_AudioCodec_FreeOutputBuffer(codec: *mut OH_AVCodec, index: u32) -> i32;
    pub fn OH_AudioCodec_QueryInputBuffer(
        codec: *mut OH_AVCodec,
        index: *mut u32,
        timeout_us: i64,
    ) -> i32;
    pub fn OH_AudioCodec_GetInputBuffer(codec: *mut OH_AVCodec, index: u32) -> *mut OH_AVBuffer;
    pub fn OH_AudioCodec_QueryOutputBuffer(
        codec: *mut OH_AVCodec,
        index: *mut u32,
        timeout_us: i64,
    ) -> i32;
    pub fn OH_AudioCodec_GetOutputBuffer(codec: *mut OH_AVCodec, index: u32) -> *mut OH_AVBuffer;

    // The audio keys and MIME are linked for the same reason as the sync-mode
    // key: a guessed string is a silently ignored parameter. They are
    // `extern const char *` globals, so the value here is the pointer to the
    // documented string.
    pub static OH_MD_KEY_AUD_SAMPLE_RATE: *const c_char;
    pub static OH_MD_KEY_AUD_CHANNEL_COUNT: *const c_char;
    pub static OH_MD_KEY_AUDIO_SAMPLE_FORMAT: *const c_char;
    pub static OH_AVCODEC_MIMETYPE_AUDIO_AAC: *const c_char;
}

// ---------------------------------------------------------------------------
// libnative_window.so - the buffer queue behind a surface
// ---------------------------------------------------------------------------

unsafe extern "C" {
    // external_window.h
    /// Dequeues one free buffer for the producer to fill. Blocks until the
    /// consumer returns one; `fence_fd` is an acquire fence the producer
    /// should wait on (or pass on), -1 when there is none.
    pub fn OH_NativeWindow_NativeWindowRequestBuffer(
        window: *mut OHNativeWindow,
        buffer: *mut *mut OHNativeWindowBuffer,
        fence_fd: *mut i32,
    ) -> i32;
    /// The window's settings, as variable arguments after the opcode
    /// ([`window_op`]). A codec's input surface arrives unsized: without
    /// `SET_BUFFER_GEOMETRY` its allocator is asked for a 0x0 buffer and
    /// every request fails (docs/22).
    pub fn OH_NativeWindow_NativeWindowHandleOpt(
        window: *mut OHNativeWindow,
        code: i32,
        ...
    ) -> i32;
    /// Hands the filled buffer back to the consumer. The producer must not
    /// touch it afterwards.
    pub fn OH_NativeWindow_NativeWindowFlushBuffer(
        window: *mut OHNativeWindow,
        buffer: *mut OHNativeWindowBuffer,
        fence_fd: i32,
        region: Region,
    ) -> i32;
    /// Returns a dequeued buffer without filling it.
    pub fn OH_NativeWindow_NativeWindowAbortBuffer(
        window: *mut OHNativeWindow,
        buffer: *mut OHNativeWindowBuffer,
    ) -> i32;
    /// The `BufferHandle` of a dequeued buffer: geometry, layout, address.
    pub fn OH_NativeWindow_GetBufferHandleFromNative(
        buffer: *mut OHNativeWindowBuffer,
    ) -> *mut BufferHandle;
    /// Adds a reference to a window or window buffer, for holding one past
    /// the call that handed it out.
    pub fn OH_NativeWindow_NativeObjectReference(obj: *mut core::ffi::c_void) -> i32;
    /// Drops one reference added by [`OH_NativeWindow_NativeObjectReference`].
    pub fn OH_NativeWindow_NativeObjectUnreference(obj: *mut core::ffi::c_void) -> i32;
}

// ---------------------------------------------------------------------------
// libnative_buffer.so - mapping the graphics buffer for the CPU
// ---------------------------------------------------------------------------

unsafe extern "C" {
    // native_buffer.h
    /// The `OH_NativeBuffer` behind a window buffer, for `Map` and the
    /// reference count. Adds a reference; unreference when done.
    pub fn OH_NativeBuffer_FromNativeWindowBuffer(
        buffer: *mut OHNativeWindowBuffer,
        native: *mut *mut OH_NativeBuffer,
    ) -> i32;
    /// Maps the buffer's memory for the CPU and answers its address.
    pub fn OH_NativeBuffer_Map(
        buffer: *mut OH_NativeBuffer,
        addr: *mut *mut core::ffi::c_void,
    ) -> i32;
    /// Unmaps a mapping made by [`OH_NativeBuffer_Map`], flushing caches.
    pub fn OH_NativeBuffer_Unmap(buffer: *mut OH_NativeBuffer) -> i32;
    /// Drops the reference `OH_NativeBuffer_FromNativeWindowBuffer` added.
    pub fn OH_NativeBuffer_Unreference(buffer: *mut OH_NativeBuffer) -> i32;
    /// The buffer's own geometry, as the allocator set it.
    pub fn OH_NativeBuffer_GetConfig(
        buffer: *mut OH_NativeBuffer,
        config: *mut OH_NativeBuffer_Config,
    );
    /// libc's `close`, for the acquire fence a request hands out.
    pub fn close(fd: i32) -> i32;
}
