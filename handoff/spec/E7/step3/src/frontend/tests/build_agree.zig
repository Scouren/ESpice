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
//! `resolvePulseDefaults`); the design writes it, as E6 must. The
//! behavioural pairs write each B card's expression as the `core.expr`
//! tape the language reads it to, and an E card's `TABLE` as the `table`
//! call it stands for (Circuit/bsrc_tape.zig: width 0.1); the legacy path
//! lowers its own, so the two lowerings and their pieces are under test.
//!
//! Contents:
//! - `pub fn expectSameCircuit(old: *device.Circuit, new: *device.Circuit) !void`

const std = @import("std");
const testing = std.testing;
const assert = std.debug.assert;
const core = @import("core");
const device = @import("device");
const input = @import("../Jobs.zig");
const elab_models = @import("../elab/models.zig");
const design = core.design;
const B = device.Builtins;

/// One instance of a hand-written design: its device, name, owner, pins
/// (node indices into the deck's node list), writes, the devices it names
/// (`DeviceId`s) and its tape: `num` rows index `consts`, `v` rows name
/// node indices, `i` rows `DeviceId`s.
const Inst = struct {
    device: B.Device,
    name: []const u8,
    owner: u32 = 0,
    pins: []const u32,
    keys: []const []const u8 = &.{},
    values: []const f64 = &.{},
    refs: []const u32 = &.{},
    ops: []const core.expr.Op = &.{},
    consts: []const f64 = &.{},
    /// Its row of the design's models, `none` for none.
    model: u32 = none,
};

/// One `.model` row of a hand-written design: its device, name and writes.
const Mdl = struct {
    device: B.Device,
    name: []const u8,
    keys: []const []const u8,
    values: []const f64,
};

/// A pin left out (`design.NodeId.none`); an instance on no model.
const none: u32 = std.math.maxInt(u32);

/// Tape rows: node `n`, or `n` less `m`; constant `k` of the instance; the
/// current through device `id`; a code with no operand.
const T = struct {
    fn v(n: u32) core.expr.Op {
        return .{ .code = .v, .a = n, .b = core.expr.none };
    }

    fn vd(n: u32, m: u32) core.expr.Op {
        return .{ .code = .v, .a = n, .b = m };
    }

    fn num(k: u32) core.expr.Op {
        return .{ .code = .num, .a = k };
    }

    fn i(id: u32) core.expr.Op {
        return .{ .code = .i, .a = id };
    }

    fn op(code: core.expr.Code) core.expr.Op {
        return .{ .code = code };
    }
};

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

/// The design of `nodes`, `models` and `insts`, one batch per device in
/// the order the devices first appear, the models' writes after the
/// instances'; `pool` holds its names, `a` its tables.
fn designOf(a: std.mem.Allocator, pool: *core.InternPool, nodes: []const []const u8, owners: []const u32, models: []const Mdl, insts: []const Inst) !core.Design {
    const node_names = try a.alloc(core.Name, nodes.len);
    for (nodes, node_names) |n, *out| out.* = try pool.intern(a, n);
    var batches: std.ArrayList(design.Batch) = .empty;
    var param: std.ArrayList(design.ParamId) = .empty;
    var value: std.ArrayList(f64) = .empty;
    var tapes: std.ArrayList(design.Tape) = .empty;
    var ops: std.ArrayList(core.expr.Op) = .empty;
    var consts: std.ArrayList(f64) = .empty;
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
        var refs: std.ArrayList(design.DeviceId) = .empty;
        var model: std.ArrayList(design.ModelId) = .empty;
        for (insts) |inst| if (inst.device == first_inst.device) {
            try model.append(a, @fromBackingInt(inst.model));
            assert(inst.refs.len == first_inst.refs.len);
            if (inst.ops.len > 0) try tapeOf(a, inst, .{ .batch = @intCast(batches.items.len), .instance = @intCast(names.items.len), .param = .none, .ops = .{ .start = @intCast(ops.items.len), .len = @intCast(inst.ops.len) } }, &tapes, &ops, &consts);
            for (inst.refs) |r| try refs.append(a, @fromBackingInt(r));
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
            .model = model.items,
            .pins = pins.items,
            .first = first.items,
            .refs_per = @intCast(first_inst.refs.len),
            .refs = refs.items,
        });
    }
    const rows = try a.alloc(design.Model, models.len);
    for (models, rows) |m, *row| {
        row.* = .{ .name = try pool.intern(a, m.name), .device = B.deviceType(m.device), .writes = .{ .start = @intCast(param.items.len), .len = @intCast(m.keys.len) } };
        for (m.keys, m.values) |k, v| {
            try param.append(a, B.get(m.device).resolve(k).?);
            try value.append(a, v);
        }
    }
    return .{ .node_names = node_names, .node_owner = owners, .models = rows, .batches = batches.items, .param = param.items, .value = value.items, .tapes = tapes.items, .ops = ops.items, .consts = consts.items };
}

/// Appends `inst`'s tape as `row`: its rows, each `num` moved past the
/// constants already held, and its constants.
fn tapeOf(a: std.mem.Allocator, inst: Inst, row: design.Tape, tapes: *std.ArrayList(design.Tape), ops: *std.ArrayList(core.expr.Op), consts: *std.ArrayList(f64)) !void {
    assert(row.ops.start == ops.items.len and row.ops.len == inst.ops.len);
    const base: u32 = @intCast(consts.items.len);
    try tapes.append(a, row);
    for (inst.ops) |op| {
        assert(op.code != .num or op.a < inst.consts.len);
        try ops.append(a, if (op.code == .num) .{ .code = .num, .a = base + op.a, .b = op.b } else op);
    }
    try consts.appendSlice(a, inst.consts);
}

/// A voltage source `name` from node `n` to ground at `dc` volts, as the
/// legacy pass writes a DC-only card. Comptime, so its pins outlive the
/// call.
fn vdc(comptime name: []const u8, comptime n: u32, comptime dc: f64) Inst {
    return .{ .device = .vsource, .name = name, .pins = &.{ n, 0 }, .keys = &.{ "dc", "pulse_td" }, .values = &.{ dc, 1e30 } };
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
    return agreeModels(legacy, nodes, owners, &.{}, insts);
}

/// `agree` over a design with the model rows `models`.
fn agreeModels(legacy: []const u8, nodes: []const []const u8, owners: []const u32, models: []const Mdl, insts: []const Inst) !void {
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
    const d = try designOf(a, &pool, nodes, owners, models, insts);
    const node_rows = try a.alloc(u32, nodes.len);
    const places = try a.alloc(u32, d.deviceCount());
    var refusal: device.Refusal = .{};
    var new = try device.build(gpa, a, &lib, &d, &pool, .{}, node_rows, places, &refusal);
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

test "the four behavioural devices bind as the legacy path binds them" {
    // Catalog order bsource, bsource_d, bsource_di, bsource_i; nodes first
    // met in bucket order (v, then b, then r).
    try agree(
        \\Four behavioural sources
        \\V1 a 0 DC 1
        \\V2 b 0 DC 2
        \\B1 c 0 V={v(a)*2}
        \\B2 d 0 V={ddt(v(a))*0.5}
        \\B3 0 d I={ddt(v(b))*0.25}
        \\B4 e 0 I={v(a,b)*0.5}
        \\R1 c 0 1k
        \\R2 e 0 1k
        \\.op
        \\.end
    , &.{ "0", "a", "b", "c", "d", "e" }, &.{ 0, 0, 0, 0, 0, 0 }, &.{
        vdc("v1", 1, 1),
        vdc("v2", 2, 2),
        .{ .device = .bsource, .name = "b1", .pins = &.{ 3, 0 }, .ops = &.{ T.v(1), T.num(0), T.op(.mul) }, .consts = &.{2} },
        .{ .device = .bsource_d, .name = "b2", .pins = &.{ 4, 0 }, .ops = &.{ T.v(1), T.op(.ddt), T.num(0), T.op(.mul) }, .consts = &.{sp(5, 1e-1)} },
        .{ .device = .bsource_di, .name = "b3", .pins = &.{ 0, 4 }, .ops = &.{ T.v(2), T.op(.ddt), T.num(0), T.op(.mul) }, .consts = &.{sp(25, 1e-2)} },
        .{ .device = .bsource_i, .name = "b4", .pins = &.{ 5, 0 }, .ops = &.{ T.vd(1, 2), T.num(0), T.op(.mul) }, .consts = &.{sp(5, 1e-1)} },
        .{ .device = .resistor, .name = "r1", .pins = &.{ 3, 0 }, .keys = &.{"r"}, .values = &.{sp(1, 1e3)} },
        .{ .device = .resistor, .name = "r2", .pins = &.{ 5, 0 }, .keys = &.{"r"}, .values = &.{sp(1, 1e3)} },
    });
}

test "a nine-control sum and a sixteen-pair table bind their pieces as the legacy path binds them" {
    // B1 cuts one piece (nine controls); E1's TABLE splits at k = 7 and
    // cuts its left half (39 constants): pieces before their instance.
    var ops: [35]core.expr.Op = undefined;
    var consts: [33]f64 = undefined;
    ops[0] = T.v(1);
    ops[1] = T.num(0);
    consts[0] = 0.1;
    for (0..16) |k| {
        ops[2 + 2 * k] = T.num(@intCast(1 + 2 * k));
        ops[3 + 2 * k] = T.num(@intCast(2 + 2 * k));
        consts[1 + 2 * k] = @floatFromInt(k);
        consts[2 + 2 * k] = @floatFromInt(k);
    }
    ops[34] = .{ .code = .table, .b = 34 };
    try agree(
        \\Pieces
        \\V1 n1 0 DC 1
        \\V2 n2 0 DC 2
        \\V3 n3 0 DC 3
        \\V4 n4 0 DC 4
        \\V5 n5 0 DC 5
        \\V6 n6 0 DC 6
        \\V7 n7 0 DC 7
        \\V8 n8 0 DC 8
        \\V9 n9 0 DC 9
        \\B1 o 0 V={v(n1)+v(n2)+v(n3)+v(n4)+v(n5)+v(n6)+v(n7)+v(n8)+v(n9)}
        \\E1 t 0 TABLE {v(n1)} = (0,0) (1,1) (2,2) (3,3) (4,4) (5,5) (6,6) (7,7) (8,8) (9,9) (10,10) (11,11) (12,12) (13,13) (14,14) (15,15)
        \\R1 o 0 1k
        \\R2 t 0 1k
        \\.op
        \\.end
    , &.{ "0", "n1", "n2", "n3", "n4", "n5", "n6", "n7", "n8", "n9", "o", "t" }, &@as([12]u32, @splat(0)), &.{
        vdc("v1", 1, 1),                                                                            vdc("v2", 2, 2),                                                                                        vdc("v3", 3, 3),                                                                                        vdc("v4", 4, 4), vdc("v5", 5, 5),
        vdc("v6", 6, 6),                                                                            vdc("v7", 7, 7),                                                                                        vdc("v8", 8, 8),                                                                                        vdc("v9", 9, 9), .{ .device = .bsource, .name = "b1", .pins = &.{ 10, 0 }, .ops = &.{ T.v(1), T.v(2), T.op(.add), T.v(3), T.op(.add), T.v(4), T.op(.add), T.v(5), T.op(.add), T.v(6), T.op(.add), T.v(7), T.op(.add), T.v(8), T.op(.add), T.v(9), T.op(.add) } },
        .{ .device = .bsource, .name = "e1", .pins = &.{ 11, 0 }, .ops = &ops, .consts = &consts }, .{ .device = .resistor, .name = "r1", .pins = &.{ 10, 0 }, .keys = &.{"r"}, .values = &.{sp(1, 1e3)} }, .{ .device = .resistor, .name = "r2", .pins = &.{ 11, 0 }, .keys = &.{"r"}, .values = &.{sp(1, 1e3)} },
    });
}

test "a tape reading i() binds after the sources it reads, as the legacy path binds it" {
    // DeviceIds by batch: Vs 0; R1..R4 1-4; H1 5; B1, B2 6, 7. B1 reads
    // H1's and Vs's branch rows (flow(p,n)), so it stages in the late
    // pass, after B2; nodes first met v, h, b: a, o2, o, p.
    try agree(
        \\Late current
        \\Vs a 0 DC 1
        \\R1 a 0 1k
        \\H1 o2 0 Vs 500
        \\B1 o 0 V={i(H1)*2+i(Vs)}
        \\B2 p 0 V={v(a)*2}
        \\R2 o 0 1k
        \\R3 p 0 1k
        \\R4 o2 0 1k
        \\.op
        \\.end
    , &.{ "0", "a", "o2", "o", "p" }, &.{ 0, 0, 0, 0, 0 }, &.{
        .{ .device = .vsource, .name = "vs", .pins = &.{ 1, 0 }, .keys = &.{ "dc", "pulse_td" }, .values = &.{ 1, 1e30 } },
        .{ .device = .resistor, .name = "r1", .pins = &.{ 1, 0 }, .keys = &.{"r"}, .values = &.{sp(1, 1e3)} },
        .{ .device = .ccvs, .name = "h1", .pins = &.{ 2, 0 }, .keys = &.{"gain"}, .values = &.{500}, .refs = &.{0} },
        .{ .device = .bsource, .name = "b1", .pins = &.{ 3, 0 }, .ops = &.{ T.i(5), T.num(0), T.op(.mul), T.i(0), T.op(.add) }, .consts = &.{2} },
        .{ .device = .bsource, .name = "b2", .pins = &.{ 4, 0 }, .ops = &.{ T.v(1), T.num(0), T.op(.mul) }, .consts = &.{2} },
        .{ .device = .resistor, .name = "r2", .pins = &.{ 3, 0 }, .keys = &.{"r"}, .values = &.{sp(1, 1e3)} },
        .{ .device = .resistor, .name = "r3", .pins = &.{ 4, 0 }, .keys = &.{"r"}, .values = &.{sp(1, 1e3)} },
        .{ .device = .resistor, .name = "r4", .pins = &.{ 2, 0 }, .keys = &.{"r"}, .values = &.{sp(1, 1e3)} },
    });
}

test "the docs example bjt_bias at its operating point binds as the legacy path binds it" {
    // One model row, `type` +1 (npn) then its keys; Q1 on three pins, its
    // substrate left out (ground). Nodes first met v, then q.
    try agreeModels(
        \\BJT bias point
        \\VCC vcc 0 5
        \\VB b 0 DC 0.7
        \\Q1 c b 0 qnpn
        \\RC vcc c 1k
        \\.model qnpn NPN(IS=1e-15 BF=150 VAF=80)
        \\.op
        \\.end
    , &.{ "0", "vcc", "b", "c" }, &.{ 0, 0, 0, 0 }, &.{
        .{ .device = .gummel_poon, .name = "qnpn", .keys = &.{ "type", "is", "bf", "vaf" }, .values = &.{ 1, sp(1, 1e-15), 150, 80 } },
    }, &.{
        vdc("vcc", 1, 5),
        vdc("vb", 2, sp(7, 1e-1)),
        .{ .device = .gummel_poon, .name = "q1", .pins = &.{ 3, 2, 0, none }, .model = 0 },
        .{ .device = .resistor, .name = "rc", .pins = &.{ 1, 3 }, .keys = &.{"r"}, .values = &.{sp(1, 1e3)} },
    });
}

test "the docs example cmos_inverter at its operating point binds as the legacy path binds it" {
    // Two model rows of one family, `type` +1 (n) and -1 (p); nodes first
    // met v, then c, then m.
    const pulse = [_][]const u8{ "waveform", "pulse_v1", "pulse_v2", "pulse_td", "pulse_tr", "pulse_tf", "pulse_pw", "pulse_per", "dc" };
    try agreeModels(
        \\CMOS inverter
        \\.param vdd=1.8 wn=1u wp={2*wn}
        \\VDD vdd 0 {vdd}
        \\VIN in 0 DC 0 PULSE(0 {vdd} 1n 100p 100p 5n 10n)
        \\M1 out in 0 0 nch W={wn} L=180n
        \\M2 out in vdd vdd pch W={wp} L=180n
        \\CL out 0 10f
        \\.model nch NMOS(LEVEL=1 VTO=0.45 KP=200u LAMBDA=0.05 GAMMA=0.4 PHI=0.8)
        \\.model pch PMOS(LEVEL=1 VTO=-0.45 KP=80u LAMBDA=0.05 GAMMA=0.4 PHI=0.8)
        \\.op
        \\.end
    , &.{ "0", "vdd", "in", "out" }, &.{ 0, 0, 0, 0 }, &.{
        .{ .device = .mos1, .name = "nch", .keys = &.{ "type", "vto", "kp", "lambda", "gamma", "phi" }, .values = &.{ 1, sp(45, 1e-2), sp(200, 1e-6), sp(5, 1e-2), sp(4, 1e-1), sp(8, 1e-1) } },
        .{ .device = .mos1, .name = "pch", .keys = &.{ "type", "vto", "kp", "lambda", "gamma", "phi" }, .values = &.{ -1, -sp(45, 1e-2), sp(80, 1e-6), sp(5, 1e-2), sp(4, 1e-1), sp(8, 1e-1) } },
    }, &.{
        vdc("vdd", 1, sp(18, 1e-1)),
        .{ .device = .vsource, .name = "vin", .pins = &.{ 2, 0 }, .keys = &pulse, .values = &.{ 1, 0, sp(18, 1e-1), sp(1, 1e-9), sp(100, 1e-12), sp(100, 1e-12), sp(5, 1e-9), sp(10, 1e-9), 0 } },
        .{ .device = .capacitor, .name = "cl", .pins = &.{ 3, 0 }, .keys = &.{"c"}, .values = &.{sp(10, 1e-15)} },
        .{ .device = .mos1, .name = "m1", .pins = &.{ 3, 2, 0, 0 }, .keys = &.{ "w", "l" }, .values = &.{ sp(1, 1e-6), sp(180, 1e-9) }, .model = 0 },
        .{ .device = .mos1, .name = "m2", .pins = &.{ 3, 2, 1, 1 }, .keys = &.{ "w", "l" }, .values = &.{ 2 * sp(1, 1e-6), sp(180, 1e-9) }, .model = 1 },
    });
}

test "typeWrite agrees with polarityWrite on every catalog row" {
    // Oracle: the binder's `polarityWrite` (binder.zig:129), the
    // reference implementation, over each row and each lowercase word
    // of both pairs and one of neither.
    for (&B.descriptors) |*d| for ([_][]const u8{ "n", "p", "npn", "pnp", "x" }) |word| {
        const want = device.polarityWrite(d, word);
        const have = elab_models.typeWrite(d, word);
        try testing.expectEqual(want == null, have == null);
        if (want) |w| try testing.expectEqual(w.param, have.?.param);
        if (want) |w| try testing.expectEqual(w.value, have.?.value);
    };
}
