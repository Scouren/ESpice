//! Left-looking Gilbert-Peierls sparse LU with threshold partial pivoting,
//! a numeric refactor that replays the frozen pattern and pivot sequence,
//! and forward/transpose solves. The caller supplies the column ordering.
//! In: a CSC pattern, its values and a column order. Out: L, U and the
//! pivot sequence, and solutions of A x = b and A^T x = b.
//! Background: dev/solvers/gilbert-peierls-lu.md, klu-pipeline.md,
//! refactor-tape-2026-09.md, gpu-lu.md (the census); KLU's threshold
//! pivoting; ngspice Sparse 1.3 spfactor.c (ExchangeRowsAndCols, the row
//! exchange the scaled pivot and the want hand-off stand in for); #45.
//! This file holds the factor's tables and entry points; the full factor
//! is `lu_factor.zig` (with `lu_panel.zig`), the replay `lu_replay.zig`.
//!
//! Contents:
//! - `pub const instrument = @import("build_options").lu_instrument`
//! - `pub const SparseLu = struct`
//!   - `pub const FactorError = error`
//!   - `pub fn init(gpa: Allocator, n: u32, col_ptr: []const u32, q: []const u32) Allocator.Error!Self`
//!   - `pub fn deinit(self: *Self, gpa: Allocator) void`
//!   - `pub fn factor(self: *Self, gpa: Allocator, col_ptr: []const u32, row_idx: []const u32, vals: []const f64, pivot_tol: f64) FactorError!void`
//!   - `pub const test_access = if (@import("builtin").is_test) .{`
//!   - `pub fn refactor(self: *Self, col_ptr: []const u32, vals: []const f64, growth_limit: f64) error{SingularMatrix}!void`
//!   - `pub const Replay = lu_replay.Replay`
//!   - `pub const NoWait = lu_replay.NoWait`
//!   - `pub fn replay(self: *Self, col_ptr: []const u32, vals: []const f64, growth_limit: f64) Replay`
//!   - `pub fn solve(self: *Self, b: []const f64, x: []f64) void`
//!   - `pub fn solveT(self: *Self, b: []const f64, x: []f64) void`

const std = @import("std");
const assert = std.debug.assert;
const lu_factor = @import("lu_factor.zig");
const lu_replay = @import("lu_replay.zig");
const lu_runs = @import("lu_runs.zig");
const lu_runs_census = @import("lu_runs_census.zig");
/// `-Dlu-instrument`: compiles the `ZP_LU_STATS` fill print and census.
pub const instrument = @import("build_options").lu_instrument;
const Allocator = std.mem.Allocator;

/// Sparse LU. Arrays are SoA; the DFS workspace is touched
/// only by a full `factor`.
pub const SparseLu = struct {
    const Self = @This();

    n: u32,
    /// Borrowed column ordering: pivot step k factors column q[k].
    q: []const u32,
    /// Original row -> pivot step.
    pinv: []u32,
    /// L, strictly lower with unit diagonal, CSC over pivot steps. Row
    /// indices are pivot steps once `factor` returns.
    lp: []u32,
    li: std.ArrayList(u32) = .empty,
    lx: std.ArrayList(f64) = .empty,
    /// U, strictly upper, CSC over pivot steps. Each column's rows are in
    /// the topological order the triangular solve visited them, which is
    /// the order `refactor` replays.
    up: []u32,
    ui: std.ArrayList(u32) = .empty,
    ux: std.ArrayList(f64) = .empty,
    udiag: []f64,
    /// prow[p] = pinv[row_idx[p]]: A entry p -> its permuted row.
    prow: []u32,
    /// Pivot steps that got a fabricated unit pivot (see `voidUnknown`).
    void_col: []bool,
    /// CSC entries in a fabricated pivot's row or column. A replay is
    /// valid only while all of them stay zero.
    void_slots: std.ArrayList(u32) = .empty,
    /// Pivot steps whose diagonal passed only the row-scaled threshold
    /// test. Such a pivot sits far below its raw column max, so the
    /// refactor growth monitor skips these steps.
    scaled_pivot: []bool,
    /// Full-factor DFS scan end of L[:,s]: lp[s+1], or just past the row
    /// pivoted at step s+1 when every later entry of L[:,s] is in
    /// L[:,s+1] (that child's walk has marked them all).
    lend: []u32,
    /// Full-factor scratch: a dense copy of each supernode that starts
    /// on an L column of at least `panel_min_rows`, so a later column
    /// applies a run of its steps as vector updates. `sn_of[s]` is the
    /// panel holding step s, or NONE.
    sn_of: []u32,
    /// Row -> slot in the open panel.
    sn_slot: []u32,
    /// DFS stack companion of `pstack`: for a row whose step lies in a
    /// panel, the last panel step its visit covered (`enterPanel`); NONE
    /// for any other row.
    sn_end: []u32,
    /// Full-factor scratch: the walk takes panel runs whole (`enter`).
    /// Set, for the rest of the factor, once panels hold 4/5 of the L
    /// entries stored so far: 0.86-0.98 on the resistor grids, at most
    /// 0.68 on the chain/ring_bsim4_10k re-pivots, whose factors keep the
    /// plain walk's order, bitwise.
    sn_dfs: bool = false,
    panels: std.ArrayList(Panel) = .empty,
    panel_rows: std.ArrayList(u32) = .empty,
    panel_vals: std.ArrayList(f64) = .empty,
    /// Small-matrix refactor tape: one {dst, l, u} slot triple per flop,
    /// `tv[dst] -= tv[l] * tv[u]`, in refactor order. Empty above
    /// `tape_max_flops`, where `refactor` runs the column loop instead.
    tape: std.ArrayList([3]u32) = .empty,
    /// Column k's flops are tape[tape_col[k]..tape_col[k+1]].
    tape_col: []u32,
    /// A entry p -> its slot in `tv`.
    amap: []u32,
    /// L entry -> its column; built only with a tape.
    lsrc: std.ArrayList(u32) = .empty,
    /// Tape slot values: ux ++ udiag ++ lx ++ one discard slot.
    tv: std.ArrayList(f64) = .empty,
    /// Dense accumulator, all-zero on entry to and exit from every public
    /// call, errors included. `factor` reads unscattered fill rows as 0,
    /// and `refactor` zeroes each slot as it consumes it rather than
    /// clearing the pattern up front.
    w: []f64,
    /// Solve workspace; also panel scratch during `factor`.
    y: []f64,
    /// rscale[r] = 1 / max_j |A[r][j]|, by original row; 0 for an all-zero
    /// row, which is how `lu_factor.voidUnknown` knows equation r holds no
    /// unknown. Recomputed by each `factor`.
    rscale: []f64,
    /// Full-factor scratch: `want[c]` is the row column c tries first,
    /// `want_of` its inverse. When column c pivots on row r != want[c],
    /// the column that wanted r inherits want[c] (see `factor`).
    want: []u32,
    want_of: []u32,
    /// prev[c]: the row the last successful factor pivoted column c on,
    /// saved when a re-pivot starts.
    prev: []u32,
    /// L plus U entries of the last factor that started without a pivot
    /// sequence: the fill the column ordering was chosen for.
    base_lu: usize = 0,
    /// A bound on L plus U entries under diagonal pivots in this column
    /// order (`order.diagFill`), set by the owner: a factor that starts
    /// without a pivot sequence and grows past `fill_cap * diag_fill`
    /// restarts on the diagonal pivots. 0 leaves it uncapped.
    diag_fill: u64 = 0,
    /// A re-pivot whose L plus U grows past `fill_cap * base_lu` is
    /// abandoned for the previous pivot sequence. 0 disables the cap.
    fill_cap: f64 = 0,
    /// The capped re-pivot keeps a previous pivot only while it is at least
    /// this fraction of its column max, the test a refactor applies
    /// (`direct` sets its `refactor_growth_limit`); a smaller one is
    /// threshold-pivoted like a zero one (#45).
    keep_min: f64 = 0,
    /// Print every full factor's fill and census (`direct.Knobs.stats`);
    /// read only under `instrument`.
    stats: bool = false,
    /// Lever C1 (`direct.Knobs.perf.c1`): each `factor` builds `runs`, and
    /// `refactor` then applies supernode runs as dense panel updates,
    /// bitwise the column loop. Off leaves `runs` empty.
    runs_on: bool = false,
    /// Lever C1's run tables of the current pivot epoch (`lu_runs.zig`).
    runs: lu_runs.Tables = .{},
    /// Lever C8: `factorPass` starts each column from `prev` under the
    /// threshold test (`lu_reorder.zig`'s retry). False outside it.
    want_prev: bool = false,
    /// DFS workspace, alive only inside `factor` (`scratch_u32`): the
    /// per-column visit mark (pivot step + 1), the reach in finish order,
    /// the DFS stack, and each stacked row's resume offset into its L
    /// column.
    flag: []u32,
    topo: []u32,
    stack: []u32,
    pstack: []u32,
    factored: bool = false,
    /// The largest |L| entry over the monitored steps (not `scaled_pivot`)
    /// of the last successful column replay that ran the growth monitor,
    /// or null when the last kernel to write L did not record it. A step's
    /// entries are v / d for its column's values v, so their max is the
    /// rounded max|v| / |d|, rounding being monotonic; the step's own
    /// pivot joins that max, so the value is at least 1. Lets `direct`'s
    /// replay check skip its O(|L|) scan.
    replay_mult: ?f64 = null,
    /// Bumped by every successful `factor`: a new pattern and pivot
    /// sequence, so device tables built from the old ones are stale.
    pattern_epoch: u32 = 0,

    /// `SingularMatrix`: some column has no finite nonzero pivot and is
    /// not a structurally void unknown.
    pub const FactorError = error{ OutOfMemory, SingularMatrix };

    /// Allocates every workspace. `q` is borrowed and must outlive the
    /// SparseLu; the row indices arrive with `factor`. Asserts that `q` has
    /// n entries and `col_ptr` n + 1.
    pub fn init(
        gpa: Allocator,
        n: u32,
        col_ptr: []const u32,
        q: []const u32,
    ) Allocator.Error!Self {
        assert(q.len == n);
        assert(col_ptr.len == @as(usize, n) + 1);
        const nnz = col_ptr[n];
        // ponytail: pre-size L and U to max(nnz, 2n), typical circuit
        // fill; tune from a fill profile if first factors reallocate.
        const est_lu: usize = @max(nnz, 2 * @as(usize, n));

        var self = Self{
            .n = n,
            .q = q,
            .pinv = &.{},
            .lp = &.{},
            .up = &.{},
            .udiag = &.{},
            .prow = &.{},
            .void_col = &.{},
            .scaled_pivot = &.{},
            .lend = &.{},
            .sn_of = &.{},
            .sn_slot = &.{},
            .sn_end = &.{},
            .tape_col = &.{},
            .amap = &.{},
            .w = &.{},
            .y = &.{},
            .rscale = &.{},
            .flag = &.{},
            .topo = &.{},
            .stack = &.{},
            .pstack = &.{},
            .want = &.{},
            .want_of = &.{},
            .prev = &.{},
        };
        errdefer self.deinit(gpa);
        self.pinv = try gpa.alloc(u32, n);
        self.lp = try gpa.alloc(u32, @as(usize, n) + 1);
        self.up = try gpa.alloc(u32, @as(usize, n) + 1);
        self.udiag = try gpa.alloc(f64, n);
        self.prow = try gpa.alloc(u32, nnz);
        self.void_col = try gpa.alloc(bool, n);
        self.scaled_pivot = try gpa.alloc(bool, n);
        self.tape_col = try gpa.alloc(u32, @as(usize, n) + 1);
        self.amap = try gpa.alloc(u32, nnz);
        self.w = try gpa.alloc(f64, n);
        self.y = try gpa.alloc(f64, n);
        self.prev = try gpa.alloc(u32, n);
        try self.li.ensureTotalCapacity(gpa, est_lu);
        try self.lx.ensureTotalCapacity(gpa, est_lu);
        try self.ui.ensureTotalCapacity(gpa, est_lu);
        try self.ux.ensureTotalCapacity(gpa, est_lu);
        @memset(self.w, 0);
        return self;
    }

    /// Frees every buffer `init` and `factor` allocated; `q` stays the
    /// caller's.
    pub fn deinit(self: *Self, gpa: Allocator) void {
        lu_factor.dropScratch(self, gpa);
        inline for (.{ self.pinv, self.lp, self.up, self.prow, self.prev, self.void_col, self.scaled_pivot, self.tape_col, self.amap, self.udiag, self.w, self.y }) |s|
            gpa.free(s);
        inline for (.{ &self.tape, &self.lsrc, &self.tv, &self.panels, &self.panel_rows, &self.panel_vals, &self.void_slots, &self.li, &self.lx, &self.ui, &self.ux }) |l|
            l.deinit(gpa);
        self.runs.deinit(gpa);
    }

    /// Full symbolic and numeric factorization. Per column: DFS reach,
    /// sparse triangular solve, threshold pivot (diagonal preferred),
    /// store L and U. Rebuilds the pattern, pivot sequence and replay
    /// tapes. `SingularMatrix` also when a value is NaN or inf.
    /// On error the factorization is unusable (`factored` false).
    /// Invalidates slices of L and U, which may reallocate, and bumps
    /// `pattern_epoch` on success: a LaneLu or device table built on the
    /// old factor must be rebuilt.
    ///
    /// A re-pivot (a factor after a successful one, which the caller runs
    /// when `refactor` fails) that fills past `fill_cap * base_lu` restarts
    /// on the previous pivot sequence, keeping every old pivot that still
    /// passes `keep_min`. Measured on the chain_bsim4_10k operating point's
    /// diverging Newton steps (values up to 1e60): threshold pivoting
    /// sent 4,503 of 44,925 columns off the diagonal and filled 34x
    /// against 2.6x (dev/solvers/gilbert-peierls-lu.md, "Re-pivoting").
    /// Any other factor that fills past `fill_cap * diag_fill` restarts the
    /// same way on the diagonal, and fails as singular when that passes the
    /// cap too: the cold operating point of chain_bsim4_100k (446k
    /// unknowns) pivoted off it so often that each factor took 400-570 s,
    /// and a capped re-pivot inherits that fill.
    ///
    /// Asserts that the pattern is the one `init` was sized for and that
    /// `pivot_tol` lies in [0, 1].
    pub fn factor(
        self: *Self,
        gpa: Allocator,
        col_ptr: []const u32,
        row_idx: []const u32,
        vals: []const f64,
        pivot_tol: f64,
    ) FactorError!void {
        assert(col_ptr.len == @as(usize, self.n) + 1);
        assert(col_ptr[self.n] == self.prow.len);
        assert(row_idx.len >= self.prow.len);
        assert(vals.len >= self.prow.len);
        assert(pivot_tol >= 0);
        assert(pivot_tol <= 1);
        try lu_factor.holdScratch(self, gpa);
        defer lu_factor.dropScratch(self, gpa);
        const repivot = self.factored and self.fill_cap > 0 and self.base_lu > 0;
        var cap: usize = std.math.maxInt(usize);
        if (repivot) {
            for (self.pinv, 0..) |step, r| self.prev[self.q[step]] = @intCast(r);
            cap = @intFromFloat(@min(self.fill_cap * @as(f64, @floatFromInt(self.base_lu)), 1e18));
        } else if (self.fill_cap > 0 and self.diag_fill > 0) {
            for (self.prev, 0..) |*r, c| r.* = @intCast(c);
            cap = @intFromFloat(@min(self.fill_cap * @as(f64, @floatFromInt(self.diag_fill)), 1e18));
        }
        if (try lu_factor.factorPass(self, gpa, col_ptr, row_idx, vals, pivot_tol, cap, false)) {
            if (instrument and self.stats)
                std.debug.print("lu-stats: factor passed {d} L+U entries; keeping the previous (or diagonal) pivots\n", .{cap});
            // The diagonal retry is held to the same cap: values that fill
            // past it even on the diagonal (the cold start above, 48M
            // entries) are no factor worth having, and the caller's
            // continuation (gmin stepping, a smaller step) does better.
            if (try lu_factor.factorPass(self, gpa, col_ptr, row_idx, vals, pivot_tol, if (repivot) std.math.maxInt(usize) else cap, true))
                return error.SingularMatrix;
        }
        assert(self.factored);
        if (self.runs_on) lu_runs.build(self, gpa) catch |err| {
            self.factored = false;
            return err;
        };
        if (instrument and self.stats)
            lu_runs_census.print(self, gpa, col_ptr) catch |e| std.debug.print("lu-runs: {s}\n", .{@errorName(e)});
        if (!repivot) self.base_lu = self.li.items.len + self.ui.items.len;
    }

    /// Private kernels and the fixtures of `sparse_lu_tests.zig` for the
    /// solver's tests; empty outside test builds.
    pub const test_access = if (@import("builtin").is_test) .{
        .scatterAxpy = lu_replay.scatterAxpy,
        .refactorColumns = lu_replay.refactorColumns,
        .TestSystem = @import("sparse_lu_tests.zig").TestSystem,
        .overflow_case = @import("sparse_lu_tests.zig").overflow_case,
    } else {};

    /// Numeric refactor: the last factor's pattern and pivot sequence,
    /// new values, no allocation. Fails when a pivot is zero or
    /// non-finite or falls below `growth_limit` times its column max (steps
    /// in `scaled_pivot` excepted; 0 disables the test), an L or U entry is
    /// non-finite, or a fabricated pivot's row or column turned nonzero;
    /// the caller then runs a full `factor`, and the old factors are
    /// unusable until it does. Asserts that a `factor` has succeeded and that `col_ptr` and
    /// `vals` cover its pattern. Allocates nothing and leaves `w` all-zero
    /// on every path.
    pub fn refactor(
        self: *Self,
        col_ptr: []const u32,
        vals: []const f64,
        growth_limit: f64,
    ) error{SingularMatrix}!void {
        assert(self.factored);
        assert(col_ptr.len == @as(usize, self.n) + 1);
        assert(vals.len >= self.prow.len);
        for (self.void_slots.items) |p| {
            if (vals[p] != 0) return error.SingularMatrix;
        }
        if (self.tv.items.len != 0) return lu_replay.refactorTape(self, vals, growth_limit);
        if (self.runs.admitted) return lu_replay.refactorPanels(self, col_ptr, vals, growth_limit);
        return lu_replay.refactorColumns(self, col_ptr, vals, growth_limit);
    }

    /// One factor's slices for a column replay (`lu_replay.zig`).
    pub const Replay = lu_replay.Replay;
    /// The `ready` argument of `Replay.columnPanels` for a schedule whose
    /// U steps are final before each column starts.
    pub const NoWait = lu_replay.NoWait;

    /// The column replay's inputs for new `vals`, for `refactorColumns` and
    /// for callers that replay columns in their own schedule
    /// (`subtree.Plan`). Asserts as `refactor` does.
    pub fn replay(self: *Self, col_ptr: []const u32, vals: []const f64, growth_limit: f64) Replay {
        assert(self.factored);
        assert(col_ptr.len == @as(usize, self.n) + 1);
        assert(vals.len >= self.prow.len);
        return .{
            .li = self.li.items,
            .lx = self.lx.items,
            .ui = self.ui.items,
            .ux = self.ux.items,
            .lp = self.lp,
            .up = self.up,
            .prow = self.prow,
            .udiag = self.udiag,
            .q = self.q,
            .void_col = self.void_col,
            .scaled_pivot = self.scaled_pivot,
            .col_ptr = col_ptr,
            .vals = vals,
            .growth_limit = growth_limit,
            .runs = self.runs.view(),
        };
    }

    /// x = A^-1 b. `b` and `x` may alias. Requires the last `factor` or
    /// `refactor` to have succeeded; garbage otherwise. O(nnz(L+U)).
    /// Asserts that a `factor` has succeeded, that `b` has n entries and
    /// `x` at least n.
    pub fn solve(self: *Self, b: []const f64, x: []f64) void {
        assert(self.factored);
        assert(b.len == self.n);
        assert(x.len >= self.n);
        const li = self.li.items;
        const lx = self.lx.items;
        const ui = self.ui.items;
        const ux = self.ux.items;
        // Locals for the same aliasing reason as `refactorColumns`.
        const y = self.y;
        const lp = self.lp;
        const up = self.up;
        const pinv = self.pinv;
        const udiag = self.udiag;

        // y = P b
        for (b, 0..) |bi, r| y[pinv[r]] = bi;

        // Forward through unit-lower L.
        if (self.tv.items.len != 0) {
            // Tape matrices: one flat pass over L. Skipping a zero y[k]
            // matches the column loop, signed zeros included.
            for (li, lx, self.lsrc.items) |r, l, k| {
                const yk = y[k];
                if (yk != 0) y[r] -= l * yk;
            }
        } else for (0..self.n) |k| {
            const yk = y[k];
            if (yk == 0) continue;
            lu_replay.scatterAxpy(y, li, lx, lp[k], lp[k + 1], yk);
        }

        // Back through U.
        var k = self.n;
        while (k > 0) {
            k -= 1;
            const zk = y[k] / udiag[k];
            y[k] = zk;
            if (zk == 0) continue;
            lu_replay.scatterAxpy(y, ui, ux, up[k], up[k + 1], zk);
        }

        // x = Q^-1 z
        for (self.q, 0..) |c, j| x[c] = y[j];
    }

    /// x = A^-T b, for adjoint analyses. A = P^-1 L U Q^-1, so
    /// A^-T = P^T L^-T U^-T Q^T. `b` and `x` may alias. Same preconditions
    /// and asserts as `solve`.
    pub fn solveT(self: *Self, b: []const f64, x: []f64) void {
        assert(self.factored);
        assert(b.len == self.n);
        assert(x.len >= self.n);
        const li = self.li.items;
        const lx = self.lx.items;
        const ui = self.ui.items;
        const ux = self.ux.items;
        // Locals for the same aliasing reason as `refactorColumns`; the
        // running `yk` does the same subtractions in the same order.
        const y = self.y;
        const lp = self.lp;
        const up = self.up;
        const pinv = self.pinv;
        const udiag = self.udiag;

        for (self.q, 0..) |c, k| y[k] = b[c];

        // Forward through U^T, gathering.
        for (0..self.n) |k| {
            var yk = y[k];
            for (up[k]..up[k + 1]) |p| yk -= ux[p] * y[ui[p]];
            y[k] = yk / udiag[k];
        }

        // Back through unit-upper L^T, gathering.
        var k = self.n;
        while (k > 0) {
            k -= 1;
            var yk = y[k];
            for (lp[k]..lp[k + 1]) |p| yk -= lx[p] * y[li[p]];
            y[k] = yk;
        }

        for (0..self.n) |r| x[r] = y[pinv[r]];
    }

    // ---- private ----

    /// Supernode steps [first, last]. Its rows are L[:,first]'s: first
    /// the block rows of steps first+1..last (slot t-first-1), then the
    /// rest. Values are column-major, `nrows` per member step.
    const Panel = struct { first: u32, last: u32, row_off: u32, val_off: u32 };

    comptime {
        assert(@sizeOf(Panel) == 16);
    }
};
