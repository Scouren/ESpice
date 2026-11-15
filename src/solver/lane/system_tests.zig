//! Tests of `LaneSystem(W, Sys, Hook)` under `converger.newtonLanes`: lane l
//! against the scalar `newton` on lane l, on a toy diode network.
//! Test code only. In: nothing. Out: test verdicts. Cites nothing.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const Lanes = @import("lanes.zig").Lanes;
const LaneSystem = @import("system.zig").LaneSystem;
const converger = @import("../converger.zig");

/// A diode-loaded sparse network: F(x) = A x + c (e^(x / 0.5) - 1) - b, a
/// step limiter, and a device that flips once when first staged.
const Toy = struct {
    n: u32,
    nnz: u32,
    col_ptr: []const u32,
    row_idx: []const u32,
    diag_slots: []const u32,
    current_row: []const bool,
    a: []f64,
    c: []f64,
    b: []f64,
    rhs: []f64,
    g: []f64,
    flips: u8 = 1,
    staged: u32 = 0,

    pub fn applyLimits(self: *Toy, x: []f64, x_old: []const f64) bool {
        var hit = false;
        for (x[0..self.n], x_old[0..self.n]) |*xi, xo| {
            if (@abs(xi.* - xo) > 1) {
                xi.* = xo + std.math.copysign(@as(f64, 1), xi.* - xo);
                hit = true;
            }
        }
        return hit;
    }

    pub fn updateStates(self: *Toy, _: []const f64) ?f64 {
        self.staged += 1;
        if (self.flips == 0) return null;
        self.flips -= 1;
        return 0;
    }

    const Hook = struct {
        pub fn assemble(_: Hook, s: *Toy, x: []const f64, t: f64) void {
            _ = t;
            @memcpy(s.g, s.a);
            @memset(s.rhs, 0);
            for (0..s.n) |j| for (s.col_ptr[j]..s.col_ptr[j + 1]) |p| {
                s.rhs[s.row_idx[p]] += s.a[p] * x[j];
            };
            for (0..s.n) |i| {
                const e = @exp(x[i] / 0.5);
                s.rhs[i] += s.c[i] * (e - 1) - s.b[i];
                s.g[s.diag_slots[i]] += s.c[i] / 0.5 * e;
            }
        }
        pub fn vals(_: Hook, s: *Toy) []f64 {
            return s.g;
        }
        pub fn diagAt(_: Hook, s: *Toy, slot: u32) f64 {
            return s.g[slot];
        }
    };
};

fn expectNewtonLanes(comptime W: usize) !void {
    const gpa = testing.allocator;
    const SparseLu = @import("../sparse_lu.zig").SparseLu;
    const LS = LaneSystem(W, Toy, Toy.Hook);
    var prng = std.Random.DefaultPrng.init(0x7e57);
    const r = prng.random();
    var converged_lanes: usize = 0;
    for (0..24) |trial| {
        const n: u32 = @intCast(3 + trial % 9);
        const sys = try SparseLu.test_access.TestSystem.init(gpa, r, n, 0.3);
        defer sys.deinit(gpa);
        const nnz: u32 = @intCast(sys.vals.len);
        const diag = try gpa.alloc(u32, n);
        defer gpa.free(diag);
        for (diag, 0..) |*d, j| {
            for (sys.col_ptr[j]..sys.col_ptr[j + 1]) |p| if (sys.row_idx[p] == j) {
                d.* = @intCast(p);
            };
        }
        const cur = try gpa.alloc(bool, n);
        defer gpa.free(cur);
        for (cur) |*c| c.* = r.boolean();

        // Lanes 0..W and their scalar twins W..2W.
        const per = 2 * @as(usize, nnz) + 3 * @as(usize, n) + 1;
        const store = try gpa.alloc(f64, 2 * W * per);
        defer gpa.free(store);
        var toys: [2 * W]Toy = undefined;
        for (&toys, 0..) |*t, k| {
            const m = store[k * per ..][0..per];
            t.* = .{
                .n = n,
                .nnz = nnz,
                .col_ptr = sys.col_ptr,
                .row_idx = sys.row_idx,
                .diag_slots = diag,
                .current_row = cur,
                .a = m[0..nnz],
                .c = m[nnz..][0..n],
                .b = m[nnz + n ..][0..n],
                .rhs = m[nnz + 2 * n ..][0 .. n + 1],
                .g = m[nnz + 3 * n + 1 ..][0..nnz],
            };
        }
        for (toys[0..W]) |*t| {
            for (t.a, sys.vals) |*o, v| o.* = v * (0.8 + 0.4 * r.float(f64));
            for (t.c) |*c| c.* = if (r.uintLessThan(u8, 3) == 0) 1e-3 * r.float(f64) else 0;
            for (t.b) |*b| b.* = 4 * r.float(f64) - 2;
            t.flips = r.uintLessThan(u8, 2);
            // One lane in four is singular: a column with no entries and
            // no diode.
            if (r.uintLessThan(u8, 4) == 0) {
                const col = r.uintLessThan(usize, n);
                for (sys.col_ptr[col]..sys.col_ptr[col + 1]) |p| t.a[p] = 0;
                t.c[col] = 0;
            }
        }
        for (toys[0..W], toys[W..]) |l, *twin| {
            @memcpy(twin.a, l.a);
            @memcpy(twin.c, l.c);
            @memcpy(twin.b, l.b);
            twin.flips = l.flips;
        }

        var wss: [2 * W]converger.Workspace = undefined;
        for (&wss) |*w| w.* = try converger.Workspace.init(gpa, n, sys.col_ptr, sys.row_idx, null, .{}, .{});
        defer for (&wss) |*w| w.deinit(gpa);
        var lane_ptrs: [W]*Toy = undefined;
        var ws_ptrs: [W]*converger.Workspace = undefined;
        for (0..W) |l| {
            lane_ptrs[l] = &toys[l];
            ws_ptrs[l] = &wss[l];
        }
        var ls = try LS.init(gpa, lane_ptrs, .{});
        defer ls.deinit(gpa);
        var lws = try converger.LaneWorkspace(W).init(gpa, ws_ptrs);
        defer lws.deinit(gpa);

        const opts: converger.Options = .{ .init_fix = trial % 2 == 0, .gmin = if (trial % 3 == 0) 1e-6 else 0, .max_iter = 100 };
        const x = try gpa.alloc(LS.V, n);
        defer gpa.free(x);
        const x_ref = try gpa.alloc(f64, W * @as(usize, n));
        defer gpa.free(x_ref);
        for (x, 0..) |*v, i| {
            var a: [W]f64 = undefined;
            for (&a, 0..) |*e, l| {
                e.* = r.float(f64) - 0.5;
                x_ref[l * n + i] = e.*;
            }
            v.* = a;
        }
        const res = try converger.newtonLanes(W, &ls, &lws, x, @splat(0), opts, LS.LaneHook{});
        try testing.expectEqual(@as(LS.Mask, 0), res.converged & res.singular);
        for (0..W) |l| {
            const bitl = @as(LS.Mask, 1) << @intCast(l);
            const xr = x_ref[l * n ..][0..n];
            const want = converger.newton(&toys[W + l], &wss[W + l], xr, 0, opts, Toy.Hook{}) catch |e| {
                try testing.expectEqual(error.SingularMatrix, e);
                try testing.expect(res.singular & bitl != 0);
                continue;
            };
            try testing.expect(res.singular & bitl == 0);
            try testing.expectEqual(want.converged, res.converged & bitl != 0);
            try testing.expectEqual(want.iterations, res.iterations[l]);
            try testing.expectEqual(toys[W + l].staged, toys[l].staged);
            converged_lanes += @intFromBool(want.converged);
            for (xr, x) |a, v| try testing.expectEqual(@as(u64, @bitCast(a)), @as(u64, @bitCast(Lanes(W).lane(v, l))));
        }
    }
    try testing.expect(converged_lanes > 0);
}

test "newtonLanes(W) lane l is bitwise the scalar newton on lane l, through limiting, flips, INITFIX, gmin and a singular lane" {
    try expectNewtonLanes(2);
    try expectNewtonLanes(std.simd.suggestVectorLength(f64) orelse 4);
}
