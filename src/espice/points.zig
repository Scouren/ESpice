//! Live-parameter points in, query rows and their measures out: the
//! `set_params` and `append_points` rows a sizing loop appends, the tangent
//! rows beside them, the warm operating point they start from, and the
//! `.meas` values, slopes and releases read back per point. A point is a
//! run of consecutive requested queries on one variant row.
//! Cites: dev/analysis/variants.md §5 (re-evaluation without a re-parse).
//!
//! Contents:
//! - `pub const Reason = enum(u32)`
//! - `pub fn setParams(self: *Problem, names: []const []const u8, values: []const f64) !void`
//! - `pub fn appendPoints(self: *Problem, values: []const f64, count: usize, options: requests.PointOptions) !QueryId`
//! - `pub fn checkPoint(self: *const Problem, point: requests.PointOptions) error{UnknownMeasure}!void`
//! - `pub fn tangentDeck(self: *Problem, scratch: Allocator, jobs: []Query, h: f64, steps: [][]const f64) !void`
//! - `pub fn keepSteps(self: *Problem, id: QueryId, steps: []const f64) Allocator.Error!void`
//! - `pub fn freeTangentSteps(self: *Problem) void`
//! - `pub fn solveWarmOp(self: *Problem, jobs: []const Query) !void`
//! - `pub fn pointMeasures(self: *const Problem, first: QueryId, names: []const []const u8, out: []f64, reasons: []Reason) !void`
//! - `pub fn releasePoints(self: *Problem, first: QueryId, count: usize) !void`
//! - `pub fn pointTangents(self: *const Problem, first: QueryId, count: usize, names: []const []const u8, out: []f64) !void`
//! - `pub fn variantOf(job: Query) ?u32`
//! - `pub fn tempOf(job: Query) ?f64`
//! - `pub fn trialOf(variants: core.Variants, job: Query) ?u64`
//! - `pub fn opvarCards(deck: *const core.Deck, reads: []bool) void`
//! - `pub fn block(session: *const Session, id: QueryId, k: usize) !output.Result`

const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const analysis = @import("analysis");
const core = @import("core");
const frontend = @import("frontend");
const output = @import("output");
const optimizer = @import("optimizer.zig");
const Problem = @import("Problem.zig");
const requests = core.query;
const Query = requests.Query;
const QueryId = requests.QueryId;
const Session = analysis.session.Session;

/// Why a point produced no value, or not all of them: the C API's
/// ESPICE_REASON_* codes.
pub const Reason = enum(u32) {
    ok = 0,
    no_convergence = 1,
    timestep_too_small = 2,
    singular_matrix = 3,
    measure_not_found = 4,
    measure_unresolved = 5,
    aborted = 6,
    model_bin_not_found = 7,
    topology_changed = 8,
    invalid_parameter = 9,
    device_refused = 10,
    other = 255,

    /// The reason a query that failed with `err` gives.
    pub fn of(err: anyerror) Reason {
        return switch (err) {
            error.OpDidNotConverge, error.HbDidNotConverge, error.QpssDidNotConverge, error.PzDidNotConverge, error.MatexDidNotConverge, error.EnvelopeDidNotConverge, error.PacDidNotConverge => .no_convergence,
            error.TimestepTooSmall => .timestep_too_small,
            error.SingularMatrix, error.Singular, error.FloatingNode => .singular_matrix,
            error.MeasureBoundExceeded => .aborted,
            error.ModelBinNotFound => .model_bin_not_found,
            error.TopologyChanged, error.NoiseTopologyChanged => .topology_changed,
            error.NonFiniteParameter => .invalid_parameter,
            error.DeviceRefused => .device_refused,
            // `err` is anyerror: the full name stays with the query
            // (`QueryInfo.failure`).
            else => .other,
        };
    }
};

/// `Prepared.tuning`'s payload: the re-evaluator of the live parameters.
const Tuning = @typeInfo(@FieldType(frontend.Prepared, "tuning")).optional.child;

/// Sets each global `.param` in `names` to its value for every query
/// appended afterwards (`Problem.set_params` documents the contract).
/// Asserts that the new template index exists.
pub fn setParams(self: *Problem, names: []const []const u8, values: []const f64) !void {
    const tuning = self.prepared.tuning orelse return error.UnknownParameter;
    if (names.len != values.len) return error.InvalidArgument;
    // The optimizer and MOSRA rewrite the variant table once; let them
    // run before rows are appended to it.
    try optimizer.runPending(self);
    try self.session.templates.ensureUnusedCapacity(self.session.allocator, 1);
    const change = try tuning.set(&self.prepared.circuit, self.prepared.deck.variants, names, values);
    // The capacity was reserved above.
    if (change.built) |c| self.session.addTemplate(c) catch unreachable;
    assert(change.template <= self.session.templates.items.len);
    self.session.template = change.template;
    self.prepared.deck.variants = change.variants;
    self.variant = change.variants.count() - 1;
    assert(self.variant.? < self.prepared.deck.variants.count());
}

/// Appends `count` points, each the deck's analyses at one row of `values`
/// (`Problem.append_points` documents the contract), and returns point 0's
/// first query id. Asserts that `values` holds `count` rows.
pub fn appendPoints(self: *Problem, values: []const f64, count: usize, options: requests.PointOptions) !QueryId {
    const tuning = self.prepared.tuning orelse return error.NoLiveParameters;
    const p = self.live.len;
    assert(values.len == count * p);
    if (count == 0) return error.InvalidArgument;
    try checkPoint(self, options);
    const deck = &self.prepared.deck;
    for (deck.queries) |job| if (variantOf(job) != null) return error.SweptTemplate;
    try optimizer.runPending(self);
    const lone_op = [_]Query{.{ .op = .{ .tol = deck.deck_tol } }};
    const template_jobs: []const Query = if (deck.queries.len == 0) &lone_op else deck.queries;
    try self.checkOutput(&self.prepared, template_jobs);
    const tangent = options.tangent_step > 0;
    if (tangent) for (template_jobs) |job| if (job == .tran and !optimizer.tangentable(self, job)) return error.TangentsUnavailable;
    if (options.warm_start) try solveWarmOp(self, template_jobs);
    var arena_state = std.heap.ArenaAllocator.init(self.gpa);
    defer arena_state.deinit();
    const scratch = arena_state.allocator();
    const j = template_jobs.len;
    const jobs = try scratch.alloc(Query, count * j);
    const templates = try scratch.alloc(u32, count * j);
    const refused = try scratch.alloc(?analysis.session.PointError, count);
    // Each point's tangent steps, kept with its transient.
    const steps = try scratch.alloc([]const f64, count);
    // A built template becomes the session's current one; `set_params`
    // rows appended later keep theirs.
    const current = self.session.template;
    defer self.session.template = current;
    // Room to mark every row this call makes, a point's own and its tangent
    // rows, before it makes any; a failed call's rows are freed.
    const rows_before = deck.variants.count();
    const rows_most = rows_before + count * (1 + if (tangent) p else 0);
    if (self.point_rows.bit_length < rows_most) try self.point_rows.resize(self.gpa, rows_most, false);
    if (self.freed_rows.bit_length < rows_most) try self.freed_rows.resize(self.gpa, rows_most, false);
    var appended = false;
    errdefer if (!appended) self.freed_rows.setRangeValue(.{ .start = rows_before, .end = deck.variants.count() }, true);
    for (0..count) |i| {
        const point_values = values[i * p ..][0..p];
        try self.session.templates.ensureUnusedCapacity(self.session.allocator, 1);
        refused[i] = null;
        const template = if (tuning.setAt(&self.prepared.circuit, deck.variants, self.live, point_values)) |change| built: {
            // The capacity was reserved above.
            if (change.built) |c| self.session.addTemplate(c) catch unreachable;
            deck.variants = change.variants;
            break :built change.template;
        } else |err| failed: {
            refused[i] = switch (err) {
                error.UnsupportedCard => error.TopologyChanged,
                error.ModelBinNotFound => error.ModelBinNotFound,
                error.InvalidArgument => error.NonFiniteParameter,
                error.OutOfMemory => |e| return e,
                // Any other failure belongs to this point's values (a device
                // rejecting them as it builds), not to the batch.
                else => |e| other: {
                    std.log.warn("point {d}: {s}", .{ i, @errorName(e) });
                    break :other error.PointRefused;
                },
            };
            deck.variants = try tuning.refusedRow(deck.variants);
            break :failed 0;
        };
        const row = deck.variants.count() - 1;
        const rows: []const u32 = if (tangent and refused[i] == null) try tangentRows(self, scratch, tuning, point_values, options.tangent_step, &steps[i]) else &.{};
        if (rows.len == 0) steps[i] = &.{};
        for (template_jobs, jobs[i * j ..][0..j], templates[i * j ..][0..j]) |job, *copy, *t| {
            copy.* = job;
            switch (copy.*) {
                inline else => |*o| o.tol.variant = row,
            }
            if (copy.* == .tran) {
                copy.tran.point = options;
                copy.tran.tangents = rows;
            }
            t.* = template;
        }
    }
    const ids = try scratch.alloc(QueryId, jobs.len);
    _ = try self.session.appendAt(jobs, templates, ids);
    appended = true;
    self.point_rows.setRangeValue(.{ .start = rows_before, .end = deck.variants.count() }, true);
    // Each id was just appended, so every lookup below finds it.
    for (refused, 0..) |r, i| if (r) |err| for (ids[i * j ..][0..j]) |id| self.session.refuse(id, err) catch unreachable;
    // A point owns its OP: nothing appended later reads either.
    for (ids) |id| self.session.markFinal(id) catch unreachable;
    if (tangent) for (jobs, ids, 0..) |job, id, k| if (job == .tran and steps[k / j].len != 0) try keepSteps(self, id, steps[k / j]);
    assert(ids.len == count * j);
    return ids[0];
}

/// `error.UnknownMeasure` for a `point.abort_measure` no card names.
pub fn checkPoint(self: *const Problem, point: requests.PointOptions) error{UnknownMeasure}!void {
    if (point.abort_measure.len == 0) return;
    if (measureIndex(self.prepared.deck.measures, point.abort_measure) == null) return error.UnknownMeasure;
}

/// Gives each transient of `jobs` one tangent row per live parameter at its
/// nominal value, moved by `h` as `appendPoints` moves it, and its steps in
/// `steps`. The rows and the steps live in `scratch`, which must outlive
/// the append of `jobs`. `error.NoLiveParameters` without live parameters,
/// `error.TangentsUnavailable` for a transient that cannot integrate them.
/// Asserts that `steps` is as long as `jobs`.
pub fn tangentDeck(self: *Problem, scratch: Allocator, jobs: []Query, h: f64, steps: [][]const f64) !void {
    assert(steps.len == jobs.len);
    assert(h > 0);
    const tuning = self.prepared.tuning orelse return error.NoLiveParameters;
    const values = try scratch.alloc(f64, self.live.len);
    for (values, self.live) |*v, k| v.* = tuning.values[k];
    const current = self.session.template;
    defer self.session.template = current;
    for (jobs, steps) |*job, *s| if (job.* == .tran) {
        if (!optimizer.tangentable(self, job.*)) return error.TangentsUnavailable;
        job.tran.tangents = try tangentRows(self, scratch, tuning, values, h, s);
    };
}

/// Keeps a copy of `steps`, the tangent steps of transient `id`, in
/// `Problem.tangent_steps` until `releasePoints` or `freeTangentSteps`
/// frees it. All-or-nothing. Asserts one step per live parameter and that
/// `id` has none kept yet.
pub fn keepSteps(self: *Problem, id: QueryId, steps: []const f64) Allocator.Error!void {
    assert(steps.len == self.live.len);
    assert(!self.tangent_steps.contains(id));
    try self.tangent_steps.ensureUnusedCapacity(self.gpa, 1);
    self.tangent_steps.putAssumeCapacity(id, try self.gpa.dupe(f64, steps));
}

/// Frees every kept tangent step table and the map itself: `Problem.deinit`'s
/// part, and `Problem.init`'s when it fails after keeping some.
pub fn freeTangentSteps(self: *Problem) void {
    var freed: usize = 0;
    var it = self.tangent_steps.valueIterator();
    while (it.next()) |steps| : (freed += 1) self.gpa.free(steps.*);
    assert(freed == self.tangent_steps.count());
    self.tangent_steps.deinit(self.gpa);
    self.tangent_steps = .empty;
    assert(self.tangent_steps.count() == 0);
}

/// Solves the template's nominal operating point into `Deck.warm_op`, once,
/// with the tolerances of the first transient in `jobs` (else the first
/// query's); nothing without a job that reads one. A nominal point that
/// does not converge leaves it empty, so every point starts cold; one the
/// deck's topology rules out is refused at its admission
/// (`core.validate.validateDeck`), said once, before any job runs.
pub fn solveWarmOp(self: *Problem, jobs: []const Query) !void {
    if (self.prepared.deck.warm_op.len != 0) return;
    // Nothing reads it when every job starts from `.ic` (`uic`): on
    // chain_bsim4_100k that cold OP alone ran for hours before a `uic`
    // transient that needs none.
    for (jobs) |job| {
        if (!job.uic()) break;
    } else return;
    assert(jobs.len != 0);
    const tran_op, var tol = for (jobs) |job| {
        if (job == .tran) break .{ true, job.tran.tol };
    } else switch (jobs[0]) {
        inline else => |o| .{ false, o.tol },
    };
    tol.warm_op = false;
    tol.variant = null;
    tol.temp_c = null;
    var session = Session.init(self.query_memory.allocator(), self.io, &self.prepared.circuit, &self.prepared.deck, self.session.config);
    defer session.deinit();
    var id: [1]QueryId = undefined;
    _ = try session.append(&.{.{ .op = .{ .tol = tol, .tran_op = tran_op } }}, &id);
    try session.runAll(.{ .quantum = .completion });
    // A failure leaves the deck's queries to the cold ladder.
    const x = try session.operatingPoint(id[0]) orelse return;
    self.prepared.deck.warm_op = try self.arena.allocator().dupe(f64, x);
    assert(self.prepared.deck.warm_op.len == x.len);
}

/// Writes the `.meas` cards `names` of `reasons.len` points into `out`
/// (`Problem.point_measures` documents the contract). Asserts that
/// `out.len == reasons.len * names.len`.
pub fn pointMeasures(self: *const Problem, first: QueryId, names: []const []const u8, out: []f64, reasons: []Reason) !void {
    assert(out.len == reasons.len * names.len);
    const session = &self.session;
    const measures = self.prepared.deck.measures;
    var arena_state = std.heap.ArenaAllocator.init(self.gpa);
    defer arena_state.deinit();
    const scratch = arena_state.allocator();
    const cards = try cardIndices(scratch, measures, names);
    const outputs = session.outputs.items;
    const ends = try pointEnds(self, scratch, first, reasons.len);
    const values = try scratch.alloc(f64, measures.len);
    const missing = try scratch.alloc(bool, measures.len);
    for (reasons, 0..) |*reason, k| {
        const row = out[k * names.len ..][0..names.len];
        @memset(row, std.math.nan(f64));
        const ids = outputs[ends[k]..ends[k + 1]];
        reason.* = for (ids) |id| {
            if (try queryFailure(session, id)) |err| break .of(err);
        } else .ok;
        if (reason.* != .ok) continue;
        var evaluated: ?QueryId = null;
        for (cards, row) |card, *dst| {
            const kind = measures[card].analysis;
            const source = try measureSource(session, ids, kind);
            var why: Reason = .measure_not_found;
            if (source) |q| {
                // Cards of one analysis share its evaluation.
                if (evaluated != q) output.measure.card.evaluateOutcomes(measures, kind, try block(session, q, 0), values, missing);
                evaluated = q;
                dst.* = values[card];
                if (!missing[card]) why = .measure_unresolved;
            }
            if (std.math.isNan(dst.*) and reason.* == .ok) reason.* = why;
        }
    }
}

/// Frees `count` points from `first` (`Problem.release_points` documents
/// the contract). Errors as `pointMeasures`.
pub fn releasePoints(self: *Problem, first: QueryId, count: usize) !void {
    var arena_state = std.heap.ArenaAllocator.init(self.gpa);
    defer arena_state.deinit();
    const ends = try pointEnds(self, arena_state.allocator(), first, count);
    assert(ends.len == count + 1);
    const outputs = self.session.outputs.items;
    // Dependents before the OPs they read.
    var k = ends[count];
    while (k > ends[0]) {
        k -= 1;
        try self.session.release(outputs[k]);
        if (self.tangent_steps.fetchRemove(outputs[k])) |kept| self.gpa.free(kept.value);
    }
    assert(k == ends[0]);
    for (outputs[ends[0]..ends[count]]) |id| {
        const job = try self.session.query(id);
        if (variantOf(job)) |v| freeRow(self, v);
        if (job == .tran) for (job.tran.tangents) |v| freeRow(self, v);
    }
    dropFreedRows(self);
}

/// The slopes d(card)/d(live parameter) of the `.tran` cards `names` at
/// `count` points from `first` (`Problem.point_tangents` documents the
/// contract). Asserts that `out.len == count * names.len * live params`.
pub fn pointTangents(self: *const Problem, first: QueryId, count: usize, names: []const []const u8, out: []f64) !void {
    const p = self.live.len;
    assert(out.len == count * names.len * p);
    const measures = self.prepared.deck.measures;
    var arena_state = std.heap.ArenaAllocator.init(self.gpa);
    defer arena_state.deinit();
    const scratch = arena_state.allocator();
    // Validates the names and points and gives each point's reason.
    const base = try scratch.alloc(f64, count * names.len);
    const reasons = try scratch.alloc(Reason, count);
    try pointMeasures(self, first, names, base, reasons);
    // `pointMeasures` checked every name.
    const cards = cardIndices(scratch, measures, names) catch |err| switch (err) {
        error.OutOfMemory => |e| return e,
        error.UnknownMeasure => unreachable,
    };
    const values = try scratch.alloc(f64, measures.len);
    const v0 = try scratch.alloc(f64, measures.len);
    @memset(out, std.math.nan(f64));
    const session = &self.session;
    const outputs = session.outputs.items;
    // `pointMeasures` found `first` among the outputs.
    var at = (try session.outputIndex(first)).?;
    for (0..count) |i| {
        // Point i's queries share one variant row; its transient carries the steps.
        const row = variantOf(try session.query(outputs[at]));
        var tran: ?QueryId = null;
        while (at < outputs.len and variantOf(try session.query(outputs[at])) == row) : (at += 1) {
            if (tran == null and self.tangent_steps.contains(outputs[at])) tran = outputs[at];
        }
        const q = tran orelse continue;
        if ((try session.info(q)).status != .complete) continue;
        const steps = self.tangent_steps.get(q).?;
        assert(steps.len == p);
        output.measure.card.evaluateOutcomes(measures, .tran, try block(session, q, 0), v0, null);
        for (steps, 0..) |h, k| {
            output.measure.card.evaluateOutcomes(measures, .tran, try block(session, q, k + 1), values, null);
            for (cards, 0..) |card, c| {
                // No slope for a card that reads an operating-point variable.
                if (self.opvar_cards[card]) continue;
                out[(i * names.len + c) * p + k] = (values[card] - v0[card]) / h;
            }
        }
    }
}

/// The variant row `job` runs at, or null for the nominal circuit.
pub fn variantOf(job: Query) ?u32 {
    return switch (job) {
        inline else => |o| o.tol.variant,
    };
}

/// The temperature `job` runs at alone (`Tolerances.temp_c`); null at the deck's.
pub fn tempOf(job: Query) ?f64 {
    return switch (job) {
        inline else => |o| o.tol.temp_c,
    };
}

/// The Monte Carlo trial number `job` runs, read off its row of `variants`:
/// the row's kind is `monte` and its label is the trial alone (`monte=3`).
/// Null for the nominal circuit, for a row of any other kind (a `.step`
/// over a parameter named `monte` is no trial), and for a trial of an
/// `.alter` run (`alter=1, monte=3`), whose statistics need a run label
/// that neither the printed block nor `espice-measures/1` has. Asserts
/// that a trial row's axis is its trial number, a whole number from 0.
pub fn trialOf(variants: core.Variants, job: Query) ?u64 {
    const v = variantOf(job) orelse return null;
    if (variants.kindAt(v) != .monte) return null;
    if (!std.mem.startsWith(u8, variants.labelAt(v), "monte=")) return null;
    const axis = variants.axisAt(v);
    assert(axis >= 0);
    assert(axis == @trunc(axis));
    return @intFromFloat(axis);
}

/// Sets `reads[i]` for each `.meas` card of `deck` that reads a device
/// operating-point variable (`Deck.opvars`): one of its vectors is an
/// opvar's label (compared without case, as result columns are), or its
/// expression reads a card that does. A tangent block holds such a column
/// at the run's own parameters, without the variable's direct
/// d/d(parameter) term, so no slope may be read off it. Asserts one entry
/// of `reads` per card.
pub fn opvarCards(deck: *const core.Deck, reads: []bool) void {
    const measures = deck.measures;
    assert(reads.len == measures.len);
    for (measures, reads) |m, *r| r.* = readsVector(deck.opvars, m);
    // A card that reads a marked card reads the variable too. Each pass
    // marks at least one more card or is the last: `measures.len` at most.
    var passes: usize = 0;
    while (passes < measures.len) : (passes += 1) {
        var grew = false;
        for (measures, reads) |m, *r| if (!r.* and readsMarked(m, reads)) {
            r.* = true;
            grew = true;
        };
        if (!grew) break;
    }
    assert(passes <= measures.len);
}

/// Block `k` of query `id`'s result: its own run at 0, else the prediction
/// at its `k`-th tangent row (`Result.tangents`). Asserts that the result
/// holds that row.
pub fn block(session: *const Session, id: QueryId, k: usize) !output.Result {
    var res = try session.result(id);
    if (k == 0) return res;
    const n = res.npoints * res.varnames.len;
    assert(k * n <= res.tangents.len);
    res.data = res.tangents[(k - 1) * n ..][0..n];
    res.tangents = &.{};
    res.measured = &.{};
    assert(res.data.len == n);
    return res;
}

// ---- private ----

/// One variant row per live parameter of the point at `values`, that
/// parameter moved by `h`·|value| (`h` at 0), and the steps into `steps.*`;
/// a row `set_params` refuses gets a NaN step. Both live in `scratch`: the
/// session copies the rows with the query it appends, and the caller keeps
/// the steps with `keepSteps`.
fn tangentRows(self: *Problem, scratch: Allocator, tuning: Tuning, values: []const f64, h: f64, steps: *[]const f64) ![]const u32 {
    assert(values.len == self.live.len);
    const deck = &self.prepared.deck;
    const rows = try scratch.alloc(u32, values.len);
    const dp = try scratch.alloc(f64, values.len);
    const moved = try scratch.dupe(f64, values);
    for (rows, dp, 0..) |*row, *d, k| {
        d.* = if (values[k] == 0) h else h * @abs(values[k]);
        moved[k] = values[k] + d.*;
        defer moved[k] = values[k];
        try self.session.templates.ensureUnusedCapacity(self.session.allocator, 1);
        if (tuning.setAt(&self.prepared.circuit, deck.variants, self.live, moved)) |change| {
            // The capacity was reserved above.
            if (change.built) |c| self.session.addTemplate(c) catch unreachable;
            deck.variants = change.variants;
        } else |err| switch (err) {
            error.UnsupportedCard, error.ModelBinNotFound, error.InvalidArgument => {
                deck.variants = try tuning.refusedRow(deck.variants);
                d.* = std.math.nan(f64);
            },
            else => |e| return e,
        }
        row.* = deck.variants.count() - 1;
    }
    steps.* = dp;
    assert(steps.len == rows.len);
    return rows;
}

/// Whether a vector `m` reads is the label of one of `opvars`: a clause's
/// `vec` or `vec2`, or a vector op of a `par()` waveform or of its
/// expression.
fn readsVector(opvars: []const core.OpVar, m: core.Measure) bool {
    for ([_]core.MeasureClause{ m.first, m.second }) |c| {
        if (isOpvar(opvars, c.vec) or isOpvar(opvars, c.vec2)) return true;
        for ([_][]const core.MeasureOp{ c.ops, c.ops2 }) |ops| for (ops) |op| {
            if (op == .vector and isOpvar(opvars, op.vector)) return true;
        };
    }
    for (m.expr) |op| if (op == .vector and isOpvar(opvars, op.vector)) return true;
    return false;
}

/// Whether `name` is the label of one of `opvars`; an empty name is none.
fn isOpvar(opvars: []const core.OpVar, name: []const u8) bool {
    if (name.len == 0) return false;
    for (opvars) |v| if (std.ascii.eqlIgnoreCase(v.label, name)) return true;
    return false;
}

/// Whether `m` reads the result of a card that `reads` marks: a `measure`
/// op in its expression or in a clause's `refs`.
fn readsMarked(m: core.Measure, reads: []const bool) bool {
    for (m.expr) |op| if (op == .measure and op.measure < reads.len and reads[op.measure]) return true;
    for ([_]core.MeasureClause{ m.first, m.second }) |c| for (c.refs) |ref| for (ref.expr) |op| {
        if (op == .measure and op.measure < reads.len and reads[op.measure]) return true;
    };
    return false;
}

/// The index of each of `names` among `measures`, in `scratch`.
fn cardIndices(scratch: Allocator, measures: []const core.Measure, names: []const []const u8) error{ OutOfMemory, UnknownMeasure }![]u32 {
    const cards = try scratch.alloc(u32, names.len);
    for (names, cards) |name, *card| card.* = measureIndex(measures, name) orelse return error.UnknownMeasure;
    return cards;
}

/// The index of the `.meas` card named `name` (case-insensitive), the first
/// when several share it.
fn measureIndex(measures: []const core.Measure, name: []const u8) ?u32 {
    for (measures, 0..) |m, k| if (std.ascii.eqlIgnoreCase(m.name, name)) return @intCast(k);
    return null;
}

/// Where each of `count` points from `first` lies in `session.outputs`:
/// point k's queries are `outputs[ends[k]..ends[k + 1]]`, one variant
/// row's. `error.InvalidQuery` for a `first` that is not requested or fewer
/// points after it, `error.ResultUnavailable` while one of them has not
/// ended.
fn pointEnds(self: *const Problem, scratch: Allocator, first: QueryId, count: usize) ![]usize {
    const session = &self.session;
    const outputs = session.outputs.items;
    const ends = try scratch.alloc(usize, count + 1);
    ends[0] = try session.outputIndex(first) orelse return error.InvalidQuery;
    for (ends[1..], ends[0..count]) |*end, begin| {
        if (begin == outputs.len) return error.InvalidQuery;
        const row = variantOf(try session.query(outputs[begin]));
        var e = begin;
        while (e < outputs.len and variantOf(try session.query(outputs[e])) == row) : (e += 1) {
            if (!(try session.info(outputs[e])).status.terminal()) return error.ResultUnavailable;
        }
        end.* = e;
    }
    assert(ends[count] <= outputs.len);
    return ends;
}

/// The error query `id` ended with, its prerequisite's for a query that
/// never ran because of it; null when it completed. Asserts it is terminal.
fn queryFailure(session: *const Session, id: QueryId) !?anyerror {
    const info = try session.info(id);
    assert(info.status.terminal());
    if (info.status == .complete) return null;
    // `?anyerror` payloads: a bare error value here would return as this
    // function's own error.
    if (info.failure) |err| if (err == error.DependencyFailed) if (info.dependency) |dep| {
        if ((try session.info(dep)).failure) |cause| return @as(?anyerror, cause);
    };
    return @as(?anyerror, info.failure orelse error.QueryCancelled);
}

/// The query of `ids` a card of `kind` reads: the point's first analysis of
/// that kind, else for an `op` card the point's own operating point.
fn measureSource(session: *const Session, ids: []const QueryId, kind: requests.Kind) !?QueryId {
    for (ids) |id| if ((try session.info(id)).kind == kind) return id;
    if (kind != .op) return null;
    for (ids) |id| if ((try session.info(id)).dependency) |dep| return dep;
    return null;
}

/// Marks variant row `v` freed when `appendPoints` made it.
fn freeRow(self: *Problem, v: u32) void {
    if (v < self.point_rows.bit_length and self.point_rows.isSet(v)) self.freed_rows.set(v);
}

/// Drops the variant table's prefix of freed rows when no query runs (a
/// running one reads its own copy of the table) and the prefix is at least
/// as long as the rows kept, so each row moves O(1) times. A table that
/// cannot move keeps its rows.
fn dropFreedRows(self: *Problem) void {
    const tuning = self.prepared.tuning orelse return;
    const rows = &self.prepared.deck.variants;
    var below = rows.base;
    while (below < self.freed_rows.bit_length and self.freed_rows.isSet(below)) below += 1;
    if (below == rows.base or below - rows.base < rows.count() - below or !self.session.idle()) return;
    rows.* = tuning.drop(self.gpa, below) catch return;
}
