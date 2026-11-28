//! Stale-factor Newton linear solves, `ESPICE_SOLVER=reuse`: the assembled
//! matrix of one Newton iteration and its residual in, the step
//! dx = -A^-1 F out, solved by GMRES on the exact assembled A (a sparse
//! product over the CSC values, no device evaluation) right-preconditioned
//! by the newest LU factorization, whatever values it was computed from.
//! A refactor runs only when the factors are missing or changed hands, the
//! previous solve was slow, or this one misses the certificate; then the
//! same iteration solves directly. In exact arithmetic a change of rank k
//! since the factor ends GMRES in at most k + 1 steps (k from the stale
//! solve as start).
//!
//! The certificate is the LU tests' own: LAPACK's scaled residual
//! ||b - A x||_inf / (||A||_inf ||x||_inf n eps) <= 30 (LAWN 41,
//! `src/solver/tests.zig` `lawnRatio`), recomputed from A after GMRES.
//! Cites Saad and Schultz (GMRES, right preconditioning), Li and Shi,
//! DATE 2005 (the previous LU as the transient GMRES preconditioner).
//!
//! Contents:
//! - `pub const refactor_iters: u32 = 10`
//! - `pub const iter_cap: u32 = 30`
//! - `pub const accept_ratio: f64 = 30`
//! - `pub const target_ratio: f64 = 1`
//! - `pub const alpha_cap: u32 = 4096`
//! - `pub const Why = enum`
//! - `pub const Stats = struct`
//!   - `pub fn print(s: *const Stats) void`
//! - `pub const Outcome = struct`
//! - `pub const LuCost = struct`
//! - `pub const Reuse = struct`
//!   - `pub fn init(gpa: Allocator, n: u32, track_alphas: bool) Allocator.Error!Reuse`
//!   - `pub fn deinit(self: *Reuse, gpa: Allocator) void`
//!   - `pub fn step(self: *Reuse, slv: *direct.Solver, vals: []const f64, rhs: []const f64, dx: []f64, execution: num.Execution, alpha: ?f64) direct.FactorError!void`
//!   - `pub fn solveStale(self: *Reuse, slv: *direct.Solver, vals: []const f64, b: []const f64, x: []f64) Outcome`
//!   - `pub fn alphas(self: *const Reuse) []const u64`
//!     - `pub fn matvec(op: *const @This(), v: []const f64, w: []f64) void`
//!     - `pub fn precond(op: *@This(), r: []f64) void`
//! - `pub fn alphaOf(hook: anytype) ?f64`
//! - `pub fn luCost(slv: *direct.Solver) ?LuCost`

const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const num = @import("core").numerics;
const direct = @import("direct.zig");
const Gmres = @import("gmres.zig").Gmres;

/// A solve that took more Arnoldi steps than this makes the next one
/// refactor first. A step costs about nnz(A) + nnz(L+U) multiply-adds
/// plus its Gram-Schmidt row, so past ten the steps cost more than a
/// refactor on any factor whose refactor-to-size ratio is under 20.
pub const refactor_iters: u32 = 10;

/// Arnoldi steps one solve may take (one GMRES cycle, no restart); a solve
/// that misses the target in that many refactors and solves directly.
/// Also the restart depth, so the basis holds (iter_cap + 1) n doubles.
pub const iter_cap: u32 = 30;

/// LAPACK's bar on the scaled residual (LAWN 41 THRESH): a GMRES answer
/// above it is refused and the iteration solves directly.
pub const accept_ratio: f64 = 30;

/// The scaled residual GMRES aims for, what a fresh LU solve typically
/// reaches; the margin to `accept_ratio` absorbs GMRES's estimate.
pub const target_ratio: f64 = 1;

/// Distinct alpha values `Stats` tracks under `ZP_REUSE_STATS`; past it
/// the count saturates.
pub const alpha_cap: u32 = 4096;

/// Why a solve refactored.
pub const Why = enum(u2) {
    /// No usable factorization (first solve, after a reset or a failure).
    none,
    /// The factors changed hands since this path's last factor: another
    /// caller factored or reset the solver (its `gen` moved).
    epoch,
    /// The previous Krylov solve took more than `refactor_iters` steps.
    slow,
    /// This solve missed the certificate within `iter_cap` steps.
    fallback,
};

/// Counters of one workspace, printed by `ZP_REUSE_STATS`.
pub const Stats = struct {
    /// Factorizations that did work (a bypass of equal values is not one).
    refactors: u64 = 0,
    /// `refactors` by `Why`.
    why: [4]u64 = @splat(0),
    /// Solves on factors of exactly this matrix.
    direct_solves: u64 = 0,
    krylov_solves: u64 = 0,
    /// Arnoldi steps over every Krylov solve, and the most in one.
    krylov_iters: u64 = 0,
    krylov_iters_max: u32 = 0,
    /// Sparse products with A, the certificate's included.
    matvecs: u64 = 0,
    /// Krylov solves that missed the certificate (each then refactored).
    fallbacks: u64 = 0,
    /// Solves whose alpha (the hook's G + alpha C weight) differs from the
    /// previous solve's.
    alpha_changes: u64 = 0,
    /// Refactors whose alpha differs from the replaced factor's.
    refactors_new_alpha: u64 = 0,
    /// Krylov solves accepted at an alpha the factor was not built at.
    krylov_new_alpha: u64 = 0,
    /// Distinct alpha values seen, saturating at `alpha_cap`.
    distinct_alphas: u32 = 0,
    /// Solves whose alpha sits on another quarter-octave rung,
    /// round(4 log2 alpha), than the previous solve's: the alpha changes
    /// left if every step snapped to a 2^(1/4) ladder.
    rung_changes: u64 = 0,
    /// `luCost` of the newest factor: refactor multiply-adds and |L+U|.
    lu_flops: u64 = 0,
    lu_nnz: u64 = 0,
    a_nnz: u64 = 0,

    /// One `reuse-stats:` line on stderr.
    pub fn print(s: *const Stats) void {
        const mean = if (s.krylov_solves > 0) @as(f64, @floatFromInt(s.krylov_iters)) / @as(f64, @floatFromInt(s.krylov_solves)) else 0;
        std.debug.print("reuse-stats: refactors={d} why[none={d} epoch={d} slow={d} fallback={d}] direct_solves={d} krylov_solves={d} krylov_iters={d} mean={d:.3} max={d} matvecs={d} fallbacks={d} alpha_changes={d} rung_changes={d} distinct_alphas={d} refactors_new_alpha={d} krylov_new_alpha={d} lu_flops={d} lu_nnz={d} a_nnz={d}\n", .{
            s.refactors,     s.why[0],          s.why[1],        s.why[2],             s.why[3],               s.direct_solves, s.krylov_solves,
            s.krylov_iters,  mean,              s.krylov_iters_max, s.matvecs,         s.fallbacks,            s.alpha_changes, s.rung_changes, s.distinct_alphas,
            s.refactors_new_alpha, s.krylov_new_alpha, s.lu_flops, s.lu_nnz,           s.a_nnz,
        });
    }
};

/// One stale-factor solve: Arnoldi steps, the certificate's ratio, and
/// whether it met `accept_ratio`.
pub const Outcome = struct { iterations: u32, ratio: f64, ok: bool };

/// The work of one factor: `flops` multiply-adds per refactor (the
/// census's sum over U entries of their L column, plus the divisions) and
/// `lu_nnz` = nnz(L) + nnz(U) + n, the multiply-adds of one solve.
pub const LuCost = struct { flops: u64, lu_nnz: u64 };

/// The stale-factor solver's scratch and policy state; the direct solver it
/// preconditions with stays the workspace's.
pub const Reuse = struct {
    gmres: Gmres,
    /// 3n: the right-hand side b = -F, the residual, the row sums of |A|.
    buf: []f64,
    /// Open-addressed set of alpha bit patterns (`alpha_cap`), empty when
    /// not tracking; `empty` marks a free slot.
    alpha_set: []u64,
    /// `slv.gen` right after this path's last factor.
    gen: u32 = 0,
    /// This path has factored since `init` and nothing failed since.
    owned: bool = false,
    /// Arnoldi steps of the previous solve; 0 after a direct one.
    last_iters: u32 = 0,
    /// A solve that took more steps than this refactors the next one:
    /// `refactor_iters`, raised to measure the policy (at most `iter_cap`).
    refactor_after: u32 = refactor_iters,
    factor_alpha: ?f64 = null,
    last_alpha: ?f64 = null,
    stats: Stats = .{},

    /// The only allocation: the GMRES basis and three n-vectors, plus the
    /// alpha set when `track_alphas`. Asserts n > 0. Free with `deinit`.
    pub fn init(gpa: Allocator, n: u32, track_alphas: bool) Allocator.Error!Reuse {
        assert(n > 0);
        var g = try Gmres.init(gpa, n, @min(iter_cap, n));
        errdefer g.deinit(gpa);
        const buf = try gpa.alloc(f64, 3 * @as(usize, n));
        errdefer gpa.free(buf);
        const set = try gpa.alloc(u64, if (track_alphas) alpha_cap else 0);
        @memset(set, empty);
        return .{ .gmres = g, .buf = buf, .alpha_set = set };
    }

    /// Frees what `init` allocated; `gpa` must be the same.
    pub fn deinit(self: *Reuse, gpa: Allocator) void {
        self.gmres.deinit(gpa);
        gpa.free(self.buf);
        gpa.free(self.alpha_set);
        self.* = undefined;
    }

    /// dx = -A^-1 rhs for A = `vals` on `slv`'s pattern: a direct solve when
    /// the factors are this A's or a refactor is due (`Why`), else GMRES on
    /// the stale factors, falling back to refactor and direct solve when
    /// it misses the certificate. `alpha` is the hook's G + alpha C weight,
    /// for the counters only. Fails as `slv.factor` does, leaving no
    /// factors. Allocates nothing past the solver's own full factor.
    /// Asserts that the slices hold n (vals nnz) entries.
    pub fn step(self: *Reuse, slv: *direct.Solver, vals: []const f64, rhs: []const f64, dx: []f64, execution: num.Execution, alpha: ?f64) direct.FactorError!void {
        const n: usize = slv.n;
        assert(rhs.len >= n and dx.len >= n);
        assert(vals.len >= slv.col_ptr[n]);
        self.countAlpha(alpha);
        const due: ?Why = if (!slv.factored) .none else if (!self.owned or slv.gen != self.gen) .epoch else if (self.last_iters > self.refactor_after) .slow else null;
        if (due) |why| return self.refactorSolve(slv, vals, rhs, dx, execution, why, alpha);
        if (slv.unchanged(vals)) {
            slv.solveNeg(rhs, dx);
            self.stats.direct_solves += 1;
            self.last_iters = 0;
            return;
        }
        const b = self.buf[0..n];
        num.scale(b, -1, rhs[0..n]);
        const out = self.solveStale(slv, vals, b, dx[0..n]);
        if (out.ok) {
            self.last_iters = out.iterations;
            if (alpha != null and !sameAlpha(alpha, self.factor_alpha)) self.stats.krylov_new_alpha += 1;
            return;
        }
        self.stats.fallbacks += 1;
        return self.refactorSolve(slv, vals, rhs, dx, execution, .fallback, alpha);
    }

    /// x = A^-1 b by one GMRES cycle of at most `iter_cap` steps on A =
    /// `vals`, right-preconditioned by `slv`'s factors and started from
    /// their solve, then the certificate from A. Never refactors. `b` may
    /// be the first n of the scratch (as `step` passes it), never `x` or
    /// the rest of it. Asserts that `slv` is
    /// factored and the slices hold n entries.
    pub fn solveStale(self: *Reuse, slv: *direct.Solver, vals: []const f64, b: []const f64, x: []f64) Outcome {
        const n: usize = slv.n;
        assert(slv.factored);
        assert(b.len >= n and x.len >= n);
        assert(self.gmres.n == n);
        const r = self.buf[n..][0..n];
        const rows = self.buf[2 * n ..][0..n];
        var op: Op = .{ .slv = slv, .vals = vals };
        // ||A||_inf, for the GMRES target and the certificate.
        @memset(rows, 0);
        for (0..n) |j| for (slv.col_ptr[j]..slv.col_ptr[j + 1]) |p| {
            rows[slv.row_idx[p]] += @abs(vals[p]);
        };
        const a_norm = num.normInf(rows);
        slv.solve(b[0..n], x[0..n]);
        // ||r||_2 <= target * ||A|| ||x0|| n eps bounds the scaled residual
        // at x near the stale solve x0 by `target_ratio`.
        const nf: f64 = @floatFromInt(n);
        const b_norm = num.norm2(b[0..n]);
        const goal = target_ratio * a_norm * num.normInf(x[0..n]) * nf * std.math.floatEps(f64);
        const tol = if (b_norm > 0) goal / b_norm else 0;
        const res = self.gmres.solve(&op, b[0..n], x[0..n], tol, 0);
        assert(res.iterations <= self.gmres.m);
        const ratio = certificate(slv, vals, b[0..n], x[0..n], r, a_norm);
        op.count += 1;
        self.stats.krylov_solves += 1;
        self.stats.krylov_iters += res.iterations;
        self.stats.krylov_iters_max = @max(self.stats.krylov_iters_max, res.iterations);
        self.stats.matvecs += op.count;
        // A NaN ratio compares false and fails.
        return .{ .iterations = res.iterations, .ratio = ratio, .ok = ratio <= accept_ratio };
    }

    /// The distinct alpha bit patterns seen, in table order, `empty`
    /// (all ones) in the free slots; empty unless tracking.
    pub fn alphas(self: *const Reuse) []const u64 {
        return self.alpha_set;
    }

    // ---- private ----

    const empty: u64 = std.math.maxInt(u64);

    /// GMRES's operator: w = A v on the assembled values, and the stale
    /// factors as M^-1.
    const Op = struct {
        slv: *direct.Solver,
        vals: []const f64,
        count: u64 = 0,

        /// w = A v over the CSC pattern.
        pub fn matvec(op: *@This(), v: []const f64, w: []f64) void {
            spmv(op.slv, op.vals, v, w);
            op.count += 1;
        }

        /// r = M^-1 r with the stale factors.
        pub fn precond(op: *@This(), r: []f64) void {
            op.slv.solve(r, r);
        }
    };

    fn refactorSolve(self: *Reuse, slv: *direct.Solver, vals: []const f64, rhs: []const f64, dx: []f64, execution: num.Execution, why: Why, alpha: ?f64) direct.FactorError!void {
        const gen = slv.gen;
        const was = slv.factored;
        self.owned = false;
        try slv.factor(vals, execution);
        assert(slv.factored);
        // A bypass (equal values) left `gen` and did no work.
        if (!was or slv.gen != gen) {
            self.stats.refactors += 1;
            self.stats.why[@intFromEnum(why)] += 1;
            if (alpha != null and !sameAlpha(alpha, self.factor_alpha)) self.stats.refactors_new_alpha += 1;
            if (luCost(slv)) |c| {
                self.stats.lu_flops = c.flops;
                self.stats.lu_nnz = c.lu_nnz;
            }
            self.stats.a_nnz = slv.col_ptr[slv.n];
        }
        self.owned = true;
        self.gen = slv.gen;
        self.factor_alpha = alpha;
        self.last_iters = 0;
        slv.solveNeg(rhs, dx);
        self.stats.direct_solves += 1;
    }

    /// Counts an alpha change and a new distinct value (bounded probe).
    fn countAlpha(self: *Reuse, alpha: ?f64) void {
        if (!sameAlpha(alpha, self.last_alpha)) self.stats.alpha_changes += 1;
        if (rung(alpha) != rung(self.last_alpha)) self.stats.rung_changes += 1;
        self.last_alpha = alpha;
        const a = alpha orelse return;
        const set = self.alpha_set;
        if (set.len == 0) return;
        const key: u64 = @bitCast(a);
        if (key == empty) return;
        var i: usize = @intCast((key *% 0x9E3779B97F4A7C15) % set.len);
        for (0..set.len) |_| {
            if (set[i] == key) return;
            if (set[i] == empty) {
                set[i] = key;
                self.stats.distinct_alphas += 1;
                return;
            }
            i = (i + 1) % set.len;
        }
    }
};

comptime {
    assert(@sizeOf(Why) == 1);
    assert(iter_cap > refactor_iters);
}

/// The G + alpha C weight of a transient companion hook: its `c.ag0` when
/// the hook carries charge (`integrator.Hook`), null for any other hook.
/// Read for `Stats` only; the solve never depends on it.
pub fn alphaOf(hook: anytype) ?f64 {
    const P = @TypeOf(hook);
    const H = if (@typeInfo(P) == .pointer) @typeInfo(P).pointer.child else P;
    if (comptime @typeInfo(H) != .@"struct") return null;
    if (comptime !(@hasField(H, "c") and @hasField(H, "has_charge"))) return null;
    if (comptime !@hasField(@FieldType(H, "c"), "ag0")) return null;
    return if (hook.has_charge) hook.c.ag0 else null;
}

/// `LuCost` of `slv`'s live factor: the general LU's census counts, or
/// Thomas's 2n and 3n; null for a BBD engine or no factor.
pub fn luCost(slv: *direct.Solver) ?LuCost {
    if (!slv.factored) return null;
    return switch (slv.engine) {
        .lu => |*lu| blk: {
            var flops: u64 = lu.lx.items.len;
            for (lu.ui.items) |i| flops += lu.lp[i + 1] - lu.lp[i];
            break :blk .{ .flops = flops, .lu_nnz = lu.lx.items.len + lu.ux.items.len + lu.n };
        },
        .tri => .{ .flops = 2 * @as(u64, slv.n), .lu_nnz = 3 * @as(u64, slv.n) },
        .bbd => null,
    };
}

// ---- private ----

/// round(4 log2 alpha), saturated; maxInt for none or a non-positive alpha.
fn rung(alpha: ?f64) i32 {
    const a = alpha orelse return std.math.maxInt(i32);
    if (!(a > 0)) return std.math.maxInt(i32);
    return @intFromFloat(std.math.clamp(@round(4 * std.math.log2(a)), -4096, 4096));
}

fn sameAlpha(a: ?f64, b: ?f64) bool {
    if (a == null or b == null) return a == null and b == null;
    return @as(u64, @bitCast(a.?)) == @as(u64, @bitCast(b.?));
}

/// w = A v, A the CSC values on `slv`'s pattern.
fn spmv(slv: *const direct.Solver, vals: []const f64, v: []const f64, w: []f64) void {
    const n: usize = slv.n;
    assert(v.len >= n and w.len >= n);
    @memset(w[0..n], 0);
    for (0..n) |j| {
        const vj = v[j];
        for (slv.col_ptr[j]..slv.col_ptr[j + 1]) |p| w[slv.row_idx[p]] += vals[p] * vj;
    }
}

/// r = b - A x and LAPACK's scaled residual ||r||_inf / (||A||_inf
/// ||x||_inf n eps); 0 for an exact r, NaN or inf for a non-finite one.
fn certificate(slv: *const direct.Solver, vals: []const f64, b: []const f64, x: []const f64, r: []f64, a_norm: f64) f64 {
    const n: usize = slv.n;
    assert(b.len == n and x.len == n and r.len == n);
    spmv(slv, vals, x, r);
    num.sub(r, b, r);
    const r_norm = num.normInf(r);
    if (r_norm == 0) return 0;
    const nf: f64 = @floatFromInt(n);
    return r_norm / (a_norm * num.normInf(x) * nf * std.math.floatEps(f64));
}
