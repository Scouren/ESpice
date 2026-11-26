//! `core.fft` under the name the solver root still exports. In: nothing;
//! out: the two functions below. Cites nothing.
//!
//! Contents:
//! - `pub const fft = core_fft.fft`
//! - `pub const nextPow2 = core_fft.nextPow2`

const core_fft = @import("core").fft;

/// `core.fft.fft`: the forward DFT, in place.
pub const fft = core_fft.fft;

/// `core.fft.nextPow2`: the zero-padded length.
pub const nextPow2 = core_fft.nextPow2;
