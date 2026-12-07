// SPDX-License-Identifier: AGPL-3.0-or-later

//! Errors the OH_AVCodec calls return, as a small Rust type.

use core::fmt;

/// An `OH_AVErrCode`, the int every OH_AVCodec call returns.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ErrCode(pub i32);

impl ErrCode {
    /// The call succeeded.
    pub const OK: ErrCode = ErrCode(0);
    /// Nothing ready yet; ask again shortly.
    pub const TRY_AGAIN_LATER: ErrCode = ErrCode(541_0006);
    /// The stream's format changed; read the new description.
    pub const STREAM_CHANGED: ErrCode = ErrCode(541_0005);
    /// The codec service died.
    pub const SERVICE_DIED: ErrCode = ErrCode(7);

    /// Whether this is [`ErrCode::OK`].
    pub fn is_ok(self) -> bool {
        self.0 == 0
    }

    /// Whether the codec has nothing for the caller yet.
    pub fn is_try_again(self) -> bool {
        self.0 == Self::TRY_AGAIN_LATER.0
    }

    /// Whether the codec's output format has changed.
    pub fn is_stream_changed(self) -> bool {
        self.0 == Self::STREAM_CHANGED.0
    }

    /// The NDK's name for the code, where it has one.
    fn name(self) -> &'static str {
        match self.0 {
            0 => "ok",
            1 => "no memory",
            2 => "operation not permitted",
            3 => "invalid value",
            4 => "io error",
            5 => "timeout",
            6 => "unknown",
            7 => "service died",
            8 => "invalid state",
            9 => "unsupported",
            10 => "input data error",
            11 => "unsupported format",
            541_0005 => "stream changed",
            541_0006 => "try again later",
            _ => "error",
        }
    }
}

impl fmt::Display for ErrCode {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "OH_AVCodec {} ({})", self.name(), self.0)
    }
}

/// What a codec call failed with, or that it has nothing ready yet.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Error {
    /// The codec said `AV_ERR_TRY_AGAIN_LATER`: the caller's own timeout.
    TryAgain,
    /// A call that has no timeout of its own (the surface request blocks)
    /// did not answer within the caller's patience. The codec is left alive
    /// on purpose: the call is still in flight.
    Timeout,
    /// Any other `OH_AVErrCode`.
    Codec(ErrCode),
}

impl From<ErrCode> for Error {
    fn from(code: ErrCode) -> Self {
        if code.is_try_again() {
            Error::TryAgain
        } else {
            Error::Codec(code)
        }
    }
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Error::TryAgain => f.write_str("the codec has nothing ready yet"),
            Error::Timeout => f.write_str("no answer within the wait"),
            Error::Codec(code) => write!(f, "{code}"),
        }
    }
}

impl std::error::Error for Error {}
