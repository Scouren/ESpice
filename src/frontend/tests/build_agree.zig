//! `device.build` against the legacy path, one circuit through both. The
//! docs examples divider, rc_lowpass and opamp_subckt go in as legacy
//! cards through `prepare` and `build` (the front end that ships), and as
//! the `core.Design` the elaborator makes of their language twins
//! (tests/lang/examples), written here by hand; the two frozen circuits
//! must agree in every field the bound golden prints (tools/prepdump.zig
//! `dumpBound`): sizes, flags, node names, the pattern and its blocks, and
//! per batch its facts, each instance's rows and each parameter's bits;
//! and beyond the golden, per instance, the bytes of the Model row it
//! uses and every scalar
//! field of the catalog's table (host fields, integer parameters, the
//! Instance) and its `$param_given` bits.
//! Oracle: the legacy path (a differential test). Each number is written
//! as the legacy reader reads it, a mantissa times a power of ten
//! (Parse/spice_number.zig:143), so the two number readers are not under
//! test; opamp_subckt's computed R1 is written as a number (15.9k), since
//! evaluation is E4's (its own tests). A source that is no PULSE has its
//! `pulse_td` parked at 1e30 by the legacy pass (Circuit/net_publish.zig
//! `resolvePulseDefaults`); the design writes it, as E6 must.
//!
//! Contents:
//! - `pub fn expectSameCircuit(old: *device.Circuit, new: *device.Circuit) !void`

const std = @import("std");
const testing = std.testing;
const assert = std.debug.assert;
const core = @import("core");
const device = @import("device");
const input = @import("../Jobs.zig");
const design = core.design;
const B = device.Builtins;

/// One instance of a hand-written design: its device, name, owner, pins
/// (node indices into the deck's node list) and writes.
const Inst = struct {
    device: B.Device,
    name: []const u8,
    owner: u32 = 0,
    pins: []const u32,
    keys: []const []const u8,
    values: []const f64,
};

/// The model column of a batch: no model rows.
const no_models: [8]design.ModelId = @splat(.none);

/// Fails at the first field of the bound golden (`dumpBound`) where `new`
/// differs from `old`, or at the first instance whose bytes of the Model
/// row it uses, scalar
/// fields or given bits differ (`expectSameRows`). Public for the
/// language path's differential test (elab_agree.zig).
pub fn expectSameCircuit(old: *device.Circuit, new: *device.Circuit) !void {
    try old.countParams();
    try new.countParams();
    try testing.expectEqual(old.n, new.n);
    try testing.expectEqual(old.nnz, new.nnz);
    try testing.expectEqual(old.has_charge, new.has_charge);
    try testing.expectEqual(old.has_state_q, new.has_state_q);
    try testing.expectEqual(old.linear, new.linear);
    try testing.expectEqual(old.needs_tran_op, new.needs_tran_op);
    try testing.expectEqual(old.vpi == null, new.vpi == null);
    try testing.expectEqualSlices(bool, old.current_row, new.current_row);
    for (0..old.n) |i| try testing.expectEqualStrings(old.nodeName(@intCast(i)), new.nodeName(@intCast(i)));
    try testing.expectEqualSlices(u32, old.col_ptr, new.col_ptr);
    try testing.expectEqualSlices(u32, old.row_idx, new.row_idx);
    try testing.expectEqualSlices(u32, old.diag_slots, new.diag_slots);
    try testing.expectEqualSlices(u32, old.ac_dyn_slots, new.ac_dyn_slots);
    try testing.expectEqualSlices(u32, old.param_starts, new.param_starts);
    try testing.expectEqual(old.bbd == null, new.bbd == null);
    if (old.bbd) |ob| {
        const nb = new.bbd.?;
        try testing.expectEqual(ob.coupling_start, nb.coupling_start);
        try testing.expectEqual(ob.coupling_size, nb.coupling_size);
        try testing.expectEqualSlices(core.numerics.BbdBlock, ob.blocks, nb.blocks);
    }
    try testing.expectEqualSlices(core.DeviceType, old.batch_types, new.batch_types);
    for (old.batches, new.batches, old.batch_types) |ob, nb, bt| {
        try testing.expectEqual(ob.count, nb.count);
        try testing.expectEqual(ob.n_u, nb.n_u);
        try testing.expectEqual(ob.has_charge, nb.has_charge);
        try testing.expectEqual(ob.has_const_jacobian, nb.has_const_jacobian);
        try testing.expectEqual(ob.digital, nb.digital);
        try testing.expectEqualSlices(u32, ob.hooks.scatter_tapes(ob.ctx).rows, nb.hooks.scatter_tapes(nb.ctx).rows);
        const ol = try ob.hooks.param_layout.?(ob.ctx).unwrap();
        const nl = try nb.hooks.param_layout.?(nb.ctx).unwrap();
        try testing.expectEqual(ol.fields.len, nl.fields.len);
        for (ol.fields, nl.fields, 0..) |of, nf, fi| {
            try testing.expectEqualStrings(of.name, nf.name);
            for (0..ob.count) |i| {
                const ord: u32 = @intCast(fi * ob.count + i);
                const ov: u64 = @bitCast(ol.ptr(ord).*);
                const nv: u64 = @bitCast(nl.ptr(ord).*);
                if (ov != nv) std.debug.print("{s}[{d}].{s}: legacy {x}, build {x}\n", .{ ob.type_name, i, of.name, ov, nv });
                try testing.expectEqual(ov, nv);
            }
        }
        for (0..ob.count) |i| try expectSameRows(@backingInt(bt), ol, nl, @intCast(i));
    }
}

// ---- private ----

/// A number as the legacy reader reads `<mantissa><suffix>`: the mantissa
/// times the suffix's power of ten, rounded once (Parse/spice_number.zig
/// `inpEvaluate`); `power` is that power, correctly rounded as its literal.
fn sp(mantissa: f64, power: f64) f64 {
    std.debug.assert(mantissa >= 0 and power > 0);
    std.debug.assert(@floor(mantissa) == mantissa);
    return mantissa * power;
}

/// The design of `nodes` and `insts`, one batch per device in the order
/// the devices first appear; `pool` holds its names, `a` its tables.
fn designOf(a: std.mem.Allocator, pool: *core.InternPool, nodes: []const []const u8, owners: []const u32, insts: []const Inst) !core.Design {
    const node_names = try a.alloc(core.Name, nodes.len);
    for (nodes, node_names) |n, *out| out.* = try pool.intern(a, n);
    var batches: std.ArrayList(design.Batch) = .empty;
    var param: std.ArrayList(design.ParamId) = .empty;
    var value: std.ArrayList(f64) = .empty;
    for (insts, 0..) |first_inst, i| {
        const seen = for (insts[0..i]) |earlier| {
            if (earlier.device == first_inst.device) break true;
        } else false;
        if (seen) continue;
        const d = B.get(first_inst.device);
        var names: std.ArrayList(core.Name) = .empty;
        var own: std.ArrayList(u32) = .empty;
        var pins: std.ArrayList(design.NodeId) = .empty;
        var first: std.ArrayList(u32) = .empty;
        for (insts) |inst| if (inst.device == first_inst.device) {
            try names.append(a, try pool.intern(a, inst.name));
            try own.append(a, inst.owner);
            for (inst.pins) |p| try pins.append(a, @fromBackingInt(p));
            try first.append(a, @intCast(param.items.len));
            for (inst.keys, inst.values) |k, v| {
                try param.append(a, d.resolve(k).?);
                try value.append(a, v);
            }
        };
        try first.append(a, @intCast(param.items.len));
        try batches.append(a, .{
            .device = B.deviceType(first_inst.device),
            .pins_per = d.pins_shown,
            .names = names.items,
            .owners = own.items,
            .model = no_models[0..names.items.len],
            .pins = pins.items,
            .first = first.items,
        });
    }
    return .{ .node_names = node_names, .node_owner = owners, .batches = batches.items, .param = param.items, .value = value.items };
}

/// Fails where instance `i` differs in what the golden's parameter layout
/// leaves out (batch_params.zig `paramField`): every scalar field of the
/// catalog's table in the Model row it uses and in its Instance (non-f64
/// parameters, the host-written `__` fields) and that Model's
/// `$param_given` bits. The row's
/// index is no part of it: `device.build` shares a row only when the
/// whole Model row is byte-identical (proto_store.zig:103-111, 133-142),
/// while the legacy pass keeps such rows apart.
fn expectSameRows(t: usize, ol: device.abi.ParamLayout, nl: device.abi.ParamLayout, i: u32) !void {
    assert(i < ol.count and i < nl.count);
    const name = B.descriptors[t].name;
    const om = ol.models + @as(usize, ol.model_of[i]) * ol.model_stride;
    const nm = nl.models + @as(usize, nl.model_of[i]) * nl.model_stride;
    const oi = ol.instances + @as(usize, i) * ol.instance_stride;
    const ni = nl.instances + @as(usize, i) * nl.instance_stride;
    for (B.descriptors[t].table.params) |p| {
        const len: usize = switch (p.kind) {
            .f64, .i64, .u64 => 8,
            .f32, .i32, .u32 => 4,
            .i16, .u16 => 2,
            .i8, .u8, .bool => 1,
        };
        const a = (if (p.on == .model) om else oi) + p.offset;
        const b = (if (p.on == .model) nm else ni) + p.offset;
        if (!std.mem.eql(u8, a[0..len], b[0..len])) std.debug.print("{s}[{d}].{s}: legacy and build differ\n", .{ name, i, p.field });
        try testing.expectEqualSlices(u8, a[0..len], b[0..len]);
    }
    inline for (device.catalog, 0..) |e, k| if (comptime @hasField(e.type.Model, "given__")) if (k == t) {
        const G = @FieldType(e.type.Model, "given__");
        const og: *const G = @ptrCast(@alignCast(om + @offsetOf(e.type.Model, "given__")));
        const ng: *const G = @ptrCast(@alignCast(nm + @offsetOf(e.type.Model, "given__")));
        try testing.expect(og.eql(ng.*));
    };
}

/// Builds `legacy` through the shipped front end and `insts` through
/// `device.build`, and compares the two circuits.
fn agree(legacy: []const u8, nodes: []const []const u8, owners: []const u32, insts: []const Inst) !void {
    const gpa = testing.allocator;
    var lib = try device.Library.init(gpa);
    defer lib.deinit();
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const nl = try input.prepare(testing.io, a, .{ .bytes = .{ .data = legacy, .origin = "agree.sp" } }, &.{});
    var old = try input.build(&lib, a, a, nl);
    defer old.deinit();
    var pool: core.InternPool = .{};
    defer pool.deinit(a);
    const d = try designOf(a, &pool, nodes, owners, insts);
    const node_rows = try a.alloc(u32, nodes.len);
    var refusal: device.Refusal = .{};
    var new = try device.build(gpa, a, &lib, &d, &pool, .{}, node_rows, &refusal);
    defer new.deinit();
    try expectSameCircuit(&old.circuit, &new);
    for (nodes, node_rows) |name, row| try testing.expectEqualStrings(name, new.nodeName(row));
}

test "the docs example divider binds as the legacy path binds it" {
    try agree(
        \\Voltage divider
        \\V1 in 0 DC 10
        \\R1 in out 1k
        \\R2 out 0 3k
        \\.op
        \\.end
    , &.{ "0", "in", "out" }, &.{ 0, 0, 0 }, &.{
        .{ .device = .vsource, .name = "v1", .pins = &.{ 1, 0 }, .keys = &.{ "dc", "pulse_td" }, .values = &.{ 10, 1e30 } },
        .{ .device = .resistor, .name = "r1", .pins = &.{ 1, 2 }, .keys = &.{"r"}, .values = &.{sp(1, 1e3)} },
        .{ .device = .resistor, .name = "r2", .pins = &.{ 2, 0 }, .keys = &.{"r"}, .values = &.{sp(3, 1e3)} },
    });
}

test "the docs example rc_lowpass binds as the legacy path binds it" {
    try agree(
        \\RC low-pass filter
        \\V1 in 0 DC 0 AC 1 PULSE(0 1 0 1u 1u 5m 10m)
        \\R1 in out 1k
        \\C1 out 0 159n
        \\.op
        \\.ac dec 10 10 100k
        \\.tran 10u 5m
        \\.end
    , &.{ "0", "in", "out" }, &.{ 0, 0, 0 }, &.{
        .{ .device = .vsource, .name = "v1", .pins = &.{ 1, 0 }, .keys = &.{ "waveform", "pulse_v1", "pulse_v2", "pulse_td", "pulse_tr", "pulse_tf", "pulse_pw", "pulse_per", "dc" }, .values = &.{ 1, 0, 1, 0, sp(1, 1e-6), sp(1, 1e-6), sp(5, 1e-3), sp(10, 1e-3), 0 } },
        .{ .device = .resistor, .name = "r1", .pins = &.{ 1, 2 }, .keys = &.{"r"}, .values = &.{sp(1, 1e3)} },
        .{ .device = .capacitor, .name = "c1", .pins = &.{ 2, 0 }, .keys = &.{"c"}, .values = &.{sp(159, 1e-9)} },
    });
}

test "the docs example opamp_subckt binds as the legacy path binds it" {
    // The language twin's walk (E4): nodes where first met, x1's locals
    // owned by subcircuit instance 1, each device of x1 in it.
    try agree(
        \\Inverting amplifier with an opamp subcircuit
        \\.subckt opamp inp inn out a0=100k fp=10 rout=10
        \\E1 int 0 inp inn {a0}
        \\R1 int p1 15.9k
        \\C1 p1 0 1u
        \\E2 drv 0 p1 0 1
        \\Ro drv out {rout}
        \\.ends opamp
        \\.param rin=1k rf=10k
        \\VIN in 0 DC 0.1 AC 1
        \\R1 in inv {rin}
        \\R2 inv out {rf}
        \\X1 0 inv out opamp a0=200k
        \\RL out 0 10k
        \\.op
        \\.tf v(out) VIN
        \\.ac dec 10 1 10meg
        \\.end
    , &.{ "0", "in", "inv", "out", "x1.int", "x1.p1", "x1.drv" }, &.{ 0, 0, 0, 0, 1, 1, 1 }, &.{
        .{ .device = .vsource, .name = "vin", .pins = &.{ 1, 0 }, .keys = &.{ "dc", "pulse_td" }, .values = &.{ sp(1, 1e-1), 1e30 } },
        .{ .device = .resistor, .name = "r1", .pins = &.{ 1, 2 }, .keys = &.{"r"}, .values = &.{sp(1, 1e3)} },
        .{ .device = .resistor, .name = "r2", .pins = &.{ 2, 3 }, .keys = &.{"r"}, .values = &.{sp(10, 1e3)} },
        .{ .device = .vcvs, .name = "x1.e1", .owner = 1, .pins = &.{ 4, 0, 0, 2 }, .keys = &.{"gain"}, .values = &.{sp(200, 1e3)} },
        .{ .device = .resistor, .name = "x1.r1", .owner = 1, .pins = &.{ 4, 5 }, .keys = &.{"r"}, .values = &.{sp(159, 1e2)} },
        .{ .device = .capacitor, .name = "x1.c1", .owner = 1, .pins = &.{ 5, 0 }, .keys = &.{"c"}, .values = &.{sp(1, 1e-6)} },
        .{ .device = .vcvs, .name = "x1.e2", .owner = 1, .pins = &.{ 6, 0, 5, 0 }, .keys = &.{"gain"}, .values = &.{1} },
        .{ .device = .resistor, .name = "x1.ro", .owner = 1, .pins = &.{ 6, 3 }, .keys = &.{"r"}, .values = &.{10} },
        .{ .device = .resistor, .name = "rl", .pins = &.{ 3, 0 }, .keys = &.{"r"}, .values = &.{sp(10, 1e3)} },
    });
}
