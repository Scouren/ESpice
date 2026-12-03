//! Tests of `tapes.zig`: a behavioural source's expression or `table`
//! form compiled once per statement and written per instance into
//! `core.Design.tapes`, its device row, its holes, its controls and its
//! `i()` names, and the problems.
//! Oracles: docs/using/language.md "Behavioural sources", "Subcircuits"
//! and "Names", by hand, over the device table `testing.fakes` (resistor
//! row 0, vsource 4, rows 15 to 18 `bsource`, `bsource_d`, `bsource_di`,
//! `bsource_i`; `bsource` has no `tc2`); handoff/spec/E6b2-tapes.md 2.4.

const std = @import("std");
const testing = std.testing;
const core = @import("core");
const read = @import("../esp/testing.zig").read;
const elab = @import("root.zig");
const fakes = @import("testing.zig").fakes;
const Code = core.expr.Code;

// ---- private ----

/// The codes of tape `t` of `e`'s design.
fn codesOf(a: std.mem.Allocator, e: elab.Elaborated, t: usize) ![]const Code {
    const span = e.design.tapes[t].ops;
    const out = try a.alloc(Code, span.len);
    for (e.design.ops[span.start..][0..span.len], out) |op, *o| o.* = op.code;
    return out;
}

/// The node `e`'s design names `name`.
fn nodeOf(g: anytype, e: elab.Elaborated, name: []const u8) u32 {
    for (e.design.node_names, 0..) |n, k| {
        if (std.mem.eql(u8, g.deck.names.str(n), name)) return @intCast(k);
    }
    unreachable; // the test names a node of its deck
}

/// The first row of tape `t` with code `code`.
fn rowOf(e: elab.Elaborated, t: usize, code: Code) core.expr.Op {
    const span = e.design.tapes[t].ops;
    for (e.design.ops[span.start..][0..span.len]) |op| {
        if (op.code == code) return op;
    }
    unreachable; // the test names a row the tape has
}

test "E1: a subcircuit parameter is a hole, its value per instance; v() reads each instance's own node" {
    // By hand: `k*v(in)+time` is [slot k, v, mul, time, add]; `k` reads no
    // circuit and its parent does, so it is a hole: `num` in the design,
    // 3 for X1 (k=3) and 2 for X2 (the default). `in` is X1's b, X2's d.
    var g = try read(
        \\.subckt s (o in) k=2 {
        \\B1 (o 0) bsource v=k*v(in)+time
        \\}
        \\X1 (a b) s k=3
        \\X2 (c d) s
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{});
    const a = g.arena.allocator();
    const e = try elab.elaborate(a, &g.deck, &fakes);
    try testing.expectEqual(0, e.diags.len);
    try testing.expectEqual(@import("../esp/rows.zig").none, e.unread);
    try testing.expectEqual(2, e.design.tapes.len);
    for (0..2, [_]f64{ 3, 2 }, [_][]const u8{ "b", "d" }) |t, k, net| {
        try testing.expectEqualSlices(Code, &.{ .num, .v, .mul, .time, .add }, try codesOf(a, e, t));
        try testing.expectEqual(k, e.design.consts[rowOf(e, t, .num).a]);
        try testing.expectEqual(nodeOf(&g, e, net), rowOf(e, t, .v).a);
        try testing.expectEqual(core.expr.none, rowOf(e, t, .v).b);
        try testing.expectEqual(@as(u32, @intCast(t)), e.design.tapes[t].instance);
        try testing.expectEqual(core.design.ParamId.none, e.design.tapes[t].param);
    }
}

test "E2, E3: a table form is x, the width 0.1, the points and `table` with 2 + 2n arguments; one point is its value" {
    // By hand (legacy reader_behavioural.zig:107-122): two points give
    // [v, num 0.1, num 0, num 0, num 1, num 2, table b=6]; one point
    // (0, 5) gives [num 5].
    var g = try read(
        \\R1 (i 0) resistor r=1
        \\B1 (o 0) bsource v=table(v(i), points=[(0, 0), (1, 2)])
        \\B2 (p 0) bsource v=table(v(i), points=[(0, 5)])
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{});
    const a = g.arena.allocator();
    const e = try elab.elaborate(a, &g.deck, &fakes);
    try testing.expectEqual(0, e.diags.len);
    try testing.expectEqual(2, e.design.tapes.len);
    try testing.expectEqualSlices(Code, &.{ .v, .num, .num, .num, .num, .num, .table }, try codesOf(a, e, 0));
    const ops = e.design.ops[e.design.tapes[0].ops.start..][0..7];
    for (ops[1..6], [_]f64{ 0.1, 0, 0, 1, 2 }) |op, v| try testing.expectEqual(v, e.design.consts[op.a]);
    try testing.expectEqual(6, ops[6].b);
    try testing.expectEqualSlices(Code, &.{.num}, try codesOf(a, e, 1));
    try testing.expectEqual(5, e.design.consts[rowOf(e, 1, .num).a]);
}

test "E4: the device row is 4 + 2·ddt + current, chosen before the keys resolve" {
    // By hand (names fold to lower case): B1 `bsource` (row 15), B2 `bsource_d` (16), B3 and B5
    // `bsource_di` (17), B4 `bsource_i` (18): batches in row order after
    // the resistor's. B5's `tc2` is ordinal 1 of `bsource_di`; `bsource`
    // has none, so a key resolved on the row before the choice is
    // `unknown_parameter`.
    var g = try read(
        \\R1 (i 0) resistor r=1
        \\B1 (o 0) bsource v=v(i)
        \\B2 (o 0) bsource v=ddt(v(i))
        \\B3 (o 0) bsource i=ddt(v(i))
        \\B4 (o 0) bsource i=v(i)
        \\B5 (o 0) bsource i=ddt(v(i)) tc2=1m
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{});
    const e = try elab.elaborate(g.arena.allocator(), &g.deck, &fakes);
    try testing.expectEqual(0, e.diags.len);
    try testing.expectEqual(5, e.design.batches.len);
    const want = [_]struct { u16, []const []const u8 }{ .{ 0, &.{"r1"} }, .{ 15, &.{"b1"} }, .{ 16, &.{"b2"} }, .{ 17, &.{ "b3", "b5" } }, .{ 18, &.{"b4"} } };
    for (e.design.batches, want) |b, w| {
        try testing.expectEqual(w[0], @backingInt(b.device));
        for (b.names, w[1]) |n, name| try testing.expectEqualStrings(name, g.deck.names.str(n));
    }
    const di = e.design.batches[3];
    try testing.expectEqualSlices(core.design.ParamId, &.{@fromBackingInt(1)}, e.design.param[di.first[1]..di.first[2]]);
    try testing.expectEqual(5, e.design.tapes.len);
    for (e.design.tapes, [_]u32{ 1, 2, 3, 3, 4 }, [_]u32{ 0, 0, 0, 1, 0 }) |t, b, k| {
        try testing.expectEqual(b, t.batch);
        try testing.expectEqual(k, t.instance);
    }
}

test "E5: hertz, m= on v=, i() of a resistor, i() of nothing, a distribution of the circuit and a dotted net nothing made are refused" {
    // By hand (spec 2.4, decisions 3, 5, 7, 13): one row each, at B1.
    const cases = [_]struct { []const u8, core.diag.Code }{
        .{ "B1 (o 0) bsource v=hertz*v(i)\n", .not_expressible },
        .{ "B1 (o 0) bsource v=v(i) m=2\n", .unknown_parameter },
        .{ "B1 (o 0) bsource v=i(R1)\n", .wrong_kind },
        .{ "B1 (o 0) bsource v=i(Vx)\n", .undefined_name },
        .{ "B1 (o 0) bsource v=agauss(v(i), 0.1, 3)\n", .not_expressible },
        .{ "B1 (o 0) bsource v=v(x1.out)\n", .unknown_node },
    };
    for (cases) |case| {
        const src = try std.mem.concat(testing.allocator, u8, &.{ "R1 (i 0) resistor r=1\n", case[0] });
        defer testing.allocator.free(src);
        var g = try read(src);
        defer g.deinit();
        try g.expectRows(&.{});
        const e = try elab.elaborate(g.arena.allocator(), &g.deck, &fakes);
        try testing.expectEqual(1, e.diags.len);
        try testing.expectEqual(case[1], e.diags[0].code);
        try testing.expectEqual(std.mem.find(u8, src, "B1").?, e.diags[0].at);
    }
}

test "E6: a distribution reading no circuit folds into a hole at its nominal; temper stays a row" {
    // By hand: `agauss(1, 0.1, 3)` is pure, a hole at its nominal 1;
    // `temper*2` is no hole (temper is excluded, 2 a lone num).
    var g = try read(
        \\R1 (i 0) resistor r=1
        \\B1 (o 0) bsource v=v(i)*agauss(1, 0.1, 3) + temper*2
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{});
    const a = g.arena.allocator();
    const e = try elab.elaborate(a, &g.deck, &fakes);
    try testing.expectEqual(0, e.diags.len);
    try testing.expectEqualSlices(Code, &.{ .v, .num, .mul, .temper, .num, .mul, .add }, try codesOf(a, e, 0));
    const ops = e.design.ops[e.design.tapes[0].ops.start..][0..7];
    try testing.expectEqual(1, e.design.consts[ops[1].a]);
    try testing.expectEqual(2, e.design.consts[ops[4].a]);
}

test "E7: i() inside a subcircuit names the device of the instance's own path" {
    // By hand: vsource batch [V1, X1.V1], ids 0 and 1; B1 in X1 reads
    // X1.V1, id 1, not the top level's V1.
    var g = try read(
        \\.subckt t (o) {
        \\V1 (o 0) vsource dc=1
        \\B1 (p 0) bsource v=i(V1)
        \\}
        \\V1 (a 0) vsource dc=1
        \\X1 (a) t
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{});
    const e = try elab.elaborate(g.arena.allocator(), &g.deck, &fakes);
    try testing.expectEqual(0, e.diags.len);
    try testing.expectEqual(1, e.design.tapes.len);
    try testing.expectEqual(1, rowOf(e, 0, .i).a);
}
