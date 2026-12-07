// SPDX-License-Identifier: AGPL-3.0-or-later

//! The whole `OH_AVCodec` capability list, not just the one instance
//! `GetCapability*` hands back.
//!
//! `OH_AVCodec_GetCapabilityByCategory` answers "the platform's pick for this
//! MIME in this category" - one pointer. On Kirin 9020 that pick reports
//! 4K video as unsupported for both H.264 and HEVC (docs/18), so the preview
//! took 4K as software-only. That answer is about *that* instance, not about
//! the machine: a device can publish several decoders per MIME (a secure one,
//! a low-latency one, an older SoC block), and `OH_AVCodec_GetCapabilityList`
//! (API 24) is the door to the rest of them. This module enumerates the list
//! and, for video codecs, probes the sizes the Phase 3 work cares about.
//!
//! Nothing here opens a codec: every call is a query on a read-only
//! capability handle the NDK owns for the process's lifetime.

use core::ffi::{c_char, c_int, CStr};
use std::ptr;

use crate::error::ErrCode;
use crate::ffi;

/// `OH_AVCodecType` ids, re-exported for callers that do not want `ffi`.
pub const TYPE_VIDEO_ENCODER: c_int = ffi::OH_AVCODEC_TYPE_VIDEO_ENCODER;
/// See [`TYPE_VIDEO_ENCODER`].
pub const TYPE_VIDEO_DECODER: c_int = ffi::OH_AVCODEC_TYPE_VIDEO_DECODER;
/// See [`TYPE_VIDEO_ENCODER`].
pub const TYPE_AUDIO_ENCODER: c_int = ffi::OH_AVCODEC_TYPE_AUDIO_ENCODER;
/// See [`TYPE_VIDEO_ENCODER`].
pub const TYPE_AUDIO_DECODER: c_int = ffi::OH_AVCODEC_TYPE_AUDIO_DECODER;

/// One probed size: what the capability says about a concrete WxH@fps.
#[derive(Clone, Copy, Debug, Default)]
pub struct SizeProbe {
    /// Probed width, pixels.
    pub width: i32,
    /// Probed height, pixels.
    pub height: i32,
    /// Frame rate the probe asked about.
    pub fps: i32,
    /// `OH_AVCapability_IsVideoSizeSupported` at this size.
    pub size_ok: bool,
    /// `OH_AVCapability_GetVideoFrameRateRangeForSize` lower bound (0 when
    /// the call failed).
    pub fps_min: i32,
    /// Upper bound of the same range.
    pub fps_max: i32,
    /// `OH_AVCapability_AreVideoSizeAndFrameRateSupported` at WxH@fps.
    pub size_fps_ok: bool,
}

/// Everything the NDK will say about one codec instance.
#[derive(Clone, Debug, Default)]
pub struct CapabilityInfo {
    /// `video/avc`, `video/hevc`, `audio/mp4a-latm`, …
    pub mime: String,
    /// The codec's own name, e.g. `OH.MediaCodec.decoder.avc.hw`.
    pub name: String,
    /// `OH_AVCapability_IsHardware`.
    pub hardware: bool,
    /// `OH_AVCapability_IsSecure` (API 24).
    pub secure: bool,
    /// Max concurrent instances (0 when the query failed).
    pub instances: i32,
    /// Width range, inclusive; `(0, 0)` when the capability is not a video one.
    pub width: (i32, i32),
    /// Height range, inclusive.
    pub height: (i32, i32),
    /// Width alignment, pixels.
    pub width_alignment: i32,
    /// Height alignment, pixels.
    pub height_alignment: i32,
    /// Frame rate range over all sizes.
    pub frame_rate: (i32, i32),
    /// Supported profile ids (raw NDK numbers, unlabelled on purpose: the
    /// AVC numbering is not the ISO one and naming it would invite misreads).
    pub profiles: Vec<i32>,
    /// Per-profile level ids, `profile -> levels`.
    pub levels: Vec<(i32, Vec<i32>)>,
    /// Output pixel formats, raw `OH_AVPixelFormat` ids.
    pub pixel_formats: Vec<i32>,
    /// Size probes (video only; empty for audio).
    pub probes: Vec<SizeProbe>,
}

/// The sizes Phase 3 evaluates: 4K, 1440p and 1080p, all at 30fps - the
/// sources and surfaces docs/15-18 measured.
pub const PROBE_SIZES: [(i32, i32, i32); 3] =
    [(3840, 2160, 30), (2560, 1440, 30), (1920, 1080, 30)];

/// Every capability of `codec_type`, in the NDK's own order.
pub fn list(codec_type: c_int) -> Vec<CapabilityInfo> {
    let mut count = 0u32;
    // SAFETY: the NDK allocates the array; it stays valid for the process and
    // is not freed by callers (the header documents no free for it).
    let raw = unsafe { ffi::OH_AVCodec_GetCapabilityList(codec_type, &mut count) };
    if raw.is_null() || count == 0 {
        return Vec::new();
    }
    // SAFETY: non-null array of `count` capability pointers.
    let handles = unsafe { core::slice::from_raw_parts(raw, count as usize) };
    handles
        .iter()
        .filter(|handle| !(**handle).is_null())
        .map(|handle| describe(*handle, codec_type))
        .collect()
}

/// Reads one capability. `codec_type` decides whether video fields are asked
/// for; on audio capabilities those queries fail and stay zero.
fn describe(capability: *mut ffi::OH_AVCapability, codec_type: c_int) -> CapabilityInfo {
    let video = codec_type == TYPE_VIDEO_ENCODER || codec_type == TYPE_VIDEO_DECODER;
    // SAFETY: a live capability pointer from the list.
    let (mime, name, hardware, secure, instances) = unsafe {
        (
            c_string(ffi::OH_AVCapability_GetMimeType(capability)),
            c_string(ffi::OH_AVCapability_GetName(capability)),
            ffi::OH_AVCapability_IsHardware(capability),
            ffi::OH_AVCapability_IsSecure(capability),
            ffi::OH_AVCapability_GetMaxSupportedInstances(capability),
        )
    };
    let mut info = CapabilityInfo {
        mime,
        name,
        hardware,
        secure,
        instances,
        ..CapabilityInfo::default()
    };
    if !video {
        return info;
    }
    // SAFETY: out-params on a live capability; failures leave the defaults.
    unsafe {
        let mut range = ffi::OH_AVRange::default();
        if ErrCode(ffi::OH_AVCapability_GetVideoWidthRange(capability, &mut range)).is_ok() {
            info.width = (range.min, range.max);
        }
        let mut range = ffi::OH_AVRange::default();
        if ErrCode(ffi::OH_AVCapability_GetVideoHeightRange(capability, &mut range)).is_ok() {
            info.height = (range.min, range.max);
        }
        let mut alignment = 0i32;
        if ErrCode(ffi::OH_AVCapability_GetVideoWidthAlignment(capability, &mut alignment)).is_ok()
        {
            info.width_alignment = alignment;
        }
        let mut alignment = 0i32;
        if ErrCode(ffi::OH_AVCapability_GetVideoHeightAlignment(capability, &mut alignment)).is_ok()
        {
            info.height_alignment = alignment;
        }
        let mut range = ffi::OH_AVRange::default();
        if ErrCode(ffi::OH_AVCapability_GetVideoFrameRateRange(capability, &mut range)).is_ok() {
            info.frame_rate = (range.min, range.max);
        }
    }
    info.profiles = int_array(|ptr, count| {
        // SAFETY: the closure is called with out-params only.
        unsafe { ffi::OH_AVCapability_GetSupportedProfiles(capability, ptr, count) }
    });
    for profile in info.profiles.clone() {
        let levels = int_array(|ptr, count| {
            // SAFETY: as above.
            unsafe {
                ffi::OH_AVCapability_GetSupportedLevelsForProfile(
                    capability, profile, ptr, count,
                )
            }
        });
        info.levels.push((profile, levels));
    }
    info.pixel_formats = int_array(|ptr, count| {
        // SAFETY: as above.
        unsafe { ffi::OH_AVCapability_GetVideoSupportedPixelFormats(capability, ptr, count) }
    });
    info.probes = PROBE_SIZES
        .iter()
        .map(|&(width, height, fps)| probe(capability, width, height, fps))
        .collect();
    info
}

/// What `OH_AVCodec_GetCapability*` hands back for one MIME, side by side
/// with the list entry it is supposed to represent.
///
/// docs/18 read 4K as unsupported from this single pointer alone; the list
/// (docs/19) shows 4K-capable hardware. Printing both in one place is how the
/// gap gets attributed to the right API instead of to the chip.
#[derive(Clone, Debug, Default)]
pub struct PickedCapability {
    /// `OH_AVCapability_GetName`.
    pub name: String,
    /// `OH_AVCapability_IsHardware`.
    pub hardware: bool,
    /// `IsVideoSizeSupported` at 4K / 1440p / 1080p.
    pub size_ok: [bool; 3],
    /// `AreVideoSizeAndFrameRateSupported` at 4K@30 / 1440p@30 / 1080p@30.
    pub size_fps_ok: [bool; 3],
    /// `GetVideoWidthRange`.
    pub width: (i32, i32),
    /// `GetVideoHeightRange`.
    pub height: (i32, i32),
}

/// The capability `GetCapabilityByCategory` picks for `mime` in the given
/// category (`hardware = true` → HARDWARE), described.
pub fn picked(mime: &str, hardware: bool) -> Option<PickedCapability> {
    let c_mime = std::ffi::CString::new(mime).ok()?;
    let category = if hardware {
        ffi::OH_AVCAPABILITY_CATEGORY_HARDWARE
    } else {
        ffi::OH_AVCAPABILITY_CATEGORY_SOFTWARE
    };
    // SAFETY: strings and ints; the capability is the NDK's own.
    let capability =
        unsafe { ffi::OH_AVCodec_GetCapabilityByCategory(c_mime.as_ptr(), false, category) };
    if capability.is_null() {
        return None;
    }
    Some(describe_picked(capability))
}

/// The capability `OH_AVCodec_GetCapability` picks for `mime` (no category).
pub fn picked_default(mime: &str) -> Option<PickedCapability> {
    let c_mime = std::ffi::CString::new(mime).ok()?;
    // SAFETY: as above.
    let capability = unsafe { ffi::OH_AVCodec_GetCapability(c_mime.as_ptr(), false) };
    if capability.is_null() {
        return None;
    }
    Some(describe_picked(capability))
}

fn describe_picked(capability: *mut ffi::OH_AVCapability) -> PickedCapability {
    // SAFETY: a live capability pointer from the NDK.
    let mut picked = PickedCapability {
        name: c_string(unsafe { ffi::OH_AVCapability_GetName(capability) }),
        hardware: unsafe { ffi::OH_AVCapability_IsHardware(capability) },
        ..PickedCapability::default()
    };
    for (index, &(width, height, fps)) in PROBE_SIZES.iter().enumerate() {
        // SAFETY: each call is a query on a live capability.
        unsafe {
            picked.size_ok[index] = ffi::OH_AVCapability_IsVideoSizeSupported(capability, width, height);
            picked.size_fps_ok[index] =
                ffi::OH_AVCapability_AreVideoSizeAndFrameRateSupported(capability, width, height, fps);
        }
    }
    // SAFETY: out-params on a live capability.
    unsafe {
        let mut range = ffi::OH_AVRange::default();
        if ErrCode(ffi::OH_AVCapability_GetVideoWidthRange(capability, &mut range)).is_ok() {
            picked.width = (range.min, range.max);
        }
        let mut range = ffi::OH_AVRange::default();
        if ErrCode(ffi::OH_AVCapability_GetVideoHeightRange(capability, &mut range)).is_ok() {
            picked.height = (range.min, range.max);
        }
    }
    picked
}

/// One `WxH@fps` probe on a video capability.
fn probe(capability: *mut ffi::OH_AVCapability, width: i32, height: i32, fps: i32) -> SizeProbe {    // SAFETY: a live capability; each call is a query.
    unsafe {
        let mut probe = SizeProbe {
            width,
            height,
            fps,
            size_ok: ffi::OH_AVCapability_IsVideoSizeSupported(capability, width, height),
            ..SizeProbe::default()
        };
        let mut range = ffi::OH_AVRange::default();
        if ErrCode(ffi::OH_AVCapability_GetVideoFrameRateRangeForSize(
            capability,
            width,
            height,
            &mut range,
        ))
        .is_ok()
        {
            probe.fps_min = range.min;
            probe.fps_max = range.max;
        }
        probe.size_fps_ok =
            ffi::OH_AVCapability_AreVideoSizeAndFrameRateSupported(capability, width, height, fps);
        probe
    }
}

/// Runs an NDK "give me an int array" call and copies the result.
fn int_array(call: impl Fn(*mut *const i32, *mut u32) -> i32) -> Vec<i32> {
    let mut ptr: *const i32 = ptr::null();
    let mut count = 0u32;
    if !ErrCode(call(&mut ptr, &mut count)).is_ok() || ptr.is_null() || count == 0 {
        return Vec::new();
    }
    // SAFETY: the NDK's array, read immediately and never freed by us.
    unsafe { core::slice::from_raw_parts(ptr, count as usize).to_vec() }
}

/// A borrowed C string as an owned `String`; empty when null.
fn c_string(raw: *const c_char) -> String {
    if raw.is_null() {
        String::new()
    } else {
        // SAFETY: non-null NUL-terminated C string owned by the NDK.
        unsafe { CStr::from_ptr(raw) }.to_string_lossy().into_owned()
    }
}
