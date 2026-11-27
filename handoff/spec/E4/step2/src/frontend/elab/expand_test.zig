//! Tests of the expansion, `expand.expand`, over decks read by the
//! reader's `parse`, declared by `declare` and compiled by
//! `template.compile`, with a small device table in place of the
//! catalog's. Oracles: docs/using/language.md "Names", "Subcircuits",
//! "Parameters and functions", each row worked out by hand in the test's
//! comment; the names the old reader gave the docs example
//! `opamp_subckt`, recorded from `nldump --text` in
//! tools/flat_name.zig:96-110; the old reader's net order
//! (src/frontend/Netlist/reader_nets.zig:76-82) and its `m` product
//! (src/frontend/tests/cards.zig:381-421, reader_card.zig:177-193); the
//! `W == 1` instantiation, bit for bit, for every lane width; a failing
//! allocator. A whole-number value is compared exactly; 1e-12 is the
//! reader's own accuracy for a literal with a decimal fraction carried
//! through a few roundings.
//!
//! Contents:
//! - `Fake`'s `pub fn resolve(d: *const Fake, key: []const u8) ?core.design.ParamId`:
//!   public only because `template.compile` and `expand.expand` call it

const std = @import("std");
const testing = std.testing;
const core = @import("core");
const rows = @import("../esp/rows.zig");
const esp = @import("../esp/root.zig");
const read = @import("../esp/testing.zig").read;
const Want = @import("../esp/testing.zig").Want;
const declare = @import("declare.zig");
const template = @import("template.zig");
const expand = @import("expand.zig");
const Allocator = std.mem.Allocator;

/// A device as the catalog's `Descriptor` shows it: the fields and the
/// method the elaborator reads. A key's ordinal is its place in `keys`.
const Fake = struct {
    primitive: []const u8,
    pins_shown: u8,
    pins_required: u8,
    keys: []const []const u8,

    pub fn resolve(d: *const Fake, key: []const u8) ?core.design.ParamId {
        for (d.keys, 0..) |k, i| {
            const id: core.design.ParamId = @fromBackingInt(@as(u16, @intCast(i)));
            if (std.mem.eql(u8, k, key)) return id;
        }
        return null;
    }
};

/// The tests' device table, rows 0 to 7. Every row that may take a
/// multiplier has one, so which devices take the product above them is
/// decided by the expansion's rule alone: `vcvs` and `vsource` have an
/// `mfactor` and still take none. `vccs` has its own `m`; `inductor`
/// has neither, and shows three pins where it needs two.
const fakes = [_]Fake{
    .{ .primitive = "resistor", .pins_shown = 2, .pins_required = 2, .keys = &.{ "r", "tc1", "mfactor" } },
    .{ .primitive = "capacitor", .pins_shown = 2, .pins_required = 2, .keys = &.{ "c", "mfactor" } },
    .{ .primitive = "vcvs", .pins_shown = 4, .pins_required = 4, .keys = &.{ "gain", "mfactor" } },
    .{ .primitive = "vccs", .pins_shown = 4, .pins_required = 4, .keys = &.{ "gain", "m" } },
    .{ .primitive = "vsource", .pins_shown = 2, .pins_required = 2, .keys = &.{ "dc", "mfactor" } },
    .{ .primitive = "isource", .pins_shown = 2, .pins_required = 2, .keys = &.{ "dc", "mfactor" } },
    .{ .primitive = "inductor", .pins_shown = 3, .pins_required = 2, .keys = &.{"l"} },
    .{ .primitive = "tline", .pins_shown = 4, .pins_required = 4, .keys = &.{ "z0", "td", "f", "nl" } },
};

// ---- private ----

/// Declares, compiles and expands `deck` `W` lanes wide. The deck
/// declares and compiles with no problem.
fn expandDeck(comptime W: comptime_int, a: Allocator, deck: *rows.Deck) !expand.Expanded {
    var d = try declare.declare(a, deck);
    try testing.expectEqual(0, d.diags.len);
    const t = try template.compile(a, deck, &d, &fakes);
    try testing.expectEqual(0, t.diags.items.len);
    return expand.expand(W, a, deck, &d, &t, &fakes);
}

/// The design as text. One line `nodes` with each node's name, then
/// `/<owner>` when its owner is not the top level. Then one line per
/// device: `d<device> <name> (<nodes>)`, a pin left out as `-`, then
/// ` o<owner>` when not the top level, then each write as
/// ` <ordinal>:<value>`: a whole number as itself, any other as `num`.
fn dump(a: Allocator, deck: *const rows.Deck, ds: core.Design) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, "nodes");
    for (ds.node_names, ds.node_owner) |n, o| {
        try out.print(a, " {s}", .{deck.names.str(n)});
        if (o > 0) try out.print(a, "/{d}", .{o});
    }
    try out.append(a, '\n');
    for (ds.batches) |b| {
        for (0..b.count()) |k| {
            try out.print(a, "d{d} {s} (", .{ @backingInt(b.device), deck.names.str(b.names[k]) });
            for (b.pins[k * b.pins_per ..][0..b.pins_per], 0..) |pin, i| {
                if (i > 0) try out.append(a, ' ');
                if (pin == .none) try out.append(a, '-') else try out.appendSlice(a, deck.names.str(ds.node_names[@backingInt(pin)]));
            }
            try out.append(a, ')');
            if (b.owners[k] > 0) try out.print(a, " o{d}", .{b.owners[k]});
            for (b.first[k]..b.first[k + 1]) |w| {
                const v = ds.value[w];
                if (@floor(v) == v and @abs(v) < 1e15) try out.print(a, " {d}:{d}", .{ @backingInt(ds.param[w]), @as(i64, @intFromFloat(v)) }) else try out.print(a, " {d}:num", .{@backingInt(ds.param[w])});
            }
            try out.append(a, '\n');
        }
    }
    return out.items;
}

/// The value of write `q` of instance `k` of batch `b`.
fn valueOf(ds: core.Design, b: usize, k: usize, q: usize) f64 {
    return ds.value[ds.batches[b].first[k] + q];
}

/// Reads `src` and expands it, and compares the expansion's problems
/// with `want`, row by row. The deck reads, declares and compiles with
/// no problem.
fn expectProblems(src: []const u8, want: []const Want) !void {
    var g = try read(src);
    defer g.deinit();
    try g.expectRows(&.{});
    const a = g.arena.allocator();
    const x = try expandDeck(1, a, &g.deck);
    var have: std.ArrayList(u8) = .empty;
    var need: std.ArrayList(u8) = .empty;
    for (x.diags) |d| try have.print(a, "{t}@{d}:{s}\n", .{ d.code, d.at, if (d.arg == 0) "" else g.deck.names.str(@fromBackingInt(d.arg)) });
    for (want) |w| try need.print(a, "{t}@{d}:{s}\n", .{ w.code, std.mem.find(u8, src, w.at).?, w.arg });
    try testing.expectEqualStrings(need.items, have.items);
}

test "the docs twin `opamp_subckt`: the old reader's names, its net order, and each value" {
    // Oracle 1: the names the old reader gave docs/examples/opamp_subckt.sp
    // (tools/flat_name.zig:96-110, read off `nldump --text`): the cards
    // vin, r1, r2, rl and x1.e1, x1.r1, x1.c1, x1.e2, x1.ro; the nets
    // x1.int, x1.p1, x1.drv beside 0, in, inv, out. Oracle 2: the old
    // reader numbers a net where it first meets it, card by card
    // (reader_nets.zig:76-82): vin gives in, r1 inv, r2 out, X1 (0 inv
    // out) nothing new, then inside X1 e1 gives x1.int, r1 x1.p1, e2
    // x1.drv; x1's nets and devices are owned by X1, owner 1. Oracle 3:
    // the twin's text and exact arithmetic: rin 1k, rf 10k, rl 10k; X1
    // sets a0 = 200k, so e1's gain is 200000, ro is rout = 10, e2's gain
    // is 1; c1 is 1uF = 1e-6 and x1.r1 = 1/(2*3.14159265*10*1e-6) =
    // 1e12/62831853 = 15915.494327375638... A source's `dc` is E6's.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var deck = try esp.parse(a, testing.io, .{ .path = "tests/lang/examples/opamp_subckt.esp" });
    try testing.expectEqual(0, deck.diags.items.len);
    const x = try expandDeck(1, a, &deck);
    try testing.expectEqual(0, x.diags.len);
    try testing.expectEqualStrings(
        \\nodes 0 in inv out x1.int/1 x1.p1/1 x1.drv/1
        \\d0 r1 (in inv) 0:1000
        \\d0 r2 (inv out) 0:10000
        \\d0 x1.r1 (x1.int x1.p1) o1 0:num
        \\d0 x1.ro (x1.drv out) o1 0:10
        \\d0 rl (out 0) 0:10000
        \\d1 x1.c1 (x1.p1 0) o1 0:num
        \\d2 x1.e1 (x1.int 0 0 inv) o1 0:200000
        \\d2 x1.e2 (x1.drv 0 x1.p1 0) o1 0:1
        \\d4 vin (in 0)
        \\
    , try dump(a, &deck, x.design));
    try testing.expectApproxEqRel(@as(f64, 15915.494327375639), valueOf(x.design, 0, 2, 0), 1e-12);
    try testing.expectApproxEqRel(@as(f64, 1e-6), valueOf(x.design, 1, 0, 0), 1e-12);
    try testing.expectEqual(9, x.design.deviceCount());
}

test "the docs twins `divider` and `rc_lowpass`: flat decks, one batch a device" {
    // Oracle: the twins' text by hand. divider: V1 (in 0), R1 (in out)
    // 1k, R2 (out 0) 3k; nets in, out. rc_lowpass: R1 1k, C1 159nF on
    // (out 0). A batch's writes are one run of `param`, in batch order
    // and then instance order: resistors first, rows 0 and 1.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var divider = try esp.parse(a, testing.io, .{ .path = "tests/lang/examples/divider.esp" });
    const x = try expandDeck(1, a, &divider);
    try testing.expectEqual(0, x.diags.len);
    try testing.expectEqualStrings(
        \\nodes 0 in out
        \\d0 r1 (in out) 0:1000
        \\d0 r2 (out 0) 0:3000
        \\d4 v1 (in 0)
        \\
    , try dump(a, &divider, x.design));
    try testing.expectEqualSlices(u32, &.{ 0, 1, 2 }, x.design.batches[0].first);
    try testing.expectEqualSlices(u32, &.{ 2, 2 }, x.design.batches[1].first);
    try testing.expectEqual(.none, x.design.batches[0].model[1]);
    var rc = try esp.parse(a, testing.io, .{ .path = "tests/lang/examples/rc_lowpass.esp" });
    const y = try expandDeck(1, a, &rc);
    try testing.expectEqual(0, y.diags.len);
    try testing.expectEqualStrings(
        \\nodes 0 in out
        \\d0 r1 (in out) 0:1000
        \\d1 c1 (out 0) 0:num
        \\d4 v1 (in 0)
        \\
    , try dump(a, &rc, y.design));
    try testing.expectApproxEqRel(@as(f64, 159e-9), valueOf(y.design, 1, 0, 0), 1e-12);
}

test "a port is the node its instance was given; a local is the instance's, named by its path; ground and `.global` nets are shared" {
    // Oracle: language.md "Names" and the old reader's net order
    // (reader_nets.zig:76-82), by hand. X1 (a b) gives a and b; in s the
    // ports gnd and vdd are those nodes, although one spells ground and
    // the other a `.global` net. s's local x is x1.x for X1 (owner 1) and
    // x2.x for X2 (owner 2), met in that order; R9's x is the top level's
    // own, and vdd is the shared net, both owned by the top level. L1
    // gives two of the inductor's three pins: the third is left out.
    var g = try read(
        \\.global vdd
        \\.subckt s (gnd vdd) {
        \\    R1 (gnd vdd) resistor r=1
        \\    R2 (x 0) resistor r=1
        \\    R3 (x ground) resistor r=1
        \\}
        \\X1 (a b) s
        \\X2 (b a) s
        \\R9 (x vdd) resistor r=1
        \\L1 (x 0) inductor l=2
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{});
    const a = g.arena.allocator();
    const x = try expandDeck(1, a, &g.deck);
    try testing.expectEqual(0, x.diags.len);
    try testing.expectEqualStrings(
        \\nodes 0 a b x1.x/1 x2.x/2 x vdd
        \\d0 x1.r1 (a b) o1 0:1
        \\d0 x1.r2 (x1.x 0) o1 0:1
        \\d0 x1.r3 (x1.x 0) o1 0:1
        \\d0 x2.r1 (b a) o2 0:1
        \\d0 x2.r2 (x2.x 0) o2 0:1
        \\d0 x2.r3 (x2.x 0) o2 0:1
        \\d0 r9 (x vdd) 0:1
        \\d6 l1 (x 0 -) 0:2
        \\
    , try dump(a, &g.deck, x.design));
}

test "a value is evaluated in the frame of each instance; `temper` is the deck's temperature" {
    // Oracle: language.md:488-491 and E3's frames by arithmetic
    // (template_test.zig, "a name is its own subcircuit's first"). X1
    // sets b = 6: a = 1, c = b*2 = 12, d = w = 7, so R1 = a = 1, R2 = g =
    // 3, R3 = c + d = 19, R4 = scaled(b) = b*5 = 30, and its X2 gives leaf
    // a = b = 6: leaf's R1 = a + w = 13. X0 sets nothing: b = a + g = 4,
    // c = 8, so R3 = 15, R4 = 20 and leaf's R1 = 4 + 7 = 11. At the top
    // level R9 = a = 5, and R8 = temper*2 = 154 at `.option temp=77`.
    // Owners in walk order: X1 1, its X2 2, X0 3, its X2 4.
    var g = try read(
        \\.param g = 3  a = 5  w = 7
        \\.option temp=77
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
        \\X0 (m) s
        \\R9 (n 0) resistor r=a
        \\R8 (n 0) resistor r=temper*2
        \\
    );
    defer g.deinit();
    try g.expectRows(&.{});
    const a = g.arena.allocator();
    const x = try expandDeck(1, a, &g.deck);
    try testing.expectEqual(0, x.diags.len);
    try testing.expectEqualStrings(
        \\nodes 0 n m
        \\d0 x1.r1 (n 0) o1 0:1
        \\d0 x1.r2 (n 0) o1 0:3
        \\d0 x1.r3 (n 0) o1 0:19
        \\d0 x1.r4 (n 0) o1 0:30
        \\d0 x1.x2.r1 (n 0) o2 0:13
        \\d0 x0.r1 (m 0) o3 0:1
        \\d0 x0.r2 (m 0) o3 0:3
        \\d0 x0.r3 (m 0) o3 0:15
        \\d0 x0.r4 (m 0) o3 0:20
        \\d0 x0.x2.r1 (m 0) o4 0:11
        \\d0 r9 (n 0) 0:5
        \\d0 r8 (n 0) 0:154
        \\
    , try dump(a, &g.deck, x.design));
}

test "an instance's `m` multiplies the multiplier of each device below it that takes one, level by level" {
    // Oracle: the old reader's test of the same deck, re-spelled
    // (src/frontend/tests/cards.zig:381-421, from ngspice's
    // inpcom.c:4227-4344), and its set of devices (reader_card.zig:182:
    // not V, E, H, T or a v= B), by hand. The product above X1's devices
    // is 2, above X3's X2's 4 (k*2) times 5 (w) = 20, above X4's 1 (cell
    // is under a multiplier through X1, so every instance of it writes
    // one: spec 2.3 and decision 3, not the old reader, which wrote no m
    // for a product of 1, cards.zig:414). R1's own m=3 is its mfactor (ordinal 2): 6, 60, 3. C1 and I1
    // have none: the product is one more write of their mfactor (1): 2,
    // 20, 1. G1's own `m` (ordinal 1) is 2: 4, 40, 2. V1 and E1 have an
    // mfactor and take nothing; L1 has no multiplier. `own` declares `m`:
    // X5's m=4 is its parameter, R1 = 2000/4 = 500, and nothing above it
    // multiplies.
    var g = try read(
        \\.param k = 2
        \\.subckt cell (p) {
        \\    R1 (p 0) resistor r=2k m=3
        \\    C1 (p 0) capacitor c=1
        \\    V1 (p q) vsource
        \\    E1 (q 0 p 0) vcvs gain=1
        \\    I1 (0 p) isource
        \\    G1 (q 0 p 0) vccs gm=1 m=2
        \\    L1 (p 0) inductor l=1
        \\}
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
    const x = try expandDeck(1, a, &g.deck);
    try testing.expectEqual(0, x.diags.len);
    try testing.expectEqualStrings(
        \\nodes 0 a x1.q/1 b x3.x2.q/3 c x4.q/4 d
        \\d0 x1.r1 (a 0) o1 0:2000 2:6
        \\d0 x3.x2.r1 (b 0) o3 0:2000 2:60
        \\d0 x4.r1 (c 0) o4 0:2000 2:3
        \\d0 x5.r1 (d 0) o5 0:500
        \\d1 x1.c1 (a 0) o1 0:1 1:2
        \\d1 x3.x2.c1 (b 0) o3 0:1 1:20
        \\d1 x4.c1 (c 0) o4 0:1 1:1
        \\d2 x1.e1 (x1.q 0 a 0) o1 0:1
        \\d2 x3.x2.e1 (x3.x2.q 0 b 0) o3 0:1
        \\d2 x4.e1 (x4.q 0 c 0) o4 0:1
        \\d3 x1.g1 (x1.q 0 a 0) o1 0:1 1:4
        \\d3 x3.x2.g1 (x3.x2.q 0 b 0) o3 0:1 1:40
        \\d3 x4.g1 (x4.q 0 c 0) o4 0:1 1:2
        \\d4 x1.v1 (a x1.q) o1
        \\d4 x3.x2.v1 (b x3.x2.q) o3
        \\d4 x4.v1 (c x4.q) o4
        \\d5 x1.i1 (0 a) o1 1:2
        \\d5 x3.x2.i1 (0 b) o3 1:20
        \\d5 x4.i1 (0 c) o4 1:1
        \\d6 x1.l1 (a 0 -) o1 0:1
        \\d6 x3.x2.l1 (b 0 -) o3 0:1
        \\d6 x4.l1 (c 0 -) o4 0:1
        \\
    , try dump(a, &g.deck, x.design));
}

test "a value that is no number for some instance is one row at its statement" {
    // Oracle: core/diag.zig's title "a value that is not a real number",
    // by hand. sqrt(a-2) is NaN for X1 (a = 1) and X3 (a = 0), sqrt(2) for
    // X2; sqrt(a-3) NaN for X1 and X3, 1 for X2: one row at s's R1 however many
    // instances and values. In outer, w = 1 makes
    // the value X1 hands to s NaN: one row at that X1. Templates are
    // valued from the top down: outer before s.
    try expectProblems(
        \\R0 (n0 0) resistor r=1
        \\.subckt s (p) a=1 { R1 (p 0) resistor r=sqrt(a-2) tc1=sqrt(a-3) }
        \\.subckt outer (p) w=1 { X1 (p) s a=sqrt(w-2) }
        \\X1 (n0) s a=1
        \\X2 (n0) s a=4
        \\X3 (n0) s a=0
        \\X4 (n0) outer
        \\
    , &.{ .{ .code = .not_a_number, .at = "X1 (p) s a=sqrt" }, .{ .code = .not_a_number, .at = "R1 (p 0) resistor r=sqrt" } });
}

test "a name a flattened one meets again is refused; a design past `rows_max` rows is refused before it is built" {
    // Oracle: language.md "Names" (a name may hold a dot; inside an
    // instance a name is its path joined by dots), by hand: the top
    // level's net x1.q and device x1.r1 are the names X1's local and
    // device flatten to. core/diag.zig's titles.
    try expectProblems(
        \\.subckt s (p) { R1 (p q) resistor r=1 }
        \\X1 (a) s
        \\R2 (x1.q 0) resistor r=1
        \\x1.r1 (a 0) resistor r=1
        \\
    , &.{ .{ .code = .duplicate_name, .at = "R2 (x1.q", .arg = "x1.q" }, .{ .code = .duplicate_name, .at = "x1.r1 (a 0)", .arg = "x1.r1" } });
    // The named cap, by arithmetic: s0 to s31 each hold two instances of
    // the next, 32 levels (within `template.depth_max`). Counted from
    // the top down, the instances made are R0 and X0 (2), then 2 per
    // instance of s_k, whose count is 2^k: 2^(k+2) after s_k. After s29,
    // 2^31; s30's X1 adds 2^30, its X2 2^30 more: 2^32 > `rows_max` =
    // 2^32 - 2, refused there. Nothing is allocated for 2^32 rows.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqual((1 << 32) - 2, expand.rows_max);
    var src: std.ArrayList(u8) = .empty;
    try src.appendSlice(a, "R0 (n0 0) resistor r=1\nX0 (n0) s0\n");
    for (0..31) |k| try src.print(a, ".subckt s{d} (p) {{\n    X1 (p) s{d}\n    X2 (p) s{d}\n}}\n", .{ k, k + 1, k + 1 });
    try src.appendSlice(a, ".subckt s31 (p) { R1 (p 0) resistor r=1 }\n");
    try expectProblems(src.items, &.{.{ .code = .design_too_large, .at = "X2 (p) s31" }});
}

test "every lane width gives the bits of one lane, at every place a block can end" {
    // Oracle: the `W == 1` instantiation, bit for bit (expr_lanes.zig:
    // lanes never mix). `cell` has `n` instances, n in 0, 1, W-1, W,
    // W+1, 2W+3: whole blocks of W, the four-lane tail and the one-lane
    // tail. Each instance sets its own a, b and m; the tapes read slots,
    // a body parameter, a global, `temper` and library calls (`exp`,
    // `sqrt`), and the leaf's values read what the cell handed it. The
    // widths: the one `expand` is called with on this target, and 32.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    inline for (.{ expand.width, 32 }) |W| {
        for ([_]usize{ 0, 1, W - 1, W, W + 1, 2 * W + 3 }) |n| {
            var src: std.ArrayList(u8) = .empty;
            try src.appendSlice(a,
                \\.param g = 3
                \\.subckt cell (p) a=1 b=2 {
                \\    .param c = a*b + g
                \\    R1 (p 0) resistor r=exp(a/7)*c+b tc1=a-b
                \\    C1 (p q) capacitor c=1/(a+c)
                \\    X1 (q) leaf k=sqrt(a*c)
                \\}
                \\.subckt leaf (q) k=1 { R1 (q 0) resistor r=k*k+temper m=k/3 }
                \\R0 (n0 0) resistor r=1
                \\
            );
            for (0..n) |i| try src.print(a, "X{d} (n{d}) cell a={d}.25 b={d} m={d}\n", .{ i, i, i, i % 5, i % 3 + 1 });
            var g = try read(src.items);
            defer g.deinit();
            const ga = g.arena.allocator();
            const wide = try expandDeck(W, ga, &g.deck);
            const one = try expandDeck(1, ga, &g.deck);
            try testing.expectEqual(0, wide.diags.len);
            try testing.expectEqual(0, one.diags.len);
            try testing.expectEqual(1 + 3 * n, wide.design.deviceCount());
            const bytes = std.mem.sliceAsBytes;
            try testing.expectEqualSlices(u8, bytes(one.design.value), bytes(wide.design.value));
            try testing.expectEqualSlices(u8, bytes(one.design.param), bytes(wide.design.param));
            try testing.expectEqualSlices(u8, bytes(one.design.node_names), bytes(wide.design.node_names));
            try testing.expectEqualStrings(try dump(ga, &g.deck, one.design), try dump(ga, &g.deck, wide.design));
        }
    }
}

test "an allocation failure while a design expands is OutOfMemory, with nothing leaked" {
    // Oracle: std.testing.checkAllAllocationFailures over a deck that
    // takes every path: a frame default and a set slot, a tape, a body
    // parameter, a multiplier taken and one appended, a local net, a
    // `.global` net, a pin left out.
    const S = struct {
        fn run(gpa: Allocator, src: []const u8) !void {
            var arena: std.heap.ArenaAllocator = .init(gpa);
            defer arena.deinit();
            var deck = try esp.parse(arena.allocator(), testing.io, .{ .path = "deck.esp", .bytes = src });
            try testing.expectEqual(0, deck.diags.items.len);
            const x = try expandDeck(4, arena.allocator(), &deck);
            try testing.expectEqual(0, x.diags.len);
        }
    };
    const src =
        \\.global vdd
        \\.param g = 3
        \\.subckt s (p) b=a+g a=1 {
        \\    .param c = b*2
        \\    R1 (p x) resistor r=c m=2
        \\    C1 (x vdd) capacitor c=1
        \\    X2 (x) leaf a=b
        \\}
        \\.subckt leaf (q) a=9 { L1 (q 0) inductor l=a }
        \\X1 (n) s b=4 m=3
        \\
    ;
    try testing.checkAllAllocationFailures(testing.allocator, S.run, .{src});
}
