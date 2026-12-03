//! Names to rows: once the design is bound, what the analysis and the
//! output read by row is filled in from the names the deck uses, and the
//! plan and the report are copied into the old front end's `core.Deck`,
//! so both run a deck in the language as they run one today. In: the
//! elaborated deck and what binding made of it, as plain rows (`Bound`).
//! Out: `Plan.sources`, `Plan.record.probes` and `probe_labels`,
//! `Report.probe_labels`, `card_names` and `card_models`, and the
//! `core.Deck` each plan and report column lands in (`deckOf`, the one
//! place that knows both shapes). The rules are the old pass's: the probes
//! are the branch current of each voltage source, inductor, vcvs, ccvs
//! and voltage-output filter in the order they were bound, then every
//! named node by row; the drive is the first voltage source bound; the
//! output node is the design's last named node; each source has its binding row, with a voltage source's
//! distortion tones, and its AC row, `ac` at `acphase`, whose phasors add
//! up to the AC drive. The sources of a pwl's tail are cards alone. A
//! port source's n+ is its z0 resistor's, outside it, and it is its
//! number's `.sp` port, or the - leg of a balanced one; the resistor is
//! no card and no device of the deck's count, the node behind it never
//! the output node. A behavioural source whose tape reads a branch
//! current binds after every batch, so its card and its probe come after
//! every batch's, as the old pass staged it (net_branches.zig:110-131).
//! Cites: src/frontend/Circuit/net_builder.zig `publish` (the probes,
//! `output_node`), net_card.zig:100-178 (the V and I tables, the drive,
//! the AC rows, a tail's sources), net_cards.zig `sourceAc` and
//! `sourceDisto`, net_publish.zig `acExcitation` and `portList`, Jobs/prepared_deck.zig `frozenIndices`, `portCounts` and `cardModels`,
//! and Jobs.zig `plan` (every deck field), which this replaces when the
//! old path goes.
//!
//! Contents:
//! - `pub const Role = enum(u8)`
//! - `pub const Batch = struct`, `pub const Bound = struct`
//! - `pub fn publish(arena: Allocator, deck: *const Deck, el: *Elaborated, bound: Bound) Allocator.Error!core.Deck`

const std = @import("std");
const core = @import("core");
const rows = @import("../esp/rows.zig");
const root = @import("root.zig");
const sources = @import("sources.zig");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const Deck = rows.Deck;
const Elaborated = root.Elaborated;
const CardRef = core.query.CardRef;
const AcSource = core.query.Sens.AcSource;
const ParamId = core.design.ParamId;
const GROUND = core.GROUND;

/// What the old pass recorded of a device's instances beside their card
/// names: a voltage source's binding row, AC row and branch-current probe
/// (`vsource`); an inductor's, a vcvs's, a ccvs's or a voltage-output
/// filter's probe (`branch`); a current source's binding row and AC row
/// (`isource`).
pub const Role = enum(u8) { other, vsource, branch, isource };

/// One batch of the bound circuit, in the order it was bound.
pub const Batch = struct {
    /// The design batch it binds: a design has one per device.
    design: u32,
    role: Role,
    /// Its device's ports, and its unknowns per instance, ports first; a
    /// `vsource` or `branch` device has one more, its branch.
    ports: u32,
    n_u: u32,
    /// Its unknowns' rows: those of the instance at bound place q are
    /// `rows[q * n_u ..][0..n_u]`.
    rows: []const u32,
    /// The design instance at each bound place, `rows.none` for a piece
    /// of a behavioural tape, which no card names (`device.build`'s
    /// `places`, `Hooks.original_ids`); empty when it kept the order.
    ids: []const u32 = &.{},
    /// The ordinal an instance's multiplier is written to (`m`, else
    /// `mfactor`), `.none` without one: it scales a current source's AC
    /// row.
    mult: ParamId = .none,
    /// Where `device.build` staged it (`device.stageRank`): the batches
    /// publish in this order, ties in bound order, the legacy pass's card
    /// order. Range: under 64.
    rank: u32 = 0,
    /// Of a `vsource` or `branch` device: the place among an instance's
    /// unknowns of the branch it is probed by, its `flow(p,n)`; null for
    /// the one unknown after its ports, all it has.
    branch: ?u32 = null,
};

/// What binding made of a design: how many rows, each design node's row
/// (`node_rows[i]`, ground's row 0) and the batches in bound order.
pub const Bound = struct {
    n: u32,
    node_rows: []const u32,
    batches: []const Batch,
};

/// A source's AC phasor: its magnitude times the unit at its phase, and
/// the unit (net_cards.zig `sourceAc`).
const Ac = struct { re: f64, im: f64, unit: [2]f64 };

/// Fills the columns of `el.plan` and `el.report` that name a row of
/// `bound`, then returns the `core.Deck` of every plan and report column.
/// `el` is the elaboration of `deck` with no error row; the deck shares
/// their slices and `arena`'s, which must outlive it. Fails only with
/// `OutOfMemory`.
pub fn publish(arena: Allocator, deck: *const Deck, el: *Elaborated, bound: Bound) Allocator.Error!core.Deck {
    const d = &el.design;
    assert(bound.node_rows.len == d.node_names.len and bound.node_rows[0] == GROUND);
    assert(bound.batches.len == d.batches.len);
    var cards: std.ArrayList(CardRef) = .empty;
    // Each modelled card's model, by its `.model`'s name
    // (prepared_deck.zig `cardModels`).
    var modelled: std.ArrayList(CardRef) = .empty;
    var probes: std.ArrayList(u32) = .empty;
    var labels: std.ArrayList([]const u8) = .empty;
    var v: std.MultiArrayList(struct { name: []const u8, branch: u32, pos: u32, neg: u32, ac: Ac, distof: [2][2]f64, port: ?[4]f64 }) = .empty;
    var i: std.MultiArrayList(struct { name: []const u8, pos: u32, neg: u32, m: f64, ac: Ac }) = .empty;
    const ports = try arena.alloc(u32, bound.batches.len);
    var tails: u32 = 0;
    // The ports' z0 resistors (net_card.zig:116-120): their batch, the
    // first `res[1]` of it, in the order of their sources, and the nodes
    // behind them.
    var res: [2]u32 = .{ rows.none, 0 };
    const behind = try arena.alloc(bool, d.node_names.len);
    @memset(behind, false);
    for (d.batches, el.aux) |db, ax| if (ax.len > 0 and db.refs_per == 1) for (db.refs, 0..) |r, k| if (r != .none) {
        var at = @backingInt(r);
        // Bound: one pass per batch; the one whose run holds the id.
        res[0] = for (d.batches, 0..) |rb, j| {
            if (at < rb.count()) break @intCast(j);
            at -= rb.count();
        } else unreachable; // every id is below `deviceCount`
        res[1] += 1;
        behind[@backingInt(db.pins[k * db.pins_per])] = true;
    };
    var nth: u32 = 0;
    // Each device id's: its tape reads a branch current (a late instance).
    const late = try arena.alloc(bool, d.deviceCount());
    @memset(late, false);
    const base = try arena.alloc(u32, d.batches.len + 1);
    base[0] = 0;
    for (d.batches, 0..) |db, k| base[k + 1] = base[k] + db.count();
    for (d.tapes) |t| for (d.ops[t.ops.start..][0..t.ops.len]) |op| {
        late[base[t.batch] + t.instance] = late[base[t.batch] + t.instance] or op.code == .i;
    };
    // The batches in staging order: their bound order but for the
    // resistors' proto, which a port makes early (Builder.zig `countCard`
    // lists the legacy's cards as they stage).
    const order = try arena.alloc(u32, bound.batches.len);
    for (order, 0..) |*o, k| o.* = @intCast(k);
    std.sort.insertion(u32, order, bound.batches, earlier);
    // Bound: two passes, the late instances in the second.
    for (0..2) |pass| for (order) |o| {
        const b = bound.batches[o];
        const db = d.batches[b.design];
        // The bound place of each design instance (prepared_deck.zig `frozenIndices`).
        const at = try arena.alloc(u32, db.count());
        for (at, 0..) |*x, k| x.* = @intCast(k);
        for (b.ids, 0..) |id, q| if (id != rows.none) {
            at[id] = @intCast(q);
        };
        ports[o] = b.ports;
        assert(b.rows.len == @as(usize, if (b.ids.len > 0) b.ids.len else db.count()) * b.n_u);
        const src = b.role == .vsource or b.role == .isource;
        const ax: []const f64 = if (src) el.aux[b.design] else &.{};
        const ax_first: []const u32 = if (src) el.aux_first[b.design] else &.{};
        for (0..db.count()) |k| {
            const name = deck.names.str(db.names[k]);
            const pins = db.pins[k * db.pins_per ..][0..db.pins_per];
            if (b.design == res[0] and k < res[1]) continue;
            if (late[base[b.design] + k] != (pass == 1)) continue;
            try cards.append(arena, .{ .type = db.device, .index = at[k], .name = name });
            if (db.model[k] != .none) try modelled.append(arena, .{ .type = db.device, .index = at[k], .name = deck.names.str(d.models[@backingInt(db.model[k])].name) });
            // A source of a pwl's tail keeps no plan value: a card alone,
            // and no device of the deck's count (its statement's source is).
            const plan: []const f64 = if (src) ax[ax_first[k]..ax_first[k + 1]] else &.{};
            tails += @intFromBool(src and plan.len == 0);
            if (src and plan.len == 0) continue;
            if (b.role == .vsource or b.role == .branch) {
                assert(b.branch != null or b.n_u == b.ports + 1);
                assert((b.branch orelse b.ports) < b.n_u);
                const branch = b.rows[at[k] * b.n_u + (b.branch orelse b.ports)];
                try probes.append(arena, branch);
                try labels.append(arena, try std.mem.concat(arena, u8, &.{ "i(", name, ")" }));
            }
            if (b.role == .vsource) {
                // A tail's chain ends at the source's own n-.
                var end = k;
                while (end + 1 < db.count() and ax_first[end + 2] == ax_first[end + 1]) end += 1;
                const neg = db.pins[end * db.pins_per + 1];
                const port = db.refs_per == 1 and db.refs[k] != .none;
                const pos = if (port) d.batches[res[0]].pins[2 * nth] else pins[0];
                assert(!port or d.batches[res[0]].pins[2 * nth + 1] == pins[0]);
                nth += @intFromBool(port);
                try v.append(arena, .{ .name = name, .branch = b.rows[at[k] * b.n_u + (b.branch orelse b.ports)], .pos = bound.node_rows[@backingInt(pos)], .neg = bound.node_rows[@backingInt(neg)], .ac = acOf(plan), .distof = .{ tone(plan[2..4]), tone(plan[4..6]) }, .port = if (port) plan[plan.len - sources.port_width ..][0..4].* else null });
            }
            if (b.role == .isource) try i.append(arena, .{ .name = name, .pos = bound.node_rows[@backingInt(pins[0])], .neg = bound.node_rows[@backingInt(pins[1])], .m = multiplier(d, db, k, b.mult), .ac = acOf(plan) });
        }
    };
    // Every named node, by row.
    const named = try arena.alloc([]const u8, bound.n);
    @memset(named, "");
    for (d.node_names[1..], bound.node_rows[1..]) |n, r| {
        assert(r != GROUND and r < bound.n); // the expansion makes a node where a pin meets it
        named[r] = deck.names.str(n);
    }
    for (named[1..], 1..) |label, r| if (label.len != 0) {
        try probes.append(arena, @intCast(r));
        try labels.append(arena, try std.mem.concat(arena, u8, &.{ "v(", label, ")" }));
    };
    // The AC rows: every voltage source drives its branch, then every
    // current source its pins, by its multiplier; their phasors add up to
    // the drive, each row's taken from its + row and added at its - row.
    const ac = try arena.alloc(AcSource, v.len + i.len);
    for (ac[0..v.len], v.items(.name), v.items(.branch), v.items(.ac)) |*a, n, br, x| a.* = .{ .name = n, .pos = GROUND, .neg = br, .re = x.re, .im = x.im, .unit = x.unit };
    for (ac[v.len..], i.items(.name), i.items(.pos), i.items(.neg), i.items(.m), i.items(.ac)) |*a, n, pos, neg, m, x| a.* = .{ .name = n, .pos = pos, .neg = neg, .re = m * x.re, .im = m * x.im, .unit = .{ m * x.unit[0], m * x.unit[1] } };
    const distof = try arena.alloc([2]f64, 2 * v.len);
    for (v.items(.distof), 0..) |pair, k| {
        distof[k] = pair[0];
        distof[v.len + k] = pair[1];
    }
    const drive = try arena.alloc(f64, 2 * @as(usize, bound.n));
    @memset(drive, 0);
    for (ac) |a| {
        if (a.pos != GROUND) {
            drive[a.pos] -= a.re;
            drive[bound.n + a.pos] -= a.im;
        }
        if (a.neg != GROUND) {
            drive[a.neg] += a.re;
            drive[bound.n + a.neg] += a.im;
        }
    }
    // The `.sp` ports by number; a second source on one is its balanced
    // port's - leg (net_publish.zig `portList`; `numbers.ports` refused
    // a third and a gap).
    var n_ports: usize = 0;
    for (v.items(.port)) |p| n_ports = @max(n_ports, if (p) |q| @as(usize, @intFromFloat(q[0])) else 0);
    const list = try arena.alloc(core.query.Port, n_ports);
    @memset(list, .{ .node = GROUND, .branch = core.query.Port.no_branch });
    for (v.items(.port), v.items(.pos), v.items(.neg), v.items(.branch)) |p, pos, neg, br| if (p) |q| {
        const slot = &list[@as(usize, @intFromFloat(q[0])) - 1];
        if (slot.branch != core.query.Port.no_branch) slot.balanced = .{ .node = pos, .neg = neg, .branch = br } else slot.* = .{ .node = pos, .branch = br, .z0 = q[1], .neg = neg, .band = .{ .harmonic = @intFromFloat(q[2]), .sign = @intFromFloat(q[3]) } };
    };
    for (list) |p| assert(p.branch != core.query.Port.no_branch);
    // The last net the deck names: a pwl tail's joints are named "", and
    // the node behind a port's resistor is the circuit's.
    var last = bound.node_rows.len - 1;
    while (last > 0 and (deck.names.str(d.node_names[last]).len == 0 or behind[last])) last -= 1;
    const s = &el.plan.sources;
    s.source_node = if (v.len > 0) v.items(.pos)[0] else GROUND;
    s.source_branch = if (v.len > 0) v.items(.branch)[0] else GROUND;
    s.output_node = bound.node_rows[last];
    s.ac_drive = drive;
    s.bindings = .{ .v_names = v.items(.name), .i_names = i.items(.name), .v_branches = v.items(.branch), .v_pos = v.items(.pos), .v_neg = v.items(.neg), .i_pos = i.items(.pos), .i_neg = i.items(.neg), .v_distof1 = distof[0..v.len], .v_distof2 = distof[v.len..], .ports = list, .ac_sources = ac };
    el.plan.record.probes = probes.items;
    el.plan.record.probe_labels = labels.items;
    el.report.probe_labels = labels.items;
    el.report.card_names = try .init(arena, cards.items);
    el.report.card_models = try .init(arena, modelled.items);
    assert(nth == res[1]);
    return deckOf(&el.plan, &el.report, d.deviceCount() - tails - res[1], cards.items, ports);
}

// ---- private ----

/// Whether bound batch `a` staged before bound batch `b`: a lower rank.
fn earlier(batches: []const Batch, a: u32, b: u32) bool {
    assert(a < batches.len and b < batches.len);
    assert(a != b);
    return batches[a].rank < batches[b].rank;
}

/// The AC row of a source from its plan values: `ac` (0) at `acphase` (1,
/// degrees, 0 when not given); a source with no `ac` drives nothing, its
/// unit 1 (net_cards.zig `sourceAc`).
fn acOf(plan: []const f64) Ac {
    assert(plan.len >= sources.aux_fixed);
    assert(plan[0] == plan[0] or plan[1] != plan[1]); // `acphase` needs `ac`
    if (plan[0] != plan[0]) return .{ .re = 0, .im = 0, .unit = .{ 1, 0 } };
    const phase = if (plan[1] != plan[1]) 0 else plan[1];
    const rad = phase * (std.math.pi / 180.0);
    const unit = [2]f64{ @cos(rad), @sin(rad) };
    return .{ .re = plan[0] * unit[0], .im = plan[0] * unit[1], .unit = unit };
}

/// A distortion tone from its two plan values, magnitude and phase; `{0,
/// 0}`, no tone, when not given (net_cards.zig `sourceDisto`).
fn tone(pair: []const f64) [2]f64 {
    assert(pair.len == 2);
    assert(pair[0] == pair[0] or pair[1] != pair[1]);
    return if (pair[0] != pair[0]) .{ 0, 0 } else .{ pair[0], pair[1] };
}

/// The value instance `k` of design batch `b` writes to ordinal `ord`
/// last; 1 when it writes none.
fn multiplier(d: *const core.Design, b: core.design.Batch, k: usize, ord: ParamId) f64 {
    assert(k < b.count());
    assert(b.first[k] <= b.first[k + 1]);
    var m: f64 = 1;
    for (d.param[b.first[k]..b.first[k + 1]], d.value[b.first[k]..b.first[k + 1]]) |p, x| {
        if (p == ord) m = x;
    }
    return m;
}

/// The old front end's deck of `plan` and `report`: each column copied to
/// its field, and `n_devices`, `cards` and `emir_ports`, which have no
/// column, as given. Slices are shared, not copied. `op_guess`, `warm_op`
/// and `temper` keep their defaults: the session sets the first two, and
/// `Plan.live` is not read before the sweeps are.
fn deckOf(plan: *const core.Plan, report: *const core.Report, n_devices: u32, cards: []const CardRef, emir_ports: []const u32) core.Deck {
    assert(plan.sources.bindings != null);
    assert(report.probe_labels.len == plan.record.probes.len);
    return .{
        .probes = plan.record.probes,
        .probe_labels = plan.record.probe_labels,
        .source_node = plan.sources.source_node,
        .source_branch = plan.sources.source_branch,
        .output_node = plan.sources.output_node,
        .ac_drive = plan.sources.ac_drive,
        .title = report.title,
        .n_devices = n_devices,
        .ic = plan.start.ic,
        .uic_ic = plan.start.uic_ic,
        .nodeset = plan.start.nodeset,
        .deck_tol = plan.defaults.tol,
        .deck_temp = plan.defaults.temp_c,
        .deck_method = plan.defaults.method,
        .queries = plan.queries,
        .bindings = plan.sources.bindings.?,
        .cards = cards,
        .card_names = report.card_names,
        .ac_overrides = plan.sources.ac_overrides,
        .noise_gaps = plan.admission.noise_gaps,
        .topology = plan.admission.topology,
        .measures = report.measures,
        .variants = plan.variants,
        .save_op = report.save_op,
        .mosra = plan.mosra,
        .stims = report.stims,
        .soa = report.soa,
        .opvars = plan.record.opvars,
        .opvar_probes = plan.record.opvar_probes,
        .opvar_labels = plan.record.opvar_labels,
        .emir_ports = emir_ports,
        .em_recovery = report.em_recovery,
        .card_models = report.card_models,
        .emir_file = report.emir_file,
    };
}
