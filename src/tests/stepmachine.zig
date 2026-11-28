//! The step machine's soft breakpoint cut (`Sim.soft_bp_cut`), end to end
//! through the Problem API on real Verilog modules: the free-running clock
//! of `stepmachine.assets/clock_rc.sp` and the conformance deck
//! `hdl/verilog_d2a_rc.sp`. Oracle: the closed form of a piecewise-linear
//! source behind a resistor into a capacitor, applied segment by segment
//! (`pwlRc`); the same deck at the hard cut 0.1 is the reference for the
//! error ratio.
//! Also `method=trbdf2` end to end (`tran/trbdf2.zig`): three corpus decks
//! against their analytic `.expected.json` (T6), the amplification after a
//! stiff ramp against trapezoidal's (T2), charge returned over a closed
//! cycle on a junction capacitance (T3), and a 52-edge PULSE RC against
//! `pwlRc` under trap and trbdf2 (T7).
//!
//! Measured (ZP_TRAN_STATS, Debug, max |v - pwlRc| over accepted points):
//!
//!   deck   cut   accepted attempts nr_iters  max error
//!   clock  0.1     633      694     1388     5.29e-2 V
//!   clock  0.25    553      593     1186     5.95e-2 V  (1.13x)
//!   clock  0.5     570      650     1300     9.67e-2 V  (1.83x)
//!   clock  1.0     534      629     1258     7.06e-2 V  (1.33x)
//!   d2a    0.1     719      719     1438     6.60e-4 V
//!   d2a    0.25    715      716     1432     1.07e-3 V  (1.63x)
//!   d2a    0.5     714      715     1430     2.88e-3 V  (4.36x)
//!   d2a    1.0     716      717     1434     9.68e-3 V  (14.7x)
//!
//! Every larger cut lets the order-1 step after a D2A ramp corner grow, and
//! backward Euler's O(h^2) local error at that slope corner with it; no
//! candidate keeps both decks within 1.5x of their error at 0.1, so the
//! shipped cut is 0.1 and the soft class changes nothing by default.
//!
//! Contents: tests only.

const std = @import("std");
const api = @import("espice");
const t = std.testing;

const tau: f64 = 1e-9;
const vdd: f64 = 5;

/// One source segment: a linear ramp from `at` lasting `len` to `to`.
const Ramp = struct { at: f64, len: f64, to: f64 };

/// v at `time` of a 0 V source moved by `ramps` (in order, each ending
/// before the next) behind R into C, tau = RC: on a segment
/// u(s) = u_0 + S s from v_0, v(s) = u(s) - S tau + (v_0 - u_0 + S tau) e^(-s/tau).
fn pwlRc(ramps: []const Ramp, tau_rc: f64, time: f64) f64 {
    var v: f64 = 0;
    var u: f64 = 0;
    var t0: f64 = 0;
    for (ramps) |r| {
        if (time <= r.at) return segment(tau_rc, v, u, 0, time - t0);
        v = segment(tau_rc, v, u, 0, r.at - t0);
        const slope = (r.to - u) / r.len;
        if (time <= r.at + r.len) return segment(tau_rc, v, u, slope, time - r.at);
        v = segment(tau_rc, v, u, slope, r.len);
        u = r.to;
        t0 = r.at + r.len;
    }
    return segment(tau_rc, v, u, 0, time - t0);
}

fn segment(tau_rc: f64, v_0: f64, u_0: f64, slope: f64, s: f64) f64 {
    std.debug.assert(s >= -1e-21 * tau_rc / 1e-9);
    return u_0 + slope * s - slope * tau_rc + (v_0 - u_0 + slope * tau_rc) * @exp(-s / tau_rc);
}

/// clock_rc.sp: edge k (1..40) at 5k ns ramps over 0.2 ns to vdd (k odd)
/// or 0 (k even).
const clock_ramps = blk: {
    var r: [40]Ramp = undefined;
    for (&r, 1..) |*e, k| e.* = .{ .at = 5e-9 * @as(f64, @floatFromInt(k)), .len = 0.2e-9, .to = if (k % 2 == 1) vdd else 0 };
    break :blk r;
};

/// verilog_d2a_rc.sp: 0 -> 5 V over 4 ns from 10 ns, back over 2 ns from 60 ns.
const d2a_ramps = [_]Ramp{ .{ .at = 10e-9, .len = 4e-9, .to = vdd }, .{ .at = 60e-9, .len = 2e-9, .to = 0 } };

const Deck = struct { path: []const u8, ramps: []const Ramp, t_stop: f64 };
const clock: Deck = .{ .path = "src/tests/stepmachine.assets/clock_rc.sp", .ramps = &clock_ramps, .t_stop = 205e-9 };
const d2a: Deck = .{ .path = "tests/conformance/tests/netlist/hdl/verilog_d2a_rc.sp", .ramps = &d2a_ramps, .t_stop = 70e-9 };

const Run = struct { max_err: f64, points: usize };

/// `deck` under the soft cut `cut` (null: the shipped one): the largest
/// |v(y) - pwlRc| over the accepted points, and their count.
fn run(deck: Deck, cut: ?f64) !Run {
    const p = try api.Problem.init(t.allocator, t.io, .{
        .source = .{ .file = deck.path },
        .backend = .{ .knobs = .{ .tran_soft_bp = cut } },
    });
    defer p.deinit();
    try p.run_all();
    const id = for (0..p.query_count()) |i| {
        const q: api.QueryId = @fromBackingInt(@intCast(i));
        if ((try p.query_info(q)).kind == .tran) break q;
    } else return error.MissingQuery;
    const res = try p.result(id);
    const col = for (res.varnames, 0..) |name, i| {
        if (std.ascii.eqlIgnoreCase(name, "v(y)")) break i;
    } else return error.MissingColumn;
    const w = res.varnames.len;
    var worst: f64 = 0;
    for (0..res.npoints) |i| {
        const row = res.data[w * i ..][0..w];
        worst = @max(worst, @abs(row[col] - pwlRc(deck.ramps, tau, row[0])));
    }
    try t.expect(res.data[w * (res.npoints - 1)] >= deck.t_stop * (1 - 1e-12)); // reached t_stop
    return .{ .max_err = worst, .points = res.npoints };
}

// ---- tests ----
test "stepmachine: pwlRc is continuous at every corner and settles to the levels" {
    for (clock_ramps) |r| {
        for ([_]f64{ r.at, r.at + r.len }) |c| {
            try t.expectApproxEqAbs(pwlRc(&clock_ramps, tau, c * (1 - 1e-12)), pwlRc(&clock_ramps, tau, c * (1 + 1e-12)), 1e-6); // slope 25 V/ns over 3e-20 s
        }
        // 4.8 tau after a ramp: within 5 V * e^-4.8 (41 mV) of the level.
        try t.expect(@abs(pwlRc(&clock_ramps, tau, r.at + 5e-9 - 1e-15) - r.to) < 0.05);
    }
    try t.expectEqual(@as(f64, 0), pwlRc(&clock_ramps, tau, 4e-9));
}

// Bound (E1). Trapezoidal under ngspice's LTE test keeps each step's
// estimated truncation error under trtol * (reltol * |q| + chgtol) in
// charge (ckttrunc.c), about trtol * reltol * vdd = 7 * 1e-3 * 5 V = 35 mV
// of v(y) per step at full swing; the RC forgets an earlier step's error
// with tau, and the error that reaches a point sums about two steps' worth
// (dt_max = tau here), so 2 * 35 mV = 70 mV bounds it. The bridge adds no
// timing error: these decks have no A2D input, so its `ttol` never
// applies, and every edge lands on its event tick. Measured in the header.
test "stepmachine: the shipped soft cut keeps E1 and every larger candidate breaks it on a deck" {
    const bound = 2 * 7 * 1e-3 * vdd;
    var ref: [2]Run = undefined;
    for (&ref, [_]Deck{ clock, d2a }) |*r, deck| {
        r.* = try run(deck, 0.1);
        try t.expect(r.max_err < bound);
        const shipped = try run(deck, null);
        try t.expect(shipped.max_err <= 1.5 * r.max_err);
        try t.expect(shipped.max_err < bound);
    }
    for ([_]f64{ 0.25, 0.5, 1.0 }) |cut| {
        var worst_ratio: f64 = 0;
        for (ref, [_]Deck{ clock, d2a }) |r, deck| {
            const c = try run(deck, cut);
            worst_ratio = @max(worst_ratio, c.max_err / r.max_err);
        }
        if (!(worst_ratio > 1.5)) {
            std.debug.print("stepmachine: cut {d} keeps every deck within {d:.3}x of 0.1: raise Sim.soft_bp_cut\n", .{ cut, worst_ratio });
            return error.TestUnexpectedResult;
        }
    }
}

// ---- method=trbdf2 ----

/// A problem over `source` (ngspice dialect), run; the caller deinits it.
fn runText(source: []const u8, origin: []const u8) !*api.Problem {
    const p = try api.Problem.init(t.allocator, t.io, .{ .source = .{ .bytes = .{ .data = source, .origin = origin } } });
    errdefer p.deinit();
    try p.run_all();
    return p;
}

/// The deck's `.tran` result and the column index of `name` in it.
fn tranColumn(p: *api.Problem, name: []const u8) !struct { api.Result, usize } {
    const id = for (0..p.query_count()) |i| {
        const q: api.QueryId = @fromBackingInt(@intCast(i));
        if ((try p.query_info(q)).kind == .tran) break q;
    } else return error.MissingQuery;
    const res = try p.result(id);
    for (res.varnames, 0..) |v, i| if (std.ascii.eqlIgnoreCase(v, name)) return .{ res, i };
    return error.MissingColumn;
}

/// The value of column `col` at `time`, linear between accepted points.
fn at(res: api.Result, col: usize, time: f64) f64 {
    const w = res.varnames.len;
    var i: usize = 1;
    while (i < res.npoints and res.data[w * i] < time) : (i += 1) {}
    if (i == res.npoints) return res.data[w * (i - 1) + col];
    const t0 = res.data[w * (i - 1)];
    const t1 = res.data[w * i];
    const f = if (t1 > t0) (time - t0) / (t1 - t0) else 1;
    return res.data[w * (i - 1) + col] + f * (res.data[w * i + col] - res.data[w * (i - 1) + col]);
}

fn number(v: std.json.Value) f64 {
    return switch (v) {
        .float => |f| f,
        .integer => |n| @floatFromInt(n),
        else => std.math.nan(f64),
    };
}

/// T6: `deck` (a corpus deck copied with method=trbdf2) against the
/// analytic values of the corpus `expected`, each within its own
/// atol + rtol |want|.
fn checkCorpus(deck: []const u8, expected: []const u8) !void {
    const p = try api.Problem.init(t.allocator, t.io, .{ .source = .{ .file = deck } });
    defer p.deinit();
    try p.run_all();
    const text = try std.Io.Dir.cwd().readFileAlloc(t.io, expected, t.allocator, .unlimited);
    defer t.allocator.free(text);
    const parsed = try std.json.parseFromSlice(std.json.Value, t.allocator, text, .{});
    defer parsed.deinit();
    try t.expectEqualStrings("analytic", parsed.value.object.get("oracle").?.object.get("kind").?.string);
    const plot = parsed.value.object.get("expect").?.object.get("plots").?.array.items[0].object;
    const times = plot.get("axis").?.object.get("values").?.array.items;
    var it = plot.get("columns").?.object.iterator();
    var checked: usize = 0;
    while (it.next()) |e| {
        const res, const col = try tranColumn(p, e.key_ptr.*);
        const spec = e.value_ptr.object;
        const rtol = number(spec.get("rtol").?);
        const atol = number(spec.get("atol").?);
        for (times, spec.get("values").?.array.items) |tv, wv| {
            const time = number(tv);
            const want = number(wv);
            const got = at(res, col, time);
            if (!(@abs(got - want) <= atol + rtol * @abs(want))) {
                std.debug.print("{s} {s} at {e}: got {e}, want {e}\n", .{ deck, e.key_ptr.*, time, got, want });
                return error.TestUnexpectedResult;
            }
            checked += 1;
        }
    }
    try t.expect(checked >= 6);
}

test "stepmachine: trbdf2 keeps three analytic corpus decks within their tolerances" {
    try checkCorpus("src/tests/stepmachine.assets/rc_discharge_trbdf2_0p001.sp", "tests/conformance/tests/netlist/tran/rc_discharge_trap_0p001.expected.json");
    try checkCorpus("src/tests/stepmachine.assets/rc_pulse_history_trbdf2.sp", "tests/conformance/tests/netlist/tran/rc_pulse_history_trap.expected.json");
    try checkCorpus("src/tests/stepmachine.assets/lc_energy_trbdf2.sp", "tests/conformance/tests/netlist/tran/lc_energy_trap.expected.json");
}

/// T2's deck: a ramp of 1 V over 10 us that then holds, behind 1 kOhm
/// into 1 pF (tau = 1 ns, 1e-3 of the 1 us step), the LTE switched off so
/// only the integrator's stability sets the response.
fn stiffDeck(comptime method: []const u8) []const u8 {
    return "stiff ramp\nV1 in 0 PWL(0 0 10u 1 1 1)\nR1 in out 1k\nC1 out 0 1p\n.options trtol=1e30 method=" ++ method ++ "\n.tran 1u 30u 0 1u\n.end\n";
}

/// The capacitor current's proxy v(in) - v(out) (= R i) at each accepted
/// point after the ramp's end at 10 us, into `out`; returns their count.
fn lagsAfterRamp(p: *api.Problem, out: []f64) !usize {
    const res, const c_in = try tranColumn(p, "v(in)");
    _, const c_out = try tranColumn(p, "v(out)");
    const w = res.varnames.len;
    var n: usize = 0;
    for (0..res.npoints) |i| {
        if (res.data[w * i] <= 10e-6 * (1 + 1e-9)) continue;
        if (n == out.len) break;
        out[n] = res.data[w * i + c_in] - res.data[w * i + c_out];
        n += 1;
    }
    return n;
}

// T2. During the ramp the capacitor lags by R C S = 1e-4 V. After its end,
// trapezoidal's amplification at h/tau = 1000 is (1 - 500)/(1 + 500) =
// -0.996: the current alternates sign and barely decays. TR-BDF2's is
// R(-1000) = -4.8e-3 (stage 1 the trapezoid at gamma h, stage 2 BDF2; the
// same algebra in Python): L-stable, the current collapses by 200x per
// step. It too is negative, so the sign may flip once at 1e-7 of the lag
// before it reaches rounding; the decay, not the sign, is the property.
test "stepmachine: after a stiff ramp ends trbdf2 damps the capacitor current; trap rings" {
    var lags: [16]f64 = undefined;
    {
        const p = try runText(stiffDeck("trap"), "stiff_trap.sp");
        defer p.deinit();
        const n = try lagsAfterRamp(p, &lags);
        try t.expect(n >= 8);
        // Ringing: five sign changes in a row at a near-constant amplitude.
        var flips: usize = 0;
        for (lags[1..n], lags[0 .. n - 1]) |b, a| {
            if (a * b < 0 and @abs(b) > 0.5 * @abs(a)) flips += 1;
        }
        if (flips < 5) {
            std.debug.print("trap lags {any}\n", .{lags[0..n]});
            return error.TestExpectedRinging;
        }
    }
    {
        const p = try runText(stiffDeck("trbdf2"), "stiff_trbdf2.sp");
        defer p.deinit();
        const n = try lagsAfterRamp(p, &lags);
        try t.expect(n >= 8);
        try t.expect(@abs(lags[0]) <= 1e-2 * 1e-4);
        for (lags[1..n], lags[0 .. n - 1]) |b, a| {
            if (!(@abs(b) <= 1e-2 * @abs(a) + 1e-13)) {
                std.debug.print("trbdf2 lags {any}\n", .{lags[0..n]});
                return error.TestUnexpectedResult;
            }
        }
    }
}

/// T3's deck: +10 uA for 41 ns into a reverse-biased junction capacitance
/// (cjo = 1 pF, vj = 1, m = 0.5: q(v) nonlinear), then -10 uA of the same
/// shape: zero net charge, so q, and with it v, must come back to 0.
fn chargeDeck(comptime method: []const u8) []const u8 {
    return "charge cycle\nI1 0 out PULSE(0 10u 10n 1n 1n 40n 1)\nI2 0 out PULSE(0 -10u 60n 1n 1n 40n 1)\nD1 0 out dj\n.model dj d is=1e-14 cjo=1p vj=1 m=0.5\n.options method=" ++ method ++ "\n.tran 1n 150n\n.end\n";
}

// T3. The source current is piecewise linear with its corners landed, and
// TR-BDF2's quadrature (weights sqrt2/4, sqrt2/4, 1 - sqrt2/2 at 0, gamma,
// 1) is exact on a linear current, so a charge-conserving step returns q to
// q(0) = 0 up to the leakage (gmin 1e-12 S and is, under 1e-18 C here).
// chgtol bounds it: |q(v_end)| <= 1e-14 C, i.e. |v_end| <= chgtol / cjo.
test "stepmachine: trbdf2 returns a nonlinear capacitor's charge to zero over a closed cycle" {
    for ([_][]const u8{ chargeDeck("trbdf2"), chargeDeck("trap") }) |deck| {
        const p = try runText(deck, "charge.sp");
        defer p.deinit();
        const res, const col = try tranColumn(p, "v(out)");
        const w = res.varnames.len;
        var peak: f64 = 0;
        for (0..res.npoints) |i| peak = @max(peak, res.data[w * i + col]);
        const v_end = res.data[w * (res.npoints - 1) + col];
        std.debug.print("stepmachine charge: peak {e:.4} V, end {e:.4} V\n", .{ peak, v_end });
        try t.expect(peak > 0.2); // the cycle reached into the nonlinear range
        try t.expect(@abs(v_end) <= 1e-14 / 1e-12);
    }
}

/// rc_pulse_edges.sp: rising edges at 1 + 2k us, falling at 2 + 2k us,
/// each 0.1 us long, 52 in all.
const edge_ramps = blk: {
    var r: [52]Ramp = undefined;
    for (&r, 0..) |*e, k| e.* = .{ .at = 1e-6 * @as(f64, @floatFromInt(k + 1)), .len = 0.1e-6, .to = if (k % 2 == 0) 1 else 0 };
    break :blk r;
};

// T7. The same 52-edge deck under trap and trbdf2 at the default
// tolerances: both within the analytic bound. The steps and Newton
// iterations are in the report (ZP_TRAN_STATS on the same deck).
test "stepmachine: a 52-edge PULSE RC is within the analytic bound under trap and trbdf2" {
    const body = try std.Io.Dir.cwd().readFileAlloc(t.io, "src/tests/stepmachine.assets/rc_pulse_edges.sp", t.allocator, .unlimited);
    defer t.allocator.free(body);
    for ([_][]const u8{ "trap", "trbdf2" }) |m| {
        const src = try std.fmt.allocPrint(t.allocator, "{s}.options method={s}\n.end\n", .{ body, m });
        defer t.allocator.free(src);
        const p = try runText(src, "src/tests/stepmachine.assets/rc_pulse_edges.sp");
        defer p.deinit();
        const res, const col = try tranColumn(p, "v(out)");
        const w = res.varnames.len;
        var worst: f64 = 0;
        for (0..res.npoints) |i| worst = @max(worst, @abs(res.data[w * i + col] - pwlRc(&edge_ramps, 1e-6, res.data[w * i])));
        std.debug.print("stepmachine edges {s}: {d} points, max error {e:.4}\n", .{ m, res.npoints, worst });
        try t.expect(worst < edge_bound);
    }
}

/// T7's bound: 10 mV, ten times the reltol of the 1 V swing.
const edge_bound: f64 = 1e-2;

test "stepmachine: method=trbdf2 parses in the HSPICE dialect too" {
    const p = try api.Problem.init(t.allocator, t.io, .{ .source = .{ .bytes = .{ .data = "hspice trbdf2\nV1 in 0 PWL(0 0 1n 1)\nR1 in out 1k\nC1 out 0 1p\n.option method=trbdf2\n.tran 0.1n 5n\n.end\n", .origin = "h.sp" } }, .dialect = .hspice });
    defer p.deinit();
    try p.run_all();
    const res, const col = try tranColumn(p, "v(out)");
    const w = res.varnames.len;
    // 4 tau after the 1 ns ramp: within 2% of 1 V.
    try t.expectApproxEqAbs(@as(f64, 1), res.data[w * (res.npoints - 1) + col], 0.02);
}
