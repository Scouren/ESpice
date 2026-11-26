//! Tests of the elaborator's entry, `elaborate`: what the `.option`
//! statements and the title put into `core.Plan`, `core.Design` and
//! `core.Report`. Oracles: the language twins of three docs examples
//! against the old front end's defaults, derived by hand (no recorded
//! dump holds a docs deck: the goldens under zig-out/session-keep hold
//! hashes of the corpus only); docs/using/language.md "Options" by hand;
//! std.testing's failing allocator. Run from the top of the worktree: the
//! twins are read from `tests/lang/examples/`.

const std = @import("std");
const testing = std.testing;
const core = @import("core");
const esp = @import("../esp/root.zig");
const read = @import("../esp/testing.zig").read;
const elab = @import("root.zig");

test "the docs twins `divider`, `rc_ic`, `include_lib`: the plan starts from the defaults" {
    // Oracle: the old front end, by hand. None of the three legacy decks
    // (docs/examples/divider.sp, rc_ic.sp, include_lib.sp with models.lib
    // and divider.inc) has an `.options` or a `.temp` card, so the old
    // fold returns `DeckOptions{}` (Jobs/analysis_options.zig:143) and
    // `deck_tol`, `deck_temp`, `deck_method` (Jobs.zig:394-396) are the
    // tolerances of core/numerics.zig:113-136, no temperature and no
    // method. The twins have no `.option` either. The numbers are
    // language.md "Options", Default column, typed by hand; the titles
    // are the twins' first lines.
    const twins = [_][2][]const u8{
        .{ "divider.esp", "Voltage divider" },
        .{ "rc_ic.esp", "Capacitor discharge from an initial condition" },
        .{ "include_lib.esp", "Diode forward voltage from a library corner" },
    };
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for (twins) |twin| {
        const path = try std.fmt.allocPrint(a, "tests/lang/examples/{s}", .{twin[0]});
        const deck = try esp.parse(a, testing.io, .{ .path = path });
        try testing.expectEqual(0, deck.diags.items.len);
        const e = try elab.elaborate(a, &deck);
        try testing.expectEqual(0, e.diags.len);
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
    const e = try elab.elaborate(g.arena.allocator(), &g.deck);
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
    const quiet = try elab.elaborate(h.arena.allocator(), &h.deck);
    try testing.expectEqual(5, quiet.report.soa.max_warns);
}

test "a problem found while elaborating is a row, and the deck does not simulate" {
    // Oracle: by hand: nothing defines `corner`, so the one row is
    // `undefined_name` (core/diag.zig:164) and `hasError` says the deck
    // does not simulate.
    var g = try read(".op\n.if corner { .op }\n");
    defer g.deinit();
    try g.expectRows(&.{});
    const e = try elab.elaborate(g.arena.allocator(), &g.deck);
    try testing.expectEqual(1, e.diags.len);
    try testing.expectEqual(core.diag.Code.undefined_name, e.diags[0].code);
    try testing.expect(core.diag.hasError(e.diags));
}

test "an allocation failure anywhere is OutOfMemory, with nothing leaked" {
    // Oracle: std.testing.checkAllAllocationFailures over a deck that
    // takes every path of the walk: a kept arm, a section read through
    // `.lib`, a definition, a global, an option of each kind, a row.
    const S = struct {
        fn run(gpa: std.mem.Allocator, src: []const u8) !void {
            var arena: std.heap.ArenaAllocator = .init(gpa);
            defer arena.deinit();
            const deck = try esp.parse(arena.allocator(), testing.io, .{ .path = "deck.esp", .bytes = src });
            try testing.expectEqual(0, deck.diags.items.len);
            const e = try elab.elaborate(arena.allocator(), &deck);
            try testing.expectEqual(1, e.diags.len);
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
    try testing.checkAllAllocationFailures(testing.allocator, S.run, .{src});
}
