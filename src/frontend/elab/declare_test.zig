//! Tests of the elaborator's `declare`, through the reader's `parse` on a
//! deck's bytes. Oracles: docs/using/language.md read by hand ("Structure",
//! "Files", "Options": each test cites its lines); the titles of the codes
//! in core/diag.zig; the ranges of the old option reader
//! (src/frontend/Jobs/analysis_options.zig, cited by line); a problem's
//! place found by searching the deck's text, never by running the walk;
//! named caps (`declare.include_depth_max`). Codes, names and statement
//! rows are pinned, never message text. A deck given as bytes stands for
//! the path `deck.esp`, so a statement that names "deck.esp" reads the
//! deck itself and no test here needs a file on disk.

const std = @import("std");
const testing = std.testing;
const core = @import("core");
const rows = @import("../esp/rows.zig");
const esp = @import("../esp/root.zig");
const read = @import("../esp/testing.zig").read;
const declare = @import("declare.zig");
const Declared = declare.Declared;

// ---- private ----

/// `d.order` as words: an instance's name, a `.model`'s or a `.subckt`'s
/// name, any other directive's word.
fn order(a: std.mem.Allocator, deck: *const rows.Deck, d: Declared) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (d.order, 0..) |s, i| {
        if (i > 0) try out.append(a, ' ');
        const kind = deck.stmts.items(.kind)[s];
        if (kind == .instance) {
            try out.appendSlice(a, deck.names.str(deck.instances.items(.name)[deck.stmts.items(.row)[s]]));
        } else if (kind == rows.Kind.of(.model)) {
            try out.appendSlice(a, deck.names.str(deck.row(.model, s).name.n));
        } else if (kind == rows.Kind.of(.subckt)) {
            try out.appendSlice(a, deck.names.str(deck.row(.subckt, s).name.n));
        } else try out.print(a, "{t}", .{kind.directive().?});
    }
    return out.items;
}

/// The problems as `code@file:offset:name`, one per line; the name is the
/// row's `arg`, empty for 0.
fn problems(a: std.mem.Allocator, deck: *const rows.Deck, diags: []const core.Diag) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (diags) |x| try out.print(a, "{t}@{d}:{d}:{s}\n", .{ x.code, @backingInt(x.file), x.at, if (x.arg == 0) "" else deck.names.str(@fromBackingInt(x.arg)) });
    return out.items;
}

/// The byte offset of `needle`'s first place in `src`.
fn offset(src: []const u8, needle: []const u8) usize {
    return std.mem.find(u8, src, needle).?;
}

test "the kept arm of an `.if` chain stands in place, and no later condition is read" {
    // Oracle: language.md "Structure" (lines 502-504), by hand: `.if`
    // keeps its block when the condition is nonzero; `.elseif` is tried
    // when none before it held; `.else` is kept when no condition held.
    // 0 is false, so R1 goes; 2 > 1 is 1, so R2 and, inside, R3 stay and
    // R4 goes; the chain is decided, so `nosuch` is never read (no row)
    // and R5, R6 go; 1 - 1 is 0, so R7 goes and R8 stays.
    var g = try read(
        \\R0 (a 0) resistor r=1
        \\.if 0 {
        \\    R1 (a 0) resistor r=1
        \\}
        \\.elseif 2 > 1 {
        \\    R2 (a 0) resistor r=1
        \\    .if 1 { R3 (a 0) resistor r=1 }
        \\    .else { R4 (a 0) resistor r=1 }
        \\}
        \\.elseif nosuch {
        \\    R5 (a 0) resistor r=1
        \\}
        \\.else {
        \\    R6 (a 0) resistor r=1
        \\}
        \\.if 1 - 1 { R7 (a 0) resistor r=1 }
        \\.else { R8 (a 0) resistor r=1 }
        \\.op
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{});
    const a = g.arena.allocator();
    const d = try declare.declare(a, &g.deck);
    try testing.expectEqualStrings("r0 r2 r3 r8 op", try order(a, &g.deck, d));
    try testing.expectEqualStrings("", try problems(a, &g.deck, d.diags));
    // Every kept statement stands in the deck's own file.
    for (d.order_file) |f| try testing.expectEqual(core.diag.FileId.top, f);
}

test "a condition that is no constant is one row, and its arm is not kept" {
    // Oracle: by hand. Nothing defines `corner`: `undefined_name`
    // (core/diag.zig:164, "a name nothing defines") at the `.if`, the
    // name its `arg`. 0/0 has no value: `not_a_number` (:165). Neither
    // arm is kept, so each `.else` is. Places by searching the text.
    const src =
        \\R0 (a 0) resistor r=1
        \\.if corner == 1 { R1 (a 0) resistor r=1 }
        \\.else { R2 (a 0) resistor r=1 }
        \\.if 0/0 { R3 (a 0) resistor r=1 }
        \\.else { R4 (a 0) resistor r=1 }
        \\.if corner { R5 (a 0) resistor r=1 }
        \\
    ;
    var g = try read(src);
    defer g.deinit();
    try g.expectRows(&.{});
    const a = g.arena.allocator();
    const d = try declare.declare(a, &g.deck);
    try testing.expectEqualStrings("r0 r2 r4", try order(a, &g.deck, d));
    const want = try std.fmt.allocPrint(a, "undefined_name@0:{d}:corner\nnot_a_number@0:{d}:\nundefined_name@0:{d}:corner\n", .{ offset(src, ".if corner =="), offset(src, ".if 0/0"), offset(src, ".if corner {") });
    try testing.expectEqualStrings(want, try problems(a, &g.deck, d.diags));
}

test "`.lib` reads the one section it names, in place; a `.section` alone reads nothing" {
    // Oracle: language.md "Files" (lines 527-528), by hand: `.lib file
    // section` reads one section of a library, `.section` only defines
    // one. The deck is its own library: `ff` holds m2 and reads `tt`,
    // which holds m1, so the order is R0, m2, m1, R9, and neither section
    // is read where it is written. The statements, counted by hand: 0 R0,
    // 1 .lib, 2 R9, 3 .section tt, 4 m1, 5 .section ff, 6 m2, 7 .lib.
    var g = try read(
        \\R0 (a 0) resistor r=1
        \\.lib "deck.esp" ff
        \\R9 (a 0) resistor r=1
        \\.section tt {
        \\    .model m1 diode is=1e-14
        \\}
        \\.section ff {
        \\    .model m2 diode is=5e-15
        \\    .lib "deck.esp" tt
        \\}
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{});
    const a = g.arena.allocator();
    const d = try declare.declare(a, &g.deck);
    try testing.expectEqualStrings("r0 m2 m1 r9", try order(a, &g.deck, d));
    try testing.expectEqualSlices(u32, &.{ 0, 6, 4, 2 }, d.order);
    try testing.expectEqualStrings("", try problems(a, &g.deck, d.diags));
}

test "a section the file does not define, and one it defines twice" {
    // Oracle: the codes' titles (core/diag.zig:170-171): 5010 "a library
    // section the file does not define" at the `.lib` that names it, 5011
    // "a library section defined twice" at the second definition; the
    // first definition is the one read (R1). Places by searching the text.
    const src =
        \\R0 (a 0) resistor r=1
        \\.lib "deck.esp" zz
        \\.lib "deck.esp" tt
        \\.section tt { R1 (a 0) resistor r=1 }
        \\.section tt { R2 (a 0) resistor r=1 }
        \\
    ;
    var g = try read(src);
    defer g.deinit();
    try g.expectRows(&.{});
    const a = g.arena.allocator();
    const d = try declare.declare(a, &g.deck);
    try testing.expectEqualStrings("r0 r1", try order(a, &g.deck, d));
    const want = try std.fmt.allocPrint(a, "section_not_found@0:{d}:zz\nduplicate_section@0:{d}:tt\n", .{ offset(src, ".lib \"deck.esp\" zz"), std.mem.findLast(u8, src, ".section tt").? });
    try testing.expectEqualStrings(want, try problems(a, &g.deck, d.diags));
}

test "a file that reads itself is one row where the loop closes" {
    // Oracle: by hand: the deck is open when its `.include` names it, so
    // that statement is `include_too_deep` (core/diag.zig:172; the old
    // reader's IncludeDepthExceeded, "usually a file including itself",
    // docs/using/diagnostics.md:25) and opens nothing: R0 and `.op` are
    // kept once. The same for a section that reads itself.
    const src =
        \\R0 (a 0) resistor r=1
        \\.include "deck.esp"
        \\.lib "deck.esp" tt
        \\.section tt {
        \\    R1 (a 0) resistor r=1
        \\    .lib "deck.esp" tt
        \\}
        \\.op
        \\
    ;
    var g = try read(src);
    defer g.deinit();
    try g.expectRows(&.{});
    const a = g.arena.allocator();
    const d = try declare.declare(a, &g.deck);
    try testing.expectEqualStrings("r0 r1 op", try order(a, &g.deck, d));
    const want = try std.fmt.allocPrint(a, "include_too_deep@0:{d}:\ninclude_too_deep@0:{d}:\n", .{ offset(src, ".include"), std.mem.findLast(u8, src, ".lib \"deck.esp\" tt").? });
    try testing.expectEqualStrings(want, try problems(a, &g.deck, d.diags));
}

test "includes nest 32 levels and no deeper" {
    // Oracle: the named cap, both sides. A chain of sections, each
    // reading the next: `.lib s1` opens level 1, and the `.lib` inside
    // section k opens level k + 1. With 32 sections the last one, at
    // level 32, holds R1: R1 is kept and there is no row. With 33, the
    // `.lib` inside section 32 would open level 33: one `include_too_deep`
    // there, and R1 is not reached.
    try testing.expectEqual(32, declare.include_depth_max);
    for ([_]u32{ 32, 33 }) |n| {
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(testing.allocator);
        try text.appendSlice(testing.allocator, ".lib \"deck.esp\" s1\n");
        for (1..n) |k| try text.print(testing.allocator, ".section s{d} {{ .lib \"deck.esp\" s{d} }}\n", .{ k, k + 1 });
        try text.print(testing.allocator, ".section s{d} {{ R1 (a 0) resistor r=1 }}\n", .{n});
        var g = try read(text.items);
        defer g.deinit();
        try g.expectRows(&.{});
        const a = g.arena.allocator();
        const d = try declare.declare(a, &g.deck);
        if (n == 32) {
            try testing.expectEqualStrings("r1", try order(a, &g.deck, d));
            try testing.expectEqualStrings("", try problems(a, &g.deck, d.diags));
        } else {
            try testing.expectEqualStrings("", try order(a, &g.deck, d));
            const want = try std.fmt.allocPrint(a, "include_too_deep@0:{d}:\n", .{offset(text.items, ".lib \"deck.esp\" s33")});
            try testing.expectEqualStrings(want, try problems(a, &g.deck, d.diags));
        }
    }
}

test "the statement that defines a master, a function and a global net" {
    // Oracle: by hand. The statements in file order: 0 R0, 1 .subckt inv,
    // 2 its R1, 3 .model dmod, 4 .func par, 5 .global, 6 .model inv,
    // 7 .subckt dmod, 8 its R2, 9 .func par, 10 .title. A name defined a
    // second time is `duplicate_name` (core/diag.zig:151, "a name used
    // twice in one block") at the second statement, and the first one
    // stays the definition. A block owner is one row of the order; its
    // block is not entered (no R1, no R2). language.md "Instances" (line
    // 218: a master is a `.model` or a `.subckt`), "Structure" (`.global`).
    const src =
        \\R0 (a 0) resistor r=1
        \\.subckt inv (in out) { R1 (in out) resistor r=1 }
        \\.model dmod diode is=1e-14
        \\.func par(x, y) = x*y/(x + y)
        \\.global vdd vss
        \\.model inv diode
        \\.subckt dmod (p n) { R2 (p n) resistor r=1 }
        \\.func par(x) = x
        \\.title "a \"quoted\" title"
        \\
    ;
    var g = try read(src);
    defer g.deinit();
    try g.expectRows(&.{});
    const a = g.arena.allocator();
    const d = try declare.declare(a, &g.deck);
    try testing.expectEqualStrings("r0 inv dmod func global inv dmod func title", try order(a, &g.deck, d));
    try testing.expectEqualSlices(u32, &.{ 0, 1, 3, 4, 5, 6, 7, 9, 10 }, d.order);
    const names = &g.deck.names;
    try testing.expectEqual(1, d.master[names.find("inv").?.index()]);
    try testing.expectEqual(3, d.master[names.find("dmod").?.index()]);
    try testing.expectEqual(4, d.func[names.find("par").?.index()]);
    try testing.expectEqual(rows.none, d.master[names.find("par").?.index()]);
    try testing.expectEqual(rows.none, d.func[names.find("inv").?.index()]);
    try testing.expectEqual(rows.none, d.master[names.find("r0").?.index()]);
    try testing.expect(d.global[names.find("vdd").?.index()]);
    try testing.expect(d.global[names.find("vss").?.index()]);
    try testing.expect(!d.global[names.find("a").?.index()]);
    // One entry per name of the deck.
    try testing.expectEqual(names.offs.items.len - 1, d.master.len);
    try testing.expectEqual(d.master.len, d.func.len);
    try testing.expectEqual(d.master.len, d.global.len);
    try testing.expectEqualStrings("a \"quoted\" title", d.title);
    const want = try std.fmt.allocPrint(a, "duplicate_name@0:{d}:inv\nduplicate_name@0:{d}:dmod\nduplicate_name@0:{d}:par\n", .{ offset(src, ".model inv"), offset(src, ".subckt dmod"), offset(src, ".func par(x) =") });
    try testing.expectEqualStrings(want, try problems(a, &g.deck, d.diags));
}

test "every other statement keeps its place; a block owner is one row" {
    // Oracle: language.md "Files" (`.hdl`, `.verilog`, `.alter`) and
    // "Structure" (`.connect`), by hand: none of them is followed by the
    // walk, so each is a row of the order where it stands, and the
    // `.param` inside the `.alter` block is no row.
    var g = try read(
        \\.hdl "m.va"
        \\.connect a b
        \\.verilog "d.v"
        \\R0 (a 0) resistor r=1
        \\.op
        \\.alter { .param x = 2 }
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{});
    const a = g.arena.allocator();
    const d = try declare.declare(a, &g.deck);
    try testing.expectEqualStrings("hdl connect verilog r0 op alter", try order(a, &g.deck, d));
    try testing.expectEqualStrings("", try problems(a, &g.deck, d.diags));
}

test "`.option` statements fold key by key, a later one winning" {
    // Oracle: language.md "Options": the example of line 563 and the
    // table of lines 568-599, by hand; a prefix's factor from "Numbers
    // and units" (p 1e-12, u 1e-6); `gear` is Gear of order 2
    // (Jobs/analysis_options.zig:142). Every mantissa is a power of two,
    // so the reader's mantissa times ten-to-the-exponent is the literal
    // written here to the last bit. reltol is given twice: 2e-4 wins.
    var g = try read(
        \\.option reltol=1e-4 method=gear temp=27C
        \\.option abstol=2pA vntol=4uV chgtol=2e-15 gmin=8pS trtol=8 dv=2V
        \\.option itl1=101 itl2=51 itl4=11 tnom=25C em_recovery=2 maxwarns=9 soa emirfile="out \"x\".json"
        \\.option reltol=2e-4
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{});
    const a = g.arena.allocator();
    const d = try declare.declare(a, &g.deck);
    try testing.expectEqualStrings("", try problems(a, &g.deck, d.diags));
    try testing.expectEqualStrings("option option option option", try order(a, &g.deck, d));
    const o = d.options;
    const tol = o.defaults.tol;
    try testing.expectEqual(2e-4, tol.reltol);
    try testing.expectEqual(2e-12, tol.abstol);
    try testing.expectEqual(4e-6, tol.vntol);
    try testing.expectEqual(2e-15, tol.chgtol);
    try testing.expectEqual(8e-12, tol.gmin);
    try testing.expectEqual(8, tol.trtol);
    try testing.expectEqual(2, tol.dv.?);
    try testing.expectEqual(101, tol.itl1);
    try testing.expectEqual(51, tol.itl2);
    try testing.expectEqual(11, tol.itl4);
    try testing.expectEqual(27, o.defaults.temp_c.?);
    try testing.expectEqual(core.query.Method.gear_2, o.defaults.method.?);
    try testing.expectEqual(25, o.tnom_c);
    try testing.expectEqual(2, o.em_recovery);
    try testing.expectEqual(9, o.max_warns);
    try testing.expect(o.soa);
    try testing.expectEqualStrings("out \"x\".json", o.emir_file.?);
}

test "a deck with no `.option` has the guide's defaults" {
    // Oracle: language.md "Options", the table's Default column (lines
    // 570-582, 593, 596), typed by hand; they are also the old reader's
    // (`DeckOptions{}`, Jobs/analysis_options.zig:143, over
    // core/numerics.zig:113-136).
    var g = try read(".op\n");
    defer g.deinit();
    const a = g.arena.allocator();
    const o = (try declare.declare(a, &g.deck)).options;
    const tol = o.defaults.tol;
    try testing.expectEqual(1e-3, tol.reltol);
    try testing.expectEqual(1e-12, tol.abstol);
    try testing.expectEqual(1e-6, tol.vntol);
    try testing.expectEqual(1e-14, tol.chgtol);
    try testing.expectEqual(1e-12, tol.gmin);
    try testing.expectEqual(100, tol.itl1);
    try testing.expectEqual(50, tol.itl2);
    try testing.expectEqual(10, tol.itl4);
    try testing.expectEqual(null, tol.dv);
    try testing.expectEqual(7, tol.trtol);
    try testing.expectEqual(null, o.defaults.temp_c);
    try testing.expectEqual(null, o.defaults.method);
    try testing.expectEqual(27, o.tnom_c);
    try testing.expectEqual(1, o.em_recovery);
    try testing.expectEqual(5, o.max_warns);
    try testing.expect(!o.soa);
    try testing.expectEqual(null, o.emir_file);
}

test "an option outside its range is one row and changes nothing" {
    // Oracle: the old option reader's ranges, each by its line of
    // src/frontend/Jobs/analysis_options.zig: reltol and trtol above 0
    // (254-257); an iteration limit from 1 to 65535 (225-226); a
    // temperature above -273.15 (221-222); abstol, vntol, gmin, chgtol
    // at or above 0 (262-264), so 0 is taken; maxord at least 1
    // (235-236); a whole-number option is rounded to the nearest
    // (213-218), so 3/2 is 2. The row is `out_of_range`
    // (core/diag.zig:177) at the statement; a value that reads a name
    // nothing defines is `undefined_name` with the name. Places by
    // searching the text.
    const src =
        \\R0 (a 0) resistor r=1
        \\.option reltol=0
        \\.option itl1=0
        \\.option itl2=65536
        \\.option temp=-300C
        \\.option abstol=-1pA
        \\.option maxord=0
        \\.option trtol=rt
        \\.option abstol=0 itl4=65535 itl2=3/2 temp=-273C
        \\
    ;
    var g = try read(src);
    defer g.deinit();
    try g.expectRows(&.{});
    const a = g.arena.allocator();
    const d = try declare.declare(a, &g.deck);
    const want = try std.fmt.allocPrint(a, "out_of_range@0:{d}:\nout_of_range@0:{d}:\nout_of_range@0:{d}:\nout_of_range@0:{d}:\nout_of_range@0:{d}:\nout_of_range@0:{d}:\nundefined_name@0:{d}:rt\n", .{ offset(src, ".option reltol=0"), offset(src, ".option itl1=0"), offset(src, ".option itl2=65536"), offset(src, ".option temp=-300C"), offset(src, ".option abstol=-1pA"), offset(src, ".option maxord=0"), offset(src, ".option trtol=rt") });
    try testing.expectEqualStrings(want, try problems(a, &g.deck, d.diags));
    const tol = d.options.defaults.tol;
    try testing.expectEqual(1e-3, tol.reltol);
    try testing.expectEqual(100, tol.itl1);
    try testing.expectEqual(7, tol.trtol);
    try testing.expectEqual(0, tol.abstol);
    try testing.expectEqual(65535, tol.itl4);
    try testing.expectEqual(2, tol.itl2);
    try testing.expectEqual(-273, d.options.defaults.temp_c.?);
    try testing.expectEqual(null, d.options.defaults.method);
}

test "maxord 1 is backward Euler whatever the method, wherever it stands" {
    // Oracle: a recorded expectation of the old front end, its deck
    // re-spelled: src/frontend/tests/prepared.zig:504 (`.options temp=85
    // reltol=1e-5 method=gear maxord=1`) expects temp 85 (:519), reltol
    // 1e-5 (:520) and backward Euler (:545). The rule is applied after
    // every statement (Jobs/analysis_options.zig:283), so a `method`
    // given later does not undo it; maxord 2 leaves the method alone.
    var g = try read(
        \\.option temp=85C reltol=1e-5 method=gear maxord=1
        \\.option method=trap
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{});
    const a = g.arena.allocator();
    const one = (try declare.declare(a, &g.deck)).options.defaults;
    try testing.expectEqual(85, one.temp_c.?);
    try testing.expectEqual(1e-5, one.tol.reltol);
    try testing.expectEqual(core.query.Method.backward_euler, one.method.?);
    var h = try read(".option method=trap maxord=2\n");
    defer h.deinit();
    try h.expectRows(&.{});
    const two = (try declare.declare(h.arena.allocator(), &h.deck)).options.defaults;
    try testing.expectEqual(core.query.Method.trapezoidal, two.method.?);
}

test "the docs twin `include_lib`: the section `slow` and the included subcircuit, in place" {
    // Oracle: the twin's own text, by hand (tests/lang/examples/
    // include_lib.esp, models.esp.lib, divider.esp.inc). The files in the
    // order first named: 0 the deck, 1 the library, 2 the include. The
    // deck's `.lib` names `slow`, the second section of the library,
    // whose statements are: section typ, its model, section slow, its
    // model. So the master `dlib` is the library's fourth statement, and
    // the order is the title, that model, the subcircuit, I1, D1, X1, .op.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const deck = try esp.parse(a, testing.io, .{ .path = "tests/lang/examples/include_lib.esp" });
    try testing.expectEqual(0, deck.diags.items.len);
    try testing.expectEqual(3, deck.files.len);
    const d = try declare.declare(a, &deck);
    try testing.expectEqualStrings("", try problems(a, &deck, d.diags));
    try testing.expectEqualStrings("title dlib divider i1 d1 x1 op", try order(a, &deck, d));
    const lib_first = deck.files.items(.first)[1];
    try testing.expectEqual(lib_first + 3, d.master[deck.names.find("dlib").?.index()]);
    try testing.expectEqual(deck.files.items(.first)[2], d.master[deck.names.find("divider").?.index()]);
    try testing.expectEqualSlices(core.diag.FileId, &.{ .top, @fromBackingInt(1), @fromBackingInt(2), .top, .top, .top, .top }, d.order_file);
    try testing.expectEqualStrings("Diode forward voltage from a library corner", d.title);
}
