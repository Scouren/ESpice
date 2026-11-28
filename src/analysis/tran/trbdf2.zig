//! `method=trbdf2`: the one-step, L-stable, second-order TR-BDF2 step
//! machine of the scalar host transient. A `Sim` at an accepted point (its
//! solution, charge ring and dynamic current) and a step h in; either the
//! next accepted point or the same state with a smaller h out. One step is
//! two Newton solves: the trapezoid from t_n to t_n + gamma h, then the
//! variable-step BDF2 over (t_n, t_n + gamma h, t_n + h). With gamma =
//! 2 - sqrt(2) both stages lead with alpha = (2 + sqrt(2)) / h, so G +
//! alpha C has one form. The error estimate reads only the three dynamic
//! currents inside the step, so a breakpoint costs no order drop and no
//! step cut.
//! Cites: Bank, Coughran, Fichtner, Grosse, Rose and Smith, "Transient
//! simulation of silicon devices and circuits", IEEE Trans. ED 32 (1985);
//! Hosea and Shampine, "Analysis and implementation of TR-BDF2", Appl.
//! Numer. Math. 20 (1996) (the error constant and estimate); ngspice
//! cktterr.c (the tolerance scale) and dctran.c (breakpoints).
//!
//! Contents:
//! - `pub const gamma: f64`, `pub const err_k: f64`
//! - `pub fn refusal(s: *const Sim) ?[]const u8`
//! - `pub const Scratch = struct`, `Scratch.init`, `Scratch.deinit`
//! - `pub fn drive(s: *Sim) !bool`
//! - `pub fn step(s: *Sim, sc: *Scratch) !Sim.Verdict`
//! - `pub fn estimate(est: []f64, i_n: []const f64, i_g: []const f64, i_1: []const f64, h: f64) void`
//! - `pub fn stepBound(est: []const f64, q_n: []const f64, q_1: []const f64, i_n: []const f64, i_1: []const f64, lte: integrator.LteIn) f64`

const std = @import("std");
const assert = std.debug.assert;
const num = @import("core").numerics;
const converger = @import("solver").converger;
const integrator = @import("integrator.zig");
const host_ops = @import("host_ops.zig");
const Sim = @import("Sim.zig");

const Method = @import("types.zig").Method;
const Verdict = Sim.Verdict;

/// The stage fraction: the trapezoid covers gamma h, BDF2 the rest.
pub const gamma: f64 = 2.0 - std.math.sqrt2;

/// The local error constant: LTE = err_k h^3 q''' (Hosea and Shampine),
/// k = (-3 gamma^2 + 4 gamma - 2) / (12 (2 - gamma)) = -0.0404.
pub const err_k: f64 = (-3.0 * gamma * gamma + 4.0 * gamma - 2.0) / (12.0 * (2.0 - gamma));

/// What one step writes before it accepts: the stage solution (the fourth
/// solution buffer), the stage and end charges and the dynamic currents,
/// over the rows and over the LTE states. The `Sim`'s own buffers, ring
/// and `i_prev` are written only on accept.
pub const Scratch = struct {
    x_g: []f64,
    /// Rows: q at the stage and at the end, the end's dynamic current.
    q_g: []f64,
    q_1: []f64,
    i_1: []f64,
    /// The LTE index space (the tape, or the rows when it is off): q at
    /// the stage and the end, the stage and end currents, the estimate.
    lq_g: []f64,
    lq_1: []f64,
    li_g: []f64,
    li_1: []f64,
    est: []f64,
    block: []f64,

    /// Sizes every slice for `s`. The caller deinits it.
    pub fn init(s: *const Sim) !Scratch {
        const n = s.n;
        const nq = if (s.has_charge) n else 0;
        const nl = s.lteIp().len;
        const block = try s.allocator.alloc(f64, n + 3 * nq + 5 * nl);
        var off: usize = 0;
        const cut = struct {
            fn f(b: []f64, o: *usize, len: usize) []f64 {
                defer o.* += len;
                return b[o.*..][0..len];
            }
        }.f;
        const sc: Scratch = .{
            .x_g = cut(block, &off, n),
            .q_g = cut(block, &off, nq),
            .q_1 = cut(block, &off, nq),
            .i_1 = cut(block, &off, nq),
            .lq_g = cut(block, &off, nl),
            .lq_1 = cut(block, &off, nl),
            .li_g = cut(block, &off, nl),
            .li_1 = cut(block, &off, nl),
            .est = cut(block, &off, nl),
            .block = block,
        };
        assert(off == block.len);
        return sc;
    }

    /// Frees the block.
    pub fn deinit(sc: *Scratch, s: *const Sim) void {
        s.allocator.free(sc.block);
        sc.* = undefined;
    }
};

/// The device and run features this step machine cannot roll back or
/// feed, or null when it serves `s`: device state committed per accepted
/// point (a rejected step must restore it bit for bit, and the stage point
/// must not commit it), delay lines, VPI, display tasks, tangents, `--emir`.
pub fn refusal(s: *const Sim) ?[]const u8 {
    const ckt = s.ckt;
    if (s.tangents != null) return "tangents";
    if (s.emir != null) return "--emir";
    if (s.vpi != null or ckt.vpi != null) return "VPI";
    if (ckt.display != null) return "display tasks";
    if (s.echo_td != null) return "a delay line";
    if (ckt.has_state_q) return "a stateful charge";
    for (ckt.batches) |b| {
        const h = b.hooks;
        if (b.digital or h.update_state != null or h.commit_state != null or h.state_ctl != null or h.bound_step != null)
            return b.type_name;
    }
    return null;
}

/// The scalar loop under trbdf2: `error.IntegratorUnsupported` (with the
/// reason logged) for a circuit `refusal` names, else every step to t_stop.
/// Returns `Sim.finish`'s value, or false when the run ended short.
pub fn drive(s: *Sim) !bool {
    if (refusal(s)) |why| {
        std.log.warn("method=trbdf2: {s} is not supported; use method=trap or gear", .{why});
        return error.IntegratorUnsupported;
    }
    var sc = try Scratch.init(s);
    defer sc.deinit(s);
    const options = s.options;
    // Each pass is one attempt; the bound is the attempts a run may take.
    var budget: u64 = @as(u64, options.max_steps) * 64 + 1024;
    while (s.t < options.t_stop and !Sim.atStop(s.t, options.t_stop) and s.steps < options.max_steps) : (budget -= 1) {
        if (budget == 0) return false;
        switch (try step(s, &sc)) {
            .go => {},
            .stop => break,
            .underflow => return false,
        }
    }
    return s.finish();
}

/// One attempt of the step `s.dt` from `s.t`: both stage solves, the
/// estimate, then accept (advance every history, commit, land, record and
/// pick the next step) or reject (revert devices, shrink `s.dt`, nothing
/// else written). The first step's stage 1 is backward Euler: at t = 0
/// `i_prev` is no derivative the trapezoid may read, and that step skips
/// the estimate, as the other methods' first step skips CKTterr.
pub fn step(s: *Sim, sc: *Scratch) !Verdict {
    const ckt = s.ckt;
    const options = s.options;
    if (s.st.attempts != 0) try ckt.checkpoint(s.event(s.dt));
    s.attempted_dt = s.dt;
    s.st.attempts += 1;
    const t = s.t;
    const h = s.dt;
    const hg = gamma * h;
    const h2 = h - hg;
    assert(h > 0 and hg > 0 and h2 > 0);
    const first = s.steps == 0;
    const q_n = s.qHist()[1];
    const nr_opts = Sim.newtonOptions(options);

    // Stage 1: the trapezoid (backward Euler on the first step) to t + gamma h.
    const m1: Method = if (first) .backward_euler else .trapezoidal;
    const c1 = integrator.coeffs(m1, hg, hg, 0.5);
    ckt.setSimState(.{ .t = t + hg, .dt = hg, .kind = .tran, .initial_step = first });
    Sim.predict(sc.x_g, s.cur, s.prev, hg / s.dt_old[0]);
    _ = ckt.applyLimits(sc.x_g, s.cur);
    ckt.reject_at = null;
    const hook1: Sim.TranHook = .{ .method = m1, .c = c1, .q_prev = q_n, .i_prev = s.i_prev, .q_prev2 = q_n, .q_cur = {}, .a_vals = s.a_vals, .has_charge = s.has_charge };
    if (!try solve(s, sc.x_g, t + hg, nr_opts, hook1)) return newtonReject(s, h);
    if (s.has_charge) charges(s, sc.x_g, t + hg, sc.q_g, sc.lq_g);

    // Stage 2: BDF2 over (t, t + gamma h, t + h), its previous step gamma h.
    const c2 = integrator.coeffs(.gear_2, h2, hg, 0.5);
    ckt.setSimState(.{ .t = t + h, .dt = h, .kind = .tran, .initial_step = first, .final_step = t + h >= options.t_stop });
    Sim.predict(s.trial, sc.x_g, s.cur, h2 / hg);
    _ = ckt.applyLimits(s.trial, sc.x_g);
    ckt.reject_at = null;
    const hook2: Sim.TranHook = .{ .method = .gear_2, .c = c2, .q_prev = sc.q_g, .i_prev = s.i_prev, .q_prev2 = q_n, .q_cur = {}, .a_vals = s.a_vals, .has_charge = s.has_charge };
    if (!try solve(s, s.trial, t + h, nr_opts, hook2)) return newtonReject(s, h);

    // The first step repeats, as dctran.c's firsttime; without charge the
    // step doubles, as `Sim.end`'s does.
    var dt_next = if (first) h else @min(2.0 * h, s.effective_dt_max);
    if (s.has_charge) {
        charges(s, s.trial, t + h, sc.q_1, sc.lq_1);
        integrator.advanceCurrent(.gear_2, sc.i_1, sc.q_1, sc.q_g, q_n, c2);
        const lq_n = s.lteHist()[1];
        integrator.advanceCurrent(.gear_2, sc.li_1, sc.lq_1, sc.lq_g, lq_n, c2);
        if (!first) {
            @memcpy(sc.li_g, s.lteIp());
            integrator.advanceCurrent(m1, sc.li_g, sc.lq_g, lq_n, lq_n, c1);
            estimate(sc.est, s.lteIp(), sc.li_g, sc.li_1, h);
            const del = stepBound(sc.est, lq_n, sc.lq_1, s.lteIp(), sc.li_1, .{
                .dt = h,
                .dt1 = s.dt_old[0],
                .dt2 = s.dt_old[1],
                .reltol = options.tol.reltol,
                .abstol = options.tol.abstol,
                .chgtol = options.tol.chgtol,
                .trtol = options.tol.trtol,
            });
            if (!(del >= 0.9 * h)) {
                s.st.rej_lte += 1;
                _ = ckt.stateCtl(.revert);
                s.dt = if (std.math.isNan(del)) h / 8.0 else del;
                return s.floorRetry("lte", h);
            }
            dt_next = @min(@max(del, options.dt_min), 2.0 * h, s.effective_dt_max);
        }
    }
    return accept(s, sc, h, dt_next);
}

/// Writes the embedded estimate per state, in charge: est = 2 err_k h
/// (i_n / gamma - i_g / (gamma (1 - gamma)) + i_1 / (1 - gamma)). The
/// weights are the second divided difference of the current over (0,
/// gamma, 1) h, so est = err_k h^3 q''' + O(h^4). Asserts equal lengths.
pub fn estimate(est: []f64, i_n: []const f64, i_g: []const f64, i_1: []const f64, h: f64) void {
    assert(i_n.len == est.len and i_g.len == est.len and i_1.len == est.len);
    const w0 = 1.0 / gamma;
    const wg = -1.0 / (gamma * (1.0 - gamma));
    const w1 = 1.0 / (1.0 - gamma);
    const scale = 2.0 * err_k * h;
    for (est, i_n, i_g, i_1) |*e, a, b, c| e.* = scale * (w0 * a + wg * b + w1 * c);
}

/// Returns the next step the estimate allows, in seconds: the min over the
/// states of h (trtol tol_j / max(abstol, |est_j| / h))^(1/3), tol_j being
/// `integrator.stepBound`'s current tolerance (ngspice CKTterr's volttol
/// and chargetol) with i_1 for i_new and i_n for i_prev. The local error
/// grows as h^3, hence the cube root. NaN when an operand is NaN or inf.
/// Only `lte.dt` of the step history is read. Asserts equal lengths.
pub fn stepBound(est: []const f64, q_n: []const f64, q_1: []const f64, i_n: []const f64, i_1: []const f64, lte: integrator.LteIn) f64 {
    assert(q_n.len == est.len and q_1.len == est.len and i_n.len == est.len and i_1.len == est.len);
    const h = lte.dt;
    assert(h > 0);
    var min_del = std.math.inf(f64);
    var poison: f64 = 0;
    for (est, q_n, q_1, i_n, i_1) |e, qn, q1, i_old, i_new| {
        const volttol = lte.abstol + lte.reltol * @max(@abs(i_new), @abs(i_old));
        const chargetol = lte.reltol * @max(@max(@abs(q1), @abs(qn)), lte.chgtol) / h;
        const tol = @max(volttol, chargetol);
        const del = h * std.math.cbrt(lte.trtol * tol / @max(lte.abstol, @abs(e) / h));
        poison += (e - e) + (qn - qn) + (q1 - q1) + (i_old - i_old) + (i_new - i_new) + if (del == del) 0 else del;
        min_del = @min(min_del, del);
    }
    return if (std.math.isNan(poison)) std.math.nan(f64) else min_del;
}

// ---- private ----

/// One stage's Newton solve into `x` at `t_dev`; false on a numerical
/// failure, as `Sim.drive` treats one.
fn solve(s: *Sim, x: []f64, t_dev: f64, nr_opts: converger.Options, hook: Sim.TranHook) !bool {
    const nr = converger.run(s.ckt, s.ws, x, t_dev, nr_opts, hook) catch |err| switch (err) {
        error.QueryCancelled, error.OutOfMemory => return err,
        else => converger.Result{ .converged = false, .iterations = 0 }, // else: a numerical failure retries the step
    };
    s.st.nr_iters += nr.iterations;
    return nr.converged;
}

/// A stage that did not converge: revert, an eighth of the step.
fn newtonReject(s: *Sim, h: f64) Verdict {
    s.st.rej_newton += 1;
    _ = s.ckt.stateCtl(.revert);
    s.dt = h / 8.0;
    return s.floorRetry("newton", h);
}

/// q at the converged `x` into `rows`, and its LTE states into `lte`.
fn charges(s: *Sim, x: []const f64, t_dev: f64, rows: []f64, lte: []f64) void {
    const ckt = s.ckt;
    if (!ckt.q_fresh) ckt.evalQ(x, t_dev);
    num.copySimd(rows, ckt.q_vec[0..s.n]);
    if (s.n_qt > 0) host_ops.lteSnap(ckt, lte, s.lte_zero, s.lte_rows) else num.copySimd(lte, rows);
}

/// The accepted step of `h`: the end's charges and current become the
/// accepted ones, the solution buffers rotate, the devices commit, a
/// breakpoint lands (no order drop, no cut: the next step is the one the
/// clamp saved), the point is recorded and streamed, and the next step is
/// `dt_next` clamped to the next breakpoint and t_stop.
fn accept(s: *Sim, sc: *Scratch, h: f64, dt_next_in: f64) !Verdict {
    const options = s.options;
    var dt_next = dt_next_in;
    if (s.has_charge) {
        s.st.by_order[1] += 1;
        const q_hist = s.qHist();
        num.copySimd(s.i_prev, sc.i_1);
        num.copySimd(q_hist[0], sc.q_1);
        std.mem.rotate([]f64, q_hist, s.n_hist - 1);
        if (s.n_qt > 0) {
            const qt_hist = s.qtHist();
            num.copySimd(s.qt_i_prev, sc.li_1);
            num.copySimd(qt_hist[0], sc.lq_1);
            std.mem.rotate([]f64, qt_hist, s.n_hist - 1);
        }
    }
    std.mem.copyBackwards(f64, s.dt_old[1..], s.dt_old[0 .. s.dt_old.len - 1]);
    s.dt_old[0] = h;
    const stale = s.prev;
    s.prev = s.cur;
    s.cur = s.trial;
    s.trial = stale;
    s.t += h;
    if (s.steps == 0) s.st.first_dt = h;
    s.st.max_dt = @max(s.st.max_dt, h);
    s.steps += 1;
    const t_new = s.t;
    _ = s.ckt.commitStates(s.cur);
    _ = s.ckt.stateCtl(.commit);

    if (s.bp_next) |bp| {
        const landed = if (s.bp_clamped)
            @abs(t_new - bp) <= s.min_break
        else
            bp - t_new <= s.delmin or Sim.almostEqualUlps(t_new, bp, 100);
        if (landed) {
            s.st.bp_landings += 1;
            s.st.soft_landings += @intFromBool(s.bp_soft);
            if (s.bp_clamped) dt_next = @min(s.bp_save_dt, s.effective_dt_max);
        }
        s.bp_next = null;
        s.bp_soft = false;
    }

    if (t_new >= options.t_start) try s.waveform.record(t_new, s.cur, s.probes);
    if (s.stream) |sm| if (t_new >= options.t_start) {
        sm.feed(t_new, s.cur, s.waveform.data());
        if (options.point.abort_after) |b| if (t_new > b and sm.unresolved()) return error.MeasureBoundExceeded;
        if (options.point.early_stop and sm.open == 0) {
            s.resolved = true;
            return .stop;
        }
    };

    const nb = Sim.nextBp(s.ckt, s.echo_bps[0..s.n_echo], s.uic_bp, t_new + s.min_break, s.min_break);
    s.bp_next = if (nb) |b| b.t else null;
    s.bp_soft = if (nb) |b| b.soft else false;
    s.bp_clamped = false;
    if (s.bp_next) |bp| if (bp - t_new < dt_next) {
        s.bp_save_dt = dt_next;
        dt_next = bp - t_new;
        s.bp_clamped = true;
    };
    s.dt = dt_next;
    if (t_new + s.dt > options.t_stop) s.dt = options.t_stop - t_new;
    assert(s.dt > 0 or Sim.atStop(t_new, options.t_stop) or t_new >= options.t_stop);
    return .go;
}
