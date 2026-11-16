//! The slot readers of the ESPice reader: what the generic filler calls
//! for every value. In: a slot type of the schema and a `Cursor` at the
//! value. Out: the value in the type's stored form, its rows appended to
//! the `Deck`, and one `core.Diag` row per problem. One body per slot
//! kind serves every statement; nothing here knows a directive.
//! A sequence being read keeps its elements on a scratch stack and moves
//! them to `Deck.words` when it closes, so every sequence is contiguous
//! however its elements nest.
//! Cites: docs/using/language.md "Types", "Names", "Ranges",
//! "Expressions"; compiler-construction rules 4 and 7.
//!
//! Contents:
//! - `pub const Error`
//! - `pub const Reader`: `slot`, `open`, `push`, `problem`, `filled`,
//!   `store`, `name`, `report`, `fail`

const std = @import("std");
const core = @import("core");
const lexer = @import("lexer.zig");
const number = @import("number.zig");
const expr = @import("expr.zig");
const schema = @import("schema.zig");
const calls = @import("schema_calls.zig");
const fill = @import("fill.zig");
const rows = @import("rows.zig");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const Cursor = lexer.Cursor;
const Code = core.diag.Code;

/// `Syntax`: the statement cannot be read; a `Diag` row says why. The
/// caller skips the statement.
pub const Error = fill.Error;

comptime {
    // The schema names quantities and modes without importing their owners.
    for (@typeInfo(schema.Q).@"enum".field_names, @typeInfo(number.Quantity).@"enum".field_names) |a, b| assert(std.mem.eql(u8, a, b));
    for (@typeInfo(schema.Reads).@"enum".field_names, @typeInfo(expr.Mode).@"enum".field_names) |a, b| assert(std.mem.eql(u8, a, b));
    assert(schema.none == core.expr.none);
}

/// The reader of one file's values: where rows go and what is being read.
pub const Reader = struct {
    /// The deck's arena.
    gpa: Allocator,
    deck: *rows.Deck,
    file: core.diag.FileId,
    src: []const u8,
    /// The file's token columns, for a problem's length.
    tags: []const lexer.Tag = &.{},
    starts: []const u32 = &.{},
    /// Elements of the sequences still open, in word form.
    scratch: std.ArrayList(u32) = .empty,
    /// The expression reader's rows, drained after each expression.
    problems: std.ArrayList(expr.Problem) = .empty,
    /// The key names of the struct being filled.
    keys: []const []const u8 = &.{},
    /// The first word of the key of every open setting of the statement
    /// being read, one per setting: the dense column the repeated-key
    /// search reads. Only a statement's own struct has open settings.
    key_heads: std.ArrayList(u32) = .empty,
    /// Structs being filled: 1 for a statement, more inside its calls.
    depth: u32 = 0,
    /// Byte offset of the statement being read.
    stmt_at: u32 = 0,

    /// Reads one value of slot type `T` at the cursor. The filler's
    /// `ctx.slot`.
    pub fn slot(r: *Reader, comptime T: type, c: *Cursor) Error!T {
        assert(c.pos < c.tags.len);
        assert(r.tags.len == c.tags.len);
        if (@typeInfo(T) == .@"enum") return r.word(T, c);
        return switch (comptime std.meta.activeTag(T.slot)) {
            .value => .{ .v = try r.value(T.slot.value, c) },
            .string => r.string(c),
            .name, .ref => .{ .n = try r.name(c, false) },
            .node => .{ .n = try r.name(c, true) },
            .probe => r.probe(T, c),
            .range => .{ .id = try r.range(T.slot.range, c) },
            .list => r.sequence(T, c, .l_bracket, .r_bracket, true),
            .tuple => r.sequence(T, c, .l_paren, .r_paren, true),
            .group => r.sequence(T, c, .l_paren, .r_paren, false),
            .pair => r.pair(T, c),
            .either => if (r.admits(T.A, c)) .{ .a = try r.slot(T.A, c) } else .{ .b = try r.slot(T.B, c) },
            .calls => r.call(T, c),
            .func_def => r.funcDef(c),
            // The filler reads these through `push` and `open`: no key
            // names them, and it instantiates this prong for no call.
            .many, .open => unreachable,
        };
    }

    /// Reads one `key = value` setting of open field type `O` and adds it
    /// to `into`. A key already given in this struct is `repeated_key`.
    /// The filler's `ctx.open`.
    pub fn open(r: *Reader, comptime O: type, c: *Cursor, into: *O) Error!void {
        const Row = rows.Item(O);
        const w = comptime rows.width(Row);
        const kw = comptime rows.width(O.Key);
        // Only a statement's own struct has open settings (`call` refuses
        // one in a call), so its rows are all that `scratch` holds here.
        assert(r.depth == 1);
        assert(r.scratch.items.len % w == 0);
        const at = c.at();
        const key = try r.slot(O.Key, c);
        if (!c.eat(.equal)) return r.fail(.unexpected, c);
        const val = try r.slot(O.Val, c);
        var words: [w]u32 = undefined;
        rows.put(Row, .{ .key = key, .val = val }, &words);
        // The search is std's vector search over one dense column, the
        // keys' first words; a hit is confirmed on the key's other words.
        const heads = r.key_heads.items;
        assert(heads.len == r.scratch.items.len / w);
        var from: usize = 0;
        // Bound: every pass moves `from` past one hit.
        while (std.mem.findScalarPos(u32, heads, from, words[0])) |j| : (from = j + 1) {
            if (std.mem.eql(u32, r.scratch.items[j * w + 1 ..][0 .. kw - 1], words[1..kw])) {
                try r.report(.repeated_key, at, 0);
                break;
            }
        }
        try r.key_heads.append(r.gpa, words[0]);
        try r.scratch.appendSlice(r.gpa, &words);
        into.len += 1;
    }

    /// Reads one positional value of `Many` field type `M` and adds it to
    /// `into`. The filler's `ctx.push`.
    pub fn push(r: *Reader, comptime M: type, c: *Cursor, into: *M) Error!void {
        assert(r.depth == 1);
        assert(r.key_heads.items.len == 0);
        try r.pushItem(M.Elem, try r.slot(M.Elem, c));
        into.len += 1;
    }

    /// Takes one of the filler's rows as a `Diag` row: the code by the
    /// table below, the key's name as the row's `arg`. A missing key or a
    /// broken rule of a statement is placed at the statement; of a call,
    /// at its first argument. The filler's `ctx.problem`.
    pub fn problem(r: *Reader, p: fill.Problem) Allocator.Error!void {
        assert(r.depth > 0);
        assert(p.field == fill.Problem.no_field or p.field < r.keys.len);
        var code: Code = switch (p.code) {
            .unknown_key => .unknown_key,
            .repeated_key => .repeated_key,
            .missing_key => .missing_key,
            .extra_value => .arity,
            .flag_value => .wrong_kind,
            .unexpected => .unexpected,
            .rule_requires, .rule_requires_any, .rule_together => .needs_earlier_argument,
            .rule_excludes, .rule_one_of, .rule_at_most_one => .not_expressible,
        };
        var at = p.at;
        switch (p.code) {
            .unknown_key => if (std.mem.eql(u8, r.src[at..][0..r.lenAt(at)], "sweep")) {
                code = .sweep_not_taken;
            },
            .repeated_key, .extra_value, .flag_value, .unexpected => {},
            else => if (r.depth == 1) {
                // else: a missing key or a rule, which no one token shows
                at = r.stmt_at;
            },
        }
        const arg = if (p.field == fill.Problem.no_field) 0 else (try expr.intern(r.out(), r.keys[p.field])).index();
        try r.report(code, at, arg);
    }

    /// Fills one `S` (the filler's `fill`) and closes its open settings
    /// or `Many` values: they move from the scratch stack to
    /// `Deck.words` and the field's `start` is set.
    pub fn filled(r: *Reader, comptime S: type, c: *Cursor, end: fill.End) Error!S {
        const I = fill.Info(S);
        comptime {
            var growing: u32 = 0;
            for (I.types) |F| growing += @intFromBool(isGrowing(F));
            if (growing > 1) @compileError(@typeName(S) ++ " has two growing fields");
        }
        assert(end == .line or c.nest > 0);
        const mark = r.scratch.items.len;
        const saved = r.keys;
        r.keys = I.names;
        r.depth += 1;
        defer {
            r.keys = saved;
            r.depth -= 1;
        }
        var row = try fill.fill(S, r, c, end);
        inline for (I.names, I.types) |field, F| {
            if (comptime isGrowing(F)) @field(row, field).start = try r.close(mark);
        }
        assert(r.scratch.items.len == mark);
        return row;
    }

    /// Appends `v` to `Deck.words` in word form; returns its first word.
    pub fn store(r: *Reader, comptime T: type, v: T) Allocator.Error!u32 {
        const w = comptime rows.width(T);
        assert(r.deck.words.items.len <= rows.none - w);
        const start: u32 = @intCast(r.deck.words.items.len);
        rows.put(T, v, try r.deck.words.addManyAsSlice(r.gpa, w));
        assert(r.deck.words.items.len == start + w);
        return start;
    }

    /// Reads a name: a word, a quoted name, or (for a node, `digits`)
    /// a number written with digits only.
    pub fn name(r: *Reader, c: *Cursor, digits: bool) Error!core.Name {
        assert(c.pos < c.tags.len);
        const t = c.peek();
        const text = c.text();
        const body = switch (t) {
            .word => text,
            .number => if (digits and allDigits(text)) text else return r.fail(.wrong_kind, c),
            .string => blk: {
                const inner = unquoted(text);
                if (inner.len == 0 or std.mem.findAny(u8, inner, " ()=,\"{}") != null) {
                    try r.report(.bad_quoted_name, c.at(), 0);
                    if (inner.len == 0) return error.Syntax;
                }
                break :blk inner;
            },
            else => return r.fail(.wrong_kind, c), // else: no other token is a name
        };
        assert(body.len > 0);
        const n = try expr.intern(r.out(), body);
        c.advance();
        return n;
    }

    /// Appends one `Diag` row for `code` at byte `at` of this file; its
    /// length is the token's that starts there.
    pub fn report(r: *Reader, code: Code, at: u32, arg: u32) Allocator.Error!void {
        assert(at <= r.src.len);
        try r.deck.diags.append(r.gpa, .{ .code = code, .file = r.file, .at = at, .len = r.lenAt(at), .arg = arg });
        assert(r.deck.diags.items.len > 0);
    }

    /// Reports `code` at the cursor's token and returns `Syntax`.
    pub fn fail(r: *Reader, code: Code, c: *Cursor) Error {
        assert(c.pos < c.tags.len);
        assert(core.diag.info(code).severity == .err);
        const really: Code = if (c.tags[c.pos] == .eof and code == .unexpected) .unclosed else code;
        try r.report(really, c.at(), 0);
        return error.Syntax;
    }

    // ---- private ----

    fn out(r: *Reader) expr.Out {
        return .{ .gpa = r.gpa, .names = &r.deck.names, .tape = &r.deck.tape, .nums = &r.deck.nums, .exprs = &r.deck.exprs, .problems = &r.problems };
    }

    /// The length of the token that starts at byte `at`, 0 when none does.
    fn lenAt(r: *const Reader, at: u32) u16 {
        assert(r.tags.len == r.starts.len);
        var lo: usize = 0;
        var hi: usize = r.starts.len;
        // Bound: the range halves each pass.
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            if (r.starts[mid] < at) lo = mid + 1 else hi = mid;
        }
        if (lo == r.starts.len or r.starts[lo] != at) return 0;
        const end = lexer.tokenEnd(r.src, r.tags[lo], at);
        assert(end >= at);
        return @intCast(@min(end - at, std.math.maxInt(u16)));
    }

    /// An enum word: `method=gear`.
    fn word(r: *Reader, comptime T: type, c: *Cursor) Error!T {
        assert(@typeInfo(T) == .@"enum");
        assert(c.pos < c.tags.len);
        if (c.peek() != .word) return r.fail(.wrong_kind, c);
        const v = std.meta.stringToEnum(T, c.text()) orelse return r.fail(.unknown_word, c);
        c.advance();
        return v;
    }

    /// An expression checked as `d` says; returns the `Val`'s bits.
    fn value(r: *Reader, d: schema.ValueSlot, c: *Cursor) Error!u32 {
        // Every expression's rows were drained before the next one starts.
        assert(r.problems.items.len == 0);
        const at = c.at();
        const got = expr.read(c, r.out(), @fromBackingInt(@backingInt(d.reads)));
        for (r.problems.items) |p| {
            const code: Code = switch (p.code) {
                .keyed_argument => .wrong_kind,
                inline else => |tag| @field(Code, @tagName(tag)),
            };
            try r.report(code, p.at, 0);
        }
        r.problems.clearRetainingCapacity();
        const v = try got;
        if (v.tag != .num) {
            if (d.literal) try r.report(.wrong_kind, at, 0);
            return @bitCast(v);
        }
        const n = r.deck.nums.get(v.ix);
        if (n.unit) |u| {
            const q = number.quantityOf(u);
            const ok = d.any_unit or (d.pct and u == .pct) or
                (d.source_unit and (q == .voltage or q == .current)) or
                (d.q != .none and @backingInt(q) == @backingInt(d.q));
            if (!ok) try r.report(.wrong_unit, at, 0);
        }
        if (d.int and n.value != @trunc(n.value)) try r.report(.fraction, at, 0);
        assert(v.ix < r.deck.nums.len);
        return @bitCast(v);
    }

    fn string(r: *Reader, c: *Cursor) Error!schema.String {
        assert(c.pos < c.tags.len);
        if (c.peek() != .string) return r.fail(.wrong_kind, c);
        const inner = unquoted(c.text());
        const at = c.at() + 1;
        assert(at + inner.len <= r.src.len);
        c.advance();
        return .{ .at = at, .len = @intCast(inner.len) };
    }

    /// `f(a)` or `f(a, b)`: the probes slot kind `T.slot.probe` takes.
    fn probe(r: *Reader, comptime T: type, c: *Cursor) Error!T {
        const kind: schema.ProbeKind = T.slot.probe;
        if (!probeAhead(kind, c)) return r.fail(.wrong_kind, c);
        const f = std.meta.stringToEnum(schema.ProbeFn, c.text()).?;
        c.advance();
        c.advance();
        c.nest += 1;
        const a = (try r.name(c, true)).index();
        var b: u32 = schema.none;
        const two = kind != .single and f != .i and f != .lstb;
        if (two and c.eat(.comma)) b = (try r.name(c, true)).index();
        if (f == .op and b == schema.none) return r.fail(.arity, c);
        if (!c.eat(.r_paren)) return r.fail(.unexpected, c);
        assert(c.nest > 0);
        c.nest -= 1;
        assert(a != schema.none);
        return .{ .f = f, .a = a, .b = b };
    }

    /// A range: a list, or `lin(...)`, `dec(...)`, `oct(...)`. A form
    /// the slot does not take is `wrong_kind`. Returns its row's id.
    fn range(r: *Reader, forms: schema.RangeForms, c: *Cursor) Error!u32 {
        assert(c.pos < c.tags.len);
        const at = c.at();
        const row: rows.Range = if (c.peek() == .l_bracket)
            .{ .list = try r.slot(@FieldType(rows.Range, "list"), c) }
        else
            .{ .call = try r.call(calls.RangeCall, c) };
        const ok = switch (row) {
            .list => forms.list,
            .call => |call_| switch (call_) {
                .lin => |x| if (x.step != null) forms.lin_step else forms.lin_n,
                .dec => forms.dec,
                .oct => forms.oct,
            },
        };
        if (!ok) try r.report(.wrong_kind, at, 0);
        const id = try r.store(rows.Range, row);
        assert(id < r.deck.words.items.len);
        return id;
    }

    /// `open` elements `close`: separated by commas (required, one may
    /// trail) or by blanks. A count outside the type's bounds is `arity`
    /// at `open`.
    fn sequence(r: *Reader, comptime L: type, c: *Cursor, comptime open_tag: lexer.Tag, comptime close_tag: lexer.Tag, comptime commas: bool) Error!L {
        const at = c.at();
        if (!c.eat(open_tag)) return r.fail(.wrong_kind, c);
        c.nest += 1;
        const mark = r.scratch.items.len;
        var n: u32 = 0;
        // Bound: every pass reads one element or leaves.
        while (c.peek() != close_tag) {
            if (commas and n > 0) {
                if (!c.eat(.comma)) return r.fail(.unexpected, c);
                if (c.peek() == close_tag) break;
            }
            if (c.peek() == .eof) return r.fail(.unclosed, c);
            try r.pushItem(L.Elem, try r.slot(L.Elem, c));
            n += 1;
        }
        c.advance();
        assert(c.nest > 0);
        c.nest -= 1;
        const count: schema.Slot.Count = switch (L.slot) {
            .list, .tuple => |bounds| bounds,
            else => .{}, // else: a group, which has no bounds
        };
        if (n < count.min or n > count.max) try r.report(.arity, at, 0);
        assert(r.scratch.items.len == mark + n * comptime rows.width(L.Elem));
        return .{ .start = try r.close(mark), .len = n };
    }

    /// `(a, b)`.
    fn pair(r: *Reader, comptime T: type, c: *Cursor) Error!T {
        assert(c.pos < c.tags.len);
        if (!c.eat(.l_paren)) return r.fail(.wrong_kind, c);
        c.nest += 1;
        const a = try r.slot(T.A, c);
        if (!c.eat(.comma)) return r.fail(.unexpected, c);
        const b = try r.slot(T.B, c);
        if (!c.eat(.r_paren)) return r.fail(.unexpected, c);
        assert(c.nest > 0);
        c.nest -= 1;
        return .{ .a = a, .b = b };
    }

    /// Whether the value at the cursor is an `A` of an `Either(A, B)`,
    /// told by its first tokens alone: an enum's word, a member call's
    /// name before `(`, a probe the kind takes, a `[`, a range (a `[` or
    /// `lin(`, `dec(`, `oct(`), a string, or a parenthesis whose own
    /// level holds a comma.
    fn admits(r: *Reader, comptime A: type, c: *Cursor) bool {
        _ = r;
        const t = c.peek();
        assert(c.pos < c.tags.len);
        if (@typeInfo(A) == .@"enum") return t == .word and std.meta.stringToEnum(A, c.text()) != null;
        return switch (comptime std.meta.activeTag(A.slot)) {
            .calls => callAhead(c) and std.meta.stringToEnum(std.meta.Tag(A), c.text()) != null,
            .probe => probeAhead(A.slot.probe, c),
            .pair, .tuple => commaAhead(c),
            .list => t == .l_bracket,
            .range => t == .l_bracket or (callAhead(c) and std.meta.stringToEnum(std.meta.Tag(calls.RangeCall), c.text()) != null),
            .string => t == .string,
            else => @compileError("an Either cannot choose a " ++ @typeName(A)),
        };
    }

    /// `name(args)`: the union member the name picks, its arguments
    /// filled as a struct. A name that is no member is `unknown_word`.
    fn call(r: *Reader, comptime U: type, c: *Cursor) Error!U {
        if (!callAhead(c)) return r.fail(.wrong_kind, c);
        const tag = std.meta.stringToEnum(std.meta.Tag(U), c.text()) orelse return r.fail(.unknown_word, c);
        assert(c.peekNext() == .l_paren);
        c.advance();
        c.advance();
        c.nest += 1;
        switch (tag) {
            inline else => |t| {
                const M = @FieldType(U, @tagName(t));
                comptime {
                    // A call's settings are all named: the scratch stack and
                    // the key column belong to the statement's own struct.
                    for (fill.Info(M).types) |F| if (isGrowing(F)) @compileError(@typeName(M) ++ ": a call takes no open settings and no Many");
                }
                const args = try r.filled(M, c, .paren);
                if (!c.eat(.r_paren)) return r.fail(.unexpected, c);
                assert(c.nest > 0);
                c.nest -= 1;
                return @unionInit(U, @tagName(t), args);
            },
        }
    }

    /// `name(a, b) = body`. The body may read the circuit: where the
    /// function is called decides whether that is allowed.
    fn funcDef(r: *Reader, c: *Cursor) Error!schema.FuncDef {
        if (!callAhead(c)) return r.fail(.unexpected, c);
        const fname = try r.name(c, false);
        c.advance();
        c.nest += 1;
        const mark = r.scratch.items.len;
        var n: u32 = 0;
        // Bound: every pass reads one formal or leaves.
        while (c.peek() != .r_paren) : (n += 1) {
            if (n > 0 and !c.eat(.comma)) return r.fail(.unexpected, c);
            if (c.peek() != .word) return r.fail(.unexpected, c);
            try r.pushItem(core.Name, try r.name(c, false));
        }
        c.advance();
        assert(c.nest > 0);
        c.nest -= 1;
        const formals = try r.close(mark);
        if (!c.eat(.equal)) return r.fail(.unexpected, c);
        const body = try r.value(schema.Behav.slot.value, c);
        assert(r.scratch.items.len == mark);
        return .{ .name = fname, .formals_start = formals, .formals_len = n, .body = body };
    }

    fn pushItem(r: *Reader, comptime E: type, v: E) Allocator.Error!void {
        const w = comptime rows.width(E);
        const before = r.scratch.items.len;
        rows.put(E, v, try r.scratch.addManyAsSlice(r.gpa, w));
        assert(r.scratch.items.len == before + w);
    }

    /// Moves the scratch stack above `mark` to `Deck.words`; returns
    /// where it starts there.
    fn close(r: *Reader, mark: usize) Allocator.Error!u32 {
        assert(mark <= r.scratch.items.len);
        const start: u32 = @intCast(r.deck.words.items.len);
        try r.deck.words.appendSlice(r.gpa, r.scratch.items[mark..]);
        r.scratch.shrinkRetainingCapacity(mark);
        assert(r.deck.words.items.len >= start);
        return start;
    }
};

// ---- private ----

/// Whether a field type grows by one row per item of its statement.
fn isGrowing(comptime F: type) bool {
    const T = if (@typeInfo(F) == .optional) @typeInfo(F).optional.child else F;
    if (T == bool or @typeInfo(T) == .@"enum") return false;
    return T.slot == .open or T.slot == .many;
}

fn allDigits(text: []const u8) bool {
    assert(text.len > 0);
    for (text) |ch| if (!std.ascii.isDigit(ch)) return false;
    return true;
}

/// A string token's text without its quotes (the closing one may be
/// missing: the lexer reported it).
fn unquoted(text: []const u8) []const u8 {
    assert(text.len >= 1);
    assert(text[0] == '"');
    const closed = text.len >= 2 and text[text.len - 1] == '"';
    return text[1 .. text.len - @intFromBool(closed)];
}

/// Whether the cursor is on `name(`, the name and the parenthesis joined.
fn callAhead(c: *Cursor) bool {
    assert(c.pos < c.tags.len);
    const yes = c.peek() == .word and c.glued() and c.peekNext() == .l_paren;
    assert(!yes or c.pos + 1 < c.tags.len);
    return yes;
}

/// Whether the cursor is on a probe that slot kind `kind` takes.
fn probeAhead(kind: schema.ProbeKind, c: *Cursor) bool {
    if (!callAhead(c)) return false;
    const f = std.meta.stringToEnum(schema.ProbeFn, c.text()) orelse return false;
    assert(c.peekNext() == .l_paren);
    return switch (kind) {
        .v, .single => f == .v,
        .vi => f == .v or f == .i,
        .any => f != .lstb,
        .meas => f != .v and f != .i and f != .op,
    };
}

/// Whether the cursor is on a `(` whose own level holds a comma before
/// its `)`. O(the group's tokens).
fn commaAhead(c: *Cursor) bool {
    if (c.peek() != .l_paren) return false;
    assert(c.tags[c.tags.len - 1] == .eof);
    var depth: u32 = 0;
    // Bound: the rows end with `eof`.
    for (c.tags[c.pos..]) |t| switch (t) {
        .l_paren, .l_bracket => depth += 1,
        .r_paren, .r_bracket => {
            depth -= 1;
            if (depth == 0) return false;
        },
        .comma => if (depth == 1) return true,
        .eof => return false,
        else => {}, // else: a token that neither nests nor separates
    };
    unreachable;
}
