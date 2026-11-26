//! Tests of the `lu-runs` and `lu-subtree-census` counts (`lu_runs_census.zig`) against a hand count.
//! Test code only. In: nothing. Out: test verdicts. Cites nothing.
//!
//! Contents: tests only.

const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const testing = std.testing;
const SparseLu = @import("sparse_lu.zig").SparseLu;
const lu_runs_census = @import("lu_runs_census.zig");
const count = lu_runs_census.count;
const pairsBelow = lu_runs_census.pairsBelow;
const tail_orders = lu_runs_census.tail_orders;

// ---- private ----

/// The hand-counted factor of the census tests: n = 9, diagonal pivots,
/// identity order, a symmetric pattern of a source block S = {0, 1}, a
/// target block T = {2..7}, both dense and fully coupled, and step 8
/// coupled to T only. Diagonal 20 against off-diagonals 1 keeps every
/// pivot on the diagonal, so L is the structural fill:
///   L[:,0] = {1..7} (7), L[:,1] = {2..7} (6), L[:,t] = {t+1..8} for
///   t = 2..7 (8 - t: 6, 5, 4, 3, 2, 1), L[:,8] = {}.
/// U is its transpose: U[:,1] = {0}, U[:,t] = {0..t-1} for t = 2..7,
/// U[:,8] = {2..7}, each list ascending (each step depends on the one
/// before it, so the topological order is forced).
/// Chains: {0, 1} (L0 = {1} ∪ L1) and {2..8} (L1 has 6 rows, L2 has 6:
/// no join; L[:,t] = {t+1} ∪ L[:,t+1] for t = 2..7).
fn handFactor(gpa: Allocator) !SparseLu {
    const n = 9;
    var col_ptr: [n + 1]u32 = undefined;
    var row_idx: [n * n]u32 = undefined;
    var vals: [n * n]f64 = undefined;
    const block = struct {
        fn of(i: usize) u8 {
            return if (i < 2) 0 else if (i < 8) 1 else 2;
        }
    }.of;
    var nnz: u32 = 0;
    for (0..n) |j| {
        col_ptr[j] = nnz;
        for (0..n) |i| {
            const a = block(i);
            const b = block(j);
            // S-S, S-T, T-T and T-8 couple; S-8 does not.
            const keep = i == j or (a != 2 and b != 2) or (a == 1 and b == 2) or (a == 2 and b == 1);
            if (!keep) continue;
            row_idx[nnz] = @intCast(i);
            vals[nnz] = if (i == j) 20 else 1;
            nnz += 1;
        }
    }
    col_ptr[n] = nnz;
    const q = [_]u32{ 0, 1, 2, 3, 4, 5, 6, 7, 8 };
    var lu = try SparseLu.init(gpa, n, &col_ptr, &q);
    errdefer lu.deinit(gpa);
    try lu.factor(gpa, &col_ptr, row_idx[0..nnz], vals[0..nnz], 1e-3);
    for (lu.pinv, 0..) |s, r| assert(s == r);
    return lu;
}

test "lu-runs census: tail and chain counts match a hand count" {
    // Oracle: the hand count on `handFactor`'s pattern.
    // pairs: k = 1: 7; k = t in 2..7: 7 + 6 + sum_{i=2}^{t-1} (8 - i) =
    // 13, 19, 24, 28, 31, 33 (148); k = 8: 6+5+4+3+2+1 = 21. Total 176.
    // Tails T = 3, 6, 9: source i >= n - T appears in 8 - i lists with
    // 8 - i pairs each: T = 3 (i = 6, 7): 4 + 1 = 5; T = 6 (i = 3..7):
    // 25 + 16 + 9 + 4 + 1 = 55; T = 9: all 176. Last chain {2..8}: 7.
    // Runs of >= 4 steps (U lists ascending, chains {0, 1} and {2..8}):
    // column 6's steps 2..5 (6 + 5 + 4 + 3 = 18), column 7's 2..6 (20),
    // column 8's 2..7 (21): 59.
    const gpa = testing.allocator;
    var lu = try handFactor(gpa);
    defer lu.deinit(gpa);
    const c = try count(&lu, gpa, .{ 3, 6, 9 });
    try testing.expectEqual(@as(u64, 176), c.pairs);
    try testing.expectEqual(@as(u64, 59), c.runs);
    try testing.expectEqual([tail_orders.len]u64{ 5, 55, 176 }, c.tail);
    try testing.expectEqual(@as(u32, 7), c.last_sn);
}

test "lu-subtree-census: pairs below a cut match a hand count" {
    // Oracle: the hand count of `handFactor` (see the lu-runs test):
    // columns 0, 1 hold 0 + 7 pairs; columns 0..7 hold 7 + 148 = 155; all
    // nine 176.
    const gpa = testing.allocator;
    var lu = try handFactor(gpa);
    defer lu.deinit(gpa);
    try testing.expectEqual(@as(u64, 0), pairsBelow(&lu, 0));
    try testing.expectEqual(@as(u64, 7), pairsBelow(&lu, 2));
    try testing.expectEqual(@as(u64, 155), pairsBelow(&lu, 8));
    try testing.expectEqual(@as(u64, 176), pairsBelow(&lu, 9));
}
