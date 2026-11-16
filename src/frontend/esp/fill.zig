//! The generic statement filler of the ESPice reader. In: a schema struct
//! `S` (its fields are a statement's keys), a `Cursor` at the statement's
//! first item, and a reader of single slots. Out: an `S` filled from
//! positional subjects, `key = value` settings and bare flags, and one
//! `Problem` row for every unknown, repeated or missing key and every
//! broken rule. One body serves every directive and every call: the
//! comptime facts of `S` (`Info`) say which key is which field.
//! Cites: docs/using/language.md "Files and statements", "Types", "What
//! is checked, and when"; compiler-construction rule 4.
//!
//! Contents:
//! - `pub const Error`
//! - `pub const End`
//! - `pub const Problem`, `Problem.no_field`
//! - `pub const codes`
//! - `pub const Rule`
//! - `pub fn Info(comptime S: type) type`: `names`, `types`, `keys`, `pos`,
//!   `flags`, `required`, `open`, `rules`, `body`, `indexOf`
//! - `pub fn fill(comptime S: type, ctx: anytype, c: *Cursor, end: End) Error!S`
//! - `pub fn skipValue(c: *Cursor, end: End) void`

const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const core = @import("core");
const lexer = @import("lexer.zig");
const schema = @import("schema.zig");
const Cursor = lexer.Cursor;
const Code = core.diag.Code;

/// `Syntax`: the statement cannot be filled; a `Problem` row says why.
/// The caller skips the rest of the statement and resets `Cursor.nest`.
pub const Error = error{ OutOfMemory, Syntax };

/// Where a statement's items end.
pub const End = enum(u1) {
    /// At the line's end (items are separated by blanks; a trailing
    /// `{ }` of settings is read through).
    line,
    /// At the `)` that closes a call (items are separated by commas).
    paren,
};

/// One thing wrong with a statement's keys: one of `codes`. `field` is
/// the index of the key among `S`'s fields, or `no_field`; `at` is a byte
/// offset.
pub const Problem = struct {
    code: Code,
    field: u8,
    at: u32,

    /// `field` when the problem is about no key of `S`.
    pub const no_field: u8 = 255;
};

/// The codes this stage reports, and no other: `unknown_key`, a `key =`
/// that is no field of `S` (and `S` has no open keys); `repeated_key`, a
/// key, a flag or a subject given twice; `missing_key`, a required key or
/// subject that was not given; `arity`, a value where no subject is left
/// to take it, or more open settings than `S` takes; `wrong_kind`,
/// `flag = value` (a flag is the bare key); `unexpected`, a token that
/// cannot start an item, or a missing comma; `needs_earlier_argument`, a
/// `requires`, `requires_any` or `together` rule; `not_expressible`, an
/// `excludes`, `one_of` or `at_most_one` rule. For a rule, `field` is the
/// key that is missing or that should not be there.
pub const codes = [_]Code{ .unknown_key, .repeated_key, .missing_key, .arity, .wrong_kind, .unexpected, .needs_earlier_argument, .not_expressible };

comptime {
    assert(@sizeOf(Problem) == 8);
}

/// A rule over a struct's keys as two sets of field indices (bit i is
/// field i). `b` is empty for the one-set kinds.
pub const Rule = struct { kind: schema.RuleKind, a: u64, b: u64 };

/// The comptime facts of schema struct `S`: which field a key names,
/// which fields are subjects, flags, required, open, and its rules.
pub fn Info(comptime S: type) type {
    return struct {
        /// The fields' names, in order: key i is field i.
        pub const names = @typeInfo(S).@"struct".field_names;
        /// The fields' types.
        pub const types = @typeInfo(S).@"struct".field_types;
        /// Key text to field index. An `Open` or `Many` field has no key.
        pub const keys: std.StaticStringMap(u8) = blk: {
            @setEvalBranchQuota(100_000);
            var kvs: [names.len]struct { []const u8, u8 } = undefined;
            var n: usize = 0;
            for (names, types, 0..) |name, F, i| {
                if (kindOf(F) == .open or kindOf(F) == .many) continue;
                kvs[n] = .{ name, i };
                n += 1;
            }
            const final = kvs[0..n].*;
            break :blk .initComptime(final);
        };
        /// The fields filled by position, in order.
        pub const pos: []const u8 = blk: {
            if (!@hasDecl(S, "pos")) break :blk &.{};
            var out: [S.pos.len]u8 = undefined;
            for (S.pos, 0..) |name, i| out[i] = indexOf(name);
            const final = out;
            break :blk &final;
        };
        /// Bit i: field i is a flag (`bool`).
        pub const flags: u64 = blk: {
            var m: u64 = 0;
            for (types, 0..) |F, i| {
                if (F == bool) m |= @as(u64, 1) << i;
            }
            break :blk m;
        };
        /// Bit i: field i must be given (not optional, not a flag, not open).
        pub const required: u64 = blk: {
            var m: u64 = 0;
            for (types, 0..) |F, i| {
                if (@typeInfo(F) != .optional and F != bool and kindOf(F) != .open) m |= @as(u64, 1) << i;
            }
            break :blk m;
        };
        /// The field that takes the settings no key names, if any.
        pub const open: ?u8 = blk: {
            var found: ?u8 = null;
            for (types, 0..) |F, i| {
                if (kindOf(F) == .open) {
                    if (found != null) @compileError(@typeName(S) ++ " has two open fields");
                    found = i;
                }
            }
            break :blk found;
        };
        /// `S.rules` as index sets.
        pub const rules: []const Rule = blk: {
            if (!@hasDecl(S, "rules")) break :blk &.{};
            @setEvalBranchQuota(100_000);
            var out: [S.rules.len]Rule = undefined;
            for (S.rules, 0..) |rule, i| out[i] = .{ .kind = rule[0], .a = bits(rule[1]), .b = if (rule.len > 2) bits(rule[2]) else 0 };
            const final = out;
            break :blk &final;
        };
        /// Whether `{` after the items opens a block of statements.
        pub const body = @hasDecl(S, "body");

        comptime {
            if (names.len > 64) @compileError(@typeName(S) ++ " has more than 64 fields");
        }

        /// The index of the field named `name`; a name that is no field
        /// does not compile.
        pub fn indexOf(comptime name: []const u8) u8 {
            for (names, 0..) |n, i| if (std.mem.eql(u8, n, name)) return i;
            @compileError(@typeName(S) ++ " has no key " ++ name);
        }

        fn bits(comptime set: anytype) u64 {
            if (@typeInfo(@TypeOf(set)) == .pointer) return @as(u64, 1) << indexOf(set);
            var m: u64 = 0;
            for (set) |name| m |= @as(u64, 1) << indexOf(name);
            return m;
        }
    };
}

/// Fills one `S` from the items at the cursor up to `end`.
///
/// `ctx` is a pointer to the caller's reader of single slots, with:
/// - `fn slot(ctx, comptime T: type, c: *Cursor) Error!T`: reads one
///   value of slot type `T` at the cursor;
/// - `fn open(ctx, comptime O: type, c: *Cursor, into: *O) Error!void`:
///   reads one `key = value` setting no field names (the cursor is on its
///   key) and adds it to `into` (it raises `into.len` by 1);
/// - `fn push(ctx, comptime M: type, c: *Cursor, into: *M) Error!void`:
///   reads one positional value of a `Many` field and adds it to `into`;
/// - `fn problem(ctx, p: Problem) Allocator.Error!void`: takes a row.
///
/// Optional fields come back `null` when not given, flags `false`. With
/// `end == .line` the cursor is left on the newline, the end of the
/// file, a `}` that is not this statement's, or the `{` of a block owner;
/// with `.paren` on the closing `)`. Returns `Syntax` (after the rows)
/// when a required key is missing.
pub fn fill(comptime S: type, ctx: anytype, c: *Cursor, end: End) Error!S {
    const I = Info(S);
    // A call's arguments are read with its parenthesis counted in `nest`.
    assert(end == .line or c.nest > 0);
    const at0 = c.at();
    var row: S = undefined;
    inline for (I.names, I.types) |name, F| {
        if (@typeInfo(F) == .optional) @field(row, name) = null;
        if (F == bool) @field(row, name) = false;
        if (comptime kindOf(F) == .open or kindOf(F) == .many) @field(row, name) = .{ .start = 0, .len = 0 };
    }
    var seen: u64 = 0;
    var next_pos: usize = 0;
    var in_brace = false;
    var first = true;
    // Bound: every pass steps over at least one token or returns.
    while (true) {
        const t = c.peek();
        if (end == .paren) {
            if (t == .r_paren) break;
            if (!first) {
                if (!c.eat(.comma)) return unexpected(ctx, c);
                if (c.peek() == .r_paren) break;
            }
        } else switch (t) {
            .newline, .eof => if (in_brace) return unexpected(ctx, c) else break,
            .l_brace => {
                if (I.body or in_brace) break;
                c.advance();
                c.nest += 1;
                in_brace = true;
                continue;
            },
            .r_brace => {
                if (!in_brace) break;
                c.nest -= 1;
                c.advance();
                in_brace = false;
                continue;
            },
            else => {}, // else: any other token starts an item
        }
        first = false;
        if (c.peek() == .eof) return unexpected(ctx, c);
        try item(S, ctx, c, end, &row, &seen, &next_pos);
    }
    assert(!in_brace or end == .line);
    const missing = try finish(S, ctx, &row, seen, at0);
    if (missing) return error.Syntax;
    return row;
}

/// Steps over one value the reader will not read. The value ends where
/// the next token cannot continue it: at the end of the items (`.line`:
/// the line's end or a brace; `.paren`: a `,` or the closing `)`), at a
/// `word =`, or at an operand that follows an operand (`[1, 2] uic` ends
/// before `uic`). Brackets are balanced.
pub fn skipValue(c: *Cursor, end: End) void {
    assert(c.tags[c.tags.len - 1] == .eof);
    var depth: u32 = 0;
    var after_operand = false;
    // Bound: every pass steps over one token; the rows end with `eof`.
    while (true) {
        assert(c.pos < c.tags.len);
        const t = c.tags[c.pos];
        switch (t) {
            .eof => return,
            .l_paren, .l_bracket => {
                // A bracket after an operand starts a new item, unless it
                // is a call's (`f(`).
                if (depth == 0 and after_operand and !(t == .l_paren and c.pos > 0 and c.starts[c.pos] == lexer.tokenEnd(c.src, c.tags[c.pos - 1], c.starts[c.pos - 1]))) return;
                depth += 1;
                after_operand = false;
            },
            .r_paren, .r_bracket => {
                if (depth == 0) return;
                depth -= 1;
                after_operand = true;
            },
            .newline => if (depth == 0 and c.nest == 0) return,
            .l_brace, .r_brace => if (depth == 0) return,
            .comma => {
                if (depth == 0 and end == .paren) return;
                after_operand = false;
            },
            .word, .number, .string => {
                if (depth == 0 and (after_operand or (t == .word and c.peekNext() == .equal))) return;
                after_operand = true;
            },
            else => after_operand = false, // else: an operator, which continues the value
        }
        c.advance();
    }
}

// ---- private ----

/// The slot kind of field type `F` (through an optional), or null for a
/// flag and an enum.
fn kindOf(comptime F: type) ?std.meta.Tag(schema.Slot) {
    const T = if (@typeInfo(F) == .optional) @typeInfo(F).optional.child else F;
    if (T == bool or @typeInfo(T) == .@"enum") return null;
    return std.meta.activeTag(T.slot);
}

fn unexpected(ctx: anytype, c: *Cursor) Error {
    assert(c.pos < c.tags.len);
    assert(c.at() <= c.src.len);
    try ctx.problem(.{ .code = .unexpected, .field = Problem.no_field, .at = c.at() });
    return error.Syntax;
}

/// Reads one item: a keyed setting, a flag, a subject or an open setting.
fn item(comptime S: type, ctx: anytype, c: *Cursor, end: End, row: *S, seen: *u64, next_pos: *usize) Error!void {
    const I = Info(S);
    assert(next_pos.* <= I.pos.len);
    assert(c.pos < c.tags.len);
    const at = c.at();
    const t = c.peek();
    const keyed = t == .word and c.peekNext() == .equal;
    if (t == .word) if (I.keys.get(c.text())) |k| {
        const bit = @as(u64, 1) << @intCast(k);
        const is_flag = I.flags & bit != 0;
        if (keyed or is_flag) {
            if (seen.* & bit != 0) try ctx.problem(.{ .code = .repeated_key, .field = k, .at = at });
            seen.* |= bit;
            c.advance();
            if (keyed) c.advance();
            if (is_flag) {
                if (keyed) {
                    try ctx.problem(.{ .code = .wrong_kind, .field = k, .at = at });
                    skipValue(c, end);
                }
                inline for (I.names, I.types, 0..) |name, F, i| {
                    if (F == bool and i == k) @field(row, name) = true;
                }
                return;
            }
            inline for (I.names, I.types, 0..) |name, F, i| {
                if (i == k) {
                    const T = if (@typeInfo(F) == .optional) @typeInfo(F).optional.child else F;
                    if (T != bool) @field(row, name) = try ctx.slot(T, c);
                }
            }
            return;
        }
    };
    if (keyed and I.open == null) {
        try ctx.problem(.{ .code = .unknown_key, .field = Problem.no_field, .at = at });
        c.advance();
        c.advance();
        skipValue(c, end);
        return;
    }
    if (!keyed and next_pos.* < I.pos.len) {
        const k = I.pos[next_pos.*];
        const bit = @as(u64, 1) << @intCast(k);
        const given = seen.* & bit != 0;
        seen.* |= bit;
        inline for (I.names, I.types, 0..) |name, F, i| {
            if (i == k) {
                const T = if (@typeInfo(F) == .optional) @typeInfo(F).optional.child else F;
                if (comptime kindOf(F) == .many) {
                    // A `Many` subject takes every value left: none repeats it.
                    try ctx.push(T, c, &@field(row, name));
                } else {
                    // A subject already given by its key.
                    if (given and I.flags & bit == 0) try ctx.problem(.{ .code = .repeated_key, .field = k, .at = at });
                    if (T != bool) @field(row, name) = try ctx.slot(T, c);
                    next_pos.* += 1;
                }
            }
        }
        return;
    }
    if (I.open) |k| {
        inline for (I.names, I.types, 0..) |name, F, i| {
            if (i == k) try ctx.open(F, c, &@field(row, name));
        }
        seen.* |= @as(u64, 1) << @intCast(k);
        return;
    }
    try ctx.problem(.{ .code = .arity, .field = Problem.no_field, .at = at });
    const before = c.pos;
    skipValue(c, end);
    // A token no item starts with would stop the skip at once: step over it.
    if (c.pos == before) {
        if (c.peek() == .eof) return error.Syntax;
        c.advance();
    }
}

/// Reports missing keys, open-setting counts and broken rules. Returns
/// whether a required key is missing.
fn finish(comptime S: type, ctx: anytype, row: *const S, seen: u64, at: u32) Allocator.Error!bool {
    const I = Info(S);
    assert(I.names.len <= 64);
    assert(I.flags & I.required == 0);
    var missing = I.required & ~seen;
    inline for (I.names, I.types, 0..) |name, F, i| {
        if (comptime kindOf(F) == .open) {
            const n = @field(row, name).len;
            const count = F.slot.open;
            if (n < count.min) missing |= @as(u64, 1) << i;
            if (n > count.max) try ctx.problem(.{ .code = .arity, .field = i, .at = at });
        }
    }
    var m = missing;
    // Bound: one pass per set bit, at most 64.
    while (m != 0) : (m &= m - 1) try ctx.problem(.{ .code = .missing_key, .field = @intCast(@ctz(m)), .at = at });
    for (I.rules) |rule| {
        const a = seen & rule.a;
        const b = seen & rule.b;
        const bad: ?struct { Code, u64 } = switch (rule.kind) {
            .requires => if (a != 0 and b != rule.b) .{ .needs_earlier_argument, rule.b & ~seen } else null,
            .requires_any => if (a != 0 and b == 0) .{ .needs_earlier_argument, rule.b } else null,
            .excludes => if (a != 0 and b != 0) .{ .not_expressible, b } else null,
            .together => if (a != 0 and a != rule.a) .{ .needs_earlier_argument, rule.a & ~seen } else null,
            .one_of => if (a == 0) .{ .not_expressible, rule.a } else if (@popCount(a) > 1) .{ .not_expressible, a & (a - 1) } else null,
            .at_most_one => if (@popCount(a) > 1) .{ .not_expressible, a & (a - 1) } else null,
        };
        if (bad) |x| {
            assert(x[1] != 0);
            try ctx.problem(.{ .code = x[0], .field = @intCast(@ctz(x[1])), .at = at });
        }
    }
    return missing != 0;
}
