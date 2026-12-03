//! MATEX: matrix-exponential transient (R-MATEX). A circuit at its
//! operating point in, the probes at every step out, as `Waveform` rows.
//! A linear circuit (every device batch affine in x with no memory,
//! `affine`) marches here: two factorizations serve every step, Arnoldi on
//! (C + gamma*G)^-1 C approximates exp(hA) (krylov.zig), and G gives the
//! source terms. Only source transition spots and `h_output_cap` bound the
//! step. G must be regular. A nonlinear circuit goes to the exponential
//! Rosenbrock path (exprb.zig), which refactors per step and controls the
//! step by an embedded error estimate, and which refuses a digital engine
//! or a delay history (`exprb.zig`'s scope).
//! Cites: the MATEX paper's eq. 5 (the piecewise-linear source update),
//! Verilog-AMS LRM §4.6.1, #51 and #125.
//!
//! Contents:
//! - `pub const Options = core.query.Matex`
//! - `pub const plotname: []const u8`, `pub const scale: []const u8`
//! - `pub const test_access`
//! - `pub const spot_merge_s`: spots and step starts closer than this, in seconds, are one time
//! - `pub fn run(ctx: *const root.RunCtx, opts: Options) !root.Result`
//! - `pub fn collectTransitionSpots(arena: std.mem.Allocator, ckt: *root.Circuit, t_stop: f64) ![]f64`
//! - `pub fn evalSourceRhs(ckt: *root.Circuit, t: f64, b_out: []f64) void`

const std = @import("std");
const assert = std.debug.assert;
const num = @import("core").numerics;
const abi = @import("device").abi;
const solvers = @import("solver");
const root = @import("../types.zig");
const combinePlanes = @import("../Circuit.zig").combinePlanes;
const Waveform = @import("types.zig").Waveform;
const krylov = @import("krylov.zig");
const exprb = @import("exprb.zig");
/// The waveform rows `run` reserves up front (core/validate.zig, which query
/// validation shares).
const estPoints = @import("core").validate.matexEstPoints;

const Solver = solvers.direct.Solver;

/// `.matex` query options, defined in core/query.zig.
pub const Options = @import("core").query.Matex;
/// The plot's name in every result `run` publishes.
pub const plotname = "MATEX Transient Analysis";
/// The scale column's name, column 0 of every row `run` publishes.
pub const scale = "time";

/// Private implementation access for the analysis test suite.
pub const test_access = if (@import("builtin").is_test) .{
    .denseMatMul = krylov.denseMatMul,
    .expmSmall = krylov.expmSmall,
    .cscMulVec = krylov.cscMulVec,
    .runCounted = exprb.runCounted,
    .Counts = exprb.Counts,
} else {};

/// Spots and step starts closer than this, in seconds, are one time.
pub const spot_merge_s = 1e-18;

/// Most steps one run takes: a runaway guard, past any real spot count.
const steps_max = 10_000_000;
/// Most source breakpoints `collectTransitionSpots` walks.
const spots_max = 100_000;
/// A step shorter than this, in seconds, ends the march.
const step_min_s = 1e-30;

/// Returns the march from ctx.x_op as point-major rows (time, probes...) in
/// `ctx.allocator`. A linear circuit takes the piecewise-linear source
/// integral (MATEX eq. 5), stepping to each transition spot or
/// h_output_cap; any other goes to `exprb.run`, whose errors it adds.
/// Fails with error.EmptyCircuit for n = 0; error.MatexDidNotConverge when
/// Arnoldi reaches `m_max` without converging, expm meets an inf, a step
/// comes out non-finite, or the march ends short of t_stop; error.Singular from the dense LU of H_m (a DAE of
/// index above 1); and the sparse solver's errors from factoring G or
/// C + gamma*G.
pub fn run(ctx: *const root.RunCtx, opts: Options) !root.Result {
    const ckt = ctx.circuit;
    if (ckt.n == 0) return error.EmptyCircuit;
    // The march integrates C x' + G x = b with G and C taken once, at the
    // operating point: a stamp that moves with x has no such form.
    for (ckt.batches) |b| if (!affine(b)) return exprb.run(ctx, opts);
    const n: usize = ckt.n;
    const nn: u32 = ckt.n;
    assert(ctx.x_op.len >= n);
    // `ctx.allocator` holds only the Result. The fixed-size work buffers share
    // one lifetime and one arena; the solvers use scratch directly so their
    // frees are real.
    var work = std.heap.ArenaAllocator.init(ctx.scratch_allocator);
    defer work.deinit();
    const arena = work.allocator();

    const gamma = opts.gamma orelse opts.t_stop / 1000.0;
    const h_cap = opts.h_output_cap orelse opts.t_stop / 200.0;
    // A Krylov subspace of R^n has at most n dimensions, and the step update
    // reuses the n-long arnoldi_tmp1 as an m-long dense RHS, so m <= n is
    // also a memory-safety bound.
    const m_max = @min(opts.m_max, nn);

    const x = try arena.dupe(f64, ctx.x_op[0..n]);
    // One eval fills the G and C planes.
    try ckt.computeBaseline();
    ckt.eval(x, 0);

    // Factor (C + gamma*G) once for the whole run; the extra slot is the
    // ground-stamp trash slot.
    const nnz: usize = ckt.nnz;
    const combined_vals = try arena.alloc(f64, nnz + 1);
    if (ckt.has_charge)
        combinePlanes(combined_vals[0..nnz], ckt.c_vals[0..nnz], ckt.g_vals[0..nnz], gamma)
    else
        num.scale(combined_vals[0..nnz], gamma, ckt.g_vals[0..nnz]);
    combined_vals[nnz] = 0;
    var slv = try Solver.init(ctx.scratch_allocator, nn, ckt.col_ptr, ckt.row_idx, ckt.bbd, ckt.knobs.lu);
    defer slv.deinit();
    try slv.factor(combined_vals, ckt.solver_execution);

    // G alone carries the particular solution: the source terms of eq. 5
    // are A^-1 C^-1 b = -G^-1 b and A^-2 C^-1 b = G^-1 C G^-1 b.
    var slv_g = try Solver.init(ctx.scratch_allocator, nn, ckt.col_ptr, ckt.row_idx, ckt.bbd, ckt.knobs.lu);
    defer slv_g.deinit();
    try slv_g.factor(ckt.g_vals, ckt.solver_execution);

    // The C plane for the Arnoldi matvec, saved because later evals
    // overwrite the planes.
    const c_vals = try arena.alloc(f64, nnz + 1);
    if (ckt.has_charge) @memcpy(c_vals[0..nnz], ckt.c_vals[0..nnz]) else @memset(c_vals[0..nnz], 0);

    const spots = try collectTransitionSpots(arena, ckt, opts.t_stop);
    const work_k = try krylov.Work.init(arena, nn, m_max);
    const op: krylov.Operator = .{ .n = nn, .col_ptr = ckt.col_ptr, .row_idx = ckt.row_idx, .c_vals = c_vals, .slv = &slv, .gamma = gamma, .krylov_tol = opts.krylov_tol };
    var b_t = try arena.alloc(f64, n); // b(t)
    var b_th = try arena.alloc(f64, n); // b(t+h)
    var ainv_bt = try arena.alloc(f64, n); // A^-1 b(t)
    var ainv_bth = try arena.alloc(f64, n); // A^-1 b(t+h)
    const ainv2_db = try arena.alloc(f64, n); // A^-2 (b(t+h) - b(t))/h
    const db = try arena.alloc(f64, n); // (b(t+h) - b(t))/h
    const pwl_tmp = try arena.alloc(f64, n);
    const v_vec = try arena.alloc(f64, n); // the vector to exponentiate
    const x_new = try arena.alloc(f64, n);

    // Recorded straight into the results arena; the Result borrows it.
    var wf = try Waveform.init(ctx.allocator, @intCast(ctx.probes.len), estPoints(opts));
    errdefer wf.deinit();
    try wf.record(0, x, ctx.probes);

    var t: f64 = 0;
    var spot: usize = 0;
    var steps: u32 = 0;
    while (t < opts.t_stop and steps < steps_max) : (steps += 1) {
        if (steps != 0) try ckt.checkpoint(.{ .phase = .transient, .completed = steps });
        // h: the distance to the next transition spot, capped.
        var h = opts.t_stop - t;
        while (spot < spots.len and spots[spot] <= t + spot_merge_s) : (spot += 1) {}
        if (spot < spots.len) h = @min(h, spots[spot] - t);
        h = @min(h, h_cap);
        if (h < step_min_s) break;
        if (t + h > opts.t_stop) h = opts.t_stop - t;

        // After the first step b(t) and A^-1 b(t) are last step's b(t+h)
        // terms, swapped in below: evalSourceRhs is a pure function of t.
        if (steps == 0) {
            evalSourceRhs(ckt, t, b_t);
            negGinvMul(&slv_g, b_t, ainv_bt);
        }
        evalSourceRhs(ckt, t + h, b_th);

        // MATEX eq. 5, the exact update for piecewise-linear sources:
        //   x(t+h) = expm(hA) [x(t) + A^-1 b(t) + A^-2 db]
        //          - A^-1 b(t+h) - A^-2 db,     db = (b(t+h) - b(t))/h
        const inv_h = 1.0 / h;
        for (db, b_t, b_th) |*d, bt, bth| d.* = inv_h * (bth - bt);
        negGinvMul(&slv_g, b_th, ainv_bth);
        // A^-2 db = -G^-1 C (-G^-1 db); db is free scratch after this.
        negGinvMul(&slv_g, db, pwl_tmp);
        krylov.cscMulVec(nn, ckt.col_ptr, ckt.row_idx, c_vals, pwl_tmp, db);
        negGinvMul(&slv_g, db, ainv2_db);
        for (v_vec, x, ainv_bt, ainv2_db) |*v, xv, a1, a2| v.* = xv + a1 + a2;

        _ = try krylov.expApply(op, work_k, v_vec, h, pwl_tmp, db, x_new);
        // Subtract the correction terms A^-1 b(t+h) + A^-2 db.
        for (x_new, ainv_bth, ainv2_db) |*xv, a1, a2| xv.* = xv.* - a1 - a2;
        // A non-finite step is a failed step, not a waveform (#51); NaN and
        // inf propagate through the sum.
        if (!std.math.isFinite(num.sum(x_new))) return error.MatexDidNotConverge;
        num.copySimd(x, x_new);
        t += h;
        std.mem.swap([]f64, &b_t, &b_th);
        std.mem.swap([]f64, &ainv_bt, &ainv_bth);
        try wf.record(t, x, ctx.probes);
    }
    assert(wf.len == steps + 1);
    // The loop also ends on its runaway guard and on a step under
    // `step_min_s`; either leaves t short of t_stop by a real distance.
    if (!(opts.t_stop - t < step_min_s)) return error.MatexDidNotConverge;

    return .{
        .plotname = plotname,
        .varnames = try root.probeNames(ctx, scale),
        .is_complex = false,
        .npoints = wf.len,
        .data = wf.data(),
    };
}

/// Source breakpoints in (0, t_stop], sorted, with t_stop appended and
/// points closer than `spot_merge_s` merged. Allocated on `arena`.
pub fn collectTransitionSpots(arena: std.mem.Allocator, ckt: *root.Circuit, t_stop: f64) ![]f64 {
    assert(t_stop > 0);
    var spots: std.ArrayList(f64) = .empty;
    defer spots.deinit(arena);
    var t: f64 = 0;
    var iters: u32 = 0;
    while (t < t_stop and iters < spots_max) : (iters += 1) {
        const bp = ckt.nextBreakpoint(t) orelse break;
        if (bp > t_stop) break;
        try spots.append(arena, bp);
        t = bp;
    }
    try spots.append(arena, t_stop);

    const items = try spots.toOwnedSlice(arena);
    std.mem.sort(f64, items, {}, std.sort.asc(f64));
    var write: usize = 0;
    for (items, 0..) |v, i| {
        if (i == 0 or v - items[write - 1] > spot_merge_s) {
            items[write] = v;
            write += 1;
        }
    }
    assert(write >= 1);
    return items[0..write];
}

/// b(t) = B*u(t) for C x' + G x = b: the negated rhs plane (the residual
/// current I(x) = G x - b) of an eval at x = 0, so only sources contribute.
/// Sets the transient phase, since a SIN/PULSE/PWL card only follows its
/// waveform under `analysis("tran")` (§4.6.1).
pub fn evalSourceRhs(ckt: *root.Circuit, t: f64, b_out: []f64) void {
    assert(b_out.len == ckt.n);
    // b_out doubles as the zero state vector; the eval result overwrites it.
    num.zeroSimd(b_out);
    ckt.setSimState(.{ .t = t, .kind = .tran });
    ckt.eval(b_out, t);
    num.scale(b_out, -1.0, ckt.rhs[0..b_out.len]);
}

// ---- private ----

/// Whether batch `b`'s stamp is affine in x with no memory: its Jacobian is
/// constant (declared so, or its evaluation reads no derivative lane, as a
/// source's does not), it keeps no delay history and runs no digital
/// engine. A batch that cannot say counts as not affine.
fn affine(b: abi.Batch) bool {
    if (b.digital or b.hooks.commit_state != null) return false;
    if (b.has_const_jacobian) return true;
    const counts = (b.hooks.derivative_counts orelse return false)(b.ctx);
    assert(counts.narrow_lanes <= counts.wide_lanes);
    assert(counts.wide_lanes <= b.n_u);
    return counts.wide_lanes == 0;
}

/// dest = -G^-1 v, which is A^-1 (C^-1 v) for A = -C^-1 G. C^-1 never
/// appears, so a singular C (algebraic MNA rows) is fine; G must be regular.
/// `v` and `dest` must not alias.
fn negGinvMul(slv_g: *Solver, v: []const f64, dest: []f64) void {
    assert(v.len == dest.len);
    assert(v.ptr != dest.ptr);
    slv_g.solve(v, dest);
    num.scale(dest, -1.0, dest);
}
