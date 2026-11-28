//! `.matex` on a nonlinear circuit: the exponential Rosenbrock scheme
//! exprb32 on the MNA DAE d/dt q(x) + F(x, t) = 0, F the residual-current
//! plane, G = dF/dx, C = dq/dx. A circuit at its operating point in, the
//! probes at every accepted step out, as `Waveform` rows.
//!
//! Per step, at the accepted point x_n: one device evaluation for F_n and
//! G_n, a factorization of C + gamma*G_n (the R-MATEX operator, krylov.zig)
//! and of G_n (the particular solutions), no Newton iteration. Per attempt
//! of step h: one source evaluation for the secant d = (b(t+h) - b(t))/h,
//! the exponential Rosenbrock-Euler stage
//!   U = x_n + h phi1(hA) C^-1 (-F_n) + h^2 phi2(hA) C^-1 d,  A = -C^-1 G_n
//! (Hochbruck & Ostermann, Acta Numerica 2010, eq. 2.53; Zhuang et al.,
//! DAC 2015, eqs. 13-14), one device evaluation at U for the remainder
//!   N = -F(U, t+h) + F_n + G_n (U - x_n) - h d,
//! and the exprb32 completion (Acta Numerica 2010, example 2.23)
//!   x_{n+1} = U + 2h phi3(hA) C^-1 N.
//! Every phi_k(hA) C^-1 v is the response of C y' = -G_n y + v tau^(k-1)
//! (scaled) from y(0) = 0, written as expm(hA) applied to a polynomial
//! particular solution built from G_n solves, so C^-1 never appears and a
//! singular C (algebraic rows) is fine. x_{n+1} - U, the gap between the
//! third-order solution and its embedded second-order (Rosenbrock-Euler)
//! one, is the error estimate: a step passes when every unknown's is
//! within a quarter (`tol_share`) of reltol*max(|x_n|, |x_{n+1}|) + vntol
//! (abstol on a current row), the Newton test's per-unknown scale, and the
//! step adapts as h*err^(-1/3). Each expm's Krylov space grows until
//! Saad's a-posteriori estimate is within a tenth of that share in every
//! unknown (`krylov.Operator.tol_vec`): the step's estimate cannot see
//! Krylov error, since both stages use the same operator.
//! Source spots and `h_output_cap` still bound the step.
//!
//! Scope: C must stay the C of the operating point (charges linear in x);
//! a step that sees C move fails with error.MatexNonlinearCharge. Digital
//! engines, VPI, Newton-history devices and accepted-point state other than
//! charge state (delay lines, switch latches) are refused with
//! error.MatexUnsupportedDevice. A device with charge state runs, certified
//! at every accepted point: committing its state must leave F, G and C at
//! that point unchanged, else the same refusal.
//!
//! Contents:
//! - `pub const Counts = struct`: the work one run did
//! - `pub fn run(ctx: *const root.RunCtx, opts: matex.Options) !root.Result`
//! - `pub fn runCounted(ctx: *const root.RunCtx, opts: matex.Options, counts: *Counts) !root.Result`

const std = @import("std");
const assert = std.debug.assert;
const num = @import("core").numerics;
const solvers = @import("solver");
const root = @import("../types.zig");
const Waveform = @import("types.zig").Waveform;
const krylov = @import("krylov.zig");
const matex = @import("matex.zig");
const estPoints = @import("core").validate.matexEstPoints;

const Solver = solvers.direct.Solver;

/// The work one run did, counted where it happens. A solve is one forward
/// and one back substitution on either factorization.
pub const Counts = struct {
    accepted: u32 = 0,
    rejected: u32 = 0,
    /// Full device evaluations at a state: each step's linearization, each
    /// attempt's stage, each accepted point's state certificate.
    evals: u32 = 0,
    /// Evaluations at x = 0 for the source vector b(t), one per attempt
    /// plus the one at t = 0.
    source_evals: u32 = 0,
    /// Real factorizations; a `factor` call on unchanged values is free.
    factorizations: u32 = 0,
    solves: u64 = 0,
    krylov_builds: u32 = 0,
    krylov_dim_sum: u64 = 0,
    krylov_dim_max: u32 = 0,
};

/// Most accepted steps one run takes: a runaway guard.
const steps_max = 10_000_000;
/// Attempts at one step before the run fails.
const attempts_max = 64;
/// A step shorter than this, in seconds, fails the run; a remaining window
/// shorter than this ends it.
const step_min_s = 1e-30;
/// The share of the per-unknown tolerance one step's estimate may use. The
/// estimate bounds a single step; a driven transition takes tens of steps
/// that do not damp each other's error, and at a share of 1 the MOS
/// inverter deck (matex_nl.assets) ended 2.5x outside trtol times that
/// tolerance against a 10x tighter .tran.
const tol_share = 0.25;
/// The share of a step's tolerance one expm's Krylov error may use: the
/// step's estimate cannot see it, since both stages share the operator.
const krylov_share = 0.1;
/// Step-size controller: safety factor, and the bounds on h_new / h.
const safety = 0.9;
const shrink_min = 0.2;
const grow_max = 5.0;

/// One run's step state and buffers, sized once on the run arena. `x`,
/// `b_t` and the linearization (`f_n`, `g_n`, `p0`, the two factors) belong
/// to the accepted point; everything else is per-attempt scratch.
const Stepper = struct {
    ckt: *root.Circuit,
    counts: *Counts,
    tol: @FieldType(matex.Options, "tol"),
    n: usize,
    nnz: usize,
    gamma: f64,
    krylov_tol: f64,
    slv_k: *Solver,
    slv_g: *Solver,
    work: krylov.Work,
    /// Some batch latches state at accepted points (certified per point).
    has_state: bool,
    /// The previous accepted point's pre-commit planes are in `cert_*`.
    cert_pending: bool = false,
    x: []f64,
    x_new: []f64,
    u: []f64,
    /// F, G and C at x_n; C is the operating point's for the whole run.
    f_n: []f64,
    g_n: []f64,
    c0: []f64,
    k_vals: []f64,
    /// G_n^-1 F_n.
    p0: []f64,
    /// Each unknown's bound on one expm's Krylov error, from x_n:
    /// `krylov_share` of the step's own per-unknown share.
    tol_k: []f64,
    b_t: []f64,
    b_th: []f64,
    d: []f64,
    /// Per-attempt vectors, named for their first use.
    s_g: []f64,
    a2: []f64,
    v: []f64,
    e: []f64,
    nv: []f64,
    c1: []f64,
    c2: []f64,
    tmp: []f64,
    cz: []f64,
    start: []f64,
    cert_f: []f64,
    cert_g: []f64,
    cert_c: []f64,

    fn init(arena: std.mem.Allocator, ctx: *const root.RunCtx, opts: matex.Options, slv_k: *Solver, slv_g: *Solver, counts: *Counts) !Stepper {
        const ckt = ctx.circuit;
        const n: usize = ckt.n;
        const nnz: usize = ckt.nnz;
        var has_state = false;
        for (ckt.batches) |b| has_state = has_state or b.hooks.update_state != null or b.hooks.state_ctl != null;
        const cert_len: usize = if (has_state) 1 else 0;
        return .{
            .ckt = ckt,
            .counts = counts,
            .tol = opts.tol,
            .n = n,
            .nnz = nnz,
            .gamma = opts.gamma orelse opts.t_stop / 1000.0,
            .krylov_tol = opts.krylov_tol,
            .slv_k = slv_k,
            .slv_g = slv_g,
            .work = try krylov.Work.init(arena, ckt.n, @min(opts.m_max, ckt.n)),
            .has_state = has_state,
            .x = try arena.dupe(f64, ctx.x_op[0..n]),
            .x_new = try arena.alloc(f64, n),
            .u = try arena.alloc(f64, n),
            .f_n = try arena.alloc(f64, n),
            // The extra slot is the ground-stamp trash slot.
            .g_n = try arena.alloc(f64, nnz + 1),
            .c0 = try arena.alloc(f64, nnz + 1),
            .k_vals = try arena.alloc(f64, nnz + 1),
            .p0 = try arena.alloc(f64, n),
            .tol_k = try arena.alloc(f64, n),
            .b_t = try arena.alloc(f64, n),
            .b_th = try arena.alloc(f64, n),
            .d = try arena.alloc(f64, n),
            .s_g = try arena.alloc(f64, n),
            .a2 = try arena.alloc(f64, n),
            .v = try arena.alloc(f64, n),
            .e = try arena.alloc(f64, n),
            .nv = try arena.alloc(f64, n),
            .c1 = try arena.alloc(f64, n),
            .c2 = try arena.alloc(f64, n),
            .tmp = try arena.alloc(f64, n),
            .cz = try arena.alloc(f64, n),
            .start = try arena.alloc(f64, n),
            .cert_f = try arena.alloc(f64, n * cert_len),
            .cert_g = try arena.alloc(f64, nnz * cert_len),
            .cert_c = try arena.alloc(f64, nnz * cert_len),
        };
    }

    /// Evaluates at the accepted point (x, t), checks it, and factors
    /// C + gamma*G_n and G_n for every attempt of the step.
    fn linearize(s: *Stepper, t: f64, first: bool) !void {
        const ckt = s.ckt;
        const n = s.n;
        const nnz = s.nnz;
        ckt.setSimState(.{ .t = t, .kind = .tran });
        ckt.eval(s.x, t);
        s.counts.evals += 1;
        if (!std.math.isFinite(num.sum(ckt.rhs[0..n]))) return error.MatexDidNotConverge;
        if (s.cert_pending and !(eql(ckt.rhs[0..n], s.cert_f) and eql(ckt.g_vals[0..nnz], s.cert_g) and
            (!ckt.has_charge or eql(ckt.c_vals[0..nnz], s.cert_c)))) return error.MatexUnsupportedDevice;
        s.cert_pending = false;
        if (first) {
            if (ckt.has_charge) @memcpy(s.c0[0..nnz], ckt.c_vals[0..nnz]) else @memset(s.c0[0..nnz], 0);
            s.c0[nnz] = 0;
        } else if (ckt.has_charge and !eql(ckt.c_vals[0..nnz], s.c0[0..nnz])) return error.MatexNonlinearCharge;
        @memcpy(s.f_n, ckt.rhs[0..n]);
        @memcpy(s.g_n[0..nnz], ckt.g_vals[0..nnz]);
        s.g_n[nnz] = 0;
        for (s.k_vals[0..nnz], s.c0[0..nnz], s.g_n[0..nnz]) |*k, c, g| k.* = c + s.gamma * g;
        s.k_vals[nnz] = 0;
        try factorCounted(s.slv_k, s.k_vals, ckt, s.counts);
        try factorCounted(s.slv_g, s.g_n, ckt, s.counts);
        s.solveG(s.f_n, s.p0);
        for (s.tol_k, s.x, ckt.current_row[0..n]) |*tk, xv, is_i|
            tk.* = krylov_share * tol_share * (s.tol.reltol * @abs(xv) + if (is_i) s.tol.abstol else s.tol.vntol);
    }

    /// Tries step h from (x, t): writes x_new and returns the error ratio
    /// (at most 1 passes), or null when the step left the finite numbers
    /// or the Krylov space did not converge.
    fn attempt(s: *Stepper, t: f64, h: f64) ?f64 {
        assert(h > 0);
        const ckt = s.ckt;
        // The source secant over the step (Zhuang et al. eq. 13).
        matex.evalSourceRhs(ckt, t + h, s.b_th);
        s.counts.source_evals += 1;
        const inv_h = 1.0 / h;
        for (s.d, s.b_t, s.b_th) |*dv, bt, bth| dv.* = inv_h * (bth - bt);

        // Stage 1, exponential Rosenbrock-Euler: y(h) of C y' = -G y - F_n + d tau
        // from y(0) = 0 is expm(hA)(p0 + a2) - p0 + h s_g - a2 with
        // p0 = G^-1 F_n, s_g = G^-1 d, a2 = G^-1 C G^-1 d.
        s.solveG(s.d, s.s_g);
        s.cMul(s.s_g, s.tmp);
        s.solveG(s.tmp, s.a2);
        for (s.v, s.p0, s.a2) |*vv, p, a| vv.* = p + a;
        if (!s.expApply(s.v, h, s.e)) return null;
        for (s.u, s.x, s.e, s.p0, s.s_g, s.a2) |*uv, xv, ev, p, sg, a| uv.* = xv + ev - p + h * sg - a;
        if (!std.math.isFinite(num.sum(s.u))) return null;

        // The remainder at the stage: N = -F(U, t+h) + F_n + G_n (U - x_n) - h d.
        ckt.setSimState(.{ .t = t + h, .kind = .tran });
        ckt.eval(s.u, t + h);
        s.counts.evals += 1;
        for (s.tmp, s.u, s.x) |*dv, uv, xv| dv.* = uv - xv;
        krylov.cscMulVec(ckt.n, ckt.col_ptr, ckt.row_idx, s.g_n, s.tmp, s.nv);
        for (s.nv, ckt.rhs[0..s.n], s.f_n, s.d) |*nv, f2, fnv, dv| nv.* = nv.* - f2 + fnv - h * dv;
        if (!std.math.isFinite(num.sum(s.nv))) return null;

        // Stage 2, exprb32: z = 2h phi3(hA) C^-1 N is z(h) of
        // C z' = -G z + N (tau/h)^2 from z(0) = 0. Its particular solution
        // a0 + a1 tau + a2 tau^2 has a2 h^2 = w = G^-1 N,
        // a1 h = -(2/h) G^-1 C w, a0 = (2/h^2) (G^-1 C)^2 w, so
        // z = -expm(hA) a0 + a0 + a1 h + w.
        const w = s.a2; // free after stage 1
        s.solveG(s.nv, w);
        s.cMul(w, s.tmp);
        s.solveG(s.tmp, s.c1);
        s.cMul(s.c1, s.tmp);
        s.solveG(s.tmp, s.c2);
        num.scale(s.c2, 2 * inv_h * inv_h, s.c2); // a0
        if (!s.expApply(s.c2, h, s.e)) return null;
        var ratio: f64 = 0;
        for (s.x_new, s.u, s.e, s.c2, s.c1, w, s.x, s.ckt.current_row[0..s.n]) |*xn, uv, ev, a0, c1, wv, xv, is_i| {
            const z = -ev + a0 - 2 * inv_h * c1 + wv;
            xn.* = uv + z;
            const floor = if (is_i) s.tol.abstol else s.tol.vntol;
            ratio = @max(ratio, @abs(z) / (tol_share * (s.tol.reltol * @max(@abs(xv), @abs(xn.*)) + floor)));
        }
        return if (std.math.isFinite(ratio)) ratio else null;
    }

    /// Moves to the attempt's x_new at t. With latched state, records the
    /// planes before the commit for the next `linearize` to certify.
    fn accept(s: *Stepper, t: f64) !void {
        num.copySimd(s.x, s.x_new);
        std.mem.swap([]f64, &s.b_t, &s.b_th);
        if (!s.has_state) return;
        const ckt = s.ckt;
        ckt.setSimState(.{ .t = t, .kind = .tran });
        ckt.eval(s.x, t);
        s.counts.evals += 1;
        @memcpy(s.cert_f, ckt.rhs[0..s.n]);
        @memcpy(s.cert_g, ckt.g_vals[0..s.nnz]);
        if (ckt.has_charge) @memcpy(s.cert_c, ckt.c_vals[0..s.nnz]);
        // A device asking to cut the step short is event-driven.
        if (ckt.updateStates(s.x) != null) {
            _ = ckt.stateCtl(.revert);
            return error.MatexUnsupportedDevice;
        }
        _ = ckt.stateCtl(.commit);
        s.cert_pending = true;
    }

    /// dest = G_n^-1 v.
    fn solveG(s: *Stepper, v: []const f64, dest: []f64) void {
        assert(v.ptr != dest.ptr);
        s.slv_g.solve(v, dest);
        s.counts.solves += 1;
    }

    /// dest = C v.
    fn cMul(s: *const Stepper, v: []const f64, dest: []f64) void {
        krylov.cscMulVec(s.ckt.n, s.ckt.col_ptr, s.ckt.row_idx, s.c0, v, dest);
    }

    /// out = expm(hA) z, counted; false when the Krylov space did not
    /// converge or H_m was singular.
    fn expApply(s: *Stepper, z: []const f64, h: f64, out: []f64) bool {
        const ckt = s.ckt;
        const op: krylov.Operator = .{ .n = ckt.n, .col_ptr = ckt.col_ptr, .row_idx = ckt.row_idx, .c_vals = s.c0, .slv = s.slv_k, .gamma = s.gamma, .krylov_tol = s.krylov_tol, .tol_vec = s.tol_k };
        s.counts.krylov_builds += 1;
        const m = krylov.expApply(op, s.work, z, h, s.cz, s.start, out) catch {
            s.counts.solves += 1 + s.work.m_max;
            return false;
        };
        s.counts.solves += 1 + m;
        s.counts.krylov_dim_sum += m;
        s.counts.krylov_dim_max = @max(s.counts.krylov_dim_max, m);
        return true;
    }
};

/// `runCounted` with the counts printed to stderr under `ZP_TRAN_STATS`.
pub fn run(ctx: *const root.RunCtx, opts: matex.Options) !root.Result {
    var c: Counts = .{};
    const result = try runCounted(ctx, opts, &c);
    if (ctx.circuit.knobs.tran_stats) std.debug.print(
        "matex-stats: accepted={d} rejected={d} evals={d} source_evals={d} factorizations={d} solves={d} krylov_builds={d} krylov_mean={d:.2} krylov_max={d}\n",
        .{ c.accepted, c.rejected, c.evals, c.source_evals, c.factorizations, c.solves, c.krylov_builds, if (c.krylov_builds == 0) 0 else @as(f64, @floatFromInt(c.krylov_dim_sum)) / @as(f64, @floatFromInt(c.krylov_builds)), c.krylov_dim_max },
    );
    return result;
}

/// Returns the exprb32 march from ctx.x_op as point-major rows (time,
/// probes...) in `ctx.allocator`, one row per accepted step, and adds the
/// work it did to `counts`. Fails with error.EmptyCircuit for n = 0;
/// error.MatexUnsupportedDevice for a refused device (see the header);
/// error.MatexNonlinearCharge when C moves; error.MatexDidNotConverge when
/// a step stays rejected `attempts_max` times or shrinks below 1e-30 s or F
/// at an accepted point is not finite; and the sparse solver's errors from
/// factoring G_n or C + gamma*G_n.
pub fn runCounted(ctx: *const root.RunCtx, opts: matex.Options, counts: *Counts) !root.Result {
    const ckt = ctx.circuit;
    if (ckt.n == 0) return error.EmptyCircuit;
    assert(ctx.x_op.len >= ckt.n);
    if (refused(ckt)) return error.MatexUnsupportedDevice;
    // `ctx.allocator` holds only the Result; the work buffers share one
    // arena, and the solvers use scratch directly so their frees are real.
    var work = std.heap.ArenaAllocator.init(ctx.scratch_allocator);
    defer work.deinit();
    const arena = work.allocator();

    var slv_k = try Solver.init(ctx.scratch_allocator, ckt.n, ckt.col_ptr, ckt.row_idx, ckt.bbd, ckt.knobs.lu);
    defer slv_k.deinit();
    var slv_g = try Solver.init(ctx.scratch_allocator, ckt.n, ckt.col_ptr, ckt.row_idx, ckt.bbd, ckt.knobs.lu);
    defer slv_g.deinit();
    var s = try Stepper.init(arena, ctx, opts, &slv_k, &slv_g, counts);
    const spots = try matex.collectTransitionSpots(arena, ckt, opts.t_stop);
    const h_cap = opts.h_output_cap orelse opts.t_stop / 200.0;

    var wf = try Waveform.init(ctx.allocator, @intCast(ctx.probes.len), estPoints(opts));
    errdefer wf.deinit();
    try wf.record(0, s.x, ctx.probes);

    // Every eval below reads x itself, never a Newton limiter's image.
    ckt.clearLimits();
    try ckt.computeBaseline();
    matex.evalSourceRhs(ckt, 0, s.b_t);
    counts.source_evals += 1;

    var t: f64 = 0;
    var spot: usize = 0;
    var h_ctrl = h_cap;
    var bound = std.math.inf(f64);
    var steps: u32 = 0;
    while (t < opts.t_stop and steps < steps_max) : (steps += 1) {
        if (steps != 0) try ckt.checkpoint(.{ .phase = .transient, .completed = steps });
        // The window left before the next spot, the cap and t_stop.
        var h_avail = opts.t_stop - t;
        while (spot < spots.len and spots[spot] <= t + matex.spot_merge_s) : (spot += 1) {}
        if (spot < spots.len) h_avail = @min(h_avail, spots[spot] - t);
        h_avail = @min(h_avail, h_cap, bound);
        if (h_avail < step_min_s) break;

        try s.linearize(t, steps == 0);
        var attempts: u32 = 0;
        while (true) : (attempts += 1) {
            if (attempts == attempts_max) return error.MatexDidNotConverge;
            const h = @min(h_avail, h_ctrl);
            if (h < step_min_s) return error.MatexDidNotConverge;
            const err = s.attempt(t, h);
            if (err == null or err.? > 1) {
                counts.rejected += 1;
                h_ctrl = if (err) |e| h * @max(shrink_min, safety * std.math.pow(f64, 1 / e, 1.0 / 3.0)) else h * 0.25;
                continue;
            }
            const grow = if (err.? == 0) grow_max else @min(grow_max, safety * std.math.pow(f64, 1 / err.?, 1.0 / 3.0));
            // A step the window clipped says nothing against the longer one.
            h_ctrl = if (h < h_ctrl) @max(h_ctrl, h * grow) else h * @max(shrink_min, grow);
            t += h;
            break;
        }
        try s.accept(t);
        counts.accepted += 1;
        try wf.record(t, s.x, ctx.probes);
        if (s.has_state) bound = ckt.boundStep() orelse std.math.inf(f64);
    }
    assert(wf.len == counts.accepted + 1);

    return .{
        .plotname = "MATEX Transient Analysis",
        .varnames = try root.probeNames(ctx, "time"),
        .is_complex = false,
        .npoints = wf.len,
        .data = wf.data(),
    };
}

// ---- private ----

/// True when a device needs what this scheme does not give: a digital
/// engine or VPI that only move forward, Newton-iterate history (no Newton
/// runs here), or accepted-point state other than charge state. Charge
/// state (`Hooks.accept_q`: path-latched or `$prev` charges) only moves q's
/// offset, which this scheme never reads, and C's constancy is checked
/// every step; any other state (delay-line rings, switch latches) moves F
/// between accepted points, which the step cannot see.
fn refused(ckt: *const root.Circuit) bool {
    if (ckt.vpi != null) return true;
    for (ckt.batches) |b| {
        const h = b.hooks;
        const stateful = h.update_state != null or h.state_ctl != null;
        if (b.digital or h.commit_state != null or h.min_delay != null or
            h.advance_iteration != null or h.check_convergence != null or
            (stateful and h.accept_q == null)) return true;
    }
    return false;
}

/// Factors `vals` on `slv`, counting it when the values changed.
fn factorCounted(slv: *Solver, vals: []const f64, ckt: *const root.Circuit, counts: *Counts) !void {
    if (!slv.unchanged(vals)) counts.factorizations += 1;
    try slv.factor(vals, ckt.solver_execution);
}

/// Value equality of two planes (NaN never equals).
fn eql(a: []const f64, b: []const f64) bool {
    assert(a.len == b.len);
    for (a, b) |x, y| if (x != y) return false;
    return true;
}
