//! A modelled instance's model: the `core.Design.models` row each
//! expanded instance of a modelled device binds over. In: an
//! `expand.Expander` whose values pass ran, with every used model's keys
//! evaluated per frame of its template (`Expander.model_values`). Out:
//! `Batch.model` of each modelled instance, one `core.Design.Model` per
//! distinct variant (a model row and its values in one frame), its
//! writes appended to `param` and `value` after every instance's, and
//! the statement of each in `Expander.model_stmts`. A top-level model
//! has one frame; a subcircuit's own model one per instance of the
//! subcircuit, and equal value sets share one row.
//! Cites: docs/using/language.md "Models", "Subcircuits" (a body's own
//! model); handoff/spec/E7-models.md section 2.4; the old pass:
//! src/frontend/Netlist/reader_models.zig `localRow` and `readModel`
//! (one card per distinct local value set, named as the `.model`).
//!
//! Contents:
//! - `pub const Variant = struct`, `pub const Ctx = struct`: `hash`, `eql`
//! - `pub fn pickWith(comptime C: type, x: *expand.Expander, devices: anytype) Allocator.Error!void`

const std = @import("std");
const core = @import("core");
const rows = @import("../esp/rows.zig");
const expand = @import("expand.zig");
const models = @import("models.zig");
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
/// `hash` is constant. `devices` is the table `expand` was given. Run
/// after `numbers.values`, before the batches are made.
pub fn pickWith(comptime C: type, x: *expand.Expander, devices: anytype) Allocator.Error!void {
    const tm = x.tm;
    const arena = x.arena;
    var memo: std.HashMapUnmanaged(Variant, ModelId, C, 80) = .empty;
    var param: std.ArrayList(ParamId) = .empty;
    var value: std.ArrayList(f64) = .empty;
    assert(x.models.items.len == 0);
    for (0..tm.list.len) |t| {
        const row = tm.list.get(t);
        for (row.insts..row.insts + row.n_insts) |j| {
            const first = tm.insts.items(.model)[j];
            if (first == rows.none) continue;
            const r = tm.cands.items[first];
            const own = tm.models.items(.template)[r] == t;
            const col = x.cols[tm.insts.items(.master)[j].ix].model;
            assert(own or tm.models.items(.template)[r] == 0);
            assert(tm.models.items(.dev)[r] < devices.len);
            for (x.made[x.base[j]..][0..x.count[t]], 0..) |k, i| {
                const v: Variant = .{ .row = r, .frame = if (own) @intCast(i) else 0 };
                const got = try memo.getOrPutContext(arena, v, .{ .x = x });
                if (!got.found_existing) got.value_ptr.* = try make(x, v, x.param.len + param.items.len, &param, &value);
                col[k] = got.value_ptr.*;
            }
        }
    }
    x.param = try std.mem.concat(arena, ParamId, &.{ x.param, param.items });
    x.value = try std.mem.concat(arena, f64, &.{ x.value, value.items });
    assert(x.model_stmts.items.len == x.models.items.len);
}

// ---- private ----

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
