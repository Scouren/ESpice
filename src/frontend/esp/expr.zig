//! Expressions of the ESPice language. In: a `Cursor` at an expression's
//! first token. Out: a `Val`: a lone literal as a row of `nums`, a lone
//! name as its `Name`, anything else as postfix ops on the `core.expr`
//! tape and a row of `exprs`; and one `Problem` row per thing wrong. No
//! tree is built: each operator is appended after its operands.
//! Precedence, loosest first: `?:` (right), `||`, `&&`, `== !=`,
//! `< <= > >=`, `+ -`, `* /`, a sign or `!`, then `**` (right; binds
//! tighter than a sign on its left). Nesting is capped at `depth_max`.
//! Cites: docs/using/language.md "Expressions"; compiler-construction
//! rules 1, 2 and 7.
//!
//! Contents:
//! - `pub const readNumber`
//! - `pub const depth_max`
//! - `pub const Mode`, `Mode.takes(mode: Mode, site: core.expr.Site) bool`
//! - `pub const Val`, `Val.Tag`, `Val.none`
//! - `pub const Num`
//! - `pub const Problem`
//! - `pub const codes`
//! - `pub const Out`
//! - `pub const Error`
//! - `pub fn read(c: *Cursor, out: Out, mode: Mode) Error!Val`
//! - `pub const lower_max`
//! - `pub fn intern(out: Out, text: []const u8) Allocator.Error!core.Name`
//! - `pub fn lower(buf: *[lower_max]u8, text: []const u8) []const u8`

const std = @import("std");
const core = @import("core");
const lexer = @import("lexer.zig");
const number = @import("number.zig");
/// The one place the reader names its number reader: a faster `read` of
/// the same signature and the same bits replaces it by this line alone.
pub const readNumber = @import("number.zig").read;
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const Cursor = lexer.Cursor;
const Op = core.expr.Op;
const Site = core.expr.Site;
const Code = core.diag.Code;

/// The longest name `lower` takes, and `intern`'s buffer.
pub const lower_max = 128;

/// Nesting past this many levels is refused with `too_deep`: the reader
/// recurses once per parenthesis, call argument, sign and `**`.
pub const depth_max = 256;

/// What an expression may read, by where it stands.
pub const Mode = enum(u2) {
    /// A parameter, a device or model value, a directive's argument:
    /// names, functions and `temper`.
    value,
    /// A behavioural source: also `v()`, `i()`, `time`, `hertz` and the
    /// behavioural functions.
    behavioural,
    /// A measurement's signal: `v()`, `i()`, `op()`, `time` and names.
    signal,
    /// A measurement's level, time or goal: names and functions, no waveform.
    meas_value,

    /// Whether a code whose site is `site` may stand in this mode: `any`
    /// everywhere, `circuit` in a behavioural source and in a signal,
    /// `behavioural` and `signal` each in their own mode, `result` nowhere
    /// the reader writes.
    pub fn takes(mode: Mode, site: Site) bool {
        assert(@backingInt(mode) <= @backingInt(Mode.meas_value));
        const ok = switch (site) {
            .any => true,
            .circuit => mode == .behavioural or mode == .signal,
            .behavioural => mode == .behavioural,
            .signal => mode == .signal,
            .result => false,
        };
        assert(ok or site != .any);
        return ok;
    }
};

/// A value handle: nothing, a row of `nums`, a `Name`, a row of `exprs`,
/// or a row of the caller's stand-alone calls (`call`; `read` never
/// returns it).
pub const Val = packed struct(u32) {
    tag: Tag,
    ix: u29,

    /// How to read `ix`.
    pub const Tag = enum(u3) { none, num, name, expr, call };

    /// No value.
    pub const none: Val = .{ .tag = .none, .ix = 0 };
};

/// A literal that stands alone as a value: its value (signs applied) and
/// the unit it was written with.
pub const Num = struct { value: f64, unit: ?number.Unit };

/// One thing wrong in an expression, at byte offset `at`: one of `codes`.
pub const Problem = struct { code: Code, at: u32 };

/// The codes this stage reports, and no other: `unexpected`, a token that
/// cannot stand here; `unclosed`, a `(` with no `)`; `too_deep`, nested
/// deeper than `depth_max`; `arity`, a function called with the wrong
/// number of arguments; `reads_circuit`, a probe, `time`, `hertz` or a
/// behavioural function where the mode does not take it; `meas_signal`,
/// the same in a measurement's value; `wrong_kind`, `key=value` inside a
/// function call; and the number reader's.
pub const codes = [_]Code{ .unexpected, .unclosed, .too_deep, .arity, .reads_circuit, .meas_signal, .wrong_kind } ++ number.codes;

comptime {
    assert(@sizeOf(Val) == 4);
    assert(@sizeOf(Problem) == 8);
}

/// Where an expression's rows go. Every table is the caller's and is only
/// appended to. A row of `exprs` is the expression's span of `tape`; what
/// it reads is `core.expr.reads` of that span.
pub const Out = struct {
    gpa: Allocator,
    names: *core.InternPool,
    tape: *core.expr.Tape,
    nums: *std.MultiArrayList(Num),
    exprs: *std.ArrayList(core.expr.Span),
    problems: *std.ArrayList(Problem),
};

/// `Syntax`: the expression does not parse; a `Problem` row says where.
/// The caller skips the statement and resets `Cursor.nest`.
pub const Error = error{ OutOfMemory, Syntax };

/// Bytes lower-cased per step: one 16-byte register, which every release
/// target has (SSE2 on x86-64, NEON on aarch64). It is not the widest
/// register of the target: a name is shorter than that, and the one
/// store of a short name must be one the pool's 8-byte reads lie inside.
const block = 16;
const Block = @Vector(block, u8);

/// One binary operator: how tightly it binds and the op it emits.
const Binary = struct { level: u8, code: core.expr.Code };

/// The tightest binary level (`* /`).
const level_max = 6;

/// The reader of one expression: the cursor, where the rows go, and what
/// the lone-literal test needs.
const R = struct {
    c: *Cursor,
    out: Out,
    mode: Mode,
    depth: u32 = 0,
    /// Number tokens read, and the unit of the last one.
    unit_seen: u32 = 0,
    unit: ?number.Unit = null,

    fn expr(r: *R) Error!void {
        try r.enter();
        defer r.depth -= 1;
        try r.binary(1);
        if (r.c.peek() != .question) return;
        r.c.advance();
        try r.expr();
        if (r.c.peek() != .colon) return r.fail(.unexpected);
        r.c.advance();
        try r.expr();
        try r.emit(.{ .code = .select });
    }

    fn binary(r: *R, min: u8) Error!void {
        assert(min >= 1);
        assert(min <= level_max + 1);
        try r.unary();
        // Bound: each pass steps over one operator token.
        while (binaryOf(r.c.peek())) |b| {
            if (b.level < min) return;
            r.c.advance();
            try r.binary(b.level + 1);
            try r.emit(.{ .code = b.code });
        }
    }

    /// A sign or `!` and its operand, or an operand and its `**` power:
    /// `**` binds tighter than a sign on its left, and takes one on its right.
    fn unary(r: *R) Error!void {
        try r.enter();
        defer r.depth -= 1;
        const t = r.c.peek();
        if (t == .minus or t == .plus or t == .bang) {
            r.c.advance();
            try r.unary();
            if (t != .plus) try r.emit(.{ .code = if (t == .minus) .neg else .not });
            return;
        }
        try r.primary();
        if (r.c.peek() != .star_star) return;
        r.c.advance();
        try r.unary();
        try r.emit(.{ .code = .pow_real });
    }

    fn primary(r: *R) Error!void {
        const c = r.c;
        switch (c.peek()) {
            .number => {
                const got = readNumber(c.text());
                if (got.code) |code| try r.out.problems.append(r.out.gpa, .{ .code = code, .at = c.at() });
                const n = got.number orelse number.Number{ .value = 0, .prefix = null, .unit = null };
                r.unit_seen += 1;
                r.unit = n.unit;
                try r.out.tape.num(r.out.gpa, n.value);
                c.advance();
            },
            .word => if (c.glued() and c.peekNext() == .l_paren) try r.call() else try r.word(),
            .l_paren => {
                c.advance();
                c.nest += 1;
                try r.expr();
                if (c.peek() != .r_paren) return r.fail(if (c.peek() == .eof) .unclosed else .unexpected);
                c.nest -= 1;
                c.advance();
            },
            else => return r.fail(.unexpected), // else: no other token starts an operand
        }
    }

    /// A bare word: `time`, `temper`, `hertz`, or a name.
    fn word(r: *R) Error!void {
        const c = r.c;
        assert(c.peek() == .word);
        const t = c.text();
        const Special = enum { time, temper, hertz };
        if (std.meta.stringToEnum(Special, t)) |s| {
            const code: core.expr.Code = switch (s) {
                .time => .time,
                .temper => .temper,
                .hertz => .hertz,
            };
            if (!r.mode.takes(core.expr.facts.get(code).site)) try r.refuseAt(c.at());
            try r.emit(.{ .code = code });
        } else {
            const n = try intern(r.out, t);
            try r.emit(.{ .code = .param, .a = n.index() });
        }
        c.advance();
        assert(c.pos > 0);
    }

    /// `name(args)`: a probe, a built-in function, or a `.func` call.
    fn call(r: *R) Error!void {
        const c = r.c;
        assert(c.peek() == .word);
        const at = c.at();
        const t = c.text();
        c.advance();
        assert(c.peek() == .l_paren);
        c.advance();
        c.nest += 1;
        const Probe = enum { v, i, op };
        if (std.meta.stringToEnum(Probe, t)) |p| {
            const code: core.expr.Code = switch (p) {
                .v => .v,
                .i => .i,
                .op => .op,
            };
            if (!r.mode.takes(core.expr.facts.get(code).site)) try r.refuseAt(at);
            const a = try r.name();
            var b: u32 = if (p == .v) core.expr.none else 0;
            if (p != .i and c.eat(.comma)) b = try r.name() else if (p == .op) return r.fail(.unexpected);
            try r.emit(.{ .code = code, .a = a, .b = b });
        } else {
            var argc: u32 = 0;
            // Bound: each pass reads one argument or returns.
            while (c.peek() != .r_paren) {
                try r.expr();
                argc += 1;
                if (c.peek() == .equal) {
                    try r.out.problems.append(r.out.gpa, .{ .code = .wrong_kind, .at = c.at() });
                    return error.Syntax;
                }
                if (!c.eat(.comma)) break;
            }
            if (c.peek() != .r_paren) return r.fail(if (c.peek() == .eof) .unclosed else .unexpected);
            if (core.expr.fromName(t)) |code| {
                const fact = core.expr.facts.get(code);
                if (!r.mode.takes(fact.site)) try r.refuseAt(at);
                // A call with the wrong count leaves no op: the tape stays
                // well formed for the codes whose shape fixes the count.
                if (!core.expr.argsOk(code, argc)) {
                    try r.out.problems.append(r.out.gpa, .{ .code = .arity, .at = at });
                    return error.Syntax;
                }
                try r.emit(.{ .code = code, .b = if (fact.shape == .variadic) argc else 0 });
            } else {
                const n = try intern(r.out, t);
                try r.emit(.{ .code = .ucall, .a = n.index(), .b = argc });
            }
        }
        if (c.peek() != .r_paren) return r.fail(if (c.peek() == .eof) .unclosed else .unexpected);
        c.nest -= 1;
        c.advance();
    }

    /// A probe's argument: a name, a node number or a quoted name.
    fn name(r: *R) Error!u32 {
        const c = r.c;
        const t = c.peek();
        if (t != .word and t != .number and t != .string) return r.fail(.unexpected);
        const text = c.text();
        const body = if (t == .string) text[1 .. text.len - 1] else text;
        if (body.len == 0) return r.fail(.unexpected);
        const n = try intern(r.out, body);
        c.advance();
        assert(n.index() != core.expr.none);
        return n.index();
    }

    fn emit(r: *R, op: Op) Allocator.Error!void {
        assert(op.code != .num);
        try r.out.tape.append(r.out.gpa, op);
        assert(r.out.tape.ops.items.len > 0);
    }

    fn enter(r: *R) Error!void {
        assert(r.depth <= depth_max);
        if (r.depth == depth_max) return r.fail(.too_deep);
        r.depth += 1;
        assert(r.depth >= 1);
    }

    /// Reports what the mode does not take, at byte `at`.
    fn refuseAt(r: *R, at: u32) Allocator.Error!void {
        assert(at <= r.c.src.len);
        assert(r.c.pos < r.c.tags.len);
        try r.out.problems.append(r.out.gpa, .{ .code = if (r.mode == .meas_value) .meas_signal else .reads_circuit, .at = at });
    }

    fn fail(r: *R, code: Code) Error {
        assert(code != .farad_warning);
        assert(r.c.pos < r.c.tags.len);
        try r.out.problems.append(r.out.gpa, .{ .code = code, .at = r.c.at() });
        return error.Syntax;
    }
};

/// Reads one expression in `mode` and leaves the cursor on the first
/// token that cannot continue it. A lone literal (signs and a number)
/// comes back as `num`, a lone name as `name`, and neither leaves an op
/// on the tape. On `Syntax` the tape may hold ops of the part that read.
pub fn read(c: *Cursor, out: Out, mode: Mode) Error!Val {
    const start: u32 = @intCast(out.tape.ops.items.len);
    const consts0 = out.tape.consts.items.len;
    var r: R = .{ .c = c, .out = out, .mode = mode };
    try r.expr();
    assert(r.depth == 0);
    const ops = out.tape.ops.items[start..];
    assert(ops.len >= 1);
    if (ops[0].code == .num and r.unit_seen == 1 and onlySigns(ops[1..])) {
        var v = out.tape.consts.items[ops[0].a];
        for (ops[1..]) |_| v = -v;
        out.tape.ops.shrinkRetainingCapacity(start);
        out.tape.consts.shrinkRetainingCapacity(consts0);
        try out.nums.append(out.gpa, .{ .value = v, .unit = r.unit });
        return .{ .tag = .num, .ix = @intCast(out.nums.len - 1) };
    }
    if (ops.len == 1 and ops[0].code == .param) {
        const n = ops[0].a;
        out.tape.ops.shrinkRetainingCapacity(start);
        return .{ .tag = .name, .ix = @intCast(n) };
    }
    try out.exprs.append(out.gpa, .{ .start = start, .len = @intCast(ops.len) });
    return .{ .tag = .expr, .ix = @intCast(out.exprs.items.len - 1) };
}

/// The `Name` of `text`, lower-cased first: names ignore case. A name
/// longer than `lower_max` is lower-cased byte by byte in memory of
/// `out.gpa`, freed before the return.
pub fn intern(out: Out, text: []const u8) Allocator.Error!core.Name {
    assert(text.len > 0);
    var buf: [lower_max]u8 = undefined;
    if (text.len <= lower_max) return out.names.intern(out.gpa, lower(&buf, text));
    const long = try std.ascii.allocLowerString(out.gpa, text);
    defer out.gpa.free(long);
    assert(long.len == text.len);
    return out.names.intern(out.gpa, long);
}

/// `text` in lower case, in `buf`: ASCII letters only, every other byte
/// as written, which is `std.ascii.lowerString` (the scalar form, and
/// this one's oracle). A name of up to `block` bytes is gathered by words
/// read inside `text`, lower-cased in a register and written by ONE store
/// of `block` bytes, so the word reads the pool makes of `buf` next are
/// forwarded from that store; byte stores would make each read wait
/// (measured: 28 to 40 ns a name). A longer name goes block by block, the
/// last block ending at the name's end and overlapping the one before.
/// Every read is inside `text`. Asserts `text.len <= lower_max`.
pub fn lower(buf: *[lower_max]u8, text: []const u8) []const u8 {
    const n = text.len;
    assert(n <= lower_max);
    if (n > block) {
        var i: usize = 0;
        // Bound: `i` moves one block a pass.
        while (i + block <= n) : (i += block) storeBlock(buf[i..][0..block], lowerBlock(text[i..][0..block].*));
        storeBlock(buf[n - block ..][0..block], lowerBlock(text[n - block ..][0..block].*));
        assert(i > 0);
        return buf[0..n];
    }
    // The name's bytes in order, zero padded, as two words kept in
    // registers: byte k of (`low`, `high`) is text[k].
    var low: u64 = 0;
    var high: u64 = 0;
    if (n >= 8) {
        low = std.mem.readInt(u64, text[0..8], .little);
        high = std.math.shr(u64, std.mem.readInt(u64, text[n - 8 ..][0..8], .little), 8 * (16 - n));
    } else if (n >= 4) {
        low = std.mem.readInt(u32, text[0..4], .little) | (@as(u64, std.mem.readInt(u32, text[n - 4 ..][0..4], .little)) << @intCast(8 * (n - 4)));
    } else if (n > 0) {
        low = text[0] | (@as(u64, text[n >> 1]) << @intCast(8 * (n >> 1))) | (@as(u64, text[n - 1]) << @intCast(8 * (n - 1)));
    }
    const words: @Vector(2, u64) = .{ std.mem.nativeToLittle(u64, low), std.mem.nativeToLittle(u64, high) };
    storeBlock(buf[0..block], lowerBlock(@bitCast(words)));
    assert(n == 0 or buf[n - 1] != 0 or text[n - 1] == 0);
    return buf[0..n];
}

// ---- private ----

fn binaryOf(t: lexer.Tag) ?Binary {
    return switch (t) {
        .pipe_pipe => .{ .level = 1, .code = .lor },
        .amp_amp => .{ .level = 2, .code = .land },
        .eq_eq => .{ .level = 3, .code = .eq },
        .bang_eq => .{ .level = 3, .code = .ne },
        .lt => .{ .level = 4, .code = .lt },
        .lt_eq => .{ .level = 4, .code = .le },
        .gt => .{ .level = 4, .code = .gt },
        .gt_eq => .{ .level = 4, .code = .ge },
        .plus => .{ .level = 5, .code = .add },
        .minus => .{ .level = 5, .code = .sub },
        .star => .{ .level = 6, .code = .mul },
        .slash => .{ .level = 6, .code = .div },
        else => null, // else: every other token ends the expression
    };
}

fn onlySigns(ops: []const Op) bool {
    for (ops) |op| if (op.code != .neg) return false;
    return true;
}

/// One block in lower case: every lane alone, no branch.
inline fn lowerBlock(v: Block) Block {
    const upper = (v -% @as(Block, @splat('A'))) < @as(Block, @splat(26));
    return @select(u8, upper, v | @as(Block, @splat(0x20)), v);
}

/// Writes `v` to `dst` as one store of `block` bytes. A vector assigned
/// to an array (`dst.* = v`) is not that: where `lower` is not inlined
/// this compiler writes it in six pieces (1, 8, 4, 1, 1 and 1 bytes), and
/// no word read of the name is forwarded from them (measured: 48 ns a
/// name against 29).
inline fn storeBlock(dst: *[block]u8, v: Block) void {
    @as(*align(1) Block, @ptrCast(dst)).* = v;
}
