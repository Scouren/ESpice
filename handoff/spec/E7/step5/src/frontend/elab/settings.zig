//! The settings of a source's, a filter's and a model's instance, as
//! `template.zig` compiles them: a source's in the layout of
//! `sources.zig`, a filter form's control pins and coefficients, the
//! plan values a source keeps beside its writes, and a modelled
//! device's `off` and keys. In: the `template.Compiler` of the template
//! being compiled, the device table and the instance's statement. Out:
//! rows of `Templates.pins` and `Templates.keys`, and a row of
//! `Templates.diags` per problem. All but `modelled` moved unchanged
//! from `template.zig`, but for `pub` and their receiver.
//! Cites: docs/using/language.md "Sources", "Behavioural sources" (the
//! forms); the old pass: src/frontend/Circuit/net_publish.zig
//! `resolvePulseDefaults`, net_waves.zig `refuseUnknownKey`,
//! net_filters.zig.
//!
//! Contents:
//! - `pub fn source(c: *template.Compiler, devices: anytype, dev: u32, stmt: u32, comptime p: Primitive, s: prims.SpecOf(p)) Allocator.Error!void`
//! - `pub fn filter(c: *template.Compiler, devices: anytype, dev: u32, stmt: u32, form: calls.Form) Allocator.Error!void`
//! - `pub fn pole(c: *template.Compiler, devices: anytype, dev: u32, stmt: u32, form: calls.Pole) Allocator.Error!void`
//! - `pub fn constant(c: *template.Compiler, stmt: u32, bits: u32) Allocator.Error!?f64`
//! - `pub fn array(c: *template.Compiler, devices: anytype, dev: u32, stmt: u32, comptime text: []const u8, list: anytype) Allocator.Error!void`
//! - `pub fn fixed(c: *template.Compiler, devices: anytype, dev: u32, stmt: u32, text: []const u8, bits: u32, absent: f64) Allocator.Error!void`
//! - `pub fn aux(c: *template.Compiler, stmt: u32, slot: u32, bits: u32, number: f64) Allocator.Error!void`
//! - `pub fn modelled(c: *template.Compiler, devices: anytype, dev: u32, stmt: u32, s: prims.Modelled) Allocator.Error!void`

const std = @import("std");
const rows = @import("../esp/rows.zig");
const prims = @import("../esp/schema_devices.zig");
const calls = @import("../esp/schema_calls.zig");
const core = @import("core");
const template = @import("template.zig");
const models = @import("models.zig");
const sources = @import("sources.zig");
const filters = @import("filters.zig");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const Primitive = prims.Primitive;
const NetRef = template.NetRef;

/// Appends the settings `s` of source statement `stmt`, an instance of
/// device row `dev`, in the layout of `sources.zig`. With a wave: `dc`
/// (0 when not given), `waveform`, each field of the wave (one left out
/// at its `sources.Field` value; an argument the device has no field
/// for is `unknown_parameter` when given), then `pulse_td` parked at
/// 1e30 for a wave that is no pulse. With none:
/// `dc` when given, and the parked `pulse_td`, so the pulse a source
/// does not run makes no breakpoint (the old pass: Circuit/
/// net_publish.zig `resolvePulseDefaults`). Then a current source's
/// `m`, the one other key a source takes (the old pass refused the
/// rest: net_waves.zig `refuseUnknownKey`); any other is
/// `unknown_parameter`. Last, the plan values, as `sources.aux_base +
/// k` keys, a port's last (`sources.port_width`).
pub fn source(c: *template.Compiler, devices: anytype, dev: u32, stmt: u32, comptime p: Primitive, s: prims.SpecOf(p)) Allocator.Error!void {
    const deck = c.deck;
    assert(p == .vsource or p == .isource);
    assert(dev != rows.none);
    if (s.wave) |w| {
        try fixed(c, devices, dev, stmt, "dc", template.bitsIn(s.dc) orelse 0, 0);
        try fixed(c, devices, dev, stmt, "waveform", 0, @floatFromInt(@backingInt(std.meta.activeTag(w)) + 1));
        switch (w) {
            .pwl => |pw| {
                try fixed(c, devices, dev, stmt, "pwl_len", 0, @floatFromInt(@min(pw.points.len, sources.pwl_cap)));
                try fixed(c, devices, dev, stmt, "pwl_td", template.bitsIn(pw.td) orelse 0, 0);
                try fixed(c, devices, dev, stmt, "pwl_repeat", template.bitsIn(pw.r) orelse 0, -1);
            },
            inline else => |call, tag| inline for (@typeInfo(@TypeOf(call)).@"struct".field_names, comptime sources.fieldsOf(tag, p == .isource)) |name, f| {
                const bits = template.bitsIn(@field(call, name)) orelse 0;
                if (f[0].len > 0) try fixed(c, devices, dev, stmt, f[0], bits, f[1]) else if (bits != 0) try c.report(.unknown_parameter, stmt, 0);
            },
        }
        if (w != .pulse) try fixed(c, devices, dev, stmt, "pulse_td", 0, 1e30);
    } else {
        if (template.bitsIn(s.dc)) |bits| try c.key(devices, dev, stmt, 0, "dc", bits);
        if (devices[dev].resolve("pulse_td")) |id| try c.out.keys.append(c.arena, .{ .key = @backingInt(id), .number = 1e30 });
    }
    for (0..s.rest.len) |k| {
        const kv = deck.item(@TypeOf(s.rest), s.rest, @intCast(k));
        const text = deck.names.str(kv.key.n);
        if (p == .isource and std.mem.eql(u8, text, "m")) try c.key(devices, dev, stmt, @backingInt(kv.key.n), text, kv.val.v) else try c.report(.unknown_parameter, stmt, @backingInt(kv.key.n));
    }
    for ([_]?u32{ template.bitsIn(s.ac), template.bitsIn(s.acphase) }, 0..) |bits, k| {
        if (bits) |b| try aux(c, stmt, @intCast(k), b, 0);
    }
    if (comptime p == .vsource) for ([_]?prims.Disto{ s.distof1, s.distof2 }, 0..) |tone, k| if (tone) |d| {
        const slot: u32 = 2 + 2 * @as(u32, @intCast(k));
        switch (d) {
            .a => |pair| for ([_]u32{ pair.a.v, pair.b.v }, 0..) |b, q| try aux(c, stmt, slot + @as(u32, @intCast(q)), b, 0),
            .b => |mag| for ([_]u32{ mag.v, 0 }, 0..) |b, q| try aux(c, stmt, slot + @as(u32, @intCast(q)), b, 0),
        }
    };
    if (comptime p == .vsource) if (s.port) |port| {
        const at = sources.shapeOf(deck, stmt).?.auxWidth() - sources.port_width;
        for ([_]?u32{ port.v, template.bitsIn(s.z0), template.bitsIn(s.hblin_h), template.bitsIn(s.hblin_s) }, [_]f64{ 0, 50, 0, 1 }, 0..) |bits, absent, k| try aux(c, stmt, at + @as(u32, @intCast(k)), bits orelse 0, absent);
    };
    const w = s.wave orelse return;
    if (w != .pwl) return;
    for (0..w.pwl.points.len) |k| {
        const pt = deck.item(@TypeOf(w.pwl.points), w.pwl.points, @intCast(k));
        const slot = sources.aux_fixed + 2 * @as(u32, @intCast(k));
        try aux(c, stmt, slot, pt.a.v, 0);
        try aux(c, stmt, slot + 1, pt.b.v, 0);
    }
}

/// Appends the pins and the settings of a behavioural source's filter
/// `form`, an instance of device row `dev` at statement `stmt`: the
/// control pair (`v(a)` is `v(a, 0)`), then a `laplace` form's
/// coefficients, element k of `num` and `den` at the array's ordinal
/// + k; a `pole` form's, multiplied out (`pole`); or a `delay` form's
/// `td`. A side past `filters.laplace_cap` is `out_of_range`; whether
/// a transfer is proper is judged per instance (`refs.resolve`).
pub fn filter(c: *template.Compiler, devices: anytype, dev: u32, stmt: u32, form: calls.Form) Allocator.Error!void {
    assert(dev != rows.none);
    assert(c.deck.stmts.items(.kind)[stmt] == .instance);
    const ctl = switch (form) {
        .laplace => |l| l.ctl,
        .pole => |l| l.ctl,
        .delay => |d| d.ctl,
        .table => unreachable, // `filters.filterOf` returns none
    };
    try c.out.pins.append(c.arena, try c.netOf(ctl.a));
    try c.out.pins.append(c.arena, if (ctl.b == rows.none) NetRef.ground else try c.netOf(ctl.b));
    switch (form) {
        .laplace => |l| {
            if (l.num.len > filters.laplace_cap or l.den.len > filters.laplace_cap) return c.report(.out_of_range, stmt, 0);
            try array(c, devices, dev, stmt, "num", l.num);
            try array(c, devices, dev, stmt, "den", l.den);
        },
        .pole => |l| try pole(c, devices, dev, stmt, l),
        .delay => |d| try c.key(devices, dev, stmt, 0, "td", d.td.v),
        .table => unreachable, // as above
    }
}

/// Appends a `pole` form's transfer as laplace coefficients at the
/// arrays' ordinals (`filters.multiply`, roots in the order written).
/// Its gain and roots are numbers when the template is compiled: one
/// that reads a subcircuit's parameter is `not_expressible`. More
/// poles than `filters.roots_max`, more zeros than poles, or a complex
/// root without its conjugate is `out_of_range`.
pub fn pole(c: *template.Compiler, devices: anytype, dev: u32, stmt: u32, form: calls.Pole) Allocator.Error!void {
    var roots: [2][2 * filters.roots_max]f64 = undefined;
    const lists = [2]@TypeOf(form.zeros){ form.zeros, form.poles };
    var n: [2]u32 = .{ 0, 0 };
    for (lists, &n) |list, *count| count.* = if (list) |l| l.len else 0;
    if (n[1] > filters.roots_max or n[0] > n[1]) return c.report(.out_of_range, stmt, 0);
    const gain = try constant(c, stmt, form.gain.v) orelse return;
    // Bound: two sides of at most `roots_max` roots, two numbers each.
    for (lists, n, &roots) |list, count, *side| for (0..count) |k| {
        const pair = c.deck.item(@TypeOf(list.?), list.?, @intCast(k));
        for ([2]u32{ pair.a.v, pair.b.v }, side[2 * k ..][0..2]) |bits, *x| x.* = try constant(c, stmt, bits) orelse return;
    };
    var num: [filters.laplace_cap]f64 = undefined;
    var den: [filters.laplace_cap]f64 = undefined;
    filters.multiply(gain, roots[0][0 .. 2 * n[0]], roots[1][0 .. 2 * n[1]], num[0 .. n[0] + 1], den[0 .. n[1] + 1]) catch return c.report(.out_of_range, stmt, 0);
    for ([2][]const u8{ "num", "den" }, [2][]const f64{ num[0 .. n[0] + 1], den[0 .. n[1] + 1] }) |text, values| {
        const first = devices[dev].resolve(text) orelse return c.report(.unknown_parameter, stmt, 0);
        for (values, 0..) |v, k| try c.out.keys.append(c.arena, .{ .key = @as(u32, @backingInt(first)) + @as(u32, @intCast(k)), .number = v });
    }
}

/// The value bits `bits` of statement `stmt` as a number now: null,
/// with its row reported, for one that has none or that reads a
/// subcircuit's parameter, a swept name or `temper` (`not_expressible`).
pub fn constant(c: *template.Compiler, stmt: u32, bits: u32) Allocator.Error!?f64 {
    const v = try c.value(stmt, bits) orelse return null;
    assert(v.tape.len > 0 or !std.math.isNan(v.number));
    if (v.tape.len == 0) return v.number;
    try c.report(.not_expressible, stmt, 0);
    return null;
}

/// Appends element k of `list` as element k of device row `dev`'s
/// array parameter `text`: its key's ordinal, which names the first
/// element (descriptor.zig `spanOf`), + k. An array the device lacks
/// is `unknown_parameter`.
pub fn array(c: *template.Compiler, devices: anytype, dev: u32, stmt: u32, comptime text: []const u8, list: anytype) Allocator.Error!void {
    const first = devices[dev].resolve(text) orelse return c.report(.unknown_parameter, stmt, 0);
    assert(list.len <= filters.laplace_cap);
    assert(@as(u32, @backingInt(first)) + list.len < sources.aux_base);
    // Bound: one pass per element, `filters.laplace_cap` at most.
    for (0..list.len) |k| {
        const v = try c.value(stmt, c.deck.item(@TypeOf(list), list, @intCast(k)).v) orelse continue;
        try c.out.keys.append(c.arena, .{ .key = @as(u32, @backingInt(first)) + @as(u32, @intCast(k)), .number = v.number, .tape = v.tape });
    }
}

/// Appends the write of device key `text` in a source's layout: the
/// value bits `bits`, or the number `absent` when `bits` is 0. A key
/// the device lacks is `unknown_parameter`.
pub fn fixed(c: *template.Compiler, devices: anytype, dev: u32, stmt: u32, text: []const u8, bits: u32, absent: f64) Allocator.Error!void {
    assert(dev != rows.none);
    assert(text.len > 0);
    if (bits != 0) return c.key(devices, dev, stmt, 0, text, bits);
    const id = devices[dev].resolve(text) orelse return c.report(.unknown_parameter, stmt, 0);
    try c.out.keys.append(c.arena, .{ .key = @backingInt(id), .number = absent });
}

/// Appends plan value `slot` of source statement `stmt`: the value
/// bits `bits`, or the number `number` when `bits` is 0.
pub fn aux(c: *template.Compiler, stmt: u32, slot: u32, bits: u32, number: f64) Allocator.Error!void {
    assert(c.deck.stmts.items(.kind)[stmt] == .instance);
    assert(slot < template.multiplier - sources.aux_base);
    if (bits == 0) return c.out.keys.append(c.arena, .{ .key = sources.aux_base + slot, .number = number });
    const v = try c.value(stmt, bits) orelse return;
    try c.out.keys.append(c.arena, .{ .key = sources.aux_base + slot, .number = v.number, .tape = v.tape });
}

/// Appends the settings `s` of instance statement `stmt` of a model on
/// device row `dev`, `binned` when its master is a set of bins: `off`
/// writes 1 to the device's `off`, each key goes through `Compiler.key`.
/// An `off` the device has no row for is `unknown_parameter`; a string
/// value is `not_expressible` (E7b), and so, on a row whose card letter
/// is 'm', is a value that reads a swept name for a geometry key under
/// `.option scale`, or for `l`, `w` or `nf` when `binned`.
pub fn modelled(c: *template.Compiler, devices: anytype, dev: u32, stmt: u32, s: prims.Modelled, binned: bool) Allocator.Error!void {
    const deck = c.deck;
    assert(dev != rows.none);
    assert(deck.stmts.items(.kind)[stmt] == .instance);
    if (s.off) try fixed(c, devices, dev, stmt, "off", 0, 1);
    for (0..s.params.len) |k| {
        const kv = deck.item(@TypeOf(s.params), s.params, @intCast(k));
        const text = deck.names.str(kv.key.n);
        const before = c.out.keys.len;
        switch (kv.val) {
            .a => try c.report(.not_expressible, stmt, @backingInt(kv.key.n)),
            .b => |e| try c.key(devices, dev, stmt, @backingInt(kv.key.n), text, e.v),
        }
        if (c.out.keys.len == before or devices[dev].card_letter != 'm') continue;
        const scaled = c.declared.options.scale != 1 and indexOfIgnoreCase(&models.geometry, text) != null;
        const tape = c.out.keys.items(.tape)[before];
        if (!scaled and !(binned and indexOfIgnoreCase(&.{ "l", "w", "nf" }, text) != null)) continue;
        if (!core.expr.reads(c.declared.scope.kept.items[tape.start..][0..tape.len]).live) continue;
        c.out.keys.shrinkRetainingCapacity(before);
        try c.report(.not_expressible, stmt, @backingInt(kv.key.n));
    }
}

// ---- private ----

/// The index of the word of `words` equal to `text`, case ignored.
fn indexOfIgnoreCase(words: []const []const u8, text: []const u8) ?usize {
    for (words, 0..) |w, k| {
        if (std.ascii.eqlIgnoreCase(w, text)) return k;
    }
    return null;
}
