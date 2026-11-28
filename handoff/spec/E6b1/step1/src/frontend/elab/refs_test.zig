//! Tests of `refs.zig`: a current-controlled source's `probe=` and a
//! mutual inductance's `inductors=` resolved to device ids, in the
//! referring instance's own subcircuit instance, and the problems.
//! Oracles: language.md "Primitives" and "Names" (a name inside a
//! subcircuit instance is its path joined by dots), and each deck's text
//! by hand over the device table `testing.fakes` (resistor row 0, vsource
//! 4, inductor 6, cccs 8, ccvs 9, mutual 10: the batches run in that
//! order, and a device's id is its place over them).

const std = @import("std");
const testing = std.testing;
const core = @import("core");
const read = @import("../esp/testing.zig").read;
const elab = @import("root.zig");
const refs = @import("refs.zig");
const fakes = @import("testing.zig").fakes;

// ---- private ----

/// The ids batch `b` of `e`'s design names, as numbers.
fn idsOf(a: std.mem.Allocator, e: elab.Elaborated, b: usize) ![]const u32 {
    const out = try a.alloc(u32, e.design.batches[b].refs.len);
    for (e.design.batches[b].refs, out) |id, *o| o.* = @backingInt(id);
    return out;
}

test "refsOf: a cccs and a ccvs name one device, a mutual two, any other none" {
    // Oracle: language.md "Primitives" (`probe=` one voltage source,
    // `inductors=[L1, L2]`), by hand.
    try testing.expectEqual(@as(u8, 1), refs.refsOf("cccs"));
    try testing.expectEqual(@as(u8, 1), refs.refsOf("ccvs"));
    try testing.expectEqual(@as(u8, 2), refs.refsOf("mutual"));
    try testing.expectEqual(@as(u8, 0), refs.refsOf("vcvs"));
    try testing.expectEqual(@as(u8, 0), refs.refsOf(""));
}

test "a flat deck: probe= and inductors= name devices by their place over the batches" {
    // Oracle: by hand. Batches: resistor [R1] id 0; vsource [V1, V2] ids
    // 1, 2; inductor [L1, L2] ids 3, 4; cccs [F1] 5; ccvs [H1] 6; mutual
    // [K1] 7. F1 names V2 (2), H1 V1 (1), K1 L2 then L1 (4, 3), in the
    // order written. Every statement is read.
    var g = try read(
        \\V1 (a 0) vsource dc=1V
        \\R1 (a b) resistor r=1k
        \\V2 (b 0) vsource dc=0
        \\F1 (c 0) cccs gain=2 probe=V2
        \\H1 (d 0) ccvs r=1k probe=V1
        \\L1 (e 0) inductor l=1m
        \\L2 (f 0) inductor l=4m
        \\K1 () mutual k=0.5 inductors=[L2, L1]
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{});
    const a = g.arena.allocator();
    const e = try elab.elaborate(a, &g.deck, &fakes);
    try testing.expectEqual(0, e.diags.len);
    try testing.expectEqual(@import("../esp/rows.zig").none, e.unread);
    try testing.expectEqual(6, e.design.batches.len);
    const per = [_]u8{ 0, 0, 0, 1, 1, 2 };
    for (e.design.batches, per) |b, want| try testing.expectEqual(want, b.refs_per);
    try testing.expectEqualSlices(u32, &.{2}, try idsOf(a, e, 3));
    try testing.expectEqualSlices(u32, &.{1}, try idsOf(a, e, 4));
    try testing.expectEqualSlices(u32, &.{ 4, 3 }, try idsOf(a, e, 5));
    // The typed settings: F1's gain, H1's r as its gain, K1's k.
    try testing.expectEqualSlices(f64, &.{ 1000, 1, 0, 0.001, 0.004, 2, 1000, 0.5 }, e.design.value);
}

test "a probe inside a subcircuit names the source of its own instance" {
    // Oracle: language.md "Names", by hand. Walk order: V1, then X1's Vs,
    // Rs, Fs, Rr, then X2's. Batches: resistor [X1.Rs, X1.Rr, X2.Rs,
    // X2.Rr] ids 0 to 3; vsource [V1, X1.Vs, X2.Vs] ids 4, 5, 6; cccs
    // [X1.Fs, X2.Fs] ids 7, 8. X1.Fs names X1.Vs (5), X2.Fs X2.Vs (6).
    var g = try read(
        \\.subckt s (p) {
        \\Vs (p q) vsource dc=0
        \\Rs (q 0) resistor r=1k
        \\Fs (r 0) cccs gain=1 probe=Vs
        \\Rr (r 0) resistor r=1k
        \\}
        \\V1 (a 0) vsource dc=1V
        \\X1 (a) s
        \\X2 (a) s
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{});
    const a = g.arena.allocator();
    const e = try elab.elaborate(a, &g.deck, &fakes);
    try testing.expectEqual(0, e.diags.len);
    try testing.expectEqual(3, e.design.batches.len);
    // Names ignore case (language.md "Names", Case): compared so.
    try testing.expect(std.ascii.eqlIgnoreCase("X2.Fs", g.deck.names.str(e.design.batches[2].names[1])));
    try testing.expectEqualSlices(u32, &.{ 5, 6 }, try idsOf(a, e, 2));
}

test "a name no instance of its own subcircuit has, a wrong kind, a third inductor: one row per statement" {
    // Oracle: by hand, refs.resolve's doc: `undefined_name` and
    // `wrong_kind` with the name, `arity` with 0, each at its statement.
    // V1 is the top level's, so `probe=V1` inside `s` names nothing; X1
    // and X2 make two instances of Fs and one row.
    const cases = [_]struct { []const u8, core.diag.Code, []const u8, []const u8 }{
        .{ "R1 (c 0) resistor r=1\nF1 (c 0) cccs gain=1 probe=Vx\n", .undefined_name, "F1", "Vx" },
        .{ "R1 (c 0) resistor r=1\nH1 (c 0) ccvs r=1 probe=R1\n", .wrong_kind, "H1", "R1" },
        .{ "V1 (a 0) vsource dc=1V\nL1 (a b) inductor l=1\nK1 () mutual k=0.5 inductors=[L1, V1]\n", .wrong_kind, "K1", "V1" },
        .{ ".subckt s (p) {\nF1 (p 0) cccs gain=1 probe=V1\n}\nV1 (a 0) vsource dc=1V\nX1 (a) s\nX2 (a) s\n", .undefined_name, "F1", "V1" },
        .{ "L1 (a 0) inductor l=1\nL2 (b 0) inductor l=1\nL3 (c 0) inductor l=1\nK1 () mutual k=0.5 inductors=[L1, L2, L3]\n", .arity, "K1", "" },
    };
    for (cases) |case| {
        var g = try read(case[0]);
        defer g.deinit();
        try g.expectRows(&.{});
        const e = try elab.elaborate(g.arena.allocator(), &g.deck, &fakes);
        try testing.expectEqual(1, e.diags.len);
        try testing.expectEqual(case[1], e.diags[0].code);
        try testing.expectEqual(std.mem.find(u8, case[0], case[2]).?, e.diags[0].at);
        if (case[3].len == 0) try testing.expectEqual(0, e.diags[0].arg) else try testing.expect(std.ascii.eqlIgnoreCase(case[3], g.deck.names.str(@fromBackingInt(e.diags[0].arg))));
    }
}

test "a laplace and a delay form are instances of their filter devices, the control pair two more pins" {
    // Oracle: language.md "Behavioural sources" (the forms) and
    // models/vcvs_laplace.va, vcvs_delay.va, by hand over `fakes`: B1
    // (v=, laplace) is row 11, B2 (i=, delay) row 14. B1's pins are
    // (out, 0, in, 0): `v(in)` is `v(in, 0)`; B2's (o2, 0, in, ref). B1
    // writes num[0] = 2 at ordinal 1, den[0], den[1] = 1, 1m at 10, 11;
    // B2 writes td = 1n at ordinal 1. Nodes in walk order: 0, in, out,
    // o2, ref. Every statement is read.
    var g = try read(
        \\V1 (in 0) vsource dc=1V
        \\B1 (out 0) bsource v=laplace(v(in), num=[2], den=[1, 1m])
        \\B2 (o2 0) bsource i=delay(v(in, ref), td=1ns)
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{});
    const e = try elab.elaborate(g.arena.allocator(), &g.deck, &fakes);
    try testing.expectEqual(0, e.diags.len);
    try testing.expectEqual(@import("../esp/rows.zig").none, e.unread);
    const d = e.design;
    try testing.expectEqual(3, d.batches.len);
    try testing.expectEqual(@as(u16, 11), @backingInt(d.batches[1].device));
    try testing.expectEqual(@as(u16, 14), @backingInt(d.batches[2].device));
    for (d.batches[1].pins, [_]u32{ 2, 0, 1, 0 }) |p, want| try testing.expectEqual(want, @backingInt(p));
    for (d.batches[2].pins, [_]u32{ 3, 0, 1, 4 }) |p, want| try testing.expectEqual(want, @backingInt(p));
    const b1 = d.batches[1].first[0];
    try testing.expectEqual(b1 + 3, d.batches[1].first[1]);
    for (d.param[b1..][0..3], [_]u16{ 1, 10, 11 }) |p, want| try testing.expectEqual(want, @backingInt(p));
    try testing.expectEqualSlices(f64, &.{ 2, 1, 1e-3 }, d.value[b1..][0..3]);
    const b2 = d.batches[2].first[0];
    try testing.expectEqual(@as(u16, 1), @backingInt(d.param[b2]));
    try testing.expectEqual(1e-9, d.value[b2]);
}

test "a laplace past nine coefficients, an improper transfer of any instance, are out_of_range; a table or an expression is not read yet" {
    // Oracle: template.filter's doc and models/vcvs_laplace.va:44-45 (nine
    // coefficients a side), by hand; refs.resolve's doc and
    // net_filters.zig `addLaplace` (trailing zeros dropped, then a
    // numerator no longer than the denominator, which is not empty):
    // [1, 2] over [1] is improper, [1, 0] over [1] proper; X2's den [0]
    // is empty for X2 alone, one row at B1. root.zig `reads`: a
    // behavioural source is read only with a laplace, pole or delay form.
    const cases = [_]struct { []const u8, usize }{
        .{ "B1 (o 0) bsource v=laplace(v(i), num=[1], den=[1, 2, 3, 4, 5, 6, 7, 8, 9, 10])\n", 1 },
        .{ "B1 (o 0) bsource v=laplace(v(i), num=[1, 2], den=[1])\n", 1 },
        .{ "B1 (o 0) bsource v=laplace(v(i), num=[1, 0], den=[1])\n", 0 },
        .{ ".subckt f (o i) k=1 { B1 (o 0) bsource v=laplace(v(i), num=[1], den=[k]) }\nX1 (a b) f k=1\nX2 (a c) f k=0\n", 1 },
        .{ ".subckt f (o i) k=1 { B1 (o 0) bsource v=laplace(v(i), num=[1], den=[k]) }\nX1 (a b) f k=1\nX2 (a c) f k=2\n", 0 },
    };
    for (cases) |case| {
        var g = try read(case[0]);
        defer g.deinit();
        try g.expectRows(&.{});
        const e = try elab.elaborate(g.arena.allocator(), &g.deck, &fakes);
        try testing.expectEqual(case[1], e.diags.len);
        if (case[1] == 0) continue;
        try testing.expectEqual(core.diag.Code.out_of_range, e.diags[0].code);
        try testing.expectEqual(std.mem.find(u8, case[0], "B1").?, e.diags[0].at);
    }
    const unread = [_][]const u8{
        "R1 (i 0) resistor r=1\nB1 (o 0) bsource v=v(i)*2\n",
        "R1 (i 0) resistor r=1\nB1 (o 0) bsource v=table(v(i), points=[(0, 0), (1, 1)])\n",
    };
    for (unread) |src| {
        var g = try read(src);
        defer g.deinit();
        try g.expectRows(&.{});
        const e = try elab.elaborate(g.arena.allocator(), &g.deck, &fakes);
        try testing.expectEqual(0, e.diags.len);
        try testing.expect(e.unread != @import("../esp/rows.zig").none);
        try testing.expectEqual(std.mem.find(u8, src, "B1").?, g.deck.stmts.items(.at)[e.unread]);
    }
}

test "a pole form runs on the laplace device, multiplied out: gain/(s + 1000) is num [2], den [1000, 1]" {
    // Oracle: language.md "Behavioural sources" (`pole`: gain·Π(s − z) /
    // Π(s − p), each root s = −α + j2πf; the roots multiplied out), by
    // hand: one pole at α = 1k, f = 0 is the root -1000, the transfer
    // 2/(s + 1000). B1 (v=) is `fakes` row 11, B2 (i=) row 12; num[0] is
    // ordinal 1, den[0], den[1] ordinals 10, 11.
    var g = try read(
        \\V1 (i 0) vsource dc=1V
        \\B1 (o 0) bsource v=pole(v(i), 2, poles=[(1k, 0)])
        \\B2 (p 0) bsource i=pole(v(i), 2, poles=[(1k, 0)])
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{});
    const e = try elab.elaborate(g.arena.allocator(), &g.deck, &fakes);
    try testing.expectEqual(0, e.diags.len);
    try testing.expectEqual(@import("../esp/rows.zig").none, e.unread);
    const d = e.design;
    try testing.expectEqual(3, d.batches.len);
    for (d.batches[1..], [_]u16{ 11, 12 }) |b, row| {
        try testing.expectEqual(row, @backingInt(b.device));
        const w = b.first[0];
        try testing.expectEqual(w + 3, b.first[1]);
        for (d.param[w..][0..3], [_]u16{ 1, 10, 11 }) |p, want| try testing.expectEqual(want, @backingInt(p));
        try testing.expectEqualSlices(f64, &.{ 2, 1000, 1 }, d.value[w..][0..3]);
    }
}

test "a pole that reads a subcircuit parameter, more zeros than poles, or an unpaired complex root is refused" {
    // Oracle: language.md `pole` ("Its gain and roots are constants: they
    // may read top-level parameters, not a subcircuit's own") and
    // template.pole's doc, by hand: a root that reads a subcircuit's own
    // parameter is `not_expressible` (4003); a transfer of more zeros
    // than poles, or a complex root alone, is `out_of_range`. A root that
    // reads a top-level parameter is a constant and is read.
    {
        var g = try read(".param a=1k\nB1 (o 0) bsource v=pole(v(i), 1, poles=[(a, 0)])\n");
        defer g.deinit();
        try g.expectRows(&.{});
        const e = try elab.elaborate(g.arena.allocator(), &g.deck, &fakes);
        try testing.expectEqual(0, e.diags.len);
        try testing.expectEqual(@import("../esp/rows.zig").none, e.unread);
        // gain 1, one pole at -1000: num [1] at ordinal 1, den [1000, 1]
        // at 10, 11 (`fakes` row 11).
        const d = e.design;
        try testing.expectEqual(1, d.batches.len);
        const w = d.batches[0].first[0];
        try testing.expectEqual(w + 3, d.batches[0].first[1]);
        for (d.param[w..][0..3], [_]u16{ 1, 10, 11 }) |p, want| try testing.expectEqual(want, @backingInt(p));
        try testing.expectEqualSlices(f64, &.{ 1, 1000, 1 }, d.value[w..][0..3]);
    }
    const cases = [_]struct { []const u8, core.diag.Code }{
        .{ ".subckt f (o i) a=1k { B1 (o 0) bsource v=pole(v(i), 1, poles=[(a, 0)]) }\nX1 (p q) f\n", .not_expressible },
        .{ "B1 (o 0) bsource v=pole(v(i), 1, zeros=[(1, 0), (2, 0)], poles=[(3, 0)])\n", .out_of_range },
        .{ "B1 (o 0) bsource v=pole(v(i), 1, poles=[(1, 1)])\n", .out_of_range },
    };
    for (cases) |case| {
        var g = try read(case[0]);
        defer g.deinit();
        try g.expectRows(&.{});
        const e = try elab.elaborate(g.arena.allocator(), &g.deck, &fakes);
        try testing.expectEqual(1, e.diags.len);
        try testing.expectEqual(case[1], e.diags[0].code);
        try testing.expectEqual(std.mem.find(u8, case[0], "B1").?, e.diags[0].at);
    }
}
