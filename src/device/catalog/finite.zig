//! The finite check of a column of values: a list's values in, one verdict
//! out. A card value that is NaN or infinite is refused, and a list (an
//! array parameter's elements, the points of a wave) is checked whole
//! before it is copied. `allFiniteScalar` is the oracle, the loop tail and
//! the fallback; `allFinite` is the vector form that ships. Cites IEEE 754:
//! `x - x` is 0 for a finite x and NaN for a NaN or an infinity.
//!
//! Contents:
//! - `pub const lanes: usize`
//! - `pub fn allFiniteScalar(values: []const f64) bool`
//! - `pub fn allFinite(values: []const f64) bool`

const std = @import("std");
const assert = std.debug.assert;

/// Values per vector block: the target's widest f64 vector, or 4.
pub const lanes: usize = std.simd.suggestVectorLength(f64) orelse 4;

/// Returns whether every value is finite, one value a turn. The oracle of
/// `allFinite`, and its tail.
pub fn allFiniteScalar(values: []const f64) bool {
    assert(values.len <= std.math.maxInt(u32));
    for (values) |v| {
        if (!std.math.isFinite(v)) return false;
    }
    return true;
}

/// Returns whether every value is finite, `lanes` values a block: the
/// blocks' verdicts are accumulated and tested once, with no branch on the
/// data. The values past the last whole block go through
/// `allFiniteScalar`. Same result as `allFiniteScalar` for every input.
pub fn allFinite(values: []const f64) bool {
    assert(values.len <= std.math.maxInt(u32));
    const V = @Vector(lanes, f64);
    const zero: V = @splat(0);
    var bad: @Vector(lanes, u1) = @splat(0);
    var i: usize = 0;
    // One whole block a turn: at most `values.len / lanes` turns.
    while (i + lanes <= values.len) : (i += lanes) {
        const block: V = values[i..][0..lanes].*;
        bad |= @intFromBool(block - block != zero);
    }
    assert(values.len - i < lanes);
    return @reduce(.Or, bad) == 0 and allFiniteScalar(values[i..]);
}
