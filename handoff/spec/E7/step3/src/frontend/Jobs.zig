//! Stage 5 and the frontend module root: the spine the Problem facade
//! calls. In: an ngspice deck (file or bytes). Out: `Prepared`, the jobs
//! the simulator runs: the frozen circuit, its deck (queries, variants,
//! measures, outputs) and the variant runs that need a circuit of their own.
//!
//!     prepare:  source (includes, `.alter` runs) -> Ast.parse -> Netlist.elaborate
//!     loadModels: the HDL models the netlist includes, into the library
//!     build:    per run, Circuit.bind -> plan
//!
//! `resolveQueries` plans analysis cards appended later. A deck in the
//! ESPice language takes the reader and the elaborator instead
//! (`prepareLanguage`): src/frontend/esp, src/frontend/elab, then
//! `device.build`. Leaves never import this file.
//! Cites: none (house pipeline; each stage file cites its sources).
//!
//! Contents:
//! - `pub const Library = device.Library`
//! - `pub const Tuner = variants.Tuner`
//! - `pub const Sss = variants.Sss`
//! - `pub const WorstCase = variants.WorstCase`
//! - `pub const Prepared = struct`
//! - `pub fn deinit(self: *Prepared) void`
//! - `pub const Source`
//! - `pub const Bytes = struct`
//! - `pub fn node(self: NodeIndex, name: []const u8) u32`
//! - `pub fn prepare(io: std.Io, session: Allocator, input: Source, live: []const []const u8) !netlist.Netlist`
//! - `pub fn loadModels(io: std.Io, lib: *device.Library, session: Allocator, nl: netlist.Netlist, origin: []const u8, apps: []const []const u8) !void`
//! - `pub fn build(lib: *const device.Library, sim_arena: Allocator, parse_arena: Allocator, nl: netlist.Netlist) !Prepared`
//! - `pub fn prepareLanguage(io: std.Io, lib: *const device.Library, sim_arena: Allocator, scratch: Allocator, input: Source, diags: *[]const core.Diag) !Prepared`
//! - `pub fn resolveQueries(arena: Allocator, prepared: *const Prepared, directive_text: []const u8) ![]const Job`

const std = @import("std");
const Allocator = std.mem.Allocator;
const core = @import("core");
const requests = core.query;
const netlist = @import("netlist");
const device = @import("device");
const builder = @import("builder");
const analyses = @import("Jobs/analyses.zig");
const variants = @import("Jobs/variants.zig");
const mosra = @import("Jobs/mosra.zig");
const prepared_deck = @import("Jobs/prepared_deck.zig");
const prepared_opvars = @import("Jobs/prepared_opvars.zig");
const prepared_soa = @import("Jobs/prepared_soa.zig");
const prepared_temper = @import("Jobs/prepared_temper.zig");
const esp = @import("esp/root.zig");
const esp_rows = @import("esp/rows.zig");
const elab = @import("elab/root.zig");
const template = @import("elab/template.zig");
const publish = @import("elab/publish.zig");
const models = @import("elab/models.zig");
const B = device.Builtins;
const Job = requests.Query;
const NO_NODE = analyses.NO_NODE;

/// The per-Problem device library the facade fills before `build`.
pub const Library = device.Library;

/// HSPICE `OPTIMIZE=`: the optimizer's point-to-rows adapter (variants.zig).
pub const Tuner = variants.Tuner;

/// A SIGMA_SCALE card, for counting its trials' failures (#239).
pub const Sss = variants.Sss;

/// `.wcd`: FORM's points to variant rows (#240, variants.zig).
pub const WorstCase = variants.WorstCase;

/// Construction result: the frozen topology and what the deck says about it.
/// The session arena owns every deck slice; `deinit` releases the circuits.
pub const Prepared = struct {
    /// The frozen topology; `deinit` releases it.
    circuit: device.Circuit,
    /// Queries, probes, measures and variants; its slices live in the
    /// session arena.
    deck: core.Deck,
    /// Variant runs whose topology differs from `circuit` (an `.alter`
    /// that swaps elements, a point that collapses a node), each with its
    /// own circuit, deck and variant labels, in output order after this one.
    runs: []Prepared = &.{},
    /// The deck's HSPICE optimization, when it has one. It borrows the
    /// parse arena, which must then outlive the Prepared.
    tuner: ?variants.Tuner = null,
    /// The live `.param` values a caller sets on the prepared circuit
    /// (`prepare`'s `live`); null without any. It borrows the parse arena,
    /// which must then outlive the Prepared.
    tuning: ?*variants.Tuning = null,
    /// The deck's SIGMA_SCALE cards (#239), in the session arena.
    sss: []const variants.Sss = &.{},
    /// The deck's `.wcd` (#240), on the main run only. It borrows the parse
    /// arena, which must then outlive the Prepared.
    wcd: ?variants.WorstCase = null,

    /// Releases this run's circuit and every nested run's, and the tuning's
    /// templates. The deck slices stay with the session arena. Leaves
    /// `self` undefined.
    pub fn deinit(self: *Prepared) void {
        for (self.runs) |*run| run.deinit();
        if (self.tuning) |t| t.deinit();
        self.circuit.deinit();
        self.* = undefined;
    }
};

/// Where a deck comes from.
pub const Source = union(enum) {
    /// Path of the deck file.
    file: []const u8,
    /// Deck text already in memory.
    bytes: Bytes,

    /// In-memory deck; `origin` is a real or virtual filename whose
    /// directory relative includes resolve against.
    pub const Bytes = struct { data: []const u8, origin: []const u8 };
};

// What `buildRun` can fail with, spelled out because it recurses: the
// errors of `buildOne` and of setting a point's live values, each logged
// with its card by the stage that owns it. A failed build releases every
// circuit it froze; its slices stay in the arenas until they die.
const BuildError = ErrorOf(buildOne) || ErrorOf(variants.setPoint);

/// One run without its rebuilt points: the prepared run and the runs its
/// plan asks for.
const Planned = struct { prepared: Prepared, rebuilds: []const variants.Rebuild };

/// Frozen-circuit node row by label, for cards appended after the build.
const NodeIndex = struct {
    map: std.StringHashMapUnmanaged(u32),

    fn init(arena: Allocator, circuit: *const device.Circuit) !NodeIndex {
        var map: std.StringHashMapUnmanaged(u32) = .empty;
        try map.ensureTotalCapacity(arena, circuit.n);
        for (0..circuit.n) |i| {
            const label = circuit.nodeName(@intCast(i));
            if (label.len != 0) map.putAssumeCapacity(label, @intCast(i));
        }
        return .{ .map = map };
    }

    /// Row of net `name`; NO_NODE when the deck never named it.
    pub fn node(self: NodeIndex, name: []const u8) u32 {
        return self.map.get(name) orelse NO_NODE;
    }
};

/// Reads, expands and flattens `input` into `session` and reads its data
/// files; compiles nothing (`loadModels` does, #13). The global `.param`
/// names in `live` stay live, so the built circuit takes new values for
/// them without a re-parse (`Prepared.tuning`). The netlist borrows
/// `session`; release it once `build` has returned, or with the Prepared
/// when `live` is not empty. Fails with `UnknownParameter` for a `live`
/// name no global `.param` defines, with the file error of an
/// unreadable deck, include, data or `soalimits` file, and with
/// `InvalidSoaLimits` for a `soalimits` file `prepared_soa.ratings`
/// refuses.
pub fn prepare(io: std.Io, session: Allocator, input: Source, live: []const []const u8) !netlist.Netlist {
    const origin = switch (input) {
        .file => |path| path,
        .bytes => |bytes| bytes.origin,
    };
    const raw = switch (input) {
        .file => |path| try std.Io.Dir.cwd().readFileAlloc(io, path, session, .unlimited),
        .bytes => |bytes| try session.dupe(u8, bytes.data),
    };
    // A deck in the ESPice language is read as its legacy cards (lang.zig).
    const deck = try netlist.lang.lower(session, session, raw, origin, .top);
    const runs = try netlist.source.splitAlters(session, deck);
    const ast = try netlist.Ast.parse(session, try netlist.source.expand(io, std.heap.page_allocator, session, origin, runs[0]), .deck);
    var nl = try netlist.elaborate(session, &ast, live);
    const alters = try session.alloc([]const u8, runs.len - 1);
    for (alters, runs[1..]) |*text, run| text.* = try netlist.source.expand(io, std.heap.page_allocator, session, origin, run);
    nl.deck.alters = alters;
    nl.files = try loadData(io, session, nl.deck.foreign, origin);
    // The `.options soalimits=` file, relative to the deck (#238).
    if (nl.deck.soa_file.len != 0) nl.soa_ratings = try prepared_soa.ratings(io, session, try deckRelative(session, origin, nl.deck.soa_file));
    return nl;
}

/// Compiles and loads into `lib` the HDL models `nl` (from `prepare` on a
/// deck at `origin`) includes: a `.hdl` path relative to the deck's
/// directory, an `.include`d one absolute, where source.zig found it in
/// ngspice's include order (never joined again). First loads the VPI applications `apps` names (`--vpi`, as given) and the
/// deck's `.options vpi=` (relative to the deck), since a registration
/// decides how a model compiles (LRM 12.32.1).
/// Fails with `OsdiUnsupported` on any OSDI include (`pre_osdi`, `osdi`),
/// with `Library.loadVpiApp`'s error for an application, and with the
/// loader's error for a model that does not compile.
pub fn loadModels(io: std.Io, lib: *device.Library, session: Allocator, nl: netlist.Netlist, origin: []const u8, apps: []const []const u8) !void {
    for (apps) |app| try lib.loadVpiApp(app);
    for (nl.deck.vpi_apps) |app| try lib.loadVpiApp(try deckRelative(session, origin, app));
    var paths: std.ArrayList([]const u8) = .empty;
    for (nl.deck.foreign) |f| switch (f.kind) {
        .data => {},
        .verilog_a, .verilog => try paths.append(session, try deckRelative(session, origin, f.path)),
        // ESPice compiles Verilog-A through VerA and never loads OSDI, so an
        // OSDI reference is an error rather than a guess at a substitute.
        .osdi_include, .pre_osdi => {
            if (!@import("builtin").is_test) std.log.err("netlist: {s} {s}: espice does not load OSDI binaries; load the Verilog-A source with .hdl \"model.va\"", .{ @tagName(f.kind), f.path });
            return error.OsdiUnsupported;
        },
    };
    if (paths.items.len == 0) return;
    try lib.load(io, paths.items);
}

/// Builds the frozen circuit and deck data from `nl`, with its variants
/// (`.step`, `SWEEP`, `.alter`, Monte Carlo). `parse_arena` holds
/// construction scratch; `sim_arena` owns every published slice and must
/// outlive the result, as must `lib` when the deck uses loaded devices.
/// Caller owns the result and releases its circuits with `Prepared.deinit`.
pub fn build(lib: *const device.Library, sim_arena: Allocator, parse_arena: Allocator, nl: netlist.Netlist) !Prepared {
    const owned = try parse_arena.create(netlist.Netlist);
    owned.* = nl;
    return buildRun(lib, sim_arena, parse_arena, owned, .{});
}

/// Reads `input`, a deck in the ESPice language, through the reader and
/// the elaborator, binds it with `device.build` and publishes it
/// (elab/publish.zig): the path the frontend swap makes the only one;
/// until then only tests, `Options.language` and `prepdump --lang` take
/// it. Every slice of the result is `sim_arena`'s, the circuit too
/// (`Prepared.deinit`), and it must outlive the result, as must `lib`;
/// `scratch` holds what binding needs while it runs. `diags.*` is set to
/// every problem found: the reader's, the elaborator's, then the
/// binder's at the statement of the instance it refused; each is logged
/// with its file, line and column. Fails with `ParseError` when one is an
/// error, `NotElaborated` when a statement is one no stage of the
/// elaborator reads yet (logged likewise), and with `device.build`'s
/// `TooManyNodes`, its freeze errors and `OutOfMemory`.
pub fn prepareLanguage(io: std.Io, lib: *const device.Library, sim_arena: Allocator, scratch: Allocator, input: Source, diags: *[]const core.Diag) !Prepared {
    var deck = try esp.parse(sim_arena, io, switch (input) {
        .file => |path| .{ .path = path },
        .bytes => |b| .{ .path = b.origin, .bytes = b.data },
    });
    diags.* = &.{};
    try logRows(sim_arena, &deck, diags, deck.diags.items);
    var el = try elab.elaborate(sim_arena, &deck, &B.descriptors);
    try logRows(sim_arena, &deck, diags, el.diags);
    if (el.unread != esp_rows.none) {
        const files = deck.files.slice();
        const f = for (files.items(.first), files.items(.end), 0..) |first, end, k| {
            if (first <= el.unread and el.unread < end) break k;
        } else unreachable; // every statement is in one file's run
        const line, const col = core.diag.lineCol(files.items(.bytes)[f], deck.stmts.items(.at)[el.unread]);
        if (!@import("builtin").is_test) std.log.err("{s}:{d}:{d}: the elaborator does not read this statement yet", .{ files.items(.path)[f], line, col });
        return error.NotElaborated;
    }
    const node_rows = try scratch.alloc(u32, el.design.node_names.len);
    const places = try scratch.alloc(u32, el.design.deviceCount());
    var refusal: device.Refusal = .{};
    var circuit = device.build(sim_arena, scratch, lib, &el.design, &deck.names, el.plan.defaults.tol, node_rows, places, &refusal) catch |err| {
        if (err != error.Refused) return err;
        if (refusal.model == device.no_model) try logRows(sim_arena, &deck, diags, &.{template.diagAt(&deck, refusal.code, el.stmts[refusal.batch][refusal.instance], 0)});
        // A model's refusal is at its `.model`, the key named canonically.
        const m = el.design.models[refusal.model];
        const table = B.descriptors[@backingInt(m.device)].table;
        const field = table.at(el.design.param[m.writes.start + refusal.write]).field;
        const key = for (table.keys) |k| {
            if (std.ascii.eqlIgnoreCase(k.name, field)) break k.name;
        } else field;
        try logRows(sim_arena, &deck, diags, &.{template.diagAt(&deck, refusal.code, el.model_stmts[refusal.model], @backingInt(try deck.names.intern(sim_arena, key)))});
        unreachable; // every code a refusal carries is an error
    };
    errdefer circuit.deinit();
    std.debug.assert(node_rows[0] == core.GROUND);
    std.debug.assert(el.stmts.len == el.design.batches.len and circuit.batches.len >= el.design.batches.len);
    // A batch of tape pieces alone has no design batch and no card (`device.build`).
    const batches = try scratch.alloc(publish.Batch, el.design.batches.len);
    var n_bound: usize = 0;
    for (circuit.batches, circuit.batch_types) |cb, t| {
        const design: u32 = for (el.design.batches, 0..) |db, k| {
            if (db.device == t) break @intCast(k);
        } else continue;
        const d = &B.descriptors[@backingInt(t)];
        const b = &batches[n_bound];
        n_bound += 1;
        b.* = .{
            .design = design,
            .role = if (t == B.deviceType(.vsource)) .vsource else if (t == B.deviceType(.isource)) .isource else if (probed(t)) .branch else .other,
            .ports = lib.vtable(t).num_ports,
            .n_u = cb.n_u,
            .rank = @intCast(device.stageRank(t)),
            .rows = cb.hooks.scatter_tapes(cb.ctx).rows,
            .ids = try idsOf(scratch, el.design, design, places, cb),
            .mult = models.multiplierOf(d) orelse .none,
            // The legacy pass probes a branch by its `flow(p,n)` unknown
            // (net_devices.zig `internalRow`).
            .branch = for (d.unknowns, 0..) |u, k| {
                if (std.mem.eql(u8, u, "flowZ28pZ2cnZ29")) break @intCast(k);
            } else null,
        };
    }
    std.debug.assert(n_bound == batches.len);
    const deck_out = try publish.publish(sim_arena, &deck, &el, .{ .n = circuit.n, .node_rows = node_rows, .batches = batches });
    return .{ .circuit = circuit, .deck = deck_out };
}

/// Resolves analysis cards appended to a built circuit. Topology and deck
/// settings stay fixed; only the queries are allocated, in `arena`. Any card
/// that is not an analysis, or a single-value `.temp`, is
/// `UnsupportedDirectiveMutation`; text holding no card is
/// `InvalidAnalysisArguments`.
pub fn resolveQueries(arena: Allocator, prepared: *const Prepared, directive_text: []const u8) ![]const Job {
    const nodes: NodeIndex = try .init(arena, &prepared.circuit);
    const cards = try netlist.parseAnalyses(arena, directive_text, nodes);
    if (cards.len == 0) return error.InvalidAnalysisArguments;
    for (cards) |*a| if (namesNoOutput(a.*)) {
        a.pos = prepared.deck.output_node;
    };
    return analyses.queries(arena, cards, prepared.circuit.n, true, prepared.deck.bindings, prepared.deck.cards, .{
        .tol = prepared.deck.deck_tol,
        .method = prepared.deck.deck_method,
        .temp_c = prepared.deck.deck_temp,
        .card_names = prepared.deck.card_names,
    }, .{});
}

// ---- private ----

/// Whether the legacy pass probes the branch of device type `t` beside the
/// voltage sources': an inductor's, a vcvs's, a ccvs's and a
/// voltage-output filter's (net_builder.zig `publish`: the L table, then
/// `br`, which net_passive.zig and net_filters.zig fill).
fn probed(t: device.DeviceType) bool {
    const kinds = [_]device.DeviceType{ B.deviceType(.inductor), B.deviceType(.vcvs), B.deviceType(.ccvs), B.deviceType(.vcvs_laplace), B.deviceType(.vcvs_delay), B.deviceType(.bsource), B.deviceType(.bsource_d) };
    std.debug.assert(kinds.len == 7);
    return std.mem.findScalar(device.DeviceType, &kinds, t) != null;
}

/// The design instance of design batch `design` at each frozen place of
/// its circuit batch `cb`, `esp_rows.none` for a tape's piece: `places`
/// gives each device's add ordinal (`device.build`), `original_ids` each
/// frozen place's. Empty when the two orders agree and there is no piece.
fn idsOf(scratch: Allocator, design: core.Design, b: u32, places: []const u32, cb: anytype) Allocator.Error![]const u32 {
    const added = if (cb.hooks.original_ids) |ids| ids(cb.ctx) else &.{};
    const n = cb.hooks.scatter_tapes(cb.ctx).rows.len / cb.n_u;
    var first: u32 = 0;
    for (design.batches[0..b]) |db| first += db.count();
    const count = design.batches[b].count();
    if (added.len == 0 and n == count) return &.{};
    const by_add = try scratch.alloc(u32, n);
    @memset(by_add, esp_rows.none);
    for (0..count) |k| by_add[places[first + k]] = @intCast(k);
    const out = try scratch.alloc(u32, n);
    for (out, 0..) |*o, q| o.* = by_add[if (added.len > 0) added[q] else q];
    std.debug.assert(added.len == 0 or added.len == n);
    return out;
}

/// Appends `found` to `diags.*` and logs each row with its file, line and
/// column; fails with `ParseError` when one is an error.
fn logRows(arena: Allocator, deck: *const esp.Deck, diags: *[]const core.Diag, found: []const core.Diag) error{ OutOfMemory, ParseError }!void {
    const before = diags.*.len;
    diags.* = try std.mem.concat(arena, core.Diag, &.{ diags.*, found });
    std.debug.assert(diags.*.len == before + found.len);
    for (found) |d| {
        if (@import("builtin").is_test) break;
        const f = @backingInt(d.file);
        const line, const col = core.diag.lineCol(deck.files.items(.bytes)[f], d.at);
        const info = core.diag.info(d.code);
        const path = deck.files.items(.path)[f];
        if (info.severity == .err) std.log.err("{s}:{d}:{d}: E{d}: {s}", .{ path, line, col, @backingInt(d.code), info.title }) else std.log.warn("{s}:{d}:{d}: W{d}: {s}", .{ path, line, col, @backingInt(d.code), info.title });
    }
    if (core.diag.hasError(found)) return error.ParseError;
}

/// Reads every data file the deck names, relative to the deck's directory.
fn loadData(io: std.Io, session: Allocator, foreign: []const netlist.Foreign, origin: []const u8) ![]const netlist.DataFile {
    var files: std.ArrayList(netlist.DataFile) = .empty;
    for (foreign) |f| if (f.kind == .data) {
        const path = try deckRelative(session, origin, f.path);
        const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, session, .unlimited) catch |err| {
            std.log.err("netlist: cannot read data file {s}: {s}", .{ path, @errorName(err) });
            return err;
        };
        try files.append(session, .{ .path = f.path, .bytes = bytes });
    };
    return files.items;
}

/// `path` as written when absolute, else joined onto the directory of the
/// deck at `origin`, allocated in `session`.
fn deckRelative(session: Allocator, origin: []const u8, path: []const u8) ![]const u8 {
    if (std.fs.path.isAbsolute(path)) return path;
    return std.fs.path.join(session, &.{ std.fs.path.dirname(origin) orelse ".", path });
}

fn ErrorOf(comptime f: anytype) type {
    return @typeInfo(@typeInfo(@TypeOf(f)).@"fn".return_type.?).error_union.error_set;
}

/// `build` for one run of the deck in `nl`, which must outlive the result
/// when the deck has an HSPICE optimization or a `.wcd` (`Prepared.tuner`
/// and `Prepared.wcd` borrow it).
/// A `run.point` sets `nl`'s live values first; they are nominal again
/// when a run with rebuilt points returns.
fn buildRun(lib: *const device.Library, sim_arena: Allocator, parse_arena: Allocator, nl: *netlist.Netlist, run: variants.Run) BuildError!Prepared {
    var stack: std.ArrayList(netlist.expr.Val) = .empty;
    if (run.point) |pt| try variants.setPoint(parse_arena, &stack, nl, pt);
    var one = try buildOne(lib, sim_arena, parse_arena, nl, run);
    errdefer one.prepared.deinit();
    // Points the plan could not hold as rows, each its own run. A rebuilt
    // `.alter` netlist has no `.alter` of its own and a point run plans no
    // rebuilds, so this recursion is at most two runs deep.
    const runs = try sim_arena.alloc(Prepared, one.rebuilds.len);
    var built: usize = 0;
    errdefer for (runs[0..built]) |*r| r.deinit();
    for (one.rebuilds, runs) |r, *dst| {
        dst.* = try buildRun(lib, sim_arena, parse_arena, r.nl, r.run);
        built += 1;
    }
    for (one.rebuilds) |r| if (r.run.point != null) {
        try variants.setPoint(parse_arena, &stack, nl, .{ .label = "", .axis = 0, .live = nl.live.nominal });
        break;
    };
    one.prepared.runs = runs;
    return one.prepared;
}

/// One run without its rebuilt points: `bind`, then `plan`.
/// `CircuitTooLarge` when the deck has more analysis cards than a u32 job
/// index can fan out.
fn buildOne(lib: *const device.Library, sim_arena: Allocator, parse_arena: Allocator, nl: *netlist.Netlist, run: variants.Run) !Planned {
    if (nl.deck.analyses.len > (std.math.maxInt(u32) - 1) / 3) return error.CircuitTooLarge;
    const deck_opts = try analyses.deckOptions(nl.deck.config);
    if (nl.deck.draw_seed and run.point == null and !variants.any(nl.deck)) try variants.drawOnce(parse_arena, nl);
    // The values that read `temper` at the deck's temperature, over this
    // run's draws and live values; each analysis moves them from there.
    const temp_c = deck_opts.temp_c orelse netlist.temper_slots.default_temp_c;
    var stack: std.ArrayList(netlist.expr.Val) = .empty;
    try netlist.temper_slots.setTemp(nl, parse_arena, &stack, temp_c);
    // `.options tnom` is a model-card default (b4set.c:1950): models read it
    // as they are derived, before the pattern freezes.
    // `.option rcreduce`: the plan lives on `parse_arena`, as the card pass does.
    var reduce: ?*const builder.rc_reduce.Plan = null;
    if (deck_opts.rcreduce > 0) {
        const decision = try builder.rc_reduce.decide(parse_arena, nl, deck_opts.rcreduce);
        var line: [512]u8 = undefined;
        var w: std.Io.Writer = .fixed(&line);
        builder.rc_reduce.writeNote(&w, decision, deck_opts.rcreduce) catch {};
        if (!@import("builtin").is_test) std.debug.print("{s}", .{w.buffered()});
        if (decision == .on) reduce = &(try parse_arena.dupe(builder.rc_reduce.Plan, &.{decision.on}))[0];
    }
    const bound = try builder.bind(lib, sim_arena, parse_arena, nl, .{ .nom_temp_c = deck_opts.tnom_c, .tol = deck_opts.tol, .reduce = reduce });
    return plan(lib, sim_arena, parse_arena, nl, &bound, deck_opts, run);
}

/// Stage 5: the deck's queries, variants, measures and outputs over the
/// bound circuit, and the runs its plan asks to rebuild. Owns
/// `bound.circuit` from the call on: a failure releases it.
fn plan(lib: *const device.Library, sim_arena: Allocator, parse_arena: Allocator, nl: *netlist.Netlist, bound: *const builder.Bound, deck_opts: analyses.DeckOptions, run: variants.Run) !Planned {
    const nb = bound.nets;
    const cards = bound.cards;
    var circuit = bound.circuit;
    errdefer circuit.deinit();
    try prepared_deck.frozenIndices(parse_arena, cards, &circuit);
    const card_names = try requests.CardNames.init(sim_arena, cards);
    const temper = try prepared_temper.table(lib, sim_arena, parse_arena, nl, &circuit, card_names);

    var out = try nb.publish(sim_arena, &circuit, bound.perm);
    if (nl.deck.saves.len > 0) try prepared_deck.keepSaved(parse_arena, &out.probes, &out.probe_labels, nl.deck.saves);

    // Analysis nets to circuit rows.
    const cards_rows = try parse_arena.dupe(netlist.Analysis, nl.deck.analyses);
    for (cards_rows) |*a| {
        a.pos = nb.frozenRow(a.pos);
        if (namesNoOutput(a.*)) a.pos = out.output_node;
        a.neg = nb.frozenRow(a.neg);
        for (&a.ports) |*p| p.* = nb.frozenRow(p.*);
    }
    var tuner: ?variants.Tuner = null;
    // Variation groups for the mismatch and sensitivity cards: the deck's
    // `.variation` block, else the distribution calls in its models and
    // parameters (a PDK's mismatch), else `dcmatch`'s Pelgrom-or-unit
    // fallback, said aloud.
    var card_opts = deck_opts;
    for (nl.deck.analyses) |a| switch (a.kind) {
        .dcmatch, .acmatch, .dcsens => {
            if (nl.deck.variations.len == 0 and nl.live.site_keys.len == 0) {
                if (!@import("builtin").is_test) std.log.warn("variants: {s}: no .variation block and no agauss/gauss/unif/aunif/limit in a model or parameter, so each parameter takes its Pelgrom sigma, or unit variance without one", .{a.line});
                break;
            }
            var planner = try variants.Planner.init(lib, sim_arena, parse_arena, nl, &circuit, cards, "");
            card_opts.variations = if (nl.deck.variations.len != 0) try variants.variations(&planner) else try variants.siteVariations(&planner);
            if (nl.deck.variations.len == 0 and card_opts.variations.labels.len == 0 and !@import("builtin").is_test)
                std.log.warn("variants: {s}: no distribution call moves a device parameter (a PDK corner without its mismatch switch?), so the mismatch is zero", .{a.line});
            break;
        },
        else => {},
    };
    var aging: ?mosra.Plan = null;
    if (nl.deck.mosra) |m| {
        if (run.point != null or run.prefix.len != 0 or variants.any(nl.deck)) {
            if (!@import("builtin").is_test) std.log.err("netlist: .mosra together with .step, .alter or an analysis sweep: {s}", .{m.line});
            return error.UnsupportedCard;
        }
        aging = try mosra.plan(sim_arena, parse_arena, nl, nb, &circuit, cards, deck_opts.temp_c orelse 27);
    }
    const variant_plan: variants.Plan = if (aging) |a| .{ .variants = a.variants, .fanout = a.fanout } else if (run.point) |pt| blk: {
        var planner = try variants.Planner.init(lib, sim_arena, parse_arena, nl, &circuit, cards, "");
        var own = pt;
        own.label = run.prefix;
        try planner.add(own);
        break :blk .{ .variants = try planner.table(), .fanout = .{ .global = .{ .count = 1, .nominal = false }, .only = run.card } };
    } else if (run.prefix.len != 0 or variants.any(nl.deck)) blk: {
        var planner = try variants.Planner.init(lib, sim_arena, parse_arena, nl, &circuit, cards, run.prefix);
        const planned = try variants.plan(&planner);
        if (nl.deck.optimize != null) tuner = try variants.Tuner.init(planner);
        break :blk planned;
    } else .{};
    // A planner of its own: the plan's left the live values nominal.
    const wcd = if (nl.deck.wcd != null and run.point == null and run.prefix.len == 0) try variants.WorstCase.init(try variants.Planner.init(lib, sim_arena, parse_arena, nl, &circuit, cards, "")) else null;
    const tuning = if (nl.tunable.len != 0 and run.point == null and run.prefix.len == 0) try variants.Tuning.init(core.gpa, lib, sim_arena, parse_arena, nl, &circuit, cards) else null;
    errdefer if (tuning) |t| t.deinit();
    if (variant_plan.variants.refs.len != 0 or tuning != null or wcd != null or temper != null) try circuit.countParams();
    card_opts.sample = nl.deck.sample;
    card_opts.card_names = card_names;
    // The quiet resistors at their frozen (type, index), from their card rows.
    const quiet = try parse_arena.alloc(requests.CardRef, nb.quiet.items.len);
    for (quiet, nb.quiet.items) |*q, row| q.* = cards[row];
    card_opts.quiet = try requests.CardNames.init(sim_arena, quiet);
    const queries = try analyses.queries(sim_arena, cards_rows, circuit.n, false, out.bindings, cards, card_opts, variant_plan.fanout);
    if (aging) |*a| a.mosra.tran = for (queries) |q| {
        if (q == .tran and q.tran.tol.variant == null) break q.tran;
    } else {
        if (!@import("builtin").is_test) std.log.err("netlist: .mosra needs a .tran to stress the devices: {s}", .{nl.deck.mosra.?.line});
        return error.UnsupportedCard;
    };
    const ov = try prepared_opvars.opVars(sim_arena, parse_arena, lib, &circuit, cards, out.probes, out.probe_labels, nl, nb, queries);
    return .{ .rebuilds = variant_plan.rebuilds, .prepared = .{ .circuit = circuit, .tuner = tuner, .tuning = tuning, .wcd = wcd, .sss = try variants.sssCards(sim_arena, nl.deck), .deck = .{
        .probes = out.probes,
        .probe_labels = out.probe_labels,
        .source_node = out.source_node,
        .source_branch = out.source_branch,
        .output_node = out.output_node,
        .ac_drive = out.ac_drive,
        .title = try sim_arena.dupe(u8, nl.deck.title),
        .n_devices = nl.deviceCount(),
        .ic = try prepared_deck.nodeRows(sim_arena, nb, nl.deck.ic),
        .nodeset = try prepared_deck.nodeRows(sim_arena, nb, nl.deck.nodeset),
        .uic_ic = out.uic_ic,
        .deck_tol = deck_opts.tol,
        .deck_temp = deck_opts.temp_c,
        .deck_method = deck_opts.method,
        .queries = queries,
        .mosra = if (aging) |a| a.mosra else null,
        .variants = variant_plan.variants,
        .bindings = out.bindings,
        .cards = cards,
        .card_names = card_names,
        .ac_overrides = try prepared_deck.acOverrides(sim_arena, cards, nb.ac_res.items(.name), nb.ac_res.items(.value)),
        .noise_gaps = try prepared_deck.noiseGaps(sim_arena, nb.noise_gaps.items),
        .topology = try prepared_deck.topology(sim_arena, nb.topology),
        .temper = temper,
        .measures = try prepared_deck.measures(sim_arena, nl.deck.measures),
        .save_op = if (nl.deck.save_op) |s| blk: {
            var own = s;
            if (s.file) |file| own.file = try sim_arena.dupe(u8, file);
            break :blk own;
        } else null,
        .stims = try prepared_deck.stims(sim_arena, nl.deck.stims),
        .soa = if (deck_opts.soa) .{ .max_warns = deck_opts.max_warns, .limits = try prepared_soa.limits(sim_arena, nl, nb, &circuit) } else .{},
        .opvars = ov.vars,
        .opvar_probes = ov.probes,
        .opvar_labels = ov.labels,
        .emir_ports = try prepared_deck.portCounts(sim_arena, lib, &circuit),
        .em_recovery = deck_opts.em_recovery,
        .card_models = try prepared_deck.cardModels(sim_arena, parse_arena, nl, cards),
        .emir_file = if (nl.deck.emir_file) |f| try sim_arena.dupe(u8, f) else null,
    } } };
}

/// Cards whose output is `Deck.output_node` because they name none: `.pxf
/// v(out) ...` names its own.
fn namesNoOutput(a: netlist.Analysis) bool {
    const pxf_bare = a.kind == .pxf and (a.args.len == 0 or a.args[0] != .group);
    return a.kind == .pac or pxf_bare or a.kind == .disto or a.kind == .hbac;
}

test namesNoOutput {
    try std.testing.expect(namesNoOutput(.{ .kind = .pac, .args = &.{} }));
    try std.testing.expect(namesNoOutput(.{ .kind = .pxf, .args = &.{.{ .num = 1e3 }} }));
    try std.testing.expect(!namesNoOutput(.{ .kind = .pxf, .args = &.{.{ .group = .{ .items = &.{ .{ .name = "v" }, .{ .name = "out" } } } }} }));
    try std.testing.expect(!namesNoOutput(.{ .kind = .ac, .args = &.{} }));
}

test {
    _ = prepared_deck;
    _ = prepared_opvars;
    _ = prepared_soa;
    _ = prepared_temper;
    _ = @import("tests/build_agree.zig");
    _ = @import("tests/elab_agree.zig");
    _ = @import("tests/builder.zig");
    _ = @import("tests/prepared.zig");
    _ = @import("tests/models.zig");
    _ = @import("tests/variants.zig");
    _ = @import("tests/rcreduce.zig");
    _ = variants;
    _ = analyses;
    _ = mosra;
}
