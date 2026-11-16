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
//! - `pub const depth_max`
//! - `pub const Mode`, `Mode.takes(mode: Mode, site: core.expr.Site) bool`
//! - `pub const Val`, `Val.Tag`, `Val.none`
//! - `pub const Num`
//! - `pub const Problem`, `Problem.Code`
//! - `pub const Out`
//! - `pub const Error`
//! - `pub fn read(c: *Cursor, out: Out, mode: Mode) Error!Val`
//! - `pub fn intern(out: Out, text: []const u8) Allocator.Error!core.Name`

const std = @import("std");
const core = @import("core");
const lexer = @import("lexer.zig");
const number = @import("number.zig");
// The one place the reader names its number reader: a faster `read` of
// the same signature and the same bits replaces it by this line alone.
const readNumber = @import("number.zig").read;
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const Cursor = lexer.Cursor;
const Op = core.expr.Op;
const Site = core.expr.Site;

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

/// One thing wrong in an expression, at byte offset `at`.
pub const Problem = struct {
    code: Code,
    at: u32,

    /// What is wrong. The six number codes are `number.Code`'s.
    pub const Code = enum(u8) {
        /// A token that cannot stand here.
        unexpected,
        /// A `(` with no `)`.
        unclosed,
        /// Nested deeper than `depth_max`.
        too_deep,
        /// A function called with the wrong number of arguments.
        arity,
        /// A probe, `time`, `hertz` or a behavioural function where the
        /// mode does not take it (`value`, `behavioural`, `signal`).
        reads_circuit,
        /// The same, in a measurement's value (`meas_value`).
        meas_signal,
        /// `key=value` inside a function call.
        keyed_argument,
        bad_number,
        bare_mega,
        spice_suffix,
        unknown_unit,
        percent_prefix,
        farad_warning,
    };
};

comptime {
    assert(@sizeOf(Val) == 4);
    assert(@sizeOf(Problem.Code) == 1);
    assert(@sizeOf(Problem) == 8);
    // The number codes map by name.
    for (@typeInfo(number.Code).@"enum".field_names) |n| assert(@hasField(Problem.Code, n));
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
                if (got.code) |code| try r.out.problems.append(r.out.gpa, .{ .code = numberCode(code), .at = c.at() });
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
                    try r.out.problems.append(r.out.gpa, .{ .code = .keyed_argument, .at = c.at() });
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

    fn fail(r: *R, code: Problem.Code) Error {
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

/// The `Name` of `text`, lower-cased first: names ignore case.
pub fn intern(out: Out, text: []const u8) Allocator.Error!core.Name {
    assert(text.len > 0);
    var buf: [128]u8 = undefined;
    if (text.len <= buf.len) return out.names.intern(out.gpa, std.ascii.lowerString(&buf, text));
    const lower = try std.ascii.allocLowerString(out.gpa, text);
    defer out.gpa.free(lower);
    assert(lower.len == text.len);
    return out.names.intern(out.gpa, lower);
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

fn numberCode(code: number.Code) Problem.Code {
    return switch (code) {
        inline else => |tag| @field(Problem.Code, @tagName(tag)),
    };
}
