//! A behavioural source's filter forms: which device runs each, and the
//! arithmetic that turns a form into that device's numbers. In: a
//! behavioural source's typed settings; a `pole` form's gain and roots as
//! numbers; a laplace device's coefficients. Out: the device row
//! (`filterOf`); the coefficients of a `pole` form multiplied out
//! (`multiply`); whether a transfer is proper (`proper`). A `pole` form
//! runs on the laplace devices: the binder refuses the infinite padding
//! the pole models take (vcvs_laplace.va:37-43; params.zig:238).
//! Cites: docs/using/language.md "Behavioural sources" (the forms, a
//! `pole`'s transfer gain·(s − z1)…/((s − p1)…), each root s = −α + j2πf);
//! models/vcvs_laplace.va:44-45 (nine coefficients a side, ascending);
//! the old pass src/frontend/Circuit/net_filters.zig (`addLaplace`'s
//! trimmed properness, `addPole`'s a/b gain and paired roots).
//!
//! Contents:
//! - `pub const filter_models`, `pub const laplace_cap`, `pub const roots_max`
//! - `pub fn filterOf(s: prims.Bsource) ?struct { calls.Form, u32 }`
//! - `pub fn multiply(gain: f64, zeros: []const f64, poles: []const f64, num: []f64, den: []f64) error{UnpairedRoot}!void`
//! - `pub fn proper(num: []const f64, den: []const f64) bool`

const std = @import("std");
const prims = @import("../esp/schema_devices.zig");
const calls = @import("../esp/schema_calls.zig");
const assert = std.debug.assert;

/// The devices that run a behavioural source's filter form, by
/// `filterOf`'s row: a `laplace` or `pole` form's for `v=`, then for
/// `i=`; a `delay` form's likewise (select.zig's rows; net_filters.zig's
/// choice by card letter). Rows 4 to 7 run an expression or a `table`
/// form (tapes.zig), row 4 + 2·ddt + current: without `ddt`, then with
/// it, each for `v=` then `i=`. A device table without one refuses its
/// form as `unknown_master`.
pub const filter_models = [_][]const u8{
    "vcvs_laplace", "vccs_laplace", "vcvs_delay", "vccs_delay",
    "bsource",      "bsource_i",    "bsource_d",  "bsource_di",
};

/// Coefficients of each side of a laplace device: `num[0:8]`, `den[0:8]`
/// (models/vcvs_laplace.va:44-45).
pub const laplace_cap: u32 = 9;

/// Roots of each side of a `pole` form: a degree-8 polynomial fills the
/// nine coefficients.
pub const roots_max: u32 = laplace_cap - 1;

/// The filter form of behavioural source settings `s` and its row of
/// `filter_models`: a `laplace`, `pole` or `delay` form, by its output
/// (`v=` or `i=`). Null for any other value: an expression and a `table`
/// form are tapes (E6b-2), which no stage reads yet.
pub fn filterOf(s: prims.Bsource) ?struct { calls.Form, u32 } {
    assert(s.v == null or s.i == null);
    assert(s.v != null or s.i != null);
    const form = switch (s.v orelse s.i.?) {
        .a => |f| f,
        .b => return null,
    };
    const k: u32 = switch (form) {
        .laplace, .pole => 0,
        .delay => 2,
        .table => return null,
    };
    return .{ form, k + @intFromBool(s.i != null) };
}

/// Writes the coefficients, in rising powers of s, of `gain`·Π(s − z)
/// into `num` and of Π(s − p) into `den`: a `pole` form's transfer
/// (language.md; HSPICE's a/b gain form, `gain` = a/b). `zeros` and
/// `poles` are (α, f) pairs, each root s = −α + j2πf. The roots are
/// multiplied in the order written, each as (s − r)·c from the highest
/// coefficient down, in complex arithmetic; the real part is kept, every
/// complex root having its conjugate. Fails with `UnpairedRoot` when a
/// root with f ≠ 0 appears more often than its conjugate (α, −f), or
/// less. Asserts `num` holds one more than the zeros, `den` one more than
/// the poles, at most `laplace_cap`.
pub fn multiply(gain: f64, zeros: []const f64, poles: []const f64, num: []f64, den: []f64) error{UnpairedRoot}!void {
    assert(zeros.len % 2 == 0 and num.len == zeros.len / 2 + 1);
    assert(poles.len % 2 == 0 and den.len == poles.len / 2 + 1);
    assert(num.len <= laplace_cap and den.len <= laplace_cap);
    for ([2][]const f64{ zeros, poles }, [2][]f64{ num, den }) |roots, out| {
        if (!paired(roots)) return error.UnpairedRoot;
        var re: [laplace_cap]f64 = @splat(0);
        var im: [laplace_cap]f64 = @splat(0);
        re[0] = 1;
        // Bound: one pass per root, then one per coefficient.
        for (0..roots.len / 2) |k| {
            const rr = -roots[2 * k];
            const ri = 2 * std.math.pi * roots[2 * k + 1];
            var i: usize = k + 1;
            while (true) : (i -= 1) {
                const below_re = if (i > 0) re[i - 1] else 0;
                const below_im = if (i > 0) im[i - 1] else 0;
                const next_re = below_re - (rr * re[i] - ri * im[i]);
                im[i] = below_im - (rr * im[i] + ri * re[i]);
                re[i] = next_re;
                if (i == 0) break;
            }
        }
        @memcpy(out, re[0..out.len]);
    }
    for (num) |*x| x.* *= gain;
}

/// Whether `num` / `den`, coefficients in rising powers of s, is a proper
/// transfer once each side's trailing zeros are dropped: a denominator
/// left and a numerator no longer than it (net_filters.zig `addLaplace`).
pub fn proper(num: []const f64, den: []const f64) bool {
    const n = trimmed(num);
    const d = trimmed(den);
    assert(n <= num.len and d <= den.len);
    return d > 0 and n <= d;
}

// ---- private ----

/// Whether each root with f ≠ 0 of `roots`, (α, f) pairs, appears as
/// often as its conjugate (α, −f).
fn paired(roots: []const f64) bool {
    const n = roots.len / 2;
    assert(roots.len % 2 == 0);
    assert(n <= roots_max);
    // Bound: n² comparisons, 64 at most.
    for (0..n) |k| {
        if (roots[2 * k + 1] == 0) continue;
        var same: u32 = 0;
        var conjugate: u32 = 0;
        for (0..n) |j| {
            same += @intFromBool(roots[2 * j] == roots[2 * k] and roots[2 * j + 1] == roots[2 * k + 1]);
            conjugate += @intFromBool(roots[2 * j] == roots[2 * k] and roots[2 * j + 1] == -roots[2 * k + 1]);
        }
        if (same != conjugate) return false;
    }
    return true;
}

/// The length of `c` less its trailing zeros.
fn trimmed(c: []const f64) usize {
    var n = c.len;
    // Bound: one pass per coefficient.
    while (n > 0 and c[n - 1] == 0) n -= 1;
    assert(n <= c.len);
    return n;
}
