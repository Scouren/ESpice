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
//! binder with its number writes.
//! Cites spec A2 (`core.Design`); spec D 2.2 items 1, 2 (c) and 6 (the
//! binder over Design rows, a refusal's code); the legacy pass it numbers
//! like: frontend/Circuit/net_builder.zig `build` (bucket order) and
//! `tagSubcircuitNodes`, net_devices.zig `deviceNodes` (a pin left out is
//! ground), Builder.zig `addDevice` (internal unknowns).
//!
//! Contents:
//! - `pub const no_row: u32`, `pub const no_write: u32`
//! - `pub const Refusal = struct`
//! - `pub const Error`
//! - `pub fn build(gpa: Allocator, scratch: Allocator, lib: *const Library, design: *const core.Design, names: *const core.InternPool, tol: core.numerics.Tolerances, node_rows: []u32, refusal: *Refusal) Error!Circuit`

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
const Descriptor = @import("catalog/descriptor.zig").Descriptor;
const List = @import("catalog/descriptor.zig").List;
const NodeId = core.design.NodeId;
const GROUND = core.GROUND;

/// `node_rows` of a design node no pin connects: it has no row.
pub const no_row: u32 = std.math.maxInt(u32);

/// `Refusal.write` of a refusal that is no one write's (a pin count).
pub const no_write: u32 = std.math.maxInt(u32);

/// Why `build` refused a design, and where: the code (`core.diag`), the
/// batch and the instance the binder refused, and the `Design.param` row
/// of the refused write, or `no_write`. A design keeps no source span, so
/// the caller names the statement (spec D 2.2 item 2 (d)).
pub const Refusal = struct {
    code: core.diag.Code = .unknown_parameter,
    batch: u32 = 0,
    instance: u32 = 0,
    write: u32 = no_write,
};

/// Every way `build` fails. `Refused`: the binder refused an instance, and
/// `Refusal` says which. `TooManyNodes`: more than 2^32 - 1 rows.
pub const Error = error{ Refused, TooManyNodes } || Circuit.FreezeError;

/// The binder over the device ABI's vtable.
const Bind = binder.Binder(abi.DeviceVtable);

/// The legacy card pass's bucket order (net_builder.zig `build`): V and L
/// cards first, the cards that sense another's branch next, then the rest.
const bucket_order = "vlifhwkabcdegjmnopqrstuxyz";

/// Binds and stages every instance of `design` and freezes the result,
/// which `gpa` owns (`Circuit.deinit`); `scratch` holds what dies before
/// the return, all of it freed. Writes into `node_rows`, one entry per
/// `design.node_names` row, each node's frozen row, `no_row` for a node no
/// pin connects. `names` is the pool `design`'s names index; a row's label
/// borrows it until the freeze copies it. `tol` and `design.tnom_c` are
/// the host fields a model reads through `$simparam`. Fails with `Refused`,
/// `refusal` filled, at the first instance the binder refuses, having freed
/// everything; on any error every `node_rows` entry is `no_row`. Asserts
/// what the expansion (E4) guarantees and what a later section adds first:
/// no model rows (E7), text writes (E7) or tapes (E6b); list writes of
/// instances alone, in `core.Design`'s order; at most
/// one batch per device type (a second would join the first's proto); every
/// batch a built-in with no hidden pin and `pins_per` its shown pins;
/// finite host values.
pub fn build(
    gpa: Allocator,
    scratch: Allocator,
    lib: *const Library,
    design: *const core.Design,
    names: *const core.InternPool,
    tol: core.numerics.Tolerances,
    node_rows: []u32,
    refusal: *Refusal,
) Error!Circuit {
    assert(node_rows.len == design.node_names.len and node_rows.len >= 1);
    assert(design.models.len == 0 and design.text_writes.len == 0);
    assert(design.tapes.len == 0);
    for (design.list_writes, 0..) |w, k| {
        const before = if (k == 0) w else design.list_writes[k - 1];
        assert(w.model == .none and w.batch < design.batches.len);
        assert(before.batch < w.batch or (before.batch == w.batch and before.instance <= w.instance));
    }
    const host: binder.Host = .{ .nom_temp_c = design.tnom_c, .reltol = tol.reltol, .abstol = tol.abstol, .vntol = tol.vntol, .gmin = tol.gmin };
    inline for (@typeInfo(binder.Host).@"struct".field_names) |f| assert(std.math.isFinite(@field(host, f)));
    for (design.batches, 0..) |x, k| for (design.batches[0..k]) |y| assert(x.device != y.device);

    const order = try scratch.alloc(u32, design.batches.len);
    defer scratch.free(order);
    for (order, 0..) |*o, i| o.* = @intCast(i);
    std.sort.insertion(u32, order, design.batches, bucketFirst);

    var b = try Builder.init(gpa, lib);
    errdefer b.deinit();
    @memset(node_rows, no_row);
    errdefer @memset(node_rows, no_row);
    node_rows[0] = GROUND;
    for (order) |i| try stage(&b, scratch, design, names, host, i, node_rows, refusal);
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

// ---- private ----

/// Binds and stages every instance of batch `i`, in batch order.
fn stage(b: *Builder, scratch: Allocator, design: *const core.Design, names: *const core.InternPool, host: binder.Host, i: u32, node_rows: []u32, refusal: *Refusal) Error!void {
    const batch = design.batches[i];
    assert(@backingInt(batch.device) < catalog.builtins.len);
    const d = &catalog.builtins[@backingInt(batch.device)];
    const vt = b.lib.vtable(batch.device);
    assert(batch.pins_per == d.pins_shown and d.pins_shown == d.num_ports);
    assert(vt.systf_calls.len == 0 and vt.n_u >= d.num_ports);
    const count = batch.count();
    if (count == 0) return;
    const model = try scratch.alignedAlloc(u8, .@"16", vt.model_size);
    defer scratch.free(model);
    const instance = try scratch.alignedAlloc(u8, .@"16", vt.instance_size);
    defer scratch.free(instance);
    const nodes = try scratch.alloc(u32, vt.n_u);
    defer scratch.free(nodes);
    const col = try scratch.alloc(i32, vt.n_u);
    defer scratch.free(col);
    const proto = try b.protoOf(batch.device);
    // The batch's list writes are one run, instance by instance.
    var lw: usize = 0;
    while (lw < design.list_writes.len and design.list_writes[lw].batch < i) lw += 1;
    for (0..count) |k| {
        const pins = batch.pins[k * batch.pins_per ..][0..batch.pins_per];
        // The connected pins lead; a pin left out is ground (deviceNodes).
        const shown: u8 = @intCast(std.mem.findScalar(NodeId, pins, .none) orelse pins.len);
        for (pins[shown..]) |p| assert(p == .none);
        for (pins[0..shown], nodes[0..shown]) |p, *row| row.* = try rowOf(b, design, names, node_rows, p);
        @memset(nodes[shown..d.num_ports], GROUND);
        const first = batch.first[k];
        const at = lw;
        while (lw < design.list_writes.len and design.list_writes[lw].batch == i and design.list_writes[lw].instance == k) lw += 1;
        const lists = try scratch.alloc(List, lw - at);
        defer scratch.free(lists);
        for (lists, design.list_writes[at..lw]) |*l, w| l.* = .{ .param = w.param, .values = design.list_values[w.values.start..][0..w.values.len] };
        const card: binder.Card = .{ .param = design.param[first..batch.first[k + 1]], .value = design.value[first..batch.first[k + 1]], .lists = lists, .pins = shown, .host = host };
        var fail: binder.Fail = .{};
        Bind.bindInstance(d, vt, null, card, scratch, model, instance, null, &fail) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Refused => {
                refusal.* = refusalOf(fail, i, @intCast(k), first);
                return error.Refused;
            },
        };
        @memset(col, -1);
        if (vt.collapse) |collapse| collapse(model.ptr, instance.ptr, col.ptr);
        for (nodes[d.num_ports..], col[d.num_ports..]) |*row, alias|
            row.* = if (alias >= 0) nodes[@intCast(alias)] else try b.addNode();
        if (batch.owners[k] != 0) for (nodes[0..shown]) |row| try b.tagNodeInstance(row, batch.owners[k]);
        try b.countCard(batch.device, "");
        try vt.proto_add(proto.ctx, b.gpa, model.ptr, instance.ptr, nodes.ptr).unwrap();
    }
    assert(lw == design.list_writes.len or design.list_writes[lw].batch > i);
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
    return bucket(batches[a]) < bucket(batches[b]);
}

/// The place of a batch's device in `bucket_order`: its card letter, else
/// its `.model` LEVEL letter; past the end for a device with neither.
fn bucket(batch: core.design.Batch) usize {
    assert(@backingInt(batch.device) < catalog.builtins.len);
    const d: *const Descriptor = &catalog.builtins[@backingInt(batch.device)];
    const letter = if (d.letter != 0) d.letter else d.level_letter;
    assert(bucket_order.len < std.math.maxInt(u8));
    return std.mem.findScalar(u8, bucket_order, letter) orelse bucket_order.len;
}
