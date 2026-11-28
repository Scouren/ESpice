//! Decks with a Verilog `.v` module (a digital engine wrapped as a device)
//! under the analyses that rewind time, run end to end through the Problem
//! API. The host-level cases (the restore-and-check on a hand-written
//! history device, the refusal reasons, the GPU predicate) are
//! src/analysis/tests/periodic_digital.zig.
//! Oracles: the settled transient of the same deck (`.pss` against the
//! last of 50 periods at the PSS sample times; `.envelope` against the
//! peak and RMS of the transient over each envelope row's carrier period);
//! the static twin of a buffer whose input never crosses its threshold (a
//! resistor to its low level, same nodes, same envelope); the analog twin
//! of a `.v` clock (a PULSE source with the D2A ramp's levels and edges
//! behind a resistor equal to its output resistance) under `.pac`, `.pxf`
//! and `.pnoise`; and the named error each refusing or non-periodic run
//! must end in.
//!
//! The tolerances follow the transient's accuracy. Each deck sets reltol =
//! 1e-4, so the transient's local error is bounded by reltol·|v| per step,
//! 0.5 mV at the 5 V rails, and a PSS waveform may differ from it by
//! `pss_tol` = 4·reltol·5 V = 2 mV (a few edges' worth of local error). A
//! one-step (2 ns) edge timing error in the PSS would be 5 V·2 ns/τ = 50 mV
//! at τ = 200 ns, 25 times that.

const std = @import("std");
const api = @import("espice");
const t = std.testing;

/// See the header: four reltol-sized local errors at the 5 V rail.
const pss_tol = 4 * 1e-4 * 5.0;

/// The 50-period transient's last period starts here: 49 periods of 1 us
/// (deck a, c) or 49 of 2 us (deck b).
const settled_a = 49e-6;
const settled_b = 98e-6;

const deck_a =
    \\periodic-digital (a): an analog clock into a .v inverter driving an RC
    \\.hdl "periodic_digital.assets/pd_inv.v"
    \\* The clock crosses 2.5 V at 99.99 ns and 599.99 ns, 10 ps before PSS
    \\* sample points (dt = 2 ns), so the PSS starts the 2 ns output ramp at
    \\* the sample after the crossing, as the transient does within ttol.
    \\Vclk clk 0 PULSE(0 5 98.99n 2n 2n 498n 1u)
    \\N1 clk y invm
    \\.model invm pd_inv trise=2n tfall=2n ttol=0.5p
    \\R1 y out 1k
    \\C1 out 0 200p
    \\.options reltol=1e-4
    \\
;

const deck_b =
    \\periodic-digital (b): a .v toggle flip-flop clocked every 1 us
    \\.hdl "periodic_digital.assets/pd_tff.v"
    \\Vclk clk 0 PULSE(0 5 98.99n 2n 2n 498n 1u)
    \\N1 clk q tffm
    \\.model tffm pd_tff trise=2n tfall=2n ttol=0.5p
    \\R1 q out 1k
    \\C1 out 0 200p
    \\.options reltol=1e-4
    \\
;

const deck_ii =
    \\periodic-digital (ii): a .v inverter toggling at the carrier rate
    \\.hdl "periodic_digital.assets/pd_inv.v"
    \\* Crossings at 62.49 ns and 562.49 ns, 10 ps before points of the
    \\* envelope's fine (T/64) and coarse (T/16) grids.
    \\Vclk clk 0 PULSE(0 5 61.49n 2n 2n 498n 1u)
    \\N1 clk y invm
    \\.model invm pd_inv trise=15.625n tfall=15.625n ttol=0.5p
    \\R1 y out 1k
    \\C1 out 0 1n
    \\.options reltol=1e-4
    \\.tran 1n 40u 0 5n
    \\.envelope 1u 40u
    \\.end
    \\
;

/// Relative tolerance of the envelope's peak and RMS against the
/// transient's, from the envelope's own accuracy. Its coarse trapezoid
/// steps (h_c = T/16 = 62.5 ns) see an output edge ramping over t_r =
/// 15.6 ns as a ramp over the whole step, a lag of (h_c - t_r)/2 = 23.4 ns.
/// The RC node (tau = 1 us) leaves each edge at up to (5 - 1.3) V/tau =
/// 3.7 mV/ns, so a fine window starts up to 87 mV off and reaches the
/// 3.7 V peak 62.5 ns later still 82 mV off: 2.2 % of the peak. The fine
/// steps (T/64) start each edge at the sample after the crossing, as the
/// transient does within ttol, and add no lag.
const envelope_rtol = 2.5e-2;

/// The mixer deck's clock, twice: the `.v` clock module, its D2A bridge
/// stamping (V(y) - level)/rout with a level ramp of trise/tfall from each
/// edge (250 ns up, 750 ns down), and its analog twin, a PULSE with those
/// levels and ramps behind a resistor of rout. In any small-signal analysis
/// the bridge stamps 1/rout, the resistor's conductance, at every level.
/// The edges stay off the period seam: an edge at t = T arms a ramp the
/// restored operating-point state at t = 0 does not hold, and the check
/// period rightly reports the state as not periodic (pd_clk.v, edges at
/// T/2 and T, fails that way with a load capacitor on y).
const clock_digital = "N1 y clkm\n.model clkm pd_clkq trise=2n tfall=2n rout=100";
const clock_twin = "Vclk c 0 PULSE(0 5 250n 2n 2n 498n 1u)\nRclk c y 100";

/// Shooting tolerances (`query.Pss`, `query.Pac`, `query.Pnoise`
/// defaults): `.pss`, `.pac` and `.pxf` stop below 1e-7 V of seam
/// residual, `.pnoise` below 1e-6 V.
const shoot_tol = 1e-7;
const shoot_tol_pnoise = 1e-6;

/// How far a shooting orbit may lie from its fixed point, per volt of seam
/// residual: the slowest pole, R1·C1 = 1 us, is one period T, so the
/// period map contracts by e^-1 and the error is at most residual/(1 -
/// e^-1) = 1.6 residuals; 2 is used.
const orbit_per_residual = 2.0;

/// Boltzmann's constant and the default temperature (27 C), for the
/// thermal noise of R1 that the pnoise bound sums.
const k_boltzmann = 1.380649e-23;
const t_nominal = 300.15;

// ---- private ----

/// Runs every query of `text`, read as if from src/tests/, so `.hdl` paths
/// are relative to this directory. The caller deinits the problem.
fn runDeck(text: []const u8) !*api.Problem {
    const p = try api.Problem.init(t.allocator, t.io, .{ .source = .{ .bytes = .{ .data = text, .origin = "src/tests/periodic_digital.cir" } } });
    errdefer p.deinit();
    try p.run_all();
    return p;
}

/// The result of the deck's own query whose plot name starts with `plot`.
fn plot(p: *api.Problem, name: []const u8) !api.Result {
    for (0..p.query_count()) |i| {
        const id: api.QueryId = @fromBackingInt(@intCast(i));
        if (!(try p.query_info(id)).requested) continue;
        const r = try p.result(id);
        if (std.mem.startsWith(u8, r.plotname, name)) return r;
    }
    return error.MissingPlot;
}

/// The index of column `name` of `r`.
fn col(r: api.Result, name: []const u8) !usize {
    for (r.varnames, 0..) |v, i| if (std.mem.eql(u8, v, name)) return i;
    return error.MissingColumn;
}

/// Row `i`, column `c` of `r`.
fn at(r: api.Result, i: usize, c: usize) f64 {
    std.debug.assert(i < r.npoints and c < r.varnames.len);
    return r.data[i * r.varnames.len + c];
}

/// `r`'s column `c` at time `time`, linear between its rows (column 0 is
/// time, ascending); a time past either end, by rounding, reads that end.
fn interp(r: api.Result, c: usize, time: f64) f64 {
    std.debug.assert(r.npoints >= 2);
    if (time <= at(r, 0, 0)) return at(r, 0, c);
    if (time >= at(r, r.npoints - 1, 0)) return at(r, r.npoints - 1, c);
    var lo: usize = 0;
    var hi: usize = r.npoints - 1;
    while (hi - lo > 1) {
        const mid = (lo + hi) / 2;
        if (at(r, mid, 0) <= time) lo = mid else hi = mid;
    }
    const t0 = at(r, lo, 0);
    const t1 = at(r, hi, 0);
    if (t1 == t0) return at(r, hi, c);
    return at(r, lo, c) + (at(r, hi, c) - at(r, lo, c)) * (time - t0) / (t1 - t0);
}

/// The largest |PSS - transient| of `node` over the PSS rows, the
/// transient read at `settled` + the row's time. Prints it.
fn pssError(p: *api.Problem, node: []const u8, settled: f64, label: []const u8) !f64 {
    const pss = try plot(p, "Periodic Steady State");
    const tran = try plot(p, "Transient Analysis");
    const cp = try col(pss, node);
    const ct = try col(tran, node);
    var worst: f64 = 0;
    for (0..pss.npoints) |k| {
        const diff = @abs(at(pss, k, cp) - interp(tran, ct, settled + at(pss, k, 0)));
        worst = @max(worst, diff);
    }
    std.debug.print("periodic-digital: {s}: {d} PSS rows, max |pss - tran| of {s} = {e} V (tolerance {e} V)\n", .{ label, pss.npoints, node, worst, pss_tol });
    return worst;
}

/// Envelope deck (i) with `buffer` as the device from y: the `.v` buffer,
/// or its static twin, the 50 ohm output resistance to the 0 V low level.
/// Both load the module, so both number the same nodes in the same order.
fn envelopeTwin(comptime buffer: []const u8) []const u8 {
    const head =
        \\periodic-digital (i): a buffer whose input never reaches its 2.5 V threshold
        \\.hdl "periodic_digital.assets/pd_buf.v"
        \\Vs s 0 SIN(0 1 1meg)
        \\R1 s out 1k
        \\C1 out 0 100p
        \\Vc ctl 0 SIN(0 1 1meg)
        \\
    ;
    const tail =
        \\R2 y out 1k
        \\.envelope 1u 20u
        \\.end
        \\
    ;
    return head ++ buffer ++ "\n" ++ tail;
}

/// The largest relative error of `node`'s envelope peak and RMS against
/// the transient's over each envelope row's carrier period. Prints it.
fn envelopeError(p: *api.Problem, node: []const u8, label: []const u8) !f64 {
    const env = try plot(p, "Envelope Analysis");
    const tran = try plot(p, "Transient Analysis");
    var buf: [2][64]u8 = undefined;
    const cpk = try col(env, try std.fmt.bufPrint(&buf[0], "peak({s})", .{node}));
    const crms = try col(env, try std.fmt.bufPrint(&buf[1], "rms({s})", .{node}));
    const ct = try col(tran, node);
    const period = 1e-6;
    var worst: f64 = 0;
    var worst_at: f64 = 0;
    for (1..env.npoints) |i| {
        const end = at(env, i, 0);
        const begin = end - period;
        // Peak and trapezoid RMS over [begin, end] at the transient's own
        // points, its interpolated values at both ends included.
        var peak = @max(@abs(interp(tran, ct, begin)), @abs(interp(tran, ct, end)));
        var integral: f64 = 0;
        var t_prev = begin;
        var v_prev = interp(tran, ct, begin);
        for (0..tran.npoints) |k| {
            const tk = at(tran, k, 0);
            if (tk <= begin) continue;
            const last = tk >= end;
            const time = if (last) end else tk;
            const v = if (last) interp(tran, ct, end) else at(tran, k, ct);
            peak = @max(peak, @abs(v));
            integral += 0.5 * (v_prev * v_prev + v * v) * (time - t_prev);
            t_prev = time;
            v_prev = v;
            if (last) break;
        }
        const rms = @sqrt(integral / period);
        const err = @max(@abs(at(env, i, cpk) - peak) / peak, @abs(at(env, i, crms) - rms) / rms);
        if (err > worst) worst_at = end;
        worst = @max(worst, err);
    }
    std.debug.print("periodic-digital: {s}: {d} envelope rows, max relative |envelope - tran| of peak and rms({s}) = {e} at row t = {e} s (tolerance {e})\n", .{ label, env.npoints, node, worst, worst_at, envelope_rtol });
    return worst;
}

/// The mixer deck with `clock` driving y: an RF signal through R1-C1 times
/// v(y) in an ideal multiplier. Both forms load the module, and out is the
/// last node named, the output `.pac` and `.pxf` read.
fn mixerTwin(comptime clock: []const u8) []const u8 {
    const head =
        \\periodic-digital (d): a 1 us clock gates an RF signal in a multiplier
        \\.hdl "periodic_digital.assets/pd_clkq.v"
        \\Vin in 0 DC 0 AC 1
        \\R1 in rf 1k
        \\C1 rf 0 1n
        \\
    ;
    const tail =
        \\Cy y 0 200p
        \\Bmix out 0 V=V(rf)*V(y)
        \\Rload out 0 1k
        \\.pss 1meg 64
        \\.pac 1meg lin 2 10k 100k
        \\.pxf 1meg lin 2 10k 100k
        \\.pnoise v(out) Vin lin 2 10k 100k 1meg 3
        \\.end
        \\
    ;
    return head ++ clock ++ "\n" ++ tail;
}

/// Row `i`, complex column `c` of `r`, as (re, im).
fn cat(r: api.Result, i: usize, c: usize) [2]f64 {
    std.debug.assert(r.is_complex and i < r.npoints and c < r.varnames.len);
    const at_ = (i * r.varnames.len + c) * 2;
    return .{ r.data[at_], r.data[at_ + 1] };
}

/// The largest |a - b| over every row of the complex columns of `a` whose
/// name starts with `prefix` and ends with `suffix`, each against `b`'s
/// column of the same name; `largest` gets the largest |a| among them.
fn complexDiff(a: api.Result, b: api.Result, prefix: []const u8, suffix: []const u8, largest: *f64) !f64 {
    try t.expectEqual(b.npoints, a.npoints);
    var worst: f64 = 0;
    var matched: usize = 0;
    for (a.varnames, 0..) |name, ca| {
        if (!std.mem.startsWith(u8, name, prefix) or !std.mem.endsWith(u8, name, suffix)) continue;
        const cb = try col(b, name);
        matched += 1;
        for (0..a.npoints) |i| {
            const x = cat(a, i, ca);
            const y = cat(b, i, cb);
            worst = @max(worst, std.math.hypot(x[0] - y[0], x[1] - y[1]));
            largest.* = @max(largest.*, std.math.hypot(x[0], x[1]));
        }
    }
    try t.expect(matched >= 7); // Sidebands -3..3.
    return worst;
}

/// R1's thermal noise at rf, 4kT·R1/(1 + (2πf·R1·C1)^2) V^2/Hz, summed
/// over the images |f + m·f0|, m in -3..3, that `.pnoise` folds.
fn rfNoiseImages(f: f64) f64 {
    var sum: f64 = 0;
    var m: f64 = -3;
    while (m <= 3) : (m += 1) {
        const w = 2 * std.math.pi * @abs(f + m * 1e6) * 1e3 * 1e-9;
        sum += 4 * k_boltzmann * t_nominal * 1e3 / (1 + w * w);
    }
    return sum;
}

// ---- tests ----

test "periodic-digital: pss of an analog clock into a .v inverter matches the settled transient" {
    const p = try runDeck(deck_a ++ ".tran 1n 50u 0 1n\n.pss 1meg 500\n.end\n");
    defer p.deinit();
    try t.expect(try pssError(p, "v(out)", settled_a, "deck (a) inverter") <= pss_tol);
}

test "periodic-digital: pss of a toggle flip-flop at the clock period fails, its digital state having period 2T" {
    try t.expectError(error.DigitalStateNotPeriodic, runDeck(deck_b ++ ".pss 1meg 500\n.end\n"));
}

test "periodic-digital: pss of a toggle flip-flop at twice the clock period matches the settled transient" {
    const p = try runDeck(deck_b ++ ".tran 1n 100u 0 1n\n.pss 500k 1000\n.end\n");
    defer p.deinit();
    try t.expect(try pssError(p, "v(out)", settled_b, "deck (b) flip-flop at 2T") <= pss_tol);
}

test "periodic-digital: pss of a .v free-running clock matches the settled transient" {
    const p = try runDeck(
        \\periodic-digital (c): a .v module's own 1 us clock drives an RC
        \\.hdl "periodic_digital.assets/pd_clk.v"
        \\N1 y clkm
        \\.model clkm pd_clk trise=2n tfall=2n
        \\R1 y out 1k
        \\C1 out 0 200p
        \\.options reltol=1e-4
        \\.tran 1n 50u 0 1n
        \\.pss 1meg 500
        \\.end
        \\
    );
    defer p.deinit();
    try t.expect(try pssError(p, "v(out)", settled_a, "deck (c) free-running clock") <= pss_tol);
}

test "periodic-digital: single-tone hb and qpss refuse a .v device" {
    // Oracle: the refusal named in circuit_life.digitalReason; the analog
    // part of the deck runs both.
    try t.expectError(error.DigitalDeviceUnsupported, runDeck(deck_a ++ ".hb 1meg 8\n.end\n"));
    try t.expectError(error.DigitalDeviceUnsupported, runDeck(deck_a ++ ".qpss 1meg 1.414meg 1 1\n.end\n"));
}

test "periodic-digital: envelope of a .v buffer that never switches equals its static twin" {
    // Oracle (metamorphic): the buffer holds 0, so its D2A bridge stamps
    // g·(V - 0) with g = 1/rout, the resistor's own stamp on the same nodes:
    // the same equations, so the same envelope up to summation order.
    const dig = try runDeck(comptime envelopeTwin("N1 ctl y bufm\n.model bufm pd_buf rout=50"));
    defer dig.deinit();
    const ana = try runDeck(comptime envelopeTwin("Rb y 0 50"));
    defer ana.deinit();
    const a = try plot(dig, "Envelope Analysis");
    const b = try plot(ana, "Envelope Analysis");
    try t.expectEqual(b.npoints, a.npoints);
    try t.expect(a.npoints > 2);
    var worst: f64 = 0;
    for (b.varnames) |name| {
        const ca = try col(a, name);
        const cb = try col(b, name);
        for (0..a.npoints) |i| {
            try t.expectApproxEqRel(at(b, i, cb), at(a, i, ca), 1e-9);
            worst = @max(worst, @abs(at(b, i, cb) - at(a, i, ca)));
        }
    }
    std.debug.print("periodic-digital: envelope (i): {d} rows x {d} columns, max |digital - static| = {e}\n", .{ a.npoints, b.varnames.len, worst });
}

test "periodic-digital: envelope of a .v inverter toggling at the carrier rate matches the transient's peak and rms" {
    const p = try runDeck(deck_ii);
    defer p.deinit();
    try t.expect(try envelopeError(p, "v(out)", "envelope (ii)") <= envelope_rtol);
}

test "periodic-digital: envelope outer steps rejected with a .v device present still match the transient" {
    // Each forced rejection restores x and the device state saved at the
    // outer step's start, after the step ran whole carrier periods of
    // digital events; a digital time left at the rejected step's end would
    // hold the inverter's next events back and the RC node with them.
    const forced = &@import("analysis").test_access.envelope.forced_rejections;
    forced.* = 3;
    defer forced.* = 0;
    const p = try runDeck(deck_ii);
    defer p.deinit();
    try t.expectEqual(@as(u32, 0), forced.*);
    try t.expect(try envelopeError(p, "v(out)", "envelope (ii), 3 outer steps rejected") <= envelope_rtol);
}

test "periodic-digital: pac, pxf and pnoise of a .v clock gating a multiplier match its analog twin" {
    // Oracle: the analog twin (`clock_twin`). Its small-signal stamps equal
    // the bridge's, so every difference comes from the two orbits: out =
    // rf·y with rf an LTI node at sideband 0 (no DC, so the multiplier's
    // d/dV(y) is 0 and nothing enters through y), so each transfer to out
    // at sideband m is the m-th discrete Fourier coefficient of y's 64
    // orbit samples times a transfer into rf, which differs by at most
    // max_k |y_dig(k) - y_twin(k)| = delta. Bounds, with delta_x = delta
    // plus each orbit's distance from its fixed point (`orbit_per_residual`
    // times the shooting tolerance; the `.pss` orbits measured, the
    // analysis's own shot again):
    //   .pac: |H_rf| <= 1 from in to rf, so |d tf_h<m>| <= delta_x.
    //   .pxf: |Z_rf| <= R1 = 1k from a current at rf, so |d pxf_h<m>(rf)|
    //     <= 1k·delta_x.
    //   .pnoise: D = sum |c_m|^2 S_rf(f + m f0), so |dD| <= delta_x·(2·ymax
    //     + delta_x)·sum S_rf, doubled for a two-sided image count.
    // A clock left at the last period's digital time stops toggling, or
    // toggles out of phase: delta is then volts, against `pss_tol`.
    const dig = try runDeck(comptime mixerTwin(clock_digital));
    defer dig.deinit();
    const ana = try runDeck(comptime mixerTwin(clock_twin));
    defer ana.deinit();

    const orbit_a = try plot(dig, "Periodic Steady State");
    const orbit_b = try plot(ana, "Periodic Steady State");
    try t.expectEqual(orbit_b.npoints, orbit_a.npoints);
    const ya = try col(orbit_a, "v(y)");
    const yb = try col(orbit_b, "v(y)");
    var delta: f64 = 0;
    var ymax: f64 = 0;
    for (0..orbit_a.npoints) |k| {
        delta = @max(delta, @abs(at(orbit_a, k, ya) - at(orbit_b, k, yb)));
        ymax = @max(ymax, @abs(at(orbit_a, k, ya)), @abs(at(orbit_b, k, yb)));
    }
    std.debug.print("periodic-digital: mixer orbit: {d} rows, max |y_dig - y_twin| = {e} V (tolerance {e} V), max |y| = {e} V\n", .{ orbit_a.npoints, delta, pss_tol, ymax });
    try t.expect(delta <= pss_tol);
    try t.expect(ymax > 4.9); // The clock reached its high level.

    const seam = 2 * orbit_per_residual * shoot_tol;
    const delta_x = delta + seam + 2 * orbit_per_residual * shoot_tol;
    var largest: f64 = 0;
    const pac_diff = try complexDiff(try plot(dig, "Periodic AC"), try plot(ana, "Periodic AC"), "tf_h", "", &largest);
    std.debug.print("periodic-digital: mixer pac: max |tf_dig - tf_twin| = {e} (tolerance {e}), largest |tf| = {e}\n", .{ pac_diff, delta_x, largest });
    try t.expect(pac_diff <= delta_x);
    try t.expect(largest > 1); // tf_h0 carries about 2.5, the clock's mean.

    largest = 0;
    const pxf_diff = try complexDiff(try plot(dig, "Periodic Transfer"), try plot(ana, "Periodic Transfer"), "pxf_h", "(rf)", &largest);
    std.debug.print("periodic-digital: mixer pxf: max |pxf_dig - pxf_twin| at rf = {e} ohm (tolerance {e} ohm), largest = {e} ohm\n", .{ pxf_diff, 1e3 * delta_x, largest });
    try t.expect(pxf_diff <= 1e3 * delta_x);
    try t.expect(largest > 1);

    const delta_n = delta + seam + 2 * orbit_per_residual * shoot_tol_pnoise;
    const na = try plot(dig, "Periodic Noise");
    const nb = try plot(ana, "Periodic Noise");
    try t.expectEqual(nb.npoints, na.npoints);
    const da = try col(na, "pnoise_density");
    const db = try col(nb, "pnoise_density");
    for (0..na.npoints) |i| {
        const f = at(na, i, 0);
        const bound = delta_n * (2 * ymax + delta_n) * 2 * rfNoiseImages(f);
        const diff = @abs(at(na, i, da) - at(nb, i, db));
        std.debug.print("periodic-digital: mixer pnoise at {e} Hz: {e} V^2/Hz, |dig - twin| = {e} (tolerance {e})\n", .{ f, at(nb, i, db), diff, bound });
        try t.expect(at(nb, i, db) > 0);
        try t.expect(diff <= bound);
    }
}
