//! `.option rcreduce` end to end: the same deck run unreduced is the
//! reference implementation. R1: with the option off (absent or 0) the
//! prepared circuit and the results are bit-identical. R4: a 1000-section
//! RC ladder and a 30x30 RC mesh, each driven through a resistor by a PULSE
//! whose rise is at least 0.35 / fmax, agree with the unreduced run within
//! 1% of the swing at every accepted point of the reduced run (the
//! reference linearly interpolated). R5: the ladder's rows fall at least 5x,
//! neither circuit gains a matrix nonzero, and neither run takes more
//! accepted steps; the measured counts are ratcheted below.
const std = @import("std");
const api = @import("espice");
const t = std.testing;

/// fmax for both decks: quick nodes have tau < 0.1 / (2 pi fmax) = 0.2 ps,
/// 20 sections' R C of 10 ohm and 1 fF.
const fmax = "8e10";

/// One transient run's accepted points of one node and its circuit's size.
const Run = struct {
    time: []f64,
    value: []f64,
    /// Circuit rows (ground and branches included) and matrix nonzeros.
    n: u32,
    nnz: u32,

    fn deinit(r: Run) void {
        t.allocator.free(r.time);
        t.allocator.free(r.value);
    }
};

// ---- private ----

/// A `sections`-section ladder of 10 ohm and 1 fF behind a 50 ohm driver,
/// a 0-to-1 V PULSE with a 100 ps rise, observed at its far end; `option`
/// is inserted after the title. Caller frees.
fn ladderDeck(gpa: std.mem.Allocator, sections: u32, option: []const u8) ![]u8 {
    var w: std.Io.Writer.Allocating = .init(gpa);
    errdefer w.deinit();
    try w.writer.print("rcreduce ladder\n{s}V1 drv 0 PULSE(0 1 0 100p 100p 1u 2u)\nRd drv n0 50\n", .{option});
    for (1..sections + 1) |k| try w.writer.print("R{d} n{d} n{d} 10\nC{d} n{d} 0 1f\n", .{ k, k - 1, k, k, k });
    try w.writer.print(".save v(n{d})\n.tran 0.1n 30n\n.end\n", .{sections});
    return w.toOwnedSlice();
}

/// A `side` x `side` mesh of 10 ohm and 1 fF, driven at one corner through
/// 50 ohm by a 0-to-1 V PULSE with a 20 ps rise, observed at the far corner.
/// Caller frees.
fn meshDeck(gpa: std.mem.Allocator, side: u32, option: []const u8) ![]u8 {
    var w: std.Io.Writer.Allocating = .init(gpa);
    errdefer w.deinit();
    try w.writer.print("rcreduce mesh\n{s}V1 drv 0 PULSE(0 1 0 20p 20p 1u 2u)\nRd drv m0_0 50\n", .{option});
    for (0..side) |y| for (0..side) |x| {
        try w.writer.print("C{d}_{d} m{d}_{d} 0 1f\n", .{ x, y, x, y });
        if (x + 1 < side) try w.writer.print("Rh{d}_{d} m{d}_{d} m{d}_{d} 10\n", .{ x, y, x, y, x + 1, y });
        if (y + 1 < side) try w.writer.print("Rv{d}_{d} m{d}_{d} m{d}_{d} 10\n", .{ x, y, x, y, x, y + 1 });
    };
    try w.writer.print(".save v(m{d}_{d})\n.tran 2p 0.5n\n.end\n", .{ side - 1, side - 1 });
    return w.toOwnedSlice();
}

/// Runs `deck` and copies out its `.tran` column `name` against time.
fn runTran(deck: []const u8, name: []const u8) !Run {
    const p = try api.Problem.init(t.allocator, t.io, .{ .source = .{ .bytes = .{ .data = deck, .origin = "rcreduce.cir" } } });
    defer p.deinit();
    try p.run_all();
    const res = try p.result(try tranId(p));
    const nv = res.varnames.len;
    const col = for (res.varnames, 0..) |v, i| {
        if (std.ascii.eqlIgnoreCase(v, name)) break i;
    } else return error.MissingColumn;
    const time_col = for (res.varnames, 0..) |v, i| {
        if (std.ascii.eqlIgnoreCase(v, "time")) break i;
    } else return error.MissingColumn;
    const time = try t.allocator.alloc(f64, res.npoints);
    errdefer t.allocator.free(time);
    const value = try t.allocator.alloc(f64, res.npoints);
    for (time, value, 0..) |*tm, *v, i| {
        tm.* = res.data[i * nv + time_col];
        v.* = res.data[i * nv + col];
    }
    return .{ .time = time, .value = value, .n = p.prepared.circuit.n, .nnz = p.prepared.circuit.nnz };
}

/// The deck's `.tran` query.
fn tranId(p: *api.Problem) !api.QueryId {
    for (0..p.query_count()) |i| {
        const id: api.QueryId = @fromBackingInt(@intCast(i));
        if ((try p.query_info(id)).kind == .tran) return id;
    }
    return error.MissingQuery;
}

/// The largest |reduced - reference| over the reduced run's points, the
/// reference linearly interpolated between its own accepted points.
fn maxError(reference: Run, reduced: Run) f64 {
    std.debug.assert(reference.time.len >= 2);
    var worst: f64 = 0;
    var j: usize = 0;
    for (reduced.time, reduced.value) |tm, v| {
        while (j + 2 < reference.time.len and reference.time[j + 1] < tm) j += 1;
        const t0 = reference.time[j];
        const t1 = reference.time[j + 1];
        const w = if (t1 > t0) std.math.clamp((tm - t0) / (t1 - t0), 0, 1) else 0;
        const ref = reference.value[j] + w * (reference.value[j + 1] - reference.value[j]);
        worst = @max(worst, @abs(v - ref));
    }
    return worst;
}

// ---- tests ----

test "rcreduce: R1 the option absent or 0 leaves the prepared circuit and the results bit-identical" {
    const plain = try ladderDeck(t.allocator, 50, "");
    defer t.allocator.free(plain);
    const zero = try ladderDeck(t.allocator, 50, ".option rcreduce=0\n");
    defer t.allocator.free(zero);
    const a = try api.Problem.init(t.allocator, t.io, .{ .source = .{ .bytes = .{ .data = plain, .origin = "r1.cir" } } });
    defer a.deinit();
    const b = try api.Problem.init(t.allocator, t.io, .{ .source = .{ .bytes = .{ .data = zero, .origin = "r1.cir" } } });
    defer b.deinit();
    const ca = &a.prepared.circuit;
    const cb = &b.prepared.circuit;
    try t.expectEqual(ca.n, cb.n);
    try t.expectEqual(ca.nnz, cb.nnz);
    try t.expectEqualSlices(u32, ca.col_ptr, cb.col_ptr);
    try t.expectEqualSlices(u32, ca.row_idx, cb.row_idx);
    for (0..ca.n) |i| try t.expectEqualStrings(ca.nodeName(@intCast(i)), cb.nodeName(@intCast(i)));
    try a.run_all();
    try b.run_all();
    const ra = try a.result(try tranId(a));
    const rb = try b.result(try tranId(b));
    try t.expectEqualSlices(u8, std.mem.sliceAsBytes(ra.data), std.mem.sliceAsBytes(rb.data));
}

test "rcreduce: R4 R5 a 1000-section RC ladder: within 1% of the swing, 5x fewer rows, no new nonzero or step" {
    const full_deck = try ladderDeck(t.allocator, 1000, "");
    defer t.allocator.free(full_deck);
    const red_deck = try ladderDeck(t.allocator, 1000, ".option rcreduce=" ++ fmax ++ "\n");
    defer t.allocator.free(red_deck);
    const full = try runTran(full_deck, "v(n1000)");
    defer full.deinit();
    const red = try runTran(red_deck, "v(n1000)");
    defer red.deinit();
    const err = maxError(full, red);
    try t.expect(err <= 0.01);
    try t.expect(5 * red.n <= full.n);
    try t.expect(red.nnz <= full.nnz);
    try t.expect(red.time.len <= full.time.len);
    // Measured 2026-11-27 (Debug): rows 1004 -> 128, nonzeros 3008 -> 380,
    // 312 accepted steps each, error 2.9e-4 V. A regression fails here.
    try t.expect(red.n <= 128 and red.nnz <= 380 and err <= 5e-4);
}

test "rcreduce: R4 R5 a 30x30 RC mesh: within 1% of the swing, no new nonzero or step" {
    const full_deck = try meshDeck(t.allocator, 30, "");
    defer t.allocator.free(full_deck);
    const red_deck = try meshDeck(t.allocator, 30, ".option rcreduce=" ++ fmax ++ "\n");
    defer t.allocator.free(red_deck);
    const full = try runTran(full_deck, "v(m29_29)");
    defer full.deinit();
    const red = try runTran(red_deck, "v(m29_29)");
    defer red.deinit();
    const err = maxError(full, red);
    try t.expect(err <= 0.01);
    try t.expect(red.n < full.n);
    try t.expect(red.nnz <= full.nnz);
    try t.expect(red.time.len <= full.time.len);
    // Measured 2026-11-27 (Debug): rows 903 -> 429, nonzeros 4387 -> 3811,
    // 261 accepted steps each, error 1.4e-4 V. Interior nodes keep: their
    // star would add six resistors for five elements.
    try t.expect(red.n <= 429 and red.nnz <= 3811 and err <= 5e-4);
}
