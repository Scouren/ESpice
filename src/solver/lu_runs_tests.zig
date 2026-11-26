//! Tests of lever C1's run tables (`lu_runs.zig`): the panel replay against the column loop, bitwise.
//! Test code only. In: nothing. Out: test verdicts. Cites nothing.
//!
//! Contents: tests only.

const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const testing = std.testing;
const SparseLu = @import("sparse_lu.zig").SparseLu;
const lu_runs = @import("lu_runs.zig");
const Share = lu_runs.Share;
const chainHeads = lu_runs.chainHeads;
const share = lu_runs.share;
const expectAllZero = @import("sparse_lu_tests.zig").expectAllZero;
const expectBitwise = @import("sparse_lu_tests.zig").expectBitwise;

// ---- private ----

/// Factors `vals` on two LUs, `off` (the column loop, the oracle) and
/// `on` (`runs_on`), then refactors `rounds` perturbations of it on both
/// and compares L, U, pivots and a solve bitwise. Round 2 grows an L entry
/// 1e20 past its pivot, so both refactors fail; both then full-factor (the
/// fallback) and the rounds go on. Returns whether `on` had runs.
fn checkPair(gpa: Allocator, rnd: std.Random, n: u32, col_ptr: []const u32, row_idx: []const u32, vals: []const f64, q: []const u32) !bool {
    assert(q.len == n);
    assert(col_ptr.len == @as(usize, n) + 1);
    var off = try SparseLu.init(gpa, n, col_ptr, q);
    defer off.deinit(gpa);
    var on = try SparseLu.init(gpa, n, col_ptr, q);
    defer on.deinit(gpa);
    on.runs_on = true;
    try off.factor(gpa, col_ptr, row_idx, vals, 1e-3);
    try on.factor(gpa, col_ptr, row_idx, vals, 1e-3);
    // Admitted regardless of `admit_share`: the panel replay is the code
    // under test, whatever the runs' share.
    on.runs.admitted = on.runs.run_ptr.items.len != 0;
    try testing.expect(off.tv.items.len == 0);
    try testing.expectEqualSlices(u32, off.pinv, on.pinv);
    const had_runs = on.runs.run_ptr.items.len != 0;
    // Tables are built per factor; a refactor allocates nothing (it takes
    // no allocator) and must not move them.
    const pv_ptr = on.runs.pv.items.ptr;
    const pert = try gpa.alloc(f64, vals.len);
    defer gpa.free(pert);
    const buf = try gpa.alloc(f64, 3 * @as(usize, n));
    defer gpa.free(buf);
    const b = buf[0..n];
    const xa = buf[n .. 2 * n];
    const xb = buf[2 * n ..];
    for (b) |*v| v.* = 2 * rnd.float(f64) - 1;
    for (0..5) |round| {
        for (pert, vals) |*o, v| o.* = v * (0.9 + 0.2 * rnd.float(f64));
        if (round == 2) {
            // The first column with an entry below its pivot.
            var hit = false;
            for (0..n) |k| {
                for (col_ptr[q[k]]..col_ptr[q[k] + 1]) |p| {
                    if (!hit and off.prow[p] > k) {
                        pert[p] *= 1e20;
                        hit = true;
                    }
                }
            }
        }
        const ra = off.refactor(col_ptr, pert, 1e-12);
        const rb = on.refactor(col_ptr, pert, 1e-12);
        try expectAllZero(off.w);
        try expectAllZero(on.w);
        if (ra) |_| {
            try rb;
        } else |e| {
            try testing.expectError(e, rb);
            try off.factor(gpa, col_ptr, row_idx, pert, 1e-3);
            try on.factor(gpa, col_ptr, row_idx, pert, 1e-3);
            on.runs.admitted = on.runs.run_ptr.items.len != 0;
            try testing.expectEqualSlices(u32, off.pinv, on.pinv);
            continue;
        }
        if (round < 2) try testing.expect(on.runs.pv.items.ptr == pv_ptr);
        try expectBitwise(off.lx.items, on.lx.items);
        try expectBitwise(off.ux.items, on.ux.items);
        try expectBitwise(off.udiag, on.udiag);
        try testing.expectEqual(off.replay_mult, on.replay_mult);
        off.solve(b, xa);
        on.solve(b, xb);
        try expectBitwise(xa, xb);
    }
    return had_runs;
}

test "C1 panels: the panel replay is bitwise the column loop, with and without supernodes, failures included" {
    // Oracle: `refactorColumns` (lever off), compared bitwise on L, U,
    // the pivots and a solve.
    const gpa = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0xc1);
    const rnd = prng.random();

    // A dense diagonally dominant 64-block over 32 border rows whose
    // columns hold only their diagonal: one supernode, steps 0..63, with
    // the border as its common rows, so every U list of the block is one
    // run and both the triangular part and `panelRows` run.
    {
        const n = 96;
        const nb = 64;
        var col_ptr: [n + 1]u32 = undefined;
        var row_idx: [n * n]u32 = undefined;
        var vals: [n * n]f64 = undefined;
        var nnz: u32 = 0;
        for (0..n) |j| {
            col_ptr[j] = nnz;
            for (0..n) |i| {
                if (j >= nb and i != j) continue;
                row_idx[nnz] = @intCast(i);
                vals[nnz] = if (i == j) 2 * n else 1 / @as(f64, @floatFromInt(1 + i + 2 * j)) - 0.01;
                nnz += 1;
            }
        }
        col_ptr[n] = nnz;
        var q: [n]u32 = undefined;
        for (&q, 0..) |*c, i| c.* = @intCast(i);
        try testing.expect(try checkPair(gpa, rnd, n, &col_ptr, row_idx[0..nnz], vals[0..nnz], &q));
    }

    // A tridiagonal chain past the tape: every L column is one entry, so
    // no two steps join and the tables stay empty.
    {
        const n = 4096;
        const col_ptr = try gpa.alloc(u32, n + 1);
        defer gpa.free(col_ptr);
        const row_idx = try gpa.alloc(u32, 3 * n);
        defer gpa.free(row_idx);
        const vals = try gpa.alloc(f64, 3 * n);
        defer gpa.free(vals);
        var nnz: u32 = 0;
        for (0..n) |j| {
            col_ptr[j] = nnz;
            for ([_]i64{ -1, 0, 1 }) |d| {
                const i = @as(i64, @intCast(j)) + d;
                if (i < 0 or i >= n) continue;
                row_idx[nnz] = @intCast(i);
                vals[nnz] = if (d == 0) 4 else rnd.float(f64) - 0.5;
                nnz += 1;
            }
        }
        col_ptr[n] = nnz;
        const q = try gpa.alloc(u32, n);
        defer gpa.free(q);
        for (q, 0..) |*c, i| c.* = @intCast(i);
        try testing.expect(!try checkPair(gpa, rnd, n, col_ptr, row_idx[0..nnz], vals[0..nnz], q));
    }

    // Random dense-ish systems with shuffled orders: supernodes where the
    // fill closes, runs broken by the topological order elsewhere.
    for (0..16) |_| {
        const n: u32 = rnd.intRangeAtMost(u32, 48, 64);
        const sys = try SparseLu.test_access.TestSystem.init(gpa, rnd, n, 0.3 + 0.4 * rnd.float(f64));
        defer sys.deinit(gpa);
        const q = try gpa.alloc(u32, n);
        defer gpa.free(q);
        for (q, 0..) |*c, i| c.* = @intCast(i);
        rnd.shuffle(u32, q);
        // A singular draw fails both factors alike; nothing to compare.
        var probe = try SparseLu.init(gpa, n, sys.col_ptr, q);
        defer probe.deinit(gpa);
        probe.factor(gpa, sys.col_ptr, sys.row_idx, sys.vals, 1e-3) catch continue;
        if (probe.tv.items.len != 0) continue;
        _ = try checkPair(gpa, rnd, n, sys.col_ptr, sys.row_idx, sys.vals, q);
    }
}

test "C1 admission: a factor mostly outside runs keeps the column loop, a dense block takes the panels" {
    // Oracle: hand counts. A dense 24-block on diagonal pivots is one
    // chain; column k of it lists steps 0..k-1 (one run of length k),
    // whose L columns hold 23 - i rows: column k has
    // sum_{i<k} (23 - i) pairs, 4324 for k = 1..23, 4190 of them in the
    // runs of k >= 4 (all but 23 + 45 + 66). Past the 2048-flop tape, so
    // the tables are built. A tridiagonal band of 5000 before it
    // (uncoupled) joins no chain and adds 4999 single pairs: 4190 / 9323
    // is under `admit_share`, 4190 / 4324 over it.
    const gpa = testing.allocator;
    const d = 24;
    for ([_]u32{ 0, 5000 }) |m| {
        const n = m + d;
        const col_ptr = try gpa.alloc(u32, n + 1);
        defer gpa.free(col_ptr);
        const row_idx = try gpa.alloc(u32, 3 * m + d * d);
        defer gpa.free(row_idx);
        const vals = try gpa.alloc(f64, 3 * m + d * d);
        defer gpa.free(vals);
        var nnz: u32 = 0;
        for (0..n) |j| {
            col_ptr[j] = nnz;
            const lo = if (j < m) j -| 1 else m;
            const hi = if (j < m) @min(j + 2, m) else n;
            for (lo..hi) |i| {
                row_idx[nnz] = @intCast(i);
                vals[nnz] = if (i == j) 20 else 1;
                nnz += 1;
            }
        }
        col_ptr[n] = nnz;
        const q = try gpa.alloc(u32, n);
        defer gpa.free(q);
        for (q, 0..) |*c, i| c.* = @intCast(i);
        var lu = try SparseLu.init(gpa, n, col_ptr, q);
        defer lu.deinit(gpa);
        lu.runs_on = true;
        try lu.factor(gpa, col_ptr, row_idx[0..nnz], vals[0..nnz], 1e-3);
        try testing.expect(lu.tv.items.len == 0);
        const sn = try gpa.alloc(u32, 2 * @as(usize, n));
        defer gpa.free(sn);
        chainHeads(&lu, sn[n..], sn[0..n]);
        const got = share(&lu, sn[0..n]);
        try testing.expectEqual(Share{ .runs = 4190, .all = 4324 + @as(u64, m -| 1) }, got);
        // The tables exist either way; only the host replay is declined.
        try testing.expect(lu.runs.run_ptr.items.len != 0);
        try testing.expectEqual(m == 0, lu.runs.admitted);
    }
}

test "C1 panels: build releases storage on every allocation failure" {
    const gpa = testing.allocator;
    const n = 48;
    var col_ptr: [n + 1]u32 = undefined;
    var row_idx: [n * n]u32 = undefined;
    var vals: [n * n]f64 = undefined;
    for (0..n) |j| {
        col_ptr[j] = @intCast(j * n);
        for (0..n) |i| {
            row_idx[j * n + i] = @intCast(i);
            vals[j * n + i] = if (i == j) 2 * n else 1 / @as(f64, @floatFromInt(1 + i + j));
        }
    }
    col_ptr[n] = n * n;
    var q: [n]u32 = undefined;
    for (&q, 0..) |*c, i| c.* = @intCast(i);
    const life = struct {
        fn f(a: Allocator, cp: []const u32, ri: []const u32, v: []const f64, qq: []const u32) !void {
            var lu = try SparseLu.init(a, n, cp, qq);
            defer lu.deinit(a);
            lu.runs_on = true;
            try lu.factor(a, cp, ri, v, 1e-3);
            try lu.refactor(cp, v, 1e-12);
        }
    }.f;
    try life(gpa, &col_ptr, &row_idx, &vals, &q);
    try testing.checkAllAllocationFailures(@import("core").testing.fixed_growth, life, .{ @as([]const u32, &col_ptr), @as([]const u32, &row_idx), @as([]const f64, &vals), @as([]const u32, &q) });
}
