//! Tests of the ports: a `vsource` given `port=` (`expand.zig` `port`,
//! `numbers.zig` `ports` and the `z0` write, `template.zig` `source`, the
//! reader's rule that `z0` and the band need `port`), elaborated over
//! `testing.sources`. Oracles, by hand: docs/using/language.md "Sources"
//! (`z0` 50 Ohm when not given, in series with the source in every
//! analysis and noiseless; the node `<source>#res`; the ranges, the
//! balanced port and the numbering), "Names" (a name in a subcircuit
//! instance is its path joined by dots); the old pass where the guide
//! takes its rules: src/frontend/Circuit/net_card.zig:107-120 (the z0
//! resistor from n+ to a new node `#res`, the source from that node to
//! n-), net_cards.zig `sourcePort` (the ranges) and net_publish.zig
//! `portList` (a second source on a number its balanced - leg; a third,
//! a leg that differs in z0 or n-, a gap refused). Every value here is a
//! whole number or a power of ten the reader reads exactly.

const std = @import("std");
const testing = std.testing;
const core = @import("core");
const rows = @import("../esp/rows.zig");
const read = @import("../esp/testing.zig").read;
const elab = @import("root.zig");
const table = @import("testing.zig").sources;

// ---- private ----

/// The place in `d.batches` of the batch of device row `device` (0
/// resistor, 4 vsource).
fn placeOf(d: core.Design, device: u16) usize {
    for (d.batches, 0..) |b, k| {
        if (@backingInt(b.device) == device) return k;
    }
    @panic("no batch of that device");
}

/// Fails unless `got` names `want`, in order, ignoring case (language.md
/// "Names": a name ignores case; the pool keeps it in lower case).
fn expectNames(g: anytype, got: []const core.Name, want: []const []const u8) !void {
    try testing.expectEqual(want.len, got.len);
    for (want, got) |w, n| {
        if (!std.ascii.eqlIgnoreCase(w, g.deck.names.str(n))) std.debug.print("expected {s}, found {s}\n", .{ w, g.deck.names.str(n) });
        try testing.expect(std.ascii.eqlIgnoreCase(w, g.deck.names.str(n)));
    }
}

/// Fails unless the ids `got` (node or device ids) are `want`, in order.
fn expectIds(want: []const u32, got: anytype) !void {
    try testing.expectEqual(want.len, got.len);
    for (want, got) |w, x| try testing.expectEqual(w, @backingInt(x));
}

/// Fails unless instance `k` of batch `b` writes `want`, in order: each
/// a parameter of device row `device` of `testing.sources` by name, and
/// its value, bit for bit.
fn expectWrites(d: core.Design, device: u16, k: usize, want: []const struct { []const u8, f64 }) !void {
    const b = d.batches[placeOf(d, device)];
    try testing.expectEqual(want.len, b.first[k + 1] - b.first[k]);
    for (want, d.param[b.first[k]..b.first[k + 1]], d.value[b.first[k]..b.first[k + 1]]) |w, p, v| {
        try testing.expectEqualStrings(w[0], table[device].keys[@backingInt(p)]);
        try testing.expectEqual(@as(u64, @bitCast(w[1])), @as(u64, @bitCast(v)));
    }
}

/// The last `want.len` plan values of instance `k` of the vsource batch
/// of `e` are `want`.
fn expectPort(e: elab.Elaborated, k: usize, want: []const f64) !void {
    const vb = placeOf(e.design, 4);
    try testing.expectEqualSlices(f64, want, e.aux[vb][e.aux_first[vb][k + 1] - want.len .. e.aux_first[vb][k + 1]]);
}

/// Elaborates the deck `g` read with no problem over `testing.sources`:
/// no problem, every statement read.
fn elaborated(g: anytype) !elab.Elaborated {
    try g.expectRows(&.{});
    const e = try elab.elaborate(g.arena.allocator(), &g.deck, &table);
    for (e.diags) |d| std.debug.print("unexpected {t} at {d}\n", .{ d.code, d.at });
    try testing.expectEqual(0, e.diags.len);
    try testing.expectEqual(rows.none, e.unread);
    return e;
}

/// Fails unless `src` reads with no problem and elaborates to the rows
/// `want`, each `out_of_range` at the place its first text starts, its
/// argument the second.
fn expectRefused(src: []const u8, want: []const [2][]const u8) !void {
    var g = try read(src);
    defer g.deinit();
    try g.expectRows(&.{});
    const e = try elab.elaborate(g.arena.allocator(), &g.deck, &table);
    if (e.diags.len != want.len) for (e.diags) |d| std.debug.print("{t} at {d}: {s}\n", .{ d.code, d.at, g.deck.names.str(@fromBackingInt(d.arg)) });
    try testing.expectEqual(want.len, e.diags.len);
    for (want, e.diags) |w, d| {
        try testing.expectEqual(core.diag.Code.out_of_range, d.code);
        try testing.expectEqual(std.mem.find(u8, src, w[0]).?, d.at);
        try testing.expectEqualStrings(w[1], g.deck.names.str(@fromBackingInt(d.arg)));
    }
}

test "a port source drives the node behind its z0 resistor, the first of its batch: n+ to <name>#res, r its z0, noisy 0" {
    // Oracle: by hand (module doc). The walk meets a at R1, makes v1#res
    // at V1, meets b and makes v2#res at V2: nodes 1 to 4. Each source's
    // n+ is its node behind; its resistor goes from the old n+ to it. The
    // port resistors are rows 0 and 1 of the resistor batch, the design's
    // batch 0 (device row 0), so the sources name ids 0 and 1; R1 and R2
    // follow them. V1's z0 is 75; V2's is 50, not given, and sits after
    // its pwl's points (`sources.port_width`): number, z0, hblin_h 0,
    // hblin_s 1.
    var g = try read(
        \\R1 (a 0) resistor r=1k
        \\V1 (a 0) vsource dc=1V port=1 z0=75Ohm
        \\V2 (b 0) vsource wave=pwl(points=[(0, 0), (1ms, 1V)]) port=2
        \\R2 (b 0) resistor r=1
        \\
    );
    defer g.deinit();
    const e = try elaborated(&g);
    const d = e.design;
    const r = d.batches[placeOf(d, 0)];
    const v = d.batches[placeOf(d, 4)];
    try expectNames(&g, d.node_names, &.{ "0", "a", "v1#res", "b", "v2#res" });
    try expectNames(&g, r.names, &.{ "v1#res", "v2#res", "r1", "r2" });
    try expectIds(&.{ 1, 2, 3, 4, 1, 0, 3, 0 }, r.pins);
    try expectIds(&.{ 2, 0, 4, 0 }, v.pins);
    try testing.expectEqual(0, r.refs_per);
    try testing.expectEqual(1, v.refs_per);
    try expectIds(&.{ 0, 1 }, v.refs);
    try expectWrites(d, 0, 0, &.{ .{ "r", 75 }, .{ "noisy", 0 } });
    try expectWrites(d, 0, 1, &.{ .{ "r", 50 }, .{ "noisy", 0 } });
    try expectWrites(d, 0, 2, &.{.{ "r", 1000 }});
    try expectWrites(d, 0, 3, &.{.{ "r", 1 }});
    try expectPort(e, 0, &.{ 1, 75, 0, 1 });
    try expectPort(e, 1, &.{ 2, 50, 0, 1 });
    // A port resistor's problems are reported at its source's statement.
    try testing.expectEqualSlices(u32, e.stmts[placeOf(d, 4)], e.stmts[placeOf(d, 0)][0..2]);
}

test "a port inside a subcircuit: each instance its own resistor, its node by path, its number and z0 from its parameters" {
    // Oracle: by hand (module doc, "Names"). X1 makes a, then x1.v1#res;
    // X2 makes b, then x2.v1#res. X1 gives z = 75, X2 keeps 50; their
    // numbers are 1 and 2. Each resistor sits in its source's instance.
    var g = try read(
        \\.subckt s (p) n=1 z=50Ohm {
        \\    V1 (p 0) vsource dc=1V port=n z0=z
        \\}
        \\X1 (a) s n=1 z=75Ohm
        \\X2 (b) s n=2
        \\R1 (a 0) resistor r=1
        \\R2 (b 0) resistor r=1
        \\
    );
    defer g.deinit();
    const e = try elaborated(&g);
    const d = e.design;
    const r = d.batches[placeOf(d, 0)];
    try expectNames(&g, d.node_names, &.{ "0", "a", "x1.v1#res", "b", "x2.v1#res" });
    try expectNames(&g, r.names, &.{ "x1.v1#res", "x2.v1#res", "r1", "r2" });
    try testing.expectEqualSlices(u32, &.{ 1, 2, 0, 0 }, r.owners);
    try expectIds(&.{ 1, 2, 3, 4, 1, 0, 3, 0 }, r.pins);
    try expectWrites(d, 0, 0, &.{ .{ "r", 75 }, .{ "noisy", 0 } });
    try expectWrites(d, 0, 1, &.{ .{ "r", 50 }, .{ "noisy", 0 } });
    try expectPort(e, 0, &.{ 1, 75, 0, 1 });
    try expectPort(e, 1, &.{ 2, 50, 0, 1 });
}

test "a port out of range, a third source on a number, legs that differ and a gap are refused at their statements, the key the argument" {
    // Oracle: by hand, from the guide's ranges and the old pass
    // (net_cards.zig `sourcePort`: 1 to 1024, z0 above 0, a whole band of
    // at most 1024 either way, a sign of 1 or -1; net_publish.zig
    // `portList`: a third card on a number, a balanced leg whose z0 or n-
    // differs, and with no such problem a gap). Two legs that agree are
    // one balanced port: no row. A subcircuit's one statement made three
    // times has one row, at its third instance's statement, once.
    const cases = [_]struct { []const u8, []const [2][]const u8 }{
        .{ "V1 (a 0) vsource port=0\n", &.{.{ "V1", "port" }} },
        .{ "V1 (a 0) vsource port=1025\n", &.{.{ "V1", "port" }} },
        .{ ".param n=1.5\nV1 (a 0) vsource port=n\n", &.{.{ "V1", "port" }} },
        .{ "V1 (a 0) vsource port=1 z0=0\n", &.{.{ "V1", "z0" }} },
        .{ "V1 (a 0) vsource port=1 hblin_h=1025\n", &.{.{ "V1", "hblin_h" }} },
        .{ "V1 (a 0) vsource port=1 hblin_h=-1024 hblin_s=2\n", &.{.{ "V1", "hblin_s" }} },
        .{ "V1 (a 0) vsource port=1\nV2 (b 0) vsource port=1\nV3 (c 0) vsource port=1\n", &.{.{ "V3", "port" }} },
        .{ "V1 (a 0) vsource port=1\nV2 (b 0) vsource port=1 z0=75Ohm\n", &.{.{ "V2", "port" }} },
        .{ "V1 (a 0) vsource port=1\nV2 (b c) vsource port=1\n", &.{.{ "V2", "port" }} },
        .{ "V1 (a 0) vsource port=2\n", &.{.{ "V1", "port" }} },
        .{ "V1 (a 0) vsource port=1\nV2 (b 0) vsource port=3\n", &.{.{ "V2", "port" }} },
        .{ "V1 (a 0) vsource port=0\nV2 (b 0) vsource port=3\n", &.{.{ "V1", "port" }} },
        .{ "V1 (a 0) vsource port=1\nV2 (b 0) vsource port=1\nV3 (c 0) vsource port=2 hblin_h=1 hblin_s=-1\n", &.{} },
        .{ ".subckt s (p) {\n    V1 (p 0) vsource port=1\n}\nX1 (a) s\nX2 (b) s\nX3 (c) s\n", &.{.{ "V1", "port" }} },
    };
    for (cases) |case| try expectRefused(case[0], case[1]);
}

test "hblin_h and hblin_s need port on the same source, the guide's sentence: needs_earlier_argument; an isource takes no port" {
    // Oracle: language.md "Sources" by hand, the `hblin_h`, `hblin_s` row:
    // "they need `port` on the same source" (the reader's rule row,
    // esp/fill.zig `finish`, names the missing key); an isource has no
    // `port`, so the key is its device's to refuse: `unknown_parameter`
    // (template.zig `source`).
    var g = try read("V1 (a 0) vsource dc=1V hblin_h=1\nV2 (b 0) vsource hblin_s=-1\n");
    defer g.deinit();
    try g.expectRows(&.{
        .{ .code = .needs_earlier_argument, .at = "V1", .arg = "port" },
        .{ .code = .needs_earlier_argument, .at = "V2", .arg = "port" },
    });
    var h = try read("I1 (0 a) isource dc=1mA port=1\nR1 (a 0) resistor r=1\n");
    defer h.deinit();
    try h.expectRows(&.{});
    const e = try elab.elaborate(h.arena.allocator(), &h.deck, &table);
    try testing.expectEqual(1, e.diags.len);
    try testing.expectEqual(core.diag.Code.unknown_parameter, e.diags[0].code);
    try testing.expectEqual(0, e.diags[0].at);
}
