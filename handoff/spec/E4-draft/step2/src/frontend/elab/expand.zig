//! The expansion: a deck's templates (`template.zig`) to the flattened
//! `core.Design`. In: the templates of a deck compiled with no error,
//! the scope their tapes stand in, the deck's name pool and the device
//! table. Out: `Expanded`: the nodes and, per device, one batch of
//! instances with their pins and their number writes; and one
//! `core.Diag` row per problem. Three passes, none recursive. `size`
//! counts everything from the templates alone: the instances of each
//! template, the rows of each batch. `walk` visits every expanded
//! instance once, depth-first in statement order, and gives each node
//! and each device its row and its name: a row is where the walk first
//! met it, which is the old reader's order. `values` fills the numbers
//! a template at a time, a block of its instances at a time: one tape
//! evaluated for every instance of the block in lanes
//! (`core.expr_lanes.evalRows`); with one lane it is the scalar oracle.
//! Cites: docs/using/language.md "Files and statements" (a name inside
//! a subcircuit instance is the instance path joined by dots),
//! "Subcircuits"; the old reader's src/frontend/Netlist/reader_nets.zig
//! (a net is numbered where it is first met), reader_expand.zig and
//! reader_card.zig:177-193 (an X card's `m` times each card's own),
//! which this replaces with `template.zig`.
//!
//! Contents:
//! - `pub const block`, `pub const rows_max`, `pub const width`
//! - `pub const Expanded = struct`
//! - `pub fn expand(comptime W: comptime_int, arena: Allocator, deck: *const Deck, names: *core.InternPool, scope: *const globals.Scope, tm: *const Templates, devices: anytype, temper_c: f64) Allocator.Error!Expanded`

const std = @import("std");
const core = @import("core");
const rows = @import("../esp/rows.zig");
const globals = @import("globals.zig");
const template = @import("template.zig");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const lanes = core.expr_lanes;
const Deck = rows.Deck;
const Name = core.Name;
const NodeId = core.design.NodeId;
const ParamId = core.design.ParamId;
const Templates = template.Templates;

/// The instances of one template whose values are filled together: the
/// frame of a block, one column of this many numbers per parameter,
/// stays in the cache while every tape of the template runs over it.
pub const block = 4096;

/// The most instances, nodes or values a design holds: what a `u32` row
/// number reaches, with one to spare for `none`. A hierarchy that
/// expands past it is `design_too_large`.
pub const rows_max: usize = std.math.maxInt(u32) - 1;

/// The lane count `expand` is called with on this target:
/// `core.expr_lanes.default_width` where lanes measured faster than one
/// lane (src/frontend/elab_bench.zig), else 1, the scalar path.
pub const width: comptime_int = if ((std.simd.suggestVectorLength(f64) orelse 1) >= lanes_from) lanes.default_width else 1;

/// What `expand` returns. All memory is the arena's. With an error row
/// in `diags` the design is not to be read. `design` holds the nodes,
/// the batches and the number writes; the caller sets the rest.
pub const Expanded = struct {
    design: core.Design = .{},
    /// Every problem, in the order found.
    diags: []const core.Diag = &.{},
};

/// The narrowest vector of the target, in `f64` lanes, at which the
/// value pass measured faster with lanes than without: 2 is every
/// x86-64 level.
const lanes_from = 2;

/// The columns of one batch while the walk fills them.
const Cols = struct { names: []Name = &.{}, owners: []u32 = &.{}, pins: []NodeId = &.{}, first: []u32 = &.{} };

/// One instance the walk has open: template `t`, instance `i` of it,
/// its instance statements `next..end` still to visit, its owner id,
/// and where its path, its ports' nodes and its locals' nodes start in
/// the walk's three stacks.
const Open = struct { t: u32, i: u32, next: u32, end: u32, owner: u32, path: u32, ports: u32, locals: u32 };

comptime {
    assert(block >= lanes.default_width);
    assert(@sizeOf(Open) == 32);
}

/// The expansion's state: the tables `expand` returns while they fill,
/// what `size` counted, and the scratch of the two passes.
const Expander = struct {
    arena: Allocator,
    deck: *const Deck,
    names: *core.InternPool,
    scope: *const globals.Scope,
    tm: *const Templates,
    /// Per row of the device table: its pins per instance; the ordinal
    /// its multiplier is written to, `rows.none` when it takes none;
    /// the next instance of its batch; the next row of `param` and
    /// `value`; its batch's columns.
    pins_per: []u16,
    mult_ord: []u32,
    inst_at: []u32,
    row_at: []u32,
    cols: []Cols,
    /// Per template: how many instances it has; whether an instance
    /// above one of them has a multiplier; then the product of those
    /// multipliers, one per instance.
    count: []u32,
    multiplied: []bool,
    mult: [][]f64,
    /// The instance statements that instance template t are
    /// `sites[site_first[t]..site_first[t + 1]]`, ascending by `base`.
    site_first: []u32,
    sites: []u32,
    /// Per instance statement: the template it stands in; for a
    /// subcircuit's, the instance of the child that instance 0 of
    /// `holder` makes (instance i makes `base + i`), for a device's,
    /// where its instances' entries of `row0` start; the rows of
    /// `value` one instance of a device writes; whether its NaN is
    /// reported.
    holder: []u32,
    base: []u32,
    writes: []u32,
    bad: []bool,
    /// Per row of `Templates.keys`: for a subcircuit instance's setting
    /// that is a tape, where its column of `given` starts, one value
    /// per instance of `holder`.
    given_at: []u32,
    given: []f64 = &.{},
    /// Per device instance: the first row of `param` and `value` it
    /// writes.
    row0: []u32 = &.{},
    node_names: std.ArrayList(Name) = .empty,
    node_owner: std.ArrayList(u32) = .empty,
    /// Per row of the shared nets (`template.NetRef`): its node, `none`
    /// until the walk meets it.
    shared: []NodeId,
    param: []ParamId = &.{},
    value: []f64 = &.{},
    diags: std.ArrayList(core.Diag) = .empty,
    /// The walk's stacks: the nodes of the open instances' ports and
    /// locals, and the path of the instance on top, a dot after each
    /// name.
    ports: std.ArrayList(NodeId) = .empty,
    locals: std.ArrayList(NodeId) = .empty,
    path: std.ArrayList(u8) = .empty,
    /// The value pass's block: column k of `frame` is slot k of the
    /// block's instances (`columns` are the same rows, read-only);
    /// `bound` marks, per header slot and instance, a value a site set;
    /// `out` is one result column; `temper` is the deck's temperature.
    frame: []f64 = &.{},
    columns: [][]const f64 = &.{},
    bound: []u8 = &.{},
    out: []f64 = &.{},
    temper: []f64 = &.{},

    /// Counts what the expansion holds, from the templates alone, and
    /// allocates it: the instances of each template, where each site's
    /// instances start among its child's, which templates stand under a
    /// multiplier, the rows of each batch. False, with one
    /// `design_too_large` row, when a count passes `rows_max`.
    fn size(x: *Expander) Allocator.Error!bool {
        const tm = x.tm;
        const arena = x.arena;
        const heights = tm.list.items(.height);
        const count = try filled(arena, usize, tm.list.len, 0);
        const insts = try filled(arena, usize, x.cols.len, 0);
        const vals = try filled(arena, usize, x.cols.len, 0);
        // The running totals: instances, nodes, devices, values, given
        // values, and the largest count of one template.
        var total: [6]usize = @splat(0);
        var over: usize = rows.none;
        assert(heights[0] <= template.depth_max);
        count[0] = 1;
        for (tm.insts.items(.master)) |m| {
            if (m.kind == .template) x.site_first[m.ix + 1] += 1;
        }
        for (1..x.site_first.len) |t| x.site_first[t] += x.site_first[t - 1];
        const fill = try arena.dupe(u32, x.site_first[0..tm.list.len]);
        var h: u8 = heights[0];
        // Bound: one pass per height, `depth_max` + 1 at most. Every
        // template that instances t is higher than t, so `count[t]` is
        // whole when t is reached.
        while (true) : (h -= 1) {
            for (heights, 0..) |height, t| {
                if (height != h) continue;
                const row = tm.list.get(t);
                total[0] +|= count[t];
                total[1] +|= count[t] *| row.n_locals;
                for (row.insts..row.insts + row.n_insts) |j| {
                    const inst = tm.insts.get(j);
                    x.holder[j] = @intCast(t);
                    if (inst.master.kind == .template) {
                        const c = inst.master.ix;
                        // A count past `rows_max` is refused below: its low bits are never read.
                        x.base[j] = @truncate(count[c]);
                        count[c] +|= count[t];
                        total[5] = @max(total[5], count[c]);
                        x.sites[fill[c]] = @intCast(j);
                        fill[c] += 1;
                        var m = x.multiplied[t];
                        for (inst.keys..inst.keys + inst.n_keys) |k| {
                            const v = tm.keys.get(k);
                            if (v.key == template.multiplier) m = true else if (v.tape.len > 0) {
                                x.given_at[k] = @truncate(total[4]);
                                total[4] +|= count[t];
                            }
                        }
                        if (m) x.multiplied[c] = true;
                    } else {
                        const d = inst.master.ix;
                        var own = false;
                        for (tm.keys.items(.key)[inst.keys..][0..inst.n_keys]) |key| own = own or key == x.mult_ord[d];
                        x.writes[j] = inst.n_keys + @intFromBool(x.multiplied[t] and x.mult_ord[d] != rows.none and !own);
                        x.base[j] = @truncate(total[2]);
                        total[2] +|= count[t];
                        total[3] +|= count[t] *| x.writes[j];
                        insts[d] +|= count[t];
                        vals[d] +|= count[t] *| x.writes[j];
                    }
                    if (over == rows.none and std.mem.max(usize, &total) > rows_max) over = j;
                }
            }
            if (h == 0) break;
        }
        if (over != rows.none) {
            try x.diags.append(arena, template.diagAt(x.deck, .design_too_large, tm.insts.items(.stmt)[over], 0));
            return false;
        }
        for (count, x.count) |n, *c| c.* = @intCast(n);
        var row: usize = 0;
        for (x.cols, insts, vals, x.pins_per, x.row_at) |*c, n, v, pins, *at| {
            at.* = @intCast(row);
            row += v;
            if (n == 0) continue;
            c.* = .{ .names = try arena.alloc(Name, n), .owners = try arena.alloc(u32, n), .pins = try filled(arena, NodeId, n * pins, .none), .first = try arena.alloc(u32, n + 1) };
            c.first[n] = @intCast(row);
        }
        assert(row == total[3]);
        x.param = try arena.alloc(ParamId, row);
        x.value = try arena.alloc(f64, row);
        x.row0 = try arena.alloc(u32, total[2]);
        x.given = try arena.alloc(f64, total[4]);
        for (x.mult, x.multiplied, x.count) |*column, on, n| {
            if (on) column.* = try arena.alloc(f64, n);
        }
        try x.node_names.ensureTotalCapacity(arena, total[1] + 1);
        try x.node_owner.ensureTotalCapacity(arena, total[1] + 1);
        return true;
    }

    /// Visits every expanded instance once, depth-first, each
    /// template's instance statements in their order: a node is made
    /// where it is first met, a device takes the next row of its batch,
    /// a subcircuit instance the next owner id. Names the nodes and the
    /// devices. Open instances are a stack of `depth_max` + 1 at most.
    fn walk(x: *Expander) Allocator.Error!void {
        const tm = x.tm;
        const arena = x.arena;
        const top = tm.list.get(0);
        var stack: [template.depth_max + 1]Open = undefined;
        var depth: usize = 1;
        var owners: u32 = 0;
        assert(x.node_names.items.len == 0);
        try x.node_names.append(arena, try x.names.intern(arena, "0"));
        try x.node_owner.append(arena, 0);
        x.shared[0] = .ground;
        try x.locals.appendNTimes(arena, .none, top.n_locals);
        stack[0] = .{ .t = 0, .i = 0, .next = top.insts, .end = top.insts + top.n_insts, .owner = 0, .path = 0, .ports = 0, .locals = 0 };
        // Bound: every pass visits one instance statement of one
        // expanded instance, or closes one instance: `size` counted both.
        while (depth > 0) {
            const f = &stack[depth - 1];
            if (f.next == f.end) {
                x.ports.shrinkRetainingCapacity(f.ports);
                x.locals.shrinkRetainingCapacity(f.locals);
                x.path.shrinkRetainingCapacity(f.path);
                depth -= 1;
                continue;
            }
            const j = f.next;
            f.next += 1;
            const inst = tm.insts.get(j);
            const pins: u32 = @intCast(x.ports.items.len);
            const name = x.deck.instances.items(.name)[x.deck.stmts.items(.row)[inst.stmt]];
            for (tm.pins.items[inst.pins..][0..inst.n_pins]) |pin| try x.ports.append(arena, try x.node(f, pin));
            if (inst.master.kind == .device) {
                const d = inst.master.ix;
                const c = x.cols[d];
                const k = x.inst_at[d];
                x.inst_at[d] += 1;
                c.names[k] = try x.flat(name);
                c.owners[k] = f.owner;
                @memcpy(c.pins[@as(usize, k) * x.pins_per[d] ..][0..inst.n_pins], x.ports.items[pins..]);
                c.first[k] = x.row_at[d];
                x.row0[x.base[j] + f.i] = x.row_at[d];
                x.row_at[d] += x.writes[j];
                x.ports.shrinkRetainingCapacity(pins);
                continue;
            }
            const child = tm.list.get(inst.master.ix);
            assert(depth <= template.depth_max);
            owners += 1;
            stack[depth] = .{ .t = inst.master.ix, .i = x.base[j] + f.i, .next = child.insts, .end = child.insts + child.n_insts, .owner = owners, .path = @intCast(x.path.items.len), .ports = pins, .locals = @intCast(x.locals.items.len) };
            depth += 1;
            try x.path.appendSlice(arena, x.names.str(name));
            try x.path.append(arena, '.');
            try x.locals.appendNTimes(arena, .none, child.n_locals);
        }
        assert(x.ports.items.len == 0 and x.path.items.len == 0);
    }

    /// The node the net `pin` is in the open instance `f`: a port's is
    /// the node the instance was given; a local's and a shared net's is
    /// made, named and owned the first time the walk meets it.
    fn node(x: *Expander, f: *const Open, pin: template.NetRef) Allocator.Error!NodeId {
        const row = x.tm.list.get(f.t);
        const local = pin.table == .frame and pin.ix >= row.ports;
        assert(pin.table == .shared or pin.ix < row.ports + row.n_locals);
        if (pin.table == .frame and !local) return x.ports.items[f.ports + pin.ix];
        const slot = if (local) &x.locals.items[f.locals + pin.ix - row.ports] else &x.shared[pin.ix];
        if (slot.* != .none) return slot.*;
        const name: Name = if (local) try x.flat(x.tm.locals.items[row.locals + pin.ix - row.ports]) else @fromBackingInt(@as(u32, pin.ix) - 1);
        slot.* = @fromBackingInt(@as(u32, @intCast(x.node_names.items.len)));
        try x.node_names.append(x.arena, name);
        try x.node_owner.append(x.arena, if (local) f.owner else 0);
        assert(slot.* != .ground);
        return slot.*;
    }

    /// The name `n` in the instance on top of the walk: its path, then
    /// `n` (language.md: the instance path joined by dots). The bytes of
    /// `n` are copied before the pool grows: `intern` moves them.
    fn flat(x: *Expander, n: Name) Allocator.Error!Name {
        const len = x.path.items.len;
        assert(len == 0 or x.path.items[len - 1] == '.');
        if (len == 0) return n;
        try x.path.appendSlice(x.arena, x.names.str(n));
        defer x.path.shrinkRetainingCapacity(len);
        assert(x.path.items.len > len);
        return x.names.intern(x.arena, x.path.items);
    }

    /// Fills every number: the templates from the highest down, each a
    /// block of `block` instances at a time. A template's parents are
    /// all higher than it, so what they hand its instances is there
    /// when it is reached.
    fn values(x: *Expander, comptime W: comptime_int, stack: []lanes.Lanes(W)) Allocator.Error!void {
        const heights = x.tm.list.items(.height);
        var h: u8 = heights[0];
        assert(h <= template.depth_max);
        assert(stack.len >= 1);
        // Bound: one pass per height, `depth_max` + 1 at most.
        while (true) : (h -= 1) {
            for (heights, 0..) |height, t| {
                if (height != h) continue;
                var site: usize = x.site_first[t];
                var a: usize = 0;
                // Bound: one pass per block of the template's instances.
                while (a < x.count[t]) : (a += block) try x.blockOf(W, stack, t, a, @min(block, x.count[t] - a), &site);
            }
            if (h == 0) break;
        }
    }

    /// Fills the values of instances `a .. a + n` of template `t`:
    /// their frame of parameter values, then every write of their
    /// devices and what they hand the instances below them. `site` is
    /// the first of the template's sites with an instance at or past
    /// `a`, and moves on with the blocks.
    fn blockOf(x: *Expander, comptime W: comptime_int, stack: []lanes.Lanes(W), t: usize, a: usize, n: usize, site: *usize) Allocator.Error!void {
        const tm = x.tm;
        const row = tm.list.get(t);
        const header: usize = if (row.stmt == rows.none) 0 else x.deck.row(.subckt, row.stmt).params.len;
        assert(n >= 1 and n <= block);
        assert(a + n <= x.count[t]);
        @memset(x.bound[0 .. header * block], 0);
        // What each site sets, for its instances in the block: a number,
        // or the column its parent's block evaluated.
        // Bound: one pass per site with an instance in the block.
        while (site.* < x.site_first[t + 1]) {
            const j = x.sites[site.*];
            const end = x.base[j] + @as(usize, x.count[x.holder[j]]);
            const lo = @max(a, x.base[j]);
            const hi = @min(a + n, end);
            if (lo >= hi) break;
            const inst = tm.insts.get(j);
            for (inst.keys..inst.keys + inst.n_keys) |k| {
                const v = tm.keys.get(k);
                if (v.key == template.multiplier) continue;
                const col = x.frame[@as(usize, v.key) * block + (lo - a) ..][0 .. hi - lo];
                if (v.tape.len == 0) @memset(col, v.number) else @memcpy(col, x.given[x.given_at[k] + (lo - x.base[j]) ..][0 .. hi - lo]);
                @memset(x.bound[@as(usize, v.key) * block + (lo - a) ..][0 .. hi - lo], 1);
            }
            if (end > a + n) break;
            site.* += 1;
        }
        // The defaults, in the order that lets each read the slots
        // before it. A header's slot keeps what a site set; a body's is
        // never set from outside.
        for (row.slots..row.slots + row.n_slots) |r| {
            const v = tm.slots.get(r);
            const col = x.frame[@as(usize, v.key) * block ..][0..n];
            if (v.key >= header) {
                x.eval(W, stack, v, col);
                continue;
            }
            x.eval(W, stack, v, x.out[0..n]);
            for (col, x.out[0..n], x.bound[@as(usize, v.key) * block ..][0..n]) |*c, default, set| c.* = if (set != 0) c.* else default;
        }
        const m: ?[]const f64 = if (x.multiplied[t]) x.mult[t][a..][0..n] else null;
        for (row.insts..row.insts + row.n_insts) |j| {
            const inst = tm.insts.get(j);
            if (inst.master.kind == .device) try x.write(W, stack, j, inst, a, n, m) else x.hand(W, stack, j, inst, a, n, m);
        }
    }

    /// Writes the settings of device instance statement `j` for the
    /// block's instances: each key's ordinal and value at the
    /// instance's rows. The device's multiplier is its own times `m`,
    /// the product of the multipliers above the instance; with no
    /// setting of its own it is one more row. A NaN is `not_a_number`,
    /// once a statement.
    fn write(x: *Expander, comptime W: comptime_int, stack: []lanes.Lanes(W), j: usize, inst: template.TInst, a: usize, n: usize, m: ?[]const f64) Allocator.Error!void {
        const first = x.row0[x.base[j] + a ..][0..n];
        const ord = x.mult_ord[inst.master.ix];
        const out = x.out[0..n];
        assert(x.writes[j] >= inst.n_keys);
        assert(x.writes[j] == inst.n_keys or m != null);
        for (inst.keys..inst.keys + inst.n_keys, 0..) |k, q| {
            const v = x.tm.keys.get(k);
            const id: ParamId = @fromBackingInt(@as(u16, @intCast(v.key)));
            x.eval(W, stack, v, out);
            if (m != null and v.key == ord) {
                for (out, m.?) |*o, above| o.* *= above;
            }
            var nan = false;
            for (out) |o| nan = nan or o != o;
            if (nan and !x.bad[j]) try x.diags.append(x.arena, template.diagAt(x.deck, .not_a_number, inst.stmt, 0));
            x.bad[j] = x.bad[j] or nan;
            for (first, out) |r, o| {
                x.param[r + q] = id;
                x.value[r + q] = o;
            }
        }
        if (x.writes[j] == inst.n_keys) return;
        for (first, m.?) |r, above| {
            x.param[r + inst.n_keys] = @fromBackingInt(@as(u16, @intCast(ord)));
            x.value[r + inst.n_keys] = above;
        }
    }

    /// Hands the instances that subcircuit instance statement `j` makes
    /// of the block's instances what their frames read: each setting
    /// that is a tape, evaluated in this frame, and the product of the
    /// multipliers above them, this statement's `m` among them.
    fn hand(x: *Expander, comptime W: comptime_int, stack: []lanes.Lanes(W), j: usize, inst: template.TInst, a: usize, n: usize, m: ?[]const f64) void {
        const c = inst.master.ix;
        const product: []f64 = if (x.multiplied[c]) x.mult[c][x.base[j] + a ..][0..n] else &.{};
        assert(inst.master.kind == .template);
        assert(x.base[j] + a + n <= x.count[c]);
        if (product.len > 0) {
            if (m) |above| @memcpy(product, above) else @memset(product, 1);
        }
        for (inst.keys..inst.keys + inst.n_keys) |k| {
            const v = x.tm.keys.get(k);
            if (v.key == template.multiplier) {
                x.eval(W, stack, v, x.out[0..n]);
                for (product, x.out[0..n]) |*p, own| p.* *= own;
            } else if (v.tape.len > 0) x.eval(W, stack, v, x.given[x.given_at[k] + a ..][0..n]);
        }
    }

    /// The value `v` of the block's instances into `out`: its number,
    /// or its tape over the frame, `temper` the deck's temperature and
    /// every distribution its nominal. No tape reads a swept name yet.
    fn eval(x: *Expander, comptime W: comptime_int, stack: []lanes.Lanes(W), v: template.Key, out: []f64) void {
        assert(out.len >= 1 and out.len <= block);
        if (v.tape.len == 0) return @memset(out, v.number);
        const ops = x.scope.kept.items[v.tape.start..][0..v.tape.len];
        assert(!core.expr.reads(ops).live);
        lanes.evalRows(W, .ieee, ops, x.scope.out.consts.items, .{ .slots = x.columns, .temper = x.temper }, stack, out);
    }
};

/// Expands the templates `tm` into a design, `W` instances of one
/// template to a lane (`width`; 1 is the scalar oracle, and every `W`
/// gives the same bits). `tm` is `template.compile`'s result with no
/// error row, for `deck` and the same `devices`; `scope` is the scope it
/// was compiled over. `names` is the deck's pool: the flattened names
/// are added to it with `arena`, which must be the allocator the deck
/// was read with. `temper_c` is what `temper` reads: the deck's
/// temperature. Fails only with `OutOfMemory`; every other problem is a
/// row of `Expanded.diags`.
pub fn expand(comptime W: comptime_int, arena: Allocator, deck: *const Deck, names: *core.InternPool, scope: *const globals.Scope, tm: *const Templates, devices: anytype, temper_c: f64) Allocator.Error!Expanded {
    const n_templates = tm.list.len;
    const n_insts = tm.insts.len;
    assert(n_templates >= 1);
    assert(!core.diag.hasError(tm.diags.items));
    var x: Expander = .{
        .arena = arena,
        .deck = deck,
        .names = names,
        .scope = scope,
        .tm = tm,
        .pins_per = try arena.alloc(u16, devices.len),
        .mult_ord = try arena.alloc(u32, devices.len),
        .inst_at = try filled(arena, u32, devices.len, 0),
        .row_at = try filled(arena, u32, devices.len, 0),
        .cols = try filled(arena, Cols, devices.len, .{}),
        .count = try filled(arena, u32, n_templates, 0),
        .multiplied = try filled(arena, bool, n_templates, false),
        .mult = try filled(arena, []f64, n_templates, &.{}),
        .site_first = try filled(arena, u32, n_templates + 1, 0),
        .sites = try arena.alloc(u32, n_insts),
        .holder = try arena.alloc(u32, n_insts),
        .base = try arena.alloc(u32, n_insts),
        .writes = try filled(arena, u32, n_insts, 0),
        .bad = try filled(arena, bool, n_insts, false),
        .given_at = try filled(arena, u32, tm.keys.len, rows.none),
        .shared = try filled(arena, NodeId, scope.def.len + 1, .none),
    };
    for (devices, x.pins_per, x.mult_ord) |*d, *pins, *ord| {
        pins.* = d.pins_shown;
        ord.* = template.multiplierOf(d) orelse rows.none;
    }
    if (!try x.size()) return .{ .diags = x.diags.items };
    try x.walk();
    // The value pass's block, and a lane stack as deep as the deepest tape.
    var slots: usize = 0;
    var depth: u32 = 1;
    for (tm.list.items(.n_slots)) |n| slots = @max(slots, n);
    for ([_][]const core.expr.Span{ tm.keys.items(.tape), tm.slots.items(.tape) }) |tapes| {
        for (tapes) |tape| depth = @max(depth, core.expr.depth(scope.kept.items[tape.start..][0..tape.len]) orelse 1);
    }
    x.frame = try arena.alloc(f64, slots * block);
    x.columns = try arena.alloc([]const f64, slots);
    for (x.columns, 0..) |*column, k| column.* = x.frame[k * block ..][0..block];
    x.bound = try arena.alloc(u8, slots * block);
    x.out = try arena.alloc(f64, block);
    x.temper = try filled(arena, f64, block, temper_c);
    try x.values(W, try arena.alloc(lanes.Lanes(W), depth));
    var batches: std.ArrayList(core.design.Batch) = .empty;
    for (x.cols, x.pins_per, x.inst_at, 0..) |c, pins, made, d| {
        if (c.names.len == 0) continue;
        assert(made == c.names.len);
        try batches.append(arena, .{ .device = @fromBackingInt(@as(u16, @intCast(d))), .pins_per = pins, .names = c.names, .owners = c.owners, .model = try filled(arena, core.design.ModelId, c.names.len, .none), .pins = c.pins, .first = c.first });
    }
    return .{ .design = .{ .node_names = x.node_names.items, .node_owner = x.node_owner.items, .batches = batches.items, .param = x.param, .value = x.value }, .diags = x.diags.items };
}

// ---- private ----

/// `n` entries of `T`, each `value`.
fn filled(arena: Allocator, comptime T: type, n: usize, value: T) Allocator.Error![]T {
    const out = try arena.alloc(T, n);
    @memset(out, value);
    assert(out.len == n);
    assert(n == 0 or std.meta.eql(out[0], value) or T == f64);
    return out;
}
