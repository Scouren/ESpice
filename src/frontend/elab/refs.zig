//! References between instances: a current-controlled source's `probe=`
//! and a mutual inductance's `inductors=`, each the name of another
//! instance, resolved after the expansion into that device's
//! `core.design.DeviceId` in `Batch.refs` (an id in an id column, never a
//! number write: spec A2, rule 3). In: an expansion with no error row and
//! the device table. Out: the design's batches with their references, and
//! one `core.Diag` row per problem. A name is looked up in the referring
//! instance's own subcircuit instance only, never at the top level from
//! inside one: the old reader joins it to the instance's path
//! (src/frontend/Netlist/reader_subst.zig:140-146). So is the name a
//! behavioural tape's `i()` reads (`tapes.zig`), into its `i` row: a
//! device with a branch (`probed`). Of the sources of a
//! pwl's tail, which share their statement's name, the last is the one
//! named: a sensor's 0 V branch then closes the whole chain
//! (`device.build`). Last, with every value of each instance known, a
//! laplace device's transfer is judged proper per instance.
//! Cites: docs/using/language.md "Primitives" (`probe=` a voltage source,
//! `inductors=[L1, L2]`); the old pass src/frontend/Circuit/net_passive.zig
//! `addBranchRef` and `addKinduc`, which this and `device.build` replace,
//! and net_filters.zig `addLaplace` (a proper transfer).
//!
//! Contents:
//! - `pub fn refsOf(primitive: []const u8) u8`
//! - `pub fn resolve(arena: Allocator, deck: *const Deck, x: *expand.Expanded, devices: anytype) Allocator.Error![]const core.Diag`

const std = @import("std");
const core = @import("core");
const rows = @import("../esp/rows.zig");
const expand = @import("expand.zig");
const template = @import("template.zig");
const filters = @import("filters.zig");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const Deck = rows.Deck;
const DeviceId = core.design.DeviceId;

/// The devices an `i()` of a behavioural tape may read: the ones with a
/// branch current, by model name (handoff/spec/E6b2-tapes.md 2.4).
const probed = [_][]const u8{ "vsource", "inductor", "vcvs", "ccvs", "vcvs_laplace", "vcvs_delay", "bsource", "bsource_d" };

/// The lookup's tables: each batch's first device id and its device's
/// model name (its primitive for a table row without one), each name's
/// device, the problems, and the bytes of the name being looked up.
const Resolver = struct {
    deck: *const Deck,
    base: []u32,
    kinds: [][]const u8,
    id: []DeviceId,
    diags: std.ArrayList(core.Diag) = .empty,
    buf: std.ArrayList(u8) = .empty,

    /// The device named `n` in the subcircuit instance whose path is
    /// `path` (empty at the top level, else ending in a dot) when its
    /// kind is one of `want`; else `.none`, with the problem reported at
    /// statement `stmt`.
    fn target(r: *Resolver, arena: Allocator, stmt: u32, path: []const u8, n: core.Name, want: []const []const u8) Allocator.Error!DeviceId {
        assert(path.len == 0 or path[path.len - 1] == '.');
        assert(want.len > 0);
        r.buf.clearRetainingCapacity();
        try r.buf.appendSlice(arena, path);
        try r.buf.appendSlice(arena, r.deck.names.str(n));
        const name = r.deck.names.find(r.buf.items) orelse {
            try r.report(arena, .undefined_name, stmt, @backingInt(n));
            return .none;
        };
        const dev = if (@backingInt(name) < r.id.len) r.id[@backingInt(name)] else .none;
        if (dev == .none) {
            try r.report(arena, .undefined_name, stmt, @backingInt(n));
            return .none;
        }
        // Bound: one pass per batch. The batch whose run holds the id.
        const b = for (r.base[1..], 0..) |end, k| {
            if (@backingInt(dev) < end) break k;
        } else unreachable; // every id is below the last batch's end
        for (want) |kind| if (std.mem.eql(u8, r.kinds[b], kind)) return dev;
        try r.report(arena, .wrong_kind, stmt, @backingInt(n));
        return .none;
    }

    /// Appends problem `code` at statement `stmt` with `arg`, unless it
    /// is the row appended last: another instance of one statement.
    fn report(r: *Resolver, arena: Allocator, code: core.diag.Code, stmt: u32, arg: u32) Allocator.Error!void {
        const row = template.diagAt(r.deck, code, stmt, arg);
        const last = r.diags.getLastOrNull();
        assert(core.diag.info(code).severity == .err);
        if (last != null and std.meta.eql(last.?, row)) return;
        try r.diags.append(arena, row);
        assert(r.diags.items.len >= 1);
    }
};

/// How many devices an instance of the primitive named `primitive`
/// names: a `cccs`'s and a `ccvs`'s sensed voltage source (1), a
/// `mutual`'s two inductors (2); 0 for any other.
pub fn refsOf(primitive: []const u8) u8 {
    const two = std.mem.eql(u8, primitive, "mutual");
    const one = std.mem.eql(u8, primitive, "cccs") or std.mem.eql(u8, primitive, "ccvs");
    assert(!(one and two));
    assert(primitive.len > 0 or !(one or two));
    return if (two) 2 else @intFromBool(one);
}

/// Fills `refs_per` and `refs` of every batch of `x.design` whose
/// device's primitive names other devices (`refsOf`); `devices` is the
/// table `x` was expanded over. Returns the problems, each once per
/// statement with the name as its argument: a name no instance of the
/// referring instance's subcircuit instance has is `undefined_name`; one
/// that is no voltage source (`probe=`) or no inductor (`inductors=`) is
/// `wrong_kind`; a `mutual` that names more than two inductors is
/// `arity` (argument 0). With a problem, `refs` is not to be read. Then,
/// per instance of a laplace device (`filters.filter_models` 0 and 1, by
/// the table's `name`), a transfer that is not proper (`filters.proper`
/// over its `num` and `den` writes, each element its model default when
/// not written: `den[0]` 1, the rest 0) is `out_of_range` (argument 0).
/// Asserts that `x` has no error row.
pub fn resolve(arena: Allocator, deck: *const Deck, x: *expand.Expanded, devices: anytype) Allocator.Error![]const core.Diag {
    const d = &x.design;
    assert(!core.diag.hasError(x.diags));
    assert(x.stmts.len == d.batches.len);
    var r: Resolver = .{ .deck = deck, .base = try arena.alloc(u32, d.batches.len + 1), .kinds = try arena.alloc([]const u8, d.batches.len), .id = try arena.alloc(DeviceId, deck.names.offs.items.len) };
    r.base[0] = 0;
    for (d.batches, r.kinds, 0..) |b, *kind, k| {
        r.base[k + 1] = r.base[k] + b.count();
        kind.* = kindOf(&devices[@backingInt(b.device)]);
    }
    @memset(r.id, .none);
    // Bound: one pass per device; a later one of a name wins.
    for (d.batches, r.base[0..d.batches.len]) |b, first| {
        for (b.names, 0..) |n, k| r.id[@backingInt(n)] = @fromBackingInt(first + @as(u32, @intCast(k)));
    }
    const batches = try arena.dupe(core.design.Batch, d.batches);
    for (batches, x.stmts) |*b, stmts| {
        const per = refsOf(devices[@backingInt(b.device)].primitive);
        if (per == 0) continue;
        const out = try arena.alloc(DeviceId, @as(usize, b.count()) * per);
        @memset(out, .none);
        // Bound: one pass per instance of the batch.
        for (0..b.count()) |k| {
            const stmt = stmts[k];
            const i = deck.stmts.items(.row)[stmt];
            const path = pathOf(deck, b.names[k], stmt);
            switch (deck.instances.items(.prim)[i]) {
                inline .cccs, .ccvs => |p| out[k] = try r.target(arena, stmt, path, deck.settings(p, i).probe.n, &.{"vsource"}),
                .mutual => {
                    const list = deck.settings(.mutual, i).inductors;
                    if (list.len != 2) {
                        try r.report(arena, .arity, stmt, 0);
                        continue;
                    }
                    for (out[2 * k ..][0..2], 0..) |*o, j| o.* = try r.target(arena, stmt, path, deck.item(@TypeOf(list), list, @intCast(j)).n, &.{"inductor"});
                },
                else => unreachable, // `refsOf` names no other primitive's device
            }
        }
        b.refs_per = per;
        b.refs = out;
    }
    d.batches = batches;
    // Each `i` row of a tape: the device its name is in the instance's own subcircuit instance.
    const ops = try arena.dupe(core.expr.Op, d.ops);
    for (d.tapes) |t| {
        const stmt = x.stmts[t.batch][t.instance];
        const path = pathOf(deck, d.batches[t.batch].names[t.instance], stmt);
        for (ops[t.ops.start..][0..t.ops.len]) |*op| {
            if (op.code == .i) op.a = @backingInt(try r.target(arena, stmt, path, @fromBackingInt(op.a), &probed));
        }
    }
    d.ops = ops;
    for (d.batches, x.stmts) |b, stmts| {
        const dev = &devices[@backingInt(b.device)];
        if (!isLaplace(dev)) continue;
        const sides = [2]core.design.ParamId{ dev.resolve("num").?, dev.resolve("den").? };
        // Bound: one pass per instance, then per write of it.
        for (0..b.count()) |k| {
            var c: [2][filters.laplace_cap]f64 = .{ @splat(0), @splat(0) };
            c[1][0] = 1;
            for (d.param[b.first[k]..b.first[k + 1]], d.value[b.first[k]..b.first[k + 1]]) |p, v| {
                for (sides, &c) |first, *side| {
                    const at = @backingInt(p) -% @backingInt(first);
                    if (at < filters.laplace_cap) side[at] = v;
                }
            }
            if (!filters.proper(&c[0], &c[1])) try r.report(arena, .out_of_range, stmts[k], 0);
        }
    }
    return r.diags.items;
}

// ---- private ----

/// The path of the instance named `flat` in the design, of statement
/// `stmt`: its flattened name less the name the statement gives it.
fn pathOf(deck: *const Deck, flat: core.Name, stmt: u32) []const u8 {
    const text = deck.names.str(flat);
    const own = deck.names.str(deck.instances.items(.name)[deck.stmts.items(.row)[stmt]]);
    assert(deck.stmts.items(.kind)[stmt] == .instance);
    assert(std.mem.endsWith(u8, text, own));
    return text[0 .. text.len - own.len];
}

/// The kind `target` compares: device table row `dev`'s model name, or
/// its primitive when the row has none (a test's table).
fn kindOf(dev: anytype) []const u8 {
    if (comptime @hasField(@TypeOf(dev.*), "name")) {
        if (dev.name.len > 0) return dev.name;
    }
    assert(dev.primitive.len > 0);
    return dev.primitive;
}

/// Whether device table row `dev` is a laplace device: a row that has a
/// model name, `vcvs_laplace` or `vccs_laplace`.
fn isLaplace(dev: anytype) bool {
    if (comptime !@hasField(@TypeOf(dev.*), "name")) return false;
    assert(filters.filter_models.len == 8);
    return std.mem.eql(u8, dev.name, filters.filter_models[0]) or std.mem.eql(u8, dev.name, filters.filter_models[1]);
}
