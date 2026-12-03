//! Behavioural tapes: a behavioural source whose value is an expression
//! or a `table` form, compiled once per statement and written once per
//! expanded instance into `core.Design.tapes`. In: the statement's typed
//! settings and the template compiler's scope; per instance, its row of
//! the batch and its control nets' nodes. Out: per statement a `Behave`
//! (its device row, its skeleton, its holes, its control pins); per
//! instance a `core.design.Tape` row with its ops and constants, which
//! `device.build` lowers. The value is expanded whatever it reads, then
//! split: a hole is a maximal subtree that reads neither the circuit nor
//! `temper` and is no lone constant; it becomes a plan value
//! (`sources.aux_base + h`) that `numbers.zig` evaluates per instance, a
//! distribution at its nominal, and a constant of the instance's tape.
//! Each distinct net a `v()` reads is a control pin after the two shown
//! ones; an `i()` keeps its name for `refs.zig`.
//! Cites: docs/using/language.md "Behavioural sources" (the reads, the
//! `table` form, `m=` on a current output), "Subcircuits", "Names";
//! handoff/spec/E6b2-tapes.md sections 2.4 and 10; the old pass this
//! replaces: src/frontend/Netlist/reader_behavioural.zig:107-122 (a
//! `table` with one point is its value) and :166 (`m=`).
//!
//! Contents:
//! - `pub const Behave = struct`
//! - `pub fn compile(c: *template.Compiler, devices: anytype, stmt: u32, s: prims.Bsource) Allocator.Error!?Behave`
//! - `pub fn emit(x: *expand.Expander, m: u32, k: u32, b: Behave, controls: []const NodeId) Allocator.Error!void`
//! - `pub fn fill(x: *expand.Expander, batches: []const core.design.Batch) void`

const std = @import("std");
const core = @import("core");
const rows = @import("../esp/rows.zig");
const prims = @import("../esp/schema_devices.zig");
const template = @import("template.zig");
const expand = @import("expand.zig");
const sources = @import("sources.zig");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const Op = core.expr.Op;
const Span = core.expr.Span;
const NodeId = core.design.NodeId;

/// What a behavioural statement compiles to, once per statement.
pub const Behave = struct {
    /// The skeleton's rows in `Scope.kept`: hole h is a `param h` row, a
    /// `v` row's nets are control indices, an `i` row keeps its name.
    skeleton: Span,
    /// Holes: aux keys `sources.aux_base + 0 .. n_holes`.
    n_holes: u16,
    /// Distinct `v` nets, appended after the two shown pins.
    n_controls: u16,
    /// Row of `filters.filter_models`: 4 + 2·ddt + current.
    row: u8,
};

comptime {
    assert(@sizeOf(Behave) == 16);
}

/// The device row, the skeleton, the holes and the control pins of `s`'s
/// expression, statement `stmt`; null when refused, with its row
/// reported. Runs before the settings' keys resolve, after the shown
/// pins are appended: appends a hole's key per hole, a control's pin per
/// control and the `Behave` row. Refused: `m=` on a `v=` output
/// (`unknown_parameter`); a value the scope refuses; `hertz`, or a
/// distribution that reads the circuit (`not_expressible`); a dotted net
/// the template has not met (`unknown_node`); more than `maxInt(u16)`
/// holes or `maxInt(u16) − 2` controls (`out_of_range`); a device table
/// without the row (`unknown_master`).
pub fn compile(c: *template.Compiler, devices: anytype, stmt: u32, s: prims.Bsource) Allocator.Error!?Behave {
    const deck = c.deck;
    const scope = &c.declared.scope;
    assert(s.v == null or s.i == null);
    assert(deck.stmts.items(.kind)[stmt] == .instance);
    if (s.v != null) for (0..s.rest.len) |k| {
        const key = deck.item(@TypeOf(s.rest), s.rest, @intCast(k)).key.n;
        if (std.mem.eql(u8, deck.names.str(key), "m")) return refuse(c, .unknown_parameter, stmt, @backingInt(key));
    };
    const span = try valueOf(c, stmt, s.v orelse s.i.?) orelse return null;
    const ends = try holes(c, stmt, scope.kept.items[span.start..][0..span.len]) orelse return null;
    var skeleton: std.ArrayList(Op) = .empty;
    var nets: std.ArrayList(u32) = .empty;
    var n_holes: u32 = 0;
    var ddt = false;
    var r: u32 = 0;
    // Bound: each pass emits one row and moves past it, or past one hole.
    while (r < span.len) {
        if (ends[r] != rows.none) {
            try skeleton.append(c.arena, .{ .code = .param, .a = n_holes });
            try c.out.keys.append(c.arena, .{ .key = sources.aux_base + n_holes, .number = std.math.nan(f64), .tape = .{ .start = span.start + r, .len = ends[r] + 1 - r } });
            n_holes += 1;
            r = ends[r] + 1;
            continue;
        }
        var op = scope.kept.items[span.start + r];
        ddt = ddt or op.code == .ddt;
        if (op.code == .v) op.a = try control(c, stmt, op.a, &nets) orelse return null;
        if (op.code == .v and op.b != core.expr.none) op.b = try control(c, stmt, op.b, &nets) orelse return null;
        try skeleton.append(c.arena, op);
        r += 1;
    }
    if (n_holes > std.math.maxInt(u16)) return refuse(c, .out_of_range, stmt, 0);
    const row: u8 = 4 + 2 * @as(u8, @intFromBool(ddt)) + @intFromBool(s.i != null);
    if (c.forms[row] == rows.none) return refuse(c, .unknown_master, stmt, 0);
    assert(devices[c.forms[row]].pins_shown == 2);
    for (nets.items) |ref| try c.out.pins.append(c.arena, @bitCast(ref));
    const b: Behave = .{ .skeleton = .{ .start = @intCast(scope.kept.items.len), .len = @intCast(skeleton.items.len) }, .n_holes = @intCast(n_holes), .n_controls = @intCast(nets.items.len), .row = row };
    try scope.kept.appendSlice(c.arena, skeleton.items);
    try c.out.behave.append(c.arena, b);
    return b;
}

/// One instance's tape into the expansion: row `k` of device row `m`'s
/// batch (`fill` makes it the design's batch), its rows from `b`'s
/// skeleton with hole h the constant `first + h` (NaN until `fill`), each
/// other constant copied, each `v` net control `controls[index]`'s node,
/// and an `i` row's name kept (`refs.zig` resolves it).
pub fn emit(x: *expand.Expander, m: u32, k: u32, b: Behave, controls: []const NodeId) Allocator.Error!void {
    const scope = &x.declared.scope;
    const first: u32 = @intCast(x.consts.items.len);
    assert(controls.len == b.n_controls);
    assert(b.skeleton.len >= 1);
    try x.tapes.append(x.arena, .{ .batch = m, .instance = k, .param = .none, .ops = .{ .start = @intCast(x.ops.items.len), .len = b.skeleton.len } });
    try x.consts.appendNTimes(x.arena, std.math.nan(f64), b.n_holes);
    for (scope.kept.items[b.skeleton.start..][0..b.skeleton.len]) |op| {
        var row = op;
        switch (op.code) {
            .param => row = .{ .code = .num, .a = first + op.a },
            .num => {
                row.a = @intCast(x.consts.items.len);
                try x.consts.append(x.arena, scope.out.consts.items[op.a]);
            },
            .v => {
                row.a = @backingInt(controls[op.a]);
                if (op.b != core.expr.none) row.b = @backingInt(controls[op.b]);
            },
            else => {}, // else: an `i` keeps its name, any other row is copied
        }
        try x.ops.append(x.arena, row);
    }
    assert(x.consts.items.len >= first + b.n_holes);
}

/// The hole constants of every tape from its instance's plan values,
/// once `numbers.values` has them: an instance's holes are its plan
/// values, and its first hole is its tape's lowest constant (`emit`).
/// Then each tape's batch becomes its row of `batches`, the design's,
/// and the tapes are put in batch order, each batch's in instance order.
pub fn fill(x: *expand.Expander, batches: []const core.design.Batch) void {
    assert(x.ops.items.len >= x.tapes.items.len);
    for (x.tapes.items) |*t| {
        const c = x.cols[t.batch];
        const aux = c.aux[c.aux_first[t.instance]..c.aux_first[t.instance + 1]];
        var first: u32 = core.expr.none;
        for (x.ops.items[t.ops.start..][0..t.ops.len]) |op| {
            if (op.code == .num) first = @min(first, op.a);
        }
        if (aux.len > 0) @memcpy(x.consts.items[first..][0..aux.len], aux);
        t.batch = for (batches, 0..) |batch, b| {
            if (@backingInt(batch.device) == t.batch) break @intCast(b);
        } else unreachable; // every tape's device has a batch
    }
    std.mem.sort(core.design.Tape, x.tapes.items, {}, before);
    assert(x.tapes.items.len == 0 or x.tapes.items[0].batch < batches.len);
}

// ---- private ----

/// Appends problem `code` at statement `stmt` and refuses the statement.
fn refuse(c: *template.Compiler, code: core.diag.Code, stmt: u32, arg: u32) Allocator.Error!?Behave {
    assert(core.diag.info(code).severity == .err);
    assert(stmt < c.deck.stmts.len);
    try c.report(code, stmt, arg);
    return null;
}

/// The rows of a behavioural value in `Scope.kept`: an expression's; a
/// `table` form's x, the corner width 0.1, then each point's x and y and
/// `table` with its argument count, or one point's y alone (the legacy
/// reader's). Null when the scope refuses one, reported.
fn valueOf(c: *template.Compiler, stmt: u32, out: prims.Behavioural) Allocator.Error!?Span {
    const scope = &c.declared.scope;
    const table = switch (out) {
        .b => |e| return rowsOf(c, stmt, e.v),
        .a => |form| form.table, // `filters.filterOf` took every other form
    };
    const n = table.points.len;
    assert(n >= 1);
    if (n == 1) return rowsOf(c, stmt, c.deck.item(@TypeOf(table.points), table.points, 0).b.v);
    var list: std.ArrayList(Op) = .empty;
    try scope.out.consts.append(c.arena, 0.1);
    const width: Op = .{ .code = .num, .a = @intCast(scope.out.consts.items.len - 1) };
    const x = try rowsOf(c, stmt, table.x.v) orelse return null;
    try list.appendSlice(c.arena, scope.kept.items[x.start..][0..x.len]);
    try list.append(c.arena, width);
    // Bound: one pass per point, two values each.
    for (0..n) |k| {
        const pt = c.deck.item(@TypeOf(table.points), table.points, @intCast(k));
        for ([2]u32{ pt.a.v, pt.b.v }) |bits| {
            const v = try rowsOf(c, stmt, bits) orelse return null;
            try list.appendSlice(c.arena, scope.kept.items[v.start..][0..v.len]);
        }
    }
    try list.append(c.arena, .{ .code = .table, .b = @intCast(2 + 2 * n) });
    const span: Span = .{ .start = @intCast(scope.kept.items.len), .len = @intCast(list.items.len) };
    try scope.kept.appendSlice(c.arena, list.items);
    return span;
}

/// Value bits `bits` of statement `stmt` expanded and kept
/// (`globals.Scope.behavioural`); null when refused, reported.
fn rowsOf(c: *template.Compiler, stmt: u32, bits: u32) Allocator.Error!?Span {
    const scope = &c.declared.scope;
    assert(bits != 0);
    const span = try scope.behavioural(bits, c.own) orelse {
        try c.report(scope.refusal.code, stmt, scope.refusal.arg);
        return null;
    };
    assert(span.len >= 1);
    return span;
}

/// Per row of `ops`, a whole expanded value: the last row of the hole
/// that starts there, `rows.none` where none does. A row is pure when it
/// reads neither the circuit nor `temper` and its arguments are pure; a
/// hole is a pure argument of a row that is not, or the whole value when
/// it is pure, and never a lone `num`. One pass with a stack of the open
/// arguments' first rows. Null, reported, for `hertz` and for a
/// distribution that is not pure (`not_expressible`).
fn holes(c: *template.Compiler, stmt: u32, ops: []const Op) Allocator.Error!?[]u32 {
    const ends = try c.arena.alloc(u32, ops.len);
    const starts = try c.arena.alloc(u32, ops.len);
    const pure = try c.arena.alloc(bool, ops.len);
    @memset(ends, rows.none);
    var depth: usize = 0;
    // Bound: one pass per row; the stack is as deep as the rows.
    for (ops, 0..) |op, r| {
        const n = core.expr.pops(op);
        assert(n <= depth);
        const args = depth - n;
        var all = op.code != .temper and !core.expr.reads(&.{op}).circuit;
        for (pure[args..depth]) |p| all = all and p;
        if (op.code == .hertz or (core.expr.facts.get(op.code).draws and !all)) {
            try c.report(.not_expressible, stmt, 0);
            return null;
        }
        if (!all) for (args..depth) |a| {
            const end: u32 = if (a + 1 < depth) starts[a + 1] - 1 else @intCast(r - 1);
            if (pure[a] and !(end == starts[a] and ops[end].code == .num)) ends[starts[a]] = end;
        };
        starts[args] = if (n > 0) starts[args] else @intCast(r);
        pure[args] = all;
        depth = args + 1;
    }
    assert(depth == 1);
    if (pure[0] and !(ops.len == 1 and ops[0].code == .num)) ends[0] = @intCast(ops.len - 1);
    return ends;
}

/// The control index of net name `n` in an instance of statement
/// `stmt`: its place in `nets`, the distinct nets' `NetRef` bits, the
/// net added when new. A dotted name the template has not met, and no
/// `.global` net, is `unknown_node`; null, reported.
fn control(c: *template.Compiler, stmt: u32, n: u32, nets: *std.ArrayList(u32)) Allocator.Error!?u32 {
    assert(n < c.net.len);
    const dotted = std.mem.findScalar(u8, c.deck.names.str(@fromBackingInt(n)), '.') != null;
    if (dotted and c.net[n] == rows.none and !c.declared.global[n]) {
        try c.report(.unknown_node, stmt, n);
        return null;
    }
    const ref: u32 = @bitCast(try c.netOf(n));
    if (std.mem.findScalar(u32, nets.items, ref)) |k| return @intCast(k);
    if (nets.items.len == std.math.maxInt(u16) - 2) {
        try c.report(.out_of_range, stmt, 0);
        return null;
    }
    try nets.append(c.arena, ref);
    assert(nets.items.len <= std.math.maxInt(u16) - 2);
    return @intCast(nets.items.len - 1);
}

/// Tape order: by batch, then by instance.
fn before(_: void, a: core.design.Tape, b: core.design.Tape) bool {
    assert(a.param == .none and b.param == .none);
    return a.batch < b.batch or (a.batch == b.batch and a.instance < b.instance);
}
