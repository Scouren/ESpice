//! Tests of the elaborator's entry, `elaborate`: what the `.option`
//! statements and the title put into `core.Plan`, `core.Design` and
//! `core.Report`; the stages it runs, the operating points it plans and
//! the first statement no stage reads yet. Oracles: the language twins
//! of four docs examples against the old front end's defaults, derived
//! by hand (no recorded dump holds a docs deck: the goldens under
//! zig-out/session-keep hold hashes of the corpus only);
//! docs/using/language.md "Options" by hand; each deck's text by hand
//! over the device table `testing.fakes`; std.testing's failing
//! allocator. Run from the top of the worktree: the twins are read from
//! `tests/lang/examples/`.

const std = @import("std");
const testing = std.testing;
const core = @import("core");
const esp = @import("../esp/root.zig");
const rows = @import("../esp/rows.zig");
const read = @import("../esp/testing.zig").read;
const elab = @import("root.zig");
const fakes = @import("testing.zig").fakes;

test "the docs twins `divider`, `rc_ic`, `include_lib`: the plan starts from the defaults" {
    // Oracle: the old front end, by hand. None of the three legacy decks
    // (docs/examples/divider.sp, rc_ic.sp, include_lib.sp with models.lib
    // and divider.inc) has an `.options` or a `.temp` card, so the old
    // fold returns `DeckOptions{}` (Jobs/analysis_options.zig:143) and
    // `deck_tol`, `deck_temp`, `deck_method` (Jobs.zig:394-396) are the
    // tolerances of core/numerics.zig:113-136, no temperature and no
    // method. The twins have no `.option` either. The numbers are
    // language.md "Options", Default column, typed by hand; the titles
    // are the twins' first lines. KNOWN GAP (E7): include_lib's `D1 (a 0)
    // dlib` instances a `.model`, which is `unknown_master` until models
    // are read; its row goes when they are. The plan's defaults are set
    // before any stage that can refuse a statement.
    const twins = [_]struct { []const u8, []const u8, []const core.diag.Code }{
        .{ "divider.esp", "Voltage divider", &.{} },
        .{ "rc_ic.esp", "Capacitor discharge from an initial condition", &.{} },
        .{ "include_lib.esp", "Diode forward voltage from a library corner", &.{.unknown_master} },
    };
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for (twins) |twin| {
        const path = try std.fmt.allocPrint(a, "tests/lang/examples/{s}", .{twin[0]});
        var deck = try esp.parse(a, testing.io, .{ .path = path });
        try testing.expectEqual(0, deck.diags.items.len);
        const e = try elab.elaborate(a, &deck, &fakes);
        try testing.expectEqual(twin[2].len, e.diags.len);
        for (twin[2], e.diags) |code, d| try testing.expectEqual(code, d.code);
        const tol = e.plan.defaults.tol;
        try testing.expectEqual(1e-3, tol.reltol);
        try testing.expectEqual(1e-12, tol.abstol);
        try testing.expectEqual(1e-6, tol.vntol);
        try testing.expectEqual(1e-12, tol.gmin);
        try testing.expectEqual(1e-14, tol.chgtol);
        try testing.expectEqual(7, tol.trtol);
        try testing.expectEqual(100, tol.itl1);
        try testing.expectEqual(50, tol.itl2);
        try testing.expectEqual(10, tol.itl4);
        try testing.expectEqual(null, tol.dv);
        try testing.expectEqual(null, e.plan.defaults.temp_c);
        try testing.expectEqual(null, e.plan.defaults.method);
        try testing.expectEqual(27, e.design.tnom_c);
        try testing.expectEqual(null, e.report.temp_c);
        try testing.expectEqual(1, e.report.em_recovery);
        try testing.expectEqual(null, e.report.emir_file);
        try testing.expectEqual(5, e.report.soa.max_warns);
        try testing.expectEqualStrings(twin[1], e.report.title);
    }
}

test "an option lands in the plan, the design and the report" {
    // Oracle: language.md "Options", by hand: the example of line 563
    // (`.option reltol=1e-4 method=gear temp=27C`) and the rows `tnom`,
    // `em_recovery`, `soa`, `maxwarns`, `emirfile` of the table. The
    // report's SOA line cap is `maxwarns` only under `soa`, else the
    // default 5 (the old path: Jobs.zig:414).
    var g = try read(
        \\.title "options"
        \\.option reltol=1e-4 method=gear temp=27C
        \\.option tnom=25C em_recovery=2 soa maxwarns=9 emirfile="e.json"
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{});
    const e = try elab.elaborate(g.arena.allocator(), &g.deck, &fakes);
    try testing.expectEqual(0, e.diags.len);
    try testing.expectEqual(1e-4, e.plan.defaults.tol.reltol);
    try testing.expectEqual(core.query.Method.gear_2, e.plan.defaults.method.?);
    try testing.expectEqual(27, e.plan.defaults.temp_c.?);
    try testing.expectEqual(27, e.report.temp_c.?);
    try testing.expectEqual(25, e.design.tnom_c);
    try testing.expectEqual(2, e.report.em_recovery);
    try testing.expectEqual(9, e.report.soa.max_warns);
    try testing.expectEqualStrings("e.json", e.report.emir_file.?);
    try testing.expectEqualStrings("options", e.report.title);
    var h = try read(".option maxwarns=9\n");
    defer h.deinit();
    try h.expectRows(&.{});
    const quiet = try elab.elaborate(h.arena.allocator(), &h.deck, &fakes);
    try testing.expectEqual(5, quiet.report.soa.max_warns);
}

test "a problem found while elaborating is a row, and the deck does not simulate" {
    // Oracle: by hand: nothing defines `corner`, so the one row is
    // `undefined_name` (core/diag.zig:164) and `hasError` says the deck
    // does not simulate.
    var g = try read(".op\n.if corner { .op }\n");
    defer g.deinit();
    try g.expectRows(&.{});
    const e = try elab.elaborate(g.arena.allocator(), &g.deck, &fakes);
    try testing.expectEqual(1, e.diags.len);
    try testing.expectEqual(core.diag.Code.undefined_name, e.diags[0].code);
    try testing.expect(core.diag.hasError(e.diags));
}

test "an allocation failure anywhere is OutOfMemory, with nothing leaked" {
    // Oracle: std.testing.checkAllAllocationFailures over a deck that
    // takes every path of the walk: a kept arm, a section read through
    // `.lib`, a definition, a global, an option of each kind, a row; and
    // over one that takes every stage: a subcircuit, a source, two
    // operating points and a statement no stage reads yet.
    const S = struct {
        fn run(gpa: std.mem.Allocator, src: []const u8, want: usize) !void {
            var arena: std.heap.ArenaAllocator = .init(gpa);
            defer arena.deinit();
            var deck = try esp.parse(arena.allocator(), testing.io, .{ .path = "deck.esp", .bytes = src });
            try testing.expectEqual(0, deck.diags.items.len);
            const e = try elab.elaborate(arena.allocator(), &deck, &fakes);
            try testing.expectEqual(want, e.diags.len);
        }
    };
    const src =
        \\.title "a \"b\""
        \\.if 1 + 1 == 2 { .lib "deck.esp" tt }
        \\.section tt {
        \\    .model dmod diode is=1e-14
        \\    .global vdd
        \\}
        \\.option reltol=2*1e-4 itl1=7 method=gear emirfile="a\\b" soa
        \\.option trtol=nosuch
        \\
    ;
    try testing.checkAllAllocationFailures(testing.allocator, S.run, .{ src, 1 });
    const stages =
        \\.subckt s (p) a=1 { R1 (p 0) resistor r=a }
        \\V1 (n 0) vsource dc=1V
        \\X1 (n) s a=2
        \\.op
        \\.op
        \\.tran stop=1ms step=1us
        \\
    ;
    try testing.checkAllAllocationFailures(testing.allocator, S.run, .{ stages, 0 });
}

test "the docs twin `divider` elaborates end to end: its design, every statement read, one operating point" {
    // Oracle: the twin's text (tests/lang/examples/divider.esp) by hand.
    // Its statements are .title 0, V1 1, R1 2, R2 3, .op 4. The table
    // `fakes` has the resistor at row 0 and the vsource at row 4, so the
    // batches are r1, r2, then v1, and their writes run r1's r=1k (1000),
    // r2's r=3k (3000), then V1's dc=10V (10). Every statement is one a
    // stage reads. The one `.op` is an operating point at the deck's
    // tolerances, the defaults: the twin has no `.option`. `Tolerances{}`
    // is also the query's own start value, so only "each `.op` is one
    // operating point at the deck's tolerances" can fail on the copy.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var deck = try esp.parse(a, testing.io, .{ .path = "tests/lang/examples/divider.esp" });
    try testing.expectEqual(0, deck.diags.items.len);
    const e = try elab.elaborate(a, &deck, &fakes);
    try testing.expectEqual(0, e.diags.len);
    try testing.expectEqual(rows.none, e.unread);
    try testing.expectEqual(3, e.design.node_names.len);
    try testing.expectEqual(2, e.design.batches.len);
    try testing.expectEqualSlices(u32, &.{ 2, 3 }, e.stmts[0]);
    try testing.expectEqualSlices(u32, &.{1}, e.stmts[1]);
    try testing.expectEqualSlices(f64, &.{ 1000, 3000, 10 }, e.design.value);
    try testing.expectEqual(1, e.plan.queries.len);
    try testing.expectEqual(core.numerics.Tolerances{}, e.plan.queries[0].op.tol);
}

test "each `.op` is one operating point at the deck's tolerances" {
    // Oracle: language.md "Options" by hand: `.option reltol=1e-4` sets
    // the tolerance every query starts from (the old path copies the
    // deck's tolerances into each query: Jobs/analysis_options.zig
    // `applyDeckOptions`); two `.op` statements are two operating points.
    var g = try read(".option reltol=1e-4\nR1 (a 0) resistor r=1\n.op\n.op\n");
    defer g.deinit();
    try g.expectRows(&.{});
    const e = try elab.elaborate(g.arena.allocator(), &g.deck, &fakes);
    try testing.expectEqual(0, e.diags.len);
    try testing.expectEqual(2, e.plan.queries.len);
    for (e.plan.queries) |q| try testing.expectEqual(1e-4, q.op.tol.reltol);
}

test "the first statement no stage reads yet is `unread`; a deck of statements the stages read has none" {
    // Oracle: by hand, each deck against the list `Elaborated.unread`
    // gives. The first reads all through: a source's `dc`, `wave`, `ac`
    // and a voltage source's `distof1`, an instance's `m` and a plain
    // `.tran` are read; so is a port, `port z0 hblin_h hblin_s` (E6c). A
    // `.tran` with `uic`, an `.option` a transient
    // reads that no stage reads yet (`xmu`), an `.op` at a time, a
    // current source's `distof1=`, a capacitor's or
    // an inductor's `ic=`, a line and `.ic` are not; a current-controlled
    // source and a mutual inductance are read (E6b-1), and a behavioural
    // expression (E6b-2b); the top level is
    // looked at before the subcircuits' bodies, so the inductor inside `s`
    // is found after X1, which is read. In the docs twins rc_lowpass and
    // opamp_subckt the sources are read now (`testing.sources` has the
    // wave's fields), and the first statement not read is an analysis.
    const cases = [_][2][]const u8{
        .{ "R1 (a 0) resistor r=1\nV1 (a 0) vsource dc=1V ac=1 distof1=0.5\nI1 (0 a) isource dc=1mA m=2\n.tran stop=1ms step=1us\n.op\n", "" },
        .{ "R1 (a 0) resistor r=1\n.tran stop=1ms step=1us uic\n.op\n", ".tran" },
        .{ ".option xmu=0.4\nR1 (a 0) resistor r=1\n", ".option" },
        .{ "R1 (a 0) resistor r=1\nI1 (0 a) isource dc=1mA distof1=0.5\n", "I1" },
        .{ "R1 (a 0) resistor r=1\n.op at=[1ms]\n", ".op at" },
        .{ "R1 (a 0) resistor r=1\nV1 (a 0) vsource dc=1V port=1 z0=50Ohm hblin_h=1 hblin_s=-1\n", "" },
        .{ "C1 (a 0) capacitor c=1nF ic=1V\nR1 (a 0) resistor r=1\n", "C1" },
        .{ ".subckt s (p) { L1 (p 0) inductor l=1 ic=1mA }\nX1 (a) s\nR1 (a 0) resistor r=1\n", "L1" },
        .{ "T1 (a 0 b 0) tline z0=50 td=1ns\nR1 (a 0) resistor r=1\n", "T1" },
        .{ "V1 (a 0) vsource dc=1V\nR1 (a 0) resistor r=1\nF1 (b 0) cccs gain=1 probe=V1\nH1 (b 0) ccvs r=1 probe=V1\nL1 (a c) inductor l=1\nL2 (c 0) inductor l=1\nK1 () mutual k=0.5 inductors=[L1, L2]\n", "" },
        .{ "R1 (a 0) resistor r=1\n.ic v(a)=1V\n", ".ic" },
        .{ "R1 (a 0) resistor r=1\nB1 (o 0) bsource v=v(a)*2\n", "" },
    };
    for (cases) |case| {
        var g = try read(case[0]);
        defer g.deinit();
        try g.expectRows(&.{});
        const e = try elab.elaborate(g.arena.allocator(), &g.deck, &fakes);
        try testing.expectEqual(0, e.diags.len);
        if (case[1].len == 0) {
            try testing.expectEqual(rows.none, e.unread);
        } else {
            try testing.expect(e.unread != rows.none);
            try testing.expectEqual(std.mem.find(u8, case[0], case[1]).?, g.deck.stmts.items(.at)[e.unread]);
        }
    }
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][2][]const u8{ .{ "rc_lowpass.esp", ".ac freq" }, .{ "opamp_subckt.esp", ".tf out" } }) |twin| {
        const path = try std.fmt.allocPrint(a, "tests/lang/examples/{s}", .{twin[0]});
        var deck = try esp.parse(a, testing.io, .{ .path = path });
        const e = try elab.elaborate(a, &deck, &@import("testing.zig").sources);
        try testing.expectEqual(0, e.diags.len);
        try testing.expectEqual(std.mem.find(u8, deck.files.items(.bytes)[0], twin[1]).?, deck.stmts.items(.at)[e.unread]);
    }
}
