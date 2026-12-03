//! Tests of `bsource_tape`: the lowering from `core.expr` to the bsource
//! opcodes, the cut and the tapes. Oracles: models/bsource.va's opcode
//! table and interpreter (lines 16-25, 117-262), the expected codes
//! written as its integer literals, never through `Code`; `interp` below,
//! a scalar interpreter transcribed from those lines and independent of
//! the lowering, in a differential test against `core.expr.eval` (D1) and
//! a metamorphic test of `cut` (M1); the legacy algorithm of
//! src/frontend/Circuit/bsrc_tape.zig by hand (`cut`, `tapeOf`, `table`);
//! `std.testing.checkAllAllocationFailures` (O1). Inputs are `core.expr`
//! rows whose `v` probe keys are 10, 11, ...; a key becomes control c in
//! first-read order.
//!
//! Contents:
//! - `Env.leaf`, `Env.draw`: public for `core.expr.eval`, the leaves and draws D1 reads

const std = @import("std");
const core = @import("core");
const bt = @import("bsource_tape.zig");
const testing = std.testing;
const E = core.expr;

/// The time and temperature (°C) every evaluation here reads.
const time_s: f64 = 1.5;
const temper_c: f64 = 27;

/// A `core.expr` tape written by hand.
const Tb = struct {
    ops: [1024]E.Op = undefined,
    consts: [512]f64 = undefined,
    n: usize = 0,
    nc: usize = 0,

    fn row(t: *Tb, code: E.Code, a: u32, b: u32) *Tb {
        t.ops[t.n] = .{ .code = code, .a = a, .b = b };
        t.n += 1;
        return t;
    }
    fn v(t: *Tb, key: u32) *Tb {
        return t.row(.v, key, E.none);
    }
    fn vd(t: *Tb, a: u32, b: u32) *Tb {
        return t.row(.v, a, b);
    }
    fn num(t: *Tb, x: f64) *Tb {
        t.consts[t.nc] = x;
        t.nc += 1;
        return t.row(.num, @intCast(t.nc - 1), 0);
    }
    fn op(t: *Tb, code: E.Code) *Tb {
        return t.row(code, 0, 0);
    }
    fn call(t: *Tb, code: E.Code, argc: u32) *Tb {
        return t.row(code, 0, argc);
    }
    fn lower(t: *const Tb, gpa: std.mem.Allocator) bt.Error!bt.Prog {
        return bt.lower(gpa, t.ops[0..t.n], t.consts[0..t.nc]);
    }
};

/// The leaves of a `core.expr` tape: key k's voltage is `vals[k]`.
const Env = struct {
    vals: []const f64,

    pub fn leaf(e: Env, o: E.Op, index: usize) f64 {
        _ = index;
        return switch (o.code) {
            .v => if (o.b == E.none) e.vals[o.a] else e.vals[o.a] - e.vals[o.b],
            .time => time_s,
            .temper => temper_c,
            else => unreachable,
        };
    }
    pub fn draw(_: Env, index: usize, code: E.Code, args: []const f64) f64 {
        _ = index;
        _ = code;
        return args[0];
    }
};

const unaries = [_]E.Code{ .neg, .not, .sqrt, .exp, .ln, .log10, .abs, .floor, .ceil, .sin, .cos, .tan, .atan, .tanh, .sinh, .cosh, .asin, .acos, .asinh, .acosh, .atanh, .sgn, .nint };
const binaries = [_]E.Code{ .add, .sub, .mul, .div, .lt, .le, .gt, .ge, .eq, .ne, .land, .lor, .min, .max };

// ---- private ----

/// bsource.va lines 121-262 over `code`, `a`, `b`, `consts`: `v` reads
/// `vc[a]`, `ddt` 0 (no slot rows: the DC value). Transcribed op by op,
/// the stack as `st`, `sp` as there; uncapped, so it runs a `Prog` too.
fn interp(code: []const u8, a: []const u32, b: []const u32, consts: []const f64, vc: []const f64) f64 {
    var st: [256]f64 = undefined;
    var sp: usize = 0;
    for (code, a, b) |c, oa, ob| {
        switch (c) {
            0, 1, 2, 35, 36 => {
                st[sp] = switch (c) {
                    0 => consts[oa],
                    1 => vc[oa],
                    2 => vc[oa] - vc[ob],
                    35 => time_s,
                    else => temper_c,
                };
                sp += 1;
            },
            20 => {
                sp -= 2;
                st[sp - 1] = if (st[sp - 1] != 0.0) st[sp] else st[sp + 1];
            },
            5, 6, 7, 8, 11, 12, 13, 14, 15, 16, 17, 18, 19, 23, 24, 43 => {
                sp -= 1;
                const x = st[sp - 1];
                const y = st[sp];
                st[sp - 1] = switch (c) {
                    5 => x + y,
                    6 => x - y,
                    7 => x * y,
                    8 => x / (y + (if (y >= 0.0) @as(f64, 1e-32) else -1e-32)),
                    11 => std.math.pow(f64, if (x < 0.0) -x else x, y),
                    12 => b01(x < y),
                    13 => b01(y < x),
                    14 => b01(x <= y),
                    15 => b01(y <= x),
                    16 => b01(x == y),
                    17 => 1 - b01(x == y),
                    18 => b01(x != 0.0 and y != 0.0),
                    19 => b01(x != 0.0 or y != 0.0),
                    43 => if (x < 0.0) -std.math.pow(f64, -x, y) else std.math.pow(f64, x, y),
                    23 => if (x <= y) x else y,
                    else => if (y <= x) x else y,
                };
            },
            else => st[sp - 1] = unary(c, oa, ob, consts, st[sp - 1]),
        }
    }
    return if (sp == 0) 0 else st[0];
}

/// bsource.va's one-operand ops (lines 163-260) on `x`.
fn unary(c: u8, oa: u32, ob: u32, consts: []const f64, x: f64) f64 {
    return switch (c) {
        3 => -x,
        4 => b01(x == 0.0),
        9 => blk: {
            if (oa == 0) break :blk 1.0;
            var r = x;
            for (1..oa) |_| r = x * r;
            break :blk r;
        },
        10 => std.math.pow(f64, if (x < 0.0) -x else x, consts[oa]),
        21 => @sqrt(x),
        22 => if (x < 0.0) -x else x,
        25 => @exp(x),
        26 => if (x == 0.0) -1e99 else @log(x),
        27 => if (x == 0.0) -1e99 else @log(x) * 0.4342944819032518,
        41 => if (x > 0.0) 1.0 else if (x < 0.0) -1.0 else 0.0,
        42 => std.math.cosh(x),
        44 => std.math.sinh(x),
        45 => std.math.asin(x),
        46 => std.math.acos(x),
        47 => std.math.asinh(x),
        48 => std.math.acosh(x),
        49 => std.math.atanh(x),
        28 => @sin(x),
        29 => @cos(x),
        30 => @sin(x) / @cos(x),
        31 => std.math.atan(x),
        32 => std.math.tanh(x),
        33 => @floor(x),
        34 => @ceil(x),
        39 => blk: {
            var r = @floor(x);
            if (x - r > 0.5 or (x - r == 0.5 and r - 2.0 * @floor(0.5 * r) != 0.0)) r = r + 1.0;
            break :blk r;
        },
        40 => 0,
        37, 38 => table(c, oa, ob, consts, x),
        else => unreachable,
    };
}

/// bsource.va lines 232-259: the table at `consts[at]`, `np` points.
fn table(c: u8, at: u32, np: u32, k: []const f64, x: f64) f64 {
    var j: usize = 0;
    while (j + 1 < np and x >= 0.5 * (k[at + 1 + 2 * j] + k[at + 3 + 2 * j])) j += 1;
    const xi = k[at + 1 + 2 * j];
    const yi = k[at + 2 + 2 * j];
    var lower = if (j == 0) 0.0 else (yi - k[at + 2 * j]) / (xi - k[at + 2 * j - 1]);
    var upper = if (j + 1 == np) 0.0 else (k[at + 4 + 2 * j] - yi) / (k[at + 3 + 2 * j] - xi);
    if (c == 38 and j == 0) lower = upper;
    if (c == 38 and j + 1 == np) upper = lower;
    const seg_lo = if (j == 0) k[at + 3] - xi else xi - k[at + 2 * j - 1];
    const seg_hi = if (j + 1 == np) seg_lo else k[at + 3 + 2 * j] - xi;
    const d = k[at] * @min(seg_lo, seg_hi);
    const u = x - xi;
    if (u < -d) return yi + lower * u;
    if (u >= d) return yi + upper * u;
    const w = u - d;
    return yi + upper * u + (upper - lower) / (4.0 * d) * w * w;
}

fn b01(x: bool) f64 {
    return if (x) 1.0 else 0.0;
}

/// `interp` of tape `t`, control c reading `vals[t.probes[c]]`.
fn runTape(t: bt.Tape, vals: []const f64) f64 {
    var a: [bt.cap.ops]u32 = undefined;
    var b: [bt.cap.ops]u32 = undefined;
    for (t.a[0..t.n_ops], t.b[0..t.n_ops], a[0..t.n_ops], b[0..t.n_ops]) |x, y, *ox, *oy| {
        ox.* = x;
        oy.* = y;
    }
    var vc: [bt.cap.probes]f64 = @splat(0);
    for (t.probes[0..t.n_probes], vc[0..t.n_probes]) |key, *out| out.* = vals[key];
    return interp(t.code[0..t.n_ops], a[0..t.n_ops], b[0..t.n_ops], t.consts[0..t.n_consts], &vc);
}

/// `interp` of a whole program, uncapped, `v` reading `vals[key]`.
fn runProg(p: *const bt.Prog, vals: []const f64) f64 {
    var code: [bt.cap.prog_ops]u8 = undefined;
    var a: [bt.cap.prog_ops]u32 = undefined;
    var b: [bt.cap.prog_ops]u32 = undefined;
    const n = p.ins.items.len;
    for (p.ins.items, code[0..n], a[0..n], b[0..n]) |in, *c, *x, *y| {
        c.* = @backingInt(in.code);
        x.* = in.a;
        y.* = in.b;
    }
    return interp(code[0..n], a[0..n], b[0..n], p.consts.items, vals);
}

/// The one tape of `t`'s program, which fits one bsource.
fn tapeOne(t: *const Tb) !bt.Tape {
    var p = try t.lower(testing.allocator);
    defer p.deinit(testing.allocator);
    try testing.expect(bt.cut(&p) == null);
    return bt.tapeOf(&p, 0, @intCast(p.ins.items.len));
}

fn expectCodes(t: bt.Tape, code: []const u8, a: []const u8, consts: []const f64) !void {
    try testing.expectEqualSlices(u8, code, t.code[0..t.n_ops]);
    if (a.len != 0) try testing.expectEqualSlices(u8, a, t.a[0..t.n_ops]);
    try testing.expectEqualSlices(f64, consts, t.consts[0..t.n_consts]);
}

/// Equal within the oracle's accuracy: both NaN, equal infinities, or a
/// relative difference of at most 1e-12 (spec E6b-2 D1).
fn agree(x: f64, y: f64) bool {
    if (std.math.isNan(x) or std.math.isNan(y)) return std.math.isNan(x) and std.math.isNan(y);
    if (std.math.isInf(x) or std.math.isInf(y)) return x == y;
    return @abs(x - y) <= 1e-12 * @max(@abs(x), @abs(y));
}

/// Lowers `t`, then checks `interp` of its tape against `core.expr.eval`
/// at `vals`; returns false (printing the case) on a difference.
fn differ(t: *const Tb, vals: []const f64) !bool {
    var p = try t.lower(testing.allocator);
    defer p.deinit(testing.allocator);
    const got = runTape(bt.tapeOf(&p, 0, @intCast(p.ins.items.len)), vals);
    var stack: [16]f64 = undefined;
    const want = E.eval(.ieee, t.ops[0..t.n], t.consts[0..t.nc], Env{ .vals = vals }, &stack);
    if (agree(got, want)) return false;
    std.debug.print("D1: {s} at v10={e} v11={e} v12={e}: bsource {e}, core.expr {e}\n", .{ @tagName(t.ops[t.n - 1].code), vals[10], vals[11], vals[12], got, want });
    return true;
}

/// The operands of D1: ten fixed values, then fifty draws in [-4, 4].
fn operands() [60]f64 {
    var out: [60]f64 = undefined;
    @memcpy(out[0..10], &[_]f64{ -2.5, -2, -1, -0.5, -0.0, 0, 0.5, 1, 2, 3 });
    var prng = std.Random.DefaultPrng.init(0x6b2);
    for (out[10..]) |*x| x.* = prng.random().float(f64) * 8 - 4;
    return out;
}

/// Bsource.va follows ngspice on purpose here, so D1 leaves the case out:
/// `div` by ±0 (PTdivide's 1e-32), `ln`, `log10` at ±0 (PTlog's -1e99),
/// and |x|^y at x = -0 under a negative odd integer y: bsource.va's |x|
/// keeps -0 (`pow` :146, `abs` :178, its header: "abs keeps -0"), so
/// pow(-0, y) is -inf where `core.expr` takes |-0| = +0 and gives +inf.
fn excluded(code: E.Code, x: f64, y: f64) bool {
    return switch (code) {
        .div => y == 0,
        .ln, .log10 => x == 0,
        .pow_abs, .pow_real => x == 0 and std.math.signbit(x) and y < 0 and @mod(y, 2) == 1,
        else => false,
    };
}

/// `table(v10, 0.1, (i, i) for i in 0..n)`.
fn ramp(t: *Tb, n: u32) void {
    _ = t.v(10).num(0.1);
    for (0..n) |i| _ = t.num(@floatFromInt(i)).num(@floatFromInt(i));
    _ = t.call(.table, 2 + 2 * n);
}

/// (i, i) for i in lo..hi, flat.
fn pairsOf(comptime lo: u32, comptime hi: u32) [2 * (hi - lo)]f64 {
    var out: [2 * (hi - lo)]f64 = undefined;
    for (lo..hi, 0..) |i, k| {
        out[2 * k] = @floatFromInt(i);
        out[2 * k + 1] = @floatFromInt(i);
    }
    return out;
}

/// Cuts `p` until it fits, each piece's output key 100, 101, ...; checks
/// that the main, with each piece's key bound to the piece's value (pieces
/// in cut order), gives the uncut program's value bitwise.
fn expectCutsAgree(p: *bt.Prog, vals: []f64) !void {
    const whole = runProg(p, vals);
    var key: u32 = 100;
    for (0..p.ins.items.len + 1) |_| {
        const r = bt.cut(p) orelse break;
        vals[key] = runTape(bt.tapeOf(p, r.start, r.end), vals);
        try p.replace(testing.allocator, r.start, r.end, key);
        key += 1;
    } else unreachable;
    try testing.expect(key > 100);
    const main = runTape(bt.tapeOf(p, 0, @intCast(p.ins.items.len)), vals);
    try testing.expectEqual(@as(u64, @bitCast(whole)), @as(u64, @bitCast(main)));
}

/// `lower`, then the cut loop with `replace`, as `build` runs them.
fn lowerAndCut(gpa: std.mem.Allocator, t: *const Tb) !void {
    var p = try t.lower(gpa);
    defer p.deinit(gpa);
    var key: u32 = 100;
    for (0..p.ins.items.len + 1) |_| {
        const r = bt.cut(&p) orelse break;
        try p.replace(gpa, r.start, r.end, key);
        key += 1;
    } else unreachable;
}

test "T1: every code that maps one to one lands on bsource.va's number" {
    const want_unary = [_]u8{ 3, 4, 21, 25, 26, 27, 22, 33, 34, 28, 29, 30, 31, 32, 44, 42, 45, 46, 47, 48, 49, 41, 39 };
    for (unaries, want_unary) |code, want| {
        var t: Tb = .{};
        _ = t.v(10).op(code);
        try expectCodes(try tapeOne(&t), &.{ 1, want }, &.{ 0, 0 }, &.{});
    }
    const want_binary = [_]u8{ 5, 6, 7, 8, 12, 14, 13, 15, 16, 17, 18, 19, 23, 24 };
    for (binaries, want_binary) |code, want| {
        var t: Tb = .{};
        _ = t.v(10).v(11).op(code);
        try expectCodes(try tapeOne(&t), &.{ 1, 1, want }, &.{ 0, 1, 0 }, &.{});
    }
    var s: Tb = .{};
    _ = s.v(10).v(11).v(12).op(.select);
    try expectCodes(try tapeOne(&s), &.{ 1, 1, 1, 20 }, &.{ 0, 1, 2, 0 }, &.{});
    for ([_]E.Code{ .time, .temper }, [_]u8{ 35, 36 }) |code, want| {
        var t: Tb = .{};
        _ = t.op(code);
        try expectCodes(try tapeOne(&t), &.{want}, &.{0}, &.{});
    }
}

test "T2: a real power lowers by its exponent's kind, sign-correct" {
    const Case = struct { base: enum { v10, abs, two, minus_two }, e: ?f64, code: []const u8, a: []const u8 = &.{}, consts: []const f64 = &.{} };
    for ([_]Case{
        .{ .base = .v10, .e = 3, .code = &.{ 1, 9 }, .a = &.{ 0, 3 } },
        .{ .base = .v10, .e = -3, .code = &.{ 1, 0, 43 }, .consts = &.{-3} },
        .{ .base = .v10, .e = -2, .code = &.{ 1, 10 }, .a = &.{ 0, 0 }, .consts = &.{-2} },
        .{ .base = .v10, .e = 257, .code = &.{ 1, 0, 43 }, .consts = &.{257} },
        .{ .base = .v10, .e = 256, .code = &.{ 1, 10 }, .consts = &.{256} },
        .{ .base = .v10, .e = 2.5, .code = &.{ 1, 0, 12, 0, 21, 1, 10, 20 }, .a = &.{ 0, 0, 0, 1, 0, 0, 2, 0 }, .consts = &.{ 0, -1, 2.5 } },
        .{ .base = .abs, .e = 2.5, .code = &.{ 1, 22, 10 }, .consts = &.{2.5} },
        .{ .base = .two, .e = null, .code = &.{ 0, 1, 11 }, .consts = &.{2} },
        .{ .base = .abs, .e = null, .code = &.{ 1, 22, 1, 11 }, .a = &.{ 0, 0, 1, 0 } },
    }) |case| {
        var t: Tb = .{};
        switch (case.base) {
            .v10 => _ = t.v(10),
            .abs => _ = t.v(10).op(.abs),
            .two => _ = t.num(2),
            .minus_two => _ = t.num(-2),
        }
        if (case.e) |e| _ = t.num(e) else _ = t.v(if (case.base == .two) 10 else 11);
        _ = t.op(.pow_real);
        try expectCodes(try tapeOne(&t), case.code, case.a, case.consts);
    }
    for ([_]bool{ false, true }) |minus_two| {
        var t: Tb = .{};
        if (minus_two) _ = t.num(-2).v(10).op(.pow_real) else _ = t.v(10).v(11).op(.pow_real);
        try testing.expectError(error.NotExpressible, t.lower(testing.allocator));
    }
    var q: Tb = .{};
    _ = q.v(10).op(.sqr);
    try expectCodes(try tapeOne(&q), &.{ 1, 9 }, &.{ 0, 2 }, &.{});
    var w: Tb = .{};
    _ = w.v(10).num(3).op(.pow_sgn);
    try expectCodes(try tapeOne(&w), &.{ 1, 0, 43 }, &.{}, &.{3});
    // By hand (bsource.va:157, :176): x = -2 under -3 is -(2^-3) = -0.125,
    // under -2 is |-2|^-2 = 0.25; the guard takes sqrt(-1) = NaN at -2 and
    // gives 4^2.5 = 32 at 4.
    var vals: [11]f64 = @splat(0);
    for ([_]f64{ -3, -2, 2.5, 2.5 }, [_]f64{ -2, -2, -2, 4 }, [_]f64{ -0.125, 0.25, std.math.nan(f64), 32 }) |e, x, want| {
        var t: Tb = .{};
        _ = t.v(10).num(e).op(.pow_real);
        vals[10] = x;
        const got = runTape(try tapeOne(&t), &vals);
        if (std.math.isNan(want)) try testing.expect(std.math.isNan(got)) else try testing.expectEqual(want, got);
    }
}

test "T3: u, uramp, u2 and gt0 by their rows; u is 0, 0.5, 1 below, at, above 0" {
    var u: Tb = .{};
    _ = u.v(10).op(.u);
    const tu = try tapeOne(&u);
    try expectCodes(tu, &.{ 1, 41, 0, 5, 0, 7 }, &.{}, &.{ 1, 0.5 });
    var vals: [11]f64 = @splat(0);
    for ([_]f64{ -2, 0, 3 }, [_]f64{ 0, 0.5, 1 }) |x, want| {
        vals[10] = x;
        try testing.expectEqual(want, runTape(tu, &vals));
    }
    for ([_]E.Code{ .uramp, .u2, .gt0 }, [_][]const u8{ &.{ 1, 0, 24 }, &.{ 1, 0, 24, 0, 23 }, &.{ 1, 0, 13 } }, [_][]const f64{ &.{0}, &.{ 0, 1 }, &.{0} }) |code, want, consts| {
        var t: Tb = .{};
        _ = t.v(10).op(code);
        try expectCodes(try tapeOne(&t), want, &.{}, consts);
    }
}

test "T4: a table is opcode 37 with its width first" {
    var t: Tb = .{};
    _ = t.v(10).num(0.1).num(0).num(0).num(1).num(1).num(2).num(4).call(.table, 8);
    const tape = try tapeOne(&t);
    try expectCodes(tape, &.{ 1, 37 }, &.{ 0, 0 }, &.{ 0.1, 0, 0, 1, 1, 2, 4 });
    try testing.expectEqualSlices(u8, &.{ 0, 3 }, tape.b[0..2]);
}

test "T5: a pwl is opcode 38 with width 0; its x's ascend and its points are constants" {
    var t: Tb = .{};
    _ = t.v(10).num(0).num(0).num(1).num(1).call(.pwl, 5);
    const tape = try tapeOne(&t);
    try expectCodes(tape, &.{ 1, 38 }, &.{}, &.{ 0, 0, 0, 1, 1 });
    try testing.expectEqualSlices(u8, &.{ 0, 2 }, tape.b[0..2]);
    var d: Tb = .{};
    _ = d.v(10).num(1).num(0).num(0).num(1).call(.pwl, 5);
    try testing.expectError(error.NotAscending, d.lower(testing.allocator));
    var k: Tb = .{};
    _ = k.v(10).num(0).num(0).op(.temper).num(1).call(.pwl, 5);
    try testing.expectError(error.NotExpressible, k.lower(testing.allocator));
}

test "T6: nine controls cut one piece, the largest proper subtree that fits" {
    // v10 + v11 + ... + v18, left-assoc: 17 rows, 9 keys > 8. The inner sum
    // [0, 15) (8 v, 7 add, 8 keys) is the largest proper subtree that fits.
    var t: Tb = .{};
    _ = t.v(10);
    for (11..19) |k| _ = t.v(@intCast(k)).op(.add);
    var p = try t.lower(testing.allocator);
    defer p.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 17), p.ins.items.len);
    const r = bt.cut(&p).?;
    try testing.expectEqual(bt.Range{ .start = 0, .end = 15 }, r);
    const piece = bt.tapeOf(&p, r.start, r.end);
    try testing.expectEqual(@as(u8, 15), piece.n_ops);
    try testing.expectEqualSlices(u32, &.{ 10, 11, 12, 13, 14, 15, 16, 17 }, piece.probes[0..piece.n_probes]);
    try p.replace(testing.allocator, r.start, r.end, 100);
    try testing.expect(bt.cut(&p) == null);
    const main = bt.tapeOf(&p, 0, @intCast(p.ins.items.len));
    try expectCodes(main, &.{ 1, 1, 5 }, &.{ 0, 1, 0 }, &.{});
    try testing.expectEqualSlices(u32, &.{ 100, 18 }, main.probes[0..main.n_probes]);
}

test "T7: sixteen pairs split at k = 7; the cut takes the left table" {
    // k = 16/2 - 1 = 7, mid (7 + 8)/2 = 7.5; halves 0..8 and 7..15, nine
    // points each, 19 consts each: 1 + 19 + 19 = 39 > 32. Candidates [0,3)
    // 4, [3,5) 2 + 19, [5,7) 21: the earliest of the largest, [3, 5).
    var t: Tb = .{};
    ramp(&t, 16);
    var p = try t.lower(testing.allocator);
    defer p.deinit(testing.allocator);
    const codes = [_]bt.Code{ .v, .num, .lt, .v, .pwl, .v, .pwl, .sel };
    try testing.expectEqual(codes.len, p.ins.items.len);
    for (codes, p.ins.items) |c, in| try testing.expectEqual(c, in.code);
    const r = bt.cut(&p).?;
    try testing.expectEqual(bt.Range{ .start = 3, .end = 5 }, r);
    const piece = bt.tapeOf(&p, r.start, r.end);
    try expectCodes(piece, &.{ 1, 37 }, &.{ 0, 0 }, &([_]f64{0.1} ++ pairsOf(0, 9)));
    try testing.expectEqual(@as(u8, 9), piece.b[1]);
    try p.replace(testing.allocator, r.start, r.end, 100);
    try testing.expect(bt.cut(&p) == null);
    const main = bt.tapeOf(&p, 0, @intCast(p.ins.items.len));
    try expectCodes(main, &.{ 1, 0, 12, 1, 1, 37, 20 }, &.{}, &([_]f64{ 7.5, 0.1 } ++ pairsOf(7, 16)));
    try testing.expectEqualSlices(u32, &.{ 10, 100 }, main.probes[0..main.n_probes]);
}

test "T8: each ddt takes the next slot" {
    var t: Tb = .{};
    _ = t.v(10).op(.ddt).v(11).op(.ddt).op(.add);
    const tape = try tapeOne(&t);
    try expectCodes(tape, &.{ 1, 40, 1, 40, 5 }, &.{ 0, 0, 1, 1, 0 }, &.{});
    try testing.expectEqual(@as(u8, 2), tape.n_ddt);
}

test "T9: mod, idiv, int and a distribution over the circuit are not expressible" {
    var cases: [5]Tb = @splat(.{});
    _ = cases[0].v(10).v(11).op(.mod);
    _ = cases[1].v(10).v(11).op(.idiv);
    _ = cases[2].v(10).op(.int);
    _ = cases[3].v(10).num(1).op(.limit);
    _ = cases[4].v(10).num(0.1).num(3).op(.agauss);
    for (&cases) |*t| try testing.expectError(error.NotExpressible, t.lower(testing.allocator));
}

test "T10: a differential v is vd over two controls" {
    var t: Tb = .{};
    _ = t.vd(10, 11);
    const tape = try tapeOne(&t);
    try expectCodes(tape, &.{2}, &.{0}, &.{});
    try testing.expectEqual(@as(u8, 1), tape.b[0]);
    try testing.expectEqual(@as(u8, 2), tape.n_probes);
    // c0 reads key 10, c1 key 11: a dropped b would read key 0.
    try testing.expectEqualSlices(u32, &.{ 10, 11 }, tape.probes[0..2]);
}

test "T11: a program past cap.prog_ops is refused" {
    // 200 points over a 199-row x: every half copies x, past 1024 rows.
    var t: Tb = .{};
    _ = t.v(10);
    for (11..110) |k| _ = t.v(@intCast(k)).op(.add);
    _ = t.num(0.1);
    for (0..200) |i| _ = t.num(@floatFromInt(i)).num(0);
    _ = t.call(.table, 2 + 2 * 200);
    try testing.expectError(error.NotExpressible, t.lower(testing.allocator));
}

test "D1: every lowerable code agrees with core.expr.eval through the interpreter" {
    // Not bitwise: bsource.va's tan is sin/cos (:205), log10 ln·0.434...
    // (:183), powi e - 1 multiplications (:169-175, at most 254 roundings,
    // 2.8e-14 relative); each differs by rounding only.
    const x = operands();
    var vals: [13]f64 = @splat(0);
    var bad: u32 = 0;
    for (unaries ++ [_]E.Code{ .u, .uramp, .u2, .eq0, .ne0, .gt0, .lt0, .ge0, .le0, .sqr }) |code| for (x) |a| {
        if (excluded(code, a, 0)) continue;
        var t: Tb = .{};
        _ = t.v(10).op(code);
        vals[10] = a;
        bad += @intFromBool(try differ(&t, &vals));
    };
    var prng = std.Random.DefaultPrng.init(0x6b2 + 1);
    for (binaries ++ [_]E.Code{ .pow_abs, .pow_sgn }) |code| for (0..150) |k| {
        const a = if (k < 100) x[k / 10] else x[10 + prng.random().uintLessThan(usize, 50)];
        const b = if (k < 100) x[k % 10] else x[10 + prng.random().uintLessThan(usize, 50)];
        if (excluded(code, a, b)) continue;
        var t: Tb = .{};
        _ = t.v(10).v(11).op(code);
        vals[10] = a;
        vals[11] = b;
        bad += @intFromBool(try differ(&t, &vals));
    };
    for (0..1000) |k| {
        var t: Tb = .{};
        _ = t.v(10).v(11).v(12).op(.select);
        vals[10] = x[k / 100];
        vals[11] = x[k / 10 % 10];
        vals[12] = x[k % 10];
        bad += @intFromBool(try differ(&t, &vals));
    }
    for ([_]f64{ -3, -2, -1, 0, 1, 2, 3, 2.5, -0.5, 255, 256, 257 }) |e| for (x) |a| {
        var t: Tb = .{};
        _ = t.v(10).num(e).op(.pow_real);
        vals[10] = a;
        bad += @intFromBool(try differ(&t, &vals));
    };
    for (0..100) |k| for ([_]bool{ false, true }) |two| {
        var t: Tb = .{};
        if (two) _ = t.num(2).v(11).op(.pow_real) else _ = t.v(10).op(.abs).v(11).op(.pow_real);
        vals[10] = x[k / 10];
        vals[11] = x[k % 10];
        if (!two and excluded(.pow_real, vals[10], vals[11])) continue;
        bad += @intFromBool(try differ(&t, &vals));
    };
    for ([_]E.Code{ .time, .temper }) |code| {
        var t: Tb = .{};
        _ = t.op(code);
        bad += @intFromBool(try differ(&t, &vals));
    }
    for (0..100) |k| {
        var t: Tb = .{};
        _ = t.vd(10, 11);
        vals[10] = x[k / 10];
        vals[11] = x[k % 10];
        bad += @intFromBool(try differ(&t, &vals));
    }
    try testing.expectEqual(@as(u32, 0), bad);
    for ([_]E.Code{ .limit, .aunif, .unif }) |code| {
        var t: Tb = .{};
        _ = t.v(10).num(0.1).op(code);
        try testing.expectError(error.NotExpressible, t.lower(testing.allocator));
    }
    for ([_]E.Code{ .agauss, .gauss }) |code| {
        var t: Tb = .{};
        _ = t.v(10).num(0.1).num(3).op(code);
        try testing.expectError(error.NotExpressible, t.lower(testing.allocator));
    }
}

test "M1: a cut program gives the uncut program's value, bitwise" {
    var vals: [128]f64 = undefined;
    for (&vals, 0..) |*v, k| v.* = 0.37 * @as(f64, @floatFromInt(k)) - 3.1;
    var nine: Tb = .{};
    _ = nine.v(10);
    for (11..19) |k| _ = nine.v(@intCast(k)).op(.add);
    var sixteen: Tb = .{};
    ramp(&sixteen, 16);
    var forty: Tb = .{};
    _ = forty.v(10);
    for (1..40) |k| _ = forty.v(@intCast(10 + k % 12)).op(.add);
    for ([_]*const Tb{ &nine, &sixteen, &forty }) |t| {
        var p = try t.lower(testing.allocator);
        defer p.deinit(testing.allocator);
        try expectCutsAgree(&p, &vals);
    }
}

test "O1: an allocation failure while lowering or cutting is OutOfMemory, with nothing leaked" {
    var nine: Tb = .{};
    _ = nine.v(10);
    for (11..19) |k| _ = nine.v(@intCast(k)).op(.add);
    var sixteen: Tb = .{};
    ramp(&sixteen, 16);
    for ([_]*const Tb{ &nine, &sixteen }) |t| try testing.checkAllAllocationFailures(core.testing.fixed_growth, lowerAndCut, .{t});
}
