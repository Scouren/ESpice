//! Query validation at the analysis boundary: a `Query` and the circuit size
//! in, nothing or an error out. Every numeric option a driver would
//! otherwise trust is checked once, before any allocation; past this point
//! the drivers assert what it established. The frontend runs it on each
//! analysis card's query too, so a card it refuses names its line (#108).
//! Cites: HSPICE [CR .FFT] (the `.fft` bounds); analysis/pss/mhb.zig (the
//! multi-tone box limits).
//!
//! Contents:
//! - `pub const mhb_max_tones`, `pub const mhb_max_box: usize`, `pub const sp_legs_max`
//! - `pub const Error = error{InvalidQueryOptions}`
//! - `pub const DeckError = Error || error{ DcSweepSourceNotFound, UnmodelledNoise, UnreplayedOpVar }`
//! - `pub fn validate(query: requests.Query, n: u32) Error!void`
//! - `pub fn validateDeck(query: requests.Query, n: u32, deck: *const Deck) DeckError!void`
//! - `pub fn envelopeMaxPoints(options: requests.Envelope) u32`
//! - `pub fn matexEstPoints(opts: requests.Matex) u32`

const std = @import("std");
const assert = std.debug.assert;
const requests = @import("query.zig");
const Tolerances = @import("numerics.zig").Tolerances;
const Deck = @import("deck.zig").Deck;
const Topology = @import("deck.zig").Topology;

/// The most tones a multi-tone HB spectrum takes (analysis/pss/mhb.zig).
pub const mhb_max_tones = 8;

/// The largest box a multi-tone HB spectrum enumerates, Π(2H_i + 1).
pub const mhb_max_box: usize = 1 << 22;

/// The most legs (modes) a balanced `.sp` takes: the fixed scratch of its
/// mode basis (analysis/ac/sp_basis.zig `legs_max`).
pub const sp_legs_max = 16;

/// Every way `validate` refuses a query. Nothing is allocated or changed.
pub const Error = error{
    /// A non-finite option, a bad tolerance, a row past the circuit, a zero
    /// count, a step or frequency no driver can take, or a derived table
    /// too large to address; also any query on an empty circuit.
    InvalidQueryOptions,
};

/// Every way `validateDeck` refuses a query.
pub const DeckError = Error || error{
    /// A `.dc` sweep names a (type, index) card the deck does not have.
    DcSweepSourceNotFound,
    /// A `.noise` on a deck whose cards set a noise generator ESPice does
    /// not model (`Deck.noise_gaps`); the log names the first card and key.
    UnmodelledNoise,
    /// A `.tran` on a deck that saves an operating-point variable whose
    /// transient value only the replay serves (`OpVar.dynamic`), when this
    /// run's first row is no operating point (uic, TSTART > 0, `.op
    /// <time>`) or the deck runs no `.tran` its names were resolved for;
    /// the log names the first such variable.
    UnreplayedOpVar,
    /// An operating point on a deck with `Topology.dc_loop`.
    VoltageSourceLoop,
    /// An operating point on a deck with `Topology.cutset`.
    CurrentSourceCutset,
    /// A static operating point on a deck with `Topology.no_dc_path`.
    FloatingNode,
};

/// Row fields, by name, that every query kind having one must keep below n.
const row_fields = .{ "out_node", "out_neg", "out_pos", "osc_node", "output_node", "output_neg", "output_branch", "ac_source_node", "probe_p", "probe_n", "probe_branch", "input_branch", "in_branch", "in_pos", "in_neg", "drive_branch", "drive2_branch", "local_gnd", "in_nodes", "input_nodes" };
/// Counts and iteration limits that must be non-zero.
const count_fields = .{ "n_samples", "n_time_samples", "pss_n_samples", "n_trials", "max_steps", "max_iter", "max_newton", "max_shooting_iter", "carrier_steps_per_period", "periods_per_outer_step", "min_periods_per_step", "max_periods_per_step", "max_outer_steps", "max_points", "m_max", "gmres_restart", "gmres_max_restarts", "max_newton_iter", "pss_max_newton_iter", "pss_shoot_max_iter", "pss_newton_max_iter", "qr_max_iter" };
/// Times and frequencies that must be positive (`Temp` excepted: its
/// `t_stop` is a temperature).
const positive_fields = .{ "f0", "f1", "f2", "f_lo", "f_fundamental", "period", "t_carrier", "dt_init", "dt_min", "t_stop" };
/// Solver tolerances: positive and finite.
const tol_fields = .{ "shooting_tol", "fd_epsilon", "newton_tol", "gmres_tol", "hb_tol", "pss_newton_tol", "pss_shoot_tol", "krylov_tol", "qr_tol", "fd_eps", "envelope_reltol" };
/// Fundamentals: their period must be a usable time step.
const freq_fields = .{ "f0", "f1", "f2", "f_lo", "f_fundamental" };
/// `u32` fields that are neither a row nor a count: a lane index, a Monte
/// Carlo index, and a sample count its own kind bounds (`.fft`).
const plain_fields = .{ "lane", "sample", "np" };

// The tables above are keyed by field name, so they are checked against the
// option structs at compile time, both ways.
comptime {
    @setEvalBranchQuota(200_000);
    const payloads = @typeInfo(requests.Query).@"union".field_types;
    // A table name that no option struct has is a dead row: a field was
    // renamed or removed and its check went with it.
    for (row_fields ++ count_fields ++ positive_fields ++ tol_fields ++ freq_fields ++ plain_fields) |name| {
        const used = for (payloads) |T| {
            if (@hasField(T, name)) break true;
        } else false;
        if (!used) @compileError("validate: table name '" ++ name ++ "' is no field of any query option struct");
    }
    // A row-typed field that no table names would go unchecked.
    for (payloads) |T| {
        const s = @typeInfo(T).@"struct";
        for (s.field_names, s.field_types) |name, F| {
            if (F != u32 and F != ?u32 and F != ?[2]u32) continue;
            const known = for (row_fields ++ count_fields ++ plain_fields) |listed| {
                if (std.mem.eql(u8, name, listed)) break true;
            } else false;
            if (!known) @compileError("validate: " ++ @typeName(T) ++ "." ++ name ++ " is a u32 that row_fields, count_fields and plain_fields do not classify");
        }
    }
}

/// Checks `query` against a circuit of `n` unknowns: finite options, valid
/// tolerances, in-range node and branch indices, positive steps and counts,
/// and representable derived sizes. Fails with `error.InvalidQueryOptions`,
/// also for `n == 0`. Allocates nothing.
pub fn validate(query: requests.Query, n: u32) Error!void {
    if (n == 0) return error.InvalidQueryOptions;
    switch (query) {
        inline else => |o| try checkCommon(@TypeOf(o), o, n),
    }
    try checkKind(query, n);
}

/// `validate`, plus the checks that need the deck: `error.InvalidQueryOptions`
/// when the query's `tol.variant`, an `.mc` variant range or a `.dc` tangent
/// row or a `.tran` one lies past `deck.variants` or among its dropped rows,
/// `error.DcSweepSourceNotFound` when a `.dc` sweep names a card the deck
/// does not have, `error.UnmodelledNoise` for a `.noise` on a deck with
/// `noise_gaps`, `error.UnreplayedOpVar` for a `.tran` whose rows no
/// replay serves a saved operating-point variable over, and a topology
/// error for a query whose operating point `deck.topology` rules out
/// (`admitTopology`). Asserts that a
/// non-empty `deck.variants` has one `starts` entry more than rows.
pub fn validateDeck(query: requests.Query, n: u32, deck: *const Deck) DeckError!void {
    try validate(query, n);
    try admitTopology(query, deck.topology);
    // `count` asserts the table's shape, so it runs only for a query that
    // reads the table: a deck with no variant query may carry any table.
    const rows = deck.variants;
    const variant = switch (query) {
        inline else => |o| o.tol.variant,
    };
    if (variant) |v| if (v < rows.base or v >= rows.count()) return error.InvalidQueryOptions;
    switch (query) {
        .mc => |o| if ((o.variants.count != 0 and o.variants.first < rows.base) or @as(u64, o.variants.first) + o.variants.count > rows.count()) return error.InvalidQueryOptions,
        .dc => |o| {
            try dcTargetExists(o.target, deck);
            if (o.target2) |t2| try dcTargetExists(t2, deck);
            for (o.tangents) |row| if (row < rows.base or row >= rows.count()) return error.InvalidQueryOptions;
        },
        .tran => |o| {
            for (o.tangents) |row| if (row < rows.base or row >= rows.count()) return error.InvalidQueryOptions;
            try opVarsReplay(o, deck);
        },
        // The table's one reader: every other analysis runs on such a deck.
        .noise => if (deck.noise_gaps.len != 0) {
            const gap = deck.noise_gaps[0];
            if (!@import("builtin").is_test) std.log.err("{s}: ESPice does not model its '{s}' noise; .noise refused", .{ gap.card, gap.key });
            return error.UnmodelledNoise;
        },
        .ac, .dcmatch, .disto, .envelope, .four, .hb, .matex, .op, .pac, .pnoise, .pss, .pxf, .pz, .qpss, .sens, .sp, .stb, .temp, .tf, .tran_noise, .hbac, .hbnoise, .hbxf, .phasenoise, .lstb, .acxf, .dcxf, .dcinc, .fft, .acmatch, .dcsens, .hblin => {},
    }
}

/// Refuses `query` when its operating point cannot exist on a deck with
/// `topo`, naming the card or node in the log. Every query but a `uic` one
/// solves an operating point first (`Query.uic`; analysis
/// session_jobs.zig `prerequisite`): a V/L loop that disagrees at DC or a
/// cutset refuses it. A node with no DC path refuses only a static one: a
/// transient's (an `.op` with `tran_op`, or a transient kind; analysis
/// dispatch.zig, `transient`) settles it by OPtran (op_ladder.zig
/// `transientOp`). Under `uic` nothing is solved at DC: the start is one
/// step over a vanishing dt (tran/sim_init.zig `uicStart`), where an
/// inductor's flux and a capacitor's charge hold their initial values, so
/// the V/L loop, the cutset and the capacitor-only node all have a unique
/// solution. A node that neither a DC path nor a capacitor reaches stays
/// singular there too, and the transient fails on it as a solve.
fn admitTopology(query: requests.Query, topo: Topology) DeckError!void {
    if (query.uic()) return;
    const quiet = @import("builtin").is_test; // the test runner fails any test that logs an error
    if (topo.dc_loop) |name| {
        if (!quiet) std.log.err("topology: '{s}' closes a loop of voltage sources and inductors whose KVL disagrees at DC; only a `.tran ... uic` runs it", .{name});
        return error.VoltageSourceLoop;
    }
    if (topo.cutset) |node| {
        if (!quiet) std.log.err("topology: node '{s}' is a current-source cutset: its current sources do not balance and KCL has no DC path to satisfy it", .{node});
        return error.CurrentSourceCutset;
    }
    const static = if (query == .op) !query.op.tran_op else !@as(requests.Kind, query).transient();
    if (static) if (topo.no_dc_path) |node| {
        if (!quiet) std.log.err("topology: node '{s}' has no DC path to ground, so the operating point is not unique", .{node});
        return error.FloatingNode;
    };
}

// What the drivers allocate, not their caps: a cap times n can pass the
// 64-plane ceiling on a 32-bit target (wasm) where the run never comes near
// it. Both live here so the frontend can validate without the analysis
// module; analysis/tran/envelope.zig and matex.zig alias them.

/// Upper bound on envelope rows: every accepted outer step advances at least
/// min_periods_per_step carrier periods, plus the t = 0 row and one row of
/// rounding slack. Asserts options `validate` accepts (a positive carrier
/// and stop time).
pub fn envelopeMaxPoints(options: requests.Envelope) u32 {
    const min_step = @as(f64, @floatFromInt(@max(options.min_periods_per_step, 1))) * options.t_carrier;
    const by_time = @ceil(options.t_stop / min_step);
    const cap: f64 = @floatFromInt(options.max_outer_steps);
    const rows = @min(by_time, cap);
    assert(rows >= 0);
    return @as(u32, @intFromFloat(rows)) + 2;
}

/// The waveform rows MATEX's `run` reserves up front: two per output-capped
/// step, at least 256, at most `max_points`. The waveform grows past it.
pub fn matexEstPoints(opts: requests.Matex) u32 {
    const h_cap = opts.h_output_cap orelse opts.t_stop / 200.0;
    const est = @min(@max(256, opts.t_stop / h_cap * 2.0), @as(f64, @floatFromInt(opts.max_points)));
    assert(est >= 0);
    return @intFromFloat(est);
}

// ---- private ----

/// The checks every option struct gets, driven by which named fields it
/// has. Comptime reflection over the field-name tables above: the axis is
/// the 36 query kinds, and a hand-written check per kind would repeat each
/// rule up to 20 times.
fn checkCommon(comptime T: type, o: T, n: u32) Error!void {
    @setEvalBranchQuota(10000);
    assert(n > 0);
    if (!finite(o)) return error.InvalidQueryOptions;
    try tolerance(o.tol);
    inline for (row_fields) |field| if (@hasField(T, field)) {
        const value = @field(o, field);
        switch (@TypeOf(value)) {
            u32 => if (value >= n) return error.InvalidQueryOptions,
            ?u32 => if (value) |v| if (v >= n) return error.InvalidQueryOptions,
            ?[2]u32 => if (value) |v| for (v) |row| if (row >= n) return error.InvalidQueryOptions,
            else => comptime unreachable, // else: a new index field type needs its arm
        }
    };
    if (@hasField(T, "sweep")) {
        // `.lin` is the one grid that may start at DC; every geometric
        // grid needs a positive first point to step from.
        if (o.sweep.f_start < 0 or o.sweep.f_stop < o.sweep.f_start) return error.InvalidQueryOptions;
        if (o.sweep.kind != .lin and o.sweep.f_start <= 0) return error.InvalidQueryOptions;
        if (o.sweep.points == 0) return error.InvalidQueryOptions;
        if (o.sweep.f_start > 0) try frequency(o.sweep.f_start);
        if (o.sweep.f_stop > 0) try frequency(o.sweep.f_stop);
        _ = try elements(&.{ o.sweep.count(), n, 2 });
    }
    inline for (count_fields) |field| if (@hasField(T, field)) {
        if (@field(o, field) == 0) return error.InvalidQueryOptions;
    };
    inline for (positive_fields) |field| if (@hasField(T, field) and T != requests.Temp) {
        if (@field(o, field) <= 0) return error.InvalidQueryOptions;
    };
    inline for (tol_fields) |field| if (@hasField(T, field)) try positive(@field(o, field));
    inline for (freq_fields) |field| if (@hasField(T, field)) try frequency(@field(o, field));
    if (@hasField(T, "gmres_restart")) {
        _ = try elements(&.{ @as(u64, o.gmres_restart) + 1, @as(u64, o.gmres_restart) + 1 });
        _ = try elements(&.{ @as(u64, o.gmres_restart) + 1, n });
    }
}

/// True when every float reachable from `value` is finite. `anytype`
/// because it recurses through every field type of every option struct.
fn finite(value: anytype) bool {
    return switch (@typeInfo(@TypeOf(value))) {
        .float => std.math.isFinite(value),
        .@"struct" => |s| blk: {
            inline for (s.field_names) |name| if (!finite(@field(value, name))) break :blk false;
            break :blk true;
        },
        .optional => if (value) |v| finite(v) else true,
        .pointer => |p| blk: {
            if (p.size == .slice) for (value) |v| if (!finite(v)) break :blk false;
            break :blk true;
        },
        else => true,
    };
}

/// reltol and trtol scale every acceptance test and step bound, so they must
/// be positive. abstol, vntol and chgtol are absolute floors that ngspice
/// accepts at 0, leaving the relative part alone.
fn tolerance(t: Tolerances) Error!void {
    inline for (.{ "reltol", "residual_tol", "trtol" }) |field| try positive(@field(t, field));
    if (t.abstol < 0 or t.vntol < 0 or t.chgtol < 0 or t.gmin < 0 or t.gmin_start < 0) return error.InvalidQueryOptions;
    if (t.itl1 == 0 or t.itl2 == 0 or t.itl4 == 0) return error.InvalidQueryOptions;
    if (t.dv) |d| if (!(d > 0)) return error.InvalidQueryOptions;
    if (t.temp_c) |c| try kelvin(c);
}

fn positive(value: f64) Error!void {
    if (!std.math.isFinite(value) or value <= 0) return error.InvalidQueryOptions;
}

/// Refuses a temperature at or below absolute zero, as the frontend does.
fn kelvin(celsius: f64) Error!void {
    if (celsius <= -273.15) return error.InvalidQueryOptions;
}

fn frequency(value: f64) Error!void {
    try timeStep(1 / value);
    try positive(2 * std.math.pi * value);
}

fn timeStep(value: f64) Error!void {
    try positive(value);
    // Trapezoidal companion stamps use 2/dt.
    try positive(2 / value);
}

/// Returns the product of `factors`, rejecting any slab too large for 64 f64
/// planes of it to be byte-addressable. A representability ceiling for the
/// unchecked arithmetic downstream, not a memory budget.
fn elements(factors: []const u64) Error!usize {
    // u64, so a caller's `n + 1` cannot wrap a 32-bit usize to a small count.
    var count: u64 = 1;
    for (factors) |factor| count = std.math.mul(u64, count, factor) catch return error.InvalidQueryOptions;
    if (count > std.math.maxInt(usize) / (64 * @sizeOf(f64))) return error.InvalidQueryOptions;
    return @intCast(count);
}

/// The per-kind checks `checkCommon`'s tables cannot express: ranges
/// between fields, derived grid sizes, nested queries. Asserts n > 0.
fn checkKind(query: requests.Query, n: u32) Error!void {
    assert(n > 0);
    switch (query) {
        .dc => |o| {
            const inner = if (o.points.len > 0) o.points.len else try sweep(o.start, o.stop, o.step);
            const outer = if (!o.hasOuter()) 1 else if (o.points2.len > 0) o.points2.len else try sweep(o.start2, o.stop2, o.step2);
            _ = try elements(&.{ inner, outer, o.tangents.len + 1, @as(u64, n) + 1 });
            if (o.lane) |k| if (k >= o.segments()) return error.InvalidQueryOptions;
            // A temperature axis stays above absolute zero, as `.temp`'s
            // does: the frontend's rule, here for a query the API builds.
            if (o.target == .temp) {
                try kelvin(@min(o.start, o.stop));
                for (o.points) |p| try kelvin(p);
            }
            if (o.target2) |outer_target| if (outer_target == .temp) {
                try kelvin(@min(o.start2, o.stop2));
                for (o.points2) |p| try kelvin(p);
            };
        },
        .temp => |o| {
            // The current temperature driver and numPoints are ascending only.
            if (o.t_step <= 0) return error.InvalidQueryOptions;
            try kelvin(@min(o.t_start, o.t_stop));
            const count = try sweep(o.t_start, o.t_stop, o.t_step);
            _ = try elements(&.{ count, @as(u64, n) + 1 });
            if (o.lane) |k| if (k >= count) return error.InvalidQueryOptions;
            try validate(.{ .dc = o.dc_options }, n);
        },
        .mc => |o| {
            if (o.variation < 0) return error.InvalidQueryOptions;
            try validate(.{ .dc = o.dc_options }, n);
            _ = try elements(&.{ o.n_trials, @as(u64, n) + 1 });
            const lanes = if (o.variants.count != 0) o.variants.count else o.n_trials;
            if (o.lane) |k| if (k >= lanes) return error.InvalidQueryOptions;
        },
        .tran => |o| {
            if (o.dt_min > o.dt_init) return error.InvalidQueryOptions;
            if (!(o.xmu >= 0) or o.xmu > 0.5) return error.InvalidQueryOptions;
            if (!(o.t_start >= 0) or o.t_start >= o.t_stop) return error.InvalidQueryOptions;
            if (o.dt_max) |max| if (max <= 0 or max < o.dt_min) return error.InvalidQueryOptions;
            try timeStep(o.dt_min);
            try timeStep(o.dt_init);
            try timeStep(o.requestedCeiling(.api));
            if (o.max_steps == std.math.maxInt(u32)) return error.InvalidQueryOptions;
            if (o.tangents.len != 0 and (o.uic or o.snapshot or o.sources_at_zero)) return error.InvalidQueryOptions;
            // Tangents carry Gear-2's charge history (q1, q2) only, so a
            // higher Gear order would integrate them with a wrong companion.
            if (o.tangents.len != 0 and @backingInt(o.method) > @backingInt(requests.Method.gear_2)) return error.InvalidQueryOptions;
        },
        .tran_noise => |o| {
            if (o.dt_max < o.dt_min or o.dt_min > o.dt_init or o.max_steps == std.math.maxInt(u32)) return error.InvalidQueryOptions;
            if (o.sde) _ = try elements(&.{ n, n });
            try timeStep(o.dt_min);
            try timeStep(o.dt_init);
            try timeStep(o.dt_max);
        },
        .pac, .pxf => |o| {
            if (!std.math.isPowerOfTwo(o.n_time_samples) or @as(u32, o.n_time_samples) < 2 * (2 * @as(u32, o.n_harmonics) + 1))
                return error.InvalidQueryOptions;
            try timeStep((1 / o.f_lo) / @as(f64, @floatFromInt(o.n_time_samples)));
            const bands = 2 * @as(usize, o.n_harmonics) + 1;
            _ = try elements(&.{ bands, n, bands, n });
            _ = try elements(&.{ o.n_time_samples, n, n });
            try frequency(o.sweep.f_stop + @as(f64, @floatFromInt(o.n_harmonics)) * o.f_lo);
        },
        .sp => |o| {
            // A balanced port publishes two modes.
            var modes: usize = @max(o.ports.len, 1);
            for (o.ports) |p| {
                try port(p, n, o.net);
                modes += @intFromBool(p.balanced != null);
            }
            // Only a query with a balanced port goes through the mode basis.
            if (modes > @max(o.ports.len, 1) and modes > sp_legs_max) return error.InvalidQueryOptions;
            // `.net` is `.lin` without group delay or noise, on at most two
            // ideal ports (`Sp.net`).
            if (o.net) {
                const l = o.lin orelse return error.InvalidQueryOptions;
                if (l.group_delay or l.noise or o.ports.len > 2) return error.InvalidQueryOptions;
            }
            _ = try elements(&.{ o.sweep.count(), modes, modes, 2 });
        },
        .four => |o| {
            if (o.n_harmonics == 0 or o.n_harmonics > requests.Four.max_harmonics) return error.InvalidQueryOptions;
            if (o.tran_opts) |tran| {
                try validate(.{ .tran = tran }, n);
            } else {
                try positive(5 / o.f_fundamental);
                try timeStep(1 / (200 * o.f_fundamental));
            }
        },
        .pss => |o| {
            if (o.n_samples == std.math.maxInt(u32) or o.steady_coeff < 0) return error.InvalidQueryOptions;
            try timeStep(o.period / @as(f64, @floatFromInt(o.n_samples)));
            // A spectrum's rows follow the period's (`pss.finish`).
            _ = try elements(&.{ @as(u64, o.n_samples) + 1 + o.harms, @as(u64, n) + 1 });
        },
        .phasenoise => |o| {
            if (o.osc_node == 0 or o.carrier == 0 or o.carrier > o.n_harmonics) return error.InvalidQueryOptions;
            try validate(.{ .hb = o.hb() }, n);
            const bands = 2 * @as(usize, o.n_harmonics) + 1;
            if (o.method != .nlp) _ = try elements(&.{ bands, n, bands, n, 4 });
        },
        .hbac, .hbxf, .hbnoise => |o| {
            // A `v(a,b)` reference is `.hbnoise`'s alone: `.hbac` and `.hbxf`
            // read v(out_node), and their cards refuse one (#201).
            if (query != .hbnoise and o.out_neg != 0) return error.InvalidQueryOptions;
            try validate(.{ .hb = o.hb() }, n);
            const bands = 2 * @as(usize, o.n_sidebands) + 1;
            _ = try elements(&.{ bands, n, bands, n, 4 });
            try frequency(o.sweep.f_stop + @as(f64, @floatFromInt(o.n_sidebands)) * o.f0);
        },
        .pnoise => |o| {
            try timeStep((1 / o.f_fundamental) / @as(f64, @floatFromInt(o.pss_n_samples)));
            _ = try elements(&.{ o.pss_n_samples, n, n });
            try frequency(o.sweep.f_stop + @as(f64, @floatFromInt(o.n_sidebands)) * o.f_fundamental);
        },
        .hblin => |o| {
            for (o.ports) |p| {
                // `.hblin` reads each port in its band, with no mode basis.
                if (p.balanced != null) return error.InvalidQueryOptions;
                try port(p, n, false);
            }
            // The orbit and its conversion matrix are `.hbac`'s, so its
            // harmonic, size and frequency checks apply.
            try validate(.{ .hbac = o.lptv() }, n);
        },
        .hb => |o| try hb(o, n),
        .qpss => |o| {
            // Runs as `.hb TONES=f1 f2 NHARMS=k1 k2`: the same box limits.
            if (o.k1 == 0 and o.k2 == 0) return error.InvalidQueryOptions;
            if (o.k1 > std.math.maxInt(i16) or o.k2 > std.math.maxInt(i16)) return error.InvalidQueryOptions;
            const box = try elements(&.{ 2 * @as(u64, o.k1) + 1, 2 * @as(u64, o.k2) + 1 });
            if (box > mhb_max_box) return error.InvalidQueryOptions;
            _ = try elements(&.{ box, box, 2 * n });
            try frequency(o.f1 * @as(f64, @floatFromInt(@max(o.k1, 1))) + o.f2 * @as(f64, @floatFromInt(@max(o.k2, 1))));
        },
        .disto => |o| {
            _ = try elements(&.{ n, n, n });
            try frequency(o.sweep.f_stop * 2);
            const im = o.plot == .f1pf2 or o.plot == .f1mf2 or o.plot == .twof1mf2;
            if (o.f2_ratio < 0 or (im and o.f2_ratio == 0)) return error.InvalidQueryOptions;
            if (o.f2_ratio != 0) try frequency(o.sweep.f_stop * 2 + o.f2_ratio * o.sweep.f_start);
        },
        .envelope => |o| {
            if (o.min_periods_per_step > o.max_periods_per_step or o.periods_per_outer_step < o.min_periods_per_step or
                o.periods_per_outer_step > o.max_periods_per_step or o.max_outer_steps > std.math.maxInt(u32) - 2)
                return error.InvalidQueryOptions;
            try timeStep(o.t_carrier / @as(f64, @floatFromInt(o.carrier_steps_per_period)));
            try positive(o.t_carrier * @as(f64, @floatFromInt(o.max_periods_per_step)));
            _ = try elements(&.{ envelopeMaxPoints(o), 2 * @as(u64, n) + 1 });
        },
        .matex => |o| {
            try timeStep(o.gamma orelse o.t_stop / 1000);
            try timeStep(o.h_output_cap orelse o.t_stop / 200);
            _ = try elements(&.{ @as(u64, o.m_max) + 1, @as(u64, o.m_max) + 1 });
            _ = try elements(&.{ @as(u64, o.m_max) + 1, n });
            _ = try elements(&.{ matexEstPoints(o), @as(u64, n) + 1 });
        },
        .tf, .pz => {
            _ = try elements(&.{ n, n });
        },
        .lstb => |o| {
            for (o.probes[0..if (o.mode == .single) 1 else 2]) |p|
                if (p.p >= n or p.n >= n or p.branch >= n) return error.InvalidQueryOptions;
            _ = try elements(&.{ o.sweep.count(), n, 4 });
        },
        inline .dcxf, .acxf => |o| {
            for (o.sources) |s| {
                if (s.branch) |br| if (br >= n) return error.InvalidQueryOptions;
                if (s.nodes[0] >= n or s.nodes[1] >= n) return error.InvalidQueryOptions;
            }
            if (query == .acxf) _ = try elements(&.{ @min(o.sources.len, 64), o.sources.len + 1, n, 2 });
        },
        // HSPICE's bounds [CR .FFT]: 4 <= NP <= 2^27, a window inside the run.
        .fft => |o| {
            // Bounds first: `isPowerOfTwo` asserts a positive argument.
            if (o.np < 4 or o.np > 1 << 27 or !std.math.isPowerOfTwo(o.np)) return error.InvalidQueryOptions;
            if (!(o.start >= 0) or !(o.stop > o.start) or o.stop > o.tran.t_stop) return error.InvalidQueryOptions;
            try validate(.{ .tran = o.tran }, n);
        },
        // The AC form's sweep takes `.ac`'s checks; its drive rows are rows.
        .sens => |o| if (o.ac) |grid| {
            try validate(.{ .ac = .{ .sweep = grid } }, n);
            for (o.ac_sources) |src| if (src.pos >= n or src.neg >= n) return error.InvalidQueryOptions;
        },
        // The common checks cover these whole.
        .ac, .dcmatch, .noise, .op, .stb, .dcinc, .acmatch, .dcsens => {},
    }
}

/// Returns the point count of an ascending or descending linear sweep.
fn sweep(start: f64, stop: f64, step: f64) Error!usize {
    const count = requests.gridCount(start, stop, step);
    if (count == 0) return error.InvalidQueryOptions;
    // Repeated-addition sweeps must make representable progress at both ends.
    if (start != stop and (start + step == start or stop + step == stop)) return error.InvalidQueryOptions;
    assert(count >= 1);
    return count;
}

/// Refuses a port whose rows (a balanced port's − leg's too) are out of
/// range or whose z0 is not positive, and a balanced port under `.net`,
/// whose ports are ideal.
fn port(p: requests.Port, n: u32, net: bool) Error!void {
    const branch_ok = p.branch < n or (net and p.branch == requests.Port.no_branch);
    if (p.node >= n or p.neg >= n or !branch_ok or !(p.z0 > 0)) return error.InvalidQueryOptions;
    if (p.balanced) |leg| if (net or leg.node >= n or leg.neg >= n or leg.branch >= n) return error.InvalidQueryOptions;
}

/// A driven or autonomous single-tone HB, or a driven multi-tone one whose
/// mixing box stays inside `mhb_max_box`.
fn hb(o: requests.Hb, n: u32) Error!void {
    if (o.n_harmonics == 0 or o.subharms == 0) return error.InvalidQueryOptions;
    if (o.extra_tones.len == 0) {
        const bands = 2 * @as(usize, o.n_harmonics) + 1;
        _ = try elements(&.{ bands, n, bands, n });
        _ = try elements(&.{ bands, bands });
        return frequency(o.f0 * @as(f64, @floatFromInt(o.n_harmonics)));
    }
    if (o.osc_node != 0 or o.extra_harmonics.len != o.extra_tones.len or o.extra_tones.len >= mhb_max_tones)
        return error.InvalidQueryOptions;
    var box: usize = 2 * @as(usize, o.n_harmonics) + 1;
    var top = o.f0 * @as(f64, @floatFromInt(o.n_harmonics));
    for (o.extra_tones, o.extra_harmonics) |f, h| {
        try positive(f);
        if (h == 0 or h > std.math.maxInt(i16)) return error.InvalidQueryOptions;
        box = try elements(&.{ box, 2 * @as(u64, h) + 1 });
        top += f * @as(f64, @floatFromInt(h));
    }
    if (box > mhb_max_box) return error.InvalidQueryOptions;
    _ = try elements(&.{ box, box, 2 * n });
    try frequency(top);
}

/// The same (type, ordinal) lookup `dc.run` does, made before anything is
/// allocated for the sweep.
fn dcTargetExists(target: requests.Dc.SweepTarget, deck: *const Deck) DeckError!void {
    const d = switch (target) {
        .temp => return,
        .device => |d| d,
    };
    for (deck.cards) |card| {
        if (card.index == d.index and card.type == d.type) return;
    }
    return error.DcSweepSourceNotFound;
}

/// `error.UnreplayedOpVar` when `deck` saves a variable whose `.tran` value
/// the replay serves (`OpVar.dynamic`) and run `o` cannot have it: its
/// first row is no operating point to replay from (`analysis/post/
/// opvars.zig`), or the frontend resolved the variable for a deck that
/// runs no `.tran`, so it carries neither `charging` nor `companion`.
fn opVarsReplay(o: requests.Tran, deck: *const Deck) DeckError!void {
    const from_op = o.t_start <= 0 and !o.uic and !o.snapshot;
    for (deck.opvars) |v| if (v.dynamic and !(from_op and (v.charging or v.companion != null))) {
        if (!@import("builtin").is_test) std.log.err("{s}: ESPice reads its .tran value by replaying a .tran the deck runs from its operating point; this .tran refused", .{v.label});
        return error.UnreplayedOpVar;
    };
}

test "an empty circuit validates nothing" {
    try std.testing.expectError(error.InvalidQueryOptions, validate(.{ .op = .{} }, 0));
    try validate(.{ .op = .{} }, 1);
}

test "sweep counts the points of an ascending or descending grid, and refuses one it cannot step" {
    try std.testing.expectEqual(@as(usize, 11), try sweep(0, 1, 0.1));
    try std.testing.expectEqual(@as(usize, 5), try sweep(4, 0, -1));
    try std.testing.expectEqual(@as(usize, 1), try sweep(3, 3, 1));
    try std.testing.expectError(error.InvalidQueryOptions, sweep(0, 1, 0));
    try std.testing.expectError(error.InvalidQueryOptions, sweep(0, 1, -1));
    try std.testing.expectError(error.InvalidQueryOptions, sweep(0, 1e10, 1e-10));
    // One step of 1 cannot move 1e20.
    try std.testing.expectError(error.InvalidQueryOptions, sweep(1e20, 1e20 + 1e5, 1));
}

test "elements refuses a product past the 64-plane ceiling or one that overflows" {
    try std.testing.expectEqual(@as(usize, 24), try elements(&.{ 2, 3, 4 }));
    try std.testing.expectEqual(@as(usize, 1), try elements(&.{}));
    const ceiling = std.math.maxInt(usize) / (64 * @sizeOf(f64));
    try std.testing.expectEqual(ceiling, try elements(&.{ceiling}));
    try std.testing.expectError(error.InvalidQueryOptions, elements(&.{ceiling + 1}));
    try std.testing.expectError(error.InvalidQueryOptions, elements(&.{ std.math.maxInt(usize), 2 }));
}

test "envelopeMaxPoints and matexEstPoints bound their tables" {
    // 1 s of 1 ms carriers, at least 4 periods a step: 250 steps + 2.
    try std.testing.expectEqual(@as(u32, 252), envelopeMaxPoints(.{ .t_carrier = 1e-3, .t_stop = 1, .min_periods_per_step = 4 }));
    // The outer-step cap wins when it is the smaller.
    try std.testing.expectEqual(@as(u32, 12), envelopeMaxPoints(.{ .t_carrier = 1e-3, .t_stop = 1, .max_outer_steps = 10 }));
    // Default output cap t_stop / 200: 400 rows; the 256 floor; the max_points ceiling.
    try std.testing.expectEqual(@as(u32, 400), matexEstPoints(.{ .t_stop = 1 }));
    try std.testing.expectEqual(@as(u32, 256), matexEstPoints(.{ .t_stop = 1, .h_output_cap = 0.5 }));
    try std.testing.expectEqual(@as(u32, 300), matexEstPoints(.{ .t_stop = 1, .max_points = 300, .h_output_cap = 1e-6 }));
}

/// A deck with no cards, variants or facts, for the `validateDeck` tests.
const bare_deck: Deck = .{
    .probes = &.{},
    .probe_labels = &.{},
    .source_node = 0,
    .source_branch = 0,
    .output_node = 0,
    .ac_drive = &.{},
    .title = "",
    .n_devices = 0,
    .ic = &.{},
    .deck_tol = .{},
    .deck_temp = null,
    .deck_method = null,
    .queries = &.{},
    .bindings = .{ .v_names = &.{}, .i_names = &.{}, .v_branches = &.{}, .v_pos = &.{}, .v_neg = &.{}, .i_pos = &.{}, .i_neg = &.{}, .v_distof1 = &.{}, .ports = &.{} },
    .cards = &.{},
    .ac_overrides = &.{},
};

test "validateDeck refuses a variant past the deck's table" {
    var deck = bare_deck;
    deck.variants = .{ .labels = &.{ "a", "b" }, .temp_c = &.{ null, null }, .axis = &.{ 0, 1 }, .starts = &.{ 0, 0, 0 } };
    try validateDeck(.{ .op = .{ .tol = .{ .variant = 1 } } }, 2, &deck);
    try std.testing.expectError(error.InvalidQueryOptions, validateDeck(.{ .op = .{ .tol = .{ .variant = 2 } } }, 2, &deck));
    try validateDeck(.{ .mc = .{ .variants = .{ .first = 1, .count = 1 } } }, 2, &deck);
    try std.testing.expectError(error.InvalidQueryOptions, validateDeck(.{ .mc = .{ .variants = .{ .first = 1, .count = 2 } } }, 2, &deck));
    // u32 overflow of first + count is still past the table.
    try std.testing.expectError(error.InvalidQueryOptions, validateDeck(.{ .mc = .{ .variants = .{ .first = std.math.maxInt(u32), .count = 2 } } }, 2, &deck));
    try std.testing.expectError(error.InvalidQueryOptions, validateDeck(.{ .dc = .{ .target = .temp, .tangents = &.{2} } }, 2, &deck));
    // Tangents carry Gear-2's history only; Gear-3..6 is refused.
    try validateDeck(.{ .tran = .{ .t_stop = 1e-9, .method = .gear_2, .tangents = &.{1} } }, 2, &deck);
    try std.testing.expectError(error.InvalidQueryOptions, validateDeck(.{ .tran = .{ .t_stop = 1e-9, .method = .gear_3, .tangents = &.{1} } }, 2, &deck));
    try validateDeck(.{ .tran = .{ .t_stop = 1e-9, .method = .gear_6 } }, 2, &deck);
    try std.testing.expectError(error.DcSweepSourceNotFound, validateDeck(.{ .dc = .{ .target = .{ .device = .{ .type = @fromBackingInt(0) } } } }, 2, &deck));
}

test "validateDeck refuses a topology fact only for the queries whose operating point it rules out" {
    // Oracle: the list by hand, from what each analysis solves first. A uic
    // transient (and a .four over one) solves none; a transient (also .pss,
    // an .op that starts one) solves OPtran's; .op, .dc, .pz and .mc a
    // static one.
    var deck = bare_deck;
    const uic_tran: requests.Query = .{ .tran = .{ .t_stop = 1e-9, .uic = true } };
    const tran: requests.Query = .{ .tran = .{ .t_stop = 1e-9 } };
    const static = [_]requests.Query{ .{ .op = .{} }, .{ .dc = .{ .target = .temp } }, .{ .pz = .{} }, .{ .mc = .{} } };
    const transient = [_]requests.Query{ tran, .{ .op = .{ .tran_op = true } }, .{ .pss = .{ .period = 1e-9 } } };
    deck.topology = .{ .dc_loop = "l1" };
    try validateDeck(uic_tran, 2, &deck);
    try validateDeck(.{ .four = .{ .f_fundamental = 1e9, .tran_opts = .{ .t_stop = 1e-9, .uic = true } } }, 2, &deck);
    for (static ++ transient) |q| try std.testing.expectError(error.VoltageSourceLoop, validateDeck(q, 2, &deck));
    deck.topology = .{ .cutset = "out", .no_dc_path = "out" };
    try validateDeck(uic_tran, 2, &deck);
    for (static ++ transient) |q| try std.testing.expectError(error.CurrentSourceCutset, validateDeck(q, 2, &deck));
    deck.topology = .{ .no_dc_path = "x" };
    try validateDeck(uic_tran, 2, &deck);
    for (transient) |q| try validateDeck(q, 2, &deck);
    for (static) |q| try std.testing.expectError(error.FloatingNode, validateDeck(q, 2, &deck));
}

test "a non-finite float anywhere in a query refuses it, inside slices and optionals too" {
    // Oracle: validate's contract ("finite options"), at each shape `finite`
    // walks, on fields no other check reads: a slice entry (`Dc.points`), an
    // optional inside a nested struct (`tol.temp_c`), a plain field
    // (`Disto.ac_phase`).
    const t = std.testing;
    const nan = std.math.nan(f64);
    try validate(.{ .dc = .{ .points = &.{ 0, 1 } } }, 4);
    try t.expectError(error.InvalidQueryOptions, validate(.{ .dc = .{ .points = &.{ 0, nan } } }, 4));
    try validate(.{ .op = .{ .tol = .{ .temp_c = 27 } } }, 4);
    try t.expectError(error.InvalidQueryOptions, validate(.{ .op = .{ .tol = .{ .temp_c = nan } } }, 4));
    const disto: requests.Disto = .{ .sweep = .{ .f_start = 1, .f_stop = 10 }, .output_node = 1 };
    try validate(.{ .disto = disto }, 4);
    var bad = disto;
    bad.ac_phase = std.math.inf(f64);
    try t.expectError(error.InvalidQueryOptions, validate(.{ .disto = bad }, 4));
}

test "a .dc temperature sweep below absolute zero is refused, as .temp is" {
    // Oracle: absolute zero is -273.15 degC, and `.temp` already refuses
    // the same range (the control). Red at b788538d: the `.dc` form passed
    // (confirmed by run, CD-1).
    try std.testing.expectError(error.InvalidQueryOptions, validate(.{ .temp = .{ .t_start = -300, .t_stop = -280, .t_step = 10 } }, 2));
    try std.testing.expectError(error.InvalidQueryOptions, validate(.{ .dc = .{ .target = .temp, .start = -300, .stop = -280, .step = 10 } }, 2));
    // The outer axis and an explicit grid are held to the same floor.
    try std.testing.expectError(error.InvalidQueryOptions, validate(.{ .dc = .{ .start = 0, .stop = 1, .step = 1, .target2 = .temp, .start2 = -300, .stop2 = -280, .step2 = 10 } }, 2));
    try std.testing.expectError(error.InvalidQueryOptions, validate(.{ .dc = .{ .target = .temp, .points = &.{ 27, -273.15 } } }, 2));
    // Above the floor it runs, and a device sweep may go as low as it likes.
    try validate(.{ .dc = .{ .target = .temp, .start = -273, .stop = -270, .step = 1 } }, 2);
    try validate(.{ .dc = .{ .start = -300, .stop = -280, .step = 10 } }, 2);
}

test ".hblin is held to the HB checks of its siblings" {
    // Oracle: `.hbac` linearizes about the same `.hb` orbit and already
    // refuses each of these (the controls). Red at b788538d: `.hblin`
    // passed with no harmonics (confirmed by run, CD-1).
    const grid: requests.FreqSweep = .{ .f_start = 1, .f_stop = 10 };
    try std.testing.expectError(error.InvalidQueryOptions, validate(.{ .hbac = .{ .f0 = 1e9, .n_harmonics = 0, .out_node = 1, .sweep = grid } }, 4));
    try std.testing.expectError(error.InvalidQueryOptions, validate(.{ .hblin = .{ .f0 = 1e9, .n_harmonics = 0, .sweep = grid, .ports = &.{} } }, 4));
    // A well-formed one still validates.
    try validate(.{ .hblin = .{ .f0 = 1e9, .sweep = grid, .ports = &.{} } }, 4);
}

test "an output row past the circuit is refused on every kind that names one" {
    // Oracle: `validate`'s contract ("in-range node and branch indices"),
    // on the fields `checkKind` used to test a second time. Green before
    // and after the second test is deleted; the spec author checked that it
    // goes red when `row_fields` loses one of these names.
    const t = std.testing;
    const n: u32 = 4;
    const grid: requests.FreqSweep = .{ .f_start = 1, .f_stop = 10 };
    const tran: requests.Tran = .{ .t_stop = 1e-6 };
    const bad = [_]requests.Query{
        .{ .tran_noise = .{ .t_stop = 1e-6, .out_node = n } },
        .{ .tran_noise = .{ .t_stop = 1e-6, .out_neg = n } },
        .{ .pac = .{ .f_lo = 1e3, .out_node = n, .sweep = grid } },
        .{ .pxf = .{ .f_lo = 1e3, .out_node = n, .sweep = grid } },
        .{ .dcxf = .{ .output_node = 1, .output_neg = n, .sources = &.{} } },
        .{ .dcxf = .{ .output_node = 1, .output_branch = n, .sources = &.{} } },
        .{ .acxf = .{ .sweep = grid, .output_node = 1, .output_neg = n, .sources = &.{} } },
        .{ .acxf = .{ .sweep = grid, .output_node = 1, .output_branch = n, .sources = &.{} } },
        .{ .fft = .{ .tran = tran, .out_pos = n, .start = 0, .stop = 1e-6, .label = "v(x)" } },
        .{ .fft = .{ .tran = tran, .out_pos = 1, .out_neg = n, .start = 0, .stop = 1e-6, .label = "v(x)" } },
    };
    for (bad) |q| try t.expectError(error.InvalidQueryOptions, validate(q, n));
    // The same queries with every row in range validate.
    const good = [_]requests.Query{
        .{ .tran_noise = .{ .t_stop = 1e-6, .out_node = 3, .out_neg = 3 } },
        .{ .pac = .{ .f_lo = 1e3, .out_node = 3, .sweep = grid } },
        .{ .pxf = .{ .f_lo = 1e3, .out_node = 3, .sweep = grid } },
        .{ .dcxf = .{ .output_node = 1, .output_neg = 3, .output_branch = 3, .sources = &.{} } },
        .{ .acxf = .{ .sweep = grid, .output_node = 1, .output_neg = 3, .output_branch = 3, .sources = &.{} } },
        .{ .fft = .{ .tran = tran, .out_pos = 3, .out_neg = 3, .start = 0, .stop = 1e-6, .label = "v(x)" } },
    };
    for (good) |q| try validate(q, n);
}

test "gridCount counts a linear grid by hand, and is 0 for one no u32 counts" {
    // Oracle: the points written out. 0, 0.1, ... 1 is 11 points; 4, 3, 2,
    // 1, 0 is 5; a zero span is its one point; 0 to 1 by 0.3 stops at 0.9,
    // 4 points. No count: a zero step, a step away from the stop, a NaN or
    // infinite end, and 1e20 intervals, more than a u32 holds.
    const t = std.testing;
    const count = requests.gridCount;
    try t.expectEqual(@as(u32, 11), count(0, 1, 0.1));
    try t.expectEqual(@as(u32, 5), count(4, 0, -1));
    try t.expectEqual(@as(u32, 1), count(3, 3, 1));
    try t.expectEqual(@as(u32, 4), count(0, 1, 0.3));
    const none = [_][3]f64{ .{ 0, 1, 0 }, .{ 3, 3, 0 }, .{ 0, 1, -1 }, .{ 0, std.math.nan(f64), 1 }, .{ 0, std.math.inf(f64), 1 }, .{ 0, 1e10, 1e-10 } };
    for (none) |g| try t.expectEqual(@as(u32, 0), count(g[0], g[1], g[2]));
    // `Dc.segments` and `validate` count the same grid: 1024 points are 64
    // segments of 16, and the sweep validates.
    const dc: requests.Dc = .{ .start = 0, .stop = 1023, .step = 1 };
    try t.expectEqual(@as(u32, 64), dc.segments());
    try validate(.{ .dc = dc }, 2);
}

test "a node with no DC path refuses .qpss, as it refuses .hb" {
    // Oracle: the admission rule (`admitTopology`): a static operating
    // point on a node with no DC path is not unique, and `.qpss`, a
    // two-tone harmonic balance, solves one first. `.hb` is the control.
    // Red at b788538d: `.qpss` was admitted (confirmed by deck run: `.hb`
    // returned FloatingNode, `.qpss` exited 0).
    var deck = bare_deck;
    deck.topology = .{ .no_dc_path = "x" };
    try std.testing.expectError(error.FloatingNode, validateDeck(.{ .hb = .{ .f0 = 1e3 } }, 2, &deck));
    try std.testing.expectError(error.FloatingNode, validateDeck(.{ .qpss = .{ .f1 = 1e3, .f2 = 1.1e3 } }, 2, &deck));
    // With a DC path both are admitted.
    deck.topology = .{};
    try validateDeck(.{ .hb = .{ .f0 = 1e3 } }, 2, &deck);
    try validateDeck(.{ .qpss = .{ .f1 = 1e3, .f2 = 1.1e3 } }, 2, &deck);
}

test ".net is held to its documented form: .lin set, no group delay, no noise, at most two ports" {
    // Oracle: `Sp.net`'s contract (query/small_signal.zig: "`lin` is set,
    // without group delay or noise") and the leaf's two-port scratch
    // (analysis/ac/sp_network.zig `netRow`). Red at b788538d: the
    // group-delay form passed, and the leaf then read x[4294967295]
    // (study-analysis-ac, confirmed by run).
    const grid: requests.FreqSweep = .{ .f_start = 1e5, .f_stop = 1e5 };
    const open = requests.Port.no_branch;
    const three = [_]requests.Port{ .{ .node = 1, .branch = open }, .{ .node = 2, .branch = open }, .{ .node = 3, .branch = open } };
    try validate(.{ .sp = .{ .sweep = grid, .ports = three[0..1], .net = true, .lin = .{} } }, 4);
    try validate(.{ .sp = .{ .sweep = grid, .ports = three[0..2], .net = true, .lin = .{} } }, 4);
    try std.testing.expectError(error.InvalidQueryOptions, validate(.{ .sp = .{ .sweep = grid, .ports = three[0..1], .net = true, .lin = .{ .group_delay = true } } }, 4));
    try std.testing.expectError(error.InvalidQueryOptions, validate(.{ .sp = .{ .sweep = grid, .ports = three[0..1], .net = true, .lin = .{ .noise = true } } }, 4));
    try std.testing.expectError(error.InvalidQueryOptions, validate(.{ .sp = .{ .sweep = grid, .ports = three[0..1], .net = true } }, 4));
    try std.testing.expectError(error.InvalidQueryOptions, validate(.{ .sp = .{ .sweep = grid, .ports = &three, .net = true, .lin = .{} } }, 4));
    // Without `.net`, `.lin` keeps its group delay and its noise.
    const wired = [_]requests.Port{.{ .node = 1, .branch = 2 }};
    try validate(.{ .sp = .{ .sweep = grid, .ports = &wired, .lin = .{ .group_delay = true, .noise = true } } }, 4);
}

test "a balanced .sp is refused past sp_legs_max legs" {
    // Oracle: by counting. A balanced port publishes two modes, so one
    // balanced port and 15 single-ended ones are 17 legs, one past the mode
    // basis's 16 (analysis/ac/sp_basis.zig `legs_max`); with 14 single-ended
    // ones it is 16 legs and is admitted. Single-ended ports alone use no
    // mode basis, so 17 of them are admitted. Red at b788538d: the 17-leg
    // query passed here and failed in the leaf with no card line
    // (study-analysis-ac, confirmed by deck run).
    const grid: requests.FreqSweep = .{ .f_start = 1e5, .f_stop = 1e5 };
    var ports: [17]requests.Port = @splat(.{ .node = 1, .branch = 2 });
    try validate(.{ .sp = .{ .sweep = grid, .ports = &ports } }, 4);
    ports[0].balanced = .{ .node = 2, .neg = 0, .branch = 3 };
    try validate(.{ .sp = .{ .sweep = grid, .ports = ports[0..15] } }, 4);
    try std.testing.expectError(error.InvalidQueryOptions, validate(.{ .sp = .{ .sweep = grid, .ports = ports[0..16] } }, 4));
}
