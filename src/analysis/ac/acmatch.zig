//! AC mismatch (HSPICE `.acmatch`): the 1-sigma spread of one AC output over
//! the `.ac` sweep from the parameter variations `.dcmatch` uses, by adjoint
//! sensitivity per frequency lane. Each parameter costs one solve on the DC
//! factor (its operating-point shift, dx = -J^-1 dF/dp) and one eval at the
//! shifted point; each frequency then costs one pass over the pattern:
//!   dy/dp = -lambda(w)^T (dG/dp + jw dC/dp) x(w),
//! with A x = b the AC solution and A^T lambda = e_out. The magnitude, phase,
//! real and imaginary spreads sum each group's linear change in quadrature.
//! In: a run context and the variation table. Out: complex point-major rows
//! (frequency, four spreads, then each group's dy/dsigma).
//! The forward and adjoint sweep and the per-parameter shifts are also
//! `.sens ... ac`'s (`sens_ac.zig`).
//! A parameter whose AC derivative is not in the G and C planes (a
//! frequency-dependent device's own, or one with an `ac=` value) is never
//! published as if its stamp were static: a default listing leaves it out
//! and names it in one warning (`Listing`), and a variation block that
//! names it refuses the query with error.UnmodelledAcSensitivity.
//! Cites the HSPICE `.acmatch` manual; dev/analysis/dcmatch.md.
//!
//! Contents:
//! - `pub const Options = core.query.Acmatch`
//! - `pub const Solutions = struct` (`x`, `adjoint`)
//! - `pub const Unmodelled = enum(u8)`
//! - `pub const warning_code`
//! - `pub const Listing = struct` (`init`, `deinit`, `message`, `warn`)
//! - `pub fn unmodelled(ckt: *const Circuit, p: ParamRef) !?Unmodelled`
//! - `pub fn run(ctx: *const RunCtx, opts: Options) !Result`
//! - `pub fn solveSweep(ctx: *const RunCtx, output_node: u32, output_neg: u32, omegas: []const f64) !Solutions`
//! - `pub fn groupShifts(ctx: *const RunCtx, refs: []const ParamRef, groups: dcmatch.Groups, omegas: []const f64, sol: Solutions, dy: []Complex) !void`

const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const num = @import("core").numerics;
const Complex = num.Complex;
const FreqSolver = @import("solver").freq_solve.FreqSolver;
const root = @import("../types.zig");
const dcmatch = @import("../dc/dcmatch.zig");
const dcxf = @import("../dc/xf.zig");
const fdStep = @import("../sweep/sens.zig").fdStep;
const freq = @import("freq.zig");

/// Query options, defined in core/query.zig.
pub const Options = @import("core").query.Acmatch;

/// Every point's AC solution x(w), then its adjoint z(w) = A^-H e_out (the
/// stacked-real transpose solve, so lambda = conj(z)), each 2n per point.
pub const Solutions = struct {
    all: []f64,
    n_points: usize,
    nn: usize,

    /// Returns point `k`'s AC solution, stacked real (re then im).
    pub fn x(s: Solutions, k: usize) []const f64 {
        return s.all[k * s.nn ..][0..s.nn];
    }

    /// Returns point `k`'s adjoint z, stacked real; lambda = conj(z).
    pub fn adjoint(s: Solutions, k: usize) []const f64 {
        return s.all[(s.n_points + k) * s.nn ..][0..s.nn];
    }
};

/// Why `.acmatch` and `.sens ... ac` cannot differentiate a parameter: its
/// AC contribution is not in the G and C planes `groupShifts`
/// differentiates.
pub const Unmodelled = enum(u8) {
    /// A parameter of a device whose small-signal entries depend on
    /// frequency (`Hooks.ac_dyn`: a transmission line, a delay, a Laplace or
    /// z-domain filter).
    frequency_dependent,
    /// A parameter with an `ac=` value, which `Circuit.linearizeAc` swaps in
    /// for the AC linearization.
    ac_value,
};

/// The code every message about an unmodelled parameter carries, in square
/// brackets: the stable part a log reader or a test matches.
pub const warning_code = "ac-unmodelled";

/// The parameters of a default listing, split by `unmodelled`: `kept` are
/// differentiated and published, `dropped` are left out of the columns and
/// named in one warning (`warn`). Both keep the listing's order and share
/// one block, which `deinit` frees.
pub const Listing = struct {
    kept: []root.ParamRef,
    dropped: []root.ParamRef,

    /// Splits `refs`, copying them into one block of `gpa`; free it with
    /// `deinit` and the same allocator. Fails as `unmodelled` does.
    pub fn init(gpa: Allocator, ckt: *const root.Circuit, refs: []const root.ParamRef) !Listing {
        var n_kept: usize = 0;
        for (refs) |p| n_kept += @intFromBool(try unmodelled(ckt, p) == null);
        const block = try gpa.alloc(root.ParamRef, refs.len);
        errdefer gpa.free(block);
        var k: usize = 0;
        var d: usize = n_kept;
        for (refs) |p| {
            const at = if (try unmodelled(ckt, p) == null) &k else &d;
            block[at.*] = p;
            at.* += 1;
        }
        assert(k == n_kept);
        assert(d == refs.len);
        return .{ .kept = block[0..n_kept], .dropped = block[n_kept..] };
    }

    /// Frees the block `init` allocated.
    pub fn deinit(self: Listing, gpa: Allocator) void {
        assert(self.dropped.ptr == self.kept.ptr + self.kept.len);
        gpa.free(self.kept.ptr[0 .. self.kept.len + self.dropped.len]);
    }

    /// Returns the one warning that names every dropped parameter, or null
    /// when none was dropped: `analysis`, the code in square brackets, then
    /// `<card>:<param>` for each (`<type>#<index>:<param>` for a device no
    /// card in `names` names). The caller frees it with `gpa`.
    pub fn message(self: Listing, gpa: Allocator, ckt: *const root.Circuit, names: root.CardNames, analysis: []const u8) Allocator.Error!?[]u8 {
        if (self.dropped.len == 0) return null;
        assert(analysis.len != 0);
        var text: std.ArrayList(u8) = .empty;
        errdefer text.deinit(gpa);

        try text.print(gpa, "{s}: [" ++ warning_code ++ "] no column for", .{analysis});
        for (self.dropped, 0..) |p, i| {
            const sep: []const u8 = if (i == 0) " " else ", ";
            if (names.get(p.type, p.index)) |card|
                try text.print(gpa, "{s}{s}:{s}", .{ sep, card, p.param_name })
            else
                try text.print(gpa, "{s}{s}#{d}:{s}", .{ sep, ckt.typeName(p.type), p.index, p.param_name });
        }
        try text.appendSlice(gpa, ": the AC sensitivity to a parameter of a frequency-dependent device, or to one with an ac= value, is not modelled");
        assert(text.items.len > analysis.len);
        return try text.toOwnedSlice(gpa);
    }

    /// Logs `message` as one warning; silent when nothing was dropped.
    pub fn warn(self: Listing, gpa: Allocator, ckt: *const root.Circuit, names: root.CardNames, analysis: []const u8) Allocator.Error!void {
        const text = (try self.message(gpa, ckt, names, analysis)) orelse return;
        defer gpa.free(text);

        std.log.warn("{s}", .{text});
    }
};

/// The spread columns ahead of the per-group sensitivities: 1-sigma of the
/// magnitude, of the phase in degrees, and of the real and imaginary parts.
const spread_names = [_][]const u8{ "acm_mag", "acm_phase", "acm_re", "acm_im" };

/// Returns why `p`'s AC derivative is not in the planes `groupShifts`
/// differentiates, or null when it is. An `ac=` value is matched by the
/// address `Circuit.linearizeAc` swaps it into, so a parameter that shares
/// its storage is matched too. Fails as a batch's `param_layout` hook does.
pub fn unmodelled(ckt: *const root.Circuit, p: root.ParamRef) !?Unmodelled {
    assert(ckt.batches.len == ckt.batch_types.len);
    assert(p.param_name.len != 0);
    for (ckt.batches, ckt.batch_types) |b, ty| {
        if (ty == p.type and b.hooks.ac_dyn != null) return .frequency_dependent;
    }
    for (ckt.ac_params) |a| {
        const slot: *f64 = switch (a.at) {
            .ref => |r| r.ptr,
            .layout => |l| (try ckt.batches[l.batch].hooks.param_layout.?(ckt.batches[l.batch].ctx).unwrap()).ptr(l.ord),
        };
        if (slot == p.ptr) return .ac_value;
    }
    return null;
}

/// Contract entry: complex point-major rows (frequency, the four spreads as
/// real values, then each group's dy/dsigma, or dy/dp per parameter without
/// a variation block, labelled as `.dcmatch` labels them). Without a
/// variation block the listing is every parameter, and those this analysis
/// cannot differentiate (`unmodelled`) are left out and named in one
/// warning. A variation block names its parameters itself: one it cannot
/// differentiate fails the query with error.UnmodelledAcSensitivity.
pub fn run(ctx: *const root.RunCtx, opts: Options) !root.Result {
    const scratch = ctx.scratch_allocator;
    const ckt = ctx.circuit;
    const sel = try dcmatch.Refs.init(scratch, ckt, opts.variations, opts.card_names);
    defer sel.deinit(scratch);

    const explicit = opts.variations.starts.len != 0;
    const listed: []const root.ParamRef = if (explicit) &.{} else sel.refs;
    const listing = try Listing.init(scratch, ckt, listed);
    defer listing.deinit(scratch);

    try listing.warn(scratch, ckt, opts.card_names, ".acmatch");
    const refs: []const root.ParamRef = if (explicit) sel.refs else listing.kept;
    if (explicit) for (refs) |p| try admit(ckt, opts.card_names, p);
    const groups = try dcmatch.Groups.init(scratch, refs, sel.vars);
    defer groups.deinit(scratch);

    const freqs, const omegas = try freq.axis(scratch, opts.sweep);
    defer freq.freeAxis(scratch, freqs);

    const sol = try solveSweep(ctx, opts.output_node, opts.output_neg, omegas);
    defer scratch.free(sol.all);

    const dy = try scratch.alloc(Complex, groups.count() * omegas.len);
    defer scratch.free(dy);

    try groupShifts(ctx, refs, groups, omegas, sol, dy);
    return publish(ctx, opts, groups, refs, freqs, sol, dy);
}

/// Solves the forward sweep of the deck's AC drive and the adjoint sweep of
/// the output v(output_node) - v(output_neg) on one `FreqSolver`, in the
/// AC analysis state whatever state the caller is in, which it restores.
/// The caller frees `Solutions.all` on the scratch allocator.
pub fn solveSweep(ctx: *const root.RunCtx, output_node: u32, output_neg: u32, omegas: []const f64) !Solutions {
    const scratch = ctx.scratch_allocator;
    const ckt = ctx.circuit;
    const nn = 2 * @as(usize, ckt.n);
    const n_points = omegas.len;
    const all = try scratch.alloc(f64, 2 * n_points * nn + 2 * nn);
    errdefer scratch.free(all);

    const drive = all[2 * n_points * nn ..][0..nn];
    const e_out = all[2 * n_points * nn + nn ..][0..nn];
    if (ctx.ac_drive.len == nn) @memcpy(drive, ctx.ac_drive) else @memset(drive, 0);
    root.outputDrive(e_out, output_node, output_neg);
    // The AC system is linearized and swept as `.ac` does it, under
    // analysis("ac"): a delay, a transmission line or an idt stamps its
    // small-signal form only there. The caller's state (DC, for the shift
    // solves of `groupShifts`) is restored on return.
    const caller_state = ckt.sim;
    ckt.setSimState(.{ .kind = .ac });
    defer ckt.setSimState(caller_state);
    var fs = try FreqSolver.fromCircuit(scratch, ckt, ctx.x_op);
    defer fs.deinit();

    for ([_]bool{ false, true }, [_][]const f64{ drive, e_out }) |adjoint, rhs| {
        var stream = try freq.Stream.init(scratch, &fs, ckt, ctx.x_op, omegas, rhs, adjoint);
        defer stream.deinit(scratch);

        const base: usize = if (adjoint) n_points * nn else 0;
        while (try stream.next(ckt)) |pt| @memcpy(all[base + pt.k * nn ..][0..nn], pt.x);
    }
    return .{ .all = all, .n_points = n_points, .nn = nn };
}

/// dy per group and point from `solveSweep`'s solutions: each member
/// parameter's operating-point shift and plane derivatives, folded against
/// lambda(w)[row] x(w)[col]. Leaves the planes at the nominal point, as the
/// sweep found them. Asserts that no member parameter is `unmodelled`: the
/// callers leave those out (`Listing`) or refuse them.
// ponytail: dG/dp and dC/dp come from the plain eval, so an `ac=` value
// (Circuit.linearizeAc) and the frequency-dependent `acDyn` terms carry no
// parameter derivative, and such a parameter never reaches this fold;
// differentiate `acDyn` and the `ac=` stamp when a deck needs those columns.
pub fn groupShifts(ctx: *const root.RunCtx, refs: []const root.ParamRef, groups: dcmatch.Groups, omegas: []const f64, sol: Solutions, dy: []Complex) !void {
    const scratch = ctx.scratch_allocator;
    const ckt = ctx.circuit;
    const n: usize = ckt.n;
    const nnz: usize = ckt.nnz;
    const n_points = omegas.len;
    assert(dy.len == groups.count() * n_points);
    assert(sol.n_points == n_points);
    for (groups.list) |m| assert(try unmodelled(ckt, refs[m.param]) == null);
    // lambda(w)[row] x(w)[col] per slot and point, once: every parameter
    // then reads its dy/dp off four contiguous dot products per point.
    // ponytail: holds 16 points nnz bytes; chunk the points when a long
    // sweep meets a large pattern.
    const prod = try scratch.alloc(f64, 2 * n_points * nnz);
    defer scratch.free(prod);

    const prod_re = prod[0 .. n_points * nnz];
    const prod_im = prod[n_points * nnz ..];
    for (0..n_points) |k| adjointProducts(ckt.col_ptr, ckt.row_idx, n, sol.x(k), sol.adjoint(k), prod_re[k * nnz ..][0..nnz], prod_im[k * nnz ..][0..nnz]);

    const planes = try scratch.alloc(f64, 4 * nnz + 3 * n);
    defer scratch.free(planes);

    const g0 = planes[0..nnz];
    const c0 = planes[nnz..][0..nnz];
    const dval = planes[2 * nnz ..][0..nnz];
    const dg = planes[3 * nnz ..][0..nnz];
    const rhs0 = planes[4 * nnz ..][0..n];
    const dx = planes[4 * nnz + n ..][0..n];
    const xs = planes[4 * nnz + 2 * n ..][0..n];
    const ws = try ckt.workspace();
    ckt.eval(ctx.x_op, 0);
    @memcpy(g0, ckt.g_vals[0..nnz]);
    @memcpy(c0, ckt.c_vals[0..nnz]);
    @memcpy(rhs0, ckt.rhs[0..n]);
    try ws.slv.factor(ckt.g_vals, ckt.solver_execution);

    @memset(dy, Complex.zero);
    for (0..groups.count()) |g| {
        try ckt.checkpoint(.{ .phase = .sweep, .completed = g, .total = groups.count() });
        for (groups.members(g)) |m| {
            const p = refs[m.param];
            const orig = p.get();
            p.set(orig + fdStep(orig));
            const delta = p.get() - orig;
            defer {
                p.set(orig);
                // Restores the value this circuit was built at, so it cannot re-wire it.
                ckt.recomputeType(p.type) catch unreachable;
            }
            ckt.recomputeType(p.type) catch |e| switch (e) {
                error.TopologyChanged => continue,
            };
            if (delta == 0) continue;
            // dx = -J^-1 dF/dp, then the planes at (p + delta, x_op + delta dx).
            ckt.eval(ctx.x_op, 0);
            diffQuot(dx, ckt.rhs[0..n], rhs0, delta);
            ws.slv.solve(dx, dx);
            @memcpy(xs, ctx.x_op[0..n]);
            num.axpy(xs, -delta, dx);
            ckt.eval(xs, 0);
            diffQuot(dg, ckt.g_vals[0..nnz], g0, delta);
            diffQuot(dval, ckt.c_vals[0..nnz], c0, delta);
            for (0..n_points) |k| {
                const acc = sensitivity(prod_re[k * nnz ..][0..nnz], prod_im[k * nnz ..][0..nnz], dg, dval, omegas[k]);
                dy[g * n_points + k] = dy[g * n_points + k].sub(acc.scale(m.scale));
            }
        }
    }
    ckt.eval(ctx.x_op, 0);
}

// ---- private ----

/// Refuses `p`, a parameter a variation block names itself, when this
/// analysis cannot differentiate it (`unmodelled`): unsupported fails.
/// Logs which parameter and why, outside tests.
fn admit(ckt: *const root.Circuit, names: root.CardNames, p: root.ParamRef) !void {
    const why = (try unmodelled(ckt, p)) orelse return;
    const reason: []const u8 = switch (why) {
        .frequency_dependent => "its device's small-signal entries depend on frequency",
        .ac_value => "it has an ac= value",
    };
    assert(reason.len != 0);
    assert(p.param_name.len != 0);
    if (!@import("builtin").is_test) {
        const head = ".acmatch: [" ++ warning_code ++ "] the variation block names ";
        const tail = ", and the AC sensitivity to it is not modelled: {s}";
        if (names.get(p.type, p.index)) |card|
            std.log.err(head ++ "{s}:{s}" ++ tail, .{ card, p.param_name, reason })
        else
            std.log.err(head ++ "{s}#{d}:{s}" ++ tail, .{ ckt.typeName(p.type), p.index, p.param_name, reason });
    }
    return error.UnmodelledAcSensitivity;
}

/// The result rows: the spreads summed in quadrature per point, then each
/// group's column.
fn publish(ctx: *const root.RunCtx, opts: Options, groups: dcmatch.Groups, refs: []const root.ParamRef, freqs: []const f64, sol: Solutions, dy: []const Complex) !root.Result {
    const a = ctx.allocator;
    const n: usize = ctx.circuit.n;
    const n_groups = groups.count();
    const n_points = freqs.len;
    const out: dcxf.Output = .{ .node = opts.output_node, .neg = opts.output_neg, .branch = null };
    // The results arena owns every allocation here, freed with the Result.
    const names = try a.alloc([]const u8, 1 + spread_names.len + n_groups);
    names[0] = "frequency";
    @memcpy(names[1..][0..spread_names.len], &spread_names);
    for (names[1 + spread_names.len ..], 0..) |*name, g| name.* = try groups.label(a, ctx.circuit, refs, g);
    const row_len = 2 * names.len;
    const data = try a.alloc(f64, n_points * row_len);
    const deg2 = std.math.radiansToDegrees(1) * std.math.radiansToDegrees(1);
    for (0..n_points) |k| {
        const row = data[k * row_len ..][0..row_len];
        const y = out.read(sol.x(k), n);
        row[0] = freqs[k];
        row[1] = 0;
        var var_m: f64 = 0;
        var var_p: f64 = 0;
        var var_r: f64 = 0;
        var var_i: f64 = 0;
        const mag = y.mag();
        for (0..n_groups) |g| {
            const d = dy[g * n_points + k];
            // One sigma of the group: its dy/dsigma; without a variation
            // block the column is dy/dp and the sigma scales it here.
            const s = d.scale(groups.sigmas[g]);
            // A zero response has no direction to project on: its magnitude
            // moves by |s| and its phase is undefined, published as 0.
            const dm = if (mag == 0) s.mag() else (y.re * s.re + y.im * s.im) / mag;
            const dp = if (mag == 0) 0 else (y.re * s.im - y.im * s.re) / (mag * mag);
            var_m += dm * dm;
            var_p += dp * dp;
            var_r += s.re * s.re;
            var_i += s.im * s.im;
            row[2 * (1 + spread_names.len + g)] = d.re;
            row[2 * (1 + spread_names.len + g) + 1] = d.im;
        }
        for ([_]f64{ var_m, deg2 * var_p, var_r, var_i }, 0..) |v, i| {
            row[2 * (1 + i)] = @sqrt(v);
            row[2 * (1 + i) + 1] = 0;
        }
    }
    return .{
        .plotname = "AC Mismatch",
        .varnames = names,
        .is_complex = true,
        .npoints = n_points,
        .data = data,
    };
}

/// u[slot] = lambda[row] x[col] over a CSC pattern, with lambda = conj(adj):
/// `adj` and `x` are stacked-real 2n solutions, `re` and `im` hold the
/// pattern's nnz.
fn adjointProducts(col_ptr: []const u32, row_idx: []const u32, n: usize, x: []const f64, adj: []const f64, re: []f64, im: []f64) void {
    assert(x.len >= 2 * n);
    assert(adj.len >= 2 * n);
    for (0..n) |col| {
        const xc = Complex{ .re = x[col], .im = x[n + col] };
        for (col_ptr[col]..col_ptr[col + 1]) |slot| {
            const row = row_idx[slot];
            const u = (Complex{ .re = adj[row], .im = -adj[n + row] }).mul(xc);
            re[slot] = u.re;
            im[slot] = u.im;
        }
    }
}

/// Sum over slots of u (dg + jw dc), u = re + j im: lambda^T dA(w) x.
// fast-math: the four sums in one reassociated pass (2x the four strict dots
// at nnz = 16384, from reading each stream once). The gate falls back to the
// strict dots when the result is not finite, so a NaN or Inf from an input
// reaches the column; nothing downstream needs it detected.
fn sensitivity(re: []const f64, im: []const f64, dg: []const f64, dc: []const f64, omega: f64) Complex {
    assert(im.len == re.len);
    assert(dg.len == re.len);
    const fast = sensitivityFast(re, im, dg, dc, omega);
    if (std.math.isFinite(fast.re) and std.math.isFinite(fast.im)) return fast;
    return .{
        .re = num.dot(re, dg) - omega * num.dot(im, dc),
        .im = num.dot(im, dg) + omega * num.dot(re, dc),
    };
}

fn sensitivityFast(re: []const f64, im: []const f64, dg: []const f64, dc: []const f64, omega: f64) Complex {
    @setFloatMode(.optimized);
    var rg: f64 = 0;
    var id: f64 = 0;
    var ig: f64 = 0;
    var rd: f64 = 0;
    for (re, im[0..re.len], dg[0..re.len], dc[0..re.len]) |r, i, g, c| {
        rg += r * g;
        id += i * c;
        ig += i * g;
        rd += r * c;
    }
    return .{ .re = rg - omega * id, .im = ig + omega * rd };
}

/// dst[i] = (v[i] - v0[i]) / delta over dst.len.
fn diffQuot(dst: []f64, v: []const f64, v0: []const f64, delta: f64) void {
    assert(v.len >= dst.len);
    assert(v0.len >= dst.len);
    for (dst, v[0..dst.len], v0[0..dst.len]) |*d, a, b| d.* = (a - b) / delta;
}

test {
    _ = @import("acmatch_tests.zig");
}

test sensitivity {
    // Oracle: the per-slot complex fold it replaces, lambda^T (dG + jw dC) x,
    // on a two-column pattern whose nnz sweeps past dot's 16-accumulator
    // blocks.
    var prng = std.Random.DefaultPrng.init(0x5eed);
    const rnd = prng.random();
    const n = 96;
    var x: [2 * n]f64 = undefined;
    var adj: [2 * n]f64 = undefined;
    var dg: [n]f64 = undefined;
    var dc: [n]f64 = undefined;
    for (&x, &adj) |*a, *b| {
        a.* = rnd.float(f64) * 2 - 1;
        b.* = rnd.float(f64) * 2 - 1;
    }
    for (&dg, &dc) |*a, *b| {
        a.* = rnd.float(f64) * 2 - 1;
        b.* = rnd.float(f64) * 1e-9;
    }
    var row_idx: [n]u32 = undefined;
    for (&row_idx, 0..) |*r, i| r.* = @intCast((i * 37) % n);
    var col_ptr: [n + 1]u32 = undefined;
    var re: [n]f64 = undefined;
    var im: [n]f64 = undefined;
    const omega = 2 * std.math.pi * 1e6;
    for (0..n + 1) |nnz| {
        // Column 0 takes the first half of the slots, column 1 the rest.
        @memset(&col_ptr, @intCast(nnz));
        col_ptr[0] = 0;
        col_ptr[1] = @intCast(nnz / 2);
        adjointProducts(&col_ptr, &row_idx, n, &x, &adj, re[0..nnz], im[0..nnz]);
        const got = sensitivity(re[0..nnz], im[0..nnz], dg[0..nnz], dc[0..nnz], omega);
        var want = Complex.zero;
        var mass: f64 = 0;
        for (0..2) |col| {
            const xc = Complex{ .re = x[col], .im = x[n + col] };
            for (col_ptr[col]..col_ptr[col + 1]) |slot| {
                const row = row_idx[slot];
                const lam = Complex{ .re = adj[row], .im = -adj[n + row] };
                const term = lam.mul(.{ .re = dg[slot], .im = omega * dc[slot] }).mul(xc);
                want = want.add(term);
                mass += @abs(term.re) + @abs(term.im);
            }
        }
        // dot reassociates and the product is grouped differently: the
        // forward bound of a length-nnz fold, a few eps per term of mass.
        const tol = 8 * @as(f64, @floatFromInt(nnz + 2)) * std.math.floatEps(f64) * mass;
        try std.testing.expectApproxEqAbs(want.re, got.re, tol);
        try std.testing.expectApproxEqAbs(want.im, got.im, tol);
    }
    // A NaN or Inf input reaches the result through the strict fallback.
    for ([_]f64{ std.math.nan(f64), std.math.inf(f64) }) |bad| {
        for ([_]usize{ 0, 17, 95 }) |at| {
            const saved = dg[at];
            dg[at] = bad;
            const got = sensitivity(re[0..n], im[0..n], dg[0..n], dc[0..n], omega);
            try std.testing.expect(!std.math.isFinite(got.re) or !std.math.isFinite(got.im));
            dg[at] = saved;
        }
    }
}

test "run publishes zero spreads for a zero response" {
    // Regression (deck d3_acmatch_noac.sp, 2026-11-15): with no AC source the
    // response is zero and acm_mag and acm_phase were 0/0 = NaN.
    // Oracle: hand derivation. With no drive x(w) = 0, so y = 0 and every
    // dy/dp = -lambda^T dA x = 0: all four spreads are exactly 0.
    const t = std.testing;
    const Builder = @import("builder").Builder;
    const Library = @import("device").Library;
    const models = @import("models");
    var library = try Library.init(t.allocator);
    defer library.deinit();
    var builder = try Builder.init(t.allocator, &library);
    const a = try builder.addNode();
    const b = try builder.addNode();
    try builder.addDevice(models.resistor, "", &.{ .r = 1e3 }, &.{}, .{ a, b });
    try builder.addDevice(models.resistor, "", &.{ .r = 2e3 }, &.{}, .{ b, root.GROUND });
    var permutation: ?[]const u32 = null;
    var prepared = try builder.compilePerm(&permutation);
    defer prepared.deinit();
    defer if (permutation) |map| t.allocator.free(map);
    var ckt = try root.Circuit.instantiate(&prepared, t.allocator);
    defer ckt.deinit();
    ckt.setSimState(.{ .kind = .dc });
    const x = try t.allocator.alloc(f64, ckt.n);
    defer t.allocator.free(x);
    @memset(x, 0);
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ctx: root.RunCtx = .{ .circuit = &ckt, .x_op = x, .probes = &.{}, .source_node = root.GROUND, .source_branch = root.GROUND, .allocator = arena.allocator(), .scratch_allocator = t.allocator };
    const res = try run(&ctx, .{ .sweep = .{ .f_start = 1e3, .f_stop = 1e3 }, .output_node = if (permutation) |map| map[b] else b });
    try t.expectEqual(@as(usize, 1), res.npoints);
    try t.expectEqualStrings("acm_mag", res.varnames[1]);
    try t.expectEqualStrings("acm_phase", res.varnames[2]);
    // The row is (frequency, 0), then each of the four spreads as (value, 0).
    for (res.data[2..10]) |v| try t.expectEqual(@as(f64, 0), v);
}

test "solveSweep solves the AC system in the AC analysis state" {
    // Regression (decks d1_tline_sens.sp and d1_tline_acmatch.sp,
    // 2026-11-15): called in the DC state, as `.acmatch` and `.sens ... ac`
    // call it, the sweep solved a transmission line in its transparent DC
    // form, so v(b) was 2/3 + 0j at every frequency.
    // Oracle: hand derivation, which is also ngspice 44.2's `.ac` answer on
    // the same circuit (`ngspice -b d1_tline_ng.sp` prints v(b) =
    // 5.393446629166e-01, -3.91856834862e-01 at 100 MHz). A 1 V source
    // through Rs = Z0 = 50 ohm into a lossless line of delay TD = 1 ns loaded
    // by RL = 100 ohm: the source side is matched and the load reflects
    // (RL - Z0)/(RL + Z0) = 1/3, so v(b) = (1/2)(1 + 1/3) e^(-j w TD).
    const t = std.testing;
    const Builder = @import("builder").Builder;
    const Library = @import("device").Library;
    const models = @import("models");
    var library = try Library.init(t.allocator);
    defer library.deinit();
    var builder = try Builder.init(t.allocator, &library);
    const in = try builder.addNode();
    const a = try builder.addNode();
    const b = try builder.addNode();
    const branch = builder.n;
    try builder.addDevice(models.vsource, "", &.{ .dc = 0 }, &.{}, .{ in, root.GROUND });
    try builder.addDevice(models.resistor, "", &.{ .r = 50 }, &.{}, .{ in, a });
    try builder.addDevice(models.tline, "", &.{ .z0 = 50, .td = 1e-9 }, &.{}, .{ a, root.GROUND, b, root.GROUND });
    try builder.addDevice(models.resistor, "", &.{ .r = 100 }, &.{}, .{ b, root.GROUND });
    var permutation: ?[]const u32 = null;
    var prepared = try builder.compilePerm(&permutation);
    defer prepared.deinit();
    defer if (permutation) |map| t.allocator.free(map);
    var ckt = try root.Circuit.instantiate(&prepared, t.allocator);
    defer ckt.deinit();
    // The state the executor publishes for `.acmatch` and `.sens`.
    ckt.setSimState(.{ .kind = .dc });
    const n: usize = ckt.n;
    const x = try t.allocator.alloc(f64, 3 * n);
    defer t.allocator.free(x);
    @memset(x, 0);
    // A 1 V AC source drives its branch row (`RunCtx.ac_drive`).
    const drive = x[n..];
    drive[if (permutation) |map| map[branch] else branch] = 1;
    const out: u32 = if (permutation) |map| map[b] else b;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ctx: root.RunCtx = .{ .circuit = &ckt, .x_op = x[0..n], .probes = &.{}, .source_node = root.GROUND, .source_branch = root.GROUND, .ac_drive = drive, .allocator = arena.allocator(), .scratch_allocator = t.allocator };
    const td = 1e-9;
    const omegas = [_]f64{ 2 * std.math.pi * 1e8, 2 * std.math.pi * 2e8, 2 * std.math.pi * 3e8 };
    const sol = try solveSweep(&ctx, out, root.GROUND, &omegas);
    defer t.allocator.free(sol.all);
    for (omegas, 0..) |w, k| {
        const v = dcxf.at(sol.x(k), n, out);
        try t.expectApproxEqAbs(2.0 / 3.0 * @cos(w * td), v.re, 1e-9);
        try t.expectApproxEqAbs(-2.0 / 3.0 * @sin(w * td), v.im, 1e-9);
    }
    // The caller's state is back, for the DC shift solves of `groupShifts`.
    try t.expectEqual(root.AnalysisKind.dc, ckt.sim.kind);
}
