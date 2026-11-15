//! `Plan`: what the frontend hands the analysis. In: nothing (types
//! only). Out: the queries, the defaults every query starts from, the
//! start state, the sources, what to record, the live values with the
//! writes they replace, the variants and the admission facts. Rows and
//! ids; no pointer back into the frontend. A `Plan` is written once, by
//! the elaborator, and only read afterwards.
//! Cites: none (the contract between the frontend and the analysis).
//!
//! Contents:
//! - `pub const Defaults = struct`
//! - `pub const Start = struct`
//! - `pub const Sources = struct`
//! - `pub const Record = struct`
//! - `pub const Live = struct`, `Live.count(l: Live) u32`, `Live.writesOf(l: Live, k: u32) []const u32`
//! - `pub const Admission = struct`
//! - `pub const Plan = struct`

const std = @import("std");
const assert = std.debug.assert;
const deck = @import("deck.zig");
const numerics = @import("numerics.zig");
const query = @import("query.zig");
const intern = @import("intern.zig");
const expr = @import("expr.zig");
const design = @import("design.zig");
const Name = intern.Name;
const Span = design.Span;

/// What every query starts from: the `.option` tolerances, temperature
/// and integration method.
pub const Defaults = struct {
    tol: numerics.Tolerances = .{},
    /// `.option temp`, °C, when given.
    temp_c: ?f64 = null,
    /// `.option method`, when given.
    method: ?query.Method = null,
};

/// The start state: `.ic` values, `.nodeset` guesses, and the capacitor
/// and inductor `ic=` values only a `uic` start applies.
pub const Start = struct {
    ic: []const deck.Ic = &.{},
    nodeset: []const deck.Ic = &.{},
    uic_ic: []const deck.Ic = &.{},
};

/// The sources analyses name or default to.
pub const Sources = struct {
    /// Node and branch row of the drive source analyses default to.
    source_node: u32 = 0,
    source_branch: u32 = 0,
    /// Row of the last net the deck introduces: the output of statements
    /// that name none.
    output_node: u32 = 0,
    /// AC excitation: n real rows, then n imaginary rows.
    ac_drive: []const f64 = &.{},
    ac_overrides: []const deck.AcOverride = &.{},
    bindings: ?deck.QueryBindings = null,
};

/// What the analysis records: the probed rows with their labels, and the
/// device operating-point variables with theirs.
pub const Record = struct {
    /// MNA rows to publish, parallel to `probe_labels`.
    probes: []const u32 = &.{},
    probe_labels: []const []const u8 = &.{},
    opvars: []const deck.OpVar = &.{},
    opvar_probes: []const u32 = &.{},
    opvar_labels: []const []const u8 = &.{},
};

/// The values that change between variants or with temperature: tape `k`
/// is `ops` rows `tapes[k].start .. tapes[k].start + tapes[k].len`, read
/// over `names` (a `live` leaf's operand is a row of `names`) and
/// `temper`; its value replaces the number writes
/// `writes[first[k] .. first[k + 1]]`, rows of `Design.param` and
/// `Design.value`. The bound circuit knows which parameter ordinal each
/// write landed on (the binder's record), so nothing here is filled in
/// later. `first` has one entry more than `tapes`. `site_ops` and `site_keys` are parallel: a distribution call
/// at tape row `site_ops[j]` (a row of `ops`, ascending) draws under key
/// `site_keys[j]`.
pub const Live = struct {
    /// The swept parameters, in row order, and each one's nominal value.
    names: []const Name = &.{},
    nominal: []const f64 = &.{},
    tapes: []const Span = &.{},
    /// What each tape reads, parallel to `tapes`.
    reads: []const expr.Reads = &.{},
    ops: []const expr.Op = &.{},
    consts: []const f64 = &.{},
    first: []const u32 = &.{},
    writes: []const u32 = &.{},
    site_ops: []const u32 = &.{},
    site_keys: []const u64 = &.{},

    /// The number of live tapes. Asserts the columns agree.
    pub fn count(l: Live) u32 {
        assert(l.reads.len == l.tapes.len);
        assert(l.first.len == l.tapes.len + 1 or l.tapes.len == 0);
        assert(l.names.len == l.nominal.len);
        return @intCast(l.tapes.len);
    }

    /// The number writes tape `k` replaces: rows of `Design.param` and
    /// `Design.value`. Asserts that `k` is a tape.
    pub fn writesOf(l: Live, k: u32) []const u32 {
        assert(k < l.count());
        const lo = l.first[k];
        const hi = l.first[k + 1];
        assert(lo <= hi and hi <= l.writes.len);
        return l.writes[lo..hi];
    }
};

/// The facts `validate` admits or refuses a query by. `topology` is the
/// one home of what the topology check found: the bound circuit needs the
/// transient fallback for an operating point exactly when
/// `topology.no_dc_path` is set.
pub const Admission = struct {
    topology: deck.Topology = .{},
    noise_gaps: []const deck.NoiseGap = &.{},
};

/// Everything the analysis needs besides the bound circuit.
pub const Plan = struct {
    queries: []const query.Query = &.{},
    defaults: Defaults = .{},
    start: Start = .{},
    sources: Sources = .{},
    record: Record = .{},
    live: Live = .{},
    /// The planned variant rows, frozen; the run's growing table is
    /// session state.
    variants: deck.Variants = .{},
    admission: Admission = .{},
    mosra: ?deck.Mosra = null,
};
