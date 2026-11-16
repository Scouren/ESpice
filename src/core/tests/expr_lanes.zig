//! Tests of `core.expr_lanes`. The oracle of every differential test is
//! the scalar evaluator `expr.eval`, run once per lane on that lane's
//! inputs: the lane form must give its bits (any NaN for a NaN). The
//! hand-derived tests pin a few lanes outright, so a lane op that is wrong
//! the same way in both forms cannot hide.
//!
//! Contents:
//! - `RowEnv.leaf(env: RowEnv, op: Op, index: usize) f64`
//! - `RowEnv.draw(env: RowEnv, index: usize, code: Code, args: []const f64) f64`
//! - `Spread(W).leaf(env: Spread(W), op: Op, index: usize) Lanes(W)`
//! - `Spread(W).draw(env: Spread(W), index: usize, code: Code, args: []const Lanes(W)) Lanes(W)`
//! - `SpreadOne.leaf(env: SpreadOne, op: Op, index: usize) f64`
//! - `SpreadOne.draw(env: SpreadOne, index: usize, code: Code, args: []const f64) f64`

const std = @import("std");
const testing = std.testing;
const expr = @import("../expr.zig");
const lanes = @import("../expr_lanes.zig");
const Op = expr.Op;
const Code = expr.Code;
const Lanes = lanes.Lanes;

const nan = std.math.nan(f64);
const inf = std.math.inf(f64);

/// Values that sit on the edges of IEEE arithmetic: zeros of both signs,
/// a denormal, infinities, a NaN, the largest finite numbers, halves for
/// `nint`, negative bases for the powers.
const edges = [_]f64{ 0, -0.0, 1, -1, 0.5, -0.5, 2, -2, 2.5, -2.5, 3, 1e-320, -1e-320, inf, -inf, nan, 1.7e308, -1.7e308, 3.141592653589793, 1e-9 };

/// The scalar environment of one row of `Columns`, written from the
/// columns' doc comments, not from `ColumnEnv`.
const RowEnv = struct {
    columns: lanes.Columns,
    row: usize,

    pub fn leaf(env: RowEnv, op: Op, index: usize) f64 {
        _ = index;
        return switch (op.code) {
            .slot => env.columns.slots[op.a][env.row],
            .live => env.columns.live[op.a][env.row],
            .global => env.columns.globals[op.a],
            .temper => if (env.columns.temper.len == 0) nan else env.columns.temper[env.row],
            else => nan,
        };
    }

    pub fn draw(_: RowEnv, index: usize, code: Code, args: []const f64) f64 {
        _ = index;
        _ = code;
        return args[0];
    }
};

/// Lane `lane` of `Spread`, as a scalar environment.
const SpreadOne = struct {
    base: f64,
    lane: usize,

    pub fn leaf(env: SpreadOne, op: Op, index: usize) f64 {
        _ = op;
        _ = index;
        return env.base + @as(f64, @floatFromInt(env.lane));
    }

    pub fn draw(env: SpreadOne, index: usize, code: Code, args: []const f64) f64 {
        _ = index;
        _ = code;
        return args[0] + @as(f64, @floatFromInt(env.lane + 1)) * args[1];
    }
};

/// A random well-formed tape and the columns it reads.
const Case = struct {
    ops: [96]Op = undefined,
    len: usize = 0,
    consts: [96]f64 = undefined,
    n_consts: usize = 0,
    cells: [7][rows_max]f64 = undefined,
    globals: [3]f64 = undefined,
    /// The slot and live columns, set by `fill`: slices into `cells`, so a
    /// filled case must stay where it is.
    slot_columns: [4][]const f64 = undefined,
    live_columns: [2][]const f64 = undefined,

    const rows_max = 64;

    fn columns(case: *const Case) lanes.Columns {
        return .{
            .slots = &case.slot_columns,
            .live = &case.live_columns,
            .globals = &case.globals,
            .temper = &case.cells[6],
        };
    }
};

// ---- private ----

/// A lane environment whose lanes differ: lane l's leaf is `base + l` and
/// its draw adds `(l + 1) * args[1]` to the nominal.
fn Spread(comptime W: comptime_int) type {
    return struct {
        base: f64,

        pub fn leaf(env: @This(), op: Op, index: usize) Lanes(W) {
            _ = op;
            _ = index;
            var v: [W]f64 = undefined;
            for (&v, 0..) |*x, l| x.* = env.base + @as(f64, @floatFromInt(l));
            return v;
        }

        pub fn draw(_: @This(), index: usize, code: Code, args: []const Lanes(W)) Lanes(W) {
            _ = index;
            _ = code;
            var scale: [W]f64 = undefined;
            for (&scale, 0..) |*x, l| x.* = @floatFromInt(l + 1);
            return args[0] + @as(Lanes(W), scale) * args[1];
        }
    };
}

/// Whether `a` and `b` have the same bits, or are both NaN: `eval`
/// promises a NaN, not which one.
fn same(a: f64, b: f64) bool {
    if (std.math.isNan(a) and std.math.isNan(b)) return true;
    return @as(u64, @bitCast(a)) == @as(u64, @bitCast(b));
}

/// An edge value three times in four, else a random number of any
/// magnitude and sign.
fn number(random: std.Random) f64 {
    if (random.uintLessThan(u8, 4) != 0) return edges[random.uintLessThan(usize, edges.len)];
    const magnitude = std.math.pow(f64, 10, @as(f64, @floatFromInt(random.uintLessThan(u8, 41))) - 20);
    return (random.float(f64) - 0.5) * magnitude;
}

/// Fills `case` with a random postfix tape of about `target` rows over
/// every code the host evaluates, and with random cells. Marks each
/// non-leaf code it used in `used`.
fn fill(case: *Case, random: std.Random, target: usize, used: *std.EnumSet(Code)) void {
    std.debug.assert(target >= 1 and target <= 64);
    case.len = 0;
    case.n_consts = 0;
    for (&case.cells) |*column| for (column) |*cell| {
        cell.* = number(random);
    };
    for (&case.globals) |*g| g.* = number(random);
    for (&case.slot_columns, case.cells[0..4]) |*column, *cells| column.* = cells;
    for (&case.live_columns, case.cells[4..6]) |*column, *cells| column.* = cells;
    const codes = std.enums.values(Code);
    var depth: usize = 0;
    // Each pass appends one row: at most `target` passes, then the closing adds.
    while (case.len < target) {
        const push = depth == 0 or (depth < 12 and random.uintLessThan(u8, 100) < 45);
        if (push) {
            const op: Op = switch (random.uintLessThan(u8, 10)) {
                0, 1, 2 => num: {
                    case.consts[case.n_consts] = number(random);
                    case.n_consts += 1;
                    break :num .{ .code = .num, .a = @intCast(case.n_consts - 1) };
                },
                3, 4, 5 => .{ .code = .slot, .a = random.uintLessThan(u32, 4) },
                6 => .{ .code = .live, .a = random.uintLessThan(u32, 2) },
                7 => .{ .code = .global, .a = random.uintLessThan(u32, 3) },
                8 => .{ .code = .temper },
                else => .{ .code = if (random.boolean()) .param else .time, .a = 1 },
            };
            case.ops[case.len] = op;
            depth += 1;
        } else {
            var op: Op = .{ .code = codes[random.uintLessThan(usize, codes.len)] };
            const shape = expr.facts.get(op.code).shape;
            if (shape == .leaf) continue;
            if (shape == .variadic) op.b = switch (op.code) {
                .pwl => 5,
                .table => 6,
                else => random.uintLessThan(u32, 3) + 1,
            };
            if (expr.pops(op) > depth) continue;
            used.insert(op.code);
            case.ops[case.len] = op;
            depth = depth - expr.pops(op) + 1;
        }
        case.len += 1;
    }
    while (depth > 1) : (depth -= 1) {
        case.ops[case.len] = .{ .code = if (random.boolean()) .add else .mul };
        case.len += 1;
    }
    std.debug.assert(expr.depth(case.ops[0..case.len]) != null);
}

/// `eval` of `ops` for row `row` of `columns`.
fn scalar(comptime mode: expr.Mode, case: *const Case, row: usize) f64 {
    var stack: [96]f64 = undefined;
    const env: RowEnv = .{ .columns = case.columns(), .row = row };
    return expr.eval(mode, case.ops[0..case.len], case.consts[0..case.n_consts], env, &stack);
}

/// Checks `evalLanes(W)` against `eval`, lane by lane, on `tapes` random
/// tapes in both modes.
fn differential(comptime W: comptime_int, seed: u64, tapes: usize) !void {
    var prng = std.Random.DefaultPrng.init(seed);
    const random = prng.random();
    var used: std.EnumSet(Code) = .empty;
    var case: Case = .{};
    var stack: [96]Lanes(W) = undefined;
    for (0..tapes) |_| {
        fill(&case, random, 1 + random.uintLessThan(usize, 48), &used);
        const ops = case.ops[0..case.len];
        const consts = case.consts[0..case.n_consts];
        inline for (.{ expr.Mode.ieee, expr.Mode.strict }) |mode| {
            const env: lanes.ColumnEnv(W) = .{ .columns = case.columns(), .row = 3 };
            const got: [W]f64 = lanes.evalLanes(W, mode, ops, consts, env, &stack);
            for (got, 0..) |g, l| {
                const want = scalar(mode, &case, 3 + l);
                if (!same(want, g)) {
                    std.debug.print("W={d} seed={d} mode={t} lane={d}: eval {e} ({x}), lanes {e} ({x}); last op {t}\n", .{ W, seed, mode, l, want, @as(u64, @bitCast(want)), g, @as(u64, @bitCast(g)), ops[ops.len - 1].code });
                    return error.LaneDiffers;
                }
            }
        }
    }
    // The generator reached every code that is no leaf: nothing went untested.
    for (std.enums.values(Code)) |code| {
        if (expr.facts.get(code).shape != .leaf) try testing.expect(used.contains(code));
    }
}

test "comparisons, logic and select, lane by lane (by hand)" {
    // Oracle: by hand, four lanes at a time. x = -1, 0, 1, 1 against y = 1.
    const x: Lanes(4) = .{ -1, 0, 1, 1 };
    const c = [_]f64{1};
    const E = struct {
        x: Lanes(4),
        pub fn leaf(env: @This(), op: Op, index: usize) Lanes(4) {
            _ = op;
            _ = index;
            return env.x;
        }
        pub fn draw(_: @This(), index: usize, code: Code, args: []const Lanes(4)) Lanes(4) {
            _ = index;
            _ = code;
            return args[0];
        }
    };
    var stack: [4]Lanes(4) = undefined;
    const run = struct {
        fn of(code: Code, env: E, s: []Lanes(4), consts: []const f64) [4]f64 {
            return lanes.evalLanes(4, .ieee, &.{ .{ .code = .slot }, .{ .code = .num }, .{ .code = code } }, consts, env, s);
        }
    }.of;
    const env: E = .{ .x = x };
    try testing.expectEqual([4]f64{ 1, 1, 0, 0 }, run(.lt, env, &stack, &c));
    try testing.expectEqual([4]f64{ 1, 1, 1, 1 }, run(.le, env, &stack, &c));
    try testing.expectEqual([4]f64{ 0, 0, 0, 0 }, run(.gt, env, &stack, &c));
    try testing.expectEqual([4]f64{ 0, 0, 1, 1 }, run(.ge, env, &stack, &c));
    try testing.expectEqual([4]f64{ 0, 0, 1, 1 }, run(.eq, env, &stack, &c));
    try testing.expectEqual([4]f64{ 1, 1, 0, 0 }, run(.ne, env, &stack, &c));
    try testing.expectEqual([4]f64{ 1, 0, 1, 1 }, run(.land, env, &stack, &c));
    try testing.expectEqual([4]f64{ 1, 1, 1, 1 }, run(.lor, env, &stack, &c));
    // select over (x, 1, x): 1 where x is nonzero, else x, which is 0 there.
    const sel = [_]Op{ .{ .code = .slot }, .{ .code = .num }, .{ .code = .slot }, .{ .code = .select } };
    try testing.expectEqual([4]f64{ 1, 0, 1, 1 }, @as([4]f64, lanes.evalLanes(4, .ieee, &sel, &c, env, &stack)));
}

test "arithmetic and the step functions, lane by lane (by hand)" {
    // Oracle: by hand. Lanes x = -7, -1, 0.25, 5 with the constant 3:
    // x + 3, x * 3, mod(x, 3) = x - 3*trunc(x/3), idiv(x, 3) = trunc(|x/3|),
    // then u, uramp and u2 of x (language.md and ptfuncs.c, as expr.zig's
    // own tests cite them).
    const E = struct {
        pub fn leaf(_: @This(), op: Op, index: usize) Lanes(4) {
            _ = op;
            _ = index;
            return .{ -7, -1, 0.25, 5 };
        }
        pub fn draw(_: @This(), index: usize, code: Code, args: []const Lanes(4)) Lanes(4) {
            _ = index;
            _ = code;
            return args[0];
        }
    };
    const c = [_]f64{3};
    var stack: [4]Lanes(4) = undefined;
    const two = struct {
        fn of(code: Code, s: []Lanes(4), consts: []const f64) [4]f64 {
            return lanes.evalLanes(4, .ieee, &.{ .{ .code = .slot }, .{ .code = .num }, .{ .code = code } }, consts, E{}, s);
        }
    }.of;
    const one = struct {
        fn of(code: Code, s: []Lanes(4), consts: []const f64) [4]f64 {
            return lanes.evalLanes(4, .ieee, &.{ .{ .code = .slot }, .{ .code = code } }, consts, E{}, s);
        }
    }.of;
    try testing.expectEqual([4]f64{ -4, 2, 3.25, 8 }, two(.add, &stack, &c));
    try testing.expectEqual([4]f64{ -21, -3, 0.75, 15 }, two(.mul, &stack, &c));
    try testing.expectEqual([4]f64{ -1, -1, 0.25, 2 }, two(.mod, &stack, &c));
    try testing.expectEqual([4]f64{ 2, 0, 0, 1 }, two(.idiv, &stack, &c));
    try testing.expectEqual([4]f64{ 0, 0, 1, 1 }, one(.u, &stack, &c));
    try testing.expectEqual([4]f64{ 0, 0, 0.25, 5 }, one(.uramp, &stack, &c));
    try testing.expectEqual([4]f64{ 0, 0, 0.25, 1 }, one(.u2, &stack, &c));
    try testing.expectEqual([4]f64{ 7, 1, 0.25, 5 }, one(.abs, &stack, &c));
    try testing.expectEqual([4]f64{ -1, -1, 1, 1 }, one(.sgn, &stack, &c));
    try testing.expectEqual([4]f64{ -7, -1, 0, 5 }, one(.int, &stack, &c));
    try testing.expectEqual([4]f64{ 49, 1, 0.0625, 25 }, one(.sqr, &stack, &c));
}

test "strict mode masks a lane, not the block" {
    // Oracle: by hand. select(c, 10, 20) with c = 1, 0, NaN, -2: IEEE
    // picks 10, 20, 10 (NaN is nonzero), 10; strict makes only the NaN
    // lane NaN. pow(x, 0) with x = NaN in lane 2 is 1 everywhere under
    // IEEE and NaN in that lane alone under strict.
    const E = struct {
        pub fn leaf(_: @This(), op: Op, index: usize) Lanes(4) {
            _ = op;
            _ = index;
            return .{ 1, 0, nan, -2 };
        }
        pub fn draw(_: @This(), index: usize, code: Code, args: []const Lanes(4)) Lanes(4) {
            _ = index;
            _ = code;
            return args[0];
        }
    };
    const c = [_]f64{ 10, 20, 0 };
    var stack: [4]Lanes(4) = undefined;
    const sel = [_]Op{ .{ .code = .slot }, .{ .code = .num, .a = 0 }, .{ .code = .num, .a = 1 }, .{ .code = .select } };
    const ieee: [4]f64 = lanes.evalLanes(4, .ieee, &sel, &c, E{}, &stack);
    try testing.expectEqual([4]f64{ 10, 20, 10, 10 }, ieee);
    const strict: [4]f64 = lanes.evalLanes(4, .strict, &sel, &c, E{}, &stack);
    try testing.expectEqual(@as(f64, 10), strict[0]);
    try testing.expectEqual(@as(f64, 20), strict[1]);
    try testing.expect(std.math.isNan(strict[2]));
    try testing.expectEqual(@as(f64, 10), strict[3]);
    const pow = [_]Op{ .{ .code = .slot }, .{ .code = .num, .a = 2 }, .{ .code = .pow_real } };
    try testing.expectEqual([4]f64{ 1, 1, 1, 1 }, @as([4]f64, lanes.evalLanes(4, .ieee, &pow, &c, E{}, &stack)));
    const strict_pow: [4]f64 = lanes.evalLanes(4, .strict, &pow, &c, E{}, &stack);
    try testing.expectEqual(@as(f64, 1), strict_pow[0]);
    try testing.expect(std.math.isNan(strict_pow[2]));
    try testing.expectEqual(@as(f64, 1), strict_pow[3]);
}

test "evalLanes(1) is eval, bit for bit" {
    // Oracle: `expr.eval` on the same row (the W == 1 form is the scalar
    // oracle of the wider ones, so it must itself equal the scalar code).
    try differential(1, 0x1001, 600);
}

test "evalLanes(W) is W runs of eval, bit for bit, for W = 2, 4, 8, 16" {
    // Oracle: `expr.eval` once per lane, on seeded random tapes over every
    // code and operands that include NaN, infinities, both zeros, a
    // denormal, negative bases and zero divisors.
    try differential(2, 0x2002, 400);
    try differential(4, 0x4004, 400);
    try differential(8, 0x8008, 400);
    try differential(16, 0x1616, 300);
}

test "leaves and draws arrive per lane" {
    // Oracle: `expr.eval` over the scalar twin of the lane environment:
    // lane l reads base + l and draws nominal + (l + 1) * spread.
    const ops = [_]Op{ .{ .code = .slot }, .{ .code = .num, .a = 0 }, .{ .code = .aunif }, .{ .code = .slot }, .{ .code = .mul } };
    const c = [_]f64{0.25};
    inline for (.{ 1, 2, 4, 8 }) |W| {
        var stack: [4]Lanes(W) = undefined;
        var one: [4]f64 = undefined;
        const got: [W]f64 = lanes.evalLanes(W, .ieee, &ops, &c, Spread(W){ .base = 3 }, &stack);
        for (got, 0..) |g, l| {
            const want = expr.eval(.ieee, &ops, &c, SpreadOne{ .base = 3, .lane = l }, &one);
            try testing.expect(same(want, g));
        }
        // By hand for lane 0: (3 + 1*0.25) * 3 = 9.75.
        try testing.expectEqual(@as(f64, 9.75), got[0]);
    }
}

test "evalRows: every row count from 0 to 3W, blocks then the scalar tail" {
    // Oracle: `expr.eval` per row. Every count from 0 to 3W puts the tail
    // at every length from 0 to W - 1 after 0, 1 and 2 blocks; for W = 8
    // and 16 the tail itself is blocks of four and then single rows.
    var prng = std.Random.DefaultPrng.init(0xbeef);
    const random = prng.random();
    var used: std.EnumSet(Code) = .empty;
    var case: Case = .{};
    inline for (.{ 1, 2, 4, 8, 16 }) |W| {
        var stack: [96]Lanes(W) = undefined;
        for (0..30) |_| {
            fill(&case, random, 1 + random.uintLessThan(usize, 32), &used);
            const ops = case.ops[0..case.len];
            const consts = case.consts[0..case.n_consts];
            for (0..3 * W + 1) |count| {
                var out: [Case.rows_max]f64 = @splat(-12345);
                lanes.evalRows(W, .ieee, ops, consts, case.columns(), &stack, out[0..count]);
                for (out[0..count], 0..) |g, row| try testing.expect(same(scalar(.ieee, &case, row), g));
                // Nothing is written past the rows asked for.
                for (out[count..]) |untouched| try testing.expectEqual(@as(f64, -12345), untouched);
            }
        }
    }
}

test "a malformed tape, a constant past the pool and a short stack are NaN in every lane" {
    // Oracle: the contract of `expr.eval`, which the lane form shares.
    const c = [_]f64{ 1, 2 };
    const n0: Op = .{ .code = .num, .a = 0 };
    const n1: Op = .{ .code = .num, .a = 1 };
    var stack: [4]Lanes(4) = undefined;
    const env: lanes.Nominal(4) = .{};
    const cases = [_][]const Op{ &.{}, &.{.{ .code = .add }}, &.{ n0, n1 }, &.{.{ .code = .num, .a = 2 }}, &.{.{ .code = .param, .a = 9 }} };
    for (cases) |ops| {
        const got: [4]f64 = lanes.evalLanes(4, .ieee, ops, &c, env, &stack);
        for (got) |g| try testing.expect(std.math.isNan(g));
    }
    const sum = [_]Op{ n0, n1, .{ .code = .add } };
    const short: [4]f64 = lanes.evalLanes(4, .ieee, &sum, &c, env, stack[0..1]);
    for (short) |g| try testing.expect(std.math.isNan(g));
    try testing.expectEqual([4]f64{ 3, 3, 3, 3 }, @as([4]f64, lanes.evalLanes(4, .ieee, &sum, &c, env, stack[0..2])));
    // A distribution with no draw is its nominal in every lane.
    const dist = [_]Op{ n0, n1, n1, .{ .code = .agauss } };
    try testing.expectEqual([4]f64{ 1, 1, 1, 1 }, @as([4]f64, lanes.evalLanes(4, .ieee, &dist, &c, env, &stack)));
}

test "a tape nested 200000 deep runs four lanes wide without recursion" {
    // Oracle: by hand, as for the scalar evaluator: 200000 ones summed are
    // 200000 exactly, in every lane.
    const count = 200_000;
    const gpa = testing.allocator;
    const ops = try gpa.alloc(Op, 2 * count - 1);
    defer gpa.free(ops);
    const stack = try gpa.alloc(Lanes(4), count);
    defer gpa.free(stack);
    @memset(ops[0..count], .{ .code = .num });
    @memset(ops[count..], .{ .code = .add });
    const got: [4]f64 = lanes.evalLanes(4, .ieee, ops, &.{1}, lanes.Nominal(4){}, stack);
    try testing.expectEqual([4]f64{ count, count, count, count }, got);
}
