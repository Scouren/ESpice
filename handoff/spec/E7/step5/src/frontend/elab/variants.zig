//! A modelled instance's model: the `core.Design.models` row each
//! expanded instance of a modelled device binds over. In: an
//! `expand.Expander` whose values pass ran, with every used model's keys
//! evaluated per frame of its template (`Expander.model_values`). Out:
//! `Batch.model` of each modelled instance, one `core.Design.Model` per
//! distinct variant (a model row and its values in one frame), its
//! writes appended to `param` and `value` after every instance's, and
//! the statement of each in `Expander.model_stmts`. A top-level model
//! has one frame; a subcircuit's own model one per instance of the
//! subcircuit, and equal value sets share one row. Before the pick, a
//! MOSFET's geometry is scaled by `.option scale`; a binned instance's
//! row is then the bin its `l` and `w` fall in.
//! Cites: docs/using/language.md "Models" (bins), "Subcircuits" (a
//! body's own model), "Options" (`scale`, `wnflag`);
//! handoff/spec/E7-models.md sections 2.3 and 2.4; the old passes:
//! src/frontend/Netlist/reader_models.zig `localRow` and `readModel`
//! (one card per distinct local value set, named as the `.model`),
//! reader_finish.zig:94-137 (the scaled geometry, `modelBins`: the last
//! declared bin that holds) and netlist_view.zig:296-298 (`binHolds`).
//!
//! Contents:
//! - `pub const Variant = struct`, `pub const Ctx = struct`: `hash`, `eql`
//! - `pub fn pickWith(comptime C: type, x: *expand.Expander, devices: anytype) Allocator.Error!void`

const std = @import("std");
const core = @import("core");
const rows = @import("../esp/rows.zig");
const expand = @import("expand.zig");
const models = @import("models.zig");
const template = @import("template.zig");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const ModelId = core.design.ModelId;
const ParamId = core.design.ParamId;

/// One model row of `Templates.models` in one frame of its template.
pub const Variant = struct { row: u32, frame: u32 };

/// The variant memo's context: a variant's identity is its row and the
/// bits of its written (non-reserved) values.
pub const Ctx = struct {
    x: *const expand.Expander,

    /// The row and the written values' bits of `v`, hashed.
    pub fn hash(ctx: Ctx, v: Variant) u64 {
        var h: std.hash.Wyhash = .init(v.row);
        const r = ctx.x.tm.models.get(v.row);
        const n = ctx.x.count[r.template];
        assert(v.frame < n);
        for (ctx.x.tm.keys.items(.key)[r.keys..][0..r.n_keys], 0..) |key, k| {
            if (key < models.reserved_base) h.update(std.mem.asBytes(&ctx.x.model_values[v.row][k * n + v.frame]));
        }
        return h.final();
    }

    /// Whether `a` and `b` are one row with bit-equal written values.
    pub fn eql(ctx: Ctx, a: Variant, b: Variant) bool {
        if (a.row != b.row) return false;
        const r = ctx.x.tm.models.get(a.row);
        const n = ctx.x.count[r.template];
        const values = ctx.x.model_values[a.row];
        assert(a.frame < n and b.frame < n);
        for (ctx.x.tm.keys.items(.key)[r.keys..][0..r.n_keys], 0..) |key, k| {
            const same = @as(u64, @bitCast(values[k * n + a.frame])) == @as(u64, @bitCast(values[k * n + b.frame]));
            if (key < models.reserved_base and !same) return false;
        }
        return true;
    }
};

/// Gives each expanded instance of a modelled device its model row:
/// the walk's order (template, statement, frame) makes a row where a
/// variant is first met, `C` (a context of `x` with `hash` and `eql` over
/// `Variant`) finding the ones met before; a test passes one whose
/// `hash` is constant. `devices` is the table `expand` was given. First
/// every MOSFET's geometry is scaled (`scale`); a binned instance takes
/// the row `choose` gives, and one no bin holds is `bin_not_found`, its
/// argument the base, once per statement. Run after `numbers.values`,
/// before the batches are made.
pub fn pickWith(comptime C: type, x: *expand.Expander, devices: anytype) Allocator.Error!void {
    const tm = x.tm;
    const arena = x.arena;
    var memo: std.HashMapUnmanaged(Variant, ModelId, C, 80) = .empty;
    var param: std.ArrayList(ParamId) = .empty;
    var value: std.ArrayList(f64) = .empty;
    assert(x.models.items.len == 0);
    if (x.declared.options.scale != 1) scale(x, devices);
    for (0..tm.list.len) |t| {
        const row = tm.list.get(t);
        for (row.insts..row.insts + row.n_insts) |j| {
            const first = tm.insts.items(.model)[j];
            if (first == rows.none) continue;
            const tiers = tm.insts.items(.tiers)[j];
            const run = tm.cands.items[first..][0 .. tiers[0] + tiers[1] + tiers[2]];
            const dev = tm.insts.items(.master)[j].ix;
            const ords = [3]?ParamId{ devices[dev].resolve("l"), devices[dev].resolve("w"), devices[dev].resolve("nf") };
            var told = false;
            assert(tm.models.items(.dev)[run[0]] == dev);
            for (x.made[x.base[j]..][0..x.count[t]], 0..) |k, i| {
                const r = choose(x, run, tiers, ords, x.cols[dev].first[k..][0..2].*, i) orelse {
                    const stmt = tm.insts.items(.stmt)[j];
                    if (!told) try x.diags.append(arena, template.diagAt(x.deck, .bin_not_found, stmt, @backingInt(x.deck.instances.items(.master)[x.deck.stmts.items(.row)[stmt]])));
                    told = true;
                    continue;
                };
                const own = tm.models.items(.template)[r] == t;
                assert(own or tm.models.items(.template)[r] == 0);
                const v: Variant = .{ .row = r, .frame = if (own) @intCast(i) else 0 };
                const got = try memo.getOrPutContext(arena, v, .{ .x = x });
                if (!got.found_existing) got.value_ptr.* = try make(x, v, x.param.len + param.items.len, &param, &value);
                x.cols[dev].model[k] = got.value_ptr.*;
            }
        }
    }
    x.param = try std.mem.concat(arena, ParamId, &.{ x.param, param.items });
    x.value = try std.mem.concat(arena, f64, &.{ x.value, value.items });
    assert(x.model_stmts.items.len == x.models.items.len);
}

// ---- private ----

/// The model row of `run` (tiers `tiers`, `models.Found`) an instance
/// whose writes are rows `writes[0]..writes[1]` of `Expander.param`, in
/// frame `frame` of its template, binds: the only one; else by its last
/// written `l`, `w` and `nf` (`ords`, `w / nf` with `wnflag`), its
/// template's last declared bin that holds, else the exact model, else
/// the top level's last declared bin that holds (reader_finish.zig:
/// 131-137). Null when no `l` or `w` is written or nothing holds.
fn choose(x: *const expand.Expander, run: []const u32, tiers: [3]u32, ords: [3]?ParamId, writes: [2]u32, frame: usize) ?u32 {
    if (tiers[0] + tiers[2] == 0) return run[0];
    var geo = [3]?f64{ null, null, 1 };
    for (x.param[writes[0]..writes[1]], x.value[writes[0]..writes[1]]) |p, v| {
        for (ords, &geo) |o, *g| {
            if (o != null and o.? == p) g.* = v;
        }
    }
    const l = geo[0] orelse return null;
    const w = (geo[1] orelse return null) / if (x.declared.options.wnflag) geo[2].? else 1;
    assert(tiers[1] <= 1);
    var k = tiers[0];
    // Bound: each bin of tier 0, then of tier 2, once, last first.
    while (k > 0) : (k -= 1) {
        if (binHolds(x, run[k - 1], @intCast(frame), l, w)) return run[k - 1];
    }
    if (tiers[1] == 1) return run[tiers[0]];
    k = tiers[2];
    while (k > 0) : (k -= 1) {
        if (binHolds(x, run[tiers[0] + k - 1], 0, l, w)) return run[tiers[0] + k - 1];
    }
    return null;
}

/// Multiplies each geometry write of every instance of a row whose card
/// letter is 'm' by `.option scale`: `l w pd ps sa sb sd` once, `ad as`
/// twice (reader_finish.zig:94-112). A model's own geometry is not
/// scaled.
fn scale(x: *expand.Expander, devices: anytype) void {
    const s = x.declared.options.scale;
    assert(s > 0 and s != 1);
    for (devices, x.cols) |*d, c| {
        if (d.card_letter != 'm' or c.first.len == 0) continue;
        var ords: [models.geometry.len]?ParamId = undefined;
        for (&ords, models.geometry) |*o, name| o.* = d.resolve(name);
        const first = c.first[0];
        const end = c.first[c.first.len - 1];
        for (x.param[first..end], x.value[first..end]) |p, *v| {
            for (ords, 0..) |o, g| {
                if (o != null and o.? == p) v.* *= if (g >= models.geometry.len - 2) s * s else s;
            }
        }
    }
}

/// Whether bin row `r` of `Templates.models` holds length `l` and width
/// `w` in frame `frame`: each within its bounds, or within 1e-9 of one
/// (netlist_view.zig:296-298 `binHolds`). A bound it does not give holds
/// nothing (`models.compile` refused it).
fn binHolds(x: *const expand.Expander, r: u32, frame: u32, l: f64, w: f64) bool {
    const m = x.tm.models.get(r);
    const n = x.count[m.template];
    const keys = x.tm.keys.items(.key)[m.keys..][0..m.n_keys];
    var b: [4]f64 = undefined;
    assert(frame < n);
    for (&b, 0..) |*bound, k| {
        const at = std.mem.findScalar(u32, keys, models.reserved_base + @as(u32, @intCast(k))) orelse return false;
        bound.* = x.model_values[r][at * n + frame];
    }
    return within(l, b[0], b[1]) and within(w, b[2], b[3]);
}

/// Whether `v` is inside `lo..hi` or within 1e-9 of either end.
fn within(v: f64, lo: f64, hi: f64) bool {
    return @abs(v - lo) < 1e-9 or @abs(v - hi) < 1e-9 or (lo < v and v < hi);
}

/// A new `core.Design.Model` for variant `v`, its writes from row
/// `start` of the design's: its written values, in key order, appended
/// to `param` and `value`.
fn make(x: *expand.Expander, v: Variant, start: usize, param: *std.ArrayList(ParamId), value: *std.ArrayList(f64)) Allocator.Error!ModelId {
    const r = x.tm.models.get(v.row);
    const n = x.count[r.template];
    const id: ModelId = @fromBackingInt(@as(u32, @intCast(x.models.items.len)));
    const before = param.items.len;
    assert(r.dev != rows.none);
    for (x.tm.keys.items(.key)[r.keys..][0..r.n_keys], 0..) |key, k| {
        if (key >= models.reserved_base) continue;
        try param.append(x.arena, @fromBackingInt(@as(u16, @intCast(key))));
        try value.append(x.arena, x.model_values[v.row][k * n + v.frame]);
    }
    const name = x.deck.row(.model, r.stmt).name.n;
    try x.models.append(x.arena, .{ .name = name, .device = @fromBackingInt(@as(u16, @intCast(r.dev))), .writes = .{ .start = @intCast(start), .len = @intCast(param.items.len - before) } });
    try x.model_stmts.append(x.arena, r.stmt);
    return id;
}
