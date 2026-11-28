//! Tests of the sources: what a `vsource` or `isource` statement writes
//! (`sources.zig` and its users in `template.zig`, `expand.zig` and
//! `root.zig`), elaborated over `testing.sources`, the device table with
//! the source models' parameters. Oracles: docs/using/language.md
//! "Sources" and "Waveforms" and models/vsource.va, isource.va (each
//! wave's fields, a default replacing a value left out or 0, `dc` 0 when
//! not given, the `waveform` codes, isource.va's sffm slots) by hand; the
//! old pass's rules where the guide is silent, by hand: net_waves.zig
//! `pwlTail` (63-point segments, each value less its first),
//! net_sources.zig:158-170 (`r=`); the `W == 1` instantiation, bit for
//! bit. Where the old pass contradicts the guide (E6a-sources.md 2.6) the
//! guide is the oracle. Times are powers of two, so every default is
//! exact; 1/1e30 is the correctly rounded quotient.

const std = @import("std");
const testing = std.testing;
const core = @import("core");
const rows = @import("../esp/rows.zig");
const read = @import("../esp/testing.zig").read;
const elab = @import("root.zig");
const declare = @import("declare.zig");
const template = @import("template.zig");
const expand = @import("expand.zig");
const sources = @import("sources.zig");
const table = @import("testing.zig").sources;
const Allocator = std.mem.Allocator;

/// One expected write: the source parameter, then its value.
const Write = struct { []const u8, f64 };

// ---- private ----

/// The batch of device row `device` (4 vsource, 5 isource, 0 resistor).
fn batchOf(d: core.Design, device: u16) core.design.Batch {
    for (d.batches) |b| {
        if (@backingInt(b.device) == device) return b;
    }
    @panic("no batch of that device");
}

/// Fails unless instance `k` of batch `b` writes `want`, in order: each
/// a source parameter by name (`testing.sources`' list) and its value,
/// bit for bit.
fn expectWrites(d: core.Design, b: core.design.Batch, k: usize, want: []const Write) !void {
    const first = b.first[k];
    const end = b.first[k + 1];
    try testing.expectEqual(want.len, end - first);
    for (want, d.param[first..end], d.value[first..end]) |w, p, v| {
        try testing.expectEqualStrings(w[0], table[4].keys[@backingInt(p)]);
        try testing.expectEqual(@as(u64, @bitCast(w[1])), @as(u64, @bitCast(v)));
    }
}

/// Elaborates `src` over `testing.sources`; it reads with no problem and
/// elaborates with none, every statement read.
fn elaborated(g: anytype) !elab.Elaborated {
    try g.expectRows(&.{});
    const e = try elab.elaborate(g.arena.allocator(), &g.deck, &table);
    for (e.diags) |d| std.debug.print("unexpected {t} at {d}\n", .{ d.code, d.at });
    try testing.expectEqual(0, e.diags.len);
    try testing.expectEqual(rows.none, e.unread);
    return e;
}

/// Fails unless `src` elaborates to exactly one problem, `code` at the
/// statement that starts with `at`.
fn expectRefused(src: []const u8, code: core.diag.Code, at: []const u8) !void {
    var g = try read(src);
    defer g.deinit();
    try g.expectRows(&.{});
    const e = try elab.elaborate(g.arena.allocator(), &g.deck, &table);
    try testing.expectEqual(1, e.diags.len);
    try testing.expectEqual(code, e.diags[0].code);
    try testing.expectEqual(std.mem.find(u8, src, at).?, e.diags[0].at);
}

/// Declares, compiles and expands `deck` `W` lanes wide, with no problem.
fn expandDeck(comptime W: comptime_int, a: Allocator, deck: *rows.Deck) !expand.Expanded {
    var d = try declare.declare(a, deck);
    try testing.expectEqual(0, d.diags.len);
    const t = try template.compile(a, deck, &d, &table);
    try testing.expectEqual(0, t.diags.items.len);
    const x = try expand.expand(W, a, deck, &d, &t, &table);
    try testing.expectEqual(0, x.diags.len);
    return x;
}

/// A deck of two sources over the same `n`-point pwl, point k at time k
/// with value k mod 2: `V1 (a b)` and `I1 (0 c) m=2`, each with a load.
fn longPwl(a: Allocator, n: usize) ![]const u8 {
    var pts: std.ArrayList(u8) = .empty;
    for (0..n) |k| try pts.print(a, "{s}({d}, {d})", .{ if (k == 0) "" else ", ", k, k % 2 });
    return std.fmt.allocPrint(a, "V1 (a b) vsource wave=pwl(points=[{s}])\nI1 (0 c) isource m=2 wave=pwl(points=[{s}])\nR1 (b 0) resistor r=1\nR2 (c 0) resistor r=1\n", .{ pts.items, pts.items });
}

test "each wave writes its fields in the model's order, one left out its default, the .tran step and stop where the guide says" {
    // Oracle: language.md "Sources" and "Waveforms" and models/vsource.va,
    // isource.va by hand, the `.tran` step 0.25 and stop 0.5. `dc` is 0
    // when not given (the guide; the old pass wrote the wave's t = 0
    // value). V1: tr 0 is the step, tf left out the step, per left out
    // the stop. V2: freq left out is 1/stop = 2. V3: td1 and tau1 left out
    // are the step, tau2 too, td2 as given. V4: td2 left out is td1 + step
    // = 0.5. V5: fm left out is 5/stop = 10, mdi 90, fc left out 500/stop
    // = 1000. V6: am's fields as written, dc as given. Every wave but a
    // pulse parks pulse_td at 1e30; so do V7 and V8, with no wave. V9:
    // fc given as 0 is 500/stop. I1: a
    // current sffm's phasem is isource.va's `sffm_td` slot, its phasec
    // `sffm_phasem` (isource.va:108-121); its `m=3` is its multiplier.
    // One transient: stop 0.5, step 0.25, ceiling min(0.25, 0.5/50) =
    // 0.01.
    var g = try read(
        \\.tran stop=0.5 step=0.25
        \\V1 (a 0) vsource wave=pulse(0, 1, tr=0, pw=0.125)
        \\V2 (b 0) vsource wave=sin(0.5, 1, phase=90)
        \\V3 (c 0) vsource wave=exp(1, 0, td2=0.125)
        \\V4 (d 0) vsource wave=exp(1, 0)
        \\V5 (e 0) vsource wave=sffm(0, 1)
        \\V6 (f 0) vsource dc=2 wave=am(1, 0.5, fm=1000, fc=1e6, off=0.1)
        \\V7 (g 0) vsource dc=3
        \\V8 (h 0) vsource
        \\V9 (j 0) vsource wave=sffm(0, 1, fm=4, fc=0)
        \\I1 (0 a) isource m=3 wave=sffm(0, 1, fm=4, mdi=2, fc=8, phasem=90, phasec=30)
        \\R1 (a 0) resistor r=1
        \\
    );
    defer g.deinit();
    const e = try elaborated(&g);
    const d = e.design;
    const v = batchOf(d, 4);
    const park: Write = .{ "pulse_td", 1e30 };
    try expectWrites(d, v, 0, &.{ .{ "dc", 0 }, .{ "waveform", 1 }, .{ "pulse_v1", 0 }, .{ "pulse_v2", 1 }, .{ "pulse_td", 0 }, .{ "pulse_tr", 0.25 }, .{ "pulse_tf", 0.25 }, .{ "pulse_pw", 0.125 }, .{ "pulse_per", 0.5 }, .{ "pulse_phase", 0 } });
    try expectWrites(d, v, 1, &.{ .{ "dc", 0 }, .{ "waveform", 2 }, .{ "sin_vo", 0.5 }, .{ "sin_va", 1 }, .{ "sin_freq", 2 }, .{ "sin_td", 0 }, .{ "sin_theta", 0 }, .{ "sin_phase", 90 }, park });
    try expectWrites(d, v, 2, &.{ .{ "dc", 0 }, .{ "waveform", 3 }, .{ "exp_v1", 1 }, .{ "exp_v2", 0 }, .{ "exp_td1", 0.25 }, .{ "exp_tau1", 0.25 }, .{ "exp_td2", 0.125 }, .{ "exp_tau2", 0.25 }, park });
    try expectWrites(d, v, 3, &.{ .{ "dc", 0 }, .{ "waveform", 3 }, .{ "exp_v1", 1 }, .{ "exp_v2", 0 }, .{ "exp_td1", 0.25 }, .{ "exp_tau1", 0.25 }, .{ "exp_td2", 0.5 }, .{ "exp_tau2", 0.25 }, park });
    try expectWrites(d, v, 4, &.{ .{ "dc", 0 }, .{ "waveform", 5 }, .{ "sffm_vo", 0 }, .{ "sffm_va", 1 }, .{ "sffm_fm", 10 }, .{ "sffm_mdi", 90 }, .{ "sffm_fc", 1000 }, .{ "sffm_td", 0 }, .{ "sffm_phasem", 0 }, .{ "sffm_phasec", 0 }, park });
    try expectWrites(d, v, 5, &.{ .{ "dc", 2 }, .{ "waveform", 6 }, .{ "am_va", 1 }, .{ "am_vo", 0.5 }, .{ "am_mf", 1000 }, .{ "am_fc", 1e6 }, .{ "am_td", 0 }, .{ "am_phasec", 0 }, .{ "am_phases", 0 }, .{ "am_off", 0.1 }, park });
    try expectWrites(d, v, 6, &.{ .{ "dc", 3 }, park });
    try expectWrites(d, v, 7, &.{park});
    try expectWrites(d, v, 8, &.{ .{ "dc", 0 }, .{ "waveform", 5 }, .{ "sffm_vo", 0 }, .{ "sffm_va", 1 }, .{ "sffm_fm", 4 }, .{ "sffm_mdi", 90 }, .{ "sffm_fc", 1000 }, .{ "sffm_td", 0 }, .{ "sffm_phasem", 0 }, .{ "sffm_phasec", 0 }, park });
    try expectWrites(d, batchOf(d, 5), 0, &.{ .{ "dc", 0 }, .{ "waveform", 5 }, .{ "sffm_vo", 0 }, .{ "sffm_va", 1 }, .{ "sffm_fm", 4 }, .{ "sffm_mdi", 2 }, .{ "sffm_fc", 8 }, .{ "sffm_td", 90 }, .{ "sffm_phasem", 30 }, park, .{ "mfactor", 3 } });
    try testing.expectEqual(1, e.plan.queries.len);
    const q = e.plan.queries[0].tran;
    try testing.expectEqual(0.5, q.t_stop);
    try testing.expectEqual(0.25, q.dt_init);
    try testing.expectEqual(0.01, q.dt_max.?);
    try testing.expectEqual(core.numerics.Tolerances{}, q.tol);
}

test "with no .tran the defaults read step 1e-9 and stop 1e30, as the old pass" {
    // Oracle: net_builder.zig `tran_step`, `tran_stop` by hand: a pulse
    // left without edges and width takes 1e-9 and 1e30; a sin without a
    // frequency takes 1/1e30, which rounds to 9.999999999999999e-31 (the
    // double nearest 1e30 is not 10^30).
    var g = try read("V1 (a 0) vsource wave=pulse(0, 1)\nV2 (b 0) vsource wave=sin(0, 1)\n.op\n");
    defer g.deinit();
    const e = try elaborated(&g);
    const v = batchOf(e.design, 4);
    try expectWrites(e.design, v, 0, &.{ .{ "dc", 0 }, .{ "waveform", 1 }, .{ "pulse_v1", 0 }, .{ "pulse_v2", 1 }, .{ "pulse_td", 0 }, .{ "pulse_tr", 1e-9 }, .{ "pulse_tf", 1e-9 }, .{ "pulse_pw", 1e30 }, .{ "pulse_per", 1e30 }, .{ "pulse_phase", 0 } });
    try expectWrites(e.design, v, 1, &.{ .{ "dc", 0 }, .{ "waveform", 2 }, .{ "sin_vo", 0 }, .{ "sin_va", 1 }, .{ "sin_freq", 9.999999999999999e-31 }, .{ "sin_td", 0 }, .{ "sin_theta", 0 }, .{ "sin_phase", 0 }, .{ "pulse_td", 1e30 } });
}

test "ac, acphase and the distortion tones are no device write: they are each instance's plan values" {
    // Oracle: language.md "Sources" by hand: V1 writes its dc and the
    // parked pulse delay alone; its plan values are ac 2, acphase 90,
    // distof1 (0.5, 30), distof2 0.25 at phase 0. I1 gives only ac; a
    // current source has no distortion tone; the rest is NaN.
    var g = try read(
        \\V1 (a 0) vsource dc=1 ac=2 acphase=90 distof1=(0.5, 30) distof2=0.25
        \\I1 (0 a) isource ac=1
        \\R1 (a 0) resistor r=1
        \\
    );
    defer g.deinit();
    const e = try elaborated(&g);
    try expectWrites(e.design, batchOf(e.design, 4), 0, &.{ .{ "dc", 1 }, .{ "pulse_td", 1e30 } });
    const vb = for (e.design.batches, 0..) |b, k| {
        if (@backingInt(b.device) == 4) break k;
    } else unreachable;
    try testing.expectEqualSlices(f64, &.{ 2, 90, 0.5, 30, 0.25, 0 }, e.aux[vb][e.aux_first[vb][0]..e.aux_first[vb][1]]);
    const ib = vb + 1;
    const plan = e.aux[ib][e.aux_first[ib][0]..e.aux_first[ib][1]];
    try testing.expectEqual(6, plan.len);
    try testing.expectEqual(1, plan[0]);
    for (plan[1..]) |x| try testing.expect(x != x);
}

test "a pwl is its two lists and its length; past 64 points its tail is sources of 63-point steps, in series or in parallel" {
    // Oracle: language.md "Waveforms" and net_waves.zig `pwlTail` by
    // hand. A short pwl: dc 0 (not given), pwl_len 3, td and r as
    // given, the times and the values as two list writes. 151 points:
    // the source holds points 0..63; segment 1 points 63..126 (64), each
    // value less point 63's (1); segment 2 points 126..150 (25), less
    // point 126's (0). Each segment writes waveform 4, its length and the
    // source's td (0), a current one its multiplier (2), and carries the
    // source's name. V1's chain: (a j1), (j1 j2), (j2 b), the joints new
    // nodes named "" after a and b; I1's three are in parallel on (0 c).
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    {
        var g = try read(".tran stop=1 step=0.5\nV1 (a 0) vsource wave=pwl(points=[(0, 2), (0.25, 1), (0.5, 0)], r=0.25, td=0.125)\nR1 (a 0) resistor r=1\n");
        defer g.deinit();
        const e = try elaborated(&g);
        try expectWrites(e.design, batchOf(e.design, 4), 0, &.{ .{ "dc", 0 }, .{ "waveform", 4 }, .{ "pwl_len", 3 }, .{ "pwl_td", 0.125 }, .{ "pwl_repeat", 0.25 }, .{ "pulse_td", 1e30 } });
        const lw = e.design.list_writes;
        try testing.expectEqual(2, lw.len);
        for (lw, [_][]const u8{ "pwl_times", "pwl_values" }, [_][]const f64{ &.{ 0, 0.25, 0.5 }, &.{ 2, 1, 0 } }) |w, key, want| {
            try testing.expectEqual(1, w.batch);
            try testing.expectEqual(0, w.instance);
            try testing.expectEqualStrings(key, table[4].keys[@backingInt(w.param)]);
            try testing.expectEqualSlices(f64, want, e.design.list_values[w.values.start..][0..w.values.len]);
        }
    }
    var g = try read(try longPwl(a, 151));
    defer g.deinit();
    const e = try elaborated(&g);
    const d = e.design;
    var names: std.ArrayList(u8) = .empty;
    for (d.node_names) |n| try names.print(a, "[{s}]", .{g.deck.names.str(n)});
    try testing.expectEqualStrings("[0][a][b][][][c]", names.items);
    const v = batchOf(d, 4);
    const i = batchOf(d, 5);
    try testing.expectEqual(3, v.count());
    try testing.expectEqual(3, i.count());
    try testing.expectEqualSlices(u32, &.{ 1, 3, 3, 4, 4, 2 }, @ptrCast(v.pins));
    try testing.expectEqualSlices(u32, &.{ 0, 5, 0, 5, 0, 5 }, @ptrCast(i.pins));
    for (0..3) |k| try testing.expectEqualStrings("v1", g.deck.names.str(v.names[k]));
    try expectWrites(d, v, 0, &.{ .{ "dc", 0 }, .{ "waveform", 4 }, .{ "pwl_len", 64 }, .{ "pwl_td", 0 }, .{ "pwl_repeat", -1 }, .{ "pulse_td", 1e30 } });
    try expectWrites(d, v, 1, &.{ .{ "waveform", 4 }, .{ "pwl_len", 64 }, .{ "pwl_td", 0 } });
    try expectWrites(d, v, 2, &.{ .{ "waveform", 4 }, .{ "pwl_len", 25 }, .{ "pwl_td", 0 } });
    try expectWrites(d, i, 0, &.{ .{ "dc", 0 }, .{ "waveform", 4 }, .{ "pwl_len", 64 }, .{ "pwl_td", 0 }, .{ "pwl_repeat", -1 }, .{ "pulse_td", 1e30 }, .{ "mfactor", 2 } });
    try expectWrites(d, i, 1, &.{ .{ "waveform", 4 }, .{ "pwl_len", 64 }, .{ "pwl_td", 0 }, .{ "mfactor", 2 } });
    try expectWrites(d, i, 2, &.{ .{ "waveform", 4 }, .{ "pwl_len", 25 }, .{ "pwl_td", 0 }, .{ "mfactor", 2 } });
    // Per batch (vsource 1, isource 2) and segment: times, then values.
    try testing.expectEqual(12, d.list_writes.len);
    const starts = [_]usize{ 0, 63, 126 };
    const lens = [_]usize{ 64, 64, 25 };
    const less = [_]f64{ 0, 1, 0 };
    for (d.list_writes, 0..) |w, r| {
        const seg = (r / 2) % 3;
        try testing.expectEqual(1 + r / 6, w.batch);
        try testing.expectEqual(seg, w.instance);
        try testing.expectEqualStrings(if (r % 2 == 0) "pwl_times" else "pwl_values", table[4].keys[@backingInt(w.param)]);
        try testing.expectEqual(lens[seg], w.values.len);
        for (d.list_values[w.values.start..][0..w.values.len], starts[seg]..) |x, k| {
            const want: f64 = if (r % 2 == 0) @floatFromInt(k) else @as(f64, @floatFromInt(k % 2)) - less[seg];
            try testing.expectEqual(want, x);
        }
    }
    // The tail's sources keep no plan value.
    const vb = 1;
    try testing.expectEqual(sources.aux_fixed + 2 * 151, e.aux_first[vb][1] - e.aux_first[vb][0]);
    try testing.expectEqual(e.aux_first[vb][1], e.aux_first[vb][3]);
}

test "a source's key the guide does not list, a current sffm's td, a negative wave time or frequency, an r= off the table or with a tail, and a .tran time of 0 are refused" {
    // Oracle: language.md "Sources" (a vsource takes no `m`; a key no
    // field names is the device's, and a source has none of its own);
    // isource.va:108-112 (a current sffm applies no delay: no field takes
    // `td`, a gap until the model has one); language.md "Waveforms" (a
    // wave's time or frequency is never negative: vsource.va:52 would read
    // a negative pw as "never falls", vsource.va:314 divides by fm); and
    // the old pass's refusals (net_waves.zig `refuseUnknownKey`,
    // net_sources.zig:158-170, net_waves.zig:202-205), by hand; a time
    // of 0 is out of range (analysis_time.zig `tranJob`: positive).
    try expectRefused("V1 (a 0) vsource dc=1 m=2\n", .unknown_parameter, "V1");
    try expectRefused("I1 (a 0) isource dc=1 zz=1\n", .unknown_parameter, "I1");
    try expectRefused("I1 (0 a) isource wave=sffm(0, 1, fm=4, td=1)\nR1 (a 0) resistor r=1\n", .unknown_parameter, "I1");
    // language.md "Waveforms": a wave's time or frequency is never
    // negative; the row's `arg` names the argument.
    for ([_][2][]const u8{ .{ "V1 (a 0) vsource wave=pulse(0, 1, tr=-1)\n", "tr" }, .{ "V1 (a 0) vsource wave=pulse(0, 1, per=-1)\n", "per" }, .{ "V1 (a 0) vsource wave=sffm(0, 1, fm=-1)\n", "fm" } }) |case| {
        try expectRefused(case[0], .out_of_range, "V1");
        var g = try read(case[0]);
        defer g.deinit();
        const e = try elab.elaborate(g.arena.allocator(), &g.deck, &table);
        try testing.expectEqual(@backingInt(g.deck.names.find(case[1]).?), e.diags[0].arg);
    }
    try expectRefused("V1 (a 0) vsource wave=pwl(points=[(0, 0), (1, 1)], r=0.5)\n", .out_of_range, "V1");
    try expectRefused("V1 (a 0) vsource wave=pwl(points=[(0, 0), (1, 1)], r=1)\n", .out_of_range, "V1");
    try expectRefused(".tran stop=0 step=1\nR1 (a 0) resistor r=1\n", .out_of_range, ".tran");
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const long = try longPwl(arena.allocator(), 65);
    const src = try std.mem.replaceOwned(u8, arena.allocator(), long, "I1 (0 c) isource m=2 wave=pwl(points=[", "I1 (0 c) isource m=2 wave=pwl(r=0, points=[");
    try expectRefused(src, .out_of_range, "I1");
}

test "a source's values may read a subcircuit's parameter: each instance takes its own, at every lane width" {
    // Oracle: by hand for the first two instances (v = 1: tr 1 - 1 = 0 is
    // the step 0.25, pw 1/8, ac 1; v = 2: tr 1, pw 0.25, ac 2), and the
    // `W == 1` instantiation, bit for bit, at `expand.width` and 32 over
    // 2W + 3 instances: whole blocks and both tails.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    inline for (.{ expand.width, 32 }) |W| {
        var src: std.ArrayList(u8) = .empty;
        try src.appendSlice(a,
            \\.tran stop=0.5 step=0.25
            \\.subckt s (p) v=1 {
            \\    V1 (p 0) vsource ac=v wave=pulse(0, v, tr=v-1, pw=v/8)
            \\    R1 (p 0) resistor r=1
            \\}
            \\
        );
        for (0..2 * W + 3) |k| try src.print(a, "X{d} (n{d}) s v={d}\n", .{ k, k, k + 1 });
        var g = try read(src.items);
        defer g.deinit();
        const ga = g.arena.allocator();
        const wide = try expandDeck(W, ga, &g.deck);
        const one = try expandDeck(1, ga, &g.deck);
        const bytes = std.mem.sliceAsBytes;
        try testing.expectEqualSlices(u8, bytes(one.design.value), bytes(wide.design.value));
        try testing.expectEqualSlices(u8, bytes(one.design.param), bytes(wide.design.param));
        for (one.aux, wide.aux) |x, y| try testing.expectEqualSlices(u8, bytes(x), bytes(y));
        const v = batchOf(wide.design, 4);
        try expectWrites(wide.design, v, 0, &.{ .{ "dc", 0 }, .{ "waveform", 1 }, .{ "pulse_v1", 0 }, .{ "pulse_v2", 1 }, .{ "pulse_td", 0 }, .{ "pulse_tr", 0.25 }, .{ "pulse_tf", 0.25 }, .{ "pulse_pw", 0.125 }, .{ "pulse_per", 0.5 }, .{ "pulse_phase", 0 } });
        try expectWrites(wide.design, v, 1, &.{ .{ "dc", 0 }, .{ "waveform", 1 }, .{ "pulse_v1", 0 }, .{ "pulse_v2", 2 }, .{ "pulse_td", 0 }, .{ "pulse_tr", 1 }, .{ "pulse_tf", 0.25 }, .{ "pulse_pw", 0.25 }, .{ "pulse_per", 0.5 }, .{ "pulse_phase", 0 } });
        const vb = for (wide.design.batches, 0..) |b, k| {
            if (@backingInt(b.device) == 4) break k;
        } else unreachable;
        try testing.expectEqual(1, wide.aux[vb][wide.aux_first[vb][0]]);
        try testing.expectEqual(2, wide.aux[vb][wide.aux_first[vb][1]]);
    }
}
