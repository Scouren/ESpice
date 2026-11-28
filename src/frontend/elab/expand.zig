//! The expansion: a deck's templates (`template.zig`) to the flattened
//! `core.Design`. In: the templates of a deck compiled with no error,
//! what the deck declares (its scope, its temperature) and the device
//! table. Out: `Expanded`: the nodes and, per device, one batch of
//! instances with their pins and their number writes; and one
//! `core.Diag` row per problem. Three passes, none recursive. `size`
//! counts every row from the templates alone. `walk` visits every
//! expanded instance once, depth-first in statement order, and gives
//! each node and each device its row and its name where the walk first
//! meets it: the old reader's order. `values` fills the numbers a
//! template at a time: each value is one tape evaluated for every
//! instance of its template at once, W instances to a lane
//! (`core.expr_lanes.evalRows`); `W == 1` is the scalar oracle. A
//! source's plan values are kept beside each instance (`Expanded.aux`);
//! its wave's `.tran` defaults are applied to each instance's numbers
//! (`sources.finish`); a pwl's points become list
//! writes, and one past the source models' table continues in the
//! sources of its tail, the instances after it.
//! Cites: docs/using/language.md "Names" (a name inside a subcircuit
//! instance is the instance path joined by dots), "Subcircuits"; the old
//! reader's src/frontend/Netlist/reader_nets.zig (a net is numbered
//! where first met; ground and `.global` nets keep their names),
//! reader_expand.zig and reader_card.zig:177-193 (an X card's `m` times
//! each card's own, on the devices ngspice multiplies), which this
//! replaces with `template.zig`.
//!
//! Contents:
//! - `pub const rows_max`, `pub const width`
//! - `pub const Expanded = struct`
//! - `pub fn expand(comptime W: comptime_int, arena: Allocator, deck: *Deck, declared: *const Declared, tm: *const Templates, devices: anytype) Allocator.Error!Expanded`

const std = @import("std");
const core = @import("core");
const rows = @import("../esp/rows.zig");
const declare = @import("declare.zig");
const template = @import("template.zig");
const sources = @import("sources.zig");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const lanes = core.expr_lanes;
const Deck = rows.Deck;
const Declared = declare.Declared;
const Templates = template.Templates;
const Name = core.Name;
const NodeId = core.design.NodeId;
const ParamId = core.design.ParamId;

/// The most rows of one kind a design holds: expanded instances (devices
/// and subcircuit instances together), nodes, number writes. A `u32` row
/// reaches it with one to spare for a sentinel. A hierarchy that expands
/// past it is `design_too_large`, before anything is allocated for it.
pub const rows_max: u64 = std.math.maxInt(u32) - 1;

/// The lane count to call `expand` with on this target: one cache line of
/// `f64` (8 on x86-64), faster than one lane at x86_64, x86_64_v2 and
/// x86_64_v3 in each of two runs (src/frontend/elab_bench.zig: 1.13 to
/// 1.56 times); 1, the scalar path, on a target with no vector of `f64`.
pub const width: comptime_int = if ((std.simd.suggestVectorLength(f64) orelse 1) >= 2) std.atomic.cache_line / @sizeOf(f64) else 1;

/// What `expand` returns. All memory is the arena's. With an error row
/// in `diags` the design is not to be read. `design` holds the nodes,
/// the batches and the number writes; the caller sets the rest.
pub const Expanded = struct {
    design: core.Design = .{},
    /// Per batch of `design`, the instance statement each of its
    /// instances stands for: where a problem binding finds is reported.
    stmts: []const []const u32 = &.{},
    /// Per batch of `design`, the plan values of each instance: instance
    /// k's are `aux[b][aux_first[b][k]..aux_first[b][k + 1]]`, a source's
    /// as `sources.aux_base` says, none for any other device and for the
    /// sources of a pwl's tail.
    aux: []const []const f64 = &.{},
    aux_first: []const []const u32 = &.{},
    /// Every problem, in the order found.
    diags: []const core.Diag = &.{},
};

/// One batch's columns while the walk fills them.
const Cols = struct { names: []Name = &.{}, owners: []u32 = &.{}, pins: []NodeId = &.{}, first: []u32 = &.{}, stmts: []u32 = &.{}, aux: []f64 = &.{}, aux_first: []u32 = &.{} };

/// One expanded instance the walk has open: template `t`, instance `i`
/// of it, its instance statements `next..end` still to visit, its owner
/// id, and where its path, its ports' nodes and its locals' nodes start
/// on the walk's three stacks.
const Open = struct { t: u32, i: u32, next: u32, end: u32, owner: u32, path: u32, ports: u32, locals: u32 };

/// In `Expander.taken`: the name is a node's; an instance's.
const node_bit: u8 = 1;
const device_bit: u8 = 2;

comptime {
    assert(@sizeOf(Open) == 32);
    assert(rows_max < std.math.maxInt(u32));
    assert(width >= 1);
}

/// The expansion's state: the tables `expand` returns while they fill,
/// what `size` counted, and the scratch of the passes.
const Expander = struct {
    arena: Allocator,
    deck: *Deck,
    declared: *const Declared,
    tm: *const Templates,
    /// Per row of the device table: pins per instance; the ordinal the
    /// multiplier is written to, `rows.none` for none; the next row of
    /// its batch; the next row of `param`; the next plan value of its
    /// batch; its batch's columns.
    pins_per: []u16,
    mult_ord: []u32,
    next_row: []u32,
    next_write: []u32,
    next_aux: []u32,
    cols: []Cols,
    /// Per template: how many expanded instances it has; whether one
    /// stands below a subcircuit instance with a multiplier; the next
    /// instance the walk opens; its frame, slot k of instance i at
    /// `k * count + i` (NaN: not set); the product of the multipliers
    /// above each instance, when `multiplied`.
    count: []u32,
    multiplied: []bool,
    next_inst: []u32,
    frame: [][]f64,
    mult: [][]f64,
    /// Per instance statement: where its entries of `made` start; the
    /// rows of `param` one expanded device instance of it writes; whether
    /// the product above it is its device's.
    base: []u32,
    writes: []u32,
    takes: []bool,
    /// Per instance statement: its source's shape, null for any other.
    shapes: []?sources.Shape,
    /// The first `.tran`'s step and stop, which the sources' defaults read.
    tran: [2]f64,
    list_writes: std.ArrayList(core.design.ListWrite) = .empty,
    list_values: std.ArrayList(f64) = .empty,
    /// Entry `base[j] + i`: what instance i of statement j's template
    /// made of it: its row of the batch (a device), its instance of the
    /// child (a subcircuit).
    made: []u32 = &.{},
    node_names: std.ArrayList(Name) = .empty,
    node_owner: std.ArrayList(u32) = .empty,
    /// Per `.global` net (`template.NetRef` row `1 + name`): its node,
    /// `.none` until the walk meets it.
    shared: []NodeId,
    /// Per name of the pool: `node_bit`, `device_bit` once a node or an
    /// instance has it.
    taken: []u8 = &.{},
    param: []ParamId = &.{},
    value: []f64 = &.{},
    diags: std.ArrayList(core.Diag) = .empty,
    /// The walk's stacks: the nodes of the open instances' ports and
    /// locals, and the path of the instance on top, a dot after each name.
    ports: std.ArrayList(NodeId) = .empty,
    locals: std.ArrayList(NodeId) = .empty,
    path: std.ArrayList(u8) = .empty,
    /// The value pass's scratch: one result column, `temper` per row, the
    /// slot columns of the template at hand.
    out: []f64 = &.{},
    temper: []f64 = &.{},
    columns: [][]const f64 = &.{},

    /// Counts what the expansion holds, from the templates alone, then
    /// allocates it. False, with one `design_too_large` row at the
    /// statement whose rows pass `rows_max`, when a count does.
    fn size(x: *Expander, devices: anytype) Allocator.Error!bool {
        const tm = x.tm;
        const arena = x.arena;
        const heights = tm.list.items(.height);
        const count = try filled(arena, u64, tm.list.len, 0);
        const insts = try filled(arena, u64, devices.len, 0);
        const writes = try filled(arena, u64, devices.len, 0);
        const auxes = try filled(arena, u64, devices.len, 0);
        // Made instances, nodes (ground and every name for a `.global`
        // net counted up front), number writes, plan values and the
        // sources of pwl tails.
        var total = [4]u64{ 0, 1 + x.shared.len, 0, 0 };
        assert(heights[0] <= template.depth_max);
        count[0] = 1;
        var h: u8 = heights[0];
        // Bound: one pass per height, `depth_max` + 1 at most. Every
        // template an instance of t stands in is higher than t, so
        // `count[t]` is whole when t is reached.
        while (true) : (h -= 1) {
            for (heights, 0..) |height, t| {
                if (height != h) continue;
                const row = tm.list.get(t);
                total[1] +|= count[t] *| row.n_locals;
                for (row.insts..row.insts + row.n_insts) |j| {
                    const inst = tm.insts.get(j);
                    const keys = tm.keys.items(.key)[inst.keys..][0..inst.n_keys];
                    x.base[j] = @truncate(total[0]); // past `rows_max`: refused below, never read
                    total[0] +|= count[t];
                    const m = inst.master.ix;
                    if (inst.master.kind == .template) {
                        count[m] +|= count[t];
                        x.multiplied[m] = x.multiplied[m] or x.multiplied[t] or std.mem.findScalar(u32, keys, template.multiplier) != null;
                    } else {
                        const shape = sources.shapeOf(x.deck, inst.stmt);
                        const segs: u64 = if (shape) |s| sources.segments(s.points) else 0;
                        const tail = if (segs > 0) segs * shape.?.segWrites() else 0;
                        var own: u32 = 0;
                        for (keys) |k| own += @intFromBool(k < sources.aux_base);
                        x.shapes[j] = shape;
                        x.takes[j] = x.multiplied[t] and x.mult_ord[m] != rows.none and takesProduct(x.deck, inst.stmt);
                        x.writes[j] = own + @intFromBool(x.takes[j] and std.mem.findScalar(u32, keys, x.mult_ord[m]) == null);
                        insts[m] +|= count[t] *| (1 + segs);
                        writes[m] +|= count[t] *| (x.writes[j] + tail);
                        total[2] +|= count[t] *| (x.writes[j] + tail);
                        if (shape) |s| {
                            auxes[m] +|= count[t] *| s.auxWidth();
                            total[3] +|= count[t] *| (s.auxWidth() + segs);
                            if (!s.current) total[1] +|= count[t] *| segs;
                        }
                    }
                    // A child's count is at most `total[0]`: each instance it has was counted there.
                    if (std.mem.max(u64, &total) <= rows_max) continue;
                    try x.diags.append(arena, template.diagAt(x.deck, .design_too_large, inst.stmt, 0));
                    return false;
                }
            }
            if (h == 0) break;
        }
        var first: u32 = 0;
        for (x.cols, insts, writes, auxes, x.pins_per, x.next_write) |*c, n, w, ax, pins, *at| {
            at.* = first;
            first += @intCast(w);
            if (n == 0) continue;
            c.* = .{ .names = try arena.alloc(Name, n), .owners = try arena.alloc(u32, n), .pins = try filled(arena, NodeId, n * pins, .none), .first = try arena.alloc(u32, n + 1), .stmts = try arena.alloc(u32, n), .aux = try filled(arena, f64, ax, std.math.nan(f64)), .aux_first = try arena.alloc(u32, n + 1) };
            c.first[n] = first;
            c.aux_first[n] = @intCast(ax);
        }
        for (count, x.count, tm.list.items(.n_slots), x.frame, x.multiplied, x.mult) |n, *c, slots, *f, on, *m| {
            c.* = @intCast(n);
            f.* = try filled(arena, f64, slots * n, std.math.nan(f64));
            if (on) m.* = try filled(arena, f64, n, 1);
        }
        x.made = try arena.alloc(u32, total[0]);
        x.param = try arena.alloc(ParamId, total[2]);
        x.value = try arena.alloc(f64, total[2]);
        x.taken = try filled(arena, u8, x.deck.names.offs.items.len + total[0] + total[1], 0);
        try x.node_names.ensureTotalCapacityPrecise(arena, total[1]);
        try x.node_owner.ensureTotalCapacityPrecise(arena, total[1]);
        assert(first == total[2]);
        return true;
    }

    /// Visits every expanded instance once, depth-first, each template's
    /// instance statements in their order: a node is made where it is
    /// first met, a device takes the next row of its batch, a subcircuit
    /// instance the next owner id. Open instances: `depth_max` + 1 at most.
    fn walk(x: *Expander) Allocator.Error!void {
        const tm = x.tm;
        const arena = x.arena;
        const top = tm.list.get(0);
        var stack: [template.depth_max + 1]Open = undefined;
        var depth: usize = 1;
        var owners: u32 = 0;
        assert(x.node_names.items.len == 0);
        const zero = try x.deck.names.intern(arena, "0");
        try x.claim(zero, node_bit, rows.none);
        x.node_names.appendAssumeCapacity(zero);
        x.node_owner.appendAssumeCapacity(0);
        try x.locals.appendNTimes(arena, .none, top.n_locals);
        stack[0] = .{ .t = 0, .i = 0, .next = top.insts, .end = top.insts + top.n_insts, .owner = 0, .path = 0, .ports = 0, .locals = 0 };
        // Bound: each pass visits one instance statement of one open
        // instance, or closes one: twice the instances `size` counted, + 1.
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
            const at: u32 = @intCast(x.ports.items.len);
            const name = x.deck.instances.items(.name)[x.deck.stmts.items(.row)[inst.stmt]];
            for (tm.pins.items[inst.pins..][0..inst.n_pins]) |pin| try x.ports.append(arena, try x.node(f, pin, inst.stmt));
            const m = inst.master.ix;
            if (inst.master.kind == .device) {
                const c = x.cols[m];
                const k = x.next_row[m];
                const shape = x.shapes[j];
                const segs = if (shape) |s| sources.segments(s.points) else 0;
                const pins = x.pins_per[m];
                x.next_row[m] += 1 + segs;
                x.made[x.base[j] + f.i] = k;
                c.names[k] = try x.flat(name);
                try x.claim(c.names[k], device_bit, inst.stmt);
                // A pwl's tail: its sources follow it in the batch, under its
                // name, in parallel, or for a voltage source in series
                // through new unnamed nodes to its n- (net_card.zig:120-134).
                for (k..k + 1 + segs) |r| {
                    c.names[r] = c.names[k];
                    c.owners[r] = f.owner;
                    c.stmts[r] = inst.stmt;
                    @memcpy(c.pins[r * pins ..][0..inst.n_pins], x.ports.items[at..]);
                    c.first[r] = x.next_write[m];
                    x.next_write[m] += if (r == k) x.writes[j] else shape.?.segWrites();
                    c.aux_first[r] = x.next_aux[m];
                    x.next_aux[m] += if (r > k) 0 else if (shape) |s| s.auxWidth() else 0;
                    if (r == k or shape.?.current) continue;
                    const joint = try x.unnamed(f.owner);
                    c.pins[(r - 1) * pins + 1] = joint;
                    c.pins[r * pins] = joint;
                }
                x.ports.shrinkRetainingCapacity(at);
                continue;
            }
            const child = tm.list.get(m);
            assert(depth <= template.depth_max);
            owners += 1;
            x.made[x.base[j] + f.i] = x.next_inst[m];
            stack[depth] = .{ .t = m, .i = x.next_inst[m], .next = child.insts, .end = child.insts + child.n_insts, .owner = owners, .path = @intCast(x.path.items.len), .ports = at, .locals = @intCast(x.locals.items.len) };
            x.next_inst[m] += 1;
            depth += 1;
            try x.path.appendSlice(arena, x.deck.names.str(name));
            try x.path.append(arena, '.');
            try x.locals.appendNTimes(arena, .none, child.n_locals);
        }
        assert(x.ports.items.len == 0);
        assert(x.path.items.len == 0);
    }

    /// The node net `pin` is in the open instance `f`: a port's is the
    /// node the instance was given; a local's and a `.global` net's is
    /// made, named and owned when the walk first meets it, at statement
    /// `stmt`.
    fn node(x: *Expander, f: *const Open, pin: template.NetRef, stmt: u32) Allocator.Error!NodeId {
        const row = x.tm.list.get(f.t);
        const local = pin.table == .frame and pin.ix >= row.ports;
        assert(pin.table == .shared or pin.ix < row.ports + row.n_locals);
        if (pin == template.NetRef.ground) return .ground;
        if (pin.table == .frame and !local) return x.ports.items[f.ports + pin.ix];
        const slot = if (local) &x.locals.items[f.locals + pin.ix - row.ports] else &x.shared[pin.ix - 1];
        if (slot.* != .none) return slot.*;
        const name: Name = if (local) try x.flat(x.tm.locals.items[row.locals + pin.ix - row.ports]) else @fromBackingInt(@as(u32, pin.ix) - 1);
        try x.claim(name, node_bit, stmt);
        slot.* = @fromBackingInt(@as(u32, @intCast(x.node_names.items.len)));
        x.node_names.appendAssumeCapacity(name);
        x.node_owner.appendAssumeCapacity(if (local) f.owner else 0);
        assert(slot.* != .ground);
        return slot.*;
    }

    /// A new node no name stands for, owned by `owner`: a joint of a
    /// voltage source's pwl tail (the old pass's unlabelled rows). It is
    /// named "", which no other node or instance can be.
    fn unnamed(x: *Expander, owner: u32) Allocator.Error!NodeId {
        const id: NodeId = @fromBackingInt(@as(u32, @intCast(x.node_names.items.len)));
        assert(x.node_names.items.len < x.node_names.capacity);
        x.node_names.appendAssumeCapacity(try x.deck.names.intern(x.arena, ""));
        x.node_owner.appendAssumeCapacity(owner);
        assert(id != .ground);
        return id;
    }

    /// The name `n` in the instance on top of the walk: its path, then
    /// `n` (language.md "Names"). The bytes of `n` are copied before the
    /// pool grows: `intern` moves them.
    fn flat(x: *Expander, n: Name) Allocator.Error!Name {
        const len = x.path.items.len;
        assert(len == 0 or x.path.items[len - 1] == '.');
        if (len == 0) return n;
        try x.path.appendSlice(x.arena, x.deck.names.str(n));
        defer x.path.shrinkRetainingCapacity(len);
        assert(x.path.items.len > len);
        return x.deck.names.intern(x.arena, x.path.items);
    }

    /// Marks name `n` as a node's or an instance's (`bit`). A second node
    /// or instance of one name, which a top-level name with a dot can
    /// meet, is `duplicate_name` at statement `stmt`.
    fn claim(x: *Expander, n: Name, bit: u8, stmt: u32) Allocator.Error!void {
        const t = &x.taken[@backingInt(n)];
        assert(bit == node_bit or bit == device_bit);
        assert(stmt != rows.none or t.* == 0);
        if (t.* & bit != 0) try x.diags.append(x.arena, template.diagAt(x.deck, .duplicate_name, stmt, @backingInt(n)));
        t.* |= bit;
    }

    /// Fills every number: the templates from the highest down. Every
    /// template an instance of t stands in is higher than t, so what
    /// they hand t's instances is there when t is reached.
    fn values(x: *Expander, comptime W: comptime_int, stack: []lanes.Lanes(W)) Allocator.Error!void {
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
                        x.eval(W, stack, row.n_slots, v, col);
                        continue;
                    }
                    x.eval(W, stack, row.n_slots, v, x.out[0..n]);
                    for (col, x.out[0..n]) |*c, default| c.* = if (c.* != c.*) default else c.*;
                }
                for (row.insts..row.insts + row.n_insts) |j| try x.writeOf(W, stack, @intCast(t), @intCast(j));
            }
            if (h == 0) break;
        }
    }

    /// The writes of instance statement `j` of template `t`, for every
    /// instance of `t` at once. A device's: each setting at its row of
    /// `param` and `value`, a source's plan value into its instance's
    /// `aux`; its multiplier times the product of those above it, or that
    /// product as one more row; then a source's `sources.finish`. A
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
            x.eval(W, stack, x.tm.list.items(.n_slots)[t], v, out);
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
    fn lists(x: *Expander, devices: anytype) Allocator.Error!void {
        var b: u32 = 0;
        assert(x.list_writes.items.len == 0);
        for (x.cols, 0..) |c, m| {
            if (c.names.len == 0) continue;
            defer b += 1;
            const d = &devices[m];
            const ids = [_]?ParamId{ d.resolve("pwl_times"), d.resolve("pwl_values"), d.resolve("waveform"), d.resolve("pwl_len"), d.resolve("pwl_td") };
            var k: u32 = 0;
            // Bound: each pass steps past one instance and its tail.
            while (k < c.names.len) : (k += 1) {
                const s = sources.shapeOf(x.deck, c.stmts[k]) orelse continue;
                if (s.wave != .pwl) continue;
                const pts = c.aux[c.aux_first[k]..][sources.aux_fixed..s.auxWidth()];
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
};

/// Expands the templates `tm` into a design, `W` instances of one
/// template to a lane: every `W` gives the same bits, and `W == 1` is
/// the scalar oracle. `tm` is `template.compile`'s result with no error
/// row, for `deck`, `declared` and the same `devices`. The flattened
/// names are added to `deck.names` with `arena`, which must be the
/// allocator the deck was read with: a `Name` of the design is an id of
/// that pool. `temper` reads `.option temp`, else 27 °C. Fails only with
/// `OutOfMemory`; every other problem is a row of `Expanded.diags`.
pub fn expand(comptime W: comptime_int, arena: Allocator, deck: *Deck, declared: *const Declared, tm: *const Templates, devices: anytype) Allocator.Error!Expanded {
    const n_templates = tm.list.len;
    const n_insts = tm.insts.len;
    assert(n_templates >= 1);
    assert(!core.diag.hasError(tm.diags.items));
    var x: Expander = .{
        .arena = arena,
        .deck = deck,
        .declared = declared,
        .tm = tm,
        .pins_per = try arena.alloc(u16, devices.len),
        .mult_ord = try arena.alloc(u32, devices.len),
        .next_row = try filled(arena, u32, devices.len, 0),
        .next_write = try arena.alloc(u32, devices.len),
        .cols = try filled(arena, Cols, devices.len, .{}),
        .count = try arena.alloc(u32, n_templates),
        .multiplied = try filled(arena, bool, n_templates, false),
        .next_inst = try filled(arena, u32, n_templates, 0),
        .frame = try arena.alloc([]f64, n_templates),
        .mult = try filled(arena, []f64, n_templates, &.{}),
        .base = try arena.alloc(u32, n_insts),
        .writes = try filled(arena, u32, n_insts, 0),
        .takes = try filled(arena, bool, n_insts, false),
        .shapes = try filled(arena, ?sources.Shape, n_insts, null),
        .tran = if (tm.tran.items.len > 0) tm.tran.items[0] else sources.tran_default,
        .next_aux = try filled(arena, u32, devices.len, 0),
        .shared = try filled(arena, NodeId, declared.global.len, .none),
    };
    for (devices, x.pins_per, x.mult_ord) |*d, *pins, *ord| {
        pins.* = d.pins_shown;
        const id = d.resolve("m") orelse d.resolve("mfactor");
        ord.* = if (id) |p| @backingInt(p) else rows.none;
    }
    if (!try x.size(devices)) return .{ .diags = x.diags.items };
    try x.walk();
    // The value pass's scratch: as wide as the widest template, a lane
    // stack as deep as the deepest tape.
    var widest: u32 = 1;
    var slots: u32 = 0;
    var depth: u32 = 1;
    for (x.count, tm.list.items(.n_slots)) |n, k| {
        widest = @max(widest, n);
        slots = @max(slots, k);
    }
    for ([_][]const core.expr.Span{ tm.keys.items(.tape), tm.slots.items(.tape) }) |tapes| {
        for (tapes) |tape| {
            if (tape.len > 0) depth = @max(depth, core.expr.depth(declared.scope.kept.items[tape.start..][0..tape.len]).?);
        }
    }
    x.out = try arena.alloc(f64, widest);
    x.temper = try filled(arena, f64, widest, declared.options.defaults.temp_c orelse 27);
    x.columns = try arena.alloc([]const f64, slots);
    try x.values(W, try arena.alloc(lanes.Lanes(W), depth));
    try x.lists(devices);
    var batches: std.ArrayList(core.design.Batch) = .empty;
    var stmts: std.ArrayList([]const u32) = .empty;
    var aux: std.ArrayList([]const f64) = .empty;
    var aux_first: std.ArrayList([]const u32) = .empty;
    for (x.cols, x.pins_per, x.next_row, 0..) |c, pins, made, d| {
        if (c.names.len == 0) continue;
        assert(made == c.names.len);
        try batches.append(arena, .{ .device = @fromBackingInt(@as(u16, @intCast(d))), .pins_per = pins, .names = c.names, .owners = c.owners, .model = try filled(arena, core.design.ModelId, c.names.len, .none), .pins = c.pins, .first = c.first });
        try stmts.append(arena, c.stmts);
        try aux.append(arena, c.aux);
        try aux_first.append(arena, c.aux_first);
    }
    return .{
        .design = .{ .node_names = x.node_names.items, .node_owner = x.node_owner.items, .batches = batches.items, .param = x.param, .value = x.value, .list_writes = x.list_writes.items, .list_values = x.list_values.items },
        .stmts = stmts.items,
        .aux = aux.items,
        .aux_first = aux_first.items,
        .diags = x.diags.items,
    };
}

// ---- private ----

/// Whether the product of the multipliers above instance statement
/// `stmt` goes into its device's multiplier: the old reader's set,
/// ngspice's (src/frontend/Netlist/reader_card.zig:182-187,
/// inpcom.c:4253-4271): not a voltage source, a vcvs, a ccvs, a line, a
/// mutual coupling or a `v=` behavioural source. Which devices take it
/// is the owner's question (handoff/README.md section 7).
fn takesProduct(deck: *const Deck, stmt: u32) bool {
    const i = deck.stmts.items(.row)[stmt];
    const p = deck.instances.items(.prim)[i];
    assert(deck.stmts.items(.kind)[stmt] == .instance);
    assert(p != .modelled); // a model's instance is E7's; a subcircuit's is no device
    return switch (p) {
        .resistor, .capacitor, .inductor, .isource, .vccs, .cccs => true,
        .vsource, .vcvs, .ccvs, .tline, .mutual => false,
        .bsource => deck.settings(.bsource, i).i != null,
        .modelled => unreachable,
    };
}

/// `n` entries of `T`, each `value`.
fn filled(arena: Allocator, comptime T: type, n: usize, value: T) Allocator.Error![]T {
    const out = try arena.alloc(T, n);
    @memset(out, value);
    assert(out.len == n);
    assert(n == 0 or std.meta.eql(out[0], value) or T == f64);
    return out;
}
