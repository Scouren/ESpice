//! The bsource lowering. In: one behavioural tape's `core.expr` rows, its
//! `v` rows' operands probe keys (matrix rows, `core.expr.none` for a
//! single-ended `v`) and no `i` row. Out: the opcode program
//! models/bsource.va interprets (`lower`), the largest subtree that fits
//! one bsource while the whole does not (`cut`), and a fitting range as the
//! bsource's arrays with its control ports (`tapeOf`). A program has no
//! size of its own: each cut subtree drives a fresh row the rest reads
//! (`Prog.replace`), so a split is the same equations with a row and a
//! branch more per piece. One forward pass with look-back, no recursion.
//! Cites: models/bsource.va lines 16-25 (the opcodes), 69-79 (p, n, c0..c7),
//! 91-97 (the arrays), 117-262 (the interpreter: `sel` 129-132, `pow` 146,
//! `pwr` 157, `powi` 169-175, `powc` 176, the tables 223-259); the legacy
//! algorithm src/frontend/Circuit/bsrc_tape.zig (`cut`, `tapeOf`, `table`,
//! `emitTable`), its oracle, never imported; docs/using/language.md
//! "Behavioural sources" and "Expressions".
//!
//! Contents:
//! - `pub const cap`: `ops`, `consts`, `probes`, `depth`, `ddt`, `pairs`, `prog_ops`
//! - `pub const Code = enum(u8)`
//! - `pub const Ins = struct`
//! - `pub const Prog = struct`: `deinit`, `replace`
//! - `pub const Tape = struct`
//! - `pub const Error`
//! - `pub const Range = struct`
//! - `pub fn lower(gpa: Allocator, ops: []const core.expr.Op, consts: []const f64) Error!Prog`
//! - `pub fn fits(p: *const Prog, start: u32, end: u32) bool`
//! - `pub fn cut(p: *const Prog) ?Range`
//! - `pub fn tapeOf(p: *const Prog, start: u32, end: u32) Tape`
//! - `pub fn arity(code: Code) u2`

const std = @import("std");
const core = @import("core");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const Op = core.expr.Op;

/// One bsource's capacities, its arrays in models/bsource.va, and the
/// lowering's own bound on a program.
pub const cap = struct {
    /// `op_code[0:63]`, `op_a`, `op_b`.
    pub const ops: u32 = 64;
    /// `consts[0:31]`.
    pub const consts: u32 = 32;
    /// Control ports c0..c7.
    pub const probes: u32 = 8;
    /// The interpreter's stack, `st[0:15]`.
    pub const depth: u32 = 16;
    /// The `ddt` slots of bsource_d and bsource_di, rows d0..d3.
    pub const ddt: u32 = 4;
    /// The most points one table op holds: its width and its pairs fill
    /// the pool. A longer table splits at a midpoint.
    pub const pairs: u32 = (consts - 1) / 2;
    /// The rows of one source's program before it is cut; a longer one is
    /// refused (a long table over a large x copies x into every half).
    pub const prog_ops: u32 = 1024;
};

/// bsource.va's opcodes, by its numbers (lines 16-25).
pub const Code = enum(u8) { num, v, vd, neg, not, add, sub, mul, div, powi, powc, pow, lt, gt, le, ge, eq, ne, @"and", @"or", sel, sqrt, abs, min, max, exp, ln, log10, sin, cos, tan, atan, tanh, floor, ceil, time, temper, pwl, pwlx, nint, ddt, sgn, cosh, pwr, sinh, asin, acos, asinh, acosh, atanh };

/// One instruction of a program. `num`, `powc`: `a` is a row of
/// `Prog.consts`. `v`: `a` is a probe key; `vd`: `a` and `b` are. `powi`:
/// `a` is the exponent. `pwl`, `pwlx`: `a` is the first row of the table's
/// block in `Prog.consts` (its width, then its pairs), `b` its point count.
/// `ddt`: none; `tapeOf` numbers the slots in written order.
pub const Ins = struct { code: Code, a: u32 = 0, b: u32 = 0 };

/// A source's expression as postfix instructions over a constant pool,
/// of any length up to `cap.prog_ops`. Free with `deinit`.
pub const Prog = struct {
    ins: std.ArrayList(Ins) = .empty,
    consts: std.ArrayList(f64) = .empty,

    /// Frees both columns.
    pub fn deinit(p: *Prog, gpa: Allocator) void {
        assert(p.ins.items.len <= p.ins.capacity);
        p.ins.deinit(gpa);
        p.consts.deinit(gpa);
        p.* = undefined;
    }

    /// Rows `start..end`, one subtree, become one `v` of `key`; the
    /// subtree's consts stay (unused) so later const indices hold.
    pub fn replace(p: *Prog, gpa: Allocator, start: u32, end: u32, key: u32) Allocator.Error!void {
        assert(start + 1 < end);
        assert(end <= p.ins.items.len);
        try p.ins.replaceRange(gpa, start, end - start, &.{.{ .code = .v, .a = key }});
    }
};

/// One bsource's arrays as `tapeOf` fills them: `n_ops` codes with their
/// operands (a port, a const row, an exponent, a point count, a slot),
/// `n_consts` constants, and per control port c the probe key it reads.
pub const Tape = struct {
    code: [cap.ops]u8 = @splat(0),
    a: [cap.ops]u8 = @splat(0),
    b: [cap.ops]u8 = @splat(0),
    consts: [cap.consts]f64 = @splat(0),
    probes: [cap.probes]u32 = @splat(0),
    n_ops: u8 = 0,
    n_consts: u8 = 0,
    n_probes: u8 = 0,
    n_ddt: u8 = 0,
};

/// `NotExpressible`: a code no bsource runs (`mod`, `idiv`, `int`, a
/// distribution that reads the circuit), a power with a non-constant
/// exponent over a base not provably ≥ 0, a table point that is no
/// constant, a program past `cap.prog_ops`. `NotAscending`: table x's
/// equal or descending.
pub const Error = error{ NotExpressible, NotAscending } || Allocator.Error;

/// Rows `start..end` of a program: one subtree.
pub const Range = struct { start: u32, end: u32 };

/// What a range needs of one tape.
const Size = struct { ops: u32 = 0, consts: u32 = 0, probes: u32 = 0, depth: u32 = 0, ddt: u32 = 0 };

/// A table's points `lo..hi` still to emit, or a `sel` (`lo == sel_mark`).
const Part = struct { lo: u32, hi: u32 };
const sel_mark = std.math.maxInt(u32);

comptime {
    assert(@sizeOf(Ins) == 12);
    assert(@typeInfo(Code).@"enum".field_names.len == 50);
    assert(cap.pairs == 15);
    assert(cap.ops <= std.math.maxInt(u8) + 1);
}

/// The program of `ops`, a well-formed tape over `consts` (section 2.1 of
/// spec E6b-2: one row at a time, each maybe reading back the program
/// emitted so far). Fails with `NotExpressible` or `NotAscending` (see
/// `Error`) and `OutOfMemory`, the program freed. The caller owns the
/// result (`Prog.deinit`).
pub fn lower(gpa: Allocator, ops: []const Op, consts: []const f64) Error!Prog {
    assert(ops.len > 0);
    assert(core.expr.depth(ops) != null);
    var p: Prog = .{};
    errdefer p.deinit(gpa);
    // Bound: one turn per input row. A run of `num` rows (a table's
    // points) is checked against the cap at the row that reads it.
    for (ops) |op| {
        try lowerRow(gpa, &p, op, consts);
        if (op.code != .num and p.ins.items.len > cap.prog_ops) return error.NotExpressible;
    }
    if (p.ins.items.len > cap.prog_ops) return error.NotExpressible;
    assert(p.ins.items.len >= 1);
    return p;
}

/// Whether rows `start..end` of `p`, one subtree, fit one bsource: at most
/// `cap.ops` ops, `cap.consts` consts, `cap.probes` distinct keys,
/// `cap.depth` stack and `cap.ddt` slots.
pub fn fits(p: *const Prog, start: u32, end: u32) bool {
    const s = measure(p, start, end);
    assert(s.ops == end - start);
    return s.ops <= cap.ops and s.consts <= cap.consts and s.probes <= cap.probes and s.depth <= cap.depth and s.ddt <= cap.ddt;
}

/// The subtree to split off next: the largest by ops plus consts, ties to
/// the earliest, of the proper, non-leaf subtrees that fit one bsource;
/// null when the whole of `p` fits. While `p` does not fit one exists (a
/// node whose operands are leaves fits), so each cut shortens `p`.
pub fn cut(p: *const Prog) ?Range {
    const ins = p.ins.items;
    assert(ins.len >= 1 and ins.len <= cap.prog_ops);
    if (fits(p, 0, @intCast(ins.len))) return null;
    var best: ?Range = null;
    var best_size: u32 = 0;
    // Bound: one turn per row; each walks back at most `cap.ops` rows.
    for (ins[0 .. ins.len - 1], 0..) |in, i| {
        if (arity(in.code) == 0) continue;
        const start = startOf(ins, i, cap.ops) orelse continue;
        const end: u32 = @intCast(i + 1);
        if (!fits(p, @intCast(start), end)) continue;
        const s = measure(p, @intCast(start), end);
        if (s.ops + s.consts > best_size) {
            best = .{ .start = @intCast(start), .end = end };
            best_size = s.ops + s.consts;
        }
    }
    assert(best != null);
    return best;
}

/// The arrays of rows `start..end` of `p`, which fit one bsource (asserted):
/// control ports to the distinct keys in first-read order (a `vd` row's
/// `a` before its `b`), `ddt` slots from 0 in written order, and the
/// consts the rows name copied in row order.
pub fn tapeOf(p: *const Prog, start: u32, end: u32) Tape {
    assert(start < end);
    assert(fits(p, start, end));
    var t: Tape = .{ .n_ops = @intCast(end - start) };
    for (p.ins.items[start..end], 0..) |in, n| {
        t.code[n] = @backingInt(in.code);
        switch (in.code) {
            .num, .powc => {
                t.a[n] = t.n_consts;
                t.consts[t.n_consts] = p.consts.items[in.a];
                t.n_consts += 1;
            },
            .pwl, .pwlx => {
                assert(in.b >= 2 and in.b <= cap.pairs);
                t.a[n] = t.n_consts;
                t.b[n] = @intCast(in.b);
                const block = p.consts.items[in.a..][0 .. 1 + 2 * in.b];
                @memcpy(t.consts[t.n_consts..][0..block.len], block);
                t.n_consts += @intCast(block.len);
            },
            .v => t.a[n] = control(&t, in.a),
            .vd => {
                t.a[n] = control(&t, in.a);
                t.b[n] = control(&t, in.b);
            },
            .powi => t.a[n] = @intCast(in.a),
            .ddt => {
                t.a[n] = t.n_ddt;
                t.n_ddt += 1;
            },
            else => {},
        }
    }
    assert(t.n_consts <= cap.consts and t.n_ddt <= cap.ddt);
    return t;
}

/// How many values `code` pops (bsource.va: 20 pops three; the
/// two-operand group of lines 133-160 two; a push none; the rest one).
pub fn arity(code: Code) u2 {
    return switch (code) {
        .num, .v, .vd, .time, .temper => 0,
        .sel => 3,
        .add, .sub, .mul, .div, .pow, .lt, .gt, .le, .ge, .eq, .ne, .@"and", .@"or", .min, .max, .pwr => 2,
        else => 1,
    };
}

// ---- private ----

/// Appends the bsource rows of one `core.expr` row `op` (spec E6b-2 2.1).
fn lowerRow(gpa: Allocator, p: *Prog, op: Op, consts: []const f64) Error!void {
    assert(p.ins.items.len >= core.expr.pops(op) or op.code == .num);
    if (direct(op.code)) |code| return p.ins.append(gpa, .{ .code = code });
    switch (op.code) {
        .num => try constRow(gpa, p, .num, consts[op.a]),
        .v => try p.ins.append(gpa, if (op.b == core.expr.none) .{ .code = .v, .a = op.a } else .{ .code = .vd, .a = op.a, .b = op.b }),
        .sqr => try p.ins.append(gpa, .{ .code = .powi, .a = 2 }),
        .pow_real => try power(gpa, p),
        // (sgn(x) + 1)·0.5: 0, 0.5, 1 below, at, above 0 (core.expr `u`).
        .u => try tail(gpa, p, &.{ .{ .sgn, 0 }, .{ .num, 1 }, .{ .add, 0 }, .{ .num, 0.5 }, .{ .mul, 0 } }),
        .uramp => try tail(gpa, p, &.{ .{ .num, 0 }, .{ .max, 0 } }),
        .u2 => try tail(gpa, p, &.{ .{ .num, 0 }, .{ .max, 0 }, .{ .num, 1 }, .{ .min, 0 } }),
        // Operands (x, 0): `gt` is `b < a` (bsource.va:147-150).
        // `eq0` to `eq` and so on: the comparison its name starts with.
        inline .eq0, .ne0, .gt0, .lt0, .ge0, .le0 => |c| try tail(gpa, p, &.{ .{ .num, 0 }, .{ @field(Code, @tagName(c)[0..2]), 0 } }),
        .table => try points(gpa, p, op.b - 1, .pwl),
        .pwl => try points(gpa, p, op.b - 1, .pwlx),
        // No opcode (lead); a distribution here reads the circuit.
        .mod, .idiv, .int, .limit, .agauss, .gauss, .aunif, .unif => return error.NotExpressible,
        // The elaborator refuses `hertz`, `build` turns each `i` into a
        // `v` of a branch row, and no Design holds the others.
        .hertz, .i, .param, .slot, .global, .live, .result, .column, .scale, .soa_count, .op, .ucall => unreachable,
        else => unreachable, // `direct` took every other code
    }
}

/// The bsource op of a `core.expr` code that maps one to one, else null.
fn direct(code: core.expr.Code) ?Code {
    return switch (code) {
        .land => .@"and",
        .lor => .@"or",
        .select => .sel,
        .pow_abs => .pow,
        .pow_sgn => .pwr,
        inline .time, .temper, .neg, .not, .add, .sub, .mul, .div, .lt, .le, .gt, .ge, .eq, .ne, .sqrt, .exp, .ln, .log10, .abs, .floor, .ceil, .sin, .cos, .tan, .atan, .tanh, .sinh, .cosh, .asin, .acos, .asinh, .acosh, .atanh, .sgn, .nint, .min, .max, .ddt => |c| @field(Code, @tagName(c)),
        else => null,
    };
}

/// Appends a `num` or `powc` row of a new constant `value`.
fn constRow(gpa: Allocator, p: *Prog, code: Code, value: f64) Allocator.Error!void {
    assert(code == .num or code == .powc);
    assert(p.consts.items.len < std.math.maxInt(u32));
    try p.ins.ensureUnusedCapacity(gpa, 1);
    try p.consts.append(gpa, value);
    p.ins.appendAssumeCapacity(.{ .code = code, .a = @intCast(p.consts.items.len - 1) });
}

/// Appends `rows` after the operand already emitted: each a code, and for
/// `num` its constant.
fn tail(gpa: Allocator, p: *Prog, rows: []const struct { Code, f64 }) Allocator.Error!void {
    assert(rows.len <= 5);
    assert(p.ins.items.len >= 1);
    for (rows) |r| if (r[0] == .num) try constRow(gpa, p, .num, r[1]) else try p.ins.append(gpa, .{ .code = r[0] });
}

/// The real power x**e over its two emitted operands (spec E6b-2 2.1 and
/// decision 4): a constant e by kind; a non-constant e only over a base
/// provably ≥ 0.
fn power(gpa: Allocator, p: *Prog) Error!void {
    const ins = p.ins.items;
    assert(ins.len >= 2);
    const last = ins[ins.len - 1];
    if (last.code != .num) {
        const e_start = startOf(ins, ins.len - 1, ins.len).?;
        assert(e_start >= 1);
        if (!nonNegative(p, @intCast(e_start))) return error.NotExpressible;
        return p.ins.append(gpa, .{ .code = .pow });
    }
    const e = p.consts.items[last.a];
    const kind = powerKind(e);
    // sign(x)·|x|^e = x^e for an odd integer e: keep `num e` for `pwr`.
    if (kind == .pwr) return p.ins.append(gpa, .{ .code = .pwr });
    assert(last.a + 1 == p.consts.items.len);
    p.ins.items.len -= 1;
    p.consts.items.len -= 1;
    switch (kind) {
        .powi => try p.ins.append(gpa, .{ .code = .powi, .a = @intFromFloat(e) }),
        .powc => try constRow(gpa, p, .powc, e),
        .frac => if (nonNegative(p, @intCast(p.ins.items.len))) try constRow(gpa, p, .powc, e) else try guard(gpa, p, e),
        .pwr => unreachable,
    }
}

/// How a constant exponent lowers: an integer 0..255 by multiplying; an
/// even integer, or ±inf, as |x|^e (= x^e); an odd integer as sign(x)·|x|^e
/// (= x^e); a fraction or NaN behind the sign guard.
fn powerKind(e: f64) enum { powi, powc, pwr, frac } {
    if (e >= 0 and e <= 255 and e == @round(e)) return .powi;
    if (std.math.isInf(e)) return .powc;
    if (e != @round(e)) return .frac;
    return if (@mod(e, 2) == 0) .powc else .pwr;
}

/// Whether the subtree ending just before row `end` is provably ≥ 0: its
/// last row is `abs`, `sqrt` or `exp`, or it is one `num` ≥ 0.
fn nonNegative(p: *const Prog, end: u32) bool {
    assert(end >= 1 and end <= p.ins.items.len);
    const last = p.ins.items[end - 1];
    return switch (last.code) {
        .abs, .sqrt, .exp => true,
        .num => p.consts.items[last.a] >= 0,
        else => false,
    };
}

/// `x < 0 ? sqrt(-1) : |x|^e` after the emitted x: NaN for a negative base,
/// as `std.math.pow` gives for a fractional exponent, else x^e
/// (bsource.va `sel` 129-132 takes a when c ≠ 0).
fn guard(gpa: Allocator, p: *Prog, e: f64) Error!void {
    const xe: u32 = @intCast(p.ins.items.len);
    const xs: u32 = @intCast(startOf(p.ins.items, xe - 1, xe).?);
    try tail(gpa, p, &.{ .{ .num, 0 }, .{ .lt, 0 }, .{ .num, -1 }, .{ .sqrt, 0 } });
    try copy(gpa, p, xs, xe);
    try constRow(gpa, p, .powc, e);
    try p.ins.append(gpa, .{ .code = .sel });
    assert(p.ins.items.len == 2 * xe - xs + 6);
}

/// Appends a copy of rows `xs..xe`; `NotExpressible` past `cap.prog_ops`.
fn copy(gpa: Allocator, p: *Prog, xs: u32, xe: u32) Error!void {
    assert(xs < xe and xe <= p.ins.items.len);
    if (p.ins.items.len + (xe - xs) > cap.prog_ops) return error.NotExpressible;
    try p.ins.ensureUnusedCapacity(gpa, xe - xs);
    p.ins.appendSliceAssumeCapacity(p.ins.items[xs..xe]);
}

/// A `table` (37, its width first) or `pwl` (38, width 0) over x and the
/// `k` constant rows after it: the width (`table`) and the points. Those
/// rows are the program's last, each a fresh `num` whose constant is the
/// pool's tail in order, so the block is the tail of `Prog.consts`.
fn points(gpa: Allocator, p: *Prog, k: u32, code: Code) Error!void {
    const ins = p.ins.items;
    assert(ins.len > k and k >= 4);
    for (ins[ins.len - k ..]) |in| if (in.code != .num) return error.NotExpressible;
    const at: u32 = @intCast(p.consts.items.len - k);
    for (ins[ins.len - k ..], 0..) |in, j| assert(in.a == at + j);
    p.ins.items.len -= k;
    if (code == .pwlx) try p.consts.insert(gpa, at, 0);
    const block = p.consts.items[at..];
    assert(block.len % 2 == 1);
    const n: u32 = @intCast(block.len / 2);
    for (1..n) |j| if (!(block[1 + 2 * j] > block[2 * j - 1])) return error.NotAscending;
    try split(gpa, p, at, n, code);
}

/// The table op of points `0..n` of the block at `at` over the x just
/// emitted: one op while it fits a tape, else `x < mid ? left : right`,
/// whose halves share the two points around the middle segment's
/// midpoint, each split again (legacy `emitTable`; bsource.va picks a
/// corner at the segment midpoints, so the split is exact). An explicit
/// work list: each turn emits a row or splits, at most 3n turns.
fn split(gpa: Allocator, p: *Prog, at: u32, n: u32, code: Code) Error!void {
    assert(n >= 2);
    const xe: u32 = @intCast(p.ins.items.len);
    const xs: u32 = @intCast(startOf(p.ins.items, xe - 1, xe).?);
    var work: [2 * 32 + 1]Part = undefined;
    work[0] = .{ .lo = 0, .hi = n };
    var top: u32 = 1;
    var first = true;
    while (top > 0) {
        top -= 1;
        const part = work[top];
        if (part.lo == sel_mark) {
            try p.ins.append(gpa, .{ .code = .sel });
            continue;
        }
        if (!first) try copy(gpa, p, xs, xe);
        first = false;
        const m = part.hi - part.lo;
        if (m <= cap.pairs) {
            try leaf(gpa, p, at, part, n, code);
            continue;
        }
        // The left half ends on segment (k, k + 1); the right starts on it.
        const k = m / 2 - 1;
        const x_k = p.consts.items[at + 1 + 2 * (part.lo + k)];
        const x_next = p.consts.items[at + 3 + 2 * (part.lo + k)];
        try tail(gpa, p, &.{ .{ .num, 0.5 * (x_k + x_next) }, .{ .lt, 0 } });
        assert(top + 3 <= work.len);
        work[top] = .{ .lo = sel_mark, .hi = 0 };
        work[top + 1] = .{ .lo = part.lo + k, .hi = part.hi };
        work[top + 2] = .{ .lo = part.lo, .hi = part.lo + k + 2 };
        top += 3;
    }
}

/// One table op over points `part` of the block at `at` (`n` points): the
/// block itself when it is the whole, else a new block of the width and
/// those points.
fn leaf(gpa: Allocator, p: *Prog, at: u32, part: Part, n: u32, code: Code) Allocator.Error!void {
    const m = part.hi - part.lo;
    assert(m >= 2 and m <= cap.pairs);
    if (m == n) return p.ins.append(gpa, .{ .code = code, .a = at, .b = m });
    const block: u32 = @intCast(p.consts.items.len);
    try p.ins.ensureUnusedCapacity(gpa, 1);
    try p.consts.ensureUnusedCapacity(gpa, 1 + 2 * m);
    p.consts.appendAssumeCapacity(p.consts.items[at]);
    p.consts.appendSliceAssumeCapacity(p.consts.items[at + 1 + 2 * part.lo ..][0 .. 2 * m]);
    p.ins.appendAssumeCapacity(.{ .code = code, .a = block, .b = m });
}

/// The first row of the subtree whose root is `ins[root]`, the bsource-op
/// twin of `core.expr.subtreeStart`; null when it holds more than `limit`
/// rows. Walks back at most `limit` rows.
fn startOf(ins: []const Ins, root: usize, limit: usize) ?usize {
    assert(root < ins.len);
    var need: u32 = 1;
    var at = root;
    // Bound: `limit` rows back, or the tape's start.
    while (root - at < limit) : (at -= 1) {
        need = need - 1 + arity(ins[at].code);
        if (need == 0) return at;
        assert(at > 0);
    }
    return null;
}

/// What rows `start..end` of `p`, one subtree, need of a tape; distinct
/// keys counted to one past `cap.probes`.
fn measure(p: *const Prog, start: u32, end: u32) Size {
    assert(start < end and end <= p.ins.items.len);
    var s: Size = .{ .ops = end - start };
    var keys: [cap.probes + 1]u32 = undefined;
    var sp: u32 = 0;
    for (p.ins.items[start..end]) |in| {
        switch (in.code) {
            .num, .powc => s.consts += 1,
            .pwl, .pwlx => s.consts += 1 + 2 * in.b,
            .ddt => s.ddt += 1,
            .v => read(&keys, &s.probes, in.a),
            .vd => {
                read(&keys, &s.probes, in.a);
                read(&keys, &s.probes, in.b);
            },
            else => {},
        }
        assert(sp >= arity(in.code));
        sp = sp + 1 - arity(in.code);
        s.depth = @max(s.depth, sp);
    }
    assert(sp == 1);
    return s;
}

/// Counts `key` among `keys[0..n.*]` when new, up to one past `cap.probes`.
fn read(keys: *[cap.probes + 1]u32, n: *u32, key: u32) void {
    assert(n.* <= cap.probes + 1);
    if (n.* > cap.probes or std.mem.findScalar(u32, keys[0..n.*], key) != null) return;
    keys[n.*] = key;
    n.* += 1;
}

/// The control port of `key` in `t`, the next free one on first read.
fn control(t: *Tape, key: u32) u8 {
    for (t.probes[0..t.n_probes], 0..) |k, c| if (k == key) return @intCast(c);
    assert(t.n_probes < cap.probes);
    t.probes[t.n_probes] = key;
    t.n_probes += 1;
    return t.n_probes - 1;
}
