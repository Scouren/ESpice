//! Regression tests of the lane LU on a pivot tape that holds a fabricated
//! (void) pivot: the lanes replay it as the scalar replay does, so a void
//! unknown no longer sends every lane to the scalar path.
//! Test code only. In: nothing. Out: test verdicts. Cites nothing.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const direct = @import("../direct.zig");
const SparseLu = @import("../sparse_lu.zig").SparseLu;
const LaneLu = @import("lu.zig").LaneLu;
const LaneSolver = @import("solver.zig").LaneSolver;

// Unknown 1 is void: its row and column hold structural zeros only.
const col_ptr = [_]u32{ 0, 2, 4, 5, 6 };
const row_idx = [_]u32{ 0, 3, 0, 1, 2, 3 };
const void_vals = [_]f64{ 1, 0.5, 0, 0, 1, 1 };

fn expectVoidLanes(comptime W: usize) !void {
    const gpa = testing.allocator;
    const L = LaneLu(W);
    const q = [_]u32{ 0, 1, 2, 3 };
    var base = try SparseLu.init(gpa, 4, &col_ptr, &q);
    defer base.deinit(gpa);
    try base.factor(gpa, &col_ptr, &row_idx, &void_vals, 1e-3);
    try testing.expect(base.void_col[1]);
    var ll = try L.init(gpa, &base);
    defer ll.deinit(gpa);
    // Lane l scales A by 1 + l / 4; the last lane of W > 1 also turns a
    // fabricated pivot's slot nonzero (row 0 of the void column).
    var lane_vals: [void_vals.len][W]f64 = undefined;
    for (&lane_vals, void_vals) |*v, a| for (0..W) |l| {
        v[l] = a * (1 + 0.25 * @as(f64, @floatFromInt(l)));
    };
    if (W > 1) lane_vals[2][W - 1] = 0.3;
    var plane: [void_vals.len]L.V = undefined;
    for (&plane, lane_vals) |*v, a| v.* = a;
    const mask = ll.refactor(L.Plane{ .col_ptr = &col_ptr, .vals = &plane }, 1e-12);
    for (ll.w) |v| try testing.expect(@reduce(.And, v == @as(L.V, @splat(0))));
    // b_1 = 0: the void unknown's equation is 0 = b_1.
    const rhs = [_]f64{ 1, 0, -2, 0.5 };
    var lb: [4]L.V = undefined;
    var lx: [4]L.V = undefined;
    for (&lb, rhs) |*o, v| o.* = @splat(v);
    ll.solve(&lb, &lx);
    for (0..W) |l| {
        var col: [void_vals.len]f64 = undefined;
        for (&col, lane_vals) |*o, v| o.* = v[l];
        const scalar_bad = if (base.refactor(&col_ptr, &col, 1e-12)) |_| false else |_| true;
        try testing.expectEqual(scalar_bad, (mask >> @intCast(l)) & 1 != 0);
        if (scalar_bad) continue;
        for (base.lx.items, ll.lx) |s, v| try testing.expectEqual(@as(u64, @bitCast(s)), @as(u64, @bitCast(@as([W]f64, v)[l])));
        for (base.ux.items, ll.ux) |s, v| try testing.expectEqual(@as(u64, @bitCast(s)), @as(u64, @bitCast(@as([W]f64, v)[l])));
        for (base.udiag, ll.udiag) |s, v| try testing.expectEqual(@as(u64, @bitCast(s)), @as(u64, @bitCast(@as([W]f64, v)[l])));
        var xs: [4]f64 = undefined;
        base.solve(&rhs, &xs);
        for (xs, lx) |s, v| try testing.expectEqual(@as(u64, @bitCast(s)), @as(u64, @bitCast(@as([W]f64, v)[l])));
    }
    // Exactly the lane with the live void slot is masked.
    const want: u64 = if (W > 1) @as(u64, 1) << (W - 1) else 0;
    try testing.expectEqual(want, mask);
}

test "LaneLu(W) on a tape with a void column: lane l is bitwise the scalar replay, and only a live void slot masks a lane" {
    // Oracle: `SparseLu.refactor` and `solve` on each lane's own values.
    try expectVoidLanes(1);
    try expectVoidLanes(4);
}

test "LaneSolver keeps its lanes on the vector replay when the tape holds a void column" {
    // Oracle: the control. A lane that ran on the vector replay is left
    // `host_stale`; a peeled lane is not. With unknown 1 live (the control)
    // both lanes run on the vector replay, and the same must hold when it is void.
    const gpa = testing.allocator;
    const W = 2;
    const S = LaneSolver(W);
    const bases = [_][6]f64{ void_vals, .{ 1, 0.5, 0.25, 2, 1, 1 } };
    for (bases, 0..) |base, case| {
        var solvers: [W]direct.Solver = undefined;
        var ptrs: [W]*direct.Solver = undefined;
        for (&solvers, &ptrs) |*s, *p| {
            s.* = try direct.Solver.init(gpa, 4, &col_ptr, &row_idx, null, .{});
            p.* = s;
        }
        defer for (&solvers) |*s| s.deinit();
        var ls = try S.init(gpa, ptrs);
        defer ls.deinit();
        var vals: [6]S.V = undefined;
        var rhs: [4]S.V = undefined;
        var dx: [4]S.V = undefined;
        const live: S.V = .{ 1, -2 };
        const zero: S.V = @splat(0);
        // The void unknown's equation is 0 = b_1.
        for (&rhs, 0..) |*v, i| v.* = if (i == 1 and case == 0) zero else live;
        // Round 0 gives every lane its own first factor; round 1 has new
        // values on the same tapes.
        for ([_]f64{ 1, 1.01 }) |f| {
            for (&vals, base) |*v, a| v.* = .{ a * f, a * f * 1.5 };
            const singular = try ls.factorSolveNeg(&vals, &rhs, &dx, 3, .{});
            try testing.expectEqual(@as(S.Mask, 0), singular);
        }
        try testing.expectEqual(@as(S.Mask, 3), ls.joined);
        for (&solvers) |*s| try testing.expect(s.host_stale);
    }
}
