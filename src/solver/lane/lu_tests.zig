//! Tests of `LaneLu(W)`: lane l against the scalar `SparseLu` replay of lane l.
//! Test code only. In: nothing. Out: test verdicts. Cites nothing.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const sparse_lu = @import("../sparse_lu.zig");
const LaneLu = @import("lu.zig").LaneLu;

fn expectLanesReplay(comptime W: usize) !void {
    const gpa = testing.allocator;
    const L = LaneLu(W);
    const SparseLu = sparse_lu.SparseLu;
    const Sys = SparseLu.test_access.TestSystem;
    var prng = std.Random.DefaultPrng.init(0x1a7e5);
    const r = prng.random();
    for (0..96) |t| {
        const n: u32 = @intCast(1 + t % 24);
        const sys = try Sys.init(gpa, r, n, 0.25);
        defer sys.deinit(gpa);
        const nnz = sys.vals.len;
        const q = try gpa.alloc(u32, n);
        defer gpa.free(q);
        for (q, 0..) |*c, i| c.* = @intCast(i);
        r.shuffle(u32, q);
        var base = try SparseLu.init(gpa, n, sys.col_ptr, q);
        defer base.deinit(gpa);
        base.factor(gpa, sys.col_ptr, sys.row_idx, sys.vals, 1e-3) catch continue;
        var ll = try L.init(gpa, &base);
        defer ll.deinit(gpa);

        // Lane l scales every entry by 1 +- 10%; some lanes also get one
        // NaN or Inf entry, which must fail exactly when the scalar replay
        // fails.
        const lane_vals = try gpa.alloc([W]f64, nnz);
        defer gpa.free(lane_vals);
        var finite: [W]bool = @splat(true);
        for (0..W) |l| {
            for (lane_vals, sys.vals) |*v, a| v[l] = a * (0.9 + 0.2 * r.float(f64));
            const bad_val: f64 = switch (r.uintLessThan(u8, 6)) {
                0 => std.math.nan(f64),
                1 => -std.math.inf(f64),
                else => continue, // else: the other four draws keep the lane finite
            };
            lane_vals[r.uintLessThan(usize, nnz)][l] = bad_val;
            finite[l] = false;
        }
        const plane = try gpa.alloc(L.V, nnz);
        defer gpa.free(plane);
        for (plane, lane_vals) |*v, a| v.* = a;
        const mask = ll.refactor(L.Plane{ .col_ptr = sys.col_ptr, .vals = plane }, 1e-12);
        for (ll.w) |v| try testing.expect(@reduce(.And, v == @as(L.V, @splat(0))));

        const bufs = try gpa.alloc(f64, 3 * @as(usize, n));
        defer gpa.free(bufs);
        const rhs = bufs[0..n];
        const xs = bufs[n .. 2 * n];
        const xt = bufs[2 * n ..];
        const col = try gpa.alloc(f64, nnz);
        defer gpa.free(col);
        for (rhs) |*v| v.* = 2 * r.float(f64) - 1;
        const lv = try gpa.alloc(L.V, 3 * @as(usize, n));
        defer gpa.free(lv);
        const lb = lv[0..n];
        const lx = lv[n .. 2 * n];
        const lxt = lv[2 * n ..];
        for (lb, rhs) |*o, v| o.* = @splat(v);
        ll.solve(lb, lx);
        ll.solveT(lb, lxt);

        for (0..W) |l| {
            for (col, lane_vals) |*o, v| o.* = v[l];
            const scalar_bad = if (base.refactor(sys.col_ptr, col, 1e-12)) |_| false else |_| true;
            try testing.expectEqual(scalar_bad, (mask >> @intCast(l)) & 1 != 0);
            if (scalar_bad or !finite[l]) continue;
            base.solve(rhs, xs);
            base.solveT(rhs, xt);
            for (xs, xt, lx, lxt) |a, at, vx, vt| {
                const x_l: [W]f64 = vx;
                const t_l: [W]f64 = vt;
                try testing.expectEqual(@as(u64, @bitCast(a)), @as(u64, @bitCast(x_l[l])));
                try testing.expectEqual(@as(u64, @bitCast(at)), @as(u64, @bitCast(t_l[l])));
            }
        }
    }
}

test "LaneLu(W) lane l is the scalar replay of lane l on random systems, NaN and Inf lanes included" {
    // W = 1 is the scalar oracle itself.
    try expectLanesReplay(1);
    try expectLanesReplay(std.simd.suggestVectorLength(f64) orelse 4);
    // The AVX-512 width (TODO 9.7), checked on every host.
    try expectLanesReplay(8);
}

test "LaneLu masks a lane whose finite values overflow in U off the pivot; the others stay bitwise" {
    const gpa = testing.allocator;
    const W = 4;
    const L = LaneLu(W);
    const SparseLu = sparse_lu.SparseLu;
    const c = SparseLu.test_access.overflow_case;
    var base = try SparseLu.init(gpa, 3, &c.col_ptr, &c.q);
    defer base.deinit(gpa);
    try base.factor(gpa, &c.col_ptr, &c.row_idx, &c.benign_vals, 1e-3);
    var ll = try L.init(gpa, &base);
    defer ll.deinit(gpa);
    // Lane 2 overflows; lane l of the rest scales A by l + 1.
    var plane: [c.benign_vals.len]L.V = undefined;
    for (&plane, c.benign_vals, c.overflow_vals) |*v, a, o| {
        v.* = .{ a, 2 * a, o, 4 * a };
    }
    for ([_]f64{ 1e-12, 0 }) |growth| {
        try testing.expectEqual(@as(u64, 1 << 2), ll.refactor(L.Plane{ .col_ptr = &c.col_ptr, .vals = &plane }, growth));
        for (0..W) |l| {
            if (l == 2) continue;
            var col: [plane.len]f64 = undefined;
            for (&col, plane) |*o, v| o.* = @as([W]f64, v)[l];
            try base.refactor(&c.col_ptr, &col, growth);
            for (base.ux.items, ll.ux) |s, v| try testing.expectEqual(@as(u64, @bitCast(s)), @as(u64, @bitCast(@as([W]f64, v)[l])));
            for (base.lx.items, ll.lx) |s, v| try testing.expectEqual(@as(u64, @bitCast(s)), @as(u64, @bitCast(@as([W]f64, v)[l])));
            for (base.udiag, ll.udiag) |s, v| try testing.expectEqual(@as(u64, @bitCast(s)), @as(u64, @bitCast(@as([W]f64, v)[l])));
        }
    }
}
