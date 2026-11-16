//! The one postfix expression tape and its one evaluator. In: a tape (`Op`
//! rows over a constant pool) and an environment that answers its leaves
//! and its distribution calls. Out: the tape's value, its stack depth, its
//! subtrees and what it reads. A leaf, std only: the frontend writes tapes,
//! the elaborator rewrites them, the analysis and the output evaluate them.
//! Nothing here allocates but `Tape`, the container a writer grows with the
//! allocator it passes per call.
//! Cites: docs/using/language.md "Expressions" (one meaning per operator
//! and function); IEEE 754-2019 and C99 Annex F (`ieee` mode); ngspice
//! measure.c:366-372, 459-466 (`strict` mode: a result that reads a failed
//! one fails).
//!
//! Contents:
//! - `pub const none: u32`
//! - `pub const Code = enum(u8)`
//! - `pub const Op = struct`
//! - `pub const Span = struct { start: u32, len: u32 }`
//! - `pub const Tape = struct`: `deinit`, `append`, `num`, `slice`
//! - `pub const Shape = enum(u3)`, `pub const Site = enum(u3)`, `pub const Fact = struct`
//! - `pub const facts: std.EnumArray(Code, Fact)`
//! - `pub fn fromName(text: []const u8) ?Code`
//! - `pub fn pops(op: Op) u32`
//! - `pub fn argsOk(code: Code, argc: u32) bool`
//! - `pub fn depth(ops: []const Op) ?u32`
//! - `pub fn subtreeStart(ops: []const Op, end: usize) usize`
//! - `pub const Reads = packed struct(u8)`, `pub fn reads(ops: []const Op) Reads`
//! - `pub const Mode = enum(u1) { ieee, strict }`
//! - `pub const Nominal = struct`: `leaf`, `draw`
//! - `pub fn eval(comptime mode: Mode, ops: []const Op, consts: []const f64, env: anytype, stack: []f64) f64`
//! - `pub fn applyScalar(code: Code, args: []const f64) f64`

const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;

/// An absent operand: the second net of a single-ended `v`.
pub const none: u32 = std.math.maxInt(u32);

/// What one tape row does. The order is the dump order and never changes
/// meaning: add a code at the end of its group.
pub const Code = enum(u8) {
    /// A constant: `a` is its row in the constant pool.
    num,
    /// A parameter by name, not yet bound to a slot: `a` is its `core.Name`.
    param,
    /// A parameter of the frame being evaluated: `a` is its slot.
    slot,
    /// A global parameter: `a` is its row.
    global,
    /// A value that changes between variants (a swept parameter): `a` is its row.
    live,
    /// The value of an earlier measurement: `a` is its row.
    result,
    /// One sample of a result column: `a` is the column.
    column,
    /// The sweep variable of the sample (time, frequency).
    scale,
    /// The safe-operating-area excursion count of the result.
    soa_count,
    /// A node voltage: `a` and `b` are the nets, `b` is `none` when single-ended.
    v,
    /// A branch current: `a` is the instance.
    i,
    /// An operating-point variable of a device: `a` is the instance, `b`
    /// the variable's `core.Name`.
    op,
    /// The transient time.
    time,
    /// The circuit temperature in °C.
    temper,
    /// The small-signal frequency.
    hertz,
    neg,
    not,
    add,
    sub,
    mul,
    div,
    /// `mod(a, b)`: a − b·trunc(a/b).
    mod,
    /// `idiv(a, b)`: trunc(|a/b|).
    idiv,
    /// `**` and `pow(x, y)`: the real power, NaN for a negative base with a fractional exponent.
    pow_real,
    /// |x|^y. No spelling in the language; a tape rewrite may produce it.
    pow_abs,
    /// `pwr(x, y)`: sign(x)·|x|^y.
    pow_sgn,
    lt,
    le,
    gt,
    ge,
    eq,
    ne,
    /// `&&`: 1 when both operands are nonzero.
    land,
    /// `||`: 1 when either operand is nonzero.
    lor,
    /// `c ? a : b` over c, a, b: a when c is nonzero.
    select,
    sqrt,
    exp,
    /// The natural logarithm; `log` spells it too.
    ln,
    log10,
    abs,
    floor,
    ceil,
    sin,
    cos,
    tan,
    atan,
    tanh,
    sinh,
    cosh,
    asin,
    acos,
    asinh,
    acosh,
    atanh,
    /// −1, 0 or 1.
    sgn,
    /// The nearest integer, a half to the even one.
    nint,
    /// x·x.
    sqr,
    /// The integer part, toward zero.
    int,
    min,
    max,
    /// `agauss(nom, abs, sigma)`.
    agauss,
    /// `gauss(nom, rel, sigma)`.
    gauss,
    /// `aunif(nom, abs)`.
    aunif,
    /// `unif(nom, rel)`.
    unif,
    /// `limit(nom, abs)`.
    limit,
    /// The unit step: 1 above zero, 0.5 at zero, 0 below.
    u,
    /// The ramp: x above zero, else 0.
    uramp,
    /// x held to 0 .. 1.
    u2,
    /// 1 when x is zero.
    eq0,
    /// 1 when x is not zero.
    ne0,
    /// 1 when x is above zero.
    gt0,
    /// 1 when x is below zero.
    lt0,
    /// 1 when x is zero or above.
    ge0,
    /// 1 when x is zero or below.
    le0,
    /// `pwl(x, x1, y1, ...)`: `b` is the argument count, odd and at least 5.
    pwl,
    /// The smoothed table of a `table` form over x, the corner width, then
    /// the pairs: `b` is the argument count, even and at least 6.
    table,
    /// The time derivative of its argument.
    ddt,
    /// A call to a user function: `a` is its `core.Name`, `b` the argument count.
    ucall,
};

/// One row of the tape: a code and its two operands, which mean what the
/// code's doc comment says and are 0 where it names none.
pub const Op = struct { code: Code, a: u32 = 0, b: u32 = 0 };

/// Rows `start .. start + len` of a tape, or of any table.
pub const Span = struct { start: u32 = 0, len: u32 = 0 };

/// A tape being written: its rows and the constant pool they index. Start
/// from `.{}`; free with `deinit`. Every expression of a file is a `Span`
/// of `ops`.
pub const Tape = struct {
    ops: std.ArrayList(Op) = .empty,
    consts: std.ArrayList(f64) = .empty,

    /// Frees both columns; every slice of them dies.
    pub fn deinit(t: *Tape, gpa: Allocator) void {
        assert(t.ops.items.len <= none);
        assert(t.consts.items.len <= none);
        t.ops.deinit(gpa);
        t.consts.deinit(gpa);
        t.* = undefined;
    }

    /// Appends one row. Fails only with `OutOfMemory`, the tape unchanged.
    /// Asserts a `num` row names a constant the pool holds.
    pub fn append(t: *Tape, gpa: Allocator, op: Op) Allocator.Error!void {
        assert(t.ops.items.len < none);
        assert(op.code != .num or op.a < t.consts.items.len);
        try t.ops.append(gpa, op);
    }

    /// Appends `value` to the constant pool and a `num` row that names it.
    /// Fails only with `OutOfMemory`, the tape unchanged.
    pub fn num(t: *Tape, gpa: Allocator, value: f64) Allocator.Error!void {
        assert(t.ops.items.len < none);
        assert(t.consts.items.len < none);
        // Both reservations first: the appends below cannot fail.
        try t.ops.ensureUnusedCapacity(gpa, 1);
        try t.consts.ensureUnusedCapacity(gpa, 1);
        t.ops.appendAssumeCapacity(.{ .code = .num, .a = @intCast(t.consts.items.len) });
        t.consts.appendAssumeCapacity(value);
    }

    /// The rows of `span`. They are valid until the next `append` or `num`.
    /// Asserts the span lies inside the tape.
    pub fn slice(t: *const Tape, span: Span) []const Op {
        assert(span.start <= t.ops.items.len);
        assert(span.len <= t.ops.items.len - span.start);
        return t.ops.items[span.start..][0..span.len];
    }
};

/// How many values a code pops; a `variadic` code pops `Op.b`.
pub const Shape = enum(u3) { leaf, unary, binary, ternary, variadic };

/// Where a code may stand. `any`: anywhere. `circuit`: where a circuit can
/// be read, a behavioural source or a measured signal. `behavioural`: only
/// a behavioural source. `signal`: only a measured signal. `result`: only
/// an expression compiled over results.
pub const Site = enum(u3) { any, circuit, behavioural, signal, result };

/// The facts of one code.
pub const Fact = struct {
    shape: Shape,
    site: Site = .any,
    /// A distribution call: its value comes from the environment's `draw`.
    draws: bool = false,
};

/// Every code's facts. A code with no row fails to compile.
pub const facts: std.EnumArray(Code, Fact) = .init(.{
    .num = .{ .shape = .leaf },
    .param = .{ .shape = .leaf },
    .slot = .{ .shape = .leaf },
    .global = .{ .shape = .leaf },
    .live = .{ .shape = .leaf },
    .result = .{ .shape = .leaf, .site = .result },
    .column = .{ .shape = .leaf, .site = .result },
    .scale = .{ .shape = .leaf, .site = .result },
    .soa_count = .{ .shape = .leaf, .site = .result },
    .v = .{ .shape = .leaf, .site = .circuit },
    .i = .{ .shape = .leaf, .site = .circuit },
    .op = .{ .shape = .leaf, .site = .signal },
    .time = .{ .shape = .leaf, .site = .circuit },
    .temper = .{ .shape = .leaf },
    .hertz = .{ .shape = .leaf, .site = .behavioural },
    .neg = .{ .shape = .unary },
    .not = .{ .shape = .unary },
    .add = .{ .shape = .binary },
    .sub = .{ .shape = .binary },
    .mul = .{ .shape = .binary },
    .div = .{ .shape = .binary },
    .mod = .{ .shape = .binary },
    .idiv = .{ .shape = .binary },
    .pow_real = .{ .shape = .binary },
    .pow_abs = .{ .shape = .binary },
    .pow_sgn = .{ .shape = .binary },
    .lt = .{ .shape = .binary },
    .le = .{ .shape = .binary },
    .gt = .{ .shape = .binary },
    .ge = .{ .shape = .binary },
    .eq = .{ .shape = .binary },
    .ne = .{ .shape = .binary },
    .land = .{ .shape = .binary },
    .lor = .{ .shape = .binary },
    .select = .{ .shape = .ternary },
    .sqrt = .{ .shape = .unary },
    .exp = .{ .shape = .unary },
    .ln = .{ .shape = .unary },
    .log10 = .{ .shape = .unary },
    .abs = .{ .shape = .unary },
    .floor = .{ .shape = .unary },
    .ceil = .{ .shape = .unary },
    .sin = .{ .shape = .unary },
    .cos = .{ .shape = .unary },
    .tan = .{ .shape = .unary },
    .atan = .{ .shape = .unary },
    .tanh = .{ .shape = .unary },
    .sinh = .{ .shape = .unary },
    .cosh = .{ .shape = .unary },
    .asin = .{ .shape = .unary },
    .acos = .{ .shape = .unary },
    .asinh = .{ .shape = .unary },
    .acosh = .{ .shape = .unary },
    .atanh = .{ .shape = .unary },
    .sgn = .{ .shape = .unary },
    .nint = .{ .shape = .unary },
    .sqr = .{ .shape = .unary },
    .int = .{ .shape = .unary },
    .min = .{ .shape = .binary },
    .max = .{ .shape = .binary },
    .agauss = .{ .shape = .ternary, .draws = true },
    .gauss = .{ .shape = .ternary, .draws = true },
    .aunif = .{ .shape = .binary, .draws = true },
    .unif = .{ .shape = .binary, .draws = true },
    .limit = .{ .shape = .binary, .draws = true },
    .u = .{ .shape = .unary, .site = .behavioural },
    .uramp = .{ .shape = .unary, .site = .behavioural },
    .u2 = .{ .shape = .unary, .site = .behavioural },
    .eq0 = .{ .shape = .unary, .site = .behavioural },
    .ne0 = .{ .shape = .unary, .site = .behavioural },
    .gt0 = .{ .shape = .unary, .site = .behavioural },
    .lt0 = .{ .shape = .unary, .site = .behavioural },
    .ge0 = .{ .shape = .unary, .site = .behavioural },
    .le0 = .{ .shape = .unary, .site = .behavioural },
    .pwl = .{ .shape = .variadic, .site = .behavioural },
    .table = .{ .shape = .variadic, .site = .behavioural },
    .ddt = .{ .shape = .unary, .site = .behavioural },
    .ucall = .{ .shape = .variadic },
});

/// What a tape reads, as flags.
pub const Reads = packed struct(u8) {
    /// A `param`: a parameter not yet bound to a slot.
    params: bool = false,
    /// A `slot` or a `global`.
    frame: bool = false,
    /// A `live` value.
    live: bool = false,
    /// `temper`.
    temper: bool = false,
    /// A code whose site is `circuit`, `behavioural` or `signal`.
    circuit: bool = false,
    /// A code whose site is `result`.
    result: bool = false,
    /// A distribution call.
    draws: bool = false,
    /// A `ucall`.
    calls: bool = false,
};

/// How a NaN operand is treated: `ieee` as IEEE 754 treats it (a comparison
/// with NaN is false, `select` ignores the branch it does not pick,
/// pow(NaN, 0) is 1); `strict` makes every op with a NaN operand NaN.
pub const Mode = enum(u1) { ieee, strict };

/// The environment of a tape that reads nothing: every leaf is NaN and a
/// distribution call is its nominal, the first argument.
pub const Nominal = struct {
    /// NaN for every leaf.
    pub fn leaf(_: Nominal, op: Op, index: usize) f64 {
        assert(facts.get(op.code).shape == .leaf);
        assert(op.code != .num);
        _ = index;
        return std.math.nan(f64);
    }

    /// The nominal value, `args[0]`.
    pub fn draw(_: Nominal, index: usize, code: Code, args: []const f64) f64 {
        assert(facts.get(code).draws);
        assert(args.len >= 2);
        _ = index;
        return args[0];
    }
};

/// The language's function names. `log` is `ln`; `pow` and `pwr` are the
/// real and the signed power.
const spellings = std.StaticStringMap(Code).initComptime(.{
    .{ "sqrt", .sqrt },   .{ "exp", .exp },     .{ "ln", .ln },         .{ "log", .ln },
    .{ "log10", .log10 }, .{ "abs", .abs },     .{ "floor", .floor },   .{ "ceil", .ceil },
    .{ "min", .min },     .{ "max", .max },     .{ "pow", .pow_real },  .{ "pwr", .pow_sgn },
    .{ "sin", .sin },     .{ "cos", .cos },     .{ "tan", .tan },       .{ "atan", .atan },
    .{ "tanh", .tanh },   .{ "sinh", .sinh },   .{ "cosh", .cosh },     .{ "asin", .asin },
    .{ "acos", .acos },   .{ "asinh", .asinh }, .{ "acosh", .acosh },   .{ "atanh", .atanh },
    .{ "sgn", .sgn },     .{ "nint", .nint },   .{ "sqr", .sqr },       .{ "int", .int },
    .{ "idiv", .idiv },   .{ "mod", .mod },     .{ "agauss", .agauss }, .{ "gauss", .gauss },
    .{ "aunif", .aunif }, .{ "unif", .unif },   .{ "limit", .limit },   .{ "pwl", .pwl },
    .{ "ddt", .ddt },     .{ "u", .u },         .{ "uramp", .uramp },   .{ "u2", .u2 },
    .{ "eq0", .eq0 },     .{ "ne0", .ne0 },     .{ "gt0", .gt0 },       .{ "lt0", .lt0 },
    .{ "ge0", .ge0 },     .{ "le0", .le0 },
});

comptime {
    // A tape row is a one-byte code and two u32 operands.
    assert(@sizeOf(Code) == 1);
    assert(@sizeOf(Op) == 12);
    assert(@sizeOf(Reads) == 1);
    assert(@sizeOf(Span) == 8);
}

/// The code a function name of the language spells, lower case as the
/// language writes it; null for any other word (a user function, a probe,
/// a name in another case).
pub fn fromName(text: []const u8) ?Code {
    const got = spellings.get(text);
    if (got) |code| {
        assert(facts.get(code).shape != .leaf);
        assert(code != .ucall and code != .table and code != .pow_abs);
    }
    return got;
}

/// How many values `op` pops. Asserts that a code of fixed shape carries
/// no count the shape contradicts.
pub fn pops(op: Op) u32 {
    const n: u32 = switch (facts.get(op.code).shape) {
        .leaf => 0,
        .unary => 1,
        .binary => 2,
        .ternary => 3,
        .variadic => op.b,
    };
    assert(n == op.b or facts.get(op.code).shape != .variadic);
    assert(n <= 3 or facts.get(op.code).shape == .variadic);
    return n;
}

/// Whether a call of `code` may be written with `argc` arguments: the
/// shape's count, and for `pwl` an odd count of at least 5, for `table` an
/// even count of at least 6, for `ucall` any count. False for a leaf.
pub fn argsOk(code: Code, argc: u32) bool {
    const shape = facts.get(code).shape;
    assert(@backingInt(shape) <= @backingInt(Shape.variadic));
    const ok = switch (shape) {
        .leaf => false,
        .unary => argc == 1,
        .binary => argc == 2,
        .ternary => argc == 3,
        .variadic => switch (code) {
            .pwl => argc >= 5 and argc % 2 == 1,
            .table => argc >= 6 and argc % 2 == 0,
            else => true,
        },
    };
    assert(!ok or shape != .leaf);
    return ok;
}

/// The deepest the value stack gets while `ops` runs; null when the tape is
/// malformed: empty, an op pops more than the stack holds, or it leaves
/// anything but one value. O(ops), no recursion.
pub fn depth(ops: []const Op) ?u32 {
    assert(ops.len <= none);
    var have: u64 = 0;
    var deepest: u64 = 0;
    for (ops) |op| {
        const n = pops(op);
        if (n > have) return null;
        have = have - n + 1;
        deepest = @max(deepest, have);
    }
    assert(deepest <= ops.len);
    return if (have == 1) @intCast(deepest) else null;
}

/// The first row of the subtree whose root is `ops[end]`. O(subtree size).
/// Asserts that `ops[0 .. end + 1]` holds that whole subtree.
pub fn subtreeStart(ops: []const Op, end: usize) usize {
    assert(end < ops.len);
    var need: u64 = 1;
    var at = end;
    // Walks back at most `end + 1` rows.
    while (true) : (at -= 1) {
        need = need - 1 + pops(ops[at]);
        if (need == 0) break;
        assert(at > 0);
    }
    assert(at <= end);
    return at;
}

/// The flags of everything `ops` reads. O(ops).
pub fn reads(ops: []const Op) Reads {
    assert(ops.len <= none);
    var r: Reads = .{};
    for (ops) |op| {
        const fact = facts.get(op.code);
        switch (op.code) {
            .param => r.params = true,
            .slot, .global => r.frame = true,
            .live => r.live = true,
            .temper => r.temper = true,
            .ucall => r.calls = true,
            else => {},
        }
        if (fact.site == .circuit or fact.site == .behavioural or fact.site == .signal) r.circuit = true;
        if (fact.site == .result) r.result = true;
        if (fact.draws) r.draws = true;
    }
    assert(ops.len != 0 or @as(u8, @bitCast(r)) == 0);
    return r;
}

/// The value of `ops` over the constant pool `consts`. `env` answers what
/// the tape cannot: `env.leaf(op, index) f64` for every leaf but `num`, and
/// `env.draw(index, code, args) f64` for every distribution call, `index`
/// being the op's row in `ops`. `stack` is scratch the caller owns; it needs
/// `depth(ops)` entries. Never fails and never allocates: a malformed tape
/// (see `depth`), a constant row past `consts` and a `stack` too short all
/// give NaN. `pwl`, `table`, `ddt` and `ucall` pop their arguments and give
/// NaN: the host does not evaluate them. O(ops), no recursion.
pub fn eval(comptime mode: Mode, ops: []const Op, consts: []const f64, env: anytype, stack: []f64) f64 {
    const nan = std.math.nan(f64);
    assert(ops.len <= none);
    var top: usize = 0;
    for (ops, 0..) |op, index| {
        const n: usize = pops(op);
        if (n > top) return nan;
        const args = stack[top - n .. top];
        top -= n;
        if (top == stack.len) return nan;
        const fact = facts.get(op.code);
        var value: f64 = undefined;
        if (mode == .strict and anyNan(args)) {
            value = nan;
        } else if (fact.shape == .leaf) {
            if (op.code == .num) {
                if (op.a >= consts.len) return nan;
                value = consts[op.a];
            } else value = env.leaf(op, index);
        } else if (fact.draws) {
            value = env.draw(index, op.code, args);
        } else value = apply(op.code, args);
        stack[top] = value;
        top += 1;
    }
    assert(top <= stack.len);
    return if (top == 1) stack[0] else nan;
}

/// The value of the operator or function `code` over `args` in IEEE
/// arithmetic: the kernel `eval` runs for one op, exported for an
/// evaluator that applies a code lane by lane and must give `eval`'s bits.
/// Asserts that `code` is no leaf and no distribution, and that `args`
/// holds the code's operand count. A variadic code gives NaN.
pub fn applyScalar(code: Code, args: []const f64) f64 {
    assert(facts.get(code).shape != .leaf);
    assert(!facts.get(code).draws);
    return apply(code, args);
}

// ---- private ----

fn anyNan(args: []const f64) bool {
    assert(args.len <= none);
    var found = false;
    for (args) |x| found = found or std.math.isNan(x);
    assert(args.len != 0 or !found);
    return found;
}

fn bool01(b: bool) f64 {
    const x: f64 = @floatFromInt(@intFromBool(b));
    assert(x == 0 or x == 1);
    assert((x == 1) == b);
    return x;
}

/// The value of an operator or a function of `code` over `args`, in IEEE
/// arithmetic. Asserts `args` has the code's operand count.
fn apply(code: Code, args: []const f64) f64 {
    const fact = facts.get(code);
    assert(fact.shape != .leaf and !fact.draws);
    assert(fact.shape == .variadic or args.len == @backingInt(fact.shape));
    const nan = std.math.nan(f64);
    if (fact.shape == .variadic) return nan;
    const x = args[0];
    const y = if (args.len > 1) args[1] else 0;
    return switch (code) {
        .neg => -x,
        .not => bool01(x == 0),
        .add => x + y,
        .sub => x - y,
        .mul => x * y,
        .div => x / y,
        .mod => x - y * @trunc(x / y),
        .idiv => @trunc(@abs(x / y)),
        .pow_real => std.math.pow(f64, x, y),
        .pow_abs => std.math.pow(f64, @abs(x), y),
        .pow_sgn => if (x < 0) -std.math.pow(f64, -x, y) else std.math.pow(f64, x, y),
        .lt => bool01(x < y),
        .le => bool01(x <= y),
        .gt => bool01(x > y),
        .ge => bool01(x >= y),
        .eq => bool01(x == y),
        .ne => bool01(x != y),
        .land => bool01(x != 0 and y != 0),
        .lor => bool01(x != 0 or y != 0),
        .select => if (x != 0) y else args[2],
        .sqrt => @sqrt(x),
        .exp => @exp(x),
        .ln => @log(x),
        .log10 => @log10(x),
        .abs => @abs(x),
        .floor => @floor(x),
        .ceil => @ceil(x),
        .sin => @sin(x),
        .cos => @cos(x),
        .tan => @tan(x),
        .atan => std.math.atan(x),
        .tanh => std.math.tanh(x),
        .sinh => std.math.sinh(x),
        .cosh => std.math.cosh(x),
        .asin => std.math.asin(x),
        .acos => std.math.acos(x),
        .asinh => std.math.asinh(x),
        .acosh => std.math.acosh(x),
        .atanh => std.math.atanh(x),
        .sgn => std.math.sign(x),
        .nint => roundHalfEven(x),
        .sqr => x * x,
        .int => @trunc(x),
        .min => if (std.math.isNan(x) or std.math.isNan(y)) nan else @min(x, y),
        .max => if (std.math.isNan(x) or std.math.isNan(y)) nan else @max(x, y),
        .u => if (x > 0) 1 else if (x == 0) 0.5 else 0,
        .uramp => if (x > 0) x else 0,
        .u2 => if (x >= 1) 1 else if (x > 0) x else 0,
        .eq0 => bool01(x == 0),
        .ne0 => bool01(x != 0),
        .gt0 => bool01(x > 0),
        .lt0 => bool01(x < 0),
        .ge0 => bool01(x >= 0),
        .le0 => bool01(x <= 0),
        .ddt => nan,
        .num, .param, .slot, .global, .live, .result, .column, .scale, .soa_count, .v, .i, .op, .time, .temper, .hertz => unreachable,
        .agauss, .gauss, .aunif, .unif, .limit => unreachable,
        .pwl, .table, .ucall => unreachable,
    };
}

/// To the nearest integer, a half to the even one; a zero keeps `x`'s sign.
fn roundHalfEven(x: f64) f64 {
    const r = @round(x);
    if (@abs(x - @trunc(x)) != 0.5) return r;
    const even = if (@mod(r, 2) == 0) r else r - std.math.sign(x);
    assert(@mod(even, 2) == 0);
    assert(@abs(even - x) == 0.5);
    return std.math.copysign(even, x);
}

test {
    _ = @import("tests/expr.zig");
}
