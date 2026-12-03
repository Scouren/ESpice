//! Tests of `publish.publish`: the rows a bound design's names take, and
//! the deck the plan and the report become. Each design is elaborated
//! over the device table `testing.fakes`; what binding made of it is
//! written by hand, as the old pass numbers rows: batches in the order of
//! the legacy card letters (`vlifhwkabcdeg...`), a node's row where a pin
//! first meets it, an instance's branch right after its pins, a ground
//! pin's row the trash row n (src/device/layout.zig:78). Oracles: the old
//! pass's rules, applied by hand: src/frontend/Circuit/net_builder.zig
//! `publish` (branch probes of the V, L and E tables, then every named
//! node by row; the last net as the output node), net_card.zig:100-178
//! (the V and I tables, the first V as the drive, the AC rows, an I's
//! scaled by its `m`), Jobs/prepared_deck.zig `frozenIndices` and
//! `portCounts`; core/plan.zig, report.zig and deck.zig for the
//! columns; a failing allocator. Run from the top of the worktree: the
//! twin is read from `tests/lang/examples/`.

const std = @import("std");
const testing = std.testing;
const core = @import("core");
const esp = @import("../esp/root.zig");
const elab = @import("root.zig");
const publish = @import("publish.zig");
const fakes = @import("testing.zig").fakes;
const Allocator = std.mem.Allocator;

/// The divider of the docs twin, bound: V1 numbers `in` 1 and its branch
/// 2, R1 numbers `out` 3 (src/device/tests/build.zig, the divider derived
/// by hand); n = 4. The design's batches are r1, r2 (0) and v1 (1).
const divider_bound: publish.Bound = .{ .n = 4, .node_rows = &.{ 0, 1, 3 }, .batches = &.{
    .{ .design = 1, .role = .vsource, .ports = 2, .n_u = 3, .rows = &.{ 1, 4, 2 } },
    .{ .design = 0, .role = .other, .ports = 2, .n_u = 2, .rows = &.{ 1, 3, 3, 4 } },
} };

// ---- private ----

/// The deck's row columns as text: `probes` row:label each; `drive` the
/// source node and branch, `output` the output node, `zero` how many of
/// the `ac_drive` entries are +0 of how many; `v` and `i` the binding
/// rows; `ac` each AC row; `cards` device:name:index each; `ports` the
/// emir ports; the device count.
fn text(a: Allocator, dk: core.Deck) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, "probes");
    for (dk.probes, dk.probe_labels) |p, l| try out.print(a, " {d}:{s}", .{ p, l });
    var zero: usize = 0;
    for (dk.ac_drive) |x| zero += @intFromBool(@as(u64, @bitCast(x)) == 0);
    try out.print(a, "\ndrive {d} {d} output {d} zero {d}/{d}\nv", .{ dk.source_node, dk.source_branch, dk.output_node, zero, dk.ac_drive.len });
    const b = dk.bindings;
    for (b.v_names, b.v_branches, b.v_pos, b.v_neg, b.v_distof1, b.v_distof2) |n, br, p, q, d1, d2| try out.print(a, " {s}:{d}:{d}:{d}:{d}:{d}:{d}:{d}", .{ n, br, p, q, d1[0], d1[1], d2[0], d2[1] });
    try out.appendSlice(a, "\ni");
    for (b.i_names, b.i_pos, b.i_neg) |n, p, q| try out.print(a, " {s}:{d}:{d}", .{ n, p, q });
    try out.appendSlice(a, "\nac");
    for (b.ac_sources) |s| try out.print(a, " {s}:{d}:{d}:{d}:{d}:{d}:{d}", .{ s.name, s.pos, s.neg, s.re, s.im, s.unit[0], s.unit[1] });
    try out.appendSlice(a, "\ncards");
    for (dk.cards) |c| try out.print(a, " d{d}:{s}:{d}", .{ @backingInt(c.type), c.name, c.index });
    try out.appendSlice(a, "\nports");
    for (dk.emir_ports) |p| try out.print(a, " {d}", .{p});
    try out.print(a, "\ndevices {d} ports {d}\n", .{ dk.n_devices, b.ports.len });
    return out.items;
}

/// Reads `src`, elaborates it with no problem and every statement read.
fn elaborated(a: Allocator, src: []const u8) !struct { esp.Deck, elab.Elaborated } {
    var deck = try esp.parse(a, testing.io, .{ .path = "deck.esp", .bytes = src });
    try testing.expectEqual(0, deck.diags.items.len);
    const e = try elab.elaborate(a, &deck, &fakes);
    try testing.expectEqual(0, e.diags.len);
    try testing.expectEqual(std.math.maxInt(u32), e.unread);
    return .{ deck, e };
}

test "the docs twin `divider`, bound: its probes, its drive, its output node, its source rows and its cards" {
    // Oracle: the old pass by hand over `divider_bound`. Probes: V1's
    // branch 2 as i(v1), then the named rows 1 (in) and 3 (out). The
    // drive is V1: node 1, branch 2. The output node is the last net,
    // out: 3. V1's binding row is branch 2, pos 1, neg ground 0, no
    // distortion tones; its AC row drives its branch (ground, 2) with a
    // zero phasor of unit 1. Cards in bound order: v1 (device 4), then
    // r1, r2 (device 0) at their places 0 and 1. Ports: 2 and 2.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var deck = try esp.parse(a, testing.io, .{ .path = "tests/lang/examples/divider.esp" });
    var e = try elab.elaborate(a, &deck, &fakes);
    const dk = try publish.publish(a, &deck, &e, divider_bound);
    try testing.expectEqualStrings(
        \\probes 2:i(v1) 1:v(in) 3:v(out)
        \\drive 1 2 output 3 zero 8/8
        \\v v1:2:1:0:0:0:0:0
        \\i
        \\ac v1:0:2:0:0:1:0
        \\cards d4:v1:0 d0:r1:0 d0:r2:1
        \\ports 2 2
        \\devices 3 ports 0
        \\
    , try text(a, dk));
    try testing.expectEqualStrings("r2", dk.card_names.get(@fromBackingInt(0), 1).?);
    try testing.expectEqualStrings("v1", dk.card_names.get(@fromBackingInt(4), 0).?);
    try testing.expectEqual(1, dk.card_models.starts.len);
    try testing.expectEqual(0, dk.card_models.names.len);
    try testing.expectEqualStrings("Voltage divider", dk.title);
    try testing.expectEqual(e.plan.queries.ptr, dk.queries.ptr);
}

test "a reordered batch, a current source with `m`, an inductor and two vcvs, bound" {
    // Oracle: the old pass by hand. Nodes in walk order: 0, a, b, c, e,
    // f. Bound in letter order: V1 numbers a 1, its branch 2; L1 b 3, c
    // 4, its branch 5; I1 nothing new; E1 e 6, its branch 7; E2 f 8, its
    // branch 9; R1 nothing new; n = 10. Binding put E2 before E1 (ids 1,
    // 0), so e1 is at place 1 and e2 at place 0, and each probe reads its
    // own instance's branch. Probes: the V, L and E branches in that
    // order, each instance in deck order, then rows 1, 3, 4, 6, 8. The
    // output node is f: 8. I1 (0 b) has pos 0 and neg 3; its `m=2` is its
    // mfactor (key 1 of `fakes`' isource), so its AC row's unit is 2.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const deck, var e = try elaborated(a,
        \\V1 (a 0) vsource dc=2V
        \\I1 (0 b) isource dc=1mA m=2
        \\R1 (a b) resistor r=1k
        \\L1 (b c) inductor l=1
        \\E1 (e 0 b 0) vcvs gain=3
        \\E2 (f 0 b 0) vcvs gain=1
        \\
    );
    const bound: publish.Bound = .{ .n = 10, .node_rows = &.{ 0, 1, 3, 4, 6, 8 }, .batches = &.{
        .{ .design = 2, .role = .vsource, .ports = 2, .n_u = 3, .rows = &.{ 1, 10, 2 } },
        .{ .design = 4, .role = .branch, .ports = 2, .n_u = 3, .rows = &.{ 3, 4, 5 } },
        .{ .design = 3, .role = .isource, .ports = 2, .n_u = 2, .rows = &.{ 10, 3 }, .mult = @fromBackingInt(1) },
        .{ .design = 1, .role = .branch, .ports = 4, .n_u = 5, .rows = &.{ 8, 10, 3, 10, 9, 6, 10, 3, 10, 7 }, .ids = &.{ 1, 0 } },
        .{ .design = 0, .role = .other, .ports = 2, .n_u = 2, .rows = &.{ 1, 3 } },
    } };
    const dk = try publish.publish(a, &deck, &e, bound);
    try testing.expectEqualStrings(
        \\probes 2:i(v1) 5:i(l1) 7:i(e1) 9:i(e2) 1:v(a) 3:v(b) 4:v(c) 6:v(e) 8:v(f)
        \\drive 1 2 output 8 zero 20/20
        \\v v1:2:1:0:0:0:0:0
        \\i i1:0:3
        \\ac v1:0:2:0:0:1:0 i1:0:3:0:0:2:0
        \\cards d4:v1:0 d6:l1:0 d5:i1:0 d2:e1:1 d2:e2:0 d0:r1:0
        \\ports 2 2 2 4 2
        \\devices 6 ports 0
        \\
    , try text(a, dk));
}

test "sources' AC rows and the drive they add up to, a voltage source's tones, and a pwl's tail, bound" {
    // Oracle: the old pass by hand (net_card.zig:100-178, net_cards.zig
    // `sourceAc` and `sourceDisto`, net_publish.zig `acExcitation`). Nodes
    // in walk order: 0, a, c, and V2's joint (named ""). Bound in letter
    // order: V1 numbers a 1, its branch 2; V2 c 3, the joint 4, its
    // branch 5; its tail's source its branch 6; I1, R1 nothing new; n = 7.
    // Probes: the branches of V1 and V2 (the tail's source is a card
    // alone), then the named rows 1 and 3; the output node is c, the last
    // named net: 3. V1's tones (0.5, 30) and (0.25, 0); V2's chain ends at
    // ground. AC rows: V1 2 at 90 degrees: unit (cos, sin) of the double
    // nearest pi/2, (6.123233995736766e-17, 1), times 2; V2 none: 0, unit
    // 1; I1 1 at 0 times its m = 2. The drive: each row's phasor added
    // at its - row: V1's at row 2 (and 7 + 2), I1's at row 1 (and 8).
    // Four statements make devices: V1, V2, I1, R1.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var pts: std.ArrayList(u8) = .empty;
    for (0..65) |k| try pts.print(a, "{s}({d}, 0)", .{ if (k == 0) "" else ", ", k });
    const src = try std.fmt.allocPrint(a, "V1 (a 0) vsource ac=2 acphase=90 distof1=(0.5, 30) distof2=0.25\nV2 (c 0) vsource wave=pwl(points=[{s}])\nI1 (0 a) isource ac=1 m=2\nR1 (a c) resistor r=1\n", .{pts.items});
    var deck = try esp.parse(a, testing.io, .{ .path = "deck.esp", .bytes = src });
    try testing.expectEqual(0, deck.diags.items.len);
    var e = try elab.elaborate(a, &deck, &@import("testing.zig").sources);
    try testing.expectEqual(0, e.diags.len);
    const bound: publish.Bound = .{ .n = 7, .node_rows = &.{ 0, 1, 3, 4 }, .batches = &.{
        .{ .design = 1, .role = .vsource, .ports = 2, .n_u = 3, .rows = &.{ 1, 7, 2, 3, 4, 5, 4, 7, 6 } },
        .{ .design = 2, .role = .isource, .ports = 2, .n_u = 2, .rows = &.{ 7, 1 }, .mult = @fromBackingInt(45) },
        .{ .design = 0, .role = .other, .ports = 2, .n_u = 2, .rows = &.{ 1, 3 } },
    } };
    const dk = try publish.publish(a, &deck, &e, bound);
    try testing.expectEqualSlices(u32, &.{ 2, 5, 1, 3 }, dk.probes);
    for (dk.probe_labels, [_][]const u8{ "i(v1)", "i(v2)", "v(a)", "v(c)" }) |l, w| try testing.expectEqualStrings(w, l);
    try testing.expectEqual(1, dk.source_node);
    try testing.expectEqual(2, dk.source_branch);
    try testing.expectEqual(3, dk.output_node);
    const b = dk.bindings;
    try testing.expectEqual(2, b.v_names.len);
    try testing.expectEqualSlices(u32, &.{ 2, 5 }, b.v_branches);
    try testing.expectEqualSlices(u32, &.{ 1, 3 }, b.v_pos);
    try testing.expectEqualSlices(u32, &.{ 0, 0 }, b.v_neg);
    try testing.expectEqualSlices([2]f64, &.{ .{ 0.5, 30 }, .{ 0, 0 } }, b.v_distof1);
    try testing.expectEqualSlices([2]f64, &.{ .{ 0.25, 0 }, .{ 0, 0 } }, b.v_distof2);
    try testing.expectEqualSlices(u32, &.{0}, b.i_pos);
    try testing.expectEqualSlices(u32, &.{1}, b.i_neg);
    const want = [_]core.query.Sens.AcSource{
        .{ .name = "v1", .pos = 0, .neg = 2, .re = 1.2246467991473532e-16, .im = 2, .unit = .{ 6.123233995736766e-17, 1 } },
        .{ .name = "v2", .pos = 0, .neg = 5, .re = 0, .im = 0, .unit = .{ 1, 0 } },
        .{ .name = "i1", .pos = 0, .neg = 1, .re = 2, .im = 0, .unit = .{ 2, 0 } },
    };
    try testing.expectEqual(want.len, b.ac_sources.len);
    for (want, b.ac_sources) |w, got| {
        try testing.expectEqualStrings(w.name, got.name);
        try testing.expectEqual(w.pos, got.pos);
        try testing.expectEqual(w.neg, got.neg);
        try testing.expectEqualSlices(f64, &.{ w.re, w.im, w.unit[0], w.unit[1] }, &.{ got.re, got.im, got.unit[0], got.unit[1] });
    }
    try testing.expectEqualSlices(f64, &.{ 0, 2, 1.2246467991473532e-16, 0, 0, 0, 0, 0, 0, 2, 0, 0, 0, 0 }, dk.ac_drive);
    var cards: std.ArrayList(u8) = .empty;
    for (dk.cards) |c| try cards.print(a, " d{d}:{s}:{d}", .{ @backingInt(c.type), c.name, c.index });
    try testing.expectEqualStrings(" d4:v1:0 d4:v2:1 d4:v2:2 d5:i1:0 d0:r1:0", cards.items);
    // The deck's device count is its statements' (the old pass's
    // `Netlist.deviceCount`, Jobs.zig): a tail's source is none.
    try testing.expectEqual(4, dk.n_devices);
}

test "every plan and report column reaches its deck field" {
    // Oracle: core/plan.zig, report.zig and deck.zig by hand: each column
    // has the deck field the old path filled from the same fact
    // (Jobs.zig `plan`), so a stage that fills a column later is
    // published with no edit to `publish`. Each column holds a value of
    // its own here; the deck must hold that very slice or value.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var deck = try esp.parse(a, testing.io, .{ .path = "tests/lang/examples/divider.esp" });
    var e = try elab.elaborate(a, &deck, &fakes);
    const ic = [_]core.Ic{.{ .node = 1, .value = 2 }};
    const nodeset = [_]core.Ic{.{ .node = 3, .value = 4 }};
    const uic = [_]core.Ic{.{ .node = 3, .value = 5 }};
    const overrides = [_]core.AcOverride{.{ .type = @fromBackingInt(0), .index = 0, .param_name = "r", .value = 1 }};
    const gaps = [_]core.NoiseGap{.{ .card = "r1", .key = "kf" }};
    const opvars = [_]core.OpVar{.{ .label = "@r1[i]", .batch = 1, .index = 0, .ports = 2 }};
    const extra = [_]u32{ 2, 1, 3, 4 };
    const extra_labels = [_][]const u8{ "", "", "", "" };
    const labels = [_][]const u8{"p=1"};
    const measures = [_]core.Measure{.{ .analysis = .op, .name = "m", .func = .find, .first = .{} }};
    const stims = [_]core.Stim{.{ .serial = 7 }};
    const times = [_]f64{1};
    e.plan.start = .{ .ic = &ic, .nodeset = &nodeset, .uic_ic = &uic };
    e.plan.sources.ac_overrides = &overrides;
    e.plan.admission = .{ .topology = .{ .cutset = "out" }, .noise_gaps = &gaps };
    e.plan.record.opvars = &opvars;
    e.plan.record.opvar_probes = &extra;
    e.plan.record.opvar_labels = &extra_labels;
    e.plan.variants = .{ .labels = &labels };
    e.plan.defaults.temp_c = 50;
    e.plan.defaults.method = .gear_2;
    e.plan.defaults.tol.reltol = 1e-4;
    e.plan.mosra = .{ .tran = .{ .t_stop = 1 }, .rel_times = &times, .aged_runs = true, .models = &.{}, .names = &.{}, .terminals = &.{}, .pmos = &.{}, .temp_k = &.{}, .model = &.{}, .delvto = &.{}, .mulu0 = &.{}, .delvto_fresh = &.{}, .mulu0_fresh = &.{} };
    e.report.measures = &measures;
    e.report.save_op = .{ .ic = true };
    e.report.stims = &stims;
    e.report.soa = .{ .max_warns = 9 };
    e.report.em_recovery = 2;
    e.report.emir_file = "e.json";
    const dk = try publish.publish(a, &deck, &e, divider_bound);
    try testing.expectEqual(@as([*]const core.Ic, &ic), dk.ic.ptr);
    try testing.expectEqual(@as([*]const core.Ic, &nodeset), dk.nodeset.ptr);
    try testing.expectEqual(@as([*]const core.Ic, &uic), dk.uic_ic.ptr);
    try testing.expectEqual(@as([*]const core.AcOverride, &overrides), dk.ac_overrides.ptr);
    try testing.expectEqualStrings("out", dk.topology.cutset.?);
    try testing.expectEqual(@as([*]const core.NoiseGap, &gaps), dk.noise_gaps.ptr);
    try testing.expectEqual(@as([*]const core.OpVar, &opvars), dk.opvars.ptr);
    try testing.expectEqual(@as([*]const u32, &extra), dk.opvar_probes.ptr);
    try testing.expectEqual(@as([*]const []const u8, &extra_labels), dk.opvar_labels.ptr);
    try testing.expectEqual(@as([*]const []const u8, &labels), dk.variants.labels.ptr);
    try testing.expectEqual(50, dk.deck_temp.?);
    try testing.expectEqual(core.query.Method.gear_2, dk.deck_method.?);
    try testing.expectEqual(1e-4, dk.deck_tol.reltol);
    try testing.expectEqual(@as([*]const f64, &times), dk.mosra.?.rel_times.ptr);
    try testing.expectEqual(@as([*]const core.Measure, &measures), dk.measures.ptr);
    try testing.expect(dk.save_op.?.ic);
    try testing.expectEqual(@as([*]const core.Stim, &stims), dk.stims.ptr);
    try testing.expectEqual(9, dk.soa.max_warns);
    try testing.expectEqual(2, dk.em_recovery);
    try testing.expectEqualStrings("e.json", dk.emir_file.?);
    try testing.expectEqual(e.plan.record.probes.ptr, dk.probes.ptr);
    try testing.expectEqual(e.report.probe_labels.ptr, dk.probe_labels.ptr);
    try testing.expectEqual(e.report.card_names.names.ptr, dk.card_names.names.ptr);
    try testing.expectEqual(e.plan.sources.ac_drive.ptr, dk.ac_drive.ptr);
}

test "an allocation failure while a design is published is OutOfMemory, with nothing leaked" {
    // Oracle: std.testing.checkAllAllocationFailures over the divider.
    const S = struct {
        fn run(gpa: Allocator) !void {
            var arena: std.heap.ArenaAllocator = .init(gpa);
            defer arena.deinit();
            const a = arena.allocator();
            const deck, var e = try elaborated(a, ".title \"d\"\nV1 (in 0) vsource dc=10V\nR1 (in out) resistor r=1k\nR2 (out 0) resistor r=3k\n.op\n");
            const dk = try publish.publish(a, &deck, &e, divider_bound);
            try testing.expectEqual(3, dk.probes.len);
        }
    };
    try testing.checkAllAllocationFailures(testing.allocator, S.run, .{});
}

test "three ports, one balanced, bound: each source's n+ outside its z0, the port list, and the resistors no card and no device" {
    // Oracle: the old pass by hand (net_card.zig:103-159: a portnum V's
    // `pos` is its card's n+, its z0 resistor an unnamed internal add,
    // its port row `.node` pos, `.neg` its n-, `.branch` its branch;
    // net_publish.zig `portList`: ports by number, a second card on one
    // its balanced - leg; net_builder.zig `publish`: the output node is
    // the last net of the deck, never the resistor's `#res` node). Nodes
    // in walk order: 0, x, a, v1#res, d, vp#res, e, vn#res. Bound as the
    // legacy pass numbers a portnum V: V0 x 1, its branch 2; V1 a 3, then
    // v1#res 4, its branch 5; VP d 6, vp#res 7, branch 8; VN e 9, vn#res
    // 10, branch 11; the resistors nothing new; n = 12, a ground pin the
    // trash row 12. The design's batches: the resistors (device 0) v1#res,
    // vp#res, vn#res, r1, r2, then the sources (device 4); bound, the
    // sources first. Probes: the four branches, then every named row,
    // `#res` nodes too (ngspice's `v(<source>#res)`). The output node is
    // e, 9. Cards: the four sources, then r1 and r2 at their places 3 and
    // 4; the three port resistors are none, so six devices.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const deck, var e = try elaborated(a,
        \\V0 (x 0) vsource dc=1V
        \\V1 (a 0) vsource dc=1V port=1 z0=75Ohm
        \\R1 (a 0) resistor r=50Ohm
        \\VP (d 0) vsource dc=0 port=2
        \\VN (e 0) vsource dc=0 port=2
        \\R2 (d e) resistor r=100Ohm
        \\
    );
    const bound: publish.Bound = .{ .n = 12, .node_rows = &.{ 0, 1, 3, 4, 6, 7, 9, 10 }, .batches = &.{
        .{ .design = 1, .role = .vsource, .ports = 2, .n_u = 3, .rows = &.{ 1, 12, 2, 4, 12, 5, 7, 12, 8, 10, 12, 11 } },
        .{ .design = 0, .role = .other, .ports = 2, .n_u = 2, .rows = &.{ 3, 4, 6, 7, 9, 10, 3, 12, 6, 9 } },
    } };
    const dk = try publish.publish(a, &deck, &e, bound);
    try testing.expectEqualStrings(
        \\probes 2:i(v0) 5:i(v1) 8:i(vp) 11:i(vn) 1:v(x) 3:v(a) 4:v(v1#res) 6:v(d) 7:v(vp#res) 9:v(e) 10:v(vn#res)
        \\drive 1 2 output 9 zero 24/24
        \\v v0:2:1:0:0:0:0:0 v1:5:3:0:0:0:0:0 vp:8:6:0:0:0:0:0 vn:11:9:0:0:0:0:0
        \\i
        \\ac v0:0:2:0:0:1:0 v1:0:5:0:0:1:0 vp:0:8:0:0:1:0 vn:0:11:0:0:1:0
        \\cards d4:v0:0 d4:v1:1 d4:vp:2 d4:vn:3 d0:r1:3 d0:r2:4
        \\ports 2 2
        \\devices 6 ports 2
        \\
    , try text(a, dk));
    const p = dk.bindings.ports;
    try testing.expectEqual(core.query.Port{ .node = 3, .branch = 5, .z0 = 75, .neg = 0 }, p[0]);
    try testing.expectEqual(core.query.Port{ .node = 6, .branch = 8, .z0 = 50, .neg = 0, .balanced = .{ .node = 9, .neg = 0, .branch = 11 } }, p[1]);
}

test "a port first in the deck and a capacitor: the cards in the order the batches staged, not the order their protos were made" {
    // Oracle: the old pass by hand. It binds cards bucket by bucket in
    // net_builder.zig `build`'s order `vlifhwkabcdeg...` and lists each as
    // it binds it (Builder.zig `countCard`): V1 (its z0 resistor is no
    // card), then C1 (bucket c), then R1 (bucket r). Its protos come in
    // first-use order instead: the resistors' at V1's port, before the
    // sources', then the capacitors'. So the bound batches come resistor,
    // source, capacitor, and their ranks (`device.stageRank`: the place in
    // `vlifhwkabcdeg...`) are 19, 0 and 9. Nodes in walk order: 0, a,
    // v1#res, b; bound: a 1, v1#res 2, V1's branch 3, b 4; n = 5. Cards:
    // v1, c1, then r1 at place 1 (the port resistor is place 0). Ports
    // stay in bound order.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const deck, var e = try elaborated(a,
        \\V1 (a 0) vsource dc=1V port=1
        \\R1 (a b) resistor r=50Ohm
        \\C1 (b 0) capacitor c=1nF
        \\
    );
    const bound: publish.Bound = .{ .n = 5, .node_rows = &.{ 0, 1, 2, 4 }, .batches = &.{
        .{ .design = 0, .role = .other, .ports = 2, .n_u = 2, .rows = &.{ 1, 2, 1, 4 }, .rank = 19 },
        .{ .design = 2, .role = .vsource, .ports = 2, .n_u = 3, .rows = &.{ 2, 5, 3 }, .rank = 0 },
        .{ .design = 1, .role = .other, .ports = 2, .n_u = 2, .rows = &.{ 4, 5 }, .rank = 9 },
    } };
    const dk = try publish.publish(a, &deck, &e, bound);
    try testing.expectEqualStrings(
        \\probes 3:i(v1) 1:v(a) 2:v(v1#res) 4:v(b)
        \\drive 1 3 output 4 zero 10/10
        \\v v1:3:1:0:0:0:0:0
        \\i
        \\ac v1:0:3:0:0:1:0
        \\cards d4:v1:0 d1:c1:0 d0:r1:1
        \\ports 2 2 2
        \\devices 3 ports 1
        \\
    , try text(a, dk));
}

test "a tape that reads a branch current, bound: its card and its probe after every batch's" {
    // Oracle: the old pass by hand (net_branches.zig:110-131: a B source
    // that reads a branch current is staged after every card). Nodes in
    // walk order: 0, a, o, p. Bound in letter order: V1 numbers a 1, its
    // branch 2; the bsource batch stages B2 first (p 3, its branch 4);
    // the resistors number o 5; B1, late, last: its branch 6, at place 1
    // (ids 1, 0); n = 7, the trash row 7. Cards and branch probes: V1,
    // B2, the resistors, then B1; then rows 1, 3, 5 by row. The output
    // node is the last net, p: 3.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const deck, var e = try elaborated(a,
        \\V1 (a 0) vsource dc=2V
        \\R1 (a 0) resistor r=1k
        \\B1 (o 0) bsource v=i(V1)*2
        \\B2 (p 0) bsource v=v(a)
        \\R2 (o 0) resistor r=1k
        \\
    );
    const bound: publish.Bound = .{ .n = 7, .node_rows = &.{ 0, 1, 5, 3 }, .batches = &.{
        .{ .design = 1, .role = .vsource, .ports = 2, .n_u = 3, .rows = &.{ 1, 7, 2 } },
        .{ .design = 2, .role = .branch, .ports = 2, .n_u = 3, .rows = &.{ 3, 7, 4, 5, 7, 6 }, .ids = &.{ 1, 0 } },
        .{ .design = 0, .role = .other, .ports = 2, .n_u = 2, .rows = &.{ 1, 7, 5, 7 } },
    } };
    const dk = try publish.publish(a, &deck, &e, bound);
    try testing.expectEqualStrings(
        \\probes 2:i(v1) 4:i(b2) 6:i(b1) 1:v(a) 3:v(p) 5:v(o)
        \\drive 1 2 output 3 zero 14/14
        \\v v1:2:1:0:0:0:0:0
        \\i
        \\ac v1:0:2:0:0:1:0
        \\cards d4:v1:0 d15:b2:0 d0:r1:0 d0:r2:1 d15:b1:1
        \\ports 2 2 2
        \\devices 5 ports 0
        \\
    , try text(a, dk));
}
