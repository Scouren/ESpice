//! Tests of `build`: a `core.Design` written by hand, bound and frozen on
//! the built-in models. Oracles: the MNA stamps of a divider derived by
//! hand (a resistor's conductance stamp, a voltage source's branch row),
//! the legacy card pass's numbering (net_builder.zig `build`: V cards
//! first, a row where a pin first meets a net), `computeBbd`'s partition
//! worked by hand, the resistor's own derive rule (models/resistor.va:
//! `tc1r` is copied to `tc1` when given), the binder's refusal table
//! (spec D 1.4 rule 7) with spec D 2.2 item 2 (c)'s codes, the host
//! fields by hand (rule 6.4), the order of a behavioural instance's pieces
//! by hand (spec E6b-2 2.3: pieces before their instance), and
//! `std.testing.checkAllAllocationFailures`.

const std = @import("std");
const testing = std.testing;
const core = @import("core");
const build_design = @import("../build.zig");
const catalog = @import("../catalog.zig");
const Circuit = @import("../Circuit.zig");
const Library = @import("../Library.zig");
const design = core.design;
const B = catalog.Builtins;

/// A design over `nodes` (row 0 is ground) with the given batches, its
/// names interned into `pool`.
const Fixture = struct {
    pool: core.InternPool = .{},
    node_names: [16]core.Name = undefined,

    fn names(f: *Fixture, gpa: std.mem.Allocator, nodes: []const []const u8) ![]const core.Name {
        for (nodes, f.node_names[0..nodes.len]) |n, *out| out.* = try f.pool.intern(gpa, n);
        return f.node_names[0..nodes.len];
    }
};

/// The model column of a batch of at most 8 instances: no model rows.
const no_models: [8]design.ModelId = @splat(.none);

// ---- private ----

/// One batch of `device`: instance k is `names[k]`, in subcircuit instance
/// `owners[k]`, on its pins of `pins`, with the writes `first[k] ..
/// first[k + 1]`.
fn batchOf(device: B.Device, names: []const core.Name, owners: []const u32, pins: []const design.NodeId, first: []const u32) design.Batch {
    return .{
        .device = B.deviceType(device),
        .pins_per = B.get(device).pins_shown,
        .names = names,
        .owners = owners,
        .model = no_models[0..names.len],
        .pins = pins,
        .first = first,
    };
}

fn node(i: u32) design.NodeId {
    return @fromBackingInt(i);
}

/// Parameter `name` of instance `i` of frozen batch `k`, read through the
/// batch's parameter layout.
fn param(c: *const Circuit, k: usize, name: []const u8, i: u32) !f64 {
    const b = c.batches[k];
    const l = try b.hooks.param_layout.?(b.ctx).unwrap();
    for (l.fields, 0..) |f, fi| {
        if (std.mem.eql(u8, f.name, name)) return l.ptr(@intCast(fi * l.count + i)).*;
    }
    return error.NoSuchField;
}

/// Frozen instance `i`'s rows in batch `k`; a ground pin holds row `n`
/// (layout.zig `buildTapes`: "Ground rows go to row `pv.n`").
fn rows(c: *const Circuit, k: usize, i: usize) []const u32 {
    const b = c.batches[k];
    return b.hooks.scatter_tapes(b.ctx).rows[i * b.n_u ..][0..b.n_u];
}

/// `B1 (o1 0) bsource v=v(n1)+...+v(n9)` (left-assoc, 9 controls: one
/// piece) and `B2 (o2 0) bsource v=v(n1)` over nodes `0 o1 o2 n1..n9`, or
/// with B2's tape `mod(v(n1), v(n2))` when `refused`.
fn tapes(gpa: std.mem.Allocator, lib: *const Library, pool: *const core.InternPool, nodes: []const core.Name, refused: bool, places: []u32, refusal: *build_design.Refusal) !Circuit {
    var ops: [20]core.expr.Op = undefined;
    ops[0] = .{ .code = .v, .a = 3, .b = core.expr.none };
    for (1..9) |k| {
        ops[2 * k - 1] = .{ .code = .v, .a = @intCast(3 + k), .b = core.expr.none };
        ops[2 * k] = .{ .code = .add };
    }
    ops[17] = .{ .code = .v, .a = 3, .b = core.expr.none };
    ops[18] = .{ .code = .v, .a = 4, .b = core.expr.none };
    ops[19] = .{ .code = .mod };
    const batches = [_]design.Batch{batchOf(.bsource, nodes[0..2], &.{ 0, 0 }, &.{ node(1), .ground, node(2), .ground }, &.{ 0, 0, 0 })};
    const owners: [12]u32 = @splat(0);
    const d: core.Design = .{
        .node_names = nodes,
        .node_owner = &owners,
        .batches = &batches,
        .tapes = &.{ .{ .batch = 0, .instance = 0, .param = .none, .ops = .{ .start = 0, .len = 17 } }, .{ .batch = 0, .instance = 1, .param = .none, .ops = if (refused) .{ .start = 17, .len = 3 } else .{ .start = 17, .len = 1 } } },
        .ops = &ops,
    };
    var node_rows: [12]u32 = undefined;
    return build_design.build(gpa, gpa, lib, &d, pool, .{}, &node_rows, places, refusal);
}

/// The divider `V1 (in 0) vsource dc=10; R1 (in out) resistor r=1k;
/// R2 (out 0) resistor r=3k`, its batches in device-table order (resistor
/// before vsource). `gpa` owns the circuit, `scratch` the rest.
fn divider(gpa: std.mem.Allocator, scratch: std.mem.Allocator, lib: *const Library, pool: *const core.InternPool, nodes: []const core.Name, node_rows: []u32) !Circuit {
    const r = comptime B.param(.resistor, "r");
    const dc = comptime B.param(.vsource, "dc");
    const batches = [_]design.Batch{
        batchOf(.resistor, &.{ nodes[0], nodes[0] }, &.{ 0, 0 }, &.{ node(1), node(2), node(2), .ground }, &.{ 0, 1, 2 }),
        batchOf(.vsource, &.{nodes[0]}, &.{0}, &.{ node(1), .ground }, &.{ 2, 3 }),
    };
    const d: core.Design = .{ .node_names = nodes, .node_owner = &.{ 0, 0, 0 }, .batches = &batches, .param = &.{ r, r, dc }, .value = &.{ 1000, 3000, 10 } };
    var refusal: build_design.Refusal = .{};
    var places: [3]u32 = undefined;
    return build_design.build(gpa, scratch, lib, &d, pool, .{}, node_rows, &places, &refusal);
}

/// Model parameter `id` of `device` as instance `i` of frozen batch `k`
/// reads it: its model row's bytes.
fn modelParam(c: *const Circuit, k: usize, device: B.Device, id: design.ParamId, i: u32) !f64 {
    const l = try c.batches[k].hooks.param_layout.?(c.batches[k].ctx).unwrap();
    const row = l.models + @as(usize, l.model_of[i]) * l.model_stride;
    const at: *const f64 = @ptrCast(@alignCast(row + B.get(device).table.at(id).offset));
    return at.*;
}

/// Three diodes `a 0` on models `[0, 1, 0]`, `is` 1e-14 and 2e-14, no
/// writes of their own; or one diode on model 0 with `level=1e300` when
/// `refused`.
fn diodes(gpa: std.mem.Allocator, scratch: std.mem.Allocator, lib: *const Library, pool: *const core.InternPool, nodes: []const core.Name, refused: bool, node_rows: []u32, refusal: *build_design.Refusal) !Circuit {
    const is = comptime B.param(.diode, "is");
    const n: usize = if (refused) 1 else 3;
    const pins = [3 * 2]design.NodeId{ node(1), .ground, node(1), .ground, node(1), .ground };
    const dd = B.get(.diode);
    const pins_per = dd.pins_shown;
    var batch = batchOf(.diode, nodes[1..][0..n], (&[_]u32{ 0, 0, 0 })[0..n], pins[0 .. n * pins_per], (&[_]u32{ 0, 0, 0, 0 })[0 .. n + 1]);
    batch.model = (&[_]design.ModelId{ @fromBackingInt(0), @fromBackingInt(1), @fromBackingInt(0) })[0..n];
    const batches = [_]design.Batch{batch};
    const models = [_]design.Model{
        .{ .name = nodes[1], .device = B.deviceType(.diode), .writes = .{ .start = 0, .len = 1 } },
        .{ .name = nodes[2], .device = B.deviceType(.diode), .writes = .{ .start = 1, .len = 1 } },
    };
    const d: core.Design = .{ .node_names = nodes[0..2], .node_owner = &.{ 0, 0 }, .models = if (refused) models[0..1] else &models, .batches = &batches, .param = if (refused) &.{ comptime B.param(.diode, "level"), is } else &.{ is, is }, .value = if (refused) &.{ 1e300, 2e-14 } else &.{ 1e-14, 2e-14 } };
    var places: [3]u32 = undefined;
    return build_design.build(gpa, scratch, lib, &d, pool, .{}, node_rows, places[0..n], refusal);
}

/// L1 (a 0) on model 0 (`l=1e-6 tc1=0.01`), L2 (b 0) `l=4e-6`, K1 `k=0.5`
/// over them; with `on_instance`, L1 writes `l` and `tc1` itself and has
/// no model.
fn coupled(gpa: std.mem.Allocator, lib: *const Library, pool: *const core.InternPool, nodes: []const core.Name, on_instance: bool) !Circuit {
    const l = comptime B.param(.inductor, "l");
    const tc1 = comptime B.param(.inductor, "tc1");
    const k = comptime B.param(.kinduc, "k");
    var inductors = batchOf(.inductor, nodes[1..3], &.{ 0, 0 }, &.{ node(1), .ground, node(2), .ground }, if (on_instance) &.{ 0, 2, 3 } else &.{ 0, 0, 1 });
    if (!on_instance) inductors.model = &.{ @fromBackingInt(0), .none };
    var mutual = batchOf(.kinduc, nodes[3..4], &.{0}, &.{}, if (on_instance) &.{ 3, 4 } else &.{ 1, 2 });
    mutual.refs_per = 2;
    mutual.refs = &.{ @fromBackingInt(0), @fromBackingInt(1) };
    const batches = [_]design.Batch{ inductors, mutual };
    const models = [_]design.Model{.{ .name = nodes[1], .device = B.deviceType(.inductor), .writes = .{ .start = 2, .len = 2 } }};
    const d: core.Design = if (on_instance)
        .{ .node_names = nodes[0..3], .node_owner = &.{ 0, 0, 0 }, .batches = &batches, .param = &.{ l, tc1, l, k }, .value = &.{ 1e-6, 0.01, 4e-6, 0.5 } }
    else
        .{ .node_names = nodes[0..3], .node_owner = &.{ 0, 0, 0 }, .models = &models, .batches = &batches, .param = &.{ l, k, l, tc1 }, .value = &.{ 4e-6, 0.5, 1e-6, 0.01 } };
    var node_rows: [3]u32 = undefined;
    var refusal: build_design.Refusal = .{};
    var places: [3]u32 = undefined;
    return build_design.build(gpa, gpa, lib, &d, pool, .{}, &node_rows, &places, &refusal);
}

test "a divider binds to the MNA stamps derived by hand, its rows numbered as the legacy pass numbers them" {
    // Oracle, by hand. The legacy pass stages V cards first, so V1 numbers
    // `in` 1 and its branch 2, then R1 numbers `out` 3. Pattern: every
    // diagonal; V1 (p=1, n=ground, branch 2): (1,2) and (2,1); R1 (1,3):
    // (1,1) (1,3) (3,1) (3,3); R2 (3, ground): (3,3). Column by column,
    // rows ascending: {0} {1 2 3} {1 2} {1 3}.
    const gpa = testing.allocator;
    var lib = try Library.init(gpa);
    defer lib.deinit();
    var f: Fixture = .{};
    defer f.pool.deinit(gpa);
    const nodes = try f.names(gpa, &.{ "0", "in", "out" });
    var node_rows: [3]u32 = undefined;
    var c = try divider(gpa, gpa, &lib, &f.pool, nodes, &node_rows);
    defer c.deinit();
    try testing.expectEqual(@as(u32, 4), c.n);
    try testing.expectEqual(@as(u32, 8), c.nnz);
    try testing.expectEqualSlices(u32, &.{ 0, 1, 4, 6, 8 }, c.col_ptr);
    try testing.expectEqualSlices(u32, &.{ 0, 1, 2, 3, 1, 2, 1, 3 }, c.row_idx);
    try testing.expectEqualSlices(u32, &.{ 0, 1, 5, 7 }, c.diag_slots);
    try testing.expectEqualSlices(bool, &.{ false, false, true, false }, c.current_row);
    try testing.expectEqualSlices(u32, &.{ 0, 1, 3 }, &node_rows);
    for ([_][]const u8{ "0", "in", "", "out" }, 0..) |name, i| try testing.expectEqualStrings(name, c.nodeName(@intCast(i)));
    try testing.expect(c.bbd == null);
    try testing.expectEqualSlices(core.DeviceType, &.{ B.deviceType(.vsource), B.deviceType(.resistor) }, c.batch_types);
    try testing.expectEqualSlices(u32, &.{ 1, c.n, 2 }, rows(&c, 0, 0));
    try testing.expectEqualSlices(u32, &.{ 1, 3 }, rows(&c, 1, 0));
    try testing.expectEqualSlices(u32, &.{ 3, c.n }, rows(&c, 1, 1));
    try testing.expectEqual(@as(f64, 10), try param(&c, 0, "dc", 0));
    try testing.expectEqual(@as(f64, 1000), try param(&c, 1, "r", 0));
    try testing.expectEqual(@as(f64, 3000), try param(&c, 1, "r", 1));
}

test "a parameter the design writes is given to the model's derive" {
    // Oracle: models/resistor.va, `aliasparam tc1r = tc1`: derive copies
    // `tc1r` into `tc1` only when `tc1r` is given (bit 3 of `given__`).
    // Without the vtable's `mark_given`, `tc1` would stay 0.
    const gpa = testing.allocator;
    var lib = try Library.init(gpa);
    defer lib.deinit();
    var f: Fixture = .{};
    defer f.pool.deinit(gpa);
    const nodes = try f.names(gpa, &.{ "0", "a", "r1" });
    const batches = [_]design.Batch{batchOf(.resistor, nodes[2..3], &.{0}, &.{ node(1), .ground }, &.{ 0, 2 })};
    const d: core.Design = .{ .node_names = nodes[0..2], .node_owner = &.{ 0, 0 }, .batches = &batches, .param = &.{ comptime B.param(.resistor, "r"), comptime B.param(.resistor, "tc1r") }, .value = &.{ 50, 2e-3 } };
    var node_rows: [2]u32 = undefined;
    var refusal: build_design.Refusal = .{};
    var places: [3]u32 = undefined;
    var c = try build_design.build(gpa, gpa, &lib, &d, &f.pool, .{}, &node_rows, places[0..d.deviceCount()], &refusal);
    defer c.deinit();
    try testing.expectEqual(@as(f64, 2e-3), try param(&c, 0, "tc1", 0));
    try testing.expectEqual(@as(f64, 50), try param(&c, 0, "r", 0));
}

test "a value that is no number, an ordinal no parameter has, a value the field cannot hold and a pin left out are refused where they stand" {
    // Oracle: spec D 1.4 rule 7 and rule 6.1, with spec D 2.2 item 2 (c)'s
    // codes, by hand: the refused write's `Design.param` row is its
    // instance's `first` plus its index. `noisy` is an integer, which 1e300
    // does not fit; the resistor has no host key, so the ordinal one past
    // its last field names nothing.
    const gpa = testing.allocator;
    var lib = try Library.init(gpa);
    defer lib.deinit();
    var f: Fixture = .{};
    defer f.pool.deinit(gpa);
    const nodes = try f.names(gpa, &.{ "0", "a", "b" });
    const r = comptime B.param(.resistor, "r");
    const past: design.ParamId = @fromBackingInt(@intCast(B.get(.resistor).table.params.len));
    const Case = struct { id: design.ParamId, value: f64, pin: design.NodeId, code: core.diag.Code, write: u32 };
    for ([_]Case{
        .{ .id = r, .value = std.math.nan(f64), .pin = .ground, .code = .not_a_number, .write = 2 },
        .{ .id = past, .value = 1, .pin = .ground, .code = .unknown_parameter, .write = 2 },
        .{ .id = comptime B.param(.resistor, "noisy"), .value = 1e300, .pin = .ground, .code = .out_of_range, .write = 2 },
        .{ .id = r, .value = 5, .pin = .none, .code = .port_count, .write = build_design.no_write },
    }) |case| {
        // Instance 1 (b, pin) carries the defect, after a good instance 0.
        const batches = [_]design.Batch{batchOf(.resistor, nodes[1..3], &.{ 0, 0 }, &.{ node(1), node(2), node(2), case.pin }, &.{ 0, 1, 3 })};
        const d: core.Design = .{ .node_names = nodes, .node_owner = &.{ 0, 0, 0 }, .batches = &batches, .param = &.{ r, r, case.id }, .value = &.{ 10, 20, case.value } };
        var node_rows: [3]u32 = undefined;
        var refusal: build_design.Refusal = .{};
        var places: [2]u32 = undefined;
        try testing.expectError(error.Refused, build_design.build(gpa, gpa, &lib, &d, &f.pool, .{}, &node_rows, &places, &refusal));
        try testing.expectEqual(build_design.Refusal{ .code = case.code, .batch = 0, .instance = 1, .write = case.write }, refusal);
        for (node_rows) |row| try testing.expectEqual(build_design.no_row, row);
    }
}

test "a node no pin connects has no row; two subcircuit instances order the rows into blocks" {
    // Oracle, `computeBbd` by hand. Staged x1.r (a x1.n), x2.r (a x2.n),
    // r0 (a 0): rows a 1, x1.n 2, x2.n 3. Tags: a by owners 1 and 2 (a
    // coupling row), x1.n by 1, x2.n by 2. Blocks in first-seen order: {2}
    // at 1, {3} at 2, then the coupling row 1 at 3: the permutation old to
    // new is 0 3 1 2, so x1.r stands on rows 3 1 and r0 on 3 0.
    const gpa = testing.allocator;
    var lib = try Library.init(gpa);
    defer lib.deinit();
    var f: Fixture = .{};
    defer f.pool.deinit(gpa);
    const nodes = try f.names(gpa, &.{ "0", "a", "x1.n", "x2.n", "lone" });
    const r = comptime B.param(.resistor, "r");
    const batches = [_]design.Batch{batchOf(.resistor, nodes[1..4], &.{ 1, 2, 0 }, &.{ node(1), node(2), node(1), node(3), node(1), .ground }, &.{ 0, 1, 2, 3 })};
    const d: core.Design = .{ .node_names = nodes, .node_owner = &.{ 0, 0, 1, 2, 0 }, .batches = &batches, .param = &.{ r, r, r }, .value = &.{ 1, 2, 3 } };
    var node_rows: [5]u32 = undefined;
    var refusal: build_design.Refusal = .{};
    var places: [3]u32 = undefined;
    var c = try build_design.build(gpa, gpa, &lib, &d, &f.pool, .{}, &node_rows, places[0..d.deviceCount()], &refusal);
    defer c.deinit();
    try testing.expectEqualSlices(u32, &.{ 0, 3, 1, 2, build_design.no_row }, &node_rows);
    for ([_][]const u8{ "0", "x1.n", "x2.n", "a" }, 0..) |name, i| try testing.expectEqualStrings(name, c.nodeName(@intCast(i)));
    const bbd = c.bbd.?;
    try testing.expectEqual(@as(usize, 2), bbd.blocks.len);
    try testing.expectEqual(@as(u32, 1), bbd.blocks[0].start);
    try testing.expectEqual(@as(u32, 2), bbd.blocks[1].start);
    try testing.expectEqual(@as(u32, 3), bbd.coupling_start);
    try testing.expectEqual(@as(u32, 1), bbd.coupling_size);
    try testing.expectEqualSlices(u32, &.{ 3, 1 }, rows(&c, 0, 0));
    try testing.expectEqualSlices(u32, &.{ 3, c.n }, rows(&c, 0, 2));
}

test "the host fields a model reads through $simparam are the caller's tolerances" {
    // Oracle: spec D 1.4 rule 6.4 by hand: the diode's Model declares
    // `reltol__` and `gmin__` (models/diode.va, $simparam), which take
    // `tol.reltol` and `tol.gmin`, four distinct values given here.
    const gpa = testing.allocator;
    var lib = try Library.init(gpa);
    defer lib.deinit();
    var f: Fixture = .{};
    defer f.pool.deinit(gpa);
    const nodes = try f.names(gpa, &.{ "0", "a" });
    const pins = [4]design.NodeId{ node(1), .ground, .ground, .ground };
    const dd = B.get(.diode);
    const batches = [_]design.Batch{batchOf(.diode, nodes[1..2], &.{0}, pins[0..dd.pins_shown], &.{ 0, 0 })};
    const d: core.Design = .{ .node_names = nodes, .node_owner = &.{ 0, 0 }, .batches = &batches };
    var node_rows: [2]u32 = undefined;
    var refusal: build_design.Refusal = .{};
    var places: [1]u32 = undefined;
    var c = try build_design.build(gpa, gpa, &lib, &d, &f.pool, .{ .reltol = 2e-3, .abstol = 3e-12, .vntol = 4e-6, .gmin = 5e-12 }, &node_rows, &places, &refusal);
    defer c.deinit();
    const l = try c.batches[0].hooks.param_layout.?(c.batches[0].ctx).unwrap();
    const row = l.models + @as(usize, l.model_of[0]) * l.model_stride;
    for ([_]design.ParamId{ dd.host.reltol, dd.host.gmin }, [_]f64{ 2e-3, 5e-12 }) |id, want| {
        const at: *const f64 = @ptrCast(@alignCast(row + dd.table.at(id).offset));
        try testing.expectEqual(want, at.*);
    }
}

test "an allocation failure while a design builds is OutOfMemory, with nothing leaked" {
    // Oracle: std.testing.checkAllAllocationFailures, over the divider and
    // over two tape instances, one with a piece.
    var lib = try Library.init(testing.allocator);
    defer lib.deinit();
    var f: Fixture = .{};
    defer f.pool.deinit(testing.allocator);
    const nodes = try f.names(testing.allocator, &.{ "0", "in", "out" });
    var g: Fixture = .{};
    defer g.pool.deinit(testing.allocator);
    const tape_nodes = try g.names(testing.allocator, &.{ "0", "o1", "o2", "n1", "n2", "n3", "n4", "n5", "n6", "n7", "n8", "n9" });
    const Run = struct {
        fn run(gpa: std.mem.Allocator, l: *const Library, pool: *const core.InternPool, names: []const core.Name) !void {
            var node_rows: [3]u32 = undefined;
            var c = try divider(gpa, gpa, l, pool, names, &node_rows);
            c.deinit();
        }
        fn runTapes(gpa: std.mem.Allocator, l: *const Library, pool: *const core.InternPool, names: []const core.Name) !void {
            var places: [2]u32 = undefined;
            var refusal: build_design.Refusal = .{};
            var c = try tapes(gpa, l, pool, names, false, &places, &refusal);
            c.deinit();
        }
    };
    try testing.checkAllAllocationFailures(core.testing.fixed_growth, Run.run, .{ &lib, &f.pool, nodes });
    try testing.checkAllAllocationFailures(core.testing.fixed_growth, Run.runTapes, .{ &lib, &g.pool, tape_nodes });
}

test "a behavioural instance's pieces stage before it: places count them" {
    // Oracle, spec E6b-2 2.3 by hand: B1's nine controls cut one piece,
    // which binds before B1, then B2: the bsource proto holds the piece at
    // 0, B1 at 1, B2 at 2, so `places` by device id is 1, 2. The piece's
    // output is a new row; one batch, three instances.
    const gpa = testing.allocator;
    var lib = try Library.init(gpa);
    defer lib.deinit();
    var f: Fixture = .{};
    defer f.pool.deinit(gpa);
    const nodes = try f.names(gpa, &.{ "0", "o1", "o2", "n1", "n2", "n3", "n4", "n5", "n6", "n7", "n8", "n9" });
    var places: [2]u32 = undefined;
    var refusal: build_design.Refusal = .{};
    var c = try tapes(gpa, &lib, &f.pool, nodes, false, &places, &refusal);
    defer c.deinit();
    try testing.expectEqualSlices(u32, &.{ 1, 2 }, &places);
    try testing.expectEqualSlices(core.DeviceType, &.{B.deviceType(.bsource)}, c.batch_types);
    try testing.expectEqual(@as(u32, 3), c.batches[0].count);
}

test "a tape no bsource runs is refused where it stands, with no write" {
    // Oracle: spec E6b-2 2.3 by hand: `mod` has no opcode (lead), so B2's
    // lowering fails `NotExpressible`, refused `not_expressible` at batch
    // 0 instance 1, no one write's.
    const gpa = testing.allocator;
    var lib = try Library.init(gpa);
    defer lib.deinit();
    var f: Fixture = .{};
    defer f.pool.deinit(gpa);
    const nodes = try f.names(gpa, &.{ "0", "o1", "o2", "n1", "n2", "n3", "n4", "n5", "n6", "n7", "n8", "n9" });
    var places: [2]u32 = undefined;
    var refusal: build_design.Refusal = .{};
    try testing.expectError(error.Refused, tapes(gpa, &lib, &f.pool, nodes, true, &places, &refusal));
    try testing.expectEqual(build_design.Refusal{ .code = .not_expressible, .batch = 0, .instance = 1, .write = build_design.no_write }, refusal);
}

test "build binds a model row under each instance and rebinds on a change" {
    // Oracle, by hand: instance k starts from its model row's blob, so
    // D0, D1, D2 on models 0, 1, 0 read `is` 1e-14, 2e-14, 1e-14.
    const gpa = testing.allocator;
    var lib = try Library.init(gpa);
    defer lib.deinit();
    var f: Fixture = .{};
    defer f.pool.deinit(gpa);
    const nodes = try f.names(gpa, &.{ "0", "a", "d2", "d3" });
    var node_rows: [2]u32 = undefined;
    var refusal: build_design.Refusal = .{};
    var c = try diodes(gpa, gpa, &lib, &f.pool, nodes, false, &node_rows, &refusal);
    defer c.deinit();
    const is = comptime B.param(.diode, "is");
    for ([_]f64{ 1e-14, 2e-14, 1e-14 }, 0..) |want, i| try testing.expectEqual(want, try modelParam(&c, 0, .diode, is, @intCast(i)));
}

test "a model value is refused at the model" {
    // Oracle: the binder's fit rule (catalog/params.zig `cast`): diode's
    // `level` is an integer (models/diode.va:83), which 1e300 does not
    // fit, so model 0's write 0 is out of range; the refusal names the
    // model row and counts the write from its first. (The Verilog-A
    // `from` ranges are not the binder's: `is=-1` binds.)
    const gpa = testing.allocator;
    var lib = try Library.init(gpa);
    defer lib.deinit();
    var f: Fixture = .{};
    defer f.pool.deinit(gpa);
    const nodes = try f.names(gpa, &.{ "0", "a", "d2" });
    var node_rows: [2]u32 = undefined;
    var refusal: build_design.Refusal = .{};
    try testing.expectError(error.Refused, diodes(gpa, gpa, &lib, &f.pool, nodes, true, &node_rows, &refusal));
    try testing.expectEqual(build_design.Refusal{ .code = .out_of_range, .model = 0, .write = 0 }, refusal);
    for (node_rows) |row| try testing.expectEqual(build_design.no_row, row);
}

test "a three-pin bjt binds with its substrate at ground" {
    // Oracle: the guide's port table (language.md "Instances"): a BJT's
    // `s` may be left out, and a pin left out is ground, which a frozen
    // instance holds as row `n`.
    const gpa = testing.allocator;
    var lib = try Library.init(gpa);
    defer lib.deinit();
    var f: Fixture = .{};
    defer f.pool.deinit(gpa);
    const nodes = try f.names(gpa, &.{ "0", "c", "b", "e" });
    const batches = [_]design.Batch{batchOf(.gummel_poon, nodes[1..2], &.{0}, &.{ node(1), node(2), node(3), .none }, &.{ 0, 0 })};
    const d: core.Design = .{ .node_names = nodes, .node_owner = &.{ 0, 0, 0, 0 }, .batches = &batches };
    var node_rows: [4]u32 = undefined;
    var refusal: build_design.Refusal = .{};
    var places: [1]u32 = undefined;
    var c = try build_design.build(gpa, gpa, &lib, &d, &f.pool, .{}, &node_rows, &places, &refusal);
    defer c.deinit();
    try testing.expectEqual(c.n, rows(&c, 0, 0)[3]);
    try testing.expectEqualSlices(u32, &.{ 1, 2, 3 }, rows(&c, 0, 0)[0..3]);
}

test "a mutual inductance reads its modelled inductor's l" {
    // Oracle: a metamorphic pair, L1's `l` and `tc1` on its model (A) or
    // on itself (B): K1's Instance and Model fields are equal; and by
    // hand, its coupling 0.5 sqrt(1e-6 4e-6) = 1e-6 and its `l1tc1` 0.01.
    const gpa = testing.allocator;
    var lib = try Library.init(gpa);
    defer lib.deinit();
    var f: Fixture = .{};
    defer f.pool.deinit(gpa);
    const nodes = try f.names(gpa, &.{ "0", "l1", "l2", "k1" });
    var a = try coupled(gpa, &lib, &f.pool, nodes, false);
    defer a.deinit();
    var b = try coupled(gpa, &lib, &f.pool, nodes, true);
    defer b.deinit();
    const at = std.mem.findScalar(core.DeviceType, a.batch_types, B.deviceType(.kinduc)).?;
    try testing.expectEqual(at, std.mem.findScalar(core.DeviceType, b.batch_types, B.deviceType(.kinduc)).?);
    const la = try a.batches[at].hooks.param_layout.?(a.batches[at].ctx).unwrap();
    const lb = try b.batches[at].hooks.param_layout.?(b.batches[at].ctx).unwrap();
    try testing.expectEqual(la.fields.len, lb.fields.len);
    for (la.fields, 0..) |_, fi| try testing.expectEqual(lb.ptr(@intCast(fi * lb.count)).*, la.ptr(@intCast(fi * la.count)).*);
    try testing.expectApproxEqRel(1e-6, try param(&a, at, "k", 0), 1e-15);
    try testing.expectEqual(0.01, try param(&a, at, "l1tc1", 0));
}

test "build frees its base blob when an allocation fails" {
    // Oracle: the leak check of `testing.allocator`, with
    // `std.testing.FailingAllocator` failing `scratch` at each index in
    // turn over the three diodes on two models; on each failure every
    // `node_rows` entry is `no_row`.
    var lib = try Library.init(testing.allocator);
    defer lib.deinit();
    var f: Fixture = .{};
    defer f.pool.deinit(testing.allocator);
    const nodes = try f.names(testing.allocator, &.{ "0", "a", "d2", "d3" });
    // Bound: the build allocates from `scratch` a finite number of times.
    for (0..1000) |index| {
        var failing: std.testing.FailingAllocator = .init(testing.allocator, .{ .fail_index = index });
        var node_rows: [2]u32 = undefined;
        var refusal: build_design.Refusal = .{};
        var c = diodes(testing.allocator, failing.allocator(), &lib, &f.pool, nodes, false, &node_rows, &refusal) catch |err| {
            try testing.expectEqual(error.OutOfMemory, err);
            for (node_rows) |row| try testing.expectEqual(build_design.no_row, row);
            continue;
        };
        c.deinit();
        try testing.expect(index > 0);
        break;
    } else return error.TestUnexpectedResult;
}
