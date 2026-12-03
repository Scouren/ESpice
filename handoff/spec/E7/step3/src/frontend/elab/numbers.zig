//! The expansion's numbers: every value of every expanded instance, and
//! the list writes of the pwl sources. In: an `expand.Expander` that
//! `size` and `walk` filled. Out: its `param`, `value`, `aux`, `mult`
//! and frames filled, its list writes appended, and a row of its `diags`
//! per problem. `values` fills the numbers a template at a time: each
//! value is one tape evaluated for every instance of its template at
//! once, W instances to a lane (`core.expr_lanes.evalRows`); `W == 1` is
//! the scalar oracle; a model a modelled instance names has its keys
//! evaluated the same way, per frame of its template. A source's plan
//! values are kept beside each instance (`Expanded.aux`); its wave's
//! `.tran` defaults are applied to each instance's numbers
//! (`sources.finish`). `lists` makes a pwl's
//! points list writes, and one past the source models' table continues
//! in the sources of its tail, the instances after it. `ports` checks
//! each port's number, `z0` and band, and the port list they make.
//! Cites: docs/using/language.md "Sources" (a port); the old pass this
//! replaces: src/frontend/Circuit/net_waves.zig `pwlTail`,
//! net_sources.zig:158-170 (`r=`), net_cards.zig `sourcePort` (a port's
//! ranges) and net_publish.zig `portList` (a second source on a number is
//! the balanced port's - leg; a third, or a gap, is refused; ngspice
//! vsrctemp.c:110-160).
//!
//! Contents:
//! - `pub fn values(x: *Expander, comptime W: comptime_int, stack: []lanes.Lanes(W)) Allocator.Error!void`
//! - `pub fn lists(x: *Expander, devices: anytype) Allocator.Error!void`
//! - `pub fn ports(x: *Expander) Allocator.Error!void`

const std = @import("std");
const core = @import("core");
const rows = @import("../esp/rows.zig");
const template = @import("template.zig");
const sources = @import("sources.zig");
const expand = @import("expand.zig");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const lanes = core.expr_lanes;
const ParamId = core.design.ParamId;
const Expander = expand.Expander;

/// Fills every number: the templates from the highest down. Every
/// template an instance of t stands in is higher than t, so what
/// they hand t's instances is there when t is reached.
pub fn values(x: *Expander, comptime W: comptime_int, stack: []lanes.Lanes(W)) Allocator.Error!void {
    const tm = x.tm;
    const heights = tm.list.items(.height);
    var h: u8 = heights[0];
    assert(stack.len >= 1);
    // Bound: one pass per height, `depth_max` + 1 at most.
    while (true) : (h -= 1) {
        for (heights, 0..) |height, t| {
            if (height != h) continue;
            const row = tm.list.get(t);
            const n = x.count[t];
            const header: usize = if (row.stmt == rows.none) 0 else x.deck.row(.subckt, row.stmt).params.len;
            assert(n >= 1);
            for (x.columns[0..row.n_slots], 0..) |*c, k| c.* = x.frame[t][k * n ..][0..n];
            // The defaults, in an order where each reads only the
            // slots before it. A header's slot keeps what an instance
            // set (not NaN); a body's is never set from outside.
            for (row.slots..row.slots + row.n_slots) |r| {
                const v = tm.slots.get(r);
                const col = x.frame[t][@as(usize, v.key) * n ..][0..n];
                if (v.key >= header) {
                    eval(x, W, stack, row.n_slots, v, col);
                    continue;
                }
                eval(x, W, stack, row.n_slots, v, x.out[0..n]);
                for (col, x.out[0..n]) |*c, default| c.* = if (c.* != c.*) default else c.*;
            }
            try modelValues(x, W, stack, @intCast(t));
            for (row.insts..row.insts + row.n_insts) |j| try writeOf(x, W, stack, @intCast(t), @intCast(j));
        }
        if (h == 0) break;
    }
}

/// The list writes of every pwl and the writes of its tail's sources,
/// batch by batch, each instance in order (`core.Design`'s order of
/// list rows). A source's lists, `pwl_times` and `pwl_values`, hold its
/// first `sources.pwl_cap` points. Segment g of its tail
/// (`sources.segment`) starts on the point the one before ends on and
/// holds each value less that point's, with `waveform` 4, the source's
/// `pwl_td` and, a current source's, its multiplier (net_waves.zig
/// `pwlTail`). An `r=` that is no time of the table before its last,
/// or with a tail to split, is `out_of_range` at the statement, once
/// (net_sources.zig:158-170, net_waves.zig:202-205).
pub fn lists(x: *Expander, devices: anytype) Allocator.Error!void {
    var b: u32 = 0;
    assert(x.list_writes.items.len == 0);
    for (x.cols, 0..) |c, m| {
        if (c.names.len == 0) continue;
        defer b += 1;
        // A port's resistor has its source's statement and no plan value.
        if (c.aux.len == 0) continue;
        const d = &devices[m];
        const ids = [_]?ParamId{ d.resolve("pwl_times"), d.resolve("pwl_values"), d.resolve("waveform"), d.resolve("pwl_len"), d.resolve("pwl_td") };
        var k: u32 = 0;
        // Bound: each pass steps past one instance and its tail.
        while (k < c.names.len) : (k += 1) {
            const s = sources.shapeOf(x.deck, c.stmts[k]) orelse continue;
            if (s.wave != .pwl) continue;
            const pts = c.aux[c.aux_first[k]..][sources.aux_fixed..][0 .. 2 * s.points];
            const own = x.value[c.first[k]..c.first[k + 1]];
            const segs = sources.segments(s.points);
            if (s.repeat and !sources.repeats(pts, own[4], segs)) {
                const row = template.diagAt(x.deck, .out_of_range, c.stmts[k], 0);
                const last = x.diags.getLastOrNull();
                if (last == null or !std.meta.eql(last.?, row)) try x.diags.append(x.arena, row);
            }
            var mult: f64 = 1;
            for (x.param[c.first[k]..c.first[k + 1]], own) |p, v| {
                if (@backingInt(p) == x.mult_ord[m]) mult = v;
            }
            for (0..1 + segs) |g| {
                const start, const len = sources.segment(@intCast(g), s.points);
                const at: u32 = @intCast(x.list_values.items.len);
                for (start..start + len) |i| try x.list_values.append(x.arena, pts[2 * i]);
                for (start..start + len) |i| try x.list_values.append(x.arena, if (g == 0) pts[2 * i + 1] else pts[2 * i + 1] - pts[2 * start + 1]);
                for (ids[0..2], 0..) |id, half| try x.list_writes.append(x.arena, .{ .batch = b, .instance = k + @as(u32, @intCast(g)), .param = id.?, .values = .{ .start = at + @as(u32, @intCast(half)) * len, .len = len } });
                if (g == 0) continue;
                const w = c.first[k + g];
                const tail = [_]struct { ?ParamId, f64 }{ .{ ids[2], 4 }, .{ ids[3], @floatFromInt(len) }, .{ ids[4], own[3] }, .{ if (s.current) @as(ParamId, @fromBackingInt(@as(u16, @intCast(x.mult_ord[m])))) else null, mult } };
                for (tail[0..s.segWrites()], 0..) |t, e| {
                    x.param[w + e] = t[0].?;
                    x.value[w + e] = t[1];
                }
            }
            k += segs;
        }
    }
}

/// Appends a row of `x.diags` per problem of a port: `out_of_range` at
/// its statement, once per statement, its argument the key. A number that
/// is no whole number from 1 to `sources.port_max`, a `z0` not above 0,
/// an `hblin_h` that is no whole number of at most `sources.port_max`
/// either way and an `hblin_s` other than 1 and -1 are their keys'. A
/// third source on one number, or a balanced port's second leg whose `z0`
/// or n- (past a pwl's tail) differs from the first's, is `port`; with
/// none of these, so is a number missing below the highest, at the
/// source of the highest. A port source is a row its batch's `refs`
/// names a resistor for; its last `sources.port_width` plan values are
/// its number, `z0`, `hblin_h` and `hblin_s`. Run after `values`. A
/// design with no port allocates nothing.
pub fn ports(x: *Expander) Allocator.Error!void {
    if (x.res.n == 0) return;
    const max = sources.port_max;
    // Per number: its legs, and the first leg's z0 and n-.
    const legs = try x.arena.alloc(u8, max + 1);
    const z0 = try x.arena.alloc(f64, max + 1);
    const neg = try x.arena.alloc(core.design.NodeId, max + 1);
    @memset(legs, 0);
    const before = x.diags.items.len;
    var top: u32 = 0;
    var top_stmt: u32 = rows.none;
    // Bound: one pass per source row with a port.
    for (x.cols, x.pins_per) |c, pins| for (c.refs, 0..) |ref, k| {
        if (ref == .none) continue;
        const v = c.aux[c.aux_first[k + 1] - sources.port_width ..][0..sources.port_width];
        const whole = [2]bool{ v[0] == @trunc(v[0]) and v[0] >= 1 and v[0] <= max, v[2] == @trunc(v[2]) and @abs(v[2]) <= max };
        const bad: ?[]const u8 = if (!whole[0]) "port" else if (!(v[1] > 0)) "z0" else if (!whole[1]) "hblin_h" else if (@abs(v[3]) != 1) "hblin_s" else null;
        if (bad) |key| {
            try refuse(x, c.stmts[k], key);
            continue;
        }
        var end = k;
        while (end + 1 < c.names.len and c.aux_first[end + 2] == c.aux_first[end + 1]) end += 1;
        const n: u32 = @intFromFloat(v[0]);
        const at = c.pins[end * pins + 1];
        legs[n] +|= 1;
        if (legs[n] == 1) {
            z0[n] = v[1];
            neg[n] = at;
        } else if (legs[n] > 2 or z0[n] != v[1] or neg[n] != at) try refuse(x, c.stmts[k], "port");
        if (n > top) top_stmt = c.stmts[k];
        top = @max(top, n);
    };
    assert(top <= max);
    if (top > 0 and x.diags.items.len == before and std.mem.findScalar(u8, legs[1..top], 0) != null) try refuse(x, top_stmt, "port");
}

// ---- private ----

/// Appends `out_of_range` at statement `stmt`, the key `key` its
/// argument, unless it is the row appended last: another instance of one
/// statement.
fn refuse(x: *Expander, stmt: u32, key: []const u8) Allocator.Error!void {
    assert(key.len > 0);
    const row = template.diagAt(x.deck, .out_of_range, stmt, @backingInt(try x.deck.names.intern(x.arena, key)));
    const last = x.diags.getLastOrNull();
    if (last == null or !std.meta.eql(last.?, row)) try x.diags.append(x.arena, row);
    assert(x.diags.items.len >= 1);
}

/// The writes of instance statement `j` of template `t`, for every
/// instance of `t` at once. A device's: each setting at its row of
/// `param` and `value`, a source's plan value into its instance's
/// `aux`; its multiplier times the product of those above it, or that
/// product as one more row; a port's z0 as its resistor's `r`; then a
/// source's `sources.finish`. A
/// subcircuit instance's: each setting into its slot of the child's
/// frame, and the product of the multipliers above the child, its own
/// `m` among them. A NaN is `not_a_number` at the statement, once.
fn writeOf(x: *Expander, comptime W: comptime_int, stack: []lanes.Lanes(W), t: u32, j: u32) Allocator.Error!void {
    const inst = x.tm.insts.get(j);
    const n = x.count[t];
    const made = x.made[x.base[j]..][0..n];
    const out = x.out[0..n];
    const m = inst.master.ix;
    const above: ?[]const f64 = if (x.multiplied[t]) x.mult[t] else null;
    var bad = false;
    var q: u32 = 0;
    assert(made.len == n);
    assert(inst.master.kind == .template or x.writes[j] <= inst.n_keys + 1);
    if (inst.master.kind == .template and x.multiplied[m]) {
        for (made, 0..) |k, i| x.mult[m][k] = if (above) |p| p[i] else 1;
    }
    for (inst.keys..inst.keys + inst.n_keys) |r| {
        const v = x.tm.keys.get(r);
        eval(x, W, stack, x.tm.list.items(.n_slots)[t], v, out);
        if (inst.master.kind == .device and x.takes[j] and v.key == x.mult_ord[m]) {
            for (out, above.?) |*o, p| o.* *= p;
        }
        var nan = false;
        for (out) |o| nan = nan or o != o;
        if (nan and !bad) try x.diags.append(x.arena, template.diagAt(x.deck, .not_a_number, inst.stmt, 0));
        bad = bad or nan;
        if (inst.master.kind == .device and v.key >= sources.aux_base) {
            const col = x.cols[m];
            for (made, out) |k, o| col.aux[col.aux_first[k] + v.key - sources.aux_base] = o;
        } else if (inst.master.kind == .device) {
            const first = x.cols[m].first;
            for (made, out) |k, o| {
                x.param[first[k] + q] = @fromBackingInt(@as(u16, @intCast(v.key)));
                x.value[first[k] + q] = o;
            }
            q += 1;
        } else if (v.key == template.multiplier) {
            for (made, out) |k, o| x.mult[m][k] *= o;
        } else {
            const col = x.frame[m][@as(usize, v.key) * x.count[m] ..][0..x.count[m]];
            for (made, out) |k, o| col[k] = o;
        }
    }
    if (inst.master.kind == .template) return;
    const c = x.cols[m];
    // A port's resistor: its `r` is the port's z0 (`sources.port_width`).
    if (x.shapes[j] != null and x.shapes[j].?.port) for (made) |k| {
        x.value[x.cols[x.res.row].first[@backingInt(c.refs[k]) - x.res.base]] = c.aux[c.aux_first[k + 1] - sources.port_width + 1];
    };
    // A wave's time or frequency below 0 is `out_of_range`, once, its
    // argument's name the row's `arg`.
    var refused = false;
    if (x.shapes[j]) |s| if (s.wave != null) for (made) |k| {
        const arg = sources.finish(s, x.tran, x.value[c.first[k]..][0..s.prefix()]) orelse continue;
        if (!refused) try x.diags.append(x.arena, template.diagAt(x.deck, .out_of_range, inst.stmt, @backingInt(try x.deck.names.intern(x.arena, arg))));
        refused = true;
    };
    if (x.writes[j] == q) return;
    for (made, above.?) |k, p| {
        x.param[c.first[k] + q] = @fromBackingInt(@as(u16, @intCast(x.mult_ord[m])));
        x.value[c.first[k] + q] = p;
    }
}

/// The keys of each model of template `t` an instance names, every
/// frame at once, into `Expander.model_values`. A NaN is `not_a_number`
/// at the `.model`, once.
fn modelValues(x: *Expander, comptime W: comptime_int, stack: []lanes.Lanes(W), t: u32) Allocator.Error!void {
    const tm = x.tm;
    const n = x.count[t];
    assert(n >= 1);
    for (tm.models.items(.template), tm.models.items(.keys), tm.models.items(.n_keys), tm.models.items(.stmt), x.model_values) |mt, first, n_keys, stmt, column| {
        if (mt != t or column.len == 0) continue;
        assert(column.len == @as(usize, n_keys) * n);
        var nan = false;
        for (0..n_keys) |k| {
            const out = column[k * n ..][0..n];
            eval(x, W, stack, tm.list.items(.n_slots)[t], tm.keys.get(first + k), out);
            for (out) |o| nan = nan or o != o;
        }
        if (nan) try x.diags.append(x.arena, template.diagAt(x.deck, .not_a_number, stmt, 0));
    }
}

/// Value `v` of every instance of the template at hand into `out`:
/// its number, or its tape over the template's `slots` slot columns,
/// `temper` the deck's temperature and a distribution its nominal.
/// No tape reads a swept name before the sweeps are read (E11).
fn eval(x: *Expander, comptime W: comptime_int, stack: []lanes.Lanes(W), slots: u32, v: template.Key, out: []f64) void {
    assert(out.len >= 1);
    assert(slots <= x.columns.len);
    if (v.tape.len == 0) return @memset(out, v.number);
    const s = &x.declared.scope;
    const ops = s.kept.items[v.tape.start..][0..v.tape.len];
    assert(!core.expr.reads(ops).live);
    lanes.evalRows(W, .ieee, ops, s.out.consts.items, .{ .slots = x.columns[0..slots], .temper = x.temper[0..out.len] }, stack, out);
}
