//! The expansion: a deck's templates (`template.zig`) to the flattened
//! `core.Design`. In: the templates of a deck compiled with no error,
//! what the deck declares (its scope, its temperature) and the device
//! table. Out: `Expanded`: the nodes and, per device, one batch of
//! instances with their pins and their number writes; and one
//! `core.Diag` row per problem. Three passes, none recursive. `size`
//! counts every row from the templates alone. `walk` visits every
//! expanded instance once, depth-first in statement order, and gives
//! each node and each device its row and its name where the walk first
//! meets it: the old reader's order. A port source's z0 resistor and the
//! node behind it are placed with it (net_card.zig:107-120): the resistor
//! is one of the first rows of the resistor batch, in walk order, and the
//! source names it in `Batch.refs`. The third pass, the numbers, is
//! `numbers.zig`'s, over this file's `Expander`.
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
//! - `pub const Expander = struct`
//! - `pub fn expand(comptime W: comptime_int, arena: Allocator, deck: *Deck, declared: *const Declared, tm: *const Templates, devices: anytype) Allocator.Error!Expanded`
//! - `pub fn expandWith(comptime W: comptime_int, comptime C: type, arena: Allocator, deck: *Deck, declared: *const Declared, tm: *const Templates, devices: anytype) Allocator.Error!Expanded`

const std = @import("std");
const core = @import("core");
const rows = @import("../esp/rows.zig");
const declare = @import("declare.zig");
const template = @import("template.zig");
const numbers = @import("numbers.zig");
const sources = @import("sources.zig");
const tapes = @import("tapes.zig");
const models = @import("models.zig");
const variants = @import("variants.zig");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const lanes = core.expr_lanes;
const Deck = rows.Deck;
const Declared = declare.Declared;
const Templates = template.Templates;
const Name = core.Name;
const NodeId = core.design.NodeId;
const ParamId = core.design.ParamId;
const DeviceId = core.design.DeviceId;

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
    /// Per row of `design.models`, its `.model` statement.
    model_stmts: []const u32 = &.{},
    /// Every problem, in the order found.
    diags: []const core.Diag = &.{},
};

/// The expansion's state: the tables `expand` returns while they fill,
/// what `size` counted, and the scratch of the passes. Public for
/// `numbers.zig`, the pass that fills the numbers; no caller of `expand`
/// sees it.
pub const Expander = struct {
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
    /// The behavioural instances' tapes, their rows and their constants
    /// (`tapes.emit`, `tapes.fill`).
    tapes: std.ArrayList(core.design.Tape) = .empty,
    ops: std.ArrayList(core.expr.Op) = .empty,
    consts: std.ArrayList(f64) = .empty,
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
    /// The ports' z0 resistors (`port`).
    res: Res = .{},
    /// Per row of `Templates.models`: its keys' values in each frame of
    /// its template, key k of frame i at `k * count + i`; empty for a
    /// model no instance names. The design's models and their statements
    /// (`variants.pick`).
    model_values: [][]f64 = &.{},
    models: std.ArrayList(core.design.Model) = .empty,
    model_stmts: std.ArrayList(u32) = .empty,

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
        const ported = try filled(arena, bool, devices.len, false);
        // Made instances, nodes (ground and every name for a `.global`
        // net counted up front), number writes, plan values, the
        // sources of pwl tails and the ports' resistors.
        var total = [5]u64{ 0, 1 + x.shared.len, 0, 0, 0 };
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
                        // A behavioural instance's plan values are its holes (`tapes.zig`).
                        const holes: u64 = if (inst.behave == rows.none) 0 else tm.behave.items[inst.behave].n_holes;
                        auxes[m] +|= count[t] *| holes;
                        total[3] +|= count[t] *| holes;
                        x.takes[j] = x.multiplied[t] and x.mult_ord[m] != rows.none and takesProduct(x.deck, inst.stmt);
                        x.writes[j] = own + @intFromBool(x.takes[j] and std.mem.findScalar(u32, keys, x.mult_ord[m]) == null);
                        insts[m] +|= count[t] *| (1 + segs);
                        writes[m] +|= count[t] *| (x.writes[j] + tail);
                        total[2] +|= count[t] *| (x.writes[j] + tail);
                        if (shape) |s| {
                            auxes[m] +|= count[t] *| s.auxWidth();
                            total[3] +|= count[t] *| (s.auxWidth() + segs);
                            if (!s.current) total[1] +|= count[t] *| (segs + @intFromBool(s.port));
                            if (s.port) {
                                // The device table has a resistor (`Res`).
                                assert(x.res.row != rows.none);
                                ported[m] = true;
                                insts[x.res.row] +|= count[t];
                                writes[x.res.row] +|= 2 *| count[t];
                                total[2] +|= 2 *| count[t];
                                total[4] +|= count[t];
                            }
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
        for (x.cols, insts, writes, auxes, x.pins_per, x.next_write, ported, 0..) |*c, n, w, ax, pins, *at, on, m| {
            at.* = first;
            first += @intCast(w);
            if (m < x.res.row) x.res.base += @intCast(n);
            if (n == 0) continue;
            c.* = .{ .model = try filled(arena, core.design.ModelId, n, .none), .names = try arena.alloc(Name, n), .owners = try arena.alloc(u32, n), .pins = try filled(arena, NodeId, n * pins, .none), .first = try arena.alloc(u32, n + 1), .stmts = try arena.alloc(u32, n), .aux = try filled(arena, f64, ax, std.math.nan(f64)), .aux_first = try arena.alloc(u32, n + 1), .refs = if (on) try filled(arena, DeviceId, n, .none) else &.{} };
            c.first[n] = first;
            c.aux_first[n] = @intCast(ax);
        }
        // The ports' resistors are the first rows of their batch, and
        // their writes its first (`device.build` numbers each with its
        // source).
        x.res.n = @intCast(total[4]);
        if (x.res.n > 0) {
            x.res.write = x.next_write[x.res.row];
            x.next_write[x.res.row] += 2 * x.res.n;
            x.next_row[x.res.row] = x.res.n;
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
        // A model an instance names has its values in each frame of its template.
        x.model_values = try filled(arena, []f64, tm.models.len, &.{});
        for (tm.insts.items(.model), tm.insts.items(.tiers)) |cands, tiers| {
            if (cands == rows.none) continue;
            for (tm.cands.items[cands..][0 .. tiers[0] + tiers[1] + tiers[2]]) |r| {
                const values = &x.model_values[r];
                if (values.len == 0) values.* = try arena.alloc(f64, @as(usize, tm.models.items(.n_keys)[r]) * x.count[tm.models.items(.template)[r]]);
            }
        }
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
                const shown = @min(inst.n_pins, pins); // a behavioural source's controls are no pins of its batch
                const holes: u32 = if (inst.behave == rows.none) 0 else tm.behave.items[inst.behave].n_holes;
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
                    @memcpy(c.pins[r * pins ..][0..shown], x.ports.items[at..][0..shown]);
                    c.first[r] = x.next_write[m];
                    x.next_write[m] += if (r == k) x.writes[j] else shape.?.segWrites();
                    c.aux_first[r] = x.next_aux[m];
                    x.next_aux[m] += if (r > k) 0 else if (shape) |s| s.auxWidth() else holes;
                    if (r == k or shape.?.current) continue;
                    const joint = try x.unnamed(f.owner);
                    c.pins[(r - 1) * pins + 1] = joint;
                    c.pins[r * pins] = joint;
                }
                if (shape != null and shape.?.port) try x.port(c, k, pins, inst.stmt, f.owner);
                if (inst.behave != rows.none) try tapes.emit(x, m, k, tm.behave.items[inst.behave], x.ports.items[at + pins ..]);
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

    /// Makes source row `k` of columns `c`, `pins` pins each, at statement
    /// `stmt` in subcircuit instance `owner`, a port: a new node named
    /// `<its name>#res` (net_card.zig:118) becomes the source's n+, and
    /// the next port resistor goes from the old n+ to that node, `noisy`
    /// 0, its `r` the port's z0 (`numbers.values`). The source names the
    /// resistor in its `refs`.
    fn port(x: *Expander, c: Cols, k: u32, pins: u16, stmt: u32, owner: u32) Allocator.Error!void {
        const r = x.cols[x.res.row];
        const q = x.res.next;
        assert(q < x.res.n and x.pins_per[x.res.row] == 2);
        assert(c.refs.len == c.names.len and c.refs[k] == .none);
        x.res.next += 1;
        r.names[q] = try x.deck.names.intern(x.arena, try std.mem.concat(x.arena, u8, &.{ x.deck.names.str(c.names[k]), "#res" }));
        try x.claim(r.names[q], node_bit, stmt);
        const behind: NodeId = @fromBackingInt(@as(u32, @intCast(x.node_names.items.len)));
        x.node_names.appendAssumeCapacity(r.names[q]);
        x.node_owner.appendAssumeCapacity(owner);
        r.owners[q] = owner;
        r.stmts[q] = stmt;
        r.pins[2 * q ..][0..2].* = .{ c.pins[k * pins], behind };
        c.pins[k * pins] = behind;
        r.first[q] = x.res.write + 2 * q;
        r.aux_first[q] = 0;
        x.param[r.first[q]..][0..2].* = x.res.ord;
        x.value[r.first[q] + 1] = 0;
        c.refs[k] = @fromBackingInt(x.res.base + q);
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
};

/// One batch's columns while the walk fills them.
const Cols = struct { model: []core.design.ModelId = &.{}, names: []Name = &.{}, owners: []u32 = &.{}, pins: []NodeId = &.{}, first: []u32 = &.{}, stmts: []u32 = &.{}, aux: []f64 = &.{}, aux_first: []u32 = &.{}, refs: []DeviceId = &.{} };

/// The ports' z0 resistors: the device table's `resistor` row
/// (`rows.none` for a table with none, or none that writes `noisy`) and
/// its `r` and `noisy` ordinals; how many `size` counted, the first
/// device id of their batch, the next one the walk places and the first
/// write of the first.
const Res = struct { row: u32 = rows.none, ord: [2]ParamId = undefined, n: u32 = 0, base: u32 = 0, next: u32 = 0, write: u32 = 0 };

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

/// Expands the templates `tm` into a design, `W` instances of one
/// template to a lane: every `W` gives the same bits, and `W == 1` is
/// the scalar oracle. `tm` is `template.compile`'s result with no error
/// row, for `deck`, `declared` and the same `devices`. The flattened
/// names are added to `deck.names` with `arena`, which must be the
/// allocator the deck was read with: a `Name` of the design is an id of
/// that pool. `temper` reads `.option temp`, else 27 °C. Fails only with
/// `OutOfMemory`; every other problem is a row of `Expanded.diags`.
pub fn expand(comptime W: comptime_int, arena: Allocator, deck: *Deck, declared: *const Declared, tm: *const Templates, devices: anytype) Allocator.Error!Expanded {
    return expandWith(W, variants.Ctx, arena, deck, declared, tm, devices);
}

/// `expand` with the variant memo's context `C` (`variants.pickWith`).
pub fn expandWith(comptime W: comptime_int, comptime C: type, arena: Allocator, deck: *Deck, declared: *const Declared, tm: *const Templates, devices: anytype) Allocator.Error!Expanded {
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
    for (devices, 0..) |*d, k| if (std.mem.eql(u8, d.primitive, "resistor") and d.resolve("noisy") != null) {
        x.res = .{ .row = @intCast(k), .ord = .{ d.resolve("r").?, d.resolve("noisy").? } };
    };
    for (devices, x.pins_per, x.mult_ord) |*d, *pins, *ord| {
        pins.* = d.pins_shown;
        ord.* = if (models.multiplierOf(d)) |p| @backingInt(p) else rows.none;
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
    for ([_][]const core.expr.Span{ tm.keys.items(.tape), tm.slots.items(.tape) }) |spans| {
        for (spans) |tape| {
            if (tape.len > 0) depth = @max(depth, core.expr.depth(declared.scope.kept.items[tape.start..][0..tape.len]).?);
        }
    }
    x.out = try arena.alloc(f64, widest);
    x.temper = try filled(arena, f64, widest, declared.options.defaults.temp_c orelse 27);
    x.columns = try arena.alloc([]const f64, slots);
    try numbers.values(&x, W, try arena.alloc(lanes.Lanes(W), depth));
    try variants.pickWith(C, &x, devices);
    try numbers.lists(&x, devices);
    if (!core.diag.hasError(x.diags.items)) try numbers.ports(&x);
    var batches: std.ArrayList(core.design.Batch) = .empty;
    var stmts: std.ArrayList([]const u32) = .empty;
    var aux: std.ArrayList([]const f64) = .empty;
    var aux_first: std.ArrayList([]const u32) = .empty;
    for (x.cols, x.pins_per, x.next_row, 0..) |c, pins, made, d| {
        if (c.names.len == 0) continue;
        assert(made == c.names.len);
        try batches.append(arena, .{ .device = @fromBackingInt(@as(u16, @intCast(d))), .pins_per = pins, .refs_per = @intFromBool(c.refs.len > 0), .names = c.names, .owners = c.owners, .model = c.model, .pins = c.pins, .first = c.first, .refs = c.refs });
        try stmts.append(arena, c.stmts);
        try aux.append(arena, c.aux);
        try aux_first.append(arena, c.aux_first);
    }
    tapes.fill(&x, batches.items);
    return .{
        .design = .{ .node_names = x.node_names.items, .node_owner = x.node_owner.items, .batches = batches.items, .models = x.models.items, .param = x.param, .value = x.value, .list_writes = x.list_writes.items, .list_values = x.list_values.items, .tapes = x.tapes.items, .ops = x.ops.items, .consts = x.consts.items },
        .stmts = stmts.items,
        .aux = aux.items,
        .aux_first = aux_first.items,
        .model_stmts = x.model_stmts.items,
        .diags = x.diags.items,
    };
}

// ---- private ----

/// Whether the product of the multipliers above instance statement
/// `stmt` goes into its device's multiplier: the old reader's set,
/// ngspice's (src/frontend/Netlist/reader_card.zig:182-187,
/// inpcom.c:4253-4271): not a voltage source, a vcvs, a ccvs, a line, a
/// mutual coupling or a `v=` behavioural source. A modelled device takes
/// it, a superset of the old set's `d q j z m` cards (README decision
/// 9). Which devices take it is the owner's question (handoff/README.md
/// section 7).
fn takesProduct(deck: *const Deck, stmt: u32) bool {
    const i = deck.stmts.items(.row)[stmt];
    const p = deck.instances.items(.prim)[i];
    assert(deck.stmts.items(.kind)[stmt] == .instance);
    assert(i < deck.instances.len);
    return switch (p) {
        .resistor, .capacitor, .inductor, .isource, .vccs, .cccs => true,
        .vsource, .vcvs, .ccvs, .tline, .mutual => false,
        .bsource => deck.settings(.bsource, i).i != null,
        .modelled => true, // a subcircuit's instance is no device, and never asks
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
