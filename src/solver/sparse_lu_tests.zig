//! Tests of `SparseLu` and the fixtures the solver's LU tests share: a
//! random diagonally heavy system with its scaled residual, a pattern whose
//! finite values overflow in U, and two bitwise expectations.
//! Test code only. In: nothing. Out: test verdicts. Cites nothing.
//!
//! Contents:
//! - `pub const TestSystem = struct`
//!   - `pub fn init(gpa: Allocator, r: std.Random, n: u32, density: f64) !TestSystem`
//!   - `pub fn deinit(self: TestSystem, gpa: Allocator) void`
//!   - `pub fn residual(self: TestSystem, vals: []const f64, x: []const f64, b: []const f64, comptime transpose: bool) f64`
//! - `pub const overflow_case = struct`
//!   - `pub const col_ptr = [_]u32{ 0, 2, 3, 6 }`
//!   - `pub const row_idx = [_]u32{ 0, 1, 1, 0, 1, 2 }`
//!   - `pub const q = [_]u32{ 0, 1, 2 }`
//!   - `pub const benign_vals = [_]f64{ 1, 1, 1, 1, 1, 1 }`
//!   - `pub const overflow_vals = [_]f64{ 1, 1, 1, 1.5e308, -1.5e308, 1 }`
//! - `pub fn expectAllZero(w: []const f64) !void`
//! - `pub fn expectBitwise(a: []const f64, b: []const f64) !void`

const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const testing = std.testing;
const SparseLu = @import("sparse_lu.zig").SparseLu;
const refactorColumns = @import("lu_replay.zig").refactorColumns;

/// Test-only random system: an n x n CSC pattern (n <= 64) with a full
/// structural diagonal, as the pattern merge guarantees, and off-diagonals
/// at `density`. Values lie in [-1, 1] with the diagonal pushed past its
/// column's off-diagonal sum, except that a column with another entry gets
/// a zero diagonal (an MNA branch row) 15% of the time. No unknown is void.
pub const TestSystem = struct {
    col_ptr: []u32,
    row_idx: []u32,
    vals: []f64,

    /// Caller owns the result; free with `deinit`. Asserts n <= 64.
    pub fn init(gpa: Allocator, r: std.Random, n: u32, density: f64) !TestSystem {
        assert(n <= 64);
        var mask: [64]u64 = @splat(0);
        var nnz: u32 = 0;
        for (0..n) |j| {
            mask[j] = @as(u64, 1) << @intCast(j);
            for (0..n) |i| {
                if (i != j and r.float(f64) < density) mask[j] |= @as(u64, 1) << @intCast(i);
            }
            nnz += @popCount(mask[j]);
        }
        const col_ptr = try gpa.alloc(u32, n + 1);
        errdefer gpa.free(col_ptr);
        const row_idx = try gpa.alloc(u32, nnz);
        errdefer gpa.free(row_idx);
        const vals = try gpa.alloc(f64, nnz);
        var p: u32 = 0;
        col_ptr[0] = 0;
        for (0..n) |j| {
            var sum: f64 = 0;
            var diag: u32 = 0;
            for (0..n) |i| {
                if ((mask[j] >> @intCast(i)) & 1 == 0) continue;
                row_idx[p] = @intCast(i);
                vals[p] = 2 * r.float(f64) - 1;
                if (i == j) diag = p else sum += @abs(vals[p]);
                p += 1;
            }
            const d = vals[diag];
            vals[diag] = if (sum > 0 and r.float(f64) < 0.15) 0 else d + std.math.copysign(sum, d);
            col_ptr[j + 1] = p;
        }
        return .{ .col_ptr = col_ptr, .row_idx = row_idx, .vals = vals };
    }

    /// Frees the three arrays.
    pub fn deinit(self: TestSystem, gpa: Allocator) void {
        gpa.free(self.col_ptr);
        gpa.free(self.row_idx);
        gpa.free(self.vals);
    }

    /// LAPACK's scaled residual ||A x - b|| / (||A|| ||x|| n eps), max norms,
    /// with n * max|a_ij| bounding ||A||; `transpose` checks A^T x = b.
    pub fn residual(self: TestSystem, vals: []const f64, x: []const f64, b: []const f64, comptime transpose: bool) f64 {
        const n = self.col_ptr.len - 1;
        var r: [64]f64 = undefined;
        @memcpy(r[0..n], b);
        var amax: f64 = 0;
        for (0..n) |j| for (self.col_ptr[j]..self.col_ptr[j + 1]) |p| {
            const i = self.row_idx[p];
            if (transpose) r[j] -= vals[p] * x[i] else r[i] -= vals[p] * x[j];
            amax = @max(amax, @abs(vals[p]));
        };
        var rmax: f64 = 0;
        var xmax: f64 = 0;
        for (r[0..n], x) |ri, xi| {
            rmax = @max(rmax, @abs(ri));
            xmax = @max(xmax, @abs(xi));
        }
        const nf: f64 = @floatFromInt(n);
        return rmax / (nf * amax * xmax * nf * std.math.floatEps(f64));
    }
};

/// U[1,2] = A[1,2] - L[1,0] U[0,2] = -1.5e308 - 1.5e308 overflows, and no
/// L entry carries it to a pivot: L[:,1] is empty. `overflow_vals` are
/// finite; `benign_vals` give the same pattern and pivots.
pub const overflow_case = struct {
    pub const col_ptr = [_]u32{ 0, 2, 3, 6 };
    pub const row_idx = [_]u32{ 0, 1, 1, 0, 1, 2 };
    pub const q = [_]u32{ 0, 1, 2 };
    pub const benign_vals = [_]f64{ 1, 1, 1, 1, 1, 1 };
    pub const overflow_vals = [_]f64{ 1, 1, 1, 1.5e308, -1.5e308, 1 };
};

/// Fails unless every entry is zero (either sign).
pub fn expectAllZero(w: []const f64) !void {
    for (w) |v| try testing.expect(v == 0);
}

/// Fails unless `a` and `b` hold the same bits.
pub fn expectBitwise(a: []const f64, b: []const f64) !void {
    try testing.expectEqualSlices(u64, @ptrCast(a), @ptrCast(b));
}

// ---- private ----

/// One `init`, a full factor, a capped re-pivot that overflows its cap and
/// restarts on the old pivots, a replay and a solve: every allocating path
/// of the factor. Any error must hand `w` back all-zero. Asserts n > 3.
fn factorLifecycle(gpa: Allocator, sys: TestSystem, q: []const u32) !void {
    const n: u32 = @intCast(q.len);
    assert(n > 3);
    var lu = try SparseLu.init(gpa, n, sys.col_ptr, q);
    defer lu.deinit(gpa);
    errdefer expectAllZero(lu.w) catch @panic("w not zero after an error");
    try lu.factor(gpa, sys.col_ptr, sys.row_idx, sys.vals, 1e-3);
    lu.fill_cap = 0.5;
    lu.keep_min = 1e-12;
    try lu.factor(gpa, sys.col_ptr, sys.row_idx, sys.vals, 1e-3);
    try lu.refactor(sys.col_ptr, sys.vals, 1e-12);
    // b_3 = 0: the void unknown's equation is 0 = b_3.
    var b: [64]f64 = @splat(1);
    b[3] = 0;
    var x: [64]f64 = undefined;
    lu.solve(b[0..n], x[0..n]);
    try testing.expect(sys.residual(sys.vals, x[0..n], b[0..n], false) <= 1e6);
}

test {
    _ = @import("lu_runs.zig");
    _ = @import("lu_reorder.zig");
    _ = @import("lu_reorder_tests.zig");
    _ = @import("lu_runs_census.zig");
}

test "factor, refactor and both solves leave a small scaled residual on random systems" {
    // A wrong factor scores ~1/(n eps), 1e13 and up; threshold pivoting at
    // 1e-3 can grow entries, so the bar is far above LAPACK's 30.
    const thresh = 1e6;
    const gpa = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x5ba75e);
    const r = prng.random();
    const trials = 256;
    var solved: u32 = 0;
    for (0..trials) |t| {
        // Every order 1..64 once, then random ones; dense enough past 32
        // that L columns reach `panel_min_rows` and panels open.
        const n: u32 = if (t < 64) @intCast(t + 1) else r.intRangeAtMost(u32, 1, 64);
        const density = r.float(f64) * @as(f64, if (n > 32) 0.6 else 0.3);
        const sys = try TestSystem.init(gpa, r, n, density);
        defer sys.deinit(gpa);
        const q = try gpa.alloc(u32, n);
        defer gpa.free(q);
        for (q, 0..) |*c, i| c.* = @intCast(i);
        r.shuffle(u32, q);
        var lu = try SparseLu.init(gpa, n, sys.col_ptr, q);
        defer lu.deinit(gpa);
        lu.factor(gpa, sys.col_ptr, sys.row_idx, sys.vals, 1e-3) catch |err| {
            try testing.expectEqual(error.SingularMatrix, err);
            try expectAllZero(lu.w);
            continue;
        };
        try expectAllZero(lu.w);
        solved += 1;

        const b = try gpa.alloc(f64, 3 * @as(usize, n));
        defer gpa.free(b);
        const rhs = b[0..n];
        const x = b[n .. 2 * n];
        const x2 = b[2 * n ..];
        for (rhs) |*v| v.* = 2 * r.float(f64) - 1;
        inline for (.{ false, true }) |transpose| {
            if (transpose) lu.solveT(rhs, x) else lu.solve(rhs, x);
            try testing.expect(sys.residual(sys.vals, x, rhs, transpose) <= thresh);
            // In place (b aliases x), bitwise.
            @memcpy(x2, rhs);
            if (transpose) lu.solveT(x2, x2) else lu.solve(x2, x2);
            try expectBitwise(x, x2);
        }

        // The full factor (panels included) is bitwise a column replay of
        // the same values.
        const f_l = try gpa.dupe(f64, lu.lx.items);
        defer gpa.free(f_l);
        const f_u = try gpa.dupe(f64, lu.ux.items);
        defer gpa.free(f_u);
        const f_d = try gpa.dupe(f64, lu.udiag);
        defer gpa.free(f_d);
        try refactorColumns(&lu, sys.col_ptr, sys.vals, 1e-12);
        try expectBitwise(f_l, lu.lx.items);
        try expectBitwise(f_u, lu.ux.items);
        try expectBitwise(f_d, lu.udiag);

        // New values on the frozen pivots: `refactor` (the tape on small
        // factors) is bitwise the column replay, failures included.
        const pert = try gpa.alloc(f64, sys.vals.len);
        defer gpa.free(pert);
        for (pert, sys.vals) |*o, v| o.* = v * (0.9 + 0.2 * r.float(f64));
        const ok = if (lu.refactor(sys.col_ptr, pert, 1e-12)) |_| true else |_| false;
        try expectAllZero(lu.w);
        if (ok) lu.solve(rhs, x);
        const ok2 = if (refactorColumns(&lu, sys.col_ptr, pert, 1e-12)) |_| true else |_| false;
        try expectAllZero(lu.w);
        try testing.expectEqual(ok, ok2);
        if (!ok) continue;
        lu.solve(rhs, x2);
        try expectBitwise(x, x2);
        try testing.expect(sys.residual(pert, x, rhs, false) <= thresh);
        lu.solveT(rhs, x);
        try testing.expect(sys.residual(pert, x, rhs, true) <= thresh);
    }
    try testing.expect(solved >= trials / 2);
}

test "a failed replay after a void column with a NaN multiplier leaves w zero" {
    // Unknown 1 is void (zero-valued column and row), and its U entry
    // reaches L[:,0], whose row 3 lies below it. Step 2 then fails, so
    // nothing after the void column would clear row 3.
    const gpa = testing.allocator;
    const col_ptr = [_]u32{ 0, 2, 4, 5, 6 };
    const row_idx = [_]u32{ 0, 3, 0, 1, 2, 3 };
    const vals = [_]f64{ 1, 0.5, 0, 0, 1, 1 };
    const q = [_]u32{ 0, 1, 2, 3 };
    var lu = try SparseLu.init(gpa, 4, &col_ptr, &q);
    defer lu.deinit(gpa);
    try lu.factor(gpa, &col_ptr, &row_idx, &vals, 1e-3);
    try testing.expect(lu.void_col[1]);
    const bad = [_]f64{ 1, std.math.nan(f64), 0, 0, 0, 1 };
    try testing.expectError(error.SingularMatrix, refactorColumns(&lu, &col_ptr, &bad, 1e-12));
    try expectAllZero(lu.w);
    try testing.expectError(error.SingularMatrix, lu.refactor(&col_ptr, &bad, 1e-12));
    try expectAllZero(lu.w);
}

test "a factor whose finite values overflow in U off the pivot fails" {
    const gpa = testing.allocator;
    const c = overflow_case;
    var lu = try SparseLu.init(gpa, 3, &c.col_ptr, &c.q);
    defer lu.deinit(gpa);
    try testing.expectError(error.SingularMatrix, lu.factor(gpa, &c.col_ptr, &c.row_idx, &c.overflow_vals, 1e-3));
    try expectAllZero(lu.w);
}

test "a replay whose finite values overflow in U off the pivot fails, tape and columns" {
    const gpa = testing.allocator;
    const c = overflow_case;
    var lu = try SparseLu.init(gpa, 3, &c.col_ptr, &c.q);
    defer lu.deinit(gpa);
    try lu.factor(gpa, &c.col_ptr, &c.row_idx, &c.benign_vals, 1e-3);
    try testing.expect(lu.tv.items.len != 0);
    try testing.expectError(error.SingularMatrix, refactorColumns(&lu, &c.col_ptr, &c.overflow_vals, 1e-12));
    try expectAllZero(lu.w);
    try testing.expectError(error.SingularMatrix, lu.refactor(&c.col_ptr, &c.overflow_vals, 1e-12));
    // The growth monitor off: the store flag alone must catch it.
    try testing.expectError(error.SingularMatrix, refactorColumns(&lu, &c.col_ptr, &c.overflow_vals, 0));
    try testing.expectError(error.SingularMatrix, lu.refactor(&c.col_ptr, &c.overflow_vals, 0));
    try lu.refactor(&c.col_ptr, &c.benign_vals, 1e-12);
}

test "a dense block factors through the supernodal walk and solves" {
    const gpa = testing.allocator;
    // Dense and diagonally dominant: every L column nests in the one
    // before, so panels hold nearly all of L and the walk takes their
    // runs whole (`sn_dfs`), the mesh case.
    const n = 96;
    var col_ptr: [n + 1]u32 = undefined;
    var row_idx: [n * n]u32 = undefined;
    var vals: [n * n]f64 = undefined;
    for (0..n) |j| {
        col_ptr[j] = @intCast(j * n);
        for (0..n) |i| {
            row_idx[j * n + i] = @intCast(i);
            vals[j * n + i] = if (i == j) 2 * n else 1 / @as(f64, @floatFromInt(1 + i + 2 * j));
        }
    }
    col_ptr[n] = n * n;
    var q: [n]u32 = undefined;
    for (&q, 0..) |*c, i| c.* = @intCast(n - 1 - i);
    var lu = try SparseLu.init(gpa, n, &col_ptr, &q);
    defer lu.deinit(gpa);
    try lu.factor(gpa, &col_ptr, &row_idx, &vals, 1e-3);
    try testing.expect(lu.sn_dfs);
    try expectAllZero(lu.w);
    // b = A * 1, so x is all ones; then again through the replay.
    var b: [n]f64 = @splat(0);
    for (0..n) |j| for (col_ptr[j]..col_ptr[j + 1]) |p| {
        b[row_idx[p]] += vals[p];
    };
    var x: [n]f64 = undefined;
    for (0..2) |pass| {
        if (pass == 1) try lu.refactor(&col_ptr, &vals, 1e-12);
        lu.solve(&b, &x);
        for (x) |xi| try testing.expectApproxEqAbs(@as(f64, 1), xi, 1e-12);
    }
}

test "a first factor past fill_cap * diag_fill retries on the diagonal, and fails past it there too" {
    const gpa = testing.allocator;
    // An arrow pointing at the last row and column, with a tiny first
    // pivot: threshold pivoting takes row 5 at step 0 and fills, the
    // diagonal does not (L and U hold the arrow's 5 + 5 entries).
    const n = 6;
    var col_ptr: [n + 1]u32 = undefined;
    var row_idx: [3 * n]u32 = undefined;
    var vals: [3 * n]f64 = undefined;
    var nnz: u32 = 0;
    for (0..n) |j| {
        col_ptr[j] = nnz;
        for (0..n) |i| {
            if (!(i == j or i == n - 1 or j == n - 1)) continue;
            row_idx[nnz] = @intCast(i);
            vals[nnz] = if (i == j) (if (i == 0) 1e-6 else 4) else 1;
            nnz += 1;
        }
    }
    col_ptr[n] = nnz;
    var q: [n]u32 = undefined;
    for (&q, 0..) |*c, i| c.* = @intCast(i);
    for ([_]u64{ 10, 9 }) |diag_fill| {
        var lu = try SparseLu.init(gpa, n, col_ptr[0 .. n + 1], &q);
        defer lu.deinit(gpa);
        lu.fill_cap = 1;
        lu.keep_min = 1e-12;
        lu.diag_fill = diag_fill;
        const got = lu.factor(gpa, col_ptr[0 .. n + 1], row_idx[0..nnz], vals[0..nnz], 0.5);
        try expectAllZero(lu.w);
        if (diag_fill == 9) {
            try testing.expectError(error.SingularMatrix, got);
            continue;
        }
        try got;
        for (lu.pinv, 0..) |step, r| try testing.expectEqual(@as(u32, @intCast(r)), step);
        try testing.expectEqual(@as(usize, 10), lu.li.items.len + lu.ui.items.len);
    }
}

test "the empty and 1x1 systems factor, replay and solve" {
    const gpa = testing.allocator;
    var empty = try SparseLu.init(gpa, 0, &.{0}, &.{});
    defer empty.deinit(gpa);
    try empty.factor(gpa, &.{0}, &.{}, &.{}, 1e-3);
    try empty.refactor(&.{0}, &.{}, 1e-12);
    empty.solve(&.{}, &.{});
    empty.solveT(&.{}, &.{});

    var one = try SparseLu.init(gpa, 1, &.{ 0, 1 }, &.{0});
    defer one.deinit(gpa);
    try one.factor(gpa, &.{ 0, 1 }, &.{0}, &.{4}, 1e-3);
    var x: [1]f64 = undefined;
    one.solve(&.{2}, &x);
    try testing.expectEqual(@as(f64, 0.5), x[0]);
    try testing.expectError(error.SingularMatrix, one.refactor(&.{ 0, 1 }, &.{std.math.inf(f64)}, 1e-12));
    try testing.expectError(error.SingularMatrix, one.factor(gpa, &.{ 0, 1 }, &.{0}, &.{std.math.nan(f64)}, 1e-3));
    try expectAllZero(one.w);
}

test "solutions scale exactly with A and b by powers of two, factor and replay" {
    // Every pivot test is homogeneous and every product or quotient of
    // binary-scaled operands rounds identically, so x(2^-20 A, 2^7 b) is
    // 2^27 x(A, b) bitwise: the same pivots, the same roundings.
    const gpa = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x2b17);
    const r = prng.random();
    const sa = std.math.ldexp(@as(f64, 1), -20);
    const sb = std.math.ldexp(@as(f64, 1), 7);
    const sx = std.math.ldexp(@as(f64, 1), 27);
    var checked: u32 = 0;
    for (0..64) |t| {
        const n: u32 = @intCast(1 + t % 48);
        const sys = try TestSystem.init(gpa, r, n, if (n > 32) 0.5 else 0.25);
        defer sys.deinit(gpa);
        const q = try gpa.alloc(u32, n);
        defer gpa.free(q);
        for (q, 0..) |*c, i| c.* = @intCast(i);
        r.shuffle(u32, q);
        const scaled = try gpa.alloc(f64, sys.vals.len);
        defer gpa.free(scaled);
        for (scaled, sys.vals) |*o, v| o.* = v * sa;
        const buf = try gpa.alloc(f64, 4 * @as(usize, n));
        defer gpa.free(buf);
        const b = buf[0..n];
        const b2 = buf[n .. 2 * n];
        const x = buf[2 * n .. 3 * n];
        const x2 = buf[3 * n ..];
        for (b, b2) |*v, *v2| {
            v.* = 2 * r.float(f64) - 1;
            v2.* = v.* * sb;
        }

        var lu = try SparseLu.init(gpa, n, sys.col_ptr, q);
        defer lu.deinit(gpa);
        var lu2 = try SparseLu.init(gpa, n, sys.col_ptr, q);
        defer lu2.deinit(gpa);
        const ok = if (lu.factor(gpa, sys.col_ptr, sys.row_idx, sys.vals, 1e-3)) |_| true else |_| false;
        const ok2 = if (lu2.factor(gpa, sys.col_ptr, sys.row_idx, scaled, 1e-3)) |_| true else |_| false;
        try testing.expectEqual(ok, ok2);
        if (!ok) continue;
        try testing.expectEqualSlices(u32, lu.pinv, lu2.pinv);
        inline for (.{ false, true }) |transpose| {
            if (transpose) lu.solveT(b, x) else lu.solve(b, x);
            if (transpose) lu2.solveT(b2, x2) else lu2.solve(b2, x2);
            for (x) |*v| v.* *= sx;
            try expectBitwise(x, x2);
        }
        // The replay of the same values keeps the relation.
        try lu2.refactor(sys.col_ptr, scaled, 1e-12);
        try lu.refactor(sys.col_ptr, sys.vals, 1e-12);
        lu.solve(b, x);
        lu2.solve(b2, x2);
        for (x) |*v| v.* *= sx;
        try expectBitwise(x, x2);
        checked += 1;
    }
    try testing.expect(checked >= 32);
}

test "factor, a capped re-pivot and a replay release storage and leave w zero on every allocation failure" {
    const gpa = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0xa110c);
    const r = prng.random();
    // A small factor (the replay tape) with a void unknown, and a dense
    // one (panels, L and U past their initial capacity).
    for ([_]struct { n: u32, density: f64 }{ .{ .n = 9, .density = 0.3 }, .{ .n = 40, .density = 0.7 } }) |c| {
        const sys = try TestSystem.init(gpa, r, c.n, c.density);
        defer sys.deinit(gpa);
        if (c.n < 32) {
            // Unknown 3: every entry of its row and column becomes zero.
            for (0..c.n) |j| for (sys.col_ptr[j]..sys.col_ptr[j + 1]) |p| {
                if (j == 3 or sys.row_idx[p] == 3) sys.vals[p] = 0;
            };
        }
        var q: [64]u32 = undefined;
        for (q[0..c.n], 0..) |*v, i| v.* = @intCast(i);
        // The case must succeed without injected failures.
        try factorLifecycle(gpa, sys, q[0..c.n]);
        try testing.checkAllAllocationFailures(@import("core").testing.fixed_growth, factorLifecycle, .{ sys, q[0..c.n] });
    }
}
