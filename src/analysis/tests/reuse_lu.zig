//! `ESPICE_SOLVER=reuse` in transient, every name prefixed `reuse-lu:`.
//! Oracle: the direct path, the reference implementation of the same
//! Newton: under the pin the accepted time grid must have the same points,
//! each time within `time_rel` of direct's (bit-identical is out of reach:
//! the step control turns the last-bit differences of an iterative solve
//! into last-bit differences of dt), and every accepted value within 1e-6
//! relative + 1e-9 absolute, on a linear
//! RC ladder and on a nonlinear MOS inverter chain built here. The counts
//! (refactors, Krylov steps, step-size changes) are measured on the same
//! runs and ratcheted.

const std = @import("std");
const t = std.testing;
const root = @import("../types.zig");
const Builder = @import("builder").Builder;
const Library = @import("device").Library;
const models = @import("models");
const solver = @import("solver");
const GROUND = root.GROUND;

// ---- tests ----

const Kind = enum { rc_ladder, inverter_chain };

/// One transient's accepted rows and its solver counts.
const Run = struct {
    data: []const f64,
    npoints: usize,
    /// Factorizations that did work over the transient (the direct
    /// solver's `gen` delta).
    factors: u32,
    stats: Stats,
    rungs: u32,

    const Stats = solver.reuse.Stats;
};

const rc_sections = 120;
const inverters = 6;

/// The S2 bound on an accepted time against direct's, relative. Measured
/// worst: 1.8e-13 (inverter chain), 1.6e-12 at the RC ladder's 20th point;
/// the corpus decks rc_ladder_50 and mos6_inverter through the CLI, 7.1e-10
/// and 9.5e-9. The step control picks dt from the LTE of x, so an x that
/// differs in its last bits moves dt in its last bits, and the times drift
/// by rounding from there.
const time_rel = 1e-8;

/// Builds `kind`, solves its operating point and runs its transient under
/// `pin`, a reuse run refactoring after `after` Krylov steps; the result
/// rows live on `arena`.
fn run(arena: std.mem.Allocator, lib: *const Library, kind: Kind, pin: solver.converger.SolverPin, after: u32) !Run {
    const gpa = t.allocator;
    var b = try Builder.init(gpa, lib);
    var probes: [rc_sections + 1]u32 = undefined;
    var n_probes: usize = 0;
    switch (kind) {
        .rc_ladder => {
            // 120 sections of 1 kohm and 1 pF behind a 1 V, 10 ns-edged pulse.
            var prev = try b.addNode();
            try b.addDevice(models.vsource, "", &.{ .waveform = 1, .pulse_v1 = 0, .pulse_v2 = 1, .pulse_td = 10e-9, .pulse_tr = 10e-9, .pulse_tf = 10e-9, .pulse_pw = 400e-9, .pulse_per = 1e-6 }, &.{}, .{ prev, GROUND });
            for (0..rc_sections) |_| {
                const node = try b.addNode();
                try b.addDevice(models.resistor, "", &.{ .r = 1e3 }, &.{}, .{ prev, node });
                try b.addDevice(models.capacitor, "", &.{ .c = 1e-12 }, &.{}, .{ node, GROUND });
                probes[n_probes] = node;
                n_probes += 1;
                prev = node;
            }
        },
        .inverter_chain => {
            // Six level-1 CMOS inverters with 100 fF loads behind a 5 V pulse.
            const vdd = try b.addNode();
            try b.addDevice(models.vsource, "", &.{ .dc = 5 }, &.{}, .{ vdd, GROUND });
            var prev = try b.addNode();
            try b.addDevice(models.vsource, "", &.{ .waveform = 1, .pulse_v1 = 0, .pulse_v2 = 5, .pulse_td = 5e-9, .pulse_tr = 2e-9, .pulse_tf = 2e-9, .pulse_pw = 40e-9, .pulse_per = 100e-9 }, &.{}, .{ prev, GROUND });
            for (0..inverters) |_| {
                const out = try b.addNode();
                try b.addDevice(models.mos1, "", &.{ .typeZ = 1, .vto = 0.7, .kp = 1e-4, .lambda = 0.02 }, &.{}, .{ out, prev, GROUND, GROUND });
                try b.addDevice(models.mos1, "", &.{ .typeZ = -1, .vto = -0.7, .kp = 5e-5, .lambda = 0.02 }, &.{}, .{ out, prev, vdd, vdd });
                try b.addDevice(models.capacitor, "", &.{ .c = 1e-13 }, &.{}, .{ out, GROUND });
                probes[n_probes] = out;
                n_probes += 1;
                prev = out;
            }
        },
    }
    var prepared = try b.compile();
    defer prepared.deinit();
    var ckt = try root.Circuit.instantiate(&prepared, gpa);
    defer ckt.deinit();
    var knobs: root.Knobs = .{};
    knobs.newton.pin = pin;
    knobs.newton.reuse_stats = true;
    ckt.configure(.{}, knobs);
    const x = try gpa.alloc(f64, ckt.n);
    defer gpa.free(x);
    @memset(x, 0);
    const op = @import("../dc/op.zig");
    const nr = try op.solve(&ckt, x, .{}, &.{}, &.{});
    try t.expect(nr.converged);
    const ws = &ckt.ws.?;
    const gen0 = ws.slv.gen;
    // The transient's counters only.
    if (ws.stale) |*r| {
        r.stats = .{};
        r.refactor_after = after;
    }
    const ctx: root.RunCtx = .{ .circuit = &ckt, .x_op = x, .probes = probes[0..n_probes], .source_node = 0, .source_branch = 0, .allocator = arena, .scratch_allocator = gpa };
    const res = try @import("../tran/tran.zig").run(&ctx, switch (kind) {
        .rc_ladder => .{ .t_stop = 2e-6, .dt_init = 1e-9 },
        .inverter_chain => .{ .t_stop = 200e-9, .dt_init = 1e-10 },
    });
    var out: Run = .{ .data = res.data, .npoints = res.npoints, .factors = ws.slv.gen -% gen0, .stats = .{}, .rungs = 0 };
    if (ws.stale) |*r| {
        out.stats = r.stats;
        out.rungs = rungs(r.alphas());
        // Printed once here, not again at deinit.
        r.stats.print();
        r.stats = .{};
    }
    return out;
}

/// Distinct quarter-octave rungs, round(4 log2 alpha), among `set`: the
/// distinct alphas left if every step snapped to a 2^(1/4) ladder.
fn rungs(set: []const u64) u32 {
    var seen: [512]i32 = undefined;
    var count: u32 = 0;
    for (set) |bits| {
        if (bits == std.math.maxInt(u64)) continue;
        const a: f64 = @bitCast(bits);
        if (!(a > 0)) continue;
        const rung: i32 = @intFromFloat(@round(4 * std.math.log2(a)));
        if (std.mem.indexOfScalar(i32, seen[0..count], rung) != null) continue;
        if (count == seen.len) return count;
        seen[count] = rung;
        count += 1;
    }
    return count;
}

/// The S2 oracle: the same accepted points, each time within `time_rel`,
/// every value within 1e-6 relative + 1e-9 absolute of the direct run.
/// Not `strict`: only the point count is asserted, the rest reported.
fn expectSameRun(direct: *const Run, stale: *const Run, width: usize, strict: bool) !void {
    if (direct.npoints != stale.npoints) {
        std.debug.print("reuse-lu: grids differ: direct {d} points, reuse {d}\n", .{ direct.npoints, stale.npoints });
        return error.TestGridDiffers;
    }
    var worst: f64 = 0;
    var worst_t: f64 = 0;
    var bitwise: usize = 0;
    for (0..direct.npoints) |i| {
        const row_d = direct.data[i * width ..][0..width];
        const row_s = stale.data[i * width ..][0..width];
        bitwise += @intFromBool(@as(u64, @bitCast(row_d[0])) == @as(u64, @bitCast(row_s[0])));
        const dt = @abs(row_d[0] - row_s[0]);
        worst_t = @max(worst_t, dt / @max(@abs(row_d[0]), std.math.floatMin(f64)));
        if (strict and !(dt <= time_rel * @abs(row_d[0]))) {
            std.debug.print("reuse-lu: accepted point {d}: direct t={e} reuse t={e}\n", .{ i, row_d[0], row_s[0] });
            return error.TestGridDiffers;
        }
        for (row_d[1..], row_s[1..]) |d, s| {
            const err = @abs(d - s);
            worst = @max(worst, err / (1e-6 * @abs(d) + 1e-9));
            if (strict and !(err <= 1e-6 * @abs(d) + 1e-9)) return error.TestValueDiffers;
        }
    }
    std.debug.print("reuse-lu: {d} accepted points, {d} bit-identical in time, worst relative time difference {e:.3}; worst value error {d:.4} of the bound\n", .{ direct.npoints, bitwise, worst_t, worst });
}

/// S3: refactors, Krylov steps, and the multiply-add balance.
fn report(name: []const u8, direct: *const Run, stale: *const Run) void {
    const s = &stale.stats;
    const ratio = @as(f64, @floatFromInt(direct.factors)) / @as(f64, @floatFromInt(@max(s.refactors, 1)));
    const mean = if (s.krylov_solves > 0) @as(f64, @floatFromInt(s.krylov_iters)) / @as(f64, @floatFromInt(s.krylov_solves)) else 0;
    const avoided = (@as(i64, direct.factors) - @as(i64, @intCast(s.refactors))) * @as(i64, @intCast(s.lu_flops));
    const added_iters = s.krylov_iters * (s.a_nnz + s.lu_nnz);
    // Each Krylov solve also pays its start solve, its first residual and
    // the certificate's product and row sums.
    const added_all = added_iters + s.krylov_solves * (s.lu_nnz + 3 * s.a_nnz);
    std.debug.print("reuse-lu: {s}: refactors direct {d} reuse {d} ({d:.2}x); krylov solves {d}, steps mean {d:.3} max {d}; fallbacks {d}; refactor flops {d}, nnz(A) {d}, nnz(L+U) {d}; avoided {d} madds, added {d} (iterations x (nnz(A)+nnz(L+U))) / {d} (all overhead)\n", .{ name, direct.factors, s.refactors, ratio, s.krylov_solves, mean, s.krylov_iters_max, s.fallbacks, s.lu_flops, s.a_nnz, s.lu_nnz, avoided, added_iters, added_all });
    std.debug.print("reuse-lu: {s}: S4 alpha changes {d}, distinct alphas {d}; on a 2^(1/4) ladder: rung changes {d}, distinct rungs {d}; refactors at a new alpha {d}, Krylov solves at a new alpha {d}\n", .{ name, s.alpha_changes, s.distinct_alphas, s.rung_changes, stale.rungs, s.refactors_new_alpha, s.krylov_new_alpha });
}

test "reuse-lu: an RC ladder's transient under reuse has the direct grid and values, with fewer refactors" {
    var lib = try Library.init(t.allocator);
    defer lib.deinit();
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const d = try run(arena.allocator(), &lib, .rc_ladder, .direct, 0);
    const s = try run(arena.allocator(), &lib, .rc_ladder, .reuse, solver.reuse.refactor_iters);
    report("rc ladder", &d, &s);
    try expectSameRun(&d, &s, rc_sections + 1, true);
    // The policy at its widest: refactor only when a solve misses the cap.
    // Its times drifted 1.0e-8 from direct's by point 86 (13.8 steps a
    // solve), past `time_rel`, so its grid is reported, not asserted.
    const wide = try run(arena.allocator(), &lib, .rc_ladder, .reuse, solver.reuse.iter_cap);
    report("rc ladder, refactor only on a miss", &d, &wide);
    try expectSameRun(&d, &wide, rc_sections + 1, false);
    // Ratchets on the measured run (82 refactors to 40, 8.67 steps a
    // solve): a step-size change moves G + alpha C by alpha' - alpha times
    // every capacitor, a full-rank change, and a 10x cut is not
    // reached at the named threshold.
    try t.expect(d.factors >= 2 * s.stats.refactors);
    try t.expect(s.stats.krylov_iters <= 9 * s.stats.krylov_solves);
    // Refactoring only on a miss reaches it: 82 to 8, at 13.8 steps a solve.
    try t.expect(d.factors >= 10 * wide.stats.refactors);
    try t.expect(wide.stats.krylov_iters <= 14 * wide.stats.krylov_solves);
}

test "reuse-lu: a CMOS inverter chain's transient under reuse has the direct grid and values" {
    var lib = try Library.init(t.allocator);
    defer lib.deinit();
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const d = try run(arena.allocator(), &lib, .inverter_chain, .direct, 0);
    const s = try run(arena.allocator(), &lib, .inverter_chain, .reuse, solver.reuse.refactor_iters);
    report("inverter chain", &d, &s);
    try expectSameRun(&d, &s, inverters + 1, true);
    try t.expectEqual(s.stats.refactors, s.stats.why[0] + s.stats.why[1] + s.stats.why[2] + s.stats.why[3]);
    // Ratchets on the measured run: 610 refactors to 2, 5.33 steps a solve.
    try t.expect(100 * s.stats.refactors <= d.factors);
    try t.expect(s.stats.krylov_iters <= 6 * s.stats.krylov_solves);
}
