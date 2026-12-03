//! The R-MATEX matrix-exponential kernel both `.matex` paths share: a
//! vector z and a step h in, expm(hA) z out for A = -C^-1 G, through
//! Arnoldi on the shift-inverted operator S = (C + gamma*G)^-1 C. A singular
//! C is fine: starting the space at S z drops the algebraic components,
//! which expm(hA) sends to zero. The linear path (matex.zig) and the
//! exponential Rosenbrock path (exprb.zig) call the same code, so a linear
//! circuit's numbers do not depend on which file drives the march.
//! Cites: the MATEX paper's rational-Krylov construction, expokit's
//! breakdown tolerance, #51 and #125.
//!
//! Contents:
//! - `pub const Work = struct` (`init`): the Arnoldi basis, H and the expm scratch
//! - `pub const Operator = struct`: C, the factored C + gamma*G, gamma and the posterior tolerance
//! - `pub fn expApply(op: Operator, w: Work, z: []const f64, h: f64, cz: []f64, start: []f64, out: []f64) !u32`
//! - `pub fn cscMulVec(n: u32, col_ptr: []const u32, row_idx: []const u32, vals: []const f64, x: []const f64, y: []f64) void`
//! - `pub fn expmSmall(m: usize, H: []f64, out: []f64, scratch: []f64, piv_buf: []u32) bool`
//! - `pub fn denseMatMul(m: usize, A: []const f64, B: []const f64, C: []f64) void`

const std = @import("std");
const assert = std.debug.assert;
const num = @import("core").numerics;
const solvers = @import("solver");

const dense_lu = solvers.dense_lu;
const Solver = solvers.direct.Solver;

/// The Arnoldi basis, H and expm scratch for subspaces up to `m_max`, sized
/// once per run on the caller's arena.
pub const Work = struct {
    m_max: u32,
    /// n x (m_max + 1), column-major.
    basis: []f64,
    /// m_max x m_max plus one row: the last non-breakdown Arnoldi
    /// iteration stores the subdiagonal at H[m_max*m_max + m_max-1], which
    /// nothing reads.
    h_mat: []f64,
    /// max(n, 7*m_max^2): doubles as `posteriorOk`'s expm scratch.
    tmp1: []f64,
    tmp2: []f64,
    piv: []u32,
    expm_scratch: []f64,
    expm_out: []f64,
    /// m_max^2 plus m_max for u = H_m^-1 e1 past the m x m block.
    h_copy: []f64,
    /// 8*m_max^2 + 2*m_max: `exactPosterior`'s H_m copy, inverse, expm,
    /// expm scratch and u, read only under a `Posterior` tolerance.
    post: []f64,

    /// Allocates every buffer on `arena` for an n-unknown circuit and
    /// subspaces up to `m_max`. Asserts a nonempty circuit and m_max <= n:
    /// the space cannot outgrow R^n.
    pub fn init(arena: std.mem.Allocator, n: u32, m_max: u32) std.mem.Allocator.Error!Work {
        assert(n > 0);
        assert(m_max <= n);
        const nn: usize = n;
        const mm: usize = m_max;
        const h_size = mm * mm;
        return .{
            .m_max = m_max,
            .basis = try arena.alloc(f64, nn * (mm + 1)),
            .h_mat = try arena.alloc(f64, h_size + mm),
            .tmp1 = try arena.alloc(f64, @max(nn, 7 * h_size)),
            .tmp2 = try arena.alloc(f64, nn),
            .piv = try arena.alloc(u32, mm),
            .expm_scratch = try arena.alloc(f64, @max(5 * h_size, 1)),
            .expm_out = try arena.alloc(f64, h_size),
            .h_copy = try arena.alloc(f64, h_size + mm),
            .post = try arena.alloc(f64, 8 * h_size + 2 * mm),
        };
    }
};

/// The shift-inverted operator S = (C + gamma*G)^-1 C: C's CSC values and
/// the factored C + gamma*G, both borrowed for the call.
pub const Operator = struct {
    n: u32,
    col_ptr: []const u32,
    row_idx: []const u32,
    c_vals: []const f64,
    slv: *Solver,
    gamma: f64,
    /// Arnoldi's posterior tolerance (`Matex.krylov_tol`).
    krylov_tol: f64,
    /// Null: the shift-inverted posterior (`posteriorOk`), the linear
    /// path's. Otherwise each unknown's absolute error bound, which the
    /// space must meet under `exactPosterior`.
    tol_vec: ?[]const f64 = null,
};

/// A finite f64 is below 2^1024, so 1025 halvings bring it under 0.5.
const halvings_max = 1025;
/// An Arnoldi step whose new direction is below this share of ||S v_j||
/// is near breakdown: its basis vector carries round-off amplified by more
/// than 1e4, and `arnoldi` asks `exactPosterior` before going on.
const near_breakdown_rel = 1e-4;

const W = std.simd.suggestVectorLength(f64) orelse 8;
const V = @Vector(W, f64);

/// One Arnoldi run's outcome.
const ArnoldiResult = struct {
    /// Krylov dimension reached; 0 when v is zero.
    m: u32,
    /// ||v||.
    beta: f64,
    /// Lucky breakdown or an accepted posterior; false when m_max was hit
    /// first, which fails the step (`Options.m_max`).
    converged: bool,
};

/// `exactPosterior`'s inputs: the shift, each unknown's bound, and its
/// scratch (`Work.post`).
const Exact = struct { gamma: f64, tol_vec: []const f64, scratch: []f64 };

/// Writes expm(hA) z into `out` and returns the Krylov dimension it took
/// (0 for an S z of zero). `cz` and `start` are n-long scratch the call
/// overwrites. Fails with error.MatexDidNotConverge when Arnoldi reaches
/// `m_max` without converging or expm meets an inf, and error.Singular from
/// the dense LU of H_m (a DAE of index above 1). Asserts that z, out and
/// the scratch hold n entries and that `out` aliases neither scratch.
pub fn expApply(op: Operator, w: Work, z: []const f64, h: f64, cz: []f64, start: []f64, out: []f64) !u32 {
    const n: usize = op.n;
    assert(z.len >= n and out.len >= n and cz.len >= n and start.len >= n);
    assert(out.ptr != cz.ptr and out.ptr != start.ptr);
    const mm: usize = w.m_max;
    // expm(hA) z = g(S) S z for S = (C + gamma*G)^-1 C, the
    // shift-inverted operator, and g(mu) = exp((h/gamma)(1 - 1/mu)) / mu.
    // Starting the Krylov space at S z drops the algebraic (mu = 0)
    // components, which expm(hA) sends to zero, so H_m stays regular.
    cscMulVec(op.n, op.col_ptr, op.row_idx, op.c_vals, z, cz);
    op.slv.solve(cz, start);
    const exact: ?Exact = if (op.tol_vec) |tv| .{ .gamma = op.gamma, .tol_vec = tv, .scratch = w.post } else null;
    const ar = arnoldi(op.n, start, op.slv, op.col_ptr, op.row_idx, op.c_vals, w.basis, w.h_mat, w.m_max, h, op.krylov_tol, w.tmp1, w.tmp2, w.piv, exact);
    if (!ar.converged) return error.MatexDidNotConverge;
    if (ar.m == 0) {
        // Zero vector: nothing to propagate.
        num.zeroSimd(out[0..n]);
        return 0;
    }
    const m: usize = ar.m;
    const msq = m * m;
    const h_copy = w.h_copy;
    const tmp1 = w.tmp1;
    for (0..m) |i| num.copySimd(h_copy[i * m ..][0..m], w.h_mat[i * mm ..][0..m]);
    // H_m approximates (C + gamma*G)^-1 C, so hA maps to
    // T = (h/gamma)(I - H_m^-1) and expm(hA) v ~ beta V_m expm(T) e1.
    // ponytail: inverts H_m by dense LU; fine at Krylov sizes.
    const h_inv = w.expm_out[0..msq];
    // Singular only for a DAE of index > 1, which this path cannot
    // integrate.
    try dense_lu.factorize(m, h_copy[0..msq], w.piv[0..m]);
    for (0..m) |j| {
        num.zeroSimd(tmp1[0..m]);
        tmp1[j] = 1.0;
        dense_lu.solveFactored(m, h_copy[0..msq], w.piv[0..m], tmp1[0..m], tmp1[0..m]);
        for (0..m) |i| h_inv[i * m + j] = tmp1[i];
    }
    // u = H_m^-1 e1, kept for g(H_m) e1 = expm(T) u: expmSmall
    // overwrites h_inv.
    const u = h_copy[msq..][0..m];
    for (u, 0..) |*ui, i| ui.* = h_inv[i * m];
    const scale = h / op.gamma;
    num.scale(h_copy[0..msq], -scale, h_inv);
    for (0..m) |i| h_copy[i * m + i] += scale;
    if (!expmSmall(m, h_copy, w.expm_out, w.expm_scratch, w.piv)) return error.MatexDidNotConverge;
    // out = beta * V_m * expm(T) * u
    num.zeroSimd(out[0..n]);
    for (0..m) |k| num.axpy(out[0..n], ar.beta * num.dot(w.expm_out[k * m ..][0..m], u), w.basis[k * n ..][0..n]);
    return ar.m;
}

/// y = M*x for the n x n CSC matrix M; zero columns of x are skipped.
pub fn cscMulVec(n: u32, col_ptr: []const u32, row_idx: []const u32, vals: []const f64, x: []const f64, y: []f64) void {
    assert(col_ptr.len > n);
    assert(x.len >= n);
    num.zeroSimd(y[0..n]);
    for (0..n) |j| {
        const xj = x[j];
        if (xj == 0) continue;
        for (col_ptr[j]..col_ptr[j + 1]) |p| y[row_idx[p]] += vals[p] * xj;
    }
}

/// expm(H) for m x m row-major H by scaling and squaring with Pade(6,6):
/// U = H*(b1*I + b3*H^2 + b5*H^4), V = b0*I + b2*H^2 + b4*H^4 + b6*H^6,
/// expm = (V - U)^-1 (V + U); four matmuls and one dense LU. Writes `out`,
/// destroys H. `scratch` holds at least 5*m*m, `piv_buf` at least m. A
/// singular V - U yields the identity. Returns false, writing nothing, when
/// H holds an inf: no scaling brings it under 0.5 (#125). A NaN entry passes
/// through to `out`, where the callers' finiteness checks see it.
pub fn expmSmall(m: usize, H: []f64, out: []f64, scratch: []f64, piv_buf: []u32) bool {
    const mm = m * m;
    assert(H.len >= mm);
    assert(out.len >= mm);
    assert(scratch.len >= 5 * mm);
    assert(piv_buf.len >= m);
    // b_j = (12-j)! 6! / (12! j! (6-j)!)
    const b = [_]f64{ 1.0, 0.5, 5.0 / 44.0, 1.0 / 66.0, 1.0 / 792.0, 1.0 / 15840.0, 1.0 / 665280.0 };

    // Scale until max |H_ij| <= 0.5.
    // ponytail: the max element suffices for the scaling decision.
    var norm_h = num.normInf(H[0..mm]);
    if (!std.math.isFinite(norm_h)) return false;
    var s: u32 = 0;
    while (norm_h > 0.5) : (s += 1) {
        assert(s < halvings_max);
        norm_h *= 0.5;
        num.scale(H[0..mm], 0.5, H[0..mm]);
    }

    const h2 = scratch[0..mm];
    const h4 = scratch[mm .. 2 * mm];
    const t = scratch[2 * mm .. 3 * mm];
    const u = scratch[3 * mm .. 4 * mm];
    const v = scratch[4 * mm .. 5 * mm];
    denseMatMul(m, H, H, h2);
    denseMatMul(m, h2, h2, h4);
    denseMatMul(m, h4, h2, t); // H^6
    // Even part.
    for (v, h2, h4, t) |*o, x2, x4, x6| o.* = b[2] * x2 + b[4] * x4 + b[6] * x6;
    for (0..m) |i| v[i * m + i] += b[0];
    // Odd part: t becomes the inner polynomial, then u = H*t.
    for (t, h2, h4) |*o, x2, x4| o.* = b[3] * x2 + b[5] * x4;
    for (0..m) |i| t[i * m + i] += b[1];
    denseMatMul(m, H, t, u);
    // out = V + U, H = V - U.
    for (out[0..mm], H[0..mm], u, v) |*o, *h, ui, vi| {
        o.* = vi + ui;
        h.* = vi - ui;
    }

    const piv = piv_buf[0..m];
    dense_lu.factorize(m, H, piv) catch {
        @memset(out[0..mm], 0);
        for (0..m) |i| out[i * m + i] = 1;
        return true;
    };
    // Solve (V - U) X = (V + U) one column at a time, in place in `out`.
    const col = h2;
    for (0..m) |j| {
        for (0..m) |i| col[i] = out[i * m + j];
        dense_lu.solveFactored(m, H, piv, col[0..m], col[0..m]);
        for (0..m) |i| out[i * m + j] = col[i];
    }
    // Undo the scaling: out = out^(2^s).
    for (0..s) |_| {
        num.copySimd(h2, out[0..mm]);
        denseMatMul(m, h2, h2, out);
    }
    return true;
}

/// C = A*B for m x m row-major matrices; C must not alias A or B.
/// Vectorized over W adjacent output columns, each lane summing k in
/// 0..m order, so every element rounds exactly as the scalar loop would.
/// The lanes are output columns, not one loop's iterations: the plain i-k-j
/// loop vectorizes too but measured 1.1-2.7x slower (m = 30..5).
pub fn denseMatMul(m: usize, A: []const f64, B: []const f64, C: []f64) void {
    assert(A.len >= m * m);
    assert(B.len >= m * m);
    assert(C.len >= m * m);
    for (0..m) |i| {
        const a_row = A[i * m ..][0..m];
        const c_row = C[i * m ..][0..m];
        var j: usize = 0;
        while (j + W <= m) : (j += W) {
            var acc: V = @splat(@as(f64, 0));
            for (0..m) |k| acc += @as(V, @splat(a_row[k])) * @as(V, B[k * m + j ..][0..W].*);
            c_row[j..][0..W].* = acc;
        }
        while (j < m) : (j += 1) {
            var sum: f64 = 0;
            for (0..m) |k| sum += a_row[k] * B[k * m + j];
            c_row[j] = sum;
        }
    }
}

// ---- private ----

/// Arnoldi on (C + gamma*G)^-1 C from v, with modified Gram-Schmidt. Each
/// matvec is a CSC product with C and one solve against the prefactored
/// `slv`. Fills `basis` (n x (m_max+1), column-major) and H (row-major,
/// stride m_max, with one extra row for the last subdiagonal). Stops on
/// breakdown, when `posteriorOk` accepts, or at m_max.
fn arnoldi(
    n: u32,
    v: []const f64,
    slv: *Solver,
    col_ptr: []const u32,
    row_idx: []const u32,
    c_vals: []const f64,
    basis: []f64,
    H: []f64,
    m_max: u32,
    h_step: f64,
    krylov_tol: f64,
    // tmp1: max(n, 7*m_max^2), since the posterior reuses it; tmp2: n.
    tmp1: []f64,
    tmp2: []f64,
    piv: []u32,
    exact: ?Exact,
) ArnoldiResult {
    const nn: usize = n;
    assert(basis.len >= nn * (@as(usize, m_max) + 1));
    assert(H.len >= @as(usize, m_max) * m_max + m_max);
    const beta = @sqrt(num.dot(v[0..nn], v[0..nn]));
    if (beta < 1e-300) return .{ .m = 0, .beta = 0, .converged = true };
    num.scale(basis[0..nn], 1.0 / beta, v[0..nn]);
    num.zeroSimd(H[0 .. @as(usize, m_max) * m_max]);

    var j: u32 = 0;
    while (j < m_max) : (j += 1) {
        const jj: usize = j;
        cscMulVec(n, col_ptr, row_idx, c_vals, basis[jj * nn ..][0..nn], tmp1[0..nn]);
        slv.solve(tmp1[0..nn], tmp2[0..nn]);
        const w_norm = @sqrt(num.dot(tmp2[0..nn], tmp2[0..nn]));
        for (0..jj + 1) |k| {
            const vk = basis[k * nn ..][0..nn];
            const h_kj = num.dot(tmp2[0..nn], vk);
            H[k * m_max + jj] = h_kj;
            num.axpy(tmp2[0..nn], -h_kj, vk);
        }
        const h_next = @sqrt(num.dot(tmp2[0..nn], tmp2[0..nn]));
        // Lucky breakdown: the subspace is invariant. The test is relative,
        // since orthogonalization leaves a residual of round-off size, and a
        // normalized round-off vector would put a spurious near-zero on H_m's
        // diagonal that its inverse blows up to inf (#51: a 1.13e-11 residual
        // on a rank-3 C reached m = 4). sqrt(eps)-scale, as expokit's btol.
        if (h_next <= 1e-8 * w_norm) return .{ .m = j + 1, .beta = beta, .converged = true };
        H[(jj + 1) * m_max + jj] = h_next;
        num.scale(basis[(jj + 1) * nn ..][0..nn], 1.0 / h_next, tmp2[0..nn]);
        // ponytail: the full expm posterior every 5 iterations from m = 5;
        // see posteriorOk for what it approximates. Under per-unknown
        // bounds (exprb) a near breakdown is checked as well: v_{j+1} is
        // then S v_j's cancellation against the space, its round-off
        // amplified by w_norm / h_next. Taken in, it can put a spurious
        // near-zero on H_m's diagonal, whose inverse reaches NaN through
        // expm's squarings, and every shorter step builds the same space.
        // The dropped direction's whole contribution is the estimate, so
        // the bounds decide whether it is needed.
        const near_breakdown = exact != null and h_next <= near_breakdown_rel * w_norm;
        if (near_breakdown or (j >= 3 and (j + 1) % 5 == 0)) {
            const ok = if (exact) |e|
                exactPosterior(j + 1, m_max, H, h_next, h_step, beta, e, basis[(jj + 1) * nn ..][0..nn], piv)
            else
                posteriorOk(j + 1, m_max, H, h_next, h_step, beta, krylov_tol, tmp1, piv);
            if (ok) return .{ .m = j + 1, .beta = beta, .converged = true };
        }
    }
    // A space as large as the system is the exact one.
    return .{ .m = m_max, .beta = beta, .converged = m_max >= n };
}

/// Accepts the m-dimensional Krylov approximation when
/// beta*h_{m+1,m}*|expm(h_step*H_m)[m-1, 0]| < tol*beta. `scratch` needs
/// 7*m*m (false otherwise), `piv` m.
/// ponytail: takes expm of the shift-inverted H directly instead of mapping
/// it back to A-space first. Conservative (may use a few extra vectors);
/// switch to the exact R-MATEX posterior if m keeps hitting m_max.
fn posteriorOk(m: u32, m_max: u32, H: []const f64, h_next: f64, h_step: f64, beta: f64, tol: f64, scratch: []f64, piv: []u32) bool {
    assert(m <= m_max);
    assert(piv.len >= m);
    const mm: usize = m;
    const msq = mm * mm;
    if (scratch.len < 7 * msq) return false;
    const h_copy = scratch[0..msq];
    const expm_out = scratch[msq .. 2 * msq];
    const expm_scratch = scratch[2 * msq .. 7 * msq];
    // The leading m x m block of the m_max-strided H.
    for (0..mm) |i| num.copySimd(h_copy[i * mm ..][0..mm], H[i * @as(usize, m_max) ..][0..mm]);
    num.scale(h_copy, h_step, h_copy);
    if (!expmSmall(mm, h_copy, expm_out, expm_scratch, piv)) return false;
    return beta * h_next * @abs(expm_out[(mm - 1) * mm]) < tol * beta;
}

/// Accepts the m-dimensional approximation of expm(hA) z = g(S) S z when
/// the first term of Saad's a-posteriori error estimate (SIAM J. Numer.
/// Anal. 29, 1992, for f(A)v ~ beta V_m f(H_m) e1), the vector
/// beta * h_{m+1,m} * (e_m^T g(H_m) e1) * v_{m+1}, is within `e.tol_vec` in
/// every unknown, or below round-off (1e-13 * beta). g(H_m) e1 = expm(T) u
/// with T = (h/gamma)(I - H_m^-1), u = H_m^-1 e1, as `expApply` forms it.
/// False when H_m is singular or expm meets an inf.
fn exactPosterior(m: u32, m_max: u32, H: []const f64, h_next: f64, h_step: f64, beta: f64, e: Exact, v_next: []const f64, piv: []u32) bool {
    assert(m <= m_max);
    assert(v_next.len == e.tol_vec.len);
    const mm: usize = m;
    const msq = mm * mm;
    assert(e.scratch.len >= 8 * msq + 2 * mm);
    const lu = e.scratch[0..msq];
    const t_mat = e.scratch[msq .. 2 * msq];
    const ex = e.scratch[2 * msq .. 3 * msq];
    const ex_scratch = e.scratch[3 * msq .. 8 * msq];
    const u = e.scratch[8 * msq ..][0..mm];
    const col = e.scratch[8 * msq + mm ..][0..mm];
    for (0..mm) |i| num.copySimd(lu[i * mm ..][0..mm], H[i * @as(usize, m_max) ..][0..mm]);
    dense_lu.factorize(mm, lu, piv[0..mm]) catch return false;
    const scale = h_step / e.gamma;
    for (0..mm) |j| {
        num.zeroSimd(col);
        col[j] = 1.0;
        dense_lu.solveFactored(mm, lu, piv[0..mm], col, col);
        for (0..mm) |i| t_mat[i * mm + j] = -scale * col[i];
        if (j == 0) @memcpy(u, col);
    }
    for (0..mm) |i| t_mat[i * mm + i] += scale;
    if (!expmSmall(mm, t_mat, ex, ex_scratch, piv)) return false;
    const y_last = num.dot(ex[(mm - 1) * mm ..][0..mm], u);
    const est = beta * h_next * @abs(y_last);
    if (!std.math.isFinite(est)) return false;
    if (est <= 1e-13 * beta) return true;
    for (v_next, e.tol_vec) |v, tol| if (est * @abs(v) > tol) return false;
    return true;
}
