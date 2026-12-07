// SPDX-License-Identifier: AGPL-3.0-or-later

//! HarmonyOS's own video codecs, through the NDK's OH_AVCodec.
//!
//! Concat ships no H.264/HEVC encoder of its own - their patent pools are
//! the platform's business (concat-media's policy, docs/01). On HarmonyOS
//! the platform's business is OH_AVCodec: the AVCodec Kit's hardware
//! encoders and decoders, the same place Kirin's fixed-function video
//! silicon lives. This crate is the door to it, and the whole of the
//! workspace's OH_AVCodec knowledge; concat-media consumes the safe types
//! here and nothing else.
//!
//! ## Sync-buffer mode
//!
//! Every codec here runs in the *synchronous buffer* mode (API 20+), not the
//! callback mode the older samples use: the export and the reader are
//! synchronous callers who want `pull`, and callbacks would turn the
//! pipeline into a state machine across threads for nothing. The shape per
//! picture is `QueryInputBuffer` → `GetInputBuffer` → fill →
//! `PushInputBuffer`, and `QueryOutputBuffer` → `GetOutputBuffer` → copy →
//! `FreeOutputBuffer`, each query taking a short timeout so a wedged codec
//! is the caller's `TryAgain`, not a hang.
//!
//! ## What this is not
//!
//! No audio *decoders* yet - the platform's AAC encoder is here, through
//! the unified `OH_AudioCodec` API in sync mode, the `android_aac.rs`
//! pattern over the platform's own encoder. No surface mode (the zero-copy
//! GPU path is Phase 3's XComponent work), and no bitstream filters: a
//! decoder fed from an MP4 packet stream gets AVCC-length-prefixed NALUs,
//! and OH_AVCodec's H.264/HEVC decoders take Annex B - the mp4toannexb
//! conversion is concat-media's business, done with the FFmpeg it already
//! links.

pub mod audio;
pub mod capability;
pub mod decoder;
pub mod encoder;
pub mod error;
pub mod ffi;

pub use audio::{AudioConfig, AudioDescription, AudioEncoder, AudioFrame, AudioInfo};
pub use capability::{
    CapabilityInfo, PickedCapability, SizeProbe, TYPE_AUDIO_DECODER, TYPE_AUDIO_ENCODER,
    TYPE_VIDEO_DECODER, TYPE_VIDEO_ENCODER, list as capability_list, picked,
    picked_default,
};
pub use decoder::{
    DecodedPicture, DecoderCapability, DecoderConfig, OutputFormat, VideoDecoder,
    decoder_capability,
};
pub use encoder::{
    input_attr, BitrateMode, HardwareInfo, InputDescription, InputSurface, Mime, OwnedNativeBuffer,
    OutputBuffer, OutputDescription, OutputEvent, SurfaceFrame, VideoConfig, VideoEncoder,
};
pub use error::{ErrCode, Error};
