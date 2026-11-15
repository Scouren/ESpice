//! Host oracles for lane bodies that had none: `Bodies.refactor` on a tape
//! with a fabricated (void) pivot, and `Bodies.combineSlot`. Test code only.
//! In: nothing. Out: test verdicts. Cites nothing.
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const lk = @import("lane.zig");
const SparseLu = @import("../sparse_lu.zig").SparseLu;

test "lane refactor on a void tape is bitwise the scalar refactor of each lane, and a live void slot peels that lane" {
    // Oracle: `SparseLu.refactor` on each lane's own values (the scalar replay).
    const gpa = testing.allocator;
    const B = lk.Bodies(lk.HostP);
    // Unknown 1 is void: its row and column hold structural zeros only.
    const col_ptr = [_]u32{ 0, 2, 4, 5, 6 };
    const row_idx = [_]u32{ 0, 3, 0, 1, 2, 3 };
    const base = [_]f64{ 1, 0.5, 0, 0, 1, 1 };
    const q = [_]u32{ 0, 1, 2, 3 };
    var lu = try SparseLu.init(gpa, 4, &col_ptr, &q);
    defer lu.deinit(gpa);
    try lu.factor(gpa, &col_ptr, &row_idx, &base, 1e-3);
    try testing.expect(lu.void_col[1]);
    const built = try lk.buildTab(gpa, &lu, &col_ptr, 1e-12, 1e-3);
    defer gpa.free(built.idx);
    const N = 3;
    const n = 4;
    const nnz = base.len;
    var a: [nnz * N]f64 = undefined;
    for (0..nnz) |p| for (0..N) |l| {
        a[p * N + l] = base[p] * (1 + 0.25 * @as(f64, @floatFromInt(l)));
    };
    // Lane 2 turns a fabricated pivot's slot nonzero (row 0 of the void column).
    a[2 * N + 2] = 0.3;
    var lx: [16 * N]f64 = @splat(0);
    var ux: [16 * N]f64 = @splat(0);
    var udiag: [n * N]f64 = @splat(0);
    var w: [n * N]f64 = @splat(0);
    var peeled: [N]bool = undefined;
    for (0..N) |l| {
        peeled[l] = B.refactor(built.tab, built.idx.ptr, &a, &lx, &ux, &udiag, &w, N, @intCast(l));
        for (w) |e| try testing.expectEqual(@as(f64, 0), e);
        var lane_vals: [nnz]f64 = undefined;
        for (0..nnz) |p| lane_vals[p] = a[p * N + l];
        const scalar_ok = if (lu.refactor(&col_ptr, &lane_vals, 1e-12)) |_| true else |_| false;
        try testing.expectEqual(scalar_ok, !peeled[l]);
        if (!scalar_ok) continue;
        for (lu.lx.items, 0..) |v, p| try testing.expectEqual(@as(u64, @bitCast(v)), @as(u64, @bitCast(lx[p * N + l])));
        for (lu.ux.items, 0..) |v, p| try testing.expectEqual(@as(u64, @bitCast(v)), @as(u64, @bitCast(ux[p * N + l])));
        for (lu.udiag, 0..) |v, k| try testing.expectEqual(@as(u64, @bitCast(v)), @as(u64, @bitCast(udiag[k * N + l])));
    }
    // Lanes 0 and 1 replay the fabricated pivot; lane 2 peels.
    try testing.expectEqual([N]bool{ false, false, true }, peeled);
}

test "combineSlot writes g + ag0 * c at one slot of one lane and touches no other" {
    // Oracle: hand values. 1.5 + 4 * 0.25 = 2.5 exactly in binary.
    const B = lk.Bodies(lk.HostP);
    const N = 2;
    var g = [_]f64{ 9, 9, 1.5, 9, 9, 9 };
    var c = [_]f64{ 9, 9, 0.25, 9, 9, 9 };
    var a = [_]f64{ 7, 7, 7, 7, 7, 7 };
    // Slot 1 of lane 0 is element 1 * N + 0 = 2.
    B.combineSlot(1, 4, &g, &c, &a, N, 0);
    try testing.expectEqual([6]f64{ 7, 7, 2.5, 7, 7, 7 }, a);
}
