//! The defects confirmed on the two-pass reader, each as the deck that
//! showed it, in this language's spelling and numbered as in the study
//! (14 is in statements_test.zig, 17 and 20 in root_test.zig). Oracles:
//! docs/using/language.md read by hand (each test cites its section); a
//! problem's place found by searching the deck's text; values by hand or
//! by `core.expr.eval` on the tape. Codes and names are pinned.

const std = @import("std");
const testing = std.testing;
const core = @import("core");
const expr = @import("expr.zig");
const helpers = @import("testing.zig");
const read = helpers.read;
const repeated = helpers.repeated;
const Code = core.diag.Code;

test "regression 1: a scalar where a list is wanted is a row, never a panic" {
    // Defect 1: `sweep monte(10, sigma_scale=3, fail=m > 5)` panicked
    // (exit 134). Oracle: language.md "Sweeps and runs": `sigma_scale` is
    // a list.
    var g = try read(
        \\.tran stop=1us step=10ns sweep=monte(10, sigma_scale=3, fail=m > 5)
        \\.tran stop=1us step=10ns sweep=monte(10, sigma_scale=[2.5, 3, 3.5, 4, 4.5], fail=m > 5)
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{.{ .code = .wrong_kind, .at = "3, fail" }});
    try testing.expectEqualStrings("tran", try g.kinds());
    const monte = (try g.first(.tran)).sweep.?.monte;
    try testing.expectEqual(5, monte.sigma_scale.?.len);
    try testing.expectEqual(4.5, try g.value(g.deck.item(@TypeOf(monte.sigma_scale.?), monte.sigma_scale.?, 4).v, 0));
}

test "regression 2: a chain of ** is linear on the tape and has one value" {
    // Defect 2: the text printer wrote the exponent four times per level
    // (out of memory at 12). Oracle: by hand, n exponents are 2n + 1 ops;
    // 1.5**1**...**1 is 1.5 (core.expr.eval). Past the depth cap: a row.
    const a = testing.allocator;
    for ([_]usize{ 2, 16, 200 }) |n| {
        const src = try repeated(a, "**1", n, "\n");
        defer a.free(src);
        const deck = try std.mem.concat(a, u8, &.{ "B1 (o 0) bsource v=v(a)", src });
        defer a.free(deck);
        var g = try read(deck);
        defer g.deinit();
        try g.expectRows(&.{});
        const v: expr.Val = @bitCast(g.deck.settings(.bsource, 0).v.?.b.v);
        try testing.expectEqual(2 * n + 1, g.deck.exprs.items[v.ix].len);
        try testing.expectEqual(1.5, try g.value(@bitCast(v), 1.5));
    }
    const src = try repeated(a, "**1", 300, "\n.op\n");
    defer a.free(src);
    const deck = try std.mem.concat(a, u8, &.{ "B1 (o 0) bsource v=v(a)", src });
    defer a.free(deck);
    var g = try read(deck);
    defer g.deinit();
    try testing.expectEqual(1, g.deck.diags.items.len);
    try testing.expectEqual(Code.too_deep, g.deck.diags.items[0].code);
    try testing.expectEqualStrings("op", try g.kinds());
}

test "regression 3: only another .alter follows an .alter" {
    // Defect 3: an instance after `.alter` joined the alter run. Oracle:
    // language.md "Files": "only another `.alter` follows it".
    var g = try read(
        \\.alter {
        \\    .param r = 3k
        \\}
        \\R3 (out 0) resistor r=1k
        \\.alter {
        \\}
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{.{ .code = .misplaced, .at = "R3" }});
}

test "regression 4: a key given twice is a row, in every statement" {
    // Defect 4: the last `.param a` won and the first `.model r`. Oracle:
    // language.md "What is checked, and when": a repeated key is reported.
    var g = try read(
        \\.param a=1k a=2k
        \\.model rm resistor r=5k r=7k
        \\.ic v(n1)=1 v(n1)=2 v(n2)=3
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{
        .{ .code = .repeated_key, .at = "a=2k" },
        .{ .code = .repeated_key, .at = "r=7k" },
        .{ .code = .repeated_key, .at = "v(n1)=2" },
    });
}

test "regression 5: ** has one meaning, in a function body as anywhere" {
    // Defect 5: `f(-4)` with body `x**0.5` gave 2 where `(-4)**0.5` failed.
    // Oracle: language.md "Expressions": `**` is the real power, which
    // IEEE 754 gives NaN for a negative base and a fractional exponent.
    var g = try read(
        \\.func f(x) = x**0.5
        \\.param q = (-4)**0.5
        \\.param p = f(-4)
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{});
    const f = (try g.first(.func)).def;
    try testing.expectEqualStrings("f", g.name(f.name));
    try testing.expectEqual(1, f.formals_len);
    try testing.expectEqualStrings("x", g.name(@fromBackingInt(g.deck.words.items[f.formals_start])));
    // The body with x = -4, and the direct spelling: both NaN.
    try testing.expect(std.math.isNan(try g.value(f.body, -4)));
    const q = (try g.first(.param)).defs;
    try testing.expect(std.math.isNan(try g.value(g.deck.item(@TypeOf(q), q, 0).val.b.v, 0)));
    // The same op in both.
    const body: expr.Val = @bitCast(f.body);
    const ops = g.deck.tape.slice(g.deck.exprs.items[body.ix]);
    try testing.expectEqual(core.expr.Code.pow_real, ops[ops.len - 1].code);
}

test "regression 6: a list's elements are separated by commas" {
    // Defect 6: `[1 2 3]` read as three points and `[7%4]` as two.
    // Oracle: language.md "Types": commas are required in a list; `%` is
    // the percent unit only; `1 -2` is one expression, 1 - 2.
    var g = try read(
        \\.dc V1=[1 2 3]
        \\.dc V1=[7%4]
        \\.dc V1=[1 -2]
        \\.dc V1=[1, -2]
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{
        .{ .code = .unexpected, .at = "2 3" },
        .{ .code = .unexpected, .at = "4]" },
    });
    try testing.expectEqualStrings("dc dc", try g.kinds());
    const one = g.deck.row(.dc, 0).axes;
    const list1 = g.deck.range(g.deck.item(@TypeOf(one), one, 0).val.id).list;
    try testing.expectEqual(1, list1.len);
    try testing.expectEqual(-1, try g.value(g.deck.item(@TypeOf(list1), list1, 0).v, 0));
    const two = g.deck.row(.dc, 1).axes;
    const list2 = g.deck.range(g.deck.item(@TypeOf(two), two, 0).val.id).list;
    try testing.expectEqual(2, list2.len);
    try testing.expectEqual(-2, try g.value(g.deck.item(@TypeOf(list2), list2, 1).v, 0));
}

test "regression 7: a primitive without its required value is a row" {
    // Defect 7: `R1 (a 0) resistor` ran as 1 mOhm (i = -1000 A). Oracle:
    // language.md "Primitives": `r`, `c`, `l`, `k`, `gain`, `gm`, `z0` and
    // each `probe` are required; a `tline` takes exactly one of `td`, `f`.
    var g = try read(
        \\R1 (a 0) resistor
        \\C1 (b 0) capacitor ic=1V
        \\T1 (a 0 b 0) tline z0=50Ohm
        \\F1 (a 0) cccs gain=2
        \\T2 (a 0 b 0) tline z0=50Ohm td=1ns
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{
        .{ .code = .missing_key, .at = "R1", .arg = "r" },
        .{ .code = .missing_key, .at = "C1", .arg = "c" },
        .{ .code = .not_expressible, .at = "T1", .arg = "td" },
        .{ .code = .missing_key, .at = "F1", .arg = "probe" },
    });
}

test "regression 8: a wave's values have the source's unit, its times a time" {
    // Defect 8: `pulse(0, 1.8s)` and `pwl((0V, 0), (1V, 1V))` ran. Oracle:
    // language.md "Waveforms": the first two arguments are volts or
    // amperes; a point is (time, value).
    var g = try read(
        \\V1 (a 0) vsource wave=pulse(0, 1.8s, td=1ns)
        \\V2 (b 0) vsource wave=pwl(points=[(0V, 0), (1V, 1V)])
        \\V3 (c 0) vsource dc=1A
        \\I3 (c 0) isource dc=1A wave=sin(0, 1mA, freq=1kHz)
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{
        .{ .code = .wrong_unit, .at = "1.8s" },
        .{ .code = .wrong_unit, .at = "0V" },
        .{ .code = .wrong_unit, .at = "1V, 1V" },
        .{ .code = .wrong_unit, .at = "1A" },
    });
}

test "regression 9: a form's missing and repeated keys are rows at the form" {
    // Defect 9: `laplace(v(a), num=[1])` was E3008 at 1:1 and `num=` twice
    // was no row. Oracle: language.md "Behavioural sources": `laplace`
    // takes `num=` and `den=`.
    var g = try read(
        \\B1 (o 0) bsource v=laplace(v(a), num=[1])
        \\B2 (o 0) bsource v=laplace(v(a), num=[1], num=[2], den=[1, 1ms])
        \\B3 (o 0) bsource v=v(a)*2 i=1
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{
        .{ .code = .missing_key, .at = "v(a), num=[1])", .arg = "den" },
        .{ .code = .repeated_key, .at = "num=[2]", .arg = "num" },
        .{ .code = .not_expressible, .at = "B3", .arg = "i" },
    });
    const b2 = g.deck.settings(.bsource, 0).v.?.a.laplace;
    try testing.expectEqual(2, b2.den.len);
    try testing.expectEqual(1e-3, try g.value(g.deck.item(@TypeOf(b2.den), b2.den, 1).v, 0));
}

test "regression 10: a string keeps its blanks" {
    // Defect 10: `filename="my amp"` was E3008 and `search="my dir"` was
    // split at the blank. Oracle: language.md "Types": a string is the
    // text between its quotes.
    var g = try read(
        \\.lin filename="my amp"
        \\.option search="my dir"
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{});
    try testing.expectEqualStrings("my amp", g.deck.text(.top, (try g.first(.lin)).filename.?));
    try testing.expectEqualStrings("my dir", g.deck.text(.top, (try g.first(.option)).search.?));
}

test "regression 11: a quoted name is one name, whatever it holds" {
    // Defect 11: `.global vdd "x;y"` made `x` global. Oracle: language.md
    // "Names" (any other spelling is written in quotes) and "Files and
    // statements" (`//` is the only comment).
    var g = try read(".global vdd \"x;y\" // the supplies\n");
    defer g.deinit();
    try g.expectRows(&.{});
    const nodes = (try g.first(.global)).nodes;
    try testing.expectEqual(2, nodes.len);
    try testing.expectEqualStrings("vdd", g.name(g.deck.item(@TypeOf(nodes), nodes, 0).n));
    try testing.expectEqualStrings("x;y", g.name(g.deck.item(@TypeOf(nodes), nodes, 1).n));
}

test "regression 12: a name that is also a word of the language is a name" {
    // Defect 12: a parameter `dec` in `.step` and a node `table` on a
    // `vcvs` were parse errors. Oracle: language.md "Names": a name is
    // free; a word means something only where the grammar expects it.
    var g = try read(
        \\.step dec=[1k, 2k]
        \\E1 (out 0 table 0) vcvs gain=2
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{});
    const axis = (try g.first(.step)).axis;
    const row = g.deck.item(@TypeOf(axis), axis, 0);
    try testing.expectEqualStrings("dec", g.name(row.key.n));
    try testing.expectEqual(2, g.deck.range(row.val.id).list.len);
    try testing.expectEqualStrings("table", g.name(g.deck.nodes.items[2]));
    try testing.expectEqual(2, try g.value(g.deck.settings(.vcvs, 0).gain.v, 0));
}

test "regression 13: a node list takes any node name" {
    // Defect 13: `.dout` with a node named like a parameter was a parse
    // error. Oracle: language.md "Checks": `nodes=[...]`, `states=[(t,
    // "bits")]`.
    var g = try read(
        \\.param q = 0.2
        \\.dout nodes=[a, q] vth=0.5V states=[(10ns, "10")]
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{});
    const dout = try g.first(.dout);
    try testing.expectEqual(2, dout.nodes.len);
    try testing.expectEqualStrings("q", g.name(g.deck.item(@TypeOf(dout.nodes), dout.nodes, 1).b.n));
    const state = g.deck.item(@TypeOf(dout.states), dout.states, 0);
    try testing.expectEqual(1e-8, try g.value(state.a.v, 0));
    try testing.expectEqualStrings("10", g.deck.text(.top, state.b));
}

test "regression 15: a signed literal is a literal" {
    // Defect 15: `nharm=-1.5` was no E3007 and `-1.8V` lost its unit.
    // Oracle: language.md "Types": an integer has no fraction; a literal
    // is signs and a number, and keeps its unit.
    var g = try read(
        \\.four out=v(o) f0=1kHz nharm=-1.5
        \\.param v = -1.8V
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{.{ .code = .fraction, .at = "-1.5" }});
    const defs = (try g.first(.param)).defs;
    const v = g.deck.number(g.deck.item(@TypeOf(defs), defs, 0).val.b.v).?;
    try testing.expectEqual(-1.8, v.value);
    try testing.expectEqual(.V, v.unit.?);
}

test "regression 16: a name's unit is not the reader's to refuse" {
    // Defect 16: a subcircuit's `.param t = 1.8V` made the top level's
    // `stop=t` a false E3006. Oracle: language.md "What is checked, and
    // when": a parameter used in a quantity slot is checked when the
    // circuit is built; the reader checks literals.
    var g = try read(
        \\.subckt s (a b) cc=1.8V {
        \\    .param t = 1.8V
        \\    C1 (a b) capacitor c=cc
        \\}
        \\.param t = 1us
        \\.tran stop=t step=t/100
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{});
    try testing.expectEqual(3, g.deck.stmts.items(.end)[0]);
    const stop: expr.Val = @bitCast((try g.first(.tran)).stop.v);
    try testing.expectEqual(expr.Val.Tag.name, stop.tag);
    try testing.expectEqualStrings("t", g.name(@fromBackingInt(stop.ix)));
}

test "regression 18: an empty range is a row at its bracket" {
    // Defect 18: `.ac freq=[]` failed later with no position. Oracle:
    // language.md "Ranges": a list has one or more values.
    var g = try read(".ac freq=[]\n");
    defer g.deinit();
    try g.expectRows(&.{.{ .code = .arity, .at = "[]" }});
}

test "regression 19: a parenthesis in a row, a name joined to its ports" {
    // Defect 19: `((1+2), 3)` was E2002 and `.subckt s(a b)` E3009.
    // Oracle: language.md "Sweeps and runs" (`.data name (cols)
    // rows=[(...)]`) and "Expressions" (parentheses group), by hand:
    // 1 + 2 = 3, sqrt(4) = 2.
    var g = try read(
        \\.data d (ra, rb) rows=[((1+2), 3), (sqrt(4), 1)]
        \\.subckt s(a b) {
        \\}
        \\.subckt t (a b) {
        \\}
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{});
    const data = try g.first(.data);
    try testing.expectEqual(2, data.columns.len);
    try testing.expectEqual(2, data.rows.len);
    const want = [2][2]f64{ .{ 3, 3 }, .{ 2, 1 } };
    for (want, 0..) |want_row, i| {
        const tuple = g.deck.item(@TypeOf(data.rows), data.rows, @intCast(i));
        try testing.expectEqual(2, tuple.len);
        for (want_row, 0..) |x, k| try testing.expectEqual(x, try g.value(g.deck.item(@TypeOf(tuple), tuple, @intCast(k)).v, 0));
    }
    try testing.expectEqual(2, g.deck.row(.subckt, 1).ports.len);
    try testing.expectEqual(2, g.deck.row(.subckt, 2).ports.len);
}
