//! The global scope of a deck: its top-level `.param` definitions, late
//! bound. In: `.param` statements in the order the walk keeps them, and
//! value-slot bits to evaluate. Out: per name, its number, or the tape it
//! keeps because it reads a swept parameter, `temper` or a distribution;
//! and the number of any value over the scope. A name stands for its last
//! definition wherever it is read. A value is expanded onto one closed
//! tape: a constant global is a number, a kept one its tape, a `.func`
//! call its body with each formal replaced by its argument's rows, a
//! subcircuit's own parameter the row `slot`. The scope a condition reads
//! bars every name an `.if` arm defines.
//! Cites: docs/using/language.md "Parameters and functions" (the later
//! of two definitions wins; a function is expanded where it is called);
//! ngspice numparam through src/frontend/Netlist/reader_params.zig and
//! reader_subst.zig, which this replaces (each global folded once, the
//! 64-level cap).
//!
//! Contents:
//! - `pub const depth_max`, `pub const ops_max`, `pub const barred`
//! - `pub const State = enum(u8)`, `pub const Site = enum(u1)`
//! - `pub const Refusal = struct`, `pub const Value = struct`
//! - `pub const Scope = struct`: `init`, `define`, `settle`, `number`, `value`, `behavioural`
//! - `pub fn bitsOf(val: anytype) u32`

const std = @import("std");
const core = @import("core");
const rows = @import("../esp/rows.zig");
const expr = @import("../esp/expr.zig");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const Op = core.expr.Op;
const Deck = rows.Deck;

/// A global read through another, or a `.func` called inside a call,
/// nests at most this many levels (the old reader's cap); the next is
/// `too_deep`.
pub const depth_max = 64;

/// One value expands to at most this many tape rows (12 MB); past it the
/// value is `too_deep`.
pub const ops_max: u32 = 1 << 20;

/// In `Scope.def` and `Scope.func`: a name an `.if` arm defines, kept or
/// not. A condition that reads it is `conditional_name`. No value's bits
/// and no statement row are this number.
pub const barred: u32 = rows.none - 1;

/// Where a `.param` statement stands: outside every `.if` chain, or in
/// an arm of one.
pub const Site = enum(u1) { outside, arm };

/// What a name of the scope is so far: not yet read, being expanded,
/// settled as a number, or settled with a kept tape.
pub const State = enum(u8) { unseen, open, number, kept };

/// Why a value has no number: the code of the row to report, and its
/// `arg` (a name's id, 0 for none).
pub const Refusal = struct { code: core.diag.Code, arg: u32 = 0 };

/// A value once expanded. `number` is its value with every distribution
/// at its nominal: NaN when it reads a subcircuit's parameter, a swept
/// name or `temper`. `tape`, rows of `Scope.kept` over `Scope.out.consts`,
/// is not empty when it reads one of those or draws: a constant has none.
pub const Value = struct { number: f64, tape: core.expr.Span = .{} };

/// One scope. Every column has one entry per name of `Deck.names`, and
/// all memory is the arena's `init` was given.
pub const Scope = struct {
    arena: Allocator,
    deck: *const Deck,
    /// Per name: the `.func` statement that defines it, `rows.none` for
    /// none, `barred` for one an `.if` arm defines. The caller's column,
    /// read at every call.
    func: []const u32,
    /// Per name: the value bits of its last `.param` definition; 0 for
    /// a name no statement defines, `barred` for one an `.if` arm defines.
    def: []u32,
    /// Per name: its row among the swept parameters (`Plan.live.names`),
    /// `rows.none` for a name no sweep moves. Whoever reads the sweeps
    /// writes it before the first `settle`; a swept name is read as a
    /// `live` row, never as its number.
    live: []u32,
    state: []State,
    /// Per name: its number; for a kept name its value with every
    /// distribution at its nominal, NaN when it reads a swept name or
    /// `temper`. NaN until the name is settled.
    values: []f64,
    /// Per name: its kept tape, rows of `kept` over the constants of
    /// `out`; empty unless `state` is `kept`. Its leaves are `live` rows,
    /// `temper` and distribution calls: what it depends on.
    tape: []core.expr.Span,
    kept: std.ArrayList(Op) = .empty,
    /// The rows of the value being expanded, and the constant pool both
    /// `out` and `kept` index: the pool only grows.
    out: core.expr.Tape = .{},
    /// Why the last value had no number.
    refusal: Refusal = .{ .code = .undefined_name },

    /// A scope that defines nothing. `func` must have one entry per name
    /// and outlive the scope; it may still be written until the first
    /// `settle` or `number`.
    pub fn init(arena: Allocator, deck: *const Deck, func: []const u32) Allocator.Error!Scope {
        const names = deck.names.offs.items.len -| 1;
        assert(func.len == names);
        const s: Scope = .{ .arena = arena, .deck = deck, .func = func, .def = try arena.alloc(u32, names), .live = try arena.alloc(u32, names), .state = try arena.alloc(State, names), .values = try arena.alloc(f64, names), .tape = try arena.alloc(core.expr.Span, names) };
        @memset(s.def, 0);
        @memset(s.live, rows.none);
        @memset(s.state, State.unseen);
        @memset(s.values, std.math.nan(f64));
        @memset(s.tape, core.expr.Span{});
        assert(s.def.len == s.state.len);
        return s;
    }

    /// Makes `.param` statement `stmt` the definition of every name it
    /// sets, in place of an earlier one. From an `.if` arm (`site` is
    /// `.arm`) it bars each name instead, and a barred name stays barred:
    /// that is for the scope a condition reads. An `optimize(...)` value
    /// defines its name at the call's initial value. Asserts no name it
    /// sets is settled yet: every `define` comes before the first
    /// `settle` or `number`.
    pub fn define(s: *Scope, stmt: u32, site: Site) void {
        const defs = s.deck.row(.param, stmt).defs;
        assert(defs.len >= 1);
        for (0..defs.len) |i| {
            const d = s.deck.item(@TypeOf(defs), defs, @intCast(i));
            const slot = &s.def[@backingInt(d.key.n)];
            assert(s.state[@backingInt(d.key.n)] == .unseen);
            if (site == .arm) slot.* = barred else if (slot.* != barred) slot.* = bitsOf(d.val);
        }
    }

    /// Settles every name whose last definition is in `.param` statement
    /// `stmt`: each once, as a number or with its kept tape. False at the
    /// first name that has no value: `refusal` says why, and the name
    /// stays unsettled. Fails only with `OutOfMemory`.
    pub fn settle(s: *Scope, stmt: u32) Allocator.Error!bool {
        const defs = s.deck.row(.param, stmt).defs;
        assert(defs.len >= 1);
        for (0..defs.len) |i| {
            const d = s.deck.item(@TypeOf(defs), defs, @intCast(i));
            const n = @backingInt(d.key.n);
            if (s.def[n] != bitsOf(d.val)) continue;
            _ = try s.number(@bitCast(expr.Val{ .tag = .name, .ix = @intCast(n) }));
            if (s.state[n] == .unseen) return false;
        }
        return true;
    }

    /// The number of the value-slot bits `bits` over this scope, every
    /// distribution at its nominal. Null when it has none, and `refusal`
    /// says why: a name nothing defines or a barred one, a parameter
    /// defined through itself, a function nothing defines or called with
    /// the wrong count, an expansion past `depth_max` or `ops_max`, a
    /// read of the circuit, or `not_a_number` (NaN: also every value that
    /// reads a swept name or `temper`). Fails only with `OutOfMemory`.
    pub fn number(s: *Scope, bits: u32) Allocator.Error!?f64 {
        assert(bits != 0);
        const v = try s.value(bits, &.{}) orelse return null;
        if (std.math.isNan(v.number)) s.refusal = .{ .code = .not_a_number };
        assert(v.tape.len == 0 or v.tape.start < s.kept.items.len);
        return if (std.math.isNan(v.number)) null else v.number;
    }

    /// The value-slot bits `bits` expanded over this scope and one
    /// subcircuit's own parameters: `slots[name]` is the slot of each, a
    /// name with `rows.none` or past the column is none of them, and an
    /// empty column means no subcircuit. A name is its slot first, then
    /// the scope's ("own, then global"); a `.func` body sees no slot.
    /// Null when the value has none, and `refusal` says why, as for
    /// `number` but for NaN, which is a `Value`. Fails only with
    /// `OutOfMemory`.
    pub fn value(s: *Scope, bits: u32, slots: []const u32) Allocator.Error!?Value {
        const mark = s.out.ops.items.len;
        defer s.out.ops.shrinkRetainingCapacity(mark);
        assert(bits != 0);
        assert(slots.len == 0 or slots.len == s.def.len);
        return s.settled(@bitCast(bits), .{ .slots = slots }, 0, mark) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Refused => return null,
        };
    }

    /// The rows of value `bits` under parameter slots `slots`, expanded and
    /// kept in `s.kept` whatever they read (no nominal); null when refused,
    /// and `refusal` says why, as for `value`. A behavioural source's
    /// value: its circuit reads stay rows (tapes.zig splits them from the
    /// rest). Fails only with `OutOfMemory`.
    pub fn behavioural(s: *Scope, bits: u32, slots: []const u32) Allocator.Error!?core.expr.Span {
        const mark = s.out.ops.items.len;
        defer s.out.ops.shrinkRetainingCapacity(mark);
        assert(bits != 0);
        assert(slots.len == 0 or slots.len == s.def.len);
        s.put(@bitCast(bits), .{ .slots = slots }, 0) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Refused => return null,
        };
        const ops = s.out.ops.items[mark..];
        assert(ops.len >= 1);
        const span: core.expr.Span = .{ .start = @intCast(s.kept.items.len), .len = @intCast(ops.len) };
        try s.kept.appendSlice(s.arena, ops);
        return span;
    }

    // ---- private ----

    /// Expands `val` under `names` from row `mark` of the output on and
    /// settles the rows: the nominal value, and the rows kept when they
    /// read a subcircuit's parameter, a swept name, `temper` or a
    /// distribution. The caller cuts the output back to `mark`.
    fn settled(s: *Scope, val: expr.Val, names: Names, depth: u32, mark: usize) Error!Value {
        assert(mark == s.out.ops.items.len);
        try s.put(val, names, depth);
        assert(s.out.ops.items.len > mark);
        var v: Value = .{ .number = try s.nominal(mark) };
        const ops = s.out.ops.items[mark..];
        const reads = core.expr.reads(ops);
        if (reads.frame or reads.live or reads.temper or reads.draws) {
            v.tape = .{ .start = @intCast(s.kept.items.len), .len = @intCast(ops.len) };
            try s.kept.appendSlice(s.arena, ops);
        }
        return v;
    }

    /// Appends the expansion of value `val`, read `depth` levels below
    /// the value being evaluated.
    fn put(s: *Scope, val: expr.Val, names: Names, depth: u32) Error!void {
        assert(depth <= depth_max);
        if (depth == depth_max) return s.fail(.too_deep, 0);
        switch (val.tag) {
            .num => try s.out.num(s.arena, s.deck.nums.items(.value)[val.ix]),
            .name => try s.expand(&.{.{ .code = .param, .a = val.ix }}, names, depth),
            .expr => try s.expand(s.deck.tape.slice(s.deck.exprs.items[val.ix]), names, depth),
            .none, .call => unreachable, // a value slot holds a number, a name or an expression
        }
    }

    /// Appends the expansion of `ops`, rows of the deck's tape: a
    /// constant moves to this scope's pool; a name is its argument when
    /// it is a formal of the function being expanded, else the row `slot`
    /// when it is one of the subcircuit's own parameters, else the global
    /// (`read`); a `.func` call is `call`; any other row is copied.
    fn expand(s: *Scope, ops: []const Op, names: Names, depth: u32) Error!void {
        assert(ops.len >= 1);
        assert(names.formals.len == names.args.len);
        // Bound: one pass per row of the expression.
        for (ops) |op| {
            if (s.out.ops.items.len > ops_max) return s.fail(.too_deep, 0);
            switch (op.code) {
                .num => try s.out.num(s.arena, s.deck.tape.consts.items[op.a]),
                .param => if (std.mem.findScalar(u32, names.formals, op.a)) |k|
                    try s.out.ops.appendSlice(s.arena, names.args[k])
                else if (op.a < names.slots.len and names.slots[op.a] != rows.none)
                    try s.out.append(s.arena, .{ .code = .slot, .a = names.slots[op.a] })
                else
                    try s.read(op.a, depth),
                .ucall => try s.call(op, depth),
                else => try s.out.append(s.arena, op), // else: an operator, a function or a leaf that is no name
            }
        }
        assert(s.out.ops.items.len > 0);
    }

    /// Appends global `n`, settling it first when this is its first read:
    /// a `live` row when it is swept, else its number or its kept tape.
    fn read(s: *Scope, n: u32, depth: u32) Error!void {
        assert(n < s.def.len);
        if (s.state[n] == .unseen) try s.fold(n, depth);
        if (s.live[n] != rows.none) return s.out.append(s.arena, .{ .code = .live, .a = s.live[n] });
        switch (s.state[n]) {
            .number => try s.out.num(s.arena, s.values[n]),
            .kept => try s.out.ops.appendSlice(s.arena, s.kept.items[s.tape[n].start..][0..s.tape[n].len]),
            .open => return s.fail(.cyclic_parameter, n),
            .unseen => unreachable, // `fold` settled it or failed
        }
    }

    /// Settles global `n`: expands its definition, which sees no formal
    /// and no slot, takes its nominal value, and keeps its rows when they
    /// read a swept name, `temper` or a distribution. Leaves the output
    /// as it found it.
    fn fold(s: *Scope, n: u32, depth: u32) Error!void {
        assert(s.state[n] == .unseen);
        if (s.def[n] == 0) return s.fail(.undefined_name, n);
        if (s.def[n] == barred) return s.fail(.conditional_name, n);
        const mark = s.out.ops.items.len;
        s.state[n] = .open;
        errdefer s.state[n] = .unseen;
        const v = try s.settled(@bitCast(s.def[n]), .{}, depth + 1, mark);
        s.values[n] = v.number;
        s.tape[n] = v.tape;
        s.state[n] = if (v.tape.len > 0) .kept else .number;
        s.out.ops.shrinkRetainingCapacity(mark);
    }

    /// Splices the `.func` a `ucall` row names: lifts its arguments, the
    /// last `op.b` subtrees of the output, and appends the body with each
    /// formal bound to one. A body reads its own formals and the scope.
    fn call(s: *Scope, op: Op, depth: u32) Error!void {
        assert(op.code == .ucall);
        if (s.func[op.a] == rows.none) return s.fail(.unknown_function, op.a);
        if (s.func[op.a] == barred) return s.fail(.conditional_name, op.a);
        const def = s.deck.row(.func, s.func[op.a]).def;
        if (def.formals_len != op.b) return s.fail(.arity, op.a);
        const args = try s.arena.alloc([]const Op, op.b);
        var end = s.out.ops.items.len;
        var k = args.len;
        // Bound: one pass per argument, the last one first.
        while (k > 0) {
            k -= 1;
            const start = core.expr.subtreeStart(s.out.ops.items[0..end], end - 1);
            args[k] = try s.arena.dupe(Op, s.out.ops.items[start..end]);
            end = start;
        }
        s.out.ops.shrinkRetainingCapacity(end);
        try s.put(@bitCast(def.body), .{ .formals = s.deck.words.items[def.formals_start..][0..def.formals_len], .args = args }, depth + 1);
    }

    /// The value of the output rows from `mark` on: every distribution at
    /// its nominal, a swept name and `temper` NaN. Refused when the rows
    /// read the circuit.
    fn nominal(s: *Scope, mark: usize) Error!f64 {
        const ops = s.out.ops.items[mark..];
        assert(ops.len >= 1);
        if (core.expr.reads(ops).circuit) return s.fail(.reads_circuit, 0);
        const stack = try s.arena.alloc(f64, core.expr.depth(ops).?);
        return core.expr.eval(.ieee, ops, s.out.consts.items, core.expr.Nominal{}, stack);
    }

    /// Records why the value has no number.
    fn fail(s: *Scope, code: core.diag.Code, arg: u32) Error {
        assert(core.diag.info(code).severity == .err);
        assert(code != .not_a_number);
        s.refusal = .{ .code = code, .arg = arg };
        return error.Refused;
    }
};

/// `Refused`: the value has no number, and `Scope.refusal` says why.
const Error = error{ OutOfMemory, Refused };

/// What an expansion binds before the scope: the formals of the function
/// being expanded with their arguments' rows, and one subcircuit's own
/// parameters by slot (`Scope.value`).
const Names = struct {
    formals: []const u32 = &.{},
    args: []const []const Op = &.{},
    slots: []const u32 = &.{},
};

/// The value bits a `.param` definition's value holds: the expression's,
/// or an `optimize(...)` call's initial value.
pub fn bitsOf(val: anytype) u32 {
    const bits: u32 = switch (val) {
        .a => |c| c.optimize.init.v,
        .b => |e| e.v,
    };
    assert(bits != 0);
    assert(bits != barred);
    return bits;
}
