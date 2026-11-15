//! Regression tests of the void-unknown path of the full factor: an unknown
//! whose row and column hold only zero values gets a unit pivot, and
//! deciding that must cost its own column, not the whole matrix.
//! Test code only. In: nothing. Out: test verdicts.
//! Cites: `lu_factor.voidUnknown`.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const SparseLu = @import("sparse_lu.zig").SparseLu;
const lu_factor = @import("lu_factor.zig");

test "a full factor examines each void column once, not the whole matrix per void unknown" {
    // Oracle: hand count. A diagonal matrix of order 2000 whose odd diagonals are
    // zero-valued has 1000 void unknowns. Deciding each reads its own column, one
    // entry: 1000 entries in all. Scanning the matrix per void unknown reads
    // 1000 * 2000 = 2,000,000.
    const gpa = testing.allocator;
    const n = 2000;
    const col_ptr = try gpa.alloc(u32, n + 1);
    defer gpa.free(col_ptr);
    const row_idx = try gpa.alloc(u32, 2 * n);
    defer gpa.free(row_idx);
    const q = row_idx[n..];
    const vals = try gpa.alloc(f64, 2 * n);
    defer gpa.free(vals);
    for (0..n) |j| {
        col_ptr[j] = @intCast(j);
        row_idx[j] = @intCast(j);
        q[j] = @intCast(j);
        vals[j] = if (j % 2 == 1) 0 else 2;
        vals[n + j] = if (j % 2 == 1) 0 else 6;
    }
    col_ptr[n] = n;
    var lu = try SparseLu.init(gpa, n, col_ptr, q);
    defer lu.deinit(gpa);
    lu_factor.void_work = 0;
    try lu.factor(gpa, col_ptr, row_idx[0..n], vals[0..n], 1e-3);
    try testing.expectEqual(@as(u64, 1000), lu_factor.void_work);
    // The factor itself: odd steps void with a unit pivot, even steps x = b / 2.
    for (lu.void_col, 0..) |v, k| try testing.expectEqual(k % 2 == 1, v);
    const x = try gpa.alloc(f64, n);
    defer gpa.free(x);
    lu.solve(vals[n..], x);
    for (x, 0..) |xi, j| try testing.expectEqual(@as(f64, if (j % 2 == 1) 0 else 3), xi);
}

test "an unknown with a zero column but a live row is singular, not void" {
    // Oracle: hand. [[1, 0], [1, 0]] has a zero second column, but row 1 holds
    // the entry 1 in column 0, so equation 1 is not `0 = b`: the matrix is singular.
    const gpa = testing.allocator;
    const col_ptr = [_]u32{ 0, 2, 4 };
    const row_idx = [_]u32{ 0, 1, 0, 1 };
    const vals = [_]f64{ 1, 1, 0, 0 };
    const q = [_]u32{ 0, 1 };
    var lu = try SparseLu.init(gpa, 2, &col_ptr, &q);
    defer lu.deinit(gpa);
    try testing.expectError(error.SingularMatrix, lu.factor(gpa, &col_ptr, &row_idx, &vals, 1e-3));
}
