//! `build`: a `core.Design` in, the frozen `Circuit` out. Each instance of
//! each batch is bound by the catalog's one binder (catalog/binder.zig) from
//! its rows of `Design.param` and `Design.value`, is given its pins' rows
//! and its internal unknowns' rows, and is staged through its device's
//! vtable into a `Builder`, which freezes the pattern. Rows are numbered as
//! the legacy card pass numbers them, so the two front ends' circuits
//! compare row for row: batches in the legacy bucket order of their
//! device's letter, a node's row where a pin first meets it, an instance's
//! internal unknowns right after its pins, a subcircuit instance's tag on
//! every row its devices' pins touch. An instance's list writes go to the
//! binder with its number writes. A device's hidden pins are wired from
//! the devices it names (`Batch.refs`): a current-controlled source's
//! sense pair is the next link of a 0 V chain from a tap its voltage
//! source drives to that source's n-, and a mutual inductance's two ports
//! are its inductors' branch rows, its `k` the coupling times
//! sqrt(L1 L2). A port source names its z0 resistor: the source's n+ is
//! the resistor's first pin, numbered with its n- before the node behind
//! the resistor, and the resistor's proto is made before the source's.
//! A behavioural instance's tape is lowered (bsource_tape.zig) once its
//! probes have rows: its `v` nodes' rows in tape order, each `i` target's
//! branch row; each piece the cut splits off is a bsource on a new row,
//! staged before the instance; an instance that reads a branch current
//! stages after the deferred letters, when every branch row exists.
//! Cites spec A2 (`core.Design`); spec D 2.2 items 1, 2 (c) and 6 (the
//! binder over Design rows, a refusal's code); the legacy pass it numbers
//! like: frontend/Circuit/net_builder.zig `build` (bucket order) and
//! `tagSubcircuitNodes`, net_devices.zig `deviceNodes` (a pin left out is
//! ground), Builder.zig `addDevice` (internal unknowns), net_card.zig:
//! 120-128 (a sensed source's tap), net_passive.zig `addBranchRef` (the
//! chain), `addKinduc` and `winding` (M and the windings' temperatures),
//! net_card.zig:103-120 (a portnum V card: n+, n-, then `#res`),
//! net_tape.zig `addBsource` (rows, pieces, then the card), net_card.zig:187
//! and net_branches.zig:110-131 (a B reading i() waits for the branches).
//!
//! Contents:
//! - `pub const no_row: u32`, `pub const no_write: u32`, `pub const no_model: u32`
//! - `pub const Refusal = struct`
//! - `pub const Error`
//! - `pub fn build(gpa: Allocator, scratch: Allocator, lib: *const Library, design: *const core.Design, names: *const core.InternPool, tol: core.numerics.Tolerances, node_rows: []u32, places: []u32, refusal: *Refusal) Error!Circuit`
//! - `pub fn stageRank(device: core.DeviceType) usize`

const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const core = @import("core");
const abi = @import("device_abi");
const binder = @import("catalog/binder.zig");
const catalog = @import("catalog.zig");
const Builder = @import("Builder.zig");
const Circuit = @import("Circuit.zig");
const Library = @import("Library.zig");
const bt = @import("bsource_tape.zig");
const Descriptor = @import("catalog/descriptor.zig").Descriptor;
const List = @import("catalog/descriptor.zig").List;
const NodeId = core.design.NodeId;
const GROUND = core.GROUND;

/// `node_rows` of a design node no pin connects: it has no row.
pub const no_row: u32 = std.math.maxInt(u32);

/// `Refusal.write` of a refusal that is no one write's (a pin count).
pub const no_write: u32 = std.math.maxInt(u32);

/// `Refusal.model` of a refusal that is an instance's, not a model's.
pub const no_model: u32 = std.math.maxInt(u32);

/// Why `build` refused a design, and where: the code (`core.diag`), the
/// batch and the instance the binder refused, and the `Design.param` row
/// of the refused write, or `no_write`. A design keeps no source span, so
/// the caller names the statement (spec D 2.2 item 2 (d)).
pub const Refusal = struct {
    code: core.diag.Code = .unknown_parameter,
    batch: u32 = 0,
    instance: u32 = 0,
    write: u32 = no_write,
    /// The `Design.models` row refused, or `no_model`; when set, `batch`
    /// and `instance` are not read and `write` counts from `Model.writes.start`.
    model: u32 = no_model,
};

/// Every way `build` fails. `Refused`: the binder refused an instance, and
/// `Refusal` says which. `TooManyNodes`: more than 2^32 - 1 rows.
pub const Error = error{ Refused, TooManyNodes } || Circuit.FreezeError;

/// The binder over the device ABI's vtable.
const Bind = binder.Binder(abi.DeviceVtable);

/// The legacy card pass's bucket order (net_builder.zig `build`): V and L
/// cards first, the cards that sense another's branch next, then the rest.
const bucket_order = "vlifhwkabcdegjmnopqrstuxyz";

/// The cards the legacy pass binds after every other, in this order: it
/// numbers their pins where their bucket comes (net_card.zig:69-79,
/// `topoMark`), then defers them (:181, 184) until the rows they name
/// exist (net_builder.zig:380-385 `resolveDeferred`).
const deferred = "fhwk";

/// The card letter of each device whose select row has none: a filter
/// device's, an E card's LAPLACE, POLE or DELAY or a G card's
/// (net_filters.zig); a bsource variant's, which the legacy reader commits
/// as a B card (reader_behavioural.zig:166). select.zig gives one letter
/// one row (descriptor.zig `selectError`).
const bucket_letters = [_]struct { []const u8, u8 }{ .{ "vcvs_laplace", 'e' }, .{ "vccs_laplace", 'g' }, .{ "vcvs_delay", 'e' }, .{ "vccs_delay", 'g' }, .{ "bsource_d", 'b' }, .{ "bsource_di", 'b' }, .{ "bsource_i", 'b' } };

/// What staging leaves for the batches after it, per device id
/// (`core.design.DeviceId`), and each batch's first id: `base` has one
/// entry more than the batches. `inner`: a device's branch row, its
/// unknown `flow(p,n)` (an inductor's, which a mutual inductance couples;
/// the row an `i()` reads), `no_row` before it is staged or without one.
/// `left`: how many sensors still chain from a voltage source; `tap`: the
/// next one's cp row; `end`: the row the chain ends on, the source's own
/// n-. `place`: the device's ordinal in its frozen proto (`build`'s
/// `places`).
const Links = struct { base: []u32, inner: []u32, left: []u32, tap: []u32, end: []u32, place: []u32 };

/// What a behavioural batch's staging reads and writes: `build`'s
/// arguments and tables.
const Ctx = struct { b: *Builder, scratch: Allocator, design: *const core.Design, names: *const core.InternPool, host: binder.Host, node_rows: []u32, links: Links, refusal: *Refusal };

/// Which instances of a behavioural batch `stageTapes` stages: at its
/// bucket every one whose tape reads no branch current, the others' pins
/// numbered only (`early`); after the deferred letters, those (`late`).
const Pass = enum { early, late };

/// The unknown a branch current is read from (net_devices.zig `internalRow`).
const flow = "flowZ28pZ2cnZ29";

comptime {
    // The bsource arrays hold what a tape fills (bsource.va:93-97;
    // bsrc_tape.zig `Tape.store` asserts the same of the legacy store).
    @setEvalBranchQuota(100_000);
    for ([_]catalog.Builtins.Device{ .bsource, .bsource_d, .bsource_di, .bsource_i }) |v| {
        const d = catalog.Builtins.get(v);
        assert(d.spanOf(d.resolve("op_code").?).? == bt.cap.ops and d.spanOf(d.resolve("op_a").?).? == bt.cap.ops);
        assert(d.spanOf(d.resolve("op_b").?).? == bt.cap.ops and d.spanOf(d.resolve("consts").?).? == bt.cap.consts);
        assert(d.num_ports == 2 + bt.cap.probes and d.pins_shown == 2);
    }
}

/// One instance's scratch, sized for a device's vtable: its Model and
/// Instance bytes, its rows (`nodes`, the ports first) and the internal
/// unknowns' aliases `collapse` writes (`col`).
const Slot = struct {
    model: []align(16) u8,
    instance: []align(16) u8,
    nodes: []u32,
    col: []i32,

    fn init(scratch: Allocator, vt: *const abi.DeviceVtable) Allocator.Error!Slot {
        assert(vt.n_u >= 1);
        const model = try scratch.alignedAlloc(u8, .@"16", vt.model_size);
        errdefer scratch.free(model);
        const instance = try scratch.alignedAlloc(u8, .@"16", vt.instance_size);
        errdefer scratch.free(instance);
        const nodes = try scratch.alloc(u32, vt.n_u);
        errdefer scratch.free(nodes);
        const col = try scratch.alloc(i32, vt.n_u);
        assert(col.len == nodes.len);
        return .{ .model = model, .instance = instance, .nodes = nodes, .col = col };
    }

    fn deinit(s: Slot, scratch: Allocator) void {
        assert(s.col.len == s.nodes.len);
        scratch.free(s.col);
        scratch.free(s.nodes);
        scratch.free(s.instance);
        scratch.free(s.model);
    }
};

/// Where a card sits, for a refusal: batch, instance and its first write.
const Where = struct { batch: u32, instance: u32, first: u32 };

/// The kinduc parameters each winding's inductor parameter goes to:
/// `tnom`, `temp`, `dtemp`, `tc1`, `tc2` (models/kinduc.va:36-45).
const windings = [2][5][]const u8{
    .{ "l1tnom", "l1temp", "l1dtemp", "l1tc1", "l1tc2" },
    .{ "l2tnom", "l2temp", "l2dtemp", "l2tc1", "l2tc2" },
};
const winding_keys = [5][]const u8{ "tnom", "temp", "dtemp", "tc1", "tc2" };

/// Binds and stages every instance of `design` and freezes the result,
/// which `gpa` owns (`Circuit.deinit`); `scratch` holds what dies before
/// the return, all of it freed. Writes into `node_rows`, one entry per
/// `design.node_names` row, each node's frozen row, `no_row` for a node no
/// pin connects, and into `places`, one entry per device id, its ordinal
/// in its frozen proto (pieces of a tape counted). `names` is the pool `design`'s names index; a row's label
/// borrows it until the freeze copies it. `tol` and `design.tnom_c` are
/// the host fields a model reads through `$simparam`. Fails with `Refused`,
/// `refusal` filled, at the first instance the binder refuses, having freed
/// everything; on any error every `node_rows` entry is `no_row`. Asserts
/// what the expansion (E4, E6c, E6b-2, E7a) guarantees and what a later section adds first:
/// each instance's model `.none` or a row of `design.models` of its batch's
/// device; no text writes (E7b); list writes of
/// instances alone, in `core.Design`'s order, none on a behavioural batch
/// (`bsource`, `bsource_d`, `bsource_di`, `bsource_i`); one tape per
/// behavioural instance, a source's output (`param` `.none`), sorted by
/// batch and instance, and none else; at most
/// one batch per device type (a second would join the first's proto); every
/// batch a built-in with `pins_per` its shown pins, and a hidden pair only
/// on a current-controlled source (one reference, a voltage source) or a
/// mutual inductance (two, inductors), told by the catalog's device type;
/// a voltage source's one reference, its port's z0 resistor or `.none`;
/// finite host values.
pub fn build(
    gpa: Allocator,
    scratch: Allocator,
    lib: *const Library,
    design: *const core.Design,
    names: *const core.InternPool,
    tol: core.numerics.Tolerances,
    node_rows: []u32,
    places: []u32,
    refusal: *Refusal,
) Error!Circuit {
    assert(node_rows.len == design.node_names.len and node_rows.len >= 1);
    // Before the first allocation: every error leaves `node_rows` so.
    @memset(node_rows, no_row);
    assert(design.text_writes.len == 0);
    for (design.batches) |x| for (x.model) |m| if (m != .none) {
        assert(@backingInt(m) < design.models.len);
        assert(design.models[@backingInt(m)].device == x.device);
    };
    var at: usize = 0;
    for (design.batches, 0..) |x, k| if (behavioural(x.device)) for (0..x.count()) |inst| {
        assert(at < design.tapes.len and design.tapes[at].param == .none);
        assert(design.tapes[at].batch == k and design.tapes[at].instance == inst);
        at += 1;
    };
    assert(at == design.tapes.len);
    for (design.list_writes, 0..) |w, k| {
        const before = if (k == 0) w else design.list_writes[k - 1];
        assert(w.model == .none and w.batch < design.batches.len and !behavioural(design.batches[w.batch].device));
        assert(before.batch < w.batch or (before.batch == w.batch and before.instance <= w.instance));
    }
    const host: binder.Host = .{ .nom_temp_c = design.tnom_c, .reltol = tol.reltol, .abstol = tol.abstol, .vntol = tol.vntol, .gmin = tol.gmin };
    inline for (@typeInfo(binder.Host).@"struct".field_names) |f| assert(std.math.isFinite(@field(host, f)));
    for (design.batches, 0..) |x, k| for (design.batches[0..k]) |y| assert(x.device != y.device);

    const order = try scratch.alloc(u32, design.batches.len);
    defer scratch.free(order);
    for (order, 0..) |*o, i| o.* = @intCast(i);
    std.sort.insertion(u32, order, design.batches, bucketFirst);
    const n_dev = design.deviceCount();
    assert(places.len == n_dev);
    const cells = try scratch.alloc(u32, design.batches.len + 1 + 4 * @as(usize, n_dev));
    defer scratch.free(cells);
    const links: Links = .{
        .base = cells[0 .. design.batches.len + 1],
        .inner = cells[design.batches.len + 1 ..][0..n_dev],
        .left = cells[design.batches.len + 1 + n_dev ..][0..n_dev],
        .tap = cells[design.batches.len + 1 + 2 * n_dev ..][0..n_dev],
        .end = cells[design.batches.len + 1 + 3 * n_dev ..][0..n_dev],
        .place = places,
    };
    links.base[0] = 0;
    for (design.batches, 0..) |x, k| links.base[k + 1] = links.base[k] + x.count();
    @memset(cells[design.batches.len + 1 ..], no_row);
    @memset(places, no_row);
    @memset(links.left, 0);
    // Each voltage source's sensors, which chain from its tap.
    for (design.batches) |x| if (sensing(x)) for (x.refs) |r| {
        assert(r != .none);
        links.left[@backingInt(r)] += 1;
    };

    var b = try Builder.init(gpa, lib);
    errdefer b.deinit();
    errdefer @memset(node_rows, no_row);
    node_rows[0] = GROUND;
    const ctx: Ctx = .{ .b = &b, .scratch = scratch, .design = design, .names = names, .host = host, .node_rows = node_rows, .links = links, .refusal = refusal };
    for (order) |i| {
        const x = design.batches[i];
        if (behavioural(x.device)) {
            try stageTapes(ctx, i, .early);
        } else if (std.mem.findScalar(u8, deferred, catalog.builtins[@backingInt(x.device)].letter) == null) {
            try stage(&b, scratch, design, names, host, i, node_rows, links, refusal);
        } else for (x.pins) |p| if (p != .none) {
            _ = try rowOf(&b, design, names, node_rows, p);
        };
    }
    for (deferred) |letter| for (order) |i| {
        if (catalog.builtins[@backingInt(design.batches[i].device)].letter == letter) try stage(&b, scratch, design, names, host, i, node_rows, links, refusal);
    };
    // The tapes that read a branch current, once every branch row exists.
    for (order) |i| if (behavioural(design.batches[i].device)) try stageTapes(ctx, i, .late);
    for (places) |p| assert(p != no_row);
    var perm: ?[]const u32 = null;
    const circuit = try b.compilePerm(&perm);
    if (perm) |p| {
        for (node_rows) |*row| if (row.* != no_row) {
            row.* = p[row.*];
        };
        gpa.free(p);
    }
    assert(node_rows[0] == GROUND);
    return circuit;
}

/// Where `build` stages a batch of device type `device` among the
/// others: its bucket's place, then the deferred letters after every
/// bucket, in `deferred` order. Lower stages first; batches of one rank
/// stage in design order. The legacy pass lists its cards in this order
/// (Builder.zig `countCard`), while a port's resistor makes its proto
/// early, so the frozen batches can come in another one.
pub fn stageRank(device: core.DeviceType) usize {
    assert(@backingInt(device) < catalog.builtins.len);
    const late = std.mem.findScalar(u8, deferred, catalog.builtins[@backingInt(device)].letter);
    const rank = if (late) |k| bucket_order.len + 1 + k else bucket(device);
    assert(rank <= bucket_order.len + deferred.len);
    return rank;
}

// ---- private ----

/// Binds and stages every instance of batch `i`, in batch order.
fn stage(b: *Builder, scratch: Allocator, design: *const core.Design, names: *const core.InternPool, host: binder.Host, i: u32, node_rows: []u32, links: Links, refusal: *Refusal) Error!void {
    const batch = design.batches[i];
    assert(@backingInt(batch.device) < catalog.builtins.len);
    const d = &catalog.builtins[@backingInt(batch.device)];
    const vt = b.lib.vtable(batch.device);
    const sensor = sensing(batch);
    const coupling = batch.device == catalog.Builtins.deviceType(.kinduc);
    const port = batch.device == catalog.Builtins.deviceType(.vsource) and batch.refs_per == 1;
    const hidden: u8 = if (sensor or coupling) 2 else 0;
    const named: u8 = if (sensor) 1 else if (coupling) 2 else 0;
    assert(batch.pins_per == d.pins_shown and d.num_ports - d.pins_shown == hidden);
    assert(batch.refs_per == named or port);
    assert(vt.systf_calls.len == 0 and vt.n_u >= d.num_ports);
    const count = batch.count();
    if (count == 0) return;
    const slot = try Slot.init(scratch, vt);
    defer slot.deinit(scratch);
    const nodes = slot.nodes;
    // The model bound last, which each instance on it starts from.
    const base = try scratch.alignedAlloc(u8, .@"16", vt.model_size);
    defer scratch.free(base);
    var bound: core.design.ModelId = .none;
    // The batch's list writes are one run, instance by instance.
    var lw: usize = 0;
    while (lw < design.list_writes.len and design.list_writes[lw].batch < i) lw += 1;
    for (0..count) |k| {
        const id = links.base[i] + k;
        // A sensor's control pair is the next link of its source's chain,
        // made before its own pins' rows (net_passive.zig `addBranchRef`).
        if (sensor) {
            assert(batch.refs[k] != .none);
            const v = @backingInt(batch.refs[k]);
            assert(links.left[v] >= 1 and links.tap[v] != no_row);
            nodes[d.pins_shown] = links.tap[v];
            nodes[d.pins_shown + 1] = if (links.left[v] == 1) links.end[v] else try b.addNode();
            links.tap[v] = nodes[d.pins_shown + 1];
            links.left[v] -= 1;
        }
        // A port source: its n+, its resistor's first pin, and its n- take
        // their rows before the node behind the resistor, and the
        // resistor's proto is made before the source's (net_card.zig:103-120).
        if (port and batch.refs[k] != .none) {
            var r = @backingInt(batch.refs[k]);
            // Bound: one pass per batch; the one whose run holds the id.
            const rb = for (design.batches) |x| {
                if (r < x.count()) break x;
                r -= x.count();
            } else unreachable; // every id is below `deviceCount`
            assert(rb.pins_per == 2 and rb.refs_per == 0);
            // A pwl's tail follows the source under its name; n- is its
            // last source's second pin (publish.zig's `end`).
            var end = k;
            while (end + 1 < count and batch.names[end + 1] == batch.names[k]) end += 1;
            assert(end == k or batch.refs[end] == .none);
            _ = try rowOf(b, design, names, node_rows, rb.pins[2 * r]);
            _ = try rowOf(b, design, names, node_rows, batch.pins[end * batch.pins_per + 1]);
            _ = try b.protoOf(rb.device);
        }
        // The source's own proto, after the first instance's resistor's.
        if (k == 0) _ = try b.protoOf(batch.device);
        const pins = batch.pins[k * batch.pins_per ..][0..batch.pins_per];
        // The connected pins lead; a pin left out is ground (deviceNodes).
        const shown: u8 = @intCast(std.mem.findScalar(NodeId, pins, .none) orelse pins.len);
        for (pins[shown..]) |p| assert(p == .none);
        for (pins[0..shown], nodes[0..shown]) |p, *row| row.* = try rowOf(b, design, names, node_rows, p);
        @memset(nodes[shown..d.pins_shown], GROUND);
        // A mutual inductance's ports are its inductors' branch rows; the
        // inductors stage first (`bucket_order`).
        if (coupling) for (nodes[0..2], batch.refs[2 * k ..][0..2]) |*row, l| {
            assert(l != .none);
            row.* = links.inner[@backingInt(l)];
            assert(row.* != no_row);
        };
        // A sensed source drives a tap its chain starts at; the chain
        // ends at its own n- (net_card.zig:120-128).
        if (links.left[id] > 0) {
            links.end[id] = nodes[1];
            nodes[1] = try b.addNode();
            links.tap[id] = nodes[1];
        }
        const first = batch.first[k];
        const at = lw;
        while (lw < design.list_writes.len and design.list_writes[lw].batch == i and design.list_writes[lw].instance == k) lw += 1;
        const lists = try scratch.alloc(List, lw - at);
        defer scratch.free(lists);
        for (lists, design.list_writes[at..lw]) |*l, w| l.* = .{ .param = w.param, .values = design.list_values[w.values.start..][0..w.values.len] };
        var card: binder.Card = .{ .param = design.param[first..batch.first[k + 1]], .value = design.value[first..batch.first[k + 1]], .lists = lists, .pins = shown, .host = host };
        const room: usize = if (coupling) card.param.len + 2 * winding_keys.len else 0;
        const param = try scratch.alloc(core.design.ParamId, room);
        defer scratch.free(param);
        const value = try scratch.alloc(f64, room);
        defer scratch.free(value);
        if (coupling) {
            const n = couple(design, links.base, d, batch, k, param, value);
            card.param = param[0..n];
            card.value = value[0..n];
        }
        const model = batch.model[k];
        if (model != .none and model != bound) {
            const w = design.models[@backingInt(model)].writes;
            var fail: binder.Fail = .{};
            Bind.bindModel(d, vt, design.param[w.start..][0..w.len], design.value[w.start..][0..w.len], base, null, &fail) catch {
                refusal.* = refusalOf(fail, i, @intCast(k), 0);
                refusal.model = @backingInt(model);
                return error.Refused;
            };
            bound = model;
        }
        try add(b, scratch, batch.device, card, slot, if (model == .none) null else base, .{ .batch = i, .instance = @intCast(k), .first = first }, refusal);
        links.inner[id] = flowRow(d, nodes);
        links.place[id] = b.card_counts.items[@backingInt(batch.device)] - 1;
        // The pins' own rows: a sensed source's tap is no subcircuit's
        // (net_builder.zig `tagSubcircuitNodes` tags the deck's nets).
        if (batch.owners[k] != 0) for (pins[0..shown]) |p| try b.tagNodeInstance(node_rows[@backingInt(p)], batch.owners[k]);
    }
    assert(lw == design.list_writes.len or design.list_writes[lw].batch > i);
}

/// Stages the instances of behavioural batch `i` that `pass` takes, in
/// batch order (`Pass`). The batch's tapes are one run of `Design.tapes`.
fn stageTapes(c: Ctx, i: u32, pass: Pass) Error!void {
    const batch = c.design.batches[i];
    const d = &catalog.builtins[@backingInt(batch.device)];
    assert(batch.pins_per == d.pins_shown and batch.refs_per == 0);
    if (batch.count() == 0) return;
    // Bound: one turn per tape before the batch's run.
    const run = for (c.design.tapes, 0..) |t, at| {
        if (t.batch == i) break at;
    } else unreachable; // `build` asserted a tape per instance
    for (c.design.tapes[run..][0..batch.count()], 0..) |t, k| {
        const ops = c.design.ops[t.ops.start..][0..t.ops.len];
        const late = for (ops) |op| {
            if (op.code == .i) break true;
        } else false;
        // Its pins take their rows at its bucket (net_card.zig `topoMark`).
        if (pass == .early) for (batch.pins[k * batch.pins_per ..][0..batch.pins_per]) |p| if (p != .none) {
            _ = try rowOf(c.b, c.design, c.names, c.node_rows, p);
        };
        if (late == (pass == .late)) try stageTape(c, i, @intCast(k), ops);
    }
}

/// Instance `k` of behavioural batch `i`, tape `ops`: its pins' and its
/// `v` nodes' rows in tape order, each `i` target's branch row, the
/// lowering, each piece the cut splits off (on a new row), then itself
/// (net_tape.zig `addBsource`). A lowering error is a refusal.
fn stageTape(c: Ctx, i: u32, k: u32, ops: []const core.expr.Op) Error!void {
    const batch = c.design.batches[i];
    const pins = batch.pins[k * batch.pins_per ..][0..batch.pins_per];
    var out: [2]u32 = .{ GROUND, GROUND };
    for (pins, &out) |p, *row| row.* = if (p == .none) GROUND else try rowOf(c.b, c.design, c.names, c.node_rows, p);
    const keyed = try c.scratch.dupe(core.expr.Op, ops);
    defer c.scratch.free(keyed);
    for (keyed) |*op| switch (op.code) {
        .v => for ([2]*u32{ &op.a, &op.b }) |net| if (net.* != core.expr.none) {
            net.* = try rowOf(c.b, c.design, c.names, c.node_rows, @fromBackingInt(net.*));
        },
        .i => {
            assert(op.a < c.links.inner.len);
            const row = c.links.inner[op.a];
            if (row == no_row) return refuse(c, i, k, .not_expressible);
            op.* = .{ .code = .v, .a = row, .b = core.expr.none };
        },
        else => {},
    };
    var prog = bt.lower(c.scratch, keyed, c.design.consts) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.NotExpressible => refuse(c, i, k, .not_expressible),
        error.NotAscending => refuse(c, i, k, .out_of_range),
    };
    defer prog.deinit(c.scratch);
    // Each cut replaces two rows or more by one (net_tape.zig:65-72).
    for (0..prog.ins.items.len + 1) |_| {
        const r = bt.cut(&prog) orelse break;
        const row = try c.b.addNode();
        try bindTape(c, i, k, bt.tapeOf(&prog, r.start, r.end), .{ row, GROUND }, false);
        try prog.replace(c.scratch, r.start, r.end, row);
    } else unreachable; // each cut shortens the program by one row or more
    try bindTape(c, i, k, bt.tapeOf(&prog, 0, @intCast(prog.ins.items.len)), out, true);
}

/// Binds tape `t` and stages it on output rows `out`: as instance `k` of
/// batch `i` (`main`), with its own writes, its pins' subcircuit tag, its
/// branch row and its place; or as a piece of it, a `bsource`, or a
/// `bsource_d` when it holds a `ddt`, with no writes, card or tag. The
/// arrays go to the binder as list writes (binder.zig `Card.lists`).
fn bindTape(c: Ctx, i: u32, k: u32, t: bt.Tape, out: [2]u32, main: bool) Error!void {
    const batch = c.design.batches[i];
    const device = if (main) batch.device else catalog.Builtins.deviceType(if (t.n_ddt > 0) .bsource_d else .bsource);
    const d = &catalog.builtins[@backingInt(device)];
    const first = batch.first[k];
    const own: u32 = if (main) batch.first[k + 1] - first else 0;
    assert(t.n_ops >= 1 and t.n_probes <= d.num_ports - 2);
    const slot = try Slot.init(c.scratch, c.b.lib.vtable(device));
    defer slot.deinit(c.scratch);
    const param = try c.scratch.alloc(core.design.ParamId, own + 1);
    defer c.scratch.free(param);
    const value = try c.scratch.alloc(f64, own + 1);
    defer c.scratch.free(value);
    @memcpy(param[0..own], c.design.param[first..][0..own]);
    @memcpy(value[0..own], c.design.value[first..][0..own]);
    param[own] = d.resolve("n_ops").?;
    value[own] = @floatFromInt(t.n_ops);
    var arrays: [3][bt.cap.ops]f64 = undefined;
    for ([3][]const u8{ &t.code, &t.a, &t.b }, &arrays) |from, *to| for (from, to) |x, *y| {
        y.* = @floatFromInt(x);
    };
    const lists = [4]List{
        .{ .param = d.resolve("op_code").?, .values = arrays[0][0..t.n_ops] },
        .{ .param = d.resolve("op_a").?, .values = arrays[1][0..t.n_ops] },
        .{ .param = d.resolve("op_b").?, .values = arrays[2][0..t.n_ops] },
        .{ .param = d.resolve("consts").?, .values = t.consts[0..t.n_consts] },
    };
    const shown: u8 = if (main) @intCast(std.mem.findScalar(NodeId, batch.pins[k * batch.pins_per ..][0..batch.pins_per], .none) orelse batch.pins_per) else 2;
    @memcpy(slot.nodes[0..2], &out);
    @memset(slot.nodes[2..d.num_ports], GROUND);
    @memcpy(slot.nodes[2..][0..t.n_probes], t.probes[0..t.n_probes]);
    const card: binder.Card = .{ .param = param, .value = value, .lists = &lists, .pins = shown, .host = c.host };
    try add(c.b, c.scratch, device, card, slot, null, .{ .batch = i, .instance = k, .first = first }, c.refusal);
    if (!main) return;
    const id = c.links.base[i] + k;
    c.links.inner[id] = flowRow(d, slot.nodes);
    c.links.place[id] = c.b.card_counts.items[@backingInt(device)] - 1;
    if (batch.owners[k] != 0) for (batch.pins[k * batch.pins_per ..][0..shown]) |p| try c.b.tagNodeInstance(c.node_rows[@backingInt(p)], batch.owners[k]);
}

/// Refuses instance `k` of batch `i` with `code`: its tape, no one write.
fn refuse(c: Ctx, i: u32, k: u32, code: core.diag.Code) Error {
    assert(code == .not_expressible or code == .out_of_range);
    c.refusal.* = .{ .code = code, .batch = i, .instance = k, .write = no_write };
    return error.Refused;
}

/// The row of `d`'s unknown `flow(p,n)` among `nodes`; `no_row` without one.
fn flowRow(d: *const Descriptor, nodes: []const u32) u32 {
    assert(nodes.len >= d.num_ports);
    for (d.unknowns, 0..) |u, k| if (std.mem.eql(u8, u, flow)) return nodes[k];
    return no_row;
}

/// Whether `device` is a bsource variant, whose instances each run a tape.
fn behavioural(device: core.DeviceType) bool {
    const B = catalog.Builtins;
    assert(@backingInt(device) < catalog.builtins.len);
    return device == B.deviceType(.bsource) or device == B.deviceType(.bsource_d) or device == B.deviceType(.bsource_di) or device == B.deviceType(.bsource_i);
}

/// Binds `card` on `device` into `slot`, whose port rows are set; gives
/// each internal unknown its row (an alias `collapse` names, else a new
/// one); counts the card; adds the instance to the device's proto, made
/// before when the order matters. The Model starts as `base`, its model
/// row bound, or the defaults when null. A refused card fills `refusal`
/// at `where`.
fn add(b: *Builder, scratch: Allocator, device: core.DeviceType, card: binder.Card, slot: Slot, base: ?[]const u8, where: Where, refusal: *Refusal) Error!void {
    const d = &catalog.builtins[@backingInt(device)];
    const vt = b.lib.vtable(device);
    assert(slot.nodes.len == vt.n_u and vt.n_u >= d.num_ports);
    assert(slot.model.len == vt.model_size and slot.instance.len == vt.instance_size);
    var fail: binder.Fail = .{};
    Bind.bindInstance(d, vt, base, card, scratch, slot.model, slot.instance, null, &fail) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Refused => {
            refusal.* = refusalOf(fail, where.batch, where.instance, where.first);
            return error.Refused;
        },
    };
    @memset(slot.col, -1);
    if (vt.collapse) |collapse| collapse(slot.model.ptr, slot.instance.ptr, slot.col.ptr);
    for (slot.nodes[d.num_ports..], slot.col[d.num_ports..]) |*row, alias|
        row.* = if (alias >= 0) slot.nodes[@intCast(alias)] else try b.addNode();
    try b.countCard(device, "");
    try vt.proto_add((try b.protoOf(device)).ctx, b.gpa, slot.model.ptr, slot.instance.ptr, slot.nodes.ptr).unwrap();
}

/// The writes of mutual inductance `k` of `batch`, device `d`, as
/// models/kinduc.va takes them, into `param` and `value`, which hold its
/// own writes and ten more; returns how many (net_passive.zig `addKinduc`,
/// `winding`). Its own, with `k` times sqrt(L1 L2), each L its inductor's
/// last `l` write, else its model row's, else the inductor's default; then
/// per winding its inductor's `tnom` (else the design's: the inductor's
/// `$simparam`), and its `temp`, `dtemp`, `tc1`, `tc2` where the inductor
/// or its model writes them, as `l1*`, `l2*`. A refused winding write reports a row past the instance's
/// own (`Refusal.write`). `base` is `Links.base`.
fn couple(design: *const core.Design, base: []const u32, d: *const Descriptor, batch: core.design.Batch, k: usize, param: []core.design.ParamId, value: []f64) u32 {
    const first = batch.first[k];
    const own = batch.first[k + 1] - first;
    assert(param.len == own + 2 * winding_keys.len and value.len == param.len);
    assert(batch.refs_per == 2);
    @memcpy(param[0..own], design.param[first..][0..own]);
    @memcpy(value[0..own], design.value[first..][0..own]);
    var n: u32 = own;
    var l: [2]f64 = undefined;
    for (batch.refs[2 * k ..][0..2], windings, &l) |ref, names, *henry| {
        assert(ref != .none);
        const at = @backingInt(ref);
        // Bound: one pass per batch; the one whose run holds the id.
        const x = for (base[1..], 0..) |end, j| {
            if (at < end) break j;
        } else unreachable; // every id is below the last batch's end
        const lb = design.batches[x];
        const ld = &catalog.builtins[@backingInt(lb.device)];
        const from = lb.first[at - base[x]];
        const to = lb.first[at - base[x] + 1];
        const m = lb.model[at - base[x]];
        const mw: core.design.Span = if (m == .none) .{} else design.models[@backingInt(m)].writes;
        const l_id = ld.resolve("l").?;
        henry.* = lastWrite(design, from, to, l_id) orelse lastWrite(design, mw.start, mw.start + mw.len, l_id) orelse ld.table.at(l_id).default;
        for (winding_keys, names, 0..) |key, name, j| {
            const id = ld.resolve(key).?;
            const v = lastWrite(design, from, to, id) orelse lastWrite(design, mw.start, mw.start + mw.len, id) orelse if (j == 0) design.tnom_c else continue;
            param[n] = d.resolve(name).?;
            value[n] = v;
            n += 1;
        }
    }
    const k_id = d.resolve("k").?;
    for (param[0..own], value[0..own]) |p, *v| {
        if (p == k_id) v.* *= @sqrt(l[0] * l[1]);
    }
    assert(n <= param.len);
    return n;
}

/// The last of `Design.param` rows `from .. to` that writes `id`, its
/// value; null for none.
fn lastWrite(design: *const core.Design, from: u32, to: u32, id: core.design.ParamId) ?f64 {
    assert(from <= to and to <= design.param.len);
    var out: ?f64 = null;
    for (design.param[from..to], design.value[from..to]) |p, v| {
        if (p == id) out = v;
    }
    assert(out == null or std.math.isFinite(out.?));
    return out;
}

/// Whether `batch` is of a current-controlled source, `cccs` or `ccvs`
/// (the catalog's device types, not the deck's text): it names one
/// voltage source per instance.
fn sensing(batch: core.design.Batch) bool {
    assert(@backingInt(batch.device) < catalog.builtins.len);
    const yes = batch.device == catalog.Builtins.deviceType(.cccs) or batch.device == catalog.Builtins.deviceType(.ccvs);
    assert(!yes or batch.refs_per == 1);
    return yes;
}

/// The row of design node `node`: a new row, labelled with its name, the
/// first time a pin meets it.
fn rowOf(b: *Builder, design: *const core.Design, names: *const core.InternPool, node_rows: []u32, node: NodeId) error{ OutOfMemory, TooManyNodes }!u32 {
    const at = @backingInt(node);
    assert(node != .none and at < node_rows.len);
    if (node_rows[at] != no_row) return node_rows[at];
    const row = try b.addNode();
    assert(row != GROUND);
    b.node_labels.items[row] = names.str(design.node_names[at]);
    node_rows[at] = row;
    return row;
}

/// The refusal of instance `instance` of batch `batch`, whose writes start
/// at `Design.param` row `first`, from the binder's `fail`.
fn refusalOf(fail: binder.Fail, batch: u32, instance: u32, first: u32) Refusal {
    assert(fail.code != .none);
    const pins = fail.code == .too_many_pins or fail.code == .too_few_pins;
    assert(pins or fail.index <= std.math.maxInt(u32) - first);
    return .{
        .code = switch (fail.code) {
            .none => unreachable,
            .unknown_parameter, .reserved_parameter => .unknown_parameter,
            .non_finite => .not_a_number,
            .out_of_range => .out_of_range,
            .too_many_pins, .too_few_pins => .port_count,
            .prepare_refused => .prepare_refused,
        },
        .batch = batch,
        .instance = instance,
        .write = if (pins) no_write else first + fail.index,
    };
}

/// Whether batch `a` stages before batch `b`: its device's letter comes
/// earlier in `bucket_order`. Ties keep the design's order (a stable sort).
fn bucketFirst(batches: []const core.design.Batch, a: u32, b: u32) bool {
    assert(a < batches.len and b < batches.len);
    assert(a != b);
    return bucket(batches[a].device) < bucket(batches[b].device);
}

/// The place of a batch's device in `bucket_order`: its card letter, else
/// its `.model` LEVEL letter; past the end for a device with neither.
fn bucket(device: core.DeviceType) usize {
    assert(@backingInt(device) < catalog.builtins.len);
    const d: *const Descriptor = &catalog.builtins[@backingInt(device)];
    // A filter device or a bsource variant has no letter of its own.
    const given = for (bucket_letters) |f| {
        if (std.mem.eql(u8, d.name, f[0])) break f[1];
    } else 0;
    const letter = if (d.letter != 0) d.letter else if (given != 0) given else d.level_letter;
    assert(bucket_order.len < std.math.maxInt(u8));
    return std.mem.findScalar(u8, bucket_order, letter) orelse bucket_order.len;
}
