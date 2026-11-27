//! The step machine's soft breakpoint cut (`Sim.soft_bp_cut`), end to end
//! through the Problem API on real Verilog modules: the free-running clock
//! of `stepmachine.assets/clock_rc.sp` and the conformance deck
//! `hdl/verilog_d2a_rc.sp`. Oracle: the closed form of a piecewise-linear
//! source behind a resistor into a capacitor, applied segment by segment
//! (`pwlRc`); the same deck at the hard cut 0.1 is the reference for the
//! error ratio.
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
fn pwlRc(ramps: []const Ramp, time: f64) f64 {
    var v: f64 = 0;
    var u: f64 = 0;
    var t0: f64 = 0;
    for (ramps) |r| {
        if (time <= r.at) return segment(v, u, 0, time - t0);
        v = segment(v, u, 0, r.at - t0);
        const slope = (r.to - u) / r.len;
        if (time <= r.at + r.len) return segment(v, u, slope, time - r.at);
        v = segment(v, u, slope, r.len);
        u = r.to;
        t0 = r.at + r.len;
    }
    return segment(v, u, 0, time - t0);
}

fn segment(v_0: f64, u_0: f64, slope: f64, s: f64) f64 {
    std.debug.assert(s >= -1e-21);
    return u_0 + slope * s - slope * tau + (v_0 - u_0 + slope * tau) * @exp(-s / tau);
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
        worst = @max(worst, @abs(row[col] - pwlRc(deck.ramps, row[0])));
    }
    try t.expect(res.data[w * (res.npoints - 1)] >= deck.t_stop * (1 - 1e-12)); // reached t_stop
    return .{ .max_err = worst, .points = res.npoints };
}

// ---- tests ----
test "stepmachine: pwlRc is continuous at every corner and settles to the levels" {
    for (clock_ramps) |r| {
        for ([_]f64{ r.at, r.at + r.len }) |c| {
            try t.expectApproxEqAbs(pwlRc(&clock_ramps, c * (1 - 1e-12)), pwlRc(&clock_ramps, c * (1 + 1e-12)), 1e-6); // slope 25 V/ns over 3e-20 s
        }
        // 4.8 tau after a ramp: within 5 V * e^-4.8 (41 mV) of the level.
        try t.expect(@abs(pwlRc(&clock_ramps, r.at + 5e-9 - 1e-15) - r.to) < 0.05);
    }
    try t.expectEqual(@as(f64, 0), pwlRc(&clock_ramps, 4e-9));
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
