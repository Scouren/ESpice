//! The digital check's arithmetic (Shoot.zig runs the check): two recorded
//! periods of every unknown in, the first sample where they differ out; the
//! converged period's probe columns copied into the published wave; and the
//! warning that names the digital device type when the check fails.
//! Cites: none.
//!
//! Contents:
//! - `pub const Tolerance = struct`
//! - `pub const Mismatch = struct`
//! - `pub fn firstMismatch(a: []const f64, b: []const f64, n: usize, tol: Tolerance) ?Mismatch`
//! - `pub fn publish(full: []const f64, n: usize, probes: []const u32, wave: []f64) void`
//! - `pub fn report(ckt: *const root.Circuit, period_s: f64, miss: ?Mismatch) void`

const std = @import("std");
const assert = std.debug.assert;
const root = @import("../types.zig");

/// How far a repeated unknown may move: `abs + rel * max(|a|, |b|)`.
pub const Tolerance = struct { abs: f64, rel: f64 };

/// The first sample at which two recorded periods differ: its row (step),
/// the unknown, and that unknown's value in each period.
pub const Mismatch = struct { row: usize, unknown: u32, first: f64, second: f64 };

/// The first (row, unknown), row-major, at which `b` leaves `a` by more
/// than `tol`, or null when none does. Rows are [t, x_0 .. x_(n-1)]; the
/// time column is not compared, since the second period runs at t + T. A
/// NaN always differs. Asserts both hold the same whole rows.
pub fn firstMismatch(a: []const f64, b: []const f64, n: usize, tol: Tolerance) ?Mismatch {
    const cols = n + 1;
    assert(a.len == b.len);
    assert(a.len % cols == 0);
    assert(tol.abs >= 0 and tol.rel >= 0);
    for (0..a.len / cols) |row| for (1..cols) |c| {
        const x = a[row * cols + c];
        const y = b[row * cols + c];
        if (!(@abs(x - y) <= tol.abs + tol.rel * @max(@abs(x), @abs(y))))
            return .{ .row = row, .unknown = @intCast(c - 1), .first = x, .second = y };
    };
    return null;
}

/// Copies `full`'s rows [t, x_0 .. x_(n-1)] into `wave`'s rows
/// [t, x(probes)...], the layout `integrateOnePeriod` would have written.
/// An empty `wave` asks for nothing. Asserts the row counts agree.
pub fn publish(full: []const f64, n: usize, probes: []const u32, wave: []f64) void {
    if (wave.len == 0) return;
    const cols = n + 1;
    const out = 1 + probes.len;
    const rows = full.len / cols;
    assert(full.len == rows * cols);
    assert(wave.len == rows * out);
    for (0..rows) |r| {
        wave[r * out] = full[r * cols];
        for (probes, 0..) |p, j| {
            assert(p < n);
            wave[r * out + 1 + j] = full[r * cols + 1 + p];
        }
    }
}

/// Warns that the digital state is not periodic at `period_s`, naming the
/// first digital device type and where the periods part (`miss`), or that
/// the period after the converged one failed to integrate (null). Asserts
/// the circuit holds a digital device.
pub fn report(ckt: *const root.Circuit, period_s: f64, miss: ?Mismatch) void {
    var name: []const u8 = "";
    for (ckt.batches) |b| if (b.digital) {
        name = b.type_name;
        break;
    };
    assert(name.len != 0); // Only a digital circuit runs the check.
    if (miss) |m| {
        const node = ckt.nodeName(m.unknown);
        std.log.warn("pss: device type '{s}' holds digital state that is not periodic at T = {e} s: the period after the converged one leaves it at unknown {d} ({s}), step {d}: {e} then {e}; try a multiple of T", .{ name, period_s, m.unknown, node, m.row, m.first, m.second });
    } else {
        std.log.warn("pss: device type '{s}' holds digital state whose periodicity at T = {e} s is unchecked: the period after the converged one failed to integrate", .{ name, period_s });
    }
}

// ---- tests ----

test "periodic-digital: firstMismatch skips time, honours the tolerance and catches NaN" {
    // Oracle: rows written by hand, n = 2 (ground and one node).
    const a = [_]f64{ 0, 0, 1.0, 1, 0, 2.0 };
    var b = [_]f64{ 5, 0, 1.0 + 1e-9, 6, 0, 2.0 };
    const tol: Tolerance = .{ .abs = 1e-7, .rel = 1e-3 };
    try std.testing.expectEqual(@as(?Mismatch, null), firstMismatch(&a, &b, 2, tol));
    b[5] = 2.1;
    const m = firstMismatch(&a, &b, 2, tol).?;
    try std.testing.expectEqual(@as(usize, 1), m.row);
    try std.testing.expectEqual(@as(u32, 1), m.unknown);
    b[5] = std.math.nan(f64);
    try std.testing.expect(firstMismatch(&a, &b, 2, tol) != null);
}

test "periodic-digital: publish copies the probe columns of every row" {
    const full = [_]f64{ 0, 0, 1, 2, 1, 0, 3, 4 };
    var wave: [4]f64 = undefined;
    publish(&full, 3, &.{2}, &wave);
    try std.testing.expectEqualSlices(f64, &.{ 0, 2, 1, 4 }, &wave);
}
