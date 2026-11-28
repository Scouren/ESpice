//! `.matex` on nonlinear circuits (analysis/tran/exprb.zig), end to end
//! through the Problem API. Oracles: a closed form (R || C || a quadratic
//! conductance is a Bernoulli equation) for the order of convergence; the
//! ordinary transient at a 10x tighter tolerance, densely sampled, for four
//! nonlinear decks kept as assets (the reference implementation); and the
//! named error each refused circuit must end in.
const std = @import("std");
const api = @import("espice");
const t = std.testing;

/// One differential deck: its circuit body, and the `.matex` step and stop
/// it runs at, and the reference .tran's TMAX: fine enough that linear
/// interpolation between its points stays far below the tolerance.
const Case = struct { name: []const u8, body: []const u8, step: []const u8, stop: []const u8, tmax: []const u8 };

const cases = [_]Case{
    .{ .name = "diode_clipper", .body = @embedFile("matex_nl.assets/diode_clipper.cir"), .step = "5u", .stop = "2m", .tmax = "0.05u" },
    .{ .name = "diode_rectifier_rc", .body = @embedFile("matex_nl.assets/diode_rectifier_rc.cir"), .step = "5u", .stop = "3m", .tmax = "0.05u" },
    .{ .name = "mos_inverter", .body = @embedFile("matex_nl.assets/mos_inverter.cir"), .step = "10n", .stop = "2u", .tmax = "0.1n" },
    .{ .name = "rc_line_diodes", .body = @embedFile("matex_nl.assets/rc_line_diodes.cir"), .step = "10p", .stop = "3n", .tmax = "0.2p" },
};

/// The transient's own acceptance scale at the default options: trtol
/// times reltol*|v| + vntol (ngspice CKTterr's overshoot factor on the
/// Newton tolerance).
const trtol = 7.0;
const reltol = 1e-3;
const vntol = 1e-6;

/// The worst point of `run` against `ref` over every node-voltage column:
/// |v - v_ref| / (trtol (reltol |v_ref| + vntol)), `ref` linearly
/// interpolated at each of `run`'s times.
const Worst = struct { ratio: f64 = 0, name: []const u8 = "", t: f64 = 0, value: f64 = 0, ref: f64 = 0, compared: usize = 0, points: usize = 0 };

// ---- private ----

/// Parses `source` and runs every query; the caller deinits the problem.
fn runDeck(source: []const u8) !*api.Problem {
    const problem = try api.Problem.init(t.allocator, t.io, .{ .source = .{ .bytes = .{ .data = source, .origin = "matex_nl.cir" } } });
    errdefer problem.deinit();
    try problem.run_all();
    return problem;
}

/// The `ordinal`-th query the deck itself requested.
fn requestedResult(problem: *const api.Problem, ordinal: usize) !api.Result {
    var found: usize = 0;
    for (0..problem.query_count()) |i| {
        const id: api.QueryId = @fromBackingInt(@intCast(i));
        if (!(try problem.query_info(id)).requested) continue;
        if (found == ordinal) return problem.result(id);
        found += 1;
    }
    return error.MissingRequestedResult;
}

/// Runs `source` and expects its `.matex` to fail with `want`.
fn expectRefusal(source: []const u8, want: anyerror) !void {
    const problem = try api.Problem.init(t.allocator, t.io, .{ .source = .{ .bytes = .{ .data = source, .origin = "matex_nl_refused.cir" } } });
    defer problem.deinit();
    try t.expectError(want, problem.run_all());
}

/// The column named `name` (ASCII case-insensitive), or null.
fn column(r: api.Result, name: []const u8) ?usize {
    for (r.varnames, 0..) |v, k| if (std.ascii.eqlIgnoreCase(v, name)) return k;
    return null;
}

/// Row `i`, column `c` of a real result.
fn at(r: api.Result, i: usize, c: usize) f64 {
    return r.data[i * r.varnames.len + c];
}

/// `Worst` of `m` against the reference `r`.
fn worstAgainst(m: api.Result, r: api.Result) !Worst {
    var w: Worst = .{ .points = m.npoints };
    for (m.varnames, 0..) |name, cm| {
        if (!std.mem.startsWith(u8, name, "v(")) continue;
        const cr = column(r, name) orelse return error.NoReferenceColumn;
        var j: usize = 0;
        for (0..m.npoints) |i| {
            const tm = at(m, i, 0);
            while (j + 1 < r.npoints and at(r, j + 1, 0) <= tm) j += 1;
            const ref = if (j + 1 >= r.npoints or at(r, j, 0) == tm) at(r, j, cr) else interp: {
                const t0 = at(r, j, 0);
                const t1 = at(r, j + 1, 0);
                break :interp at(r, j, cr) + (at(r, j + 1, cr) - at(r, j, cr)) * (tm - t0) / (t1 - t0);
            };
            const ratio = @abs(at(m, i, cm) - ref) / (trtol * (reltol * @abs(ref) + vntol));
            if (ratio > w.ratio) {
                w.ratio = ratio;
                w.name = name;
                w.t = tm;
                w.value = at(m, i, cm);
                w.ref = ref;
            }
            w.compared += 1;
        }
    }
    return w;
}

test "matex-nl: exprb32 converges at order 3 on R || C || quadratic conductance" {
    // C v' = -v/R - k v^2 with R = 1, C = 1, k = 1 is v' = -v - v^2, so
    // v(t) = v0 e^-t / (1 + v0 (1 - e^-t)). Tolerances of 1e30 accept every
    // estimate, so each run steps at exactly h_output_cap: a fixed-step run.
    const problem = try api.Problem.init(t.allocator, t.io, .{ .source = .{ .bytes = .{ .origin = "bernoulli.cir", .data =
        \\bernoulli discharge
        \\R1 1 0 1
        \\C1 1 0 1
        \\B1 1 0 I=V(1)*V(1)
        \\.ic v(1)=1
        \\.end
    } } });
    defer problem.deinit();
    const hs = [_]f64{ 1.0 / 8.0, 1.0 / 16.0, 1.0 / 32.0, 1.0 / 64.0 };
    var queries: [hs.len]api.Query = undefined;
    for (&queries, hs) |*q, h| q.* = .{ .matex = .{ .t_stop = 1, .h_output_cap = h, .gamma = h, .tol = .{ .reltol = 1, .vntol = 1e30, .abstol = 1e30 } } };
    var ids: [hs.len]api.QueryId = undefined;
    _ = try problem.append_queries(&queries, &ids);
    try problem.run_all();
    var errs: [hs.len]f64 = undefined;
    for (ids, &errs, hs) |id, *e, h| {
        const r = try problem.result(id);
        const c = column(r, "v(1)") orelse return error.NoProbe;
        const w = r.varnames.len;
        const last = r.npoints - 1;
        try t.expectEqual(@as(usize, @intFromFloat(1 / h)), last);
        try t.expectEqual(@as(f64, 1), r.data[last * w]);
        const v0 = r.data[c];
        try t.expect(v0 > 0.5);
        const decay = @exp(@as(f64, -1));
        e.* = @abs(r.data[last * w + c] - v0 * decay / (1 + v0 * (1 - decay)));
    }
    for (0..hs.len - 1) |k| {
        const order = std.math.log2(errs[k] / errs[k + 1]);
        std.debug.print("matex-nl order: h=1/{d} err={e:.3} -> h=1/{d} err={e:.3}: order {d:.3}\n", .{ @as(u32, @intFromFloat(1 / hs[k])), errs[k], @as(u32, @intFromFloat(1 / hs[k + 1])), errs[k + 1], order });
        try t.expect(@abs(order - 3) <= 0.3);
    }
}

test "matex-nl: every accepted point of four nonlinear decks is within the transient's tolerance of a 10x tighter .tran" {
    // The reference is Gear (BDF), which damps the stiff diffusion modes a
    // source corner excites on an RC line; the trapezoid is not L-stable and
    // leaves them ringing. The ordinary
    // .tran at the deck's own tolerance is measured against the same
    // reference and printed beside it, as the baseline; only .matex is held
    // to the bound.
    var failed = false;
    for (cases) |c| {
        const gpa = t.allocator;
        const m_deck = try std.fmt.allocPrint(gpa, "{s}.matex {s} {s}\n.end\n", .{ c.body, c.step, c.stop });
        defer gpa.free(m_deck);
        const b_deck = try std.fmt.allocPrint(gpa, "{s}.tran {s} {s}\n.end\n", .{ c.body, c.step, c.stop });
        defer gpa.free(b_deck);
        const r_deck = try std.fmt.allocPrint(gpa, "{s}.options reltol=1e-4 vntol=1e-7 abstol=1e-13 method=gear\n.tran {s} {s} 0 {s}\n.end\n", .{ c.body, c.step, c.stop, c.tmax });
        defer gpa.free(r_deck);
        const pm = try runDeck(m_deck);
        defer pm.deinit();
        const pb = try runDeck(b_deck);
        defer pb.deinit();
        const pr = try runDeck(r_deck);
        defer pr.deinit();
        const m = try requestedResult(pm, 0);
        const r = try requestedResult(pr, 0);
        try t.expectEqualStrings("MATEX Transient Analysis", m.plotname);
        const wm = try worstAgainst(m, r);
        const wb = try worstAgainst(try requestedResult(pb, 0), r);
        std.debug.print("matex-nl X3 {s}: reference points={d}; .matex points={d} worst={d:.3} of tolerance at {s} t={e:.6} ({e:.9} vs {e:.9}); .tran points={d} worst={d:.3} at {s} t={e:.6}\n", .{ c.name, r.npoints, m.npoints, wm.ratio, wm.name, wm.t, wm.value, wm.ref, wb.points, wb.ratio, wb.name, wb.t });
        try t.expect(wm.compared > 0);
        if (wm.ratio > 1) failed = true;
    }
    try t.expect(!failed);
}

test "matex-nl: the linear matex decks give the same bytes as before the nonlinear path" {
    // X1. Golden: Wyhash of each deck's MATEX rows (every f64 bit), recorded
    // by this test from matex.zig at fdb6ca6, before krylov.zig and exprb.zig
    // existed. A linear deck must never reach the new path.
    const goldens = [_]struct { deck: []const u8, npoints: usize, hash: u64 }{
        .{ .deck = "dc", .npoints = 5001, .hash = 0x754e6c1be5039954 },
        .{ .deck = "linear_ramp", .npoints = 5001, .hash = 0x84452cf5a1b4c9ad },
        .{ .deck = "purely_algebraic", .npoints = 2002, .hash = 0x47008c4c7d1fad99 },
        .{ .deck = "rc_ladder_stiff", .npoints = 204, .hash = 0x48989300cabe9171 },
        .{ .deck = "sine", .npoints = 5001, .hash = 0x000143a1a5f8891b },
    };
    var wrong = false;
    for (goldens) |g| {
        var path_buf: [128]u8 = undefined;
        const path = try std.fmt.bufPrint(&path_buf, "tests/conformance/tests/netlist/matex/{s}.sp", .{g.deck});
        const problem = try api.Problem.init(t.allocator, t.io, .{ .source = .{ .file = path } });
        defer problem.deinit();
        try problem.run_all();
        const r = try requestedResult(problem, 0);
        try t.expectEqualStrings("MATEX Transient Analysis", r.plotname);
        const hash = std.hash.Wyhash.hash(0, std.mem.sliceAsBytes(r.data));
        std.debug.print("matex-nl X1 {s}: npoints={d} hash=0x{x:0>16}\n", .{ g.deck, r.npoints, hash });
        if (r.npoints != g.npoints or hash != g.hash) wrong = true;
    }
    try t.expect(!wrong);
}

test "matex-nl: work counts of each differential deck against .tran at the same tolerance" {
    // X5: no oracle beyond completion here; run the test binary with
    // ZP_TRAN_STATS=1 and each deck prints a `matex-stats:` and a
    // `tran-stats:` line after its marker.
    for (cases) |c| {
        const gpa = t.allocator;
        std.debug.print("matex-nl X5 {s}: .matex then .tran\n", .{c.name});
        const m_deck = try std.fmt.allocPrint(gpa, "{s}.matex {s} {s}\n.end\n", .{ c.body, c.step, c.stop });
        defer gpa.free(m_deck);
        const pm = try runDeck(m_deck);
        pm.deinit();
        const r_deck = try std.fmt.allocPrint(gpa, "{s}.tran {s} {s}\n.end\n", .{ c.body, c.step, c.stop });
        defer gpa.free(r_deck);
        const pr = try runDeck(r_deck);
        pr.deinit();
    }
}

test "matex-nl: a nonlinear junction capacitance is refused, not integrated" {
    // X4: charge conservation is out of scope; the declared refusal is the
    // contract. CJO makes the diode's charge nonlinear in v.
    try expectRefusal(
        \\nonlinear charge
        \\Vin in 0 SIN(0 1 1k)
        \\R1 in out 1k
        \\D1 out 0 dj
        \\.model dj D(is=1e-14 cjo=10p)
        \\.matex 5u 1m
        \\.end
    , error.MatexNonlinearCharge);
}

test "matex-nl: a delay line and an event-driven switch are refused" {
    try expectRefusal(
        \\delay line
        \\Vin in 0 PULSE(0 1 1n 1n 1n 10n 20n)
        \\R1 in a 50
        \\T1 a 0 b 0 Z0=50 TD=1n
        \\R2 b 0 50
        \\D1 b 0 dm
        \\.model dm D(is=1e-14)
        \\.matex 0.1n 20n
        \\.end
    , error.MatexUnsupportedDevice);
    try expectRefusal(
        \\switch
        \\Vctl ctl 0 PULSE(0 1 1u 1u 1u 5u 10u)
        \\Vdd vdd 0 DC 1
        \\R1 vdd out 1k
        \\S1 out 0 ctl 0 sw
        \\.model sw sw(vt=0.5 vh=0.1 ron=1 roff=1meg)
        \\D1 out 0 dm
        \\.model dm D(is=1e-14)
        \\.matex 0.1u 10u
        \\.end
    , error.MatexUnsupportedDevice);
}
