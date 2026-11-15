//! Tests of `core.expr`: the tape's facts, its shape functions and the one
//! evaluator. Every expected value is written by hand from the source its
//! test names; none is computed by the code under test.
//!
//! Contents:
//! - `Env.leaf(env: Env, op: Op, index: usize) f64`
//! - `Env.draw(env: Env, index: usize, code: Code, args: []const f64) f64`

const std = @import("std");
const testing = std.testing;
const expr = @import("../expr.zig");
const Op = expr.Op;
const Code = expr.Code;

const nan = std.math.nan(f64);
const inf = std.math.inf(f64);

/// An environment that answers leaves from tables and records each draw.
const Env = struct {
    slots: []const f64 = &.{},
    live: []const f64 = &.{},
    temp_c: f64 = 27,
    drawn_at: *usize,
    drawn: *Code,

    pub fn leaf(env: Env, op: Op, index: usize) f64 {
        _ = index;
        return switch (op.code) {
            .slot => env.slots[op.a],
            .live => env.live[op.a],
            .temper => env.temp_c,
            .v => @floatFromInt(op.a * 10 + if (op.b == expr.none) 0 else op.b),
            else => nan,
        };
    }

    pub fn draw(env: Env, index: usize, code: Code, args: []const f64) f64 {
        env.drawn_at.* = index;
        env.drawn.* = code;
        return args[0] + args[1];
    }
};

// ---- private ----

/// `ops` over `consts` in `mode`, with no environment, on a 64-entry stack.
fn run(comptime mode: expr.Mode, ops: []const Op, consts: []const f64) f64 {
    var stack: [64]f64 = undefined;
    return expr.eval(mode, ops, consts, expr.Nominal{}, &stack);
}

/// `code` applied to the constants `args`, in IEEE mode.
fn call(code: Code, args: []const f64) f64 {
    var ops: [4]Op = undefined;
    for (args, 0..) |_, k| ops[k] = .{ .code = .num, .a = @intCast(k) };
    ops[args.len] = .{ .code = code };
    return run(.ieee, ops[0 .. args.len + 1], args);
}

test "a tape row is twelve bytes and every code has its facts" {
    // Oracle: the layout the spec states (a u8 code and two u32 operands).
    try testing.expectEqual(@as(usize, 12), @sizeOf(Op));
    try testing.expectEqual(@as(usize, 1), @sizeOf(Code));
    // Oracle: hand-read from the code list. 15 leaves, 20 operators, 23
    // functions of one argument, min and max, 5 distributions, 9 step
    // functions, pwl, table, ddt and ucall: 78 codes.
    try testing.expectEqual(@as(usize, 78), std.enums.values(Code).len);
    var leaves: usize = 0;
    var draws: usize = 0;
    for (std.enums.values(Code)) |code| {
        const fact = expr.facts.get(code);
        leaves += @intFromBool(fact.shape == .leaf);
        draws += @intFromBool(fact.draws);
    }
    try testing.expectEqual(@as(usize, 15), leaves);
    try testing.expectEqual(@as(usize, 5), draws);
    try testing.expectEqual(expr.Site.circuit, expr.facts.get(.v).site);
    try testing.expectEqual(expr.Site.circuit, expr.facts.get(.time).site);
    try testing.expectEqual(expr.Site.behavioural, expr.facts.get(.hertz).site);
    try testing.expectEqual(expr.Site.behavioural, expr.facts.get(.uramp).site);
    try testing.expectEqual(expr.Site.signal, expr.facts.get(.op).site);
    try testing.expectEqual(expr.Site.result, expr.facts.get(.column).site);
    try testing.expectEqual(expr.Site.any, expr.facts.get(.temper).site);
    try testing.expectEqual(expr.Shape.ternary, expr.facts.get(.select).shape);
}

test "fromName: the language's 46 function names, and nothing else" {
    // Oracle: docs/using/language.md "Expressions": the Functions row (29
    // names), the Statistics row (5), the behavioural row's functions (11),
    // plus `mod`, which replaces the `%` operator: 46. `log` is the natural
    // logarithm, as `ln` (l.173); `pow` is the real power and `pwr`
    // sign(x)·|x|^y (l.167-170).
    const names = [_][]const u8{
        "sqrt",   "exp",   "ln",    "log",   "log10", "abs",  "floor", "ceil", "min",  "max",
        "pow",    "pwr",   "sin",   "cos",   "tan",   "atan", "tanh",  "sinh", "cosh", "asin",
        "acos",   "asinh", "acosh", "atanh", "sgn",   "nint", "sqr",   "int",  "idiv", "mod",
        "agauss", "gauss", "aunif", "unif",  "limit", "u",    "uramp", "u2",   "eq0",  "ne0",
        "gt0",    "lt0",   "ge0",   "le0",   "pwl",   "ddt",
    };
    try testing.expectEqual(@as(usize, 46), names.len);
    for (names) |name| try testing.expect(expr.fromName(name) != null);
    try testing.expectEqual(@as(?Code, .ln), expr.fromName("log"));
    try testing.expectEqual(@as(?Code, .ln), expr.fromName("ln"));
    try testing.expectEqual(@as(?Code, .pow_real), expr.fromName("pow"));
    try testing.expectEqual(@as(?Code, .pow_sgn), expr.fromName("pwr"));
    try testing.expectEqual(@as(?Code, .mod), expr.fromName("mod"));
    try testing.expectEqual(@as(?Code, .idiv), expr.fromName("idiv"));
    try testing.expectEqual(@as(?Code, .u2), expr.fromName("u2"));
    // Operators, leaves, probes, codes with no spelling and names in
    // another case are no function.
    for ([_][]const u8{ "POW", "Sqrt", "add", "select", "num", "param", "v", "i", "op", "time", "temper", "table", "pow_abs", "pow_real", "ucall", "ternary_fcn", "arctan", "" }) |name|
        try testing.expectEqual(@as(?Code, null), expr.fromName(name));
}

test "pops and argsOk follow the shape; pwl is odd from 5, table even from 6" {
    // Oracle: the Shape of each code, read off the facts table by hand.
    try testing.expectEqual(@as(u32, 0), expr.pops(.{ .code = .num }));
    try testing.expectEqual(@as(u32, 0), expr.pops(.{ .code = .v, .a = 1, .b = 2 }));
    try testing.expectEqual(@as(u32, 1), expr.pops(.{ .code = .neg }));
    try testing.expectEqual(@as(u32, 2), expr.pops(.{ .code = .pow_real }));
    try testing.expectEqual(@as(u32, 3), expr.pops(.{ .code = .select }));
    try testing.expectEqual(@as(u32, 3), expr.pops(.{ .code = .agauss }));
    try testing.expectEqual(@as(u32, 7), expr.pops(.{ .code = .pwl, .b = 7 }));
    try testing.expectEqual(@as(u32, 0), expr.pops(.{ .code = .ucall, .a = 9, .b = 0 }));
    try testing.expect(expr.argsOk(.sqrt, 1));
    try testing.expect(!expr.argsOk(.sqrt, 2));
    try testing.expect(expr.argsOk(.min, 2));
    try testing.expect(!expr.argsOk(.min, 1));
    try testing.expect(expr.argsOk(.gauss, 3));
    try testing.expect(!expr.argsOk(.aunif, 3));
    try testing.expect(expr.argsOk(.pwl, 5));
    try testing.expect(!expr.argsOk(.pwl, 3));
    try testing.expect(!expr.argsOk(.pwl, 6));
    try testing.expect(expr.argsOk(.table, 6));
    try testing.expect(!expr.argsOk(.table, 7));
    try testing.expect(expr.argsOk(.ucall, 0));
    try testing.expect(!expr.argsOk(.time, 0));
}

test "arithmetic in postfix order" {
    // Oracle: by hand. 1 + 2*3 = 7; (1 + 2)*3 = 9; 7 - 2 - 1 = 4; 10/4 = 2.5.
    const c = [_]f64{ 1, 2, 3, 7, 10, 4 };
    const n = struct {
        fn at(k: u32) Op {
            return .{ .code = .num, .a = k };
        }
    }.at;
    try testing.expectEqual(@as(f64, 7), run(.ieee, &.{ n(0), n(1), n(2), .{ .code = .mul }, .{ .code = .add } }, &c));
    try testing.expectEqual(@as(f64, 9), run(.ieee, &.{ n(0), n(1), .{ .code = .add }, n(2), .{ .code = .mul } }, &c));
    try testing.expectEqual(@as(f64, 4), run(.ieee, &.{ n(3), n(1), .{ .code = .sub }, n(0), .{ .code = .sub } }, &c));
    try testing.expectEqual(@as(f64, 2.5), run(.ieee, &.{ n(4), n(5), .{ .code = .div } }, &c));
    try testing.expectEqual(@as(f64, -7), run(.ieee, &.{ n(3), .{ .code = .neg } }, &c));
}

test "mod is a - b*trunc(a/b) and idiv is trunc(|a/b|)" {
    // Oracle: language.md l.171, "idiv(-7, 2) is 3"; mod by hand from its
    // definition: 7 - 3*2 = 1, -7 - 3*(-2) = -1, 7 - (-3)*(-2) = 1,
    // 5.5 - 2*2 = 1.5.
    try testing.expectEqual(@as(f64, 3), call(.idiv, &.{ -7, 2 }));
    try testing.expectEqual(@as(f64, 3), call(.idiv, &.{ 7, 2 }));
    try testing.expectEqual(@as(f64, 0), call(.idiv, &.{ 1, 2 }));
    try testing.expectEqual(@as(f64, 1), call(.mod, &.{ 7, 3 }));
    try testing.expectEqual(@as(f64, -1), call(.mod, &.{ -7, 3 }));
    try testing.expectEqual(@as(f64, 1), call(.mod, &.{ 7, -3 }));
    try testing.expectEqual(@as(f64, 1.5), call(.mod, &.{ 5.5, 2 }));
    // Metamorphic: a == b*trunc(a/b) + mod(a, b), exactly for these halves.
    for ([_][2]f64{ .{ 9.5, 2 }, .{ -9.5, 2 }, .{ 9.5, -4 }, .{ 0.5, 8 } }) |p|
        try testing.expectEqual(p[0], p[1] * @trunc(p[0] / p[1]) + call(.mod, &p));
    // A zero divisor has no remainder and no quotient.
    try testing.expect(std.math.isNan(call(.mod, &.{ 1, 0 })));
    try testing.expectEqual(inf, call(.idiv, &.{ 1, 0 }));
}

test "the three powers: real, absolute, signed" {
    // Oracle: language.md l.167-170. `**` and pow are the real power: a
    // negative base with a fractional exponent has no real value. pwr is
    // sign(x)·|x|^y. By hand: (-2)^3 = -8, |-2|^3 = 8, 4^0.5 = 2, 2^10 = 1024.
    try testing.expectEqual(@as(f64, -8), call(.pow_real, &.{ -2, 3 }));
    try testing.expectEqual(@as(f64, 1024), call(.pow_real, &.{ 2, 10 }));
    try testing.expectEqual(@as(f64, 0.5), call(.pow_real, &.{ 2, -1 }));
    try testing.expect(std.math.isNan(call(.pow_real, &.{ -4, 0.5 })));
    try testing.expectEqual(@as(f64, 8), call(.pow_abs, &.{ -2, 3 }));
    try testing.expectEqual(@as(f64, 2), call(.pow_abs, &.{ -4, 0.5 }));
    try testing.expectEqual(@as(f64, -8), call(.pow_sgn, &.{ -2, 3 }));
    try testing.expectEqual(@as(f64, -2), call(.pow_sgn, &.{ -4, 0.5 }));
    try testing.expectEqual(@as(f64, -4), call(.pow_sgn, &.{ -2, 2 }));
    try testing.expectEqual(@as(f64, 2), call(.pow_sgn, &.{ 4, 0.5 }));
    // Metamorphic: for a negative base the signed power is minus the
    // absolute one, and for a positive base all three agree.
    for ([_][2]f64{ .{ -3, 2 }, .{ -3, 0.5 }, .{ -0.25, -1.5 }, .{ -7, 3 } }) |p|
        try testing.expectEqual(-call(.pow_abs, &p), call(.pow_sgn, &p));
    for ([_][2]f64{ .{ 3, 2 }, .{ 3, 0.5 }, .{ 0.25, -1.5 } }) |p| {
        try testing.expectEqual(call(.pow_real, &p), call(.pow_abs, &p));
        try testing.expectEqual(call(.pow_real, &p), call(.pow_sgn, &p));
    }
}

test "comparisons and logic give 1 or 0" {
    // Oracle: by hand; language.md "Expressions": comparisons and logic
    // give 1 or 0, a condition is true when nonzero.
    try testing.expectEqual(@as(f64, 1), call(.lt, &.{ 1, 2 }));
    try testing.expectEqual(@as(f64, 0), call(.lt, &.{ 2, 2 }));
    try testing.expectEqual(@as(f64, 1), call(.le, &.{ 2, 2 }));
    try testing.expectEqual(@as(f64, 0), call(.le, &.{ 2, 1 }));
    try testing.expectEqual(@as(f64, 1), call(.gt, &.{ 3, 2 }));
    try testing.expectEqual(@as(f64, 1), call(.ge, &.{ 1, 1 }));
    try testing.expectEqual(@as(f64, 0), call(.ge, &.{ 0, 1 }));
    try testing.expectEqual(@as(f64, 1), call(.eq, &.{ 1, 1 }));
    try testing.expectEqual(@as(f64, 0), call(.ne, &.{ 1, 1 }));
    try testing.expectEqual(@as(f64, 1), call(.ne, &.{ 1, 2 }));
    try testing.expectEqual(@as(f64, 0), call(.land, &.{ 1, 0 }));
    try testing.expectEqual(@as(f64, 1), call(.land, &.{ 2, -3 }));
    try testing.expectEqual(@as(f64, 1), call(.lor, &.{ 1, 0 }));
    try testing.expectEqual(@as(f64, 0), call(.lor, &.{ 0, 0 }));
    try testing.expectEqual(@as(f64, 1), call(.not, &.{0}));
    try testing.expectEqual(@as(f64, 0), call(.not, &.{3}));
    try testing.expectEqual(@as(f64, 2), call(.select, &.{ 1, 2, 3 }));
    try testing.expectEqual(@as(f64, 3), call(.select, &.{ 0, 2, 3 }));
    try testing.expectEqual(@as(f64, 2), call(.select, &.{ -0.5, 2, 3 }));
}

test "functions of one argument at points with exact values" {
    // Oracle: the mathematical value at each point, by hand.
    try testing.expectEqual(@as(f64, 4), call(.sqrt, &.{16}));
    try testing.expectEqual(@as(f64, 1), call(.exp, &.{0}));
    try testing.expectEqual(@as(f64, 0), call(.ln, &.{1}));
    try testing.expectEqual(@as(f64, 0), call(.log10, &.{1}));
    try testing.expectEqual(@as(f64, 3), call(.abs, &.{-3}));
    try testing.expectEqual(@as(f64, 2), call(.floor, &.{2.5}));
    try testing.expectEqual(@as(f64, -3), call(.floor, &.{-2.5}));
    try testing.expectEqual(@as(f64, 3), call(.ceil, &.{2.5}));
    try testing.expectEqual(@as(f64, -2), call(.ceil, &.{-2.5}));
    try testing.expectEqual(@as(f64, 0), call(.sin, &.{0}));
    try testing.expectEqual(@as(f64, 1), call(.cos, &.{0}));
    try testing.expectEqual(@as(f64, 0), call(.tan, &.{0}));
    try testing.expectEqual(@as(f64, 0), call(.atan, &.{0}));
    try testing.expectEqual(@as(f64, 0), call(.tanh, &.{0}));
    try testing.expectEqual(@as(f64, 0), call(.sinh, &.{0}));
    try testing.expectEqual(@as(f64, 1), call(.cosh, &.{0}));
    try testing.expectEqual(@as(f64, 0), call(.asin, &.{0}));
    try testing.expectEqual(@as(f64, 0), call(.acos, &.{1}));
    try testing.expectEqual(@as(f64, 0), call(.asinh, &.{0}));
    try testing.expectEqual(@as(f64, 0), call(.acosh, &.{1}));
    try testing.expectEqual(@as(f64, 0), call(.atanh, &.{0}));
    try testing.expectEqual(@as(f64, -1), call(.sgn, &.{-2}));
    try testing.expectEqual(@as(f64, 0), call(.sgn, &.{0}));
    try testing.expectEqual(@as(f64, 1), call(.sgn, &.{0.1}));
    try testing.expectEqual(@as(f64, 9), call(.sqr, &.{-3}));
    try testing.expectEqual(@as(f64, -2), call(.int, &.{-2.7}));
    try testing.expectEqual(@as(f64, 2), call(.int, &.{2.7}));
    try testing.expectEqual(@as(f64, 1), call(.min, &.{ 1, 5 }));
    try testing.expectEqual(@as(f64, 5), call(.max, &.{ 1, 5 }));
    try testing.expectEqual(@as(f64, -5), call(.min, &.{ -5, 1 }));
}

test "functions of one argument at points with known irrational values" {
    // Oracle: the mathematical constants, to 1e-15 relative: a correctly
    // rounded library is within one unit in the last place (2.2e-16).
    const pi = 3.141592653589793;
    const e = 2.718281828459045;
    try testing.expectApproxEqRel(e, call(.exp, &.{1}), 1e-15);
    try testing.expectApproxEqRel(@as(f64, 1), call(.ln, &.{e}), 1e-15);
    try testing.expectApproxEqRel(@as(f64, 3), call(.log10, &.{1000}), 1e-15);
    try testing.expectApproxEqRel(@as(f64, 1), call(.sin, &.{pi / 2.0}), 1e-15);
    try testing.expectApproxEqRel(@as(f64, -1), call(.cos, &.{pi}), 1e-15);
    try testing.expectApproxEqRel(pi / 4.0, call(.atan, &.{1}), 1e-15);
    try testing.expectApproxEqRel(pi / 2.0, call(.asin, &.{1}), 1e-15);
    try testing.expectApproxEqRel(pi, call(.acos, &.{-1}), 1e-15);
    // tanh(1) = (e^2 - 1)/(e^2 + 1), sinh(1) = (e - 1/e)/2, cosh(1) = (e + 1/e)/2.
    try testing.expectApproxEqRel(0.7615941559557649, call(.tanh, &.{1}), 1e-15);
    try testing.expectApproxEqRel(1.1752011936438014, call(.sinh, &.{1}), 1e-15);
    try testing.expectApproxEqRel(1.5430806348152437, call(.cosh, &.{1}), 1e-15);
    // asinh(1) = ln(1 + sqrt 2), acosh(2) = ln(2 + sqrt 3), atanh(0.5) = ln(3)/2.
    try testing.expectApproxEqRel(0.881373587019543, call(.asinh, &.{1}), 1e-15);
    try testing.expectApproxEqRel(1.3169578969248166, call(.acosh, &.{2}), 1e-15);
    try testing.expectApproxEqRel(0.5493061443340549, call(.atanh, &.{0.5}), 1e-15);
    try testing.expectApproxEqRel(@as(f64, 1), call(.tan, &.{pi / 4.0}), 1e-15);
}

test "nint rounds a half to the even integer and keeps the sign of zero" {
    // Oracle: ngspice numparam's nint, as src/frontend/Parse/expr.zig's
    // "compile and fold" test pins it (#121): nint(2.5) = 2, nint(3.5) = 4;
    // the rest by the rule, by hand.
    try testing.expectEqual(@as(f64, 2), call(.nint, &.{2.5}));
    try testing.expectEqual(@as(f64, 4), call(.nint, &.{3.5}));
    try testing.expectEqual(@as(f64, 2), call(.nint, &.{1.5}));
    try testing.expectEqual(@as(f64, -2), call(.nint, &.{-2.5}));
    try testing.expectEqual(@as(f64, -4), call(.nint, &.{-3.5}));
    try testing.expectEqual(@as(f64, 3), call(.nint, &.{2.6}));
    try testing.expectEqual(@as(f64, 2), call(.nint, &.{2.4}));
    try testing.expectEqual(@as(f64, 0), call(.nint, &.{0.5}));
    const minus_zero = call(.nint, &.{-0.5});
    try testing.expectEqual(@as(f64, 0), minus_zero);
    try testing.expect(std.math.signbit(minus_zero));
}

test "domain errors are NaN, overflow is infinity" {
    // Oracle: IEEE 754-2019 9.2 and C99 Annex F.9: sqrt, log, acos, asin,
    // acosh and atanh outside their domains are NaN; log(0) is -inf;
    // atanh(1) is +inf; exp overflows to +inf; x/0 is ±inf and 0/0, inf - inf
    // and 0*inf are NaN.
    try testing.expect(std.math.isNan(call(.sqrt, &.{-1})));
    try testing.expect(std.math.isNan(call(.ln, &.{-1})));
    try testing.expectEqual(-inf, call(.ln, &.{0}));
    try testing.expectEqual(-inf, call(.log10, &.{0}));
    try testing.expect(std.math.isNan(call(.acos, &.{2})));
    try testing.expect(std.math.isNan(call(.asin, &.{-2})));
    try testing.expect(std.math.isNan(call(.acosh, &.{0.5})));
    try testing.expect(std.math.isNan(call(.atanh, &.{2})));
    try testing.expectEqual(inf, call(.atanh, &.{1}));
    try testing.expectEqual(inf, call(.exp, &.{1000}));
    try testing.expectEqual(@as(f64, 0), call(.exp, &.{-1000}));
    try testing.expectEqual(inf, call(.mul, &.{ 1e308, 10 }));
    try testing.expectEqual(inf, call(.div, &.{ 1, 0 }));
    try testing.expectEqual(-inf, call(.div, &.{ -1, 0 }));
    try testing.expect(std.math.isNan(call(.div, &.{ 0, 0 })));
    try testing.expect(std.math.isNan(call(.sub, &.{ inf, inf })));
    try testing.expect(std.math.isNan(call(.mul, &.{ 0, inf })));
    try testing.expectEqual(inf, call(.pow_real, &.{ 10, 400 }));
    try testing.expectEqual(inf, call(.sqr, &.{1e200}));
    // min and max of a NaN are NaN in both modes: no operand is dropped.
    try testing.expect(std.math.isNan(call(.min, &.{ nan, 1 })));
    try testing.expect(std.math.isNan(call(.max, &.{ 1, nan })));
}

test "ieee mode treats a NaN operand as IEEE 754 does" {
    // Oracle: IEEE 754-2019 5.11 (every comparison with NaN but != is
    // false) and C99 F.9.4.4 (pow(x, ±0) is 1 for any x, even NaN). `select`
    // picks by c != 0, which is true of NaN, and never looks at the branch
    // it does not pick.
    try testing.expectEqual(@as(f64, 0), call(.eq, &.{ nan, nan }));
    try testing.expectEqual(@as(f64, 1), call(.ne, &.{ nan, 1 }));
    try testing.expectEqual(@as(f64, 0), call(.lt, &.{ nan, 1 }));
    try testing.expectEqual(@as(f64, 0), call(.ge, &.{ 1, nan }));
    try testing.expectEqual(@as(f64, 0), call(.not, &.{nan}));
    try testing.expectEqual(@as(f64, 1), call(.land, &.{ nan, 1 }));
    try testing.expectEqual(@as(f64, 1), call(.pow_real, &.{ nan, 0 }));
    try testing.expectEqual(@as(f64, 2), call(.select, &.{ nan, 2, 3 }));
    try testing.expectEqual(@as(f64, 3), call(.select, &.{ 0, nan, 3 }));
    try testing.expectEqual(@as(f64, 2), call(.select, &.{ 1, 2, nan }));
    try testing.expect(std.math.isNan(call(.add, &.{ nan, 1 })));
}

test "strict mode: any NaN operand makes the op NaN" {
    // Oracle: ngspice fails a PARAM measurement that reads a failed one
    // (measure.c:366-372, 459-466), as the test "PARAM comparisons, logic
    // and ?: give 1 or 0 as numparam does; a failed result fails the card"
    // of src/output/measure/card.zig pins it: through comparisons, logic,
    // the branch `?:` does not pick, and pow(NaN, 0).
    const c = [_]f64{ nan, 0, 1, 2, 3 };
    const n = struct {
        fn at(k: u32) Op {
            return .{ .code = .num, .a = k };
        }
    }.at;
    const cases = [_][]const Op{
        &.{ n(0), n(0), .{ .code = .eq } },
        &.{ n(0), n(2), .{ .code = .ne } },
        &.{ n(0), n(2), .{ .code = .lt } },
        &.{ n(0), .{ .code = .not } },
        &.{ n(0), n(2), .{ .code = .land } },
        &.{ n(2), n(0), .{ .code = .lor } },
        &.{ n(0), n(1), .{ .code = .pow_real } },
        &.{ n(0), n(3), n(4), .{ .code = .select } },
        &.{ n(1), n(0), n(4), .{ .code = .select } },
        &.{ n(2), n(3), n(0), .{ .code = .select } },
        &.{ n(0), n(2), .{ .code = .min } },
        &.{ n(0), n(2), n(2), .{ .code = .agauss } },
        &.{ n(0), n(2), .{ .code = .add }, n(1), .{ .code = .mul } },
    };
    for (cases) |ops| try testing.expect(std.math.isNan(run(.strict, ops, &c)));
    // With no NaN in sight the two modes agree: 1 + 2*3 = 7.
    const clean = [_]Op{ n(2), n(3), n(4), .{ .code = .mul }, .{ .code = .add } };
    try testing.expectEqual(@as(f64, 7), run(.strict, &clean, &c));
    try testing.expectEqual(@as(f64, 7), run(.ieee, &clean, &c));
}

test "a malformed tape, a constant past the pool and a short stack are NaN" {
    // Oracle: the contract of `eval` and `depth` as their doc comments
    // state it; the test "malformed PARAM postfix reads NaN" of
    // src/output/measure/card.zig pins the same rule for the evaluator
    // this one replaces.
    const c = [_]f64{ 1, 2 };
    const n0: Op = .{ .code = .num, .a = 0 };
    const n1: Op = .{ .code = .num, .a = 1 };
    try testing.expect(std.math.isNan(run(.ieee, &.{}, &c)));
    try testing.expect(std.math.isNan(run(.ieee, &.{.{ .code = .add }}, &c)));
    try testing.expect(std.math.isNan(run(.ieee, &.{ n0, .{ .code = .add } }, &c)));
    try testing.expect(std.math.isNan(run(.ieee, &.{ n0, n1 }, &c)));
    try testing.expect(std.math.isNan(run(.ieee, &.{.{ .code = .num, .a = 2 }}, &c)));
    try testing.expectEqual(@as(?u32, null), expr.depth(&.{}));
    try testing.expectEqual(@as(?u32, null), expr.depth(&.{.{ .code = .add }}));
    try testing.expectEqual(@as(?u32, null), expr.depth(&.{ n0, n1 }));
    try testing.expectEqual(@as(?u32, 2), expr.depth(&.{ n0, n1, .{ .code = .add } }));
    try testing.expectEqual(@as(?u32, 1), expr.depth(&.{n0}));
    // 1 + 2 needs two entries: one is too short, two is enough.
    var one: [1]f64 = undefined;
    var two: [2]f64 = undefined;
    const sum = [_]Op{ n0, n1, .{ .code = .add } };
    try testing.expect(std.math.isNan(expr.eval(.ieee, &sum, &c, expr.Nominal{}, &one)));
    try testing.expectEqual(@as(f64, 3), expr.eval(.ieee, &sum, &c, expr.Nominal{}, &two));
}

test "codes the host does not evaluate pop their arguments and give NaN" {
    // Oracle: the contract of `eval`: pwl, table, ddt and ucall are NaN, and
    // the tape around them stays well formed.
    const c = [_]f64{ 1, 2, 3, 4, 5, 6 };
    var ops: [8]Op = undefined;
    for (0..5) |k| ops[k] = .{ .code = .num, .a = @intCast(k) };
    ops[5] = .{ .code = .pwl, .b = 5 };
    try testing.expect(std.math.isNan(run(.ieee, ops[0..6], &c)));
    try testing.expectEqual(@as(?u32, 5), expr.depth(ops[0..6]));
    ops[5] = .{ .code = .num, .a = 5 };
    ops[6] = .{ .code = .table, .b = 6 };
    try testing.expect(std.math.isNan(run(.ieee, ops[0..7], &c)));
    try testing.expect(std.math.isNan(run(.ieee, &.{ .{ .code = .num, .a = 0 }, .{ .code = .ddt } }, &c)));
    try testing.expect(std.math.isNan(run(.ieee, &.{ .{ .code = .num, .a = 0 }, .{ .code = .num, .a = 1 }, .{ .code = .ucall, .a = 7, .b = 2 } }, &c)));
    try testing.expect(std.math.isNan(run(.ieee, &.{.{ .code = .ucall, .a = 7, .b = 0 }}, &c)));
    // A leaf nobody answers is NaN: `param`, `time`, `op`.
    try testing.expect(std.math.isNan(run(.ieee, &.{.{ .code = .param, .a = 3 }}, &c)));
    try testing.expect(std.math.isNan(run(.ieee, &.{.{ .code = .time }}, &c)));
    try testing.expect(std.math.isNan(run(.ieee, &.{.{ .code = .op, .a = 1, .b = 2 }}, &c)));
}

test "leaves and draws come from the environment, with the op's row" {
    // Oracle: by hand from the test environment: slot 1 is 20, live 0 is
    // 0.5, temper is 85, v(3, 4) is 34 and a single-ended v(3) is 30; a
    // draw returns nominal + spread and records where it was asked.
    var at: usize = 99;
    var code: Code = .num;
    const env: Env = .{ .slots = &.{ 10, 20 }, .live = &.{0.5}, .temp_c = 85, .drawn_at = &at, .drawn = &code };
    var stack: [8]f64 = undefined;
    const c = [_]f64{ 1, 0.25, 3 };
    try testing.expectEqual(@as(f64, 20), expr.eval(.ieee, &.{.{ .code = .slot, .a = 1 }}, &c, env, &stack));
    // slot 0 * live 0 + temper = 10*0.5 + 85 = 90.
    try testing.expectEqual(@as(f64, 90), expr.eval(.ieee, &.{ .{ .code = .slot, .a = 0 }, .{ .code = .live, .a = 0 }, .{ .code = .mul }, .{ .code = .temper }, .{ .code = .add } }, &c, env, &stack));
    try testing.expectEqual(@as(f64, 34), expr.eval(.ieee, &.{.{ .code = .v, .a = 3, .b = 4 }}, &c, env, &stack));
    try testing.expectEqual(@as(f64, 30), expr.eval(.ieee, &.{.{ .code = .v, .a = 3, .b = expr.none }}, &c, env, &stack));
    // 3 + agauss(1, 0.25, 3): the call is row 4, and this environment draws 1.25.
    const drawn = [_]Op{ .{ .code = .num, .a = 2 }, .{ .code = .num, .a = 0 }, .{ .code = .num, .a = 1 }, .{ .code = .num, .a = 2 }, .{ .code = .agauss }, .{ .code = .add } };
    try testing.expectEqual(@as(f64, 4.25), expr.eval(.ieee, &drawn, &c, env, &stack));
    try testing.expectEqual(@as(usize, 4), at);
    try testing.expectEqual(Code.agauss, code);
}

test "without a draw a distribution is its nominal" {
    // Oracle: language.md "Statistics": each returns nom unless a Monte
    // Carlo sweep or .option seed is active.
    try testing.expectEqual(@as(f64, 1), call(.agauss, &.{ 1, 0.1, 3 }));
    try testing.expectEqual(@as(f64, 2), call(.gauss, &.{ 2, 0.1, 3 }));
    try testing.expectEqual(@as(f64, 3), call(.aunif, &.{ 3, 0.5 }));
    try testing.expectEqual(@as(f64, 4), call(.unif, &.{ 4, 0.5 }));
    try testing.expectEqual(@as(f64, 5), call(.limit, &.{ 5, 0.5 }));
}

test "subtreeStart finds where an operand begins" {
    // Oracle: by hand on 1 2 3 mul add (rows 0..4) and on a select.
    const n: Op = .{ .code = .num };
    const ops = [_]Op{ n, n, n, .{ .code = .mul }, .{ .code = .add } };
    try testing.expectEqual(@as(usize, 0), expr.subtreeStart(&ops, 4));
    try testing.expectEqual(@as(usize, 1), expr.subtreeStart(&ops, 3));
    try testing.expectEqual(@as(usize, 2), expr.subtreeStart(&ops, 2));
    try testing.expectEqual(@as(usize, 0), expr.subtreeStart(&ops, 0));
    // c a b select, with a = (x y add): rows 0 | 1 2 3 | 4 | 5.
    const sel = [_]Op{ n, n, n, .{ .code = .add }, n, .{ .code = .select } };
    try testing.expectEqual(@as(usize, 0), expr.subtreeStart(&sel, 5));
    try testing.expectEqual(@as(usize, 1), expr.subtreeStart(&sel, 3));
    // A ucall of two arguments owns both.
    const callee = [_]Op{ n, n, n, .{ .code = .ucall, .a = 1, .b = 2 } };
    try testing.expectEqual(@as(usize, 1), expr.subtreeStart(&callee, 3));
}

test "reads flags what a tape reads" {
    // Oracle: by hand from each code's doc comment and site.
    const none_read: expr.Reads = .{};
    try testing.expectEqual(none_read, expr.reads(&.{}));
    try testing.expectEqual(none_read, expr.reads(&.{ .{ .code = .num }, .{ .code = .num }, .{ .code = .add } }));
    try testing.expectEqual(expr.Reads{ .params = true }, expr.reads(&.{.{ .code = .param, .a = 1 }}));
    try testing.expectEqual(expr.Reads{ .frame = true }, expr.reads(&.{ .{ .code = .slot }, .{ .code = .global }, .{ .code = .mul } }));
    try testing.expectEqual(expr.Reads{ .live = true, .temper = true }, expr.reads(&.{ .{ .code = .live }, .{ .code = .temper }, .{ .code = .mul } }));
    try testing.expectEqual(expr.Reads{ .circuit = true }, expr.reads(&.{.{ .code = .v, .a = 1, .b = expr.none }}));
    try testing.expectEqual(expr.Reads{ .circuit = true }, expr.reads(&.{ .{ .code = .num }, .{ .code = .ddt } }));
    try testing.expectEqual(expr.Reads{ .circuit = true }, expr.reads(&.{.{ .code = .op, .a = 1, .b = 2 }}));
    try testing.expectEqual(expr.Reads{ .circuit = true }, expr.reads(&.{ .{ .code = .num }, .{ .code = .u } }));
    try testing.expectEqual(expr.Reads{ .result = true }, expr.reads(&.{ .{ .code = .result }, .{ .code = .scale }, .{ .code = .add } }));
    try testing.expectEqual(expr.Reads{ .draws = true }, expr.reads(&.{ .{ .code = .num }, .{ .code = .num }, .{ .code = .unif } }));
    try testing.expectEqual(expr.Reads{ .calls = true }, expr.reads(&.{.{ .code = .ucall, .a = 2, .b = 0 }}));
}

test "the nine step functions" {
    // Oracle: ngspice's B-source functions (ptfuncs.c:186-252), as
    // src/frontend/Netlist/reader_subst.zig `builtin_funcs` transcribes
    // them: u is 1 above zero, 0.5 at zero and 0 below; uramp is x above
    // zero; u2 holds x to 0 .. 1; the six tests compare x with zero.
    try testing.expectEqual(@as(f64, 1), call(.u, &.{2}));
    try testing.expectEqual(@as(f64, 0.5), call(.u, &.{0}));
    try testing.expectEqual(@as(f64, 0), call(.u, &.{-2}));
    try testing.expectEqual(@as(f64, 3), call(.uramp, &.{3}));
    try testing.expectEqual(@as(f64, 0), call(.uramp, &.{0}));
    try testing.expectEqual(@as(f64, 0), call(.uramp, &.{-3}));
    try testing.expectEqual(@as(f64, 0), call(.u2, &.{-1}));
    try testing.expectEqual(@as(f64, 0), call(.u2, &.{0}));
    try testing.expectEqual(@as(f64, 0.25), call(.u2, &.{0.25}));
    try testing.expectEqual(@as(f64, 1), call(.u2, &.{1}));
    try testing.expectEqual(@as(f64, 1), call(.u2, &.{5}));
    const tests = [_]struct { Code, [3]f64 }{
        // The code, then its value at x = -1, 0, 1.
        .{ .eq0, .{ 0, 1, 0 } }, .{ .ne0, .{ 1, 0, 1 } }, .{ .gt0, .{ 0, 0, 1 } },
        .{ .lt0, .{ 1, 0, 0 } }, .{ .ge0, .{ 0, 1, 1 } }, .{ .le0, .{ 1, 1, 0 } },
    };
    for (tests) |row| for ([_]f64{ -1, 0, 1 }, row[1]) |x, want|
        try testing.expectEqual(want, call(row[0], &.{x}));
}

test "a Tape grows row by row and keeps its constants" {
    // Oracle: by hand. 1 + 2*3 written through the builder is five rows
    // over three constants and evaluates to 7; its last three rows are the
    // product, 6.
    const gpa = testing.allocator;
    var tape: expr.Tape = .{};
    defer tape.deinit(gpa);
    try tape.num(gpa, 1);
    try tape.num(gpa, 2);
    try tape.num(gpa, 3);
    try tape.append(gpa, .{ .code = .mul });
    try tape.append(gpa, .{ .code = .add });
    try testing.expectEqual(@as(usize, 5), tape.ops.items.len);
    try testing.expectEqualSlices(f64, &.{ 1, 2, 3 }, tape.consts.items);
    try testing.expectEqual(@as(u32, 2), tape.ops.items[2].a);
    const whole = tape.slice(.{ .start = 0, .len = 5 });
    try testing.expectEqual(@as(f64, 7), run(.ieee, whole, tape.consts.items));
    const product = tape.slice(.{ .start = 1, .len = 3 });
    try testing.expectEqual(@as(f64, 6), run(.ieee, product, tape.consts.items));
    try testing.expectEqual(@as(usize, 0), tape.slice(.{ .start = 5, .len = 0 }).len);
}

test "a failed Tape.num leaves the tape as it was" {
    // Oracle: the contract of `num`: on OutOfMemory neither column grew.
    // Fail each allocation in turn until none is left to fail.
    var fail_at: usize = 0;
    while (fail_at < 16) : (fail_at += 1) {
        var failing = testing.FailingAllocator.init(testing.allocator, .{});
        const gpa = failing.allocator();
        var tape: expr.Tape = .{};
        defer tape.deinit(gpa);
        try tape.num(gpa, 1);
        failing.fail_index = failing.alloc_index + fail_at;
        // Seventeen more rows outgrow any first capacity.
        var failed = false;
        for (0..17) |k| tape.num(gpa, @floatFromInt(k)) catch {
            failed = true;
            break;
        };
        try testing.expectEqual(tape.ops.items.len, tape.consts.items.len);
        for (tape.ops.items, 0..) |op, row| try testing.expectEqual(@as(u32, @intCast(row)), op.a);
        if (!failed) break;
    } else return error.SweepDidNotFinish;
}

test "depth and eval take a tape nested 200000 deep without recursion" {
    // Oracle: by hand. 200000 ones then 199999 adds sum to 200000 exactly
    // (every partial sum is an integer below 2^53) and the stack reaches
    // 200000; the same ones added as they come need two entries. A
    // recursive walk of the first tape would need 200000 frames.
    const count = 200_000;
    const gpa = testing.allocator;
    const ops = try gpa.alloc(Op, 2 * count - 1);
    defer gpa.free(ops);
    const stack = try gpa.alloc(f64, count);
    defer gpa.free(stack);
    const one = [_]f64{1};
    @memset(ops[0..count], .{ .code = .num });
    @memset(ops[count..], .{ .code = .add });
    try testing.expectEqual(@as(?u32, count), expr.depth(ops));
    try testing.expectEqual(@as(f64, count), expr.eval(.ieee, ops, &one, expr.Nominal{}, stack));
    try testing.expectEqual(@as(usize, 0), expr.subtreeStart(ops, ops.len - 1));
    ops[0] = .{ .code = .num };
    for (0..count - 1) |k| {
        ops[1 + 2 * k] = .{ .code = .num };
        ops[2 + 2 * k] = .{ .code = .add };
    }
    try testing.expectEqual(@as(?u32, 2), expr.depth(ops));
    try testing.expectEqual(@as(f64, count), expr.eval(.strict, ops, &one, expr.Nominal{}, stack[0..2]));
}
