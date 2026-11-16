//! The lane form of the `core.expr` evaluator: one tape, W values in every
//! stack slot. In: a tape, its constants, a lane environment (or columns of
//! leaf values, one per row) and a lane stack the caller owns. Out: W
//! values per call, or one result per row. Lanes never mix, so the `W == 1`
//! form is the scalar oracle and every lane of a wider form gives the bits
//! `expr.eval` gives for that lane's inputs (any NaN for a NaN). The exact
//! IEEE codes run as vector instructions; the library functions (powers,
//! exponentials, logarithms, trigonometric and hyperbolic functions, `nint`)
//! call `expr.applyScalar` lane by lane, because no vector form of them is
//! bit-equal to the scalar one. Std only, no allocation.
//! Cites: expr.zig (the scalar evaluator this one must equal).
//!
//! Contents:
//! - `pub const default_width: comptime_int`
//! - `pub fn Lanes(comptime W: comptime_int) type`
//! - `pub const Columns = struct`
//! - `pub fn Nominal(comptime W: comptime_int) type`: `leaf`, `draw`
//! - `pub fn ColumnEnv(comptime W: comptime_int) type`: `leaf`, `draw`
//! - `pub fn evalLanes(comptime W: comptime_int, comptime mode: expr.Mode, ops: []const Op, consts: []const f64, env: anytype, stack: []Lanes(W)) Lanes(W)`
//! - `pub fn evalRows(comptime W: comptime_int, comptime mode: expr.Mode, ops: []const Op, consts: []const f64, columns: Columns, stack: []Lanes(W), out: []f64) void`

const std = @import("std");
const assert = std.debug.assert;
const expr = @import("expr.zig");
const Op = expr.Op;
const Code = expr.Code;

/// The lane count `evalRows` callers should use: the fastest measured on
/// an arithmetic tape (expr_bench.zig: 1,000,000 rows, AVX2, 2026-11-15).
pub const default_width = 32;

/// The leaf values of N rows as columns: one array per leaf, no row
/// struct. Every per-row column has at least N entries.
pub const Columns = struct {
    /// `slots[k][row]` is `slot` k of row `row`.
    slots: []const []const f64 = &.{},
    /// `live[k][row]` is `live` k of row `row`.
    live: []const []const f64 = &.{},
    /// `globals[k]` is `global` k, the same in every row.
    globals: []const f64 = &.{},
    /// `temper[row]`, °C; empty when the rows have no temperature (NaN).
    temper: []const f64 = &.{},
};

/// The lane count of the tail blocks of `evalRows`: one 256-bit register.
const tail_width = 4;

/// W values of one stack slot, one per lane.
pub fn Lanes(comptime W: comptime_int) type {
    return @Vector(W, f64);
}

/// The lane environment of a tape that reads nothing: every leaf is NaN
/// and a distribution call is its nominal, the first argument.
pub fn Nominal(comptime W: comptime_int) type {
    return struct {
        /// NaN in every lane.
        pub fn leaf(_: @This(), op: Op, index: usize) Lanes(W) {
            assert(expr.facts.get(op.code).shape == .leaf);
            assert(op.code != .num);
            _ = index;
            return @splat(std.math.nan(f64));
        }

        /// The nominal values, `args[0]`.
        pub fn draw(_: @This(), index: usize, code: Code, args: []const Lanes(W)) Lanes(W) {
            assert(expr.facts.get(code).draws);
            assert(args.len >= 2);
            _ = index;
            return args[0];
        }
    };
}

/// The lane environment over `Columns`: lane l reads row `row + l`. A
/// `slot`, a `live` and `temper` come from their columns, a `global` is
/// the same in every lane, any other leaf is NaN, and a distribution call
/// is its nominal.
pub fn ColumnEnv(comptime W: comptime_int) type {
    return struct {
        columns: Columns,
        /// The row lane 0 reads.
        row: usize,

        /// The W values of leaf `op`, rows `row .. row + W`. Asserts the
        /// column `op` names exists and holds those rows.
        pub fn leaf(env: @This(), op: Op, index: usize) Lanes(W) {
            assert(expr.facts.get(op.code).shape == .leaf);
            assert(op.code != .num);
            _ = index;
            const c = env.columns;
            return switch (op.code) {
                .slot => c.slots[op.a][env.row..][0..W].*,
                .live => c.live[op.a][env.row..][0..W].*,
                .global => @splat(c.globals[op.a]),
                .temper => if (c.temper.len == 0) @splat(std.math.nan(f64)) else c.temper[env.row..][0..W].*,
                else => @splat(std.math.nan(f64)),
            };
        }

        /// The nominal values, `args[0]`.
        pub fn draw(_: @This(), index: usize, code: Code, args: []const Lanes(W)) Lanes(W) {
            assert(expr.facts.get(code).draws);
            assert(args.len >= 2);
            _ = index;
            return args[0];
        }
    };
}

/// The values of `ops` over `consts` for W lanes at once. `env` answers
/// what the tape cannot, W values at a time: `env.leaf(op, index) Lanes(W)`
/// for every leaf but `num`, and `env.draw(index, code, args) Lanes(W)`
/// for every distribution call over `args: []const Lanes(W)`; both must
/// depend on nothing but their arguments and the lane, since they are
/// called once per op whatever the lanes hold. `stack` is scratch the
/// caller owns; it needs `expr.depth(ops)` entries. Lane l of the result
/// is what `expr.eval` gives with lane l's leaves and draws: the same
/// bits, or NaN where that is NaN. A malformed tape, a constant row past
/// `consts` and a `stack` too short give NaN in every lane. O(ops), no
/// recursion, no allocation, no branch on a lane's value.
pub fn evalLanes(comptime W: comptime_int, comptime mode: expr.Mode, ops: []const Op, consts: []const f64, env: anytype, stack: []Lanes(W)) Lanes(W) {
    const V = Lanes(W);
    const nan: V = @splat(std.math.nan(f64));
    assert(W >= 1);
    assert(ops.len <= expr.none);
    var top: usize = 0;
    for (ops, 0..) |op, index| {
        const n: usize = expr.pops(op);
        if (n > top) return nan;
        const args = stack[top - n .. top];
        top -= n;
        if (top == stack.len) return nan;
        const fact = expr.facts.get(op.code);
        var value: V = undefined;
        if (fact.shape == .leaf) {
            if (op.code == .num) {
                if (op.a >= consts.len) return nan;
                value = @splat(consts[op.a]);
            } else value = env.leaf(op, index);
        } else if (fact.draws) {
            value = env.draw(index, op.code, args);
        } else value = apply(W, op.code, args);
        if (mode == .strict and n != 0) value = @select(f64, anyNan(W, args), nan, value);
        stack[top] = value;
        top += 1;
    }
    assert(top <= stack.len);
    return if (top == 1) stack[0] else nan;
}

/// One result per row: `out[r]` is the value of `ops` with row r's leaves
/// from `columns` (see `ColumnEnv`), for every r below `out.len`. Blocks
/// of W rows run `evalLanes(W, ...)`; the rows left over run four lanes
/// wide while four remain (when W is wider than four), then
/// `evalLanes(1, ...)`, the scalar oracle. `stack` needs `expr.depth(ops)`
/// entries. Nothing is allocated. Asserts every per-row column the tape
/// reads holds `out.len` rows.
pub fn evalRows(comptime W: comptime_int, comptime mode: expr.Mode, ops: []const Op, consts: []const f64, columns: Columns, stack: []Lanes(W), out: []f64) void {
    assert(W >= 1);
    assert(columns.temper.len == 0 or columns.temper.len >= out.len);
    for (columns.slots) |column| assert(column.len >= out.len);
    for (columns.live) |column| assert(column.len >= out.len);
    var row: usize = 0;
    // Each pass writes W rows: at most out.len / W passes.
    while (row + W <= out.len) : (row += W) {
        const env: ColumnEnv(W) = .{ .columns = columns, .row = row };
        out[row..][0..W].* = evalLanes(W, mode, ops, consts, env, stack);
    }
    // The tail, fewer than W rows, on the same memory: four lanes wide,
    // then one. A narrower lane needs no more entries and no more alignment.
    if (W > tail_width) {
        const mid: []Lanes(tail_width) = @as([*]Lanes(tail_width), @ptrCast(stack.ptr))[0..stack.len];
        while (row + tail_width <= out.len) : (row += tail_width) {
            const env: ColumnEnv(tail_width) = .{ .columns = columns, .row = row };
            out[row..][0..tail_width].* = evalLanes(tail_width, mode, ops, consts, env, mid);
        }
    }
    const narrow: []Lanes(1) = @as([*]Lanes(1), @ptrCast(stack.ptr))[0..stack.len];
    while (row < out.len) : (row += 1) {
        const env: ColumnEnv(1) = .{ .columns = columns, .row = row };
        out[row] = evalLanes(1, mode, ops, consts, env, narrow)[0];
    }
    assert(row == out.len);
}

// ---- private ----

/// Per lane, whether any of `args` is NaN there.
fn anyNan(comptime W: comptime_int, args: []const Lanes(W)) @Vector(W, bool) {
    assert(args.len <= 3 or W >= 1);
    var found: @Vector(W, bool) = @splat(false);
    for (args) |x| found = found | (x != x);
    assert(args.len != 0 or !@reduce(.Or, found));
    return found;
}

/// 1 where `b` holds, else 0.
fn bool01(comptime W: comptime_int, b: @Vector(W, bool)) Lanes(W) {
    const one: Lanes(W) = @splat(1);
    const zero: Lanes(W) = @splat(0);
    const x = @select(f64, b, one, zero);
    assert(@reduce(.And, (x == one) == b));
    assert(@reduce(.And, (x == zero) != b));
    return x;
}

/// The operator or function `code` over `args`, lane by lane, in IEEE
/// arithmetic: what `expr.applyScalar` gives for each lane. The codes whose
/// result IEEE 754 fixes run as vector operations; the rest call the
/// scalar kernel once per lane. Asserts `args` has the code's operand count.
fn apply(comptime W: comptime_int, code: Code, args: []const Lanes(W)) Lanes(W) {
    const V = Lanes(W);
    const fact = expr.facts.get(code);
    assert(fact.shape != .leaf and !fact.draws);
    assert(fact.shape == .variadic or args.len == @backingInt(fact.shape));
    const nan: V = @splat(std.math.nan(f64));
    const zero: V = @splat(0);
    const one: V = @splat(1);
    if (fact.shape == .variadic) return nan;
    const x = args[0];
    const y = if (args.len > 1) args[1] else zero;
    return switch (code) {
        .neg => -x,
        .not => bool01(W, x == zero),
        .add => x + y,
        .sub => x - y,
        .mul => x * y,
        .div => x / y,
        .mod => x - y * @trunc(x / y),
        .idiv => @trunc(@abs(x / y)),
        .lt => bool01(W, x < y),
        .le => bool01(W, x <= y),
        .gt => bool01(W, x > y),
        .ge => bool01(W, x >= y),
        .eq => bool01(W, x == y),
        .ne => bool01(W, x != y),
        .land => bool01(W, (x != zero) & (y != zero)),
        .lor => bool01(W, (x != zero) | (y != zero)),
        .select => @select(f64, x != zero, y, args[2]),
        .sqrt => @sqrt(x),
        .abs => @abs(x),
        .floor => @floor(x),
        .ceil => @ceil(x),
        .sgn => std.math.sign(x),
        .sqr => x * x,
        .int => @trunc(x),
        .min => @select(f64, (x != x) | (y != y), nan, @min(x, y)),
        .max => @select(f64, (x != x) | (y != y), nan, @max(x, y)),
        .u => @select(f64, x > zero, one, @select(f64, x == zero, @as(V, @splat(0.5)), zero)),
        .uramp => @select(f64, x > zero, x, zero),
        .u2 => @select(f64, x >= one, one, @select(f64, x > zero, x, zero)),
        .eq0 => bool01(W, x == zero),
        .ne0 => bool01(W, x != zero),
        .gt0 => bool01(W, x > zero),
        .lt0 => bool01(W, x < zero),
        .ge0 => bool01(W, x >= zero),
        .le0 => bool01(W, x <= zero),
        .pow_real, .pow_abs, .pow_sgn => perLane(W, code, args),
        .exp, .ln, .log10, .sin, .cos, .tan, .atan, .tanh, .sinh, .cosh => perLane(W, code, args),
        .asin, .acos, .asinh, .acosh, .atanh, .nint, .ddt => perLane(W, code, args),
        .num, .param, .slot, .global, .live, .result, .column, .scale, .soa_count, .v, .i, .op, .time, .temper, .hertz => unreachable,
        .agauss, .gauss, .aunif, .unif, .limit => unreachable,
        .pwl, .table, .ucall => unreachable,
    };
}

/// `code` applied by the scalar kernel once per lane: the codes whose
/// library function has no vector form with the scalar one's bits.
fn perLane(comptime W: comptime_int, code: Code, args: []const Lanes(W)) Lanes(W) {
    assert(args.len == 1 or args.len == 2);
    assert(expr.facts.get(code).shape == .unary or expr.facts.get(code).shape == .binary);
    const xs: [W]f64 = args[0];
    const ys: [W]f64 = if (args.len == 2) args[1] else @splat(0);
    var out: [W]f64 = undefined;
    for (&out, xs, ys) |*o, x, y| o.* = expr.applyScalar(code, if (args.len == 2) &.{ x, y } else &.{x});
    return out;
}

test {
    _ = @import("tests/expr_lanes.zig");
}
