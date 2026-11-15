//! Regression tests of solver defects found by review: each was red before
//! its fix. In: small written-out systems. Out: nothing. Every test names
//! its oracle in its first comment.
//!
//! Contents (test fixtures only): `RingFix`

const std = @import("std");
const testing = std.testing;
const num = @import("core").numerics;
const direct = @import("direct.zig");
const FreqSolver = @import("freq_solve.zig").FreqSolver;

/// A 20-node ring in CSC order: G = 3 on the diagonal and -1 to both
/// neighbours, C = `c_diag` on the diagonal. Slot 0 is entry (0, 0).
const RingFix = struct {
    col_ptr: [21]u32,
    row_idx: [60]u32,
    g: [60]f64,
    c: [60]f64,

    fn init(c_diag: f64) RingFix {
        var r: RingFix = undefined;
        var p: u32 = 0;
        for (0..20) |j| {
            r.col_ptr[j] = p;
            var rows = [3]u32{ @intCast((j + 19) % 20), @intCast(j), @intCast((j + 1) % 20) };
            std.mem.sort(u32, &rows, {}, std.sort.asc(u32));
            for (rows) |i| {
                r.row_idx[p] = i;
                r.g[p] = if (i == j) 3 else -1;
                r.c[p] = if (i == j) c_diag else 0;
                p += 1;
            }
        }
        r.col_ptr[20] = p;
        std.debug.assert(p == 60);
        std.debug.assert(r.row_idx[0] == 0);
        return r;
    }
};

test "Solver.reset: admitted_lanes returns to 0, as on a fresh solver" {
    // Oracle: the state `init` leaves, read off the fresh solver below (0);
    // `reset`'s doc promises that state. Non-zero before the reset is
    // observed, not assumed: one replay with two LU threads judges the
    // pivot epoch.
    const gpa = testing.allocator;
    // The 4-node ring of direct.zig's tests: the general LU.
    const col_ptr = [_]u32{ 0, 3, 6, 9, 12 };
    const row_idx = [_]u32{ 0, 1, 3, 0, 1, 2, 1, 2, 3, 0, 2, 3 };
    var vals = [_]f64{ 4, 1, 1, 1, 4, 1, 1, 4, 1, 1, 1, 4 };
    var threaded = std.Io.Threaded.init(gpa, .{ .async_limit = .nothing });
    defer threaded.deinit();
    const exec: num.Execution = .{ .io = threaded.io(), .lu_threads = 2 };
    var s = try direct.Solver.init(gpa, 4, &col_ptr, &row_idx, null, .{});
    defer s.deinit();
    try testing.expectEqual(@as(u32, 0), s.admitted_lanes);
    try s.factor(&vals, exec);
    vals[0] = 5;
    try s.factor(&vals, exec);
    try testing.expect(s.admitted_lanes != 0);
    try s.reset(null);
    try testing.expectEqual(@as(u32, 0), s.admitted_lanes);
}

test "complex proxy: two Dyn terms on one slot give the modulus of their sum" {
    // Oracle: the entry the fills produce at slot 0, written out with
    // operands exact in binary: Re = 3 + (4 - 3.5) = 3.5 and
    // Im = w * 0.25 + (2 - 1.75) = w * 0.25 + 0.25 at the chunk's centre w.
    // Metamorphic twin: the single term 0.5 + 0.25j lays the same proxy,
    // every slot, bitwise.
    const gpa = testing.allocator;
    const n: u32 = 20;
    const nn = 2 * n;
    const ring = RingFix.init(0.25);
    const nz = ring.col_ptr[n];
    const W = FreqSolver.W;
    var omegas: [W]f64 = undefined;
    for (&omegas, 0..) |*w, k| w.* = @floatFromInt(k + 1);
    var rhs: [nn]f64 = @splat(0);
    rhs[1] = 1;
    var x: [W * nn]f64 = undefined;
    const one_re: [W]f64 = @splat(0.5);
    const one_im: [W]f64 = @splat(0.25);
    var two_re: [2 * W]f64 = undefined;
    var two_im: [2 * W]f64 = undefined;
    for (0..W) |k| {
        two_re[k] = 4;
        two_re[W + k] = -3.5;
        two_im[k] = 2;
        two_im[W + k] = -1.75;
    }
    var one = try FreqSolver.fromPlanes(gpa, n, ring.col_ptr[0 .. n + 1], ring.row_idx[0..nz], ring.g[0..nz], ring.c[0..nz]);
    defer one.deinit();
    try one.solveBatch(&omegas, .{ .slots = &.{0}, .re = &one_re, .im = &one_im }, &rhs, &x, false);
    var two = try FreqSolver.fromPlanes(gpa, n, ring.col_ptr[0 .. n + 1], ring.row_idx[0..nz], ring.g[0..nz], ring.c[0..nz]);
    defer two.deinit();
    try two.solveBatch(&omegas, .{ .slots = &.{ 0, 0 }, .re = &two_re, .im = &two_im }, &rhs, &x, false);
    const want = std.math.hypot(3.5, omegas[W / 2] * 0.25 + 0.25);
    const proxy_one = one.strategy.sp.cx.?.proxy;
    const proxy_two = two.strategy.sp.cx.?.proxy;
    try testing.expectEqual(want, proxy_one[0]);
    try testing.expectEqual(want, proxy_two[0]);
    try testing.expectEqualSlices(u64, @ptrCast(proxy_one), @ptrCast(proxy_two));
    try testing.expectEqual(one.complex_lanes, two.complex_lanes);
}
