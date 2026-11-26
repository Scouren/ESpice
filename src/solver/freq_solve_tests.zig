//! Tests of the frequency solver (`freq_solve.zig`, `freq_batch.zig`,
//! `freq_held.zig`, `freq_fill.zig`) on ring systems. Oracles: the scalar
//! per-ω path, the `(1)` instantiation of each lane fill, positions written
//! out by hand and allocation-failure sweeps; each test names its own.
//!
//! Contents (test fixtures only): `StackedPoints` (with `load`), `Ring`,
//! `everyEntryPoint`

const std = @import("std");
const assert = std.debug.assert;
const testing = std.testing;
const Allocator = std.mem.Allocator;
const direct = @import("direct.zig");
const lane_lu = @import("lane/lu.zig");
const freq_solve = @import("freq_solve.zig");
const FreqSolver = freq_solve.FreqSolver;
const Dyn = freq_solve.Dyn;
const Stacked = freq_solve.Stacked;
const slotCol = freq_solve.slotCol;
const stackedPos = freq_solve.stackedPos;
const addDense = freq_solve.addDense;

/// G = 2 on the diagonal and -1 between ring neighbours (0 and n - 1
/// included), C = `c_diag` on the diagonal: a pattern no structured engine
/// takes, so the stacked 2n system gets the sparse LU.
const Ring = struct {
    const n_max = 24;
    col_ptr: [n_max + 1]u32 = undefined,
    row_idx: [3 * n_max]u32 = undefined,
    g: [3 * n_max]f64 = undefined,
    c: [3 * n_max]f64 = undefined,

    fn init(n: u32, c_diag: f64) Ring {
        assert(n >= 3);
        assert(n <= n_max);
        var r: Ring = .{};
        var p: u32 = 0;
        for (0..n) |j| {
            r.col_ptr[j] = p;
            var rows = [3]u32{ @intCast((j + n - 1) % n), @intCast(j), @intCast((j + 1) % n) };
            std.mem.sort(u32, &rows, {}, std.sort.asc(u32));
            for (rows) |i| {
                r.row_idx[p] = i;
                r.g[p] = if (i == j) 2 else -1;
                r.c[p] = if (i == j) c_diag else 0;
                p += 1;
            }
        }
        r.col_ptr[n] = p;
        return r;
    }
};

// ---- private ----

/// `Stacked` over lanes from several points on one stacked pattern: lane l
/// fills from `g[l]`/`c[l]`, one point's source-slot G and C snapshot, at
/// `omega[l]`. Same products, in the same order per entry, as `Stacked`,
/// so lane l is bitwise `Stacked(1)` of its own point. No `Dyn`: a deck
/// with `acDyn` terms solves per point. The host oracle of the GPU lane
/// backend's (point, ω) fill (phase 4); every point must share the pattern
/// `src_col_ptr`/`col_ptr`.
fn StackedPoints(comptime L: usize) type {
    return struct {
        const V = @Vector(L, f64);
        src_col_ptr: []const u32,
        col_ptr: []const u32,
        g: [L][]const f64,
        c: [L][]const f64,
        omega: V,

        /// Stacked column `col` per lane, as `Stacked.load`.
        pub inline fn load(s: @This(), col: usize, w: []V, prow: []const u32) void {
            const n = s.src_col_ptr.len - 1;
            const top = col < n;
            const j = if (top) col else col - n;
            const cs = s.src_col_ptr[j];
            const len: usize = s.src_col_ptr[j + 1] - cs;
            const rows = prow[s.col_ptr[col]..][0 .. 2 * len];
            for (0..len) |i| {
                var ga: [L]f64 = undefined;
                var ca: [L]f64 = undefined;
                for (0..L) |l| {
                    ga[l] = s.g[l][cs + i];
                    ca[l] = s.c[l][cs + i];
                }
                const gv: V = ga;
                const cv: V = ca;
                if (top) {
                    w[rows[i]] = gv;
                    w[rows[len + i]] = s.omega * cv;
                } else {
                    w[rows[i]] = -s.omega * cv;
                    w[rows[len + i]] = gv;
                }
            }
        }
    };
}

fn everyEntryPoint(gpa: Allocator, n: u32) !void {
    const ring: Ring = .init(n, 1e-3);
    const nnz = ring.col_ptr[n];
    var fs = try FreqSolver.fromPlanes(gpa, n, ring.col_ptr[0 .. n + 1], ring.row_idx[0..nnz], ring.g[0..nnz], ring.c[0..nnz]);
    defer fs.deinit();
    const nn: usize = 2 * @as(usize, n);
    var rhs: [2 * Ring.n_max]f64 = @splat(0);
    rhs[0] = 1;
    var x: [2 * Ring.n_max * 5]f64 = undefined;
    try fs.solve(1e3, rhs[0..nn], x[0..nn]);
    const omegas = [_]f64{ 1, 1e2, 1e4, 1e6, 1e8 };
    const dyn: Dyn = .{ .slots = &.{ 0, 1, 1_000_000 }, .re = &(@as([15]f64, @splat(0.5))), .im = &(@as([15]f64, @splat(0.25))) };
    try fs.solveBatch(&omegas, dyn, rhs[0..nn], x[0 .. omegas.len * nn], false);
    try fs.solveBatch(&omegas, .{}, rhs[0..nn], x[0 .. omegas.len * nn], true);
    try fs.factorEach(&omegas);
    var each: [2 * Ring.n_max * 5]f64 = @splat(1);
    fs.solveEach(each[0 .. omegas.len * nn], x[0 .. omegas.len * nn], false);
}

test "FreqSolver: every entry point frees all it holds on every allocation failure (#83)" {
    // n = 4 takes the dense strategy, n = 20 the sparse lanes. Any error but
    // OutOfMemory would be an allocation failure reported as a numerical one.
    inline for (.{ 4, 20 }) |n|
        try testing.checkAllAllocationFailures(@import("core").testing.fixed_growth, everyEntryPoint, .{@as(u32, n)});
}

test "FreqSolver: a dense factorEach that fails to grow keeps its held factors consistent" {
    // Grows from one held ω to three; the pivot rows' allocation fails. The
    // next factorEach of the same count must still allocate both.
    const ring: Ring = .init(4, 1e-3);
    const nnz = ring.col_ptr[4];
    for (0..2) |fail_at| {
        var failing = testing.FailingAllocator.init(testing.allocator, .{});
        var fs = try FreqSolver.fromPlanes(failing.allocator(), 4, ring.col_ptr[0..5], ring.row_idx[0..nnz], ring.g[0..nnz], ring.c[0..nnz]);
        defer fs.deinit();
        try testing.expect(fs.strategy == .dense);
        try fs.factorEach(&.{1});
        failing.fail_index = failing.alloc_index + fail_at;
        const omegas = [_]f64{ 1, 10, 100 };
        try testing.expectError(error.OutOfMemory, fs.factorEach(&omegas));
        failing.fail_index = std.math.maxInt(usize);
        try fs.factorEach(&omegas);
        var rhs: [3 * 8]f64 = @splat(0);
        for (0..3) |k| rhs[k * 8] = 1;
        var x: [3 * 8]f64 = undefined;
        fs.solveEach(&rhs, &x, false);
        // Each held factor solves its own ω: compare with a fresh solve.
        for (omegas, 0..) |w, k| {
            var want: [8]f64 = undefined;
            try fs.solve(w, rhs[k * 8 ..][0..8], &want);
            for (want, x[k * 8 ..][0..8]) |a, b| try testing.expectApproxEqAbs(a, b, 1e-12);
        }
    }
}

test "complex held factors solve each ω as a fresh solve does, both ways, and fall back when an ω cannot replay" {
    const gpa = testing.allocator;
    const n: u32 = 20;
    const nn = 2 * n;
    var ring: Ring = .init(n, 1e-3);
    // Diagonally dominant, so ω = 0 factors too.
    for (0..n) |j| for (ring.col_ptr[j]..ring.col_ptr[j + 1]) |p| {
        if (ring.row_idx[p] == j) ring.g[p] = 3;
    };
    const nz = ring.col_ptr[n];
    var fs = try FreqSolver.fromPlanes(gpa, n, ring.col_ptr[0 .. n + 1], ring.row_idx[0..nz], ring.g[0..nz], ring.c[0..nz]);
    defer fs.deinit();
    fs.complex_held = true;
    const omegas = [_]f64{ 0, 1, 3, 10, 30, 100, 300, 1000, 3000 };
    try fs.factorEach(&omegas);
    try testing.expect(fs.strategy.sp.cx_held.len != 0 and fs.strategy.sp.held.len == 0);
    var rhs: [omegas.len * nn]f64 = undefined;
    for (&rhs, 0..) |*v, i| v.* = @as(f64, @floatFromInt(i % 7)) - 3;
    var got: [rhs.len]f64 = undefined;
    for ([_]bool{ false, true }) |adjoint| {
        fs.solveEach(&rhs, &got, adjoint);
        var want: [rhs.len]f64 = undefined;
        for (omegas, 0..) |_, k| {
            try FreqSolver.test_access.solveBatchSerial(&fs, &omegas, .{}, k, 1, rhs[k * nn ..][0..nn], want[0 .. omegas.len * nn], adjoint);
            for (want[k * nn ..][0..nn], got[k * nn ..][0..nn]) |a, b| try testing.expectApproxEqAbs(a, b, 1e-12);
        }
    }
    // A singular ω (column 0 charge-only at ω = 0) cannot replay the tape:
    // the stacked policy takes over and holds it as the identity.
    var bad = ring;
    for (0..n) |j| for (bad.col_ptr[j]..bad.col_ptr[j + 1]) |p| {
        if (j == 0) {
            bad.g[p] = 0;
            if (bad.row_idx[p] == 0) bad.c[p] = 0.02;
        }
    };
    fs.setPlanes(bad.g[0..nz], bad.c[0..nz]);
    try fs.factorEach(&omegas);
    try testing.expect(fs.strategy.sp.cx_held.len == 0);
    try testing.expectEqualSlices(u32, &.{0}, fs.held_id.items);
}

test "slotCol and stackedPos place every slot of a pattern with empty columns" {
    // Columns 1 and 3 are empty: col_ptr = 0 2 2 5 5 6.
    const col_ptr = [_]u32{ 0, 2, 2, 5, 5, 6 };
    const want_col = [_]usize{ 0, 0, 2, 2, 2, 4 };
    for (want_col, 0..) |j, slot| try testing.expectEqual(j, slotCol(&col_ptr, @intCast(slot)));
    // A slot at nnz (a ground entry) maps one past the last column.
    try testing.expectEqual(@as(usize, 5), slotCol(&col_ptr, 6));
    // Stacked column j holds column j's G rows then its ωC rows; column
    // n + j starts at 2 nnz with -ωC then G.
    for (0..6) |slot| {
        const j = want_col[slot];
        const cs = col_ptr[j];
        const len = col_ptr[j + 1] - cs;
        const q = stackedPos(&col_ptr, @intCast(slot));
        try testing.expectEqual(2 * cs + (slot - cs), q[0]);
        try testing.expectEqual(q[0] + len, q[1]);
        try testing.expectEqual(12 + q[0], q[2]);
        try testing.expectEqual(q[2] + len, q[3]);
    }
}

test "addDense writes the stacked-real [Re -Im; Im Re] image of one complex entry" {
    var a: [16]f64 = @splat(0);
    addDense(2, 4, &a, 1, 0, 3, 5);
    // Row-major 4 x 4: (1,0) += 3, (3,0) += 5, (1,2) -= 5, (3,2) += 3.
    const want = [16]f64{ 0, 0, 0, 0, 3, 0, -5, 0, 0, 0, 0, 0, 5, 0, 3, 0 };
    try testing.expectEqualSlices(f64, &want, &a);
}

test "StackedPoints: lane (point, ω) is bitwise Stacked(1) of its own point on the shared tape" {
    const gpa = testing.allocator;
    const n: u32 = 20; // above dense_threshold: the sparse strategy
    const a: Ring = .init(n, 1e-3);
    var b: Ring = .init(n, 3e-3);
    for (b.g[0..a.col_ptr[n]]) |*v| v.* *= 1.05;
    const nnz = a.col_ptr[n];
    var fa = try FreqSolver.fromPlanes(gpa, n, a.col_ptr[0 .. n + 1], a.row_idx[0..nnz], a.g[0..nnz], a.c[0..nnz]);
    defer fa.deinit();
    var fb = try FreqSolver.fromPlanes(gpa, n, b.col_ptr[0 .. n + 1], b.row_idx[0..nnz], b.g[0..nnz], b.c[0..nnz]);
    defer fb.deinit();
    // Lay point a's tape at 1e4 rad/s; point b replays it.
    try FreqSolver.test_access.setOmega(&fa, 1e4);
    const spa = &fa.strategy.sp;
    const spb = &fb.strategy.sp;
    const lu = spa.slv.sparse().?;
    const L = 4;
    var lanes = try lane_lu.LaneLu(L).init(gpa, lu);
    defer lanes.deinit(gpa);
    const omegas = [L]f64{ 1e2, 1e2, 1e6, 1e6 };
    const src: StackedPoints(L) = .{
        .src_col_ptr = spa.src_col_ptr,
        .col_ptr = spa.col_ptr,
        .g = .{ spa.g_vals, spb.g_vals, spa.g_vals, spb.g_vals },
        .c = .{ spa.c_vals, spb.c_vals, spa.c_vals, spb.c_vals },
        .omega = omegas,
    };
    const bad = lanes.refactor(src, spa.slv.params.refactor_growth_limit);
    const nn: usize = 2 * n;
    const bv = try gpa.alloc(@Vector(L, f64), 2 * nn);
    defer gpa.free(bv);
    for (bv[0..nn], 0..) |*v, i| v.* = @splat(@as(f64, @floatFromInt(i % 3)) - 1);
    lanes.solve(bv[0..nn], bv[nn..]);
    var one = try lane_lu.LaneLu(1).init(gpa, lu);
    defer one.deinit(gpa);
    const b1 = try gpa.alloc(@Vector(1, f64), 2 * nn);
    defer gpa.free(b1);
    for (0..L) |l| {
        const sp = if (l % 2 == 0) spa else spb;
        const want_bad = one.refactor(Stacked(1).of(sp, @as(@Vector(1, f64), @splat(omegas[l])), .{}, 0, 1), spa.slv.params.refactor_growth_limit);
        try testing.expectEqual(want_bad != 0, (bad >> @intCast(l)) & 1 != 0);
        if (want_bad != 0) continue;
        for (b1[0..nn], 0..) |*v, i| v.* = @splat(@as(f64, @floatFromInt(i % 3)) - 1);
        one.solve(b1[0..nn], b1[nn..]);
        for (bv[nn..], b1[nn..]) |got, want| {
            const g: [L]f64 = got;
            const w: [1]f64 = want;
            try testing.expectEqual(@as(u64, @bitCast(w[0])), @as(u64, @bitCast(g[l])));
        }
    }
}

test "provider chunks keep the scalar frequency history across tails and adjoint multiple right-hand sides" {
    const gpa = testing.allocator;
    const W = FreqSolver.W;
    const n: u32 = 20;
    const nn = 2 * n;
    const ring: Ring = .init(n, 1e-3);
    const nz = ring.col_ptr[n];
    const omegas = [_]f64{ 1, 3, 1e2, 1e3, 1e4, 3e4, 1e5, 1e6, 1e9 };
    var rhs: [2 * nn]f64 = @splat(0);
    rhs[0] = 1;
    rhs[nn + 3] = -2;
    rhs[nn + n + 4] = 0.25;
    for ([_]bool{ false, true }) |adjoint| {
        var solo = try FreqSolver.fromPlanes(gpa, n, ring.col_ptr[0 .. n + 1], ring.row_idx[0..nz], ring.g[0..nz], ring.c[0..nz]);
        defer solo.deinit();
        // The provider replays the stacked tape; so must its oracle.
        solo.complex_lanes = false;
        var provider = try FreqSolver.fromPlanes(gpa, n, ring.col_ptr[0 .. n + 1], ring.row_idx[0..nz], ring.g[0..nz], ring.c[0..nz]);
        defer provider.deinit();
        var want: [omegas.len * rhs.len]f64 = undefined;
        var got: [omegas.len * rhs.len]f64 = undefined;
        try solo.solveBatch(&omegas, .{}, &rhs, &want, adjoint);
        var base: usize = 0;
        while (base < omegas.len) : (base += W) {
            const count = @min(W, omegas.len - base);
            const chunk = (try provider.beginLaneChunk(&omegas, base, count, &rhs, &got, adjoint)) orelse continue;
            var ll = try lane_lu.LaneLu(W).init(gpa, @constCast(chunk.lu));
            defer ll.deinit(gpa);
            var ow: [W]f64 = undefined;
            for (&ow, 0..) |*o, l| o.* = omegas[base + @min(l, count - 1)];
            const bad = ll.refactor(StackedPoints(W){
                .src_col_ptr = chunk.src_col_ptr,
                .col_ptr = chunk.col_ptr,
                .g = @splat(chunk.g),
                .c = @splat(chunk.c),
                .omega = ow,
            }, chunk.growth);
            var b: [nn]@Vector(W, f64) = undefined;
            var x: [nn]@Vector(W, f64) = undefined;
            var r: usize = 0;
            while (r < rhs.len) : (r += nn) {
                for (&b, rhs[r..][0..nn]) |*v, scalar| v.* = @splat(scalar);
                if (adjoint) ll.solveT(&b, &x) else ll.solve(&b, &x);
                for (0..count) |l| {
                    if (bad & (@as(u64, 1) << @intCast(l)) != 0) continue;
                    for (x, 0..) |v, i| {
                        const row: [W]f64 = v;
                        got[(base + l) * rhs.len + r + i] = row[l];
                    }
                }
            }
            try provider.finishLaneChunk(&omegas, base, count, bad, &rhs, &got, adjoint);
        }
        try testing.expectEqualSlices(u64, @ptrCast(&want), @ptrCast(&got));
    }
}

test "packed held factors preserve ragged harmonics, transpose solves and singular identity blocks" {
    const gpa = testing.allocator;
    const lk = @import("kernels/lane.zig");
    const B = @import("kernels/frequency.zig").Bodies(lk.HostP);
    const n: u32 = 20;
    const nn = 2 * n;
    var ring: Ring = .init(n, 0);
    const nz = ring.col_ptr[n];
    // Column zero has only charge. Its zero-frequency block is singular,
    // while nonzero frequencies retain the same sparse pivot tape.
    for (0..n) |j| for (ring.col_ptr[j]..ring.col_ptr[j + 1]) |p| {
        if (ring.row_idx[p] == j) ring.g[p] = 3;
        if (j == 0) {
            ring.g[p] = 0;
            if (ring.row_idx[p] == 0) ring.c[p] = 0.02;
        }
    };
    var fs = try FreqSolver.fromPlanes(gpa, n, ring.col_ptr[0 .. n + 1], ring.row_idx[0..nz], ring.g[0..nz], ring.c[0..nz]);
    defer fs.deinit();
    const omegas = [_]f64{ -1, 0, 2, 0, 3, -3, 10, 0, 30 };
    const N = omegas.len;
    try fs.factorEach(&omegas);
    try testing.expectEqualSlices(u32, &.{ 1, 3, 7 }, fs.held_id.items);
    const tape = fs.heldTape().?;
    const built = try lk.buildTab(gpa, tape.lu, tape.col_ptr, tape.growth, direct.pivot_tol);
    defer gpa.free(built.idx);
    const lower = try gpa.alloc(f64, tape.lu.lx.items.len * N);
    defer gpa.free(lower);
    const upper = try gpa.alloc(f64, tape.lu.ux.items.len * N);
    defer gpa.free(upper);
    var diag: [nn * N]f64 = undefined;
    fs.packHeld(N, lower, upper, &diag);
    for (lower) |v| try testing.expect(std.math.isFinite(v));
    for (upper) |v| try testing.expect(std.math.isFinite(v));
    for (diag) |v| try testing.expect(std.math.isFinite(v));
    var rhs: [nn * N]f64 = undefined;
    var rhs_plane: [nn * N]f64 = undefined;
    for (0..N) |k| for (0..nn) |i| {
        const value = if (k == 6) 0 else @as(f64, @floatFromInt((k + 1) * (i + 1))) / 11;
        rhs[k * nn + i] = value;
        rhs_plane[i * N + k] = value;
    };
    var want: [nn * N]f64 = undefined;
    var got: [nn * N]f64 = undefined;
    var work: [nn * N]f64 = undefined;
    for ([_]bool{ false, true }) |adjoint| {
        fs.solveEach(&rhs, &want, adjoint);
        for (0..N) |k| {
            if (std.mem.indexOfScalar(u32, fs.held_id.items, @intCast(k)) != null) {
                for (0..nn) |i| got[i * N + k] = rhs[k * nn + i];
            } else {
                B.solve(built.tab, built.idx.ptr, lower.ptr, upper.ptr, &diag, &rhs_plane, &work, &got, N, k, adjoint);
            }
        }
        for (0..N) |k| for (0..nn) |i|
            try testing.expectEqual(@as(u64, @bitCast(want[k * nn + i])), @as(u64, @bitCast(got[i * N + k])));
    }
}

test "packed complex held factors solve bitwise as solveEach on ragged harmonics, both ways" {
    // The device's complex held solve is `complexSolve` on these packed
    // planes; a swapped re/im plane in the pack fails here.
    const gpa = testing.allocator;
    const lk = @import("kernels/lane.zig");
    const B = @import("kernels/frequency.zig").Bodies(lk.HostP);
    const n: u32 = 20;
    const nn = 2 * n;
    var ring: Ring = .init(n, 1e-3);
    for (0..n) |j| for (ring.col_ptr[j]..ring.col_ptr[j + 1]) |p| {
        if (ring.row_idx[p] == j) ring.g[p] = 3;
    };
    const nz = ring.col_ptr[n];
    var fs = try FreqSolver.fromPlanes(gpa, n, ring.col_ptr[0 .. n + 1], ring.row_idx[0..nz], ring.g[0..nz], ring.c[0..nz]);
    defer fs.deinit();
    fs.complex_held = true;
    const omegas = [_]f64{ 1, 3, 9, 27, -2 };
    const N = omegas.len;
    try fs.factorEach(&omegas);
    try testing.expect(fs.heldTape() == null);
    const tape = fs.complexHeldTape().?;
    const built = try lk.buildTab(gpa, tape.lu, tape.src_col_ptr, tape.growth, direct.pivot_tol);
    defer gpa.free(built.idx);
    try testing.expectEqual(tape.lu.lx.items.len, built.tab.nnz_l);
    const lower = try gpa.alloc(f64, 2 * tape.lu.lx.items.len * N);
    defer gpa.free(lower);
    const upper = try gpa.alloc(f64, 2 * tape.lu.ux.items.len * N);
    defer gpa.free(upper);
    var diag: [nn * N]f64 = undefined;
    fs.packComplexHeld(N, lower, upper, &diag);
    var rhs: [nn * N]f64 = undefined;
    var rhs_plane: [nn * N]f64 = undefined;
    for (0..N) |k| for (0..nn) |i| {
        const value = @as(f64, @floatFromInt((k + 1) * (i + 1))) / 11;
        rhs[k * nn + i] = value;
        rhs_plane[i * N + k] = value;
    };
    var want: [nn * N]f64 = undefined;
    var got: [nn * N]f64 = undefined;
    var work: [nn * N]f64 = undefined;
    for ([_]bool{ false, true }) |adjoint| {
        fs.solveEach(&rhs, &want, adjoint);
        for (0..N) |k| B.complexSolve(built.tab, built.idx.ptr, lower.ptr, upper.ptr, &diag, &rhs_plane, &work, &got, N, k, adjoint);
        for (0..N) |k| for (0..nn) |i|
            try testing.expectEqual(@as(u64, @bitCast(want[k * nn + i])), @as(u64, @bitCast(got[i * N + k])));
    }
}

test "resident held recovery replays the selected tape without another pivot generation" {
    const gpa = testing.allocator;
    const n: u32 = 20;
    const nn = 2 * n;
    var ring: Ring = .init(n, 1e-3);
    for (0..n) |j| for (ring.col_ptr[j]..ring.col_ptr[j + 1]) |p| {
        if (ring.row_idx[p] == j) ring.g[p] = 3;
    };
    const nz = ring.col_ptr[n];
    const omegas = [_]f64{ 1, 3, 9 };
    var oracle = try FreqSolver.fromPlanes(gpa, n, ring.col_ptr[0 .. n + 1], ring.row_idx[0..nz], ring.g[0..nz], ring.c[0..nz]);
    defer oracle.deinit();
    var resumed = try FreqSolver.fromPlanes(gpa, n, ring.col_ptr[0 .. n + 1], ring.row_idx[0..nz], ring.g[0..nz], ring.c[0..nz]);
    defer resumed.deinit();
    try oracle.factorEach(&omegas);
    try testing.expect((try resumed.beginHeldTape(&omegas, omegas.len / 2)) != null);
    const generation = resumed.strategy.sp.slv.gen;
    try testing.expectEqual(@as(usize, 0), try resumed.replayCurrentHeld(&omegas));
    try testing.expectEqual(generation, resumed.strategy.sp.slv.gen);
    // An earlier point in a failed device batch may have finished its
    // policy already. Materializing its selected tape must also be free
    // of additional full factors.
    resumed.completeHeldPolicy(omegas.len, false);
    try resumed.ensureHeldOnHost(&omegas);
    try testing.expectEqual(generation, resumed.strategy.sp.slv.gen);
    try testing.expectEqual(oracle.strategy.sp.slv.gen, generation);
    var rhs: [omegas.len * nn]f64 = undefined;
    for (&rhs, 0..) |*v, i| v.* = @as(f64, @floatFromInt(i % 11)) - 5;
    var want: [rhs.len]f64 = undefined;
    var got: [rhs.len]f64 = undefined;
    for ([_]bool{ false, true }) |adjoint| {
        oracle.solveEach(&rhs, &want, adjoint);
        resumed.solveEach(&rhs, &got, adjoint);
        try testing.expectEqualSlices(u64, @ptrCast(&want), @ptrCast(&got));
    }
    // New planes invalidate readiness and resume the ordinary policy.
    resumed.setPlanes(ring.g[0..nz], ring.c[0..nz]);
    try resumed.ensureHeldOnHost(&omegas);
    try testing.expectEqual(generation + 1, resumed.strategy.sp.slv.gen);
}

test "failed held recovery cannot silently restart the candidate policy" {
    const n: u32 = 20;
    var ring: Ring = .init(n, 1e-3);
    for (0..n) |j| for (ring.col_ptr[j]..ring.col_ptr[j + 1]) |p| {
        if (ring.row_idx[p] == j) ring.g[p] = 3;
    };
    const nz = ring.col_ptr[n];
    const omegas = [_]f64{ 1, 3, 9 };
    var failing = testing.FailingAllocator.init(testing.allocator, .{});
    var fs = try FreqSolver.fromPlanes(failing.allocator(), n, ring.col_ptr[0 .. n + 1], ring.row_idx[0..nz], ring.g[0..nz], ring.c[0..nz]);
    defer fs.deinit();
    try testing.expect((try fs.beginHeldTape(&omegas, 1)) != null);
    const generation = fs.strategy.sp.slv.gen;
    failing.fail_index = failing.alloc_index;
    try testing.expectError(error.OutOfMemory, fs.replayCurrentHeld(&omegas));
    failing.fail_index = std.math.maxInt(usize);
    try testing.expectError(error.OutOfMemory, fs.ensureHeldOnHost(&omegas));
    try testing.expectEqual(generation, fs.strategy.sp.slv.gen);

    // Fail inside the host candidate's first full factor. This precedes
    // any device launch and must still preserve the original point's
    // allocation failure without a later successful retry.
    var candidate_alloc = testing.FailingAllocator.init(testing.allocator, .{});
    var candidate = try FreqSolver.fromPlanes(candidate_alloc.allocator(), n, ring.col_ptr[0 .. n + 1], ring.row_idx[0..nz], ring.g[0..nz], ring.c[0..nz]);
    defer candidate.deinit();
    try candidate.held_id.ensureTotalCapacity(candidate_alloc.allocator(), omegas.len);
    candidate_alloc.fail_index = candidate_alloc.alloc_index;
    try testing.expectError(error.OutOfMemory, candidate.beginHeldTape(&omegas, 1));
    const failed_generation = candidate.strategy.sp.slv.gen;
    try testing.expect(!candidate.strategy.sp.slv.factored);
    candidate_alloc.fail_index = std.math.maxInt(usize);
    try testing.expectError(error.OutOfMemory, candidate.ensureHeldOnHost(&omegas));
    try testing.expectEqual(failed_generation, candidate.strategy.sp.slv.gen);
}
