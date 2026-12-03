//! Tests of the elaborator's templates, `template.compile`, over decks
//! read by the reader's `parse` and declared by `declare`, with a small
//! device table in place of the catalog's. Oracles: docs/using/language.md
//! "Instances", "Subcircuits", "Parameters and functions", each row
//! worked out by hand in the test's comment; the names the old reader
//! gave the docs example `opamp_subckt`, recorded from `nldump --text` in
//! tools/flat_name.zig:96-110; the old reader's net order
//! (src/frontend/Netlist/reader_nets.zig:76-82); the titles of the codes
//! in core/diag.zig; named caps (`template.depth_max`,
//! `globals.depth_max`), both sides. A whole-number value is compared
//! exactly; 1e-15 is the reader's own accuracy for a literal with a
//! decimal fraction.

const std = @import("std");
const testing = std.testing;
const core = @import("core");
const rows = @import("../esp/rows.zig");
const esp = @import("../esp/root.zig");
const read = @import("../esp/testing.zig").read;
const Want = @import("../esp/testing.zig").Want;
const globals = @import("globals.zig");
const declare = @import("declare.zig");
const template = @import("template.zig");
const words = @import("testing.zig").words;
const Frame = @import("testing.zig").Frame;
const Fake = @import("testing.zig").Fake;
const Allocator = std.mem.Allocator;
const Templates = template.Templates;

/// The tests' device table: rows 0 to 8. No `isource`; an `inductor`
/// that shows three pins and requires two, as no real one does, so both
/// sides of the pin range have a case; a diode and a level-1 MOSFET by
/// their model families.
const fakes = [_]Fake{
    .{ .primitive = "resistor", .pins_shown = 2, .pins_required = 2, .keys = &.{ "r", "tc1", "tc2", "mfactor" } },
    .{ .primitive = "capacitor", .pins_shown = 2, .pins_required = 2, .keys = &.{ "c", "mfactor" } },
    .{ .primitive = "vcvs", .pins_shown = 4, .pins_required = 4, .keys = &.{"gain"} },
    .{ .primitive = "vccs", .pins_shown = 4, .pins_required = 4, .keys = &.{ "gain", "m" } },
    .{ .primitive = "vsource", .pins_shown = 2, .pins_required = 2, .keys = &.{ "dc", "acmag" } },
    .{ .primitive = "inductor", .pins_shown = 3, .pins_required = 2, .keys = &.{"l"} },
    .{ .primitive = "tline", .pins_shown = 4, .pins_required = 4, .keys = &.{ "z0", "td", "f", "nl" } },
    .{ .primitive = "", .pins_shown = 2, .pins_required = 2, .keys = &.{ "is", "n" }, .family = "diode" },
    .{ .primitive = "", .pins_shown = 4, .pins_required = 4, .keys = &.{ "type", "w", "l" }, .family = "mos1", .polarity = .np, .polarity_param = @fromBackingInt(0) },
};

// ---- private ----

/// One value as ` key:value`: the key as its number, `m` for an
/// instance's multiplier; a tape as `[words]`, a whole number as itself,
/// any other number as `num`.
fn putValue(a: Allocator, out: *std.ArrayList(u8), s: *const globals.Scope, x: template.Key) !void {
    const key = if (x.key == template.multiplier) "m" else try std.fmt.allocPrint(a, "{d}", .{x.key});
    if (x.tape.len > 0) return out.print(a, " {s}:[{s}]", .{ key, try words(a, s, x.tape) });
    if (@floor(x.number) == x.number and @abs(x.number) < 1e15) return out.print(a, " {s}:{d}", .{ key, @as(i64, @intFromFloat(x.number)) });
    try out.print(a, " {s}:num", .{key});
}

/// The name of the instance statement `stmt`.
fn nameOf(deck: *const rows.Deck, stmt: u32) []const u8 {
    return deck.names.str(deck.instances.items(.name)[deck.stmts.items(.row)[stmt]]);
}

/// Every table of `t` as text. Per template one line `t<id> <name>
/// ports=<n> locals=<names> slots=<slot:default ...>` (the slots in the
/// rows' order), then one line per instance: `<name> d<device row> or
/// t<template> (<pins>) <key:value ...>`. A pin is `f<frame row>`, `gnd`
/// or `g:<the .global net's name>`.
fn dump(a: Allocator, deck: *const rows.Deck, s: *const globals.Scope, t: *const Templates) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (0..t.list.len) |id| {
        const row = t.list.get(id);
        try out.print(a, "t{d} {s} ports={d} locals=", .{ id, if (row.stmt == rows.none) "top" else deck.names.str(deck.row(.subckt, row.stmt).name.n), row.ports });
        for (t.locals.items[row.locals..][0..row.n_locals], 0..) |n, k| try out.print(a, "{s}{s}", .{ if (k > 0) " " else "", deck.names.str(n) });
        try out.appendSlice(a, " slots=");
        for (row.slots..row.slots + row.n_slots) |k| try putValue(a, &out, s, t.slots.get(k));
        try out.append(a, '\n');
        for (row.insts..row.insts + row.n_insts) |j| {
            const x = t.insts.get(j);
            try out.print(a, "{s} {s}{d} (", .{ nameOf(deck, x.stmt), if (x.master.kind == .device) "d" else "t", x.master.ix });
            for (t.pins.items[x.pins..][0..x.n_pins], 0..) |pin, k| {
                if (k > 0) try out.append(a, ' ');
                if (pin.table == .frame) try out.print(a, "f{d}", .{pin.ix}) else if (pin.ix == 0) try out.appendSlice(a, "gnd") else try out.print(a, "g:{s}", .{deck.names.str(@fromBackingInt(@as(u32, pin.ix) - 1))});
            }
            try out.append(a, ')');
            for (x.keys..x.keys + x.n_keys) |k| try putValue(a, &out, s, t.keys.get(k));
            try out.append(a, '\n');
        }
    }
    return out.items;
}

/// The devices template `id` flattens to under the instance path `path`
/// with its ports on the nets `ports`, one line each: `<name> (<nodes>)`.
/// A name is the instance path joined by dots, and so is a local net's
/// (language.md:89-90). This is the expansion in words, one instance at
/// a time: the reference for the rows `expand.zig` will write.
fn flat(a: Allocator, deck: *const rows.Deck, t: *const Templates, out: *std.ArrayList(u8), id: u32, path: []const u8, ports: []const []const u8) Allocator.Error!void {
    const row = t.list.get(id);
    for (row.insts..row.insts + row.n_insts) |j| {
        const x = t.insts.get(j);
        const name = try std.fmt.allocPrint(a, "{s}{s}", .{ path, nameOf(deck, x.stmt) });
        const nodes = try a.alloc([]const u8, x.n_pins);
        for (t.pins.items[x.pins..][0..x.n_pins], nodes) |pin, *node| {
            if (pin.table == .shared) {
                node.* = if (pin.ix == 0) "0" else deck.names.str(@fromBackingInt(@as(u32, pin.ix) - 1));
            } else if (pin.ix < row.ports) {
                node.* = ports[pin.ix];
            } else {
                node.* = try std.fmt.allocPrint(a, "{s}{s}", .{ path, deck.names.str(t.locals.items[row.locals + pin.ix - row.ports]) });
            }
        }
        if (x.master.kind == .template) {
            try flat(a, deck, t, out, x.master.ix, try std.fmt.allocPrint(a, "{s}.", .{name}), nodes);
            continue;
        }
        try out.print(a, "{s} (", .{name});
        for (nodes, 0..) |node, k| try out.print(a, "{s}{s}", .{ if (k > 0) " " else "", node });
        try out.appendSlice(a, ")\n");
    }
}

/// The value of row `x` for the instance whose frame is `slots`.
fn valueIn(a: Allocator, s: *const globals.Scope, slots: []const f64, x: template.Key) !f64 {
    if (x.tape.len == 0) return x.number;
    const ops = s.kept.items[x.tape.start..][0..x.tape.len];
    return core.expr.eval(.ieee, ops, s.out.consts.items, Frame{ .slots = slots }, try a.alloc(f64, core.expr.depth(ops).?));
}

/// The frame of one instance of template `id`: slot k is `given[k]`,
/// what the instance sets it to, or for NaN its default, the rows of
/// `Templates.slots` taken in their order.
fn frameOf(a: Allocator, s: *const globals.Scope, t: *const Templates, id: u32, given: []const f64) ![]const f64 {
    const row = t.list.get(id);
    const slots = try a.dupe(f64, given);
    try testing.expectEqual(row.n_slots, slots.len);
    for (row.slots..row.slots + row.n_slots) |k| {
        const x = t.slots.get(k);
        if (std.math.isNan(slots[x.key])) slots[x.key] = try valueIn(a, s, slots, x);
    }
    return slots;
}

/// Setting `k` of instance `j` of template `id`, both counted from 0.
fn keyOf(t: *const Templates, id: u32, j: u32, k: u32) template.Key {
    const x = t.insts.get(t.list.get(id).insts + j);
    return t.keys.get(x.keys + k);
}

/// Reads, declares and compiles `src` against `devices`, and compares
/// the templates' problems with `want`, row by row. The deck reads and
/// declares with no problem.
fn expectProblems(src: []const u8, devices: []const Fake, want: []const Want) !void {
    var g = try read(src);
    defer g.deinit();
    try g.expectRows(&.{});
    const a = g.arena.allocator();
    var d = try declare.declare(a, &g.deck);
    try testing.expectEqual(0, d.diags.len);
    const t = try template.compile(a, &g.deck, &d, devices);
    var have: std.ArrayList(u8) = .empty;
    var need: std.ArrayList(u8) = .empty;
    for (t.diags.items) |x| try have.print(a, "{t}@{d}:{s}\n", .{ x.code, x.at, if (x.arg == 0) "" else g.deck.names.str(@fromBackingInt(x.arg)) });
    for (want) |w| try need.print(a, "{t}@{d}:{s}\n", .{ w.code, (if (w.last) std.mem.findLast(u8, src, w.at) else std.mem.find(u8, src, w.at)).?, w.arg });
    try testing.expectEqualStrings(need.items, have.items);
}

/// A deck of `n` subcircuits `s0` to `s<n-1>`, each one instance of the
/// next and the last one resistor, then `tail`.
fn chain(a: Allocator, n: usize, tail: []const u8) ![]const u8 {
    var src: std.ArrayList(u8) = .empty;
    try src.appendSlice(a, "R0 (n0 0) resistor r=1\n");
    for (0..n) |k| {
        if (k + 1 < n) try src.print(a, ".subckt s{d} (p) {{ X1 (p) s{d} }}\n", .{ k, k + 1 }) else try src.print(a, ".subckt s{d} (p) {{ R1 (p 0) resistor r=1 }}\n", .{k});
    }
    try src.appendSlice(a, tail);
    return src.items;
}

test "the top level is template 0: its nets, its instances, their pins and their settings" {
    // Oracle: language.md:214-219 (nodes in the master's port order, each
    // setting by its key), :82-83 (`0`, `gnd`, `ground` are ground), :500
    // (`.global`), and the table `fakes`, by hand. Nets in first-seen
    // order: in, out, o2 are frame rows 0, 1, 2; vdd is `.global`.
    // Masters are rows of `fakes`: resistor 0, capacitor 1, vcvs 2, vccs
    // 3, tline 6, vsource 4. Settings: `r` is the resistor's key 0, `tc1`
    // its key 1; rv is the global 2k = 2000; `m` on a resistor, which
    // declares no `m`, is `mfactor`, key 3; `gm` is the vccs's `gain`,
    // key 0, and its `m` the device's own, key 1; the tline's `z0` and
    // `td` are keys 0 and 1; the vsource's `dc` is its key 0.
    var g = try read(
        \\.global vdd
        \\.param rv = 2k
        \\R1 (in out) resistor r=1k tc1=2
        \\R2 (out 0) resistor r=rv m=2
        \\C1 (out gnd) capacitor c=3
        \\E1 (o2 0 out vdd) vcvs gain=2
        \\G1 (o2 ground in out) vccs gm=4 m=3
        \\T1 (in 0 out 0) tline z0=50 td=7
        \\V1 (in 0) vsource dc=1
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{});
    const a = g.arena.allocator();
    var d = try declare.declare(a, &g.deck);
    const t = try template.compile(a, &g.deck, &d, &fakes);
    try testing.expectEqual(0, t.diags.items.len);
    try testing.expectEqualStrings(
        \\t0 top ports=0 locals=in out o2 slots=
        \\r1 d0 (f0 f1) 0:1000 1:2
        \\r2 d0 (f1 gnd) 0:2000 3:2
        \\c1 d1 (f1 gnd) 0:3
        \\e1 d2 (f2 gnd f1 g:vdd) 0:2
        \\g1 d3 (f2 gnd f0 f1) 0:4 1:3
        \\t1 d6 (f0 gnd f1 gnd) 0:50 1:7
        \\v1 d4 (f0 gnd) 0:1
        \\
    , try dump(a, &g.deck, &d.scope, &t));
    try testing.expectEqual(0, t.list.items(.height)[0]);
}

test "the docs twin `opamp_subckt`: the names its hierarchy flattens to, and each template's rows" {
    // Oracle 1: the names the old reader gave docs/examples/opamp_subckt.sp
    // (tools/flat_name.zig:96-110, read off `nldump --text`): the cards
    // vin, r1, rl and x1.e1, x1.r1, x1.c1, x1.e2, x1.ro, the nets x1.int,
    // x1.p1 and x1.drv beside in, inv, out and 0. Each card's nodes are
    // the twin's own lines with X1's ports (inp inn out) on (0 inv out).
    // Oracle 2: the twin's text, by hand. The opamp's ports are frame
    // rows 0 to 2, its locals int, p1, drv rows 3 to 5; a0, fp, rout are
    // slots 0 to 2 with defaults 100k, 10, 10. `gain=a0` is `slot0`;
    // r = 1/(2*3.14159265*fp*1u) keeps its rows with fp as `slot1`.
    // VIN's `ac=1` is no write of the device: its plan value 0, the key
    // `sources.aux_base` (65536).
    // Oracle 3: exact arithmetic. X1 sets a0 = 200k, so its frame is
    // (200000, 10, 10): E1's gain is 200000, Ro is 10, C1 is 1uF = 1e-6
    // and R1 = 1/(6.2831853e-5) = 1e12/62831853 = 15915.494327375638...
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var deck = try esp.parse(a, testing.io, .{ .path = "tests/lang/examples/opamp_subckt.esp" });
    try testing.expectEqual(0, deck.diags.items.len);
    var d = try declare.declare(a, &deck);
    try testing.expectEqual(0, d.diags.len);
    const t = try template.compile(a, &deck, &d, &fakes);
    try testing.expectEqual(0, t.diags.items.len);
    var lines: std.ArrayList(u8) = .empty;
    try flat(a, &deck, &t, &lines, 0, "", &.{});
    try testing.expectEqualStrings(
        \\vin (in 0)
        \\r1 (in inv)
        \\r2 (inv out)
        \\x1.e1 (x1.int 0 0 inv)
        \\x1.r1 (x1.int x1.p1)
        \\x1.c1 (x1.p1 0)
        \\x1.e2 (x1.drv 0 x1.p1 0)
        \\x1.ro (x1.drv out)
        \\rl (out 0)
        \\
    , lines.items);
    try testing.expectEqualStrings(
        \\t0 top ports=0 locals=in inv out slots=
        \\vin d4 (f0 gnd) 0:num 65536:1
        \\r1 d0 (f0 f1) 0:1000
        \\r2 d0 (f1 f2) 0:10000
        \\x1 t1 (gnd f1 f2) 0:200000
        \\rl d0 (f2 gnd) 0:10000
        \\t1 opamp ports=3 locals=int p1 drv slots= 0:100000 1:10 2:10
        \\e1 d2 (f3 gnd f0 f1) 0:[slot0]
        \\r1 d0 (f3 f4) 0:[1 2 num mul slot1 mul num mul div]
        \\c1 d1 (f4 gnd) 0:num
        \\e2 d2 (f5 gnd f4 gnd) 0:1
        \\ro d0 (f5 f2) 0:[slot2]
        \\
    , try dump(a, &deck, &d.scope, &t));
    const nan = std.math.nan(f64);
    const x1 = try frameOf(a, &d.scope, &t, 1, &.{ keyOf(&t, 0, 3, 0).number, nan, nan });
    try testing.expectEqual(200000, try valueIn(a, &d.scope, x1, keyOf(&t, 1, 0, 0)));
    try testing.expectApproxEqRel(@as(f64, 15915.494327375639), try valueIn(a, &d.scope, x1, keyOf(&t, 1, 1, 0)), 1e-12);
    try testing.expectApproxEqRel(@as(f64, 1e-6), try valueIn(a, &d.scope, x1, keyOf(&t, 1, 2, 0)), 1e-15);
    try testing.expectEqual(10, try valueIn(a, &d.scope, x1, keyOf(&t, 1, 4, 0)));
    try testing.expectEqual(1, t.list.items(.height)[0]);
}

test "a name is its own subcircuit's first, then the top level's" {
    // Oracle: language.md:488-491, by hand. In `s` the names a, b (the
    // header: slots 0, 1) and c, d (the body's `.param`: slots 2, 3) are
    // its own; g, w and scaled are the top level's. So r=a is `slot0`,
    // not the global 5; r=g is the number 3; b's default a+g is `slot0 3
    // add`, c's is `slot1 2 mul`, d's is the number 7. A function's body
    // is the top level's: scaled(b) = b*a is `slot1 5 mul`. An instance's
    // value is read where the instance stands and its key names the
    // master's parameter: `X2 (p) leaf a=b` sets leaf's slot 0 to this
    // subcircuit's `slot1`, and `X1 (n) s b=6` sets slot 1 to 6. At the
    // top level `a` is the global: R9 is 5.
    // One tape, many instances, by arithmetic: X1's frame is a = 1,
    // b = 6, c = 12, d = 7, so R3 = c + d = 19 and R4 = 6*5 = 30, and its
    // X2 gives leaf a = 6: leaf's R1 = a + w = 13. An instance that sets
    // nothing has b = a + g = 4 and c = 8: R3 = 15.
    var g = try read(
        \\.param g = 3  a = 5  w = 7
        \\.func scaled(x) = x*a
        \\.subckt s (p) a=1 b=a+g {
        \\    .param c = b*2  d = w
        \\    R1 (p 0) resistor r=a
        \\    R2 (p 0) resistor r=g
        \\    R3 (p 0) resistor r=c+d
        \\    R4 (p 0) resistor r=scaled(b)
        \\    X2 (p) leaf a=b
        \\}
        \\.subckt leaf (q) a=9 {
        \\    R1 (q 0) resistor r=a+w
        \\}
        \\X1 (n) s b=6
        \\R9 (n 0) resistor r=a
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{});
    const a = g.arena.allocator();
    var d = try declare.declare(a, &g.deck);
    const t = try template.compile(a, &g.deck, &d, &fakes);
    try testing.expectEqual(0, t.diags.items.len);
    try testing.expectEqualStrings(
        \\t0 top ports=0 locals=n slots=
        \\x1 t1 (f0) 1:6
        \\r9 d0 (f0 gnd) 0:5
        \\t1 s ports=1 locals= slots= 0:1 1:[slot0 3 add] 2:[slot1 2 mul] 3:7
        \\r1 d0 (f0 gnd) 0:[slot0]
        \\r2 d0 (f0 gnd) 0:3
        \\r3 d0 (f0 gnd) 0:[slot2 slot3 add]
        \\r4 d0 (f0 gnd) 0:[slot1 5 mul]
        \\x2 t2 (f0) 0:[slot1]
        \\t2 leaf ports=1 locals= slots= 0:9
        \\r1 d0 (f0 gnd) 0:[slot0 7 add]
        \\
    , try dump(a, &g.deck, &d.scope, &t));
    const nan = std.math.nan(f64);
    const x1 = try frameOf(a, &d.scope, &t, 1, &.{ nan, keyOf(&t, 0, 0, 0).number, nan, nan });
    try testing.expectEqualSlices(f64, &.{ 1, 6, 12, 7 }, x1);
    try testing.expectEqual(19, try valueIn(a, &d.scope, x1, keyOf(&t, 1, 2, 0)));
    try testing.expectEqual(30, try valueIn(a, &d.scope, x1, keyOf(&t, 1, 3, 0)));
    const x2 = try frameOf(a, &d.scope, &t, 2, &.{try valueIn(a, &d.scope, x1, keyOf(&t, 1, 4, 0))});
    try testing.expectEqual(13, try valueIn(a, &d.scope, x2, keyOf(&t, 2, 0, 0)));
    const bare = try frameOf(a, &d.scope, &t, 1, &.{ nan, nan, nan, nan });
    try testing.expectEqualSlices(f64, &.{ 1, 4, 8, 7 }, bare);
    try testing.expectEqual(15, try valueIn(a, &d.scope, bare, keyOf(&t, 1, 2, 0)));
}

test "own parameters are placed after the ones their defaults read, in whatever order they are written" {
    // Oracle: by hand; the old reader read a subcircuit's default when a
    // value asked for it, so any written order worked
    // (src/frontend/Netlist/reader_expand.zig:54-57). hi, lo are the
    // header's slots 0, 1 and mid, base the body's slots 2, 3. hi reads
    // lo, lo reads mid, mid reads base: the rows come base, mid, lo, hi,
    // each default a tape over the slots before it. Taken in that order
    // a frame is base = 3, mid = 3, lo = 4, hi = 8; an instance that sets
    // lo = 10 has hi = 20 and still mid = 3.
    var g = try read(
        \\.subckt s (p) hi=lo*2 lo=mid+1 {
        \\    .param mid = base  base = 3
        \\    R1 (p 0) resistor r=hi
        \\}
        \\X1 (n) s
        \\X2 (n) s lo=10
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{});
    const a = g.arena.allocator();
    var d = try declare.declare(a, &g.deck);
    const t = try template.compile(a, &g.deck, &d, &fakes);
    try testing.expectEqual(0, t.diags.items.len);
    try testing.expectEqualStrings(
        \\t0 top ports=0 locals=n slots=
        \\x1 t1 (f0)
        \\x2 t1 (f0) 1:10
        \\t1 s ports=1 locals= slots= 3:3 2:[slot3] 1:[slot2 1 add] 0:[slot1 2 mul]
        \\r1 d0 (f0 gnd) 0:[slot0]
        \\
    , try dump(a, &g.deck, &d.scope, &t));
    const nan = std.math.nan(f64);
    try testing.expectEqualSlices(f64, &.{ 8, 4, 3, 3 }, try frameOf(a, &d.scope, &t, 1, &.{ nan, nan, nan, nan }));
    try testing.expectEqualSlices(f64, &.{ 20, 10, 3, 3 }, try frameOf(a, &d.scope, &t, 1, &.{ nan, keyOf(&t, 0, 1, 0).number, nan, nan }));
}

test "a port's name is the port before it is ground or a `.global` net; a local is its own template's" {
    // Oracle: the old reader's order (src/frontend/Netlist/reader_nets.zig:
    // 76-82: a port, then ground and `.global`, then a local), by hand.
    // In `s` the ports gnd and vdd are frame rows 0 and 1 although one
    // spells ground and the other is `.global`; `0` and `ground` are
    // still ground; x is s's local, row 2. At the top level vdd is the
    // shared net and x is the top level's own local, not s's.
    var g = try read(
        \\.global vdd
        \\.subckt s (gnd vdd) {
        \\    R1 (gnd vdd) resistor r=1
        \\    R2 (x 0) resistor r=1
        \\    R3 (x ground) resistor r=1
        \\}
        \\X1 (a b) s
        \\R9 (x vdd) resistor r=1
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{});
    const a = g.arena.allocator();
    var d = try declare.declare(a, &g.deck);
    const t = try template.compile(a, &g.deck, &d, &fakes);
    try testing.expectEqual(0, t.diags.items.len);
    try testing.expectEqualStrings(
        \\t0 top ports=0 locals=a b x slots=
        \\x1 t1 (f0 f1)
        \\r9 d0 (f2 g:vdd) 0:1
        \\t1 s ports=2 locals=x slots=
        \\r1 d0 (f0 f1) 0:1
        \\r2 d0 (f2 gnd) 0:1
        \\r3 d0 (f2 gnd) 0:1
        \\
    , try dump(a, &g.deck, &d.scope, &t));
}

test "an instance's `m` is its subcircuit's multiplier, unless the header declares `m`" {
    // Oracle: the old reader's test of the same deck, re-spelled
    // (src/frontend/tests/cards.zig:381-421, which reads ngspice's
    // inpcom.c:4227-4344), by hand: `m` on an instance of `cell` or
    // `outer`, whose headers declare no `m`, is the instance's
    // multiplier, a number (2; k*2 = 4) or a tape over the frame the
    // instance stands in (`m=w` in outer is `slot0`); X4 gives none and
    // has no row. `own` declares `m`: X5's `m=4` sets its slot 0, an
    // ordinary parameter that R1 divides by. A device's own `m` is its
    // `mfactor` (key 3 of the table's resistor). The products (R1 of X1
    // has 3*2, R1 of X3's X2 has 3*5*4) are the expansion's.
    var g = try read(
        \\.param k = 2
        \\.subckt cell (p) { R1 (p 0) resistor r=2k m=3 }
        \\.subckt own (p) m=1 { R1 (p 0) resistor r=2000/m }
        \\.subckt outer (p) w=5 { X2 (p) cell m=w }
        \\X1 (a) cell m=2
        \\X3 (b) outer m=k*2
        \\X4 (c) cell
        \\X5 (d) own m=4
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{});
    const a = g.arena.allocator();
    var d = try declare.declare(a, &g.deck);
    const t = try template.compile(a, &g.deck, &d, &fakes);
    try testing.expectEqual(0, t.diags.items.len);
    try testing.expectEqualStrings(
        \\t0 top ports=0 locals=a b c d slots=
        \\x1 t1 (f0) m:2
        \\x3 t2 (f1) m:4
        \\x4 t1 (f2)
        \\x5 t3 (f3) 0:4
        \\t1 cell ports=1 locals= slots=
        \\r1 d0 (f0 gnd) 0:2000 3:3
        \\t2 outer ports=1 locals= slots= 0:5
        \\x2 t1 (f0) m:[slot0]
        \\t3 own ports=1 locals= slots= 0:1
        \\r1 d0 (f0 gnd) 0:[2000 slot0 div]
        \\
    , try dump(a, &g.deck, &d.scope, &t));
}

test "a subcircuit is compiled once, and only when an instance reaches it" {
    // Oracle: by hand. `cell` has two instances and one template; no
    // instance reaches `unused`, so its body, which names a master
    // nothing defines, is never read and reports nothing.
    var g = try read(
        \\R0 (n0 0) resistor r=1
        \\.subckt unused (p) { X1 (p) nosuch }
        \\.subckt cell (p) { R1 (p 0) resistor r=1 }
        \\X1 (a) cell
        \\X2 (b) cell
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{});
    const a = g.arena.allocator();
    var d = try declare.declare(a, &g.deck);
    const t = try template.compile(a, &g.deck, &d, &fakes);
    try testing.expectEqual(0, t.diags.items.len);
    try testing.expectEqualStrings(
        \\t0 top ports=0 locals=n0 a b slots=
        \\r0 d0 (f0 gnd) 0:1
        \\x1 t1 (f1)
        \\x2 t1 (f2)
        \\t1 cell ports=1 locals= slots=
        \\r1 d0 (f0 gnd) 0:1
        \\
    , try dump(a, &g.deck, &d.scope, &t));
}

test "an instance that cannot be compiled is refused with its code" {
    // Oracle: the titles in core/diag.zig and the guide, by hand, one
    // deck per rule; R0 comes first so that no reported name has id 0.
    // language.md:88-89: two instances of one level may not share a
    // name, and names ignore case (:66-67).
    try expectProblems(
        \\R0 (n0 0) resistor r=1
        \\R1 (a 0) resistor r=1
        \\r1 (b 0) resistor r=2
        \\
    , &fakes, &.{.{ .code = .duplicate_name, .at = "r1 (b 0)", .arg = "r1" }});
    // "a master that is no primitive, subcircuit, model or module": a
    // name nothing defines; a primitive the table has no row for; a
    // model name no `.model` defines.
    try expectProblems(
        \\R0 (n0 0) resistor r=1
        \\X1 (a) nosuch
        \\I1 (a 0) isource dc=1
        \\M1 (a a 0 0) nch
        \\
    , &fakes, &.{ .{ .code = .unknown_master, .at = "X1 (a)", .arg = "nosuch" }, .{ .code = .unknown_master, .at = "I1 (a 0)" }, .{ .code = .unknown_master, .at = "M1 (a a", .arg = "nch" } });
    // With its `.model`, the same M1 is the family's device (row 8, by
    // the table), its one candidate the exact model.
    {
        var g = try read(
            \\.model nch mos1 type=n
            \\M1 (a a 0 0) nch
            \\
        );
        defer g.deinit();
        const a = g.arena.allocator();
        var d = try declare.declare(a, &g.deck);
        const t = try template.compile(a, &g.deck, &d, &fakes);
        try testing.expectEqual(0, t.diags.items.len);
        try testing.expectEqual(template.Master{ .ix = 8, .kind = .device }, t.insts.items(.master)[0]);
        try testing.expectEqual([3]u32{ 0, 1, 0 }, t.insts.items(.tiers)[0]);
        try testing.expectEqual(0, t.cands.items[t.insts.items(.model)[0]]);
    }
    // "the wrong number of ports for the master": the table's inductor
    // takes 2 or 3 nodes, a subcircuit exactly its ports.
    try expectProblems(
        \\R0 (n0 0) resistor r=1
        \\.subckt s (p q) { R1 (p q) resistor r=1 }
        \\L1 (a) inductor l=1
        \\L2 (a b) inductor l=1
        \\L3 (a b c) inductor l=1
        \\L4 (a b c d) inductor l=1
        \\X1 (a) s
        \\X2 (a b) s
        \\X3 (a b c) s
        \\
    , &fakes, &.{ .{ .code = .port_count, .at = "L1 (a)" }, .{ .code = .port_count, .at = "L4 (a b c d)" }, .{ .code = .port_count, .at = "X1 (a)" }, .{ .code = .port_count, .at = "X3 (a b c)" } });
    // "a parameter the device does not declare": a key the device has
    // not; `m` on a device with neither `m` nor `mfactor`; a key that is
    // no parameter of the subcircuit's header, a body's `.param` among
    // them; `off` on a subcircuit. A string is "a value of the wrong
    // kind" for a subcircuit's parameter.
    try expectProblems(
        \\R0 (n0 0) resistor r=1
        \\.subckt s (p) w=1 {
        \\    .param c = 2
        \\    R1 (p 0) resistor r=w*c
        \\}
        \\R1 (a 0) resistor r=1 zz=2
        \\E1 (a 0 b 0) vcvs gain=1 m=2
        \\X1 (a) s nope=1
        \\X2 (a) s c=3
        \\X3 (a) s off
        \\X4 (a) s w="text"
        \\
    , &fakes, &.{ .{ .code = .unknown_parameter, .at = "R1 (a 0)", .arg = "zz" }, .{ .code = .unknown_parameter, .at = "E1 (a 0", .arg = "m" }, .{ .code = .unknown_parameter, .at = "X1 (a)", .arg = "nope" }, .{ .code = .unknown_parameter, .at = "X2 (a)", .arg = "c" }, .{ .code = .unknown_parameter, .at = "X3 (a)" }, .{ .code = .wrong_kind, .at = "X4 (a)", .arg = "w" } });
    // A value with no number is refused where it is read, with the
    // scope's reason (globals.zig): a name nothing defines, a function
    // nothing defines, 0/0.
    try expectProblems(
        \\R0 (n0 0) resistor r=1
        \\R1 (a 0) resistor r=nosuch
        \\R2 (a 0) resistor r=nofn(1)
        \\R3 (a 0) resistor r=0/0
        \\
    , &fakes, &.{ .{ .code = .undefined_name, .at = "R1 (a 0)", .arg = "nosuch" }, .{ .code = .unknown_function, .at = "R2 (a 0)", .arg = "nofn" }, .{ .code = .not_a_number, .at = "R3 (a 0)" } });
}

test "a subcircuit that cannot be compiled is refused with its code" {
    // Oracle: the titles in core/diag.zig and the guide, by hand.
    // "a name used twice in one block": a port twice; a parameter of the
    // header defined again by the body.
    try expectProblems(
        \\R0 (n0 0) resistor r=1
        \\.subckt s (p p) { R1 (p 0) resistor r=1 }
        \\.subckt s2 (q) a=1 {
        \\    .param a = 2
        \\    R1 (q 0) resistor r=a
        \\}
        \\X1 (n0 n0) s
        \\X2 (n0) s2
        \\
    , &fakes, &.{ .{ .code = .duplicate_name, .at = ".subckt s (p p)", .arg = "p" }, .{ .code = .duplicate_name, .at = ".param a = 2", .arg = "a" } });
    // "a parameter defined through itself": through another, and alone.
    try expectProblems(
        \\R0 (n0 0) resistor r=1
        \\.subckt s3 (p) a=b b=a { R1 (p 0) resistor r=1 }
        \\.subckt s4 (p) a=a+1 { R1 (p 0) resistor r=1 }
        \\X3 (n0) s3
        \\X4 (n0) s4
        \\
    , &fakes, &.{ .{ .code = .cyclic_parameter, .at = ".subckt s3", .arg = "a" }, .{ .code = .cyclic_parameter, .at = ".subckt s4", .arg = "a" } });
    // "a statement where it cannot stand": a body holds instances,
    // `.param` and `.model` (language.md:390); here an `.if`, a nested
    // `.subckt` and an analysis are refused, and none of their blocks
    // is entered.
    try expectProblems(
        \\R0 (n0 0) resistor r=1
        \\.subckt s (p) {
        \\    .model dloc diode is=1e-14
        \\    .if 1 { R1 (p 0) resistor r=1 }
        \\    .subckt inner (q) { R1 (q 0) resistor r=1 }
        \\    .op
        \\    R2 (p 0) resistor r=1
        \\}
        \\X1 (n0) s
        \\
    , &fakes, &.{ .{ .code = .misplaced, .at = ".if 1" }, .{ .code = .misplaced, .at = ".subckt inner" }, .{ .code = .misplaced, .at = ".op" } });
    // language.md:488-489: own, then the top level; never the subcircuit
    // the instance stands in. `k` is outer's, and inner reads it:
    // "a name nothing defines".
    try expectProblems(
        \\R0 (n0 0) resistor r=1
        \\.subckt outer (p) k=1 { X1 (p) inner }
        \\.subckt inner (q) { R1 (q 0) resistor r=k }
        \\X0 (n0) outer
        \\
    , &fakes, &.{.{ .code = .undefined_name, .at = "R1 (q 0)", .arg = "k" }});
}

test "subcircuits nest `depth_max` levels; one more, or a subcircuit that reaches itself, is refused" {
    // Oracle: language.md:472 ("Subcircuits nest 32 levels") and the old
    // reader's test of the same cap (src/frontend/tests/cards.zig:504-
    // 520), the named cap on both sides. 32 subcircuits each inside the
    // one before put the last 32 levels down: compiled, and the top
    // level has 32 levels below it. With 33 the instance of s32, which
    // stands in s31, is refused. Reached one level lower through `wrap`,
    // the chain of 32 ends at level 33: refused at wrap's instance, though
    // every template of the chain was compiled before. A subcircuit that
    // holds itself, or the one that holds it, has no last level.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqual(32, template.depth_max);
    const fits = try chain(a, template.depth_max, "X0 (n0) s0\n");
    var g = try read(fits);
    defer g.deinit();
    var d = try declare.declare(a, &g.deck);
    const t = try template.compile(a, &g.deck, &d, &fakes);
    try testing.expectEqual(0, t.diags.items.len);
    try testing.expectEqual(template.depth_max, t.list.items(.height)[0]);
    try expectProblems(try chain(a, template.depth_max + 1, "X0 (n0) s0\n"), &fakes, &.{.{ .code = .hierarchy_too_deep, .at = "X1 (p) s32" }});
    try expectProblems(try chain(a, template.depth_max, "X0 (n0) s0\n.subckt wrap (p) { X9 (p) s0 }\nXw (n0) wrap\n"), &fakes, &.{.{ .code = .hierarchy_too_deep, .at = "X9 (p) s0" }});
    try expectProblems(
        \\R0 (n0 0) resistor r=1
        \\.subckt loop (p) { X1 (p) loop }
        \\.subckt ping (p) { X2 (p) pong }
        \\.subckt pong (p) { X3 (p) ping }
        \\X4 (n0) loop
        \\X5 (n0) ping
        \\
    , &fakes, &.{ .{ .code = .hierarchy_too_deep, .at = "X1 (p) loop" }, .{ .code = .hierarchy_too_deep, .at = "X3 (p) ping" } });
}

test "a default reads other own parameters `globals.depth_max` deep; one more is refused" {
    // Oracle: the named cap, both sides (the cap of a chain of globals,
    // globals.zig). a0=a1, a1=a2, ... written first to last, the last
    // one = 1: placing a0 reads k parameters deep to reach a<k>. With 64
    // the deepest read is 63 deep: every default is placed, the last one
    // first, and a frame has 1 in every slot. With 65, a64 is 64 deep:
    // `too_deep` at the header, with its name.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqual(64, globals.depth_max);
    for ([_]usize{ globals.depth_max, globals.depth_max + 1 }) |n| {
        var src: std.ArrayList(u8) = .empty;
        try src.appendSlice(a, "R0 (n0 0) resistor r=1\n.subckt s (p)");
        for (0..n) |k| {
            if (k + 1 < n) try src.print(a, " a{d}=a{d}", .{ k, k + 1 }) else try src.print(a, " a{d}=1", .{k});
        }
        try src.appendSlice(a, " { R1 (p 0) resistor r=a0 }\nX1 (n0) s\n");
        if (n > globals.depth_max) {
            try expectProblems(src.items, &fakes, &.{.{ .code = .too_deep, .at = ".subckt s", .arg = "a64" }});
            continue;
        }
        var g = try read(src.items);
        defer g.deinit();
        var d = try declare.declare(a, &g.deck);
        const t = try template.compile(a, &g.deck, &d, &fakes);
        try testing.expectEqual(0, t.diags.items.len);
        try testing.expectEqual(n - 1, t.slots.items(.key)[t.list.items(.slots)[1]]);
        const given = try a.alloc(f64, n);
        @memset(given, std.math.nan(f64));
        for (try frameOf(a, &d.scope, &t, 1, given)) |x| try testing.expectEqual(1, x);
    }
}

test "the docs twin `include_lib`: a problem is reported in the file its statement stands in" {
    // Oracle: the twin's three files, by hand, compiled against a table
    // with no resistor and no isource. The deck is file 0, models.esp.lib
    // file 1 and divider.esp.inc file 2, in the order the deck names
    // them. I1 and D1 stand in the deck; R1 and R2 stand in the divider,
    // which X1 reaches. D1 names `dlib`, the diode `.model` of the
    // section `slow` (models.esp.lib), and compiles.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var deck = try esp.parse(a, testing.io, .{ .path = "tests/lang/examples/include_lib.esp" });
    try testing.expectEqual(0, deck.diags.items.len);
    var d = try declare.declare(a, &deck);
    try testing.expectEqual(0, d.diags.len);
    const t = try template.compile(a, &deck, &d, fakes[1..]);
    var have: std.ArrayList(u8) = .empty;
    for (t.diags.items) |x| try have.print(a, "{d}:{t}@{d}:{s}\n", .{ @backingInt(x.file), x.code, x.at, if (x.arg == 0) "" else deck.names.str(@fromBackingInt(x.arg)) });
    const top = deck.files.items(.bytes)[0];
    const inc = deck.files.items(.bytes)[2];
    try testing.expect(std.mem.endsWith(u8, deck.files.items(.path)[2], "divider.esp.inc"));
    const want = try std.fmt.allocPrint(a, "0:unknown_master@{d}:\n2:unknown_master@{d}:\n2:unknown_master@{d}:\n", .{ std.mem.find(u8, top, "I1 (0 a)").?, std.mem.find(u8, inc, "R1 (top mid)").?, std.mem.find(u8, inc, "R2 (mid bot)").? });
    try testing.expectEqualStrings(want, have.items);
}

test "an allocation failure while templates compile is OutOfMemory, with nothing leaked" {
    // Oracle: std.testing.checkAllAllocationFailures over a deck that
    // takes every path: own parameters of the header and the body, one
    // read through another, a tape, a number, `m`, a subcircuit inside
    // a subcircuit, a local net, and one row (`zz`).
    const S = struct {
        fn run(gpa: Allocator, src: []const u8) !void {
            var arena: std.heap.ArenaAllocator = .init(gpa);
            defer arena.deinit();
            var deck = try esp.parse(arena.allocator(), testing.io, .{ .path = "deck.esp", .bytes = src });
            try testing.expectEqual(0, deck.diags.items.len);
            var d = try declare.declare(arena.allocator(), &deck);
            const t = try template.compile(arena.allocator(), &deck, &d, &fakes);
            try testing.expectEqual(1, t.diags.items.len);
        }
    };
    const src =
        \\.param g = 3
        \\.subckt s (p) b=a+g a=1 {
        \\    .param c = b*2
        \\    R1 (p x) resistor r=c m=2
        \\    X2 (x) leaf a=b
        \\}
        \\.subckt leaf (q) a=9 { R1 (q 0) resistor r=a zz=1 }
        \\X1 (n) s b=4
        \\
    ;
    try testing.checkAllAllocationFailures(testing.allocator, S.run, .{src});
}
