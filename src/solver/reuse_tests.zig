//! `reuse.zig` tests, every name prefixed `reuse-lu:`. Oracles: LAPACK's
//! scaled residual (LAWN 41, <= 30) recomputed here from a dense copy of A,
//! never from the solver's own certificate; the exact-arithmetic bound that
//! GMRES preconditioned by the factor of A0 ends within k + 1 steps when
//! A - A0 has rank k (asserted at k + 3); plain GMRES as the negative
//! control that bound must catch; and the refactor reason each crafted
//! failure must produce.

const std = @import("std");
const testing = std.testing;
const direct = @import("direct.zig");
const reuse = @import("reuse.zig");
const Gmres = @import("gmres.zig").Gmres;
const Allocator = std.mem.Allocator;

// ---- tests ----

/// A random sparse nonsymmetric pattern: each column holds its diagonal and
/// up to `extra` random rows. Values: a diagonal of magnitude 2 to 4 with a
/// random sign, off-diagonals in [-1, 1].
const System = struct {
    n: u32,
    col_ptr: []u32,
    row_idx: []u32,
    a0: []f64,
    a: []f64,
    dense: []f64,
    b: []f64,
    x: []f64,
    rhs: []f64,

    fn init(gpa: Allocator, r: std.Random, n: u32, extra: u32) !System {
        const nu: usize = n;
        const mask = try gpa.alloc(bool, nu);
        defer gpa.free(mask);
        var rows: std.ArrayList(u32) = .empty;
        errdefer rows.deinit(gpa);
        const col_ptr = try gpa.alloc(u32, nu + 1);
        errdefer gpa.free(col_ptr);
        col_ptr[0] = 0;
        for (0..nu) |j| {
            @memset(mask, false);
            mask[j] = true;
            for (0..extra) |_| mask[r.uintLessThan(usize, nu)] = true;
            for (mask, 0..) |m, i| if (m) try rows.append(gpa, @intCast(i));
            col_ptr[j + 1] = @intCast(rows.items.len);
        }
        const nnz = rows.items.len;
        const row_idx = try rows.toOwnedSlice(gpa);
        errdefer gpa.free(row_idx);
        const vals = try gpa.alloc(f64, 2 * nnz + nu * nu + 3 * nu);
        var s: System = .{ .n = n, .col_ptr = col_ptr, .row_idx = row_idx, .a0 = vals[0..nnz], .a = vals[nnz..][0..nnz], .dense = vals[2 * nnz ..][0 .. nu * nu], .b = vals[2 * nnz + nu * nu ..][0..nu], .x = vals[2 * nnz + nu * nu + nu ..][0..nu], .rhs = vals[2 * nnz + nu * nu + 2 * nu ..][0..nu] };
        for (0..nu) |j| s.fillColumn(r, s.a0, j);
        @memcpy(s.a, s.a0);
        for (s.b) |*bi| bi.* = 2 * r.float(f64) - 1;
        return s;
    }

    fn deinit(s: *System, gpa: Allocator) void {
        gpa.free(s.col_ptr);
        gpa.free(s.row_idx);
        gpa.free(s.a0.ptr[0 .. 2 * s.a0.len + @as(usize, s.n) * s.n + 3 * @as(usize, s.n)]);
    }

    fn fillColumn(s: *const System, r: std.Random, vals: []f64, j: usize) void {
        for (s.col_ptr[j]..s.col_ptr[j + 1]) |p| {
            vals[p] = if (s.row_idx[p] == j) (2 + 2 * r.float(f64)) * (if (r.boolean()) @as(f64, 1) else -1) else 2 * r.float(f64) - 1;
        }
    }

    /// `a` = `a0` with k distinct columns redrawn: rank(a - a0) <= k.
    fn rankK(s: *System, r: std.Random, k: u32) void {
        @memcpy(s.a, s.a0);
        var picked: [64]u32 = undefined;
        std.debug.assert(k <= picked.len);
        var got: u32 = 0;
        while (got < k) {
            const j = r.uintLessThan(u32, s.n);
            if (std.mem.indexOfScalar(u32, picked[0..got], j) != null) continue;
            picked[got] = j;
            got += 1;
            s.fillColumn(r, s.a, j);
        }
    }

    /// `a` = `a0` with every entry moved by a relative 1e-3 at most.
    fn smallNorm(s: *System, r: std.Random) void {
        for (s.a, s.a0) |*ai, a0i| ai.* = a0i * (1 + 1e-3 * (2 * r.float(f64) - 1));
    }

    /// LAWN 41's ||b - A x||_inf / (||A||_inf ||x||_inf n eps) of `vals`,
    /// from a dense copy.
    fn lawn(s: *System, vals: []const f64, b: []const f64, x: []const f64) f64 {
        const n: usize = s.n;
        @memset(s.dense, 0);
        for (0..n) |j| for (s.col_ptr[j]..s.col_ptr[j + 1]) |p| {
            s.dense[s.row_idx[p] * n + j] = vals[p];
        };
        var rmax: f64 = 0;
        var anorm: f64 = 0;
        var xmax: f64 = 0;
        for (0..n) |i| {
            var res = b[i];
            var row: f64 = 0;
            for (0..n) |j| {
                res -= s.dense[i * n + j] * x[j];
                row += @abs(s.dense[i * n + j]);
            }
            rmax = @max(rmax, @abs(res));
            anorm = @max(anorm, row);
            xmax = @max(xmax, @abs(x[i]));
        }
        return rmax / (anorm * xmax * @as(f64, @floatFromInt(n)) * std.math.floatEps(f64));
    }
};

/// The negative control: plain GMRES on A, no preconditioner, the same
/// relative target `solveStale` gives itself.
const Plain = struct {
    s: *const System,

    pub fn matvec(op: *@This(), v: []const f64, w: []f64) void {
        const s = op.s;
        @memset(w, 0);
        for (0..s.n) |j| for (s.col_ptr[j]..s.col_ptr[j + 1]) |p| {
            w[s.row_idx[p]] += s.a[p] * v[j];
        };
    }
};

const ks = [_]u32{ 1, 5, 20 };

test "reuse-lu: stale factors solve 200 random systems to the certificate, rank-k changes in at most k + 3 steps" {
    const gpa = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x5A1E_F00D);
    const r = prng.random();
    var worst: f64 = 0;
    var iter_max: [ks.len + 1]u32 = @splat(0);
    var iter_sum: [ks.len + 1]u64 = @splat(0);
    var plain_min: [ks.len]u32 = @splat(std.math.maxInt(u32));
    const seeds = 200;
    for (0..seeds) |_| {
        const n = 40 + r.uintLessThan(u32, 81);
        var s = try System.init(gpa, r, n, 4);
        defer s.deinit(gpa);
        var slv = try direct.Solver.init(gpa, n, s.col_ptr, s.row_idx, null, .{});
        defer slv.deinit();
        try slv.factor(s.a0, .{});
        var stale = try reuse.Reuse.init(gpa, n, false);
        defer stale.deinit(gpa);
        var plain = try Gmres.init(gpa, n, @min(reuse.iter_cap, n));
        defer plain.deinit(gpa);
        for (0..ks.len + 1) |case| {
            if (case == ks.len) s.smallNorm(r) else s.rankK(r, ks[case]);
            const out = stale.solveStale(&slv, s.a, s.b, s.x);
            const ratio = s.lawn(s.a, s.b, s.x);
            if (!(ratio <= reuse.accept_ratio) or !out.ok) {
                std.debug.print("reuse-lu: n={d} case={d} ratio={e} own={e} iters={d}\n", .{ n, case, ratio, out.ratio, out.iterations });
                return error.TestCertificateFailed;
            }
            worst = @max(worst, ratio);
            iter_max[case] = @max(iter_max[case], out.iterations);
            iter_sum[case] += out.iterations;
            if (case < ks.len) {
                if (out.iterations > ks[case] + 3) {
                    std.debug.print("reuse-lu: n={d} k={d} took {d} steps\n", .{ n, ks[case], out.iterations });
                    return error.TestRankBoundFailed;
                }
                // The negative control: without the factor the bound fails.
                var op: Plain = .{ .s = &s };
                @memset(s.x, 0);
                const res = plain.solve(&op, s.b, s.x, 1e-12, 0);
                plain_min[case] = @min(plain_min[case], res.iterations);
            }
        }
    }
    std.debug.print("reuse-lu: S1 worst ratio {e:.3}; steps max/mean k=1 {d}/{d:.2} k=5 {d}/{d:.2} k=20 {d}/{d:.2} small-norm {d}/{d:.2}; plain GMRES min steps k=1 {d} k=5 {d} k=20 {d}\n", .{
        worst,
        iter_max[0],
        @as(f64, @floatFromInt(iter_sum[0])) / seeds,
        iter_max[1],
        @as(f64, @floatFromInt(iter_sum[1])) / seeds,
        iter_max[2],
        @as(f64, @floatFromInt(iter_sum[2])) / seeds,
        iter_max[3],
        @as(f64, @floatFromInt(iter_sum[3])) / seeds,
        plain_min[0],
        plain_min[1],
        plain_min[2],
    });
    // The bound is an oracle only if plain GMRES breaks it on every system.
    for (ks, plain_min) |k, p| try testing.expect(p > k + 3);
    // Ratchets on the measured run: a 1e-3 relative change is nearly free.
    try testing.expect(iter_max[ks.len] <= reuse.refactor_iters);
}

test "reuse-lu: step refactors for each named reason and every answer meets the certificate" {
    const gpa = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0xFA11);
    const r = prng.random();
    const n = 120;
    var s = try System.init(gpa, r, n, 4);
    defer s.deinit(gpa);
    var slv = try direct.Solver.init(gpa, n, s.col_ptr, s.row_idx, null, .{});
    defer slv.deinit();
    var stale = try reuse.Reuse.init(gpa, n, false);
    defer stale.deinit(gpa);
    const st = &stale.stats;
    for (s.rhs, s.b) |*ri, bi| ri.* = -bi;
    const Check = struct {
        fn f(sys: *System) !void {
            const ratio = sys.lawn(sys.a, sys.b, sys.x);
            if (!(ratio <= reuse.accept_ratio)) return error.TestCertificateFailed;
        }
    };

    // No factors: refactor, direct solve.
    try stale.step(&slv, s.a, s.rhs, s.x, .{}, null);
    try Check.f(&s);
    try testing.expectEqual(@as(u64, 1), st.why[@intFromEnum(reuse.Why.none)]);
    // The factored matrix again: a direct solve, no Krylov.
    try stale.step(&slv, s.a, s.rhs, s.x, .{}, null);
    try testing.expectEqual(@as(u64, 2), st.direct_solves);
    try testing.expectEqual(@as(u64, 0), st.krylov_solves);
    // A rank-1 change: Krylov on the stale factor.
    s.rankK(r, 1);
    try stale.step(&slv, s.a, s.rhs, s.x, .{}, null);
    try Check.f(&s);
    try testing.expectEqual(@as(u64, 1), st.krylov_solves);
    try testing.expectEqual(@as(u64, 1), st.refactors);

    // S5: 60 columns scaled by 1 to 1e6, log-spaced, are a bad
    // preconditioner: A M^-1 = A0 D A0^-1 has 60 distinct eigenvalues, so
    // GMRES misses within the cap and the fallback refactors and solves
    // directly. (One factor for the whole block clusters them at 1e6, and
    // GMRES met the certificate in fewer steps than the cap.)
    @memcpy(s.a, s.a0);
    for (0..60) |j| for (s.col_ptr[j]..s.col_ptr[j + 1]) |p| {
        s.a[p] *= std.math.pow(f64, 1e6, @as(f64, @floatFromInt(j)) / 59);
    };
    try stale.step(&slv, s.a, s.rhs, s.x, .{}, null);
    try Check.f(&s);
    try testing.expectEqual(@as(u64, 1), st.fallbacks);
    try testing.expectEqual(@as(u64, 1), st.why[@intFromEnum(reuse.Why.fallback)]);
    try testing.expectEqual(@as(u32, reuse.iter_cap), st.krylov_iters_max);

    // S5: another caller factors the solver (its epoch moves): refactor.
    try slv.factor(s.a0, .{});
    try stale.step(&slv, s.a, s.rhs, s.x, .{}, null);
    try Check.f(&s);
    try testing.expectEqual(@as(u64, 1), st.why[@intFromEnum(reuse.Why.epoch)]);

    // A rank-20 change takes more than `refactor_iters` steps, so the next
    // solve refactors first.
    @memcpy(s.a0, s.a);
    s.rankK(r, 20);
    try stale.step(&slv, s.a, s.rhs, s.x, .{}, null);
    try Check.f(&s);
    try testing.expect(stale.last_iters > reuse.refactor_iters);
    s.rankK(r, 1);
    try stale.step(&slv, s.a, s.rhs, s.x, .{}, null);
    try Check.f(&s);
    try testing.expectEqual(@as(u64, 1), st.why[@intFromEnum(reuse.Why.slow)]);

    // A pivot failure (a zero column whose row other columns still use,
    // so not a void unknown) on a refactor that is due returns the
    // factor's error and leaves no factors; the next solve refactors with
    // reason `none`. (A Krylov solve on that singular A met the
    // certificate with a huge x: the backward error is small. Only a
    // refactor can see the singularity.)
    s.rankK(r, 20);
    try stale.step(&slv, s.a, s.rhs, s.x, .{}, null);
    try testing.expect(stale.last_iters > reuse.refactor_iters);
    @memcpy(s.a, s.a0);
    const c = for (0..n) |j| {
        if (std.mem.indexOfScalar(u32, s.row_idx[0..s.col_ptr[j]], @intCast(j)) != null) break j;
    } else unreachable;
    for (s.col_ptr[c]..s.col_ptr[c + 1]) |p| s.a[p] = 0;
    try testing.expectError(error.SingularMatrix, stale.step(&slv, s.a, s.rhs, s.x, .{}, null));
    try testing.expect(!slv.factored);
    @memcpy(s.a, s.a0);
    try stale.step(&slv, s.a, s.rhs, s.x, .{}, null);
    try Check.f(&s);
    try testing.expectEqual(@as(u64, 2), st.why[@intFromEnum(reuse.Why.none)]);
    try testing.expectEqual(st.refactors, st.why[0] + st.why[1] + st.why[2] + st.why[3]);
}

test "reuse-lu: Krylov steps on a stale factor allocate nothing" {
    var prng = std.Random.DefaultPrng.init(0xA110C);
    const r = prng.random();
    var failing = testing.FailingAllocator.init(testing.allocator, .{});
    const gpa = failing.allocator();
    const n = 64;
    var s = try System.init(testing.allocator, r, n, 4);
    defer s.deinit(testing.allocator);
    var slv = try direct.Solver.init(gpa, n, s.col_ptr, s.row_idx, null, .{});
    defer slv.deinit();
    var stale = try reuse.Reuse.init(gpa, n, true);
    defer stale.deinit(gpa);
    for (s.rhs, s.b) |*ri, bi| ri.* = -bi;
    try stale.step(&slv, s.a, s.rhs, s.x, .{}, 1.0);
    // Every allocation from here on fails.
    failing.fail_index = failing.alloc_index;
    for (0..20) |i| {
        s.smallNorm(r);
        try stale.step(&slv, s.a, s.rhs, s.x, .{}, @floatFromInt(i % 3));
        const ratio = s.lawn(s.a, s.b, s.x);
        try testing.expect(ratio <= reuse.accept_ratio);
    }
    try testing.expectEqual(@as(u64, 20), stale.stats.krylov_solves);
    try testing.expectEqual(@as(u64, 1), stale.stats.refactors);
    // alpha 1.0, then 0, 1, 2 repeating: three distinct values, 1.0 among them.
    try testing.expectEqual(@as(u32, 3), stale.stats.distinct_alphas);
}

test "reuse-lu: alphaOf reads a charged companion hook's ag0 and nothing else" {
    const Hook = struct { c: struct { ag0: f64 }, has_charge: bool };
    const h: Hook = .{ .c = .{ .ag0 = 2e9 }, .has_charge = true };
    try testing.expectEqual(@as(?f64, 2e9), reuse.alphaOf(&h));
    const dry: Hook = .{ .c = .{ .ag0 = 2e9 }, .has_charge = false };
    try testing.expectEqual(@as(?f64, null), reuse.alphaOf(dry));
    try testing.expectEqual(@as(?f64, null), reuse.alphaOf(struct {}{}));
}
