//! Tests of the ESPice reader's statements, through `parse` on a deck's
//! bytes. Oracles: docs/using/language.md read by hand (each test cites
//! its section); a problem's place found by searching the deck's text for
//! the offending token, never by running the reader; values computed by
//! hand or by `core.expr.eval` on the tape (an independent evaluator).
//! Codes and names are pinned, never message text or counts.

const std = @import("std");
const testing = std.testing;
const core = @import("core");
const schema = @import("schema.zig");
const devices = @import("schema_devices.zig");
const rows = @import("rows.zig");
const expr = @import("expr.zig");
const statements = @import("statements.zig");
const lexer = @import("lexer.zig");
const read = @import("testing.zig").read;
const Code = core.diag.Code;

test "statements become rows in file order" {
    // Oracle: language.md "Files and statements" and "Instances", by hand:
    // 1us is 1e-6, 10ns is 1e-8, 1k is 1000.
    var g = try read(
        \\.title "an amplifier"
        \\.param vdd = 1.8V
        \\Vdd (vdd 0) vsource dc=vdd
        \\R1 (in out) resistor r=1k tc1=1e-3
        \\.tran stop=1us step=10ns uic
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{});
    try testing.expectEqualStrings("title param instance instance tran", try g.kinds());
    try testing.expectEqualStrings("an amplifier", g.deck.text(.top, (try g.first(.title)).text));
    const inst = g.deck.instances.slice();
    try testing.expectEqualStrings("vdd", g.name(inst.items(.name)[0]));
    // A primitive's name is its `prim`; no name is interned for it.
    try testing.expectEqual(.vsource, inst.items(.prim)[0]);
    try testing.expectEqual(core.no_name, inst.items(.master)[0]);
    try testing.expectEqual(2, inst.items(.n_nodes)[0]);
    try testing.expectEqualStrings("vdd", g.name(g.deck.nodes.items[inst.items(.nodes)[0]]));
    try testing.expectEqualStrings("0", g.name(g.deck.nodes.items[inst.items(.nodes)[0] + 1]));
    const dc: expr.Val = @bitCast(g.deck.settings(.vsource, 0).dc.?.v);
    try testing.expectEqual(expr.Val.Tag.name, dc.tag);
    try testing.expectEqualStrings("vdd", g.name(@fromBackingInt(dc.ix)));
    const r1 = g.deck.settings(.resistor, 1);
    try testing.expectEqual(1000, try g.value(r1.r.v, 0));
    try testing.expectEqual(1, r1.rest.len);
    const tc1 = g.deck.item(@TypeOf(r1.rest), r1.rest, 0);
    try testing.expectEqualStrings("tc1", g.name(tc1.key.n));
    try testing.expectEqual(1e-3, try g.value(tc1.val.v, 0));
    const tran = try g.first(.tran);
    try testing.expectEqual(1e-6, try g.value(tran.stop.v, 0));
    try testing.expectEqual(1e-8, try g.value(tran.step.v, 0));
    try testing.expect(tran.uic);
    try testing.expectEqual(null, tran.start);
    try testing.expectEqual(null, tran.sweep);
    // A literal keeps the unit it was written with.
    try testing.expectEqual(.s, g.deck.number(tran.stop.v).?.unit.?);
}

test "an unknown key and an unknown directive are a row each, and the next statement reads" {
    // Oracle: language.md "What is checked, and when": every problem is
    // reported, a statement with a problem is skipped and the next one is
    // read; an instance's own parameters are checked when the circuit is
    // built (so `colour=` is no row here).
    var g = try read(
        \\.tran stop=1us step=10ns bogus=3
        \\.foo 1 2
        \\R1 (a b) resistor r=1k colour=red
        \\.connect a b sweep=axis(x, [1, 2])
        \\.op
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{
        .{ .code = .unknown_key, .at = "bogus" },
        .{ .code = .unknown_directive, .at = ".foo" },
        .{ .code = .sweep_not_taken, .at = "sweep" },
    });
    try testing.expectEqualStrings("tran instance connect op", try g.kinds());
    // A row's length is its token's.
    try testing.expectEqual(5, g.deck.diags.items[0].len);
    try testing.expectEqual(4, g.deck.diags.items[1].len);
}

test "blocks: an owner's statements are the rows up to its end" {
    // Oracle: language.md "Files and statements", Blocks, and "Structure"
    // (`.else` after an `.if`), by hand: rows 0 to 6 are subckt, M1, if,
    // C1, else, C1, X1.
    var g = try read(
        \\.subckt inv (in out vdd vss) wn=1um {
        \\    M1 (out in vss vss) nch w=wn
        \\    .if wn > 1um {
        \\        C1 (out vss) capacitor c=1fF
        \\    }
        \\    .else {
        \\        C1 (out vss) capacitor c=2fF
        \\    }
        \\}
        \\X1 (a b vdd 0) inv wn=2um
        \\.alter { .param corner = 2 }
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{});
    try testing.expectEqualStrings("subckt instance if instance else instance instance alter param", try g.kinds());
    try testing.expectEqualSlices(u32, &.{ 6, 2, 4, 4, 6, 6, 7, 9, 9 }, g.deck.stmts.items(.end));
    const sub = try g.first(.subckt);
    try testing.expectEqual(4, sub.ports.len);
    try testing.expectEqualStrings("vss", g.name(g.deck.item(@TypeOf(sub.ports), sub.ports, 3).n));
    try testing.expectEqual(1, sub.params.len);
    try testing.expectEqual(devices.Primitive.modelled, g.deck.instances.items(.prim)[0]);
    try testing.expectEqualStrings("nch", g.name(g.deck.instances.items(.master)[0]));
}

test "a block that does not close, a brace that closes nothing, a statement out of place" {
    // Oracle: language.md "Structure" (`.elseif` and `.else` come after an
    // `.if` or `.elseif`; `.title` once; `.alter` at the top level, and
    // only another `.alter` follows it).
    var g = try read(
        \\}
        \\.else {
        \\}
        \\.title "a"
        \\.title "b"
        \\.subckt s (a) {
        \\.alter {
        \\}
        \\}
        \\.if 1 {
        \\R1 (a b) resistor r=1
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{
        .{ .code = .stray_close, .at = "}" },
        .{ .code = .misplaced, .at = ".else" },
        .{ .code = .misplaced, .at = ".title \"b\"" },
        .{ .code = .misplaced, .at = ".alter" },
        .{ .code = .unclosed, .at = ".if" },
    });
    // The `.if` left open still owns the statement after it.
    try testing.expectEqualStrings("else title title subckt alter if instance", try g.kinds());
    try testing.expectEqual(7, g.deck.stmts.items(.end)[5]);
}

test "a statement that fails is skipped whole, and nothing after it is misread" {
    // Oracle: language.md "What is checked, and when" (a statement with a
    // problem is skipped and the next one is read) and "Files and
    // statements" (a `{ }` of settings and brackets carry a statement over
    // lines): one row per broken statement, none for the lines it spans.
    var g = try read(
        \\.model nch bsim4 type=n {
        \\    vth0 = 0.45 0.5
        \\    tox = 4n
        \\}
        \\R1 (a b) resistor r=1k
        \\.subckt bad ( {
        \\    R2 (a b) resistor r=2k
        \\}
        \\V1 (a 0) vsource wave=pwl(points=[(0, 0),
        \\    (1ns 1V),
        \\    (2ns, 0)])
        \\.op
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{
        .{ .code = .wrong_kind, .at = "0.5" },
        .{ .code = .wrong_kind, .at = "{\n    R2" },
        .{ .code = .unexpected, .at = "1V)," },
    });
    try testing.expectEqualStrings("instance instance op", try g.kinds());
}

test "values: units, whole numbers, enum words, names" {
    // Oracle: language.md "Types" (a literal's unit is its slot's or
    // none; an integer has no fraction; an enum word is one of the
    // slot's) and "Names" (a quoted name may not hold a blank).
    var g = try read(
        \\.tran stop=1V step=10ns
        \\.option itl1=2.5
        \\.option method=euler
        \\.option reltol=1m gmin=1pS temp=27C method=gear
        \\R1 ("net<3>" "a b") resistor r=1k
        \\.save type=ic level=top time=1ns
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{
        .{ .code = .wrong_unit, .at = "1V" },
        .{ .code = .fraction, .at = "2.5" },
        .{ .code = .unknown_word, .at = "euler" },
        .{ .code = .bad_quoted_name, .at = "\"a b\"" },
    });
    // The enum statement is skipped; the others read (the deck fails all the same).
    try testing.expectEqualStrings("tran option option instance save", try g.kinds());
    try testing.expectEqualStrings("net<3>", g.name(g.deck.nodes.items[0]));
    const save = try g.first(.save);
    try testing.expectEqual(.ic, save.type.?);
    try testing.expectEqual(.top, save.level.?);
}

test "probes, ranges, lists and calls as slots" {
    // Oracle: language.md "Ranges" (`lin(a, b, step=)`, `dec(a, b, n=)`,
    // a list), "Sweeps and runs" and "Checks", by hand; `.step` takes no
    // `lin` by count.
    var g = try read(
        \\.ac freq=dec(1Hz, 1GHz, n=10) sweep=axis(R1, lin(1k, 3k, step=1k))
        \\.probe v(out) i(Vdd) op(M1, gm) vdb(a, b)
        \\.step temp=lin(0, 100, n=5)
        \\.hold ref=v(clk) ref_edge=rise limit=50ps edge=fall nodes=[d]
        \\.edge ref=clk ref_edge=rise min=0 max=1ns edge=rise nodes=[q, v(qb)]
        \\.meas tran t1 = cross(v(out), 0.9, rise=last, td=1ns)
        \\.meas tran pk = max(v(out), from=1ns)
        \\.meas tran m2 = t1 * 2 + pk
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{.{ .code = .wrong_kind, .at = "lin(0, 100, n=5)" }});
    const ac = try g.first(.ac);
    const freq = g.deck.range(ac.freq.id).call.dec;
    try testing.expectEqual(1, try g.value(freq.start.v, 0));
    try testing.expectEqual(1e9, try g.value(freq.stop.v, 0));
    try testing.expectEqual(10, try g.value(freq.n.v, 0));
    const axis = ac.sweep.?.axis;
    try testing.expectEqualStrings("r1", g.name(axis.target.n));
    try testing.expectEqual(1000, try g.value(g.deck.range(axis.range.id).call.lin.step.?.v, 0));
    const probes = (try g.first(.probe)).probes;
    try testing.expectEqual(4, probes.len);
    const op = g.deck.item(@TypeOf(probes), probes, 2);
    try testing.expectEqual(.op, op.f);
    try testing.expectEqualStrings("m1", g.name(@fromBackingInt(op.a)));
    try testing.expectEqualStrings("gm", g.name(@fromBackingInt(op.b)));
    try testing.expectEqual(schema.none, g.deck.item(@TypeOf(probes), probes, 0).b);
    // `clk` alone is a node, `v(clk)` a probe.
    try testing.expect((try g.first(.hold)).ref == .a);
    const edge = try g.first(.edge);
    try testing.expect(edge.ref == .b);
    try testing.expect(g.deck.item(@TypeOf(edge.nodes), edge.nodes, 1) == .a);
    // A measurement is one call, or arithmetic over names; in a `.meas`,
    // `max` is the measurement.
    var seen: u32 = 0;
    for (g.deck.stmts.items(.kind), 0..) |k, i| {
        if (k != rows.Kind.of(.meas)) continue;
        const meas = g.deck.row(.meas, @intCast(i));
        const def = g.deck.item(@TypeOf(meas.def), meas.def, 0);
        switch (seen) {
            0 => try testing.expect(def.val.a.cross.rise.? == .a),
            1 => try testing.expect(def.val.a == .max),
            else => try testing.expect(def.val == .b),
        }
        seen += 1;
    }
    try testing.expectEqual(3, seen);
}

test "the SPICE dot words are `retired`, any other word `unknown_directive`" {
    // Oracle: language.md "Not in the language": the table's 30 dot words;
    // the two spellings this language dropped (`.espice`, `.vec`).
    // Regression 14: `.prot`, `.opts` and `.pat` were E3001.
    const words = [_][]const u8{
        "end",    "ends",      "endl",       "endif",   "enddata", "print",   "plot",    "graph", "width",        "csparam",
        "pat",    "protect",   "unprotect",  "prot",    "unprot",  "control", "endc",    "store", "temp",         "macro",
        "eom",    "parameter", "parameters", "options", "opt",     "opts",    "measure", "inc",   "osdi_include", "pre_osdi",
        "espice", "vec",
    };
    try testing.expectEqual(32, words.len);
    for (words) |w| {
        try testing.expect(statements.isRetired(w));
        var buf: [64]u8 = undefined;
        var g = try read(try std.fmt.bufPrint(&buf, ".{s} x 1\n.op\n", .{w}));
        defer g.deinit();
        try testing.expectEqual(1, g.deck.diags.items.len);
        try testing.expectEqual(Code.retired, g.deck.diags.items[0].code);
        try testing.expectEqual(0, g.deck.diags.items[0].at);
        try testing.expectEqualStrings("op", try g.kinds());
    }
    try testing.expect(statements.isRetired("END"));
    try testing.expect(!statements.isRetired("foo"));
    try testing.expect(!statements.isRetired("tran"));
    // Directives are written in lower case.
    var g = try read(".TRAN stop=1us step=1ns\n");
    defer g.deinit();
    try g.expectRows(&.{.{ .code = .unknown_directive, .at = ".TRAN" }});
}

test "the token count that sizes the tables is the number of rows read" {
    // Oracle: by hand on one deck (a word before `(` starts an instance
    // only where a statement starts: after a line end, a `{`, a `}`, and
    // first in the file); then the rows themselves: a deck of n instances
    // and n + 1 directives that reads with no problem has exactly that
    // many, for every n around the vector widths 16, 32 and 64.
    const src =
        \\R1 (a b) resistor r=1k
        \\.subckt s (a b) { C1 (a b) capacitor c=1p }
        \\.model nch bsim4 {
        \\    vth0 = 0.45
        \\}
        \\.probe v(out) i(R1)
        \\"x<1>" (a b) s
        \\
    ;
    var lexed = try lexer.lex(testing.allocator, src);
    defer lexed.deinit(testing.allocator);
    const hand = statements.count(lexed.tokens.items(.tag));
    try testing.expectEqual(3, hand.directives);
    try testing.expectEqual(3, hand.instances); // R1, C1 and "x<1>"; not `s (`, `v(`, `i(`
    try testing.expectEqual(3, hand.numbers); // 1k, 1p, 0.45
    for (0..70) |n| {
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(testing.allocator);
        for (0..n) |i| try text.print(testing.allocator, "R{d} (n{d} 0) resistor r=1\n.op\n", .{ i, i });
        try text.appendSlice(testing.allocator, ".op\n");
        var g = try read(text.items);
        defer g.deinit();
        try g.expectRows(&.{});
        var l = try lexer.lex(testing.allocator, text.items);
        defer l.deinit(testing.allocator);
        const got = statements.count(l.tokens.items(.tag));
        try testing.expectEqual(g.deck.instances.len, got.instances);
        try testing.expectEqual(g.deck.stmts.len, got.directives + got.instances);
        try testing.expectEqual(n, got.instances);
    }
}

test "a repeated key is found wherever it stands among 1,600" {
    // Oracle: construction. A model card of 1,600 distinct parameters
    // with one of them written again right after itself: the only row is
    // `repeated_key` at that second spelling, for a place before, on and
    // after every vector block boundary of the search (8, 16, 32, 64) and
    // at both ends. The search's scalar form is one compare per earlier
    // key; this is its differential test.
    const a = testing.allocator;
    for ([_]usize{ 0, 1, 7, 8, 9, 15, 16, 17, 31, 32, 33, 63, 64, 65, 1000, 1598, 1599 }) |dup| {
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(a);
        try text.appendSlice(a, ".model nch bsim4 {\n");
        for (0..1600) |i| {
            try text.print(a, "    p{d} = {d}\n", .{ i, i });
            if (i == dup) try text.print(a, "    p{d}  = 7\n", .{i});
        }
        try text.appendSlice(a, "}\n.op\n");
        var g = try read(text.items);
        defer g.deinit();
        var needle: [32]u8 = undefined;
        try g.expectRows(&.{.{ .code = .repeated_key, .at = try std.fmt.bufPrint(&needle, "p{d}  = 7", .{dup}) }});
        try testing.expectEqual(1601, (try g.first(.model)).params.len);
    }
}

test "the name pool is reserved once per file, from the instance count" {
    // Oracle: by hand. The bound is the names the pool holds plus two per
    // instance the file's tokens count (I1-intern.md, section 5): an empty
    // pool and 5 instances give 10; three names more give 13. A deck of
    // 1,000 instances on two nodes holds 1,003 names; a pool that grows on
    // demand holds them in a capacity under 2,000 (it grows by half), so a
    // capacity above the bound of 2,000 shows the reserve.
    var pool: core.InternPool = .{};
    defer pool.deinit(testing.allocator);
    const five: statements.Counts = .{ .directives = 0, .instances = 5, .numbers = 0 };
    try testing.expectEqual(10, statements.nameBound(&pool, five));
    for ([_][]const u8{ "a", "b", "c" }) |name| _ = try pool.intern(testing.allocator, name);
    try testing.expectEqual(13, statements.nameBound(&pool, five));

    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(testing.allocator);
    for (0..1000) |i| try text.print(testing.allocator, "R{d} (a b) resistor r=1\n", .{i});
    var g = try read(text.items);
    defer g.deinit();
    try g.expectRows(&.{});
    try testing.expectEqual(1000, g.deck.instances.len);
    try testing.expect(g.deck.names.offs.capacity > 2000);
}
