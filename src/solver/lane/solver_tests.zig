//! Tests of `LaneSolver(W)`: lane l against its own scalar `direct.Solver`.
//! Test code only. In: nothing. Out: test verdicts. Cites nothing.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const direct = @import("../direct.zig");
const SparseLu = @import("../sparse_lu.zig").SparseLu;
const Lanes = @import("lanes.zig").Lanes;
const LaneSolver = @import("solver.zig").LaneSolver;

fn expectLanesMatch(comptime W: usize) !void {
    const gpa = testing.allocator;
    const S = LaneSolver(W);
    const Sys = SparseLu.test_access.TestSystem;
    var prng = std.Random.DefaultPrng.init(0x1a7e50);
    const r = prng.random();
    var vector_lanes: usize = 0;
    var peeled_lanes: usize = 0;
    for (0..64) |t| {
        const n: u32 = @intCast(2 + t % 20);
        const sys = try Sys.init(gpa, r, n, 0.3);
        defer sys.deinit(gpa);
        const nnz = sys.vals.len;
        var mine: [W]direct.Solver = undefined;
        var refs: [W]direct.Solver = undefined;
        var ptrs: [W]*direct.Solver = undefined;
        for (&mine, &refs, &ptrs) |*a, *b, *p| {
            a.* = try direct.Solver.init(gpa, n, sys.col_ptr, sys.row_idx, null, .{});
            b.* = try direct.Solver.init(gpa, n, sys.col_ptr, sys.row_idx, null, .{});
            p.* = a;
        }
        defer for (&mine, &refs) |*a, *b| {
            a.deinit();
            b.deinit();
        };
        var ls = try S.init(gpa, ptrs);
        defer ls.deinit();

        const vals = try gpa.alloc(S.V, nnz);
        defer gpa.free(vals);
        const rhs = try gpa.alloc(S.V, 2 * @as(usize, n));
        defer gpa.free(rhs);
        const dx = rhs[n..];
        const col = try gpa.alloc(f64, nnz + 2 * @as(usize, n));
        defer gpa.free(col);
        for (vals, sys.vals) |*v, a| v.* = @splat(a);
        for (0..8) |_| {
            // Per lane: keep the last values (a bypass), scale them 1 +- 5%
            // (a replay), redraw an entry (often a re-pivot) or zero a
            // column (singular).
            var arr: []([W]f64) = @ptrCast(vals);
            for (0..W) |l| switch (r.uintLessThan(u8, 8)) {
                0, 1 => {},
                2 => arr[r.uintLessThan(usize, nnz)][l] = 4 * r.float(f64) - 2,
                3 => {
                    const c = r.uintLessThan(usize, n);
                    for (sys.col_ptr[c]..sys.col_ptr[c + 1]) |p| arr[p][l] = 0;
                },
                else => for (arr, sys.vals) |*v, a| {
                    v[l] = a * (0.95 + 0.1 * r.float(f64));
                },
            };
            for (rhs[0..n]) |*v| {
                var a: [W]f64 = undefined;
                for (&a) |*x| x.* = 2 * r.float(f64) - 1;
                v.* = a;
            }
            const m: S.Mask = @truncate(r.int(u64) | 1);
            const singular = try ls.factorSolveNeg(vals, rhs[0..n], dx, m, .{});
            try testing.expectEqual(@as(S.Mask, 0), singular & ~m);
            for (0..W) |l| {
                if ((m >> @intCast(l)) & 1 == 0) continue;
                if ((ls.joined >> @intCast(l)) & 1 != 0) vector_lanes += 1 else peeled_lanes += 1;
                const v_l = col[0..nnz];
                const b_l = col[nnz..][0..n];
                for (v_l, vals) |*o, v| o.* = Lanes(W).lane(v, l);
                for (b_l, rhs[0..n]) |*o, v| o.* = Lanes(W).lane(v, l);
                const ref_bad = if (refs[l].factor(v_l, .{})) |_| false else |e| switch (e) {
                    error.SingularMatrix => true,
                    else => return e,
                };
                try testing.expectEqual(ref_bad, (singular >> @intCast(l)) & 1 != 0);
                if (ref_bad) continue;
                const x_l = col[nnz + n ..][0..n];
                refs[l].solveNeg(b_l, x_l);
                for (x_l, dx) |a, v| try testing.expectEqual(@as(u64, @bitCast(a)), @as(u64, @bitCast(Lanes(W).lane(v, l))));
            }
        }
    }
    // Both paths ran.
    try testing.expect(vector_lanes > 0 and peeled_lanes > 0);
}

test "LaneSolver(W) lane l is bitwise its own scalar factor and solveNeg, through re-pivots, singular lanes and bypasses" {
    try expectLanesMatch(2);
    try expectLanesMatch(std.simd.suggestVectorLength(f64) orelse 4);
}
