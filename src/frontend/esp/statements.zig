//! The statements of one ESPice file. In: a `slots.Reader` over the
//! file's bytes. Out: one `Stmt` row per statement that reads, in file
//! order, with its typed row; block owners closed over their statements;
//! and one `core.Diag` row per problem. A statement with a problem is
//! skipped and the next one is read: nothing here stops at the first
//! error, recurses on the file's nesting, or reads a token twice except
//! to skip a statement that failed.
//! Cites: docs/using/language.md "Files and statements", "Structure",
//! "Not in the language", "What is checked, and when";
//! compiler-construction rules 5 (recovery) and 7 (depth caps).
//!
//! Contents:
//! - `pub const lex`
//! - `pub const block_depth_max`
//! - `pub const Once`
//! - `pub const Counts`
//! - `pub fn count(tags: []const lexer.Tag) Counts`
//! - `pub fn nameBound(names: *const core.InternPool, n: Counts) u32`
//! - `pub fn isRetired(word: []const u8) bool`
//! - `pub fn read(r: *slots.Reader, once: *Once, top: bool) Allocator.Error!void`

const std = @import("std");
const core = @import("core");
const lexer = @import("lexer.zig");
/// The one place the reader names its lexer: the vector lexer. The scalar
/// `lexer.lex`, its oracle and its fallback, has the same signature and
/// gives the same rows; it replaces it by this line alone.
pub const lex = @import("lexer_simd.zig").lex;
const schema = @import("schema.zig");
const devices = @import("schema_devices.zig");
const fill = @import("fill.zig");
const rows = @import("rows.zig");
const slots = @import("slots.zig");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const Cursor = lexer.Cursor;
const Directive = schema.Directive;
const Error = slots.Error;

/// Blocks nested deeper than this are refused with `too_deep`; their
/// statements are still read, at the deepest level kept.
pub const block_depth_max = 64;

/// The directives a deck has seen, for the ones that stand at most once.
pub const Once = std.EnumSet(Directive);

/// What a file's tokens say about its tables before a statement is
/// read: the capacity the tables are sized from, and nothing else.
pub const Counts = struct {
    /// `directive` tokens: one per directive statement.
    directives: u32,
    /// Words and strings that start a statement and are followed by `(`.
    instances: u32,
    /// `number` tokens.
    numbers: u32,
};

/// The SPICE dot words the language has no statement for, and the two
/// spellings it dropped (`espice`, `vec`): `retired`, not
/// `unknown_directive`.
const retired_words = std.StaticStringMap(void).initComptime(.{
    .{"end"},     .{"ends"},      .{"endl"},       .{"endif"},        .{"enddata"},
    .{"print"},   .{"plot"},      .{"graph"},      .{"width"},        .{"csparam"},
    .{"pat"},     .{"protect"},   .{"unprotect"},  .{"prot"},         .{"unprot"},
    .{"control"}, .{"endc"},      .{"store"},      .{"temp"},         .{"macro"},
    .{"eom"},     .{"parameter"}, .{"parameters"}, .{"options"},      .{"opt"},
    .{"opts"},    .{"measure"},   .{"inc"},        .{"osdi_include"}, .{"pre_osdi"},
    .{"espice"},  .{"vec"},
});

/// One open block: its owner and what its statements may be.
const Frame = struct {
    /// The statement that owns the block; `rows.none` for the file itself
    /// and for an owner that did not read.
    owner: u32 = rows.none,
    /// The kind of the last statement read at this level.
    prev: ?rows.Kind = null,
    /// When set, only these directives may still come at this level.
    only: ?[]const Directive = null,
};

/// The reader of one file's statements.
const File = struct {
    r: *slots.Reader,
    c: *Cursor,
    once: *Once,
    /// The deck's own file, not an included one.
    top: bool,
    /// Open blocks; row 0 is the file.
    frames: std.ArrayList(Frame) = .empty,
    /// Blocks open past `block_depth_max`, which have no frame.
    over: u32 = 0,
    /// The statement being read owns a block.
    owner: bool = false,

    fn run(f: *File) Allocator.Error!void {
        const c = f.c;
        try f.frames.append(f.r.gpa, .{});
        // Bound: every pass steps over at least one token.
        while (true) {
            assert(c.nest == 0);
            assert(f.frames.items.len >= 1);
            while (c.tags[c.pos] == .newline) c.pos += 1;
            const start = c.pos;
            f.owner = false;
            f.r.scratch.clearRetainingCapacity();
            f.r.key_heads.clearRetainingCapacity();
            f.r.stmt_at = c.at();
            const done: Error!void = switch (c.tags[c.pos]) {
                .eof => break,
                .r_brace => f.closeBlock(),
                .directive => f.directive(),
                .word, .string => f.instance(),
                else => f.r.fail(.unexpected, c), // else: no statement starts with this token
            };
            done catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.Syntax => try f.recover(start),
            };
            assert(c.pos > start);
        }
        // Bound: one pass per block left open.
        while (f.frames.items.len > 1) {
            const frame = f.frames.pop().?;
            const stmts = f.r.deck.stmts;
            if (frame.owner != rows.none) stmts.items(.end)[frame.owner] = @intCast(stmts.len);
            try f.r.report(.unclosed, if (frame.owner != rows.none) stmts.items(.at)[frame.owner] else c.at(), 0);
        }
    }

    /// `}`: closes the innermost block.
    fn closeBlock(f: *File) Error!void {
        const c = f.c;
        assert(c.tags[c.pos] == .r_brace);
        const at = c.at();
        c.pos += 1;
        if (f.over > 0) {
            f.over -= 1;
            return;
        }
        if (f.frames.items.len == 1) return f.r.report(.stray_close, at, 0);
        const frame = f.frames.pop().?;
        const stmts = f.r.deck.stmts;
        if (frame.owner != rows.none) stmts.items(.end)[frame.owner] = @intCast(stmts.len);
        assert(f.frames.items.len >= 1);
    }

    fn directive(f: *File) Error!void {
        const c = f.c;
        assert(c.tags[c.pos] == .directive);
        assert(c.nest == 0);
        const at = c.at();
        const text = c.text()[1..];
        const d = std.meta.stringToEnum(Directive, text) orelse {
            try f.r.report(if (isRetired(text)) .retired else .unknown_directive, at, 0);
            return error.Syntax;
        };
        c.advance();
        switch (d) {
            inline else => |tag| try f.known(tag, at),
        }
    }

    /// Reads the statement of directive `d`, whose word is read.
    fn known(f: *File, comptime d: Directive, at: u32) Error!void {
        const S = schema.SpecOf(d);
        const I = fill.Info(S);
        const c = f.c;
        const deck = f.r.deck;
        assert(at < c.at());
        f.owner = I.body;
        const place: schema.Place = if (@hasDecl(S, "place")) S.place else .{};
        try f.checkPlace(d, place, at);
        const row = try f.r.filled(S, c, .line);
        try f.endStatement(I.body);
        const stmt = try f.append(.of(d), at, try f.r.store(S, row));
        if (place.only_before.len > 0) f.frames.items[f.frames.items.len - 1].only = place.only_before;
        if (d == .include or d == .lib) try deck.includes.append(f.r.gpa, .{ .stmt = stmt, .from = f.r.file, .file = .none });
        if (I.body) try f.openBlock(stmt);
        assert(deck.stmts.len > stmt);
    }

    /// `name (nodes) master setting...`.
    fn instance(f: *File) Error!void {
        const c = f.c;
        const r = f.r;
        const deck = r.deck;
        const at = c.at();
        assert(c.nest == 0);
        assert(!f.owner);
        const frame = &f.frames.items[f.frames.items.len - 1];
        if (frame.only != null) try r.report(.misplaced, at, 0);
        const iname = try r.name(c, false);
        if (!c.eat(.l_paren)) return r.fail(.unexpected, c);
        c.nest += 1;
        const nodes0 = deck.nodes.items.len;
        errdefer deck.nodes.shrinkRetainingCapacity(nodes0);
        // Bound: every pass reads one node or leaves.
        while (c.peek() != .r_paren) {
            if (c.peek() == .eof) return r.fail(.unclosed, c);
            try deck.nodes.append(r.gpa, try r.name(c, true));
        }
        c.advance();
        c.nest -= 1;
        const n_nodes = deck.nodes.items.len - nodes0;
        if (n_nodes > std.math.maxInt(u16)) return r.fail(.arity, c);
        if (c.peek() != .word) return r.fail(.unexpected, c);
        // A master named `modelled` is a model or a subcircuit like any other.
        const prim = std.meta.stringToEnum(devices.Primitive, c.text()) orelse .modelled;
        // A primitive's name is its `prim`: only another master is interned.
        const master = if (prim == .modelled) try r.name(c, false) else core.no_name;
        if (prim != .modelled) c.advance();
        const row = switch (prim) {
            inline else => |p| try r.store(devices.SpecOf(p), try r.filled(devices.SpecOf(p), c, .line)),
        };
        try f.endStatement(false);
        try deck.instances.append(r.gpa, .{ .name = iname, .master = master, .nodes = @intCast(nodes0), .row = row, .n_nodes = @intCast(n_nodes), .prim = prim });
        _ = try f.append(.instance, at, @intCast(deck.instances.len - 1));
    }

    /// What may follow a statement's items: for a block owner its `{`,
    /// else the line's end or the `}` of the block it stands in.
    fn endStatement(f: *File, body: bool) Error!void {
        const c = f.c;
        assert(c.nest == 0);
        assert(c.pos < c.tags.len);
        const ok = switch (c.tags[c.pos]) {
            .l_brace => body,
            .newline, .eof, .r_brace => !body,
            else => false, // else: a token no statement ends before
        };
        if (!ok) return f.r.fail(.unexpected, c);
    }

    fn append(f: *File, kind: rows.Kind, at: u32, row: u32) Allocator.Error!u32 {
        const stmts = &f.r.deck.stmts;
        assert(stmts.len < rows.none);
        const stmt: u32 = @intCast(stmts.len);
        try stmts.append(f.r.gpa, .{ .kind = kind, .at = at, .row = row, .end = stmt + 1 });
        f.frames.items[f.frames.items.len - 1].prev = kind;
        assert(stmts.len == stmt + 1);
        return stmt;
    }

    /// Steps over an owner's `{` and opens its block. Past
    /// `block_depth_max` the block is counted, not opened: `too_deep`.
    fn openBlock(f: *File, owner: u32) Allocator.Error!void {
        const c = f.c;
        assert(c.tags[c.pos] == .l_brace);
        assert(owner == rows.none or owner < f.r.deck.stmts.len);
        const at = c.at();
        c.pos += 1;
        if (f.frames.items.len > block_depth_max) {
            if (f.over == 0) try f.r.report(.too_deep, at, 0);
            f.over += 1;
            return;
        }
        try f.frames.append(f.r.gpa, .{ .owner = owner });
    }

    /// Reports `misplaced` when directive `d` may not stand here. The
    /// statement is read all the same.
    fn checkPlace(f: *File, comptime d: Directive, place: schema.Place, at: u32) Allocator.Error!void {
        const frame = f.frames.items[f.frames.items.len - 1];
        assert(f.frames.items.len >= 1);
        assert(at <= f.r.src.len);
        var ok = true;
        if (place.top_file and !f.top) ok = false;
        if (place.top_level and f.frames.items.len != 1) ok = false;
        if (place.once) {
            if (f.once.contains(d)) ok = false;
            f.once.insert(d);
        }
        if (place.follows.len > 0) {
            const prev = if (frame.prev) |k| k.directive() else null;
            if (prev == null or std.mem.findScalar(Directive, place.follows, prev.?) == null) ok = false;
        }
        if (frame.only) |only| {
            if (std.mem.findScalar(Directive, only, d) == null) ok = false;
        }
        if (!ok) try f.r.report(.misplaced, at, 0);
    }

    /// Skips the statement that starts at token `start` and did not read.
    /// A block owner is skipped to its `{`, whose block then opens with
    /// no owner, or to its line's end. Any other statement is skipped
    /// with its brackets and its settings `{ }` balanced from its first
    /// token, so one that spans lines is skipped whole; a line that
    /// starts with a directive ends the skip all the same (no directive
    /// stands inside brackets), and so does a `}` that is not its own.
    fn recover(f: *File, start: u32) Allocator.Error!void {
        const c = f.c;
        assert(start < c.tags.len);
        assert(c.tags[start] != .eof);
        c.nest = 0;
        c.pos = start;
        var depth: u32 = 0;
        // Bound: every pass steps over one token; the rows end with `eof`.
        while (c.tags[c.pos] != .eof) : (c.pos += 1) {
            switch (c.tags[c.pos]) {
                .newline => if (depth == 0 or f.owner or c.tags[c.pos + 1] == .directive) break,
                .l_paren, .l_bracket => depth += 1,
                .r_paren, .r_bracket => depth -|= 1,
                .l_brace => {
                    if (f.owner) return f.openBlock(rows.none);
                    depth += 1;
                },
                .r_brace => {
                    if (depth == 0 and c.pos > start) break;
                    depth -|= 1;
                },
                else => {}, // else: a token that does not nest
            }
        }
        if (c.pos == start) c.pos += 1;
        assert(c.pos > start);
    }
};

/// Whether `word` (a directive's text without its dot, any case) is a
/// SPICE dot word the language has no statement for.
pub fn isRetired(word: []const u8) bool {
    var buf: [16]u8 = undefined;
    if (word.len == 0 or word.len > buf.len) return false;
    const found = retired_words.has(std.ascii.lowerString(&buf, word));
    assert(!found or std.meta.stringToEnum(Directive, word) == null);
    return found;
}

/// Counts what `Counts` names in one file's tag column. Three plain
/// passes of compares over one byte column, with no branch on the data:
/// the form that vectorizes. A statement starts after a line end, a `{`
/// or a `}`, and at the file's first token. O(tags).
pub fn count(tags: []const lexer.Tag) Counts {
    assert(tags.len >= 1);
    assert(tags.len <= std.math.maxInt(u32));
    assert(tags[tags.len - 1] == .eof);
    // 32-bit counters: eight lanes of a 256-bit register per step.
    var directives: u32 = 0;
    var numbers: u32 = 0;
    for (tags) |t| {
        directives += @intFromBool(t == .directive);
        numbers += @intFromBool(t == .number);
    }
    // The file's first statement has no token before it.
    var instances: u32 = @intFromBool(tags.len >= 2 and isName(tags[0]) & @intFromBool(tags[1] == .l_paren) == 1);
    if (tags.len >= 3) {
        for (tags[0 .. tags.len - 2], tags[1 .. tags.len - 1], tags[2..]) |before, t, after| {
            const starts = @intFromBool(before == .newline) | @intFromBool(before == .l_brace) | @intFromBool(before == .r_brace);
            instances += starts & isName(t) & @intFromBool(after == .l_paren);
        }
    }
    assert(directives <= tags.len);
    assert(instances <= tags.len);
    return .{ .directives = directives, .instances = instances, .numbers = numbers };
}

/// The size `read` reserves the name pool to before a file's statements:
/// the names it holds and two more per instance the file's tokens count
/// (the bound the node table uses). Too high costs memory, 10 bytes a
/// name, and no time; too low is safe, the pool grows. A pool sized once
/// does not hash its stored names again each time it doubles.
pub fn nameBound(names: *const core.InternPool, n: Counts) u32 {
    assert(n.instances <= std.math.maxInt(u32) / 2);
    const bound = @min((names.offs.items.len -| 1) + 2 * @as(usize, n.instances), std.math.maxInt(u32) / 2);
    assert(bound >= names.offs.items.len -| 1 or bound == std.math.maxInt(u32) / 2);
    return @intCast(bound);
}

/// Reads every statement of the file `r` is over, appending its rows
/// and its problems to `r.deck`. `once` is the deck's; `top` says the
/// file is the deck's own. Fails only with `OutOfMemory`.
pub fn read(r: *slots.Reader, once: *Once, top: bool) Allocator.Error!void {
    assert(r.depth == 0);
    assert(r.src.len < std.math.maxInt(u32));
    const lexed = try lex(r.gpa, r.src);
    for (lexed.issues.items) |issue| try r.deck.diags.append(r.gpa, .{ .code = issue.code, .file = r.file, .at = issue.start, .len = issue.len });
    const tokens = lexed.tokens.slice();
    r.ends = tokens.items(.end);
    r.starts = tokens.items(.start);
    // Tables sized once per file from its token counts: a hint, every
    // append below still grows its table when the hint was short.
    const n = count(tokens.items(.tag));
    const deck = r.deck;
    const statements: usize = @as(usize, n.directives) + n.instances;
    try deck.stmts.ensureUnusedCapacity(r.gpa, statements);
    try deck.instances.ensureUnusedCapacity(r.gpa, n.instances);
    try deck.nodes.ensureUnusedCapacity(r.gpa, 2 * @as(usize, n.instances));
    try deck.nums.ensureUnusedCapacity(r.gpa, n.numbers);
    try deck.words.ensureUnusedCapacity(r.gpa, 4 * statements);
    try deck.names.reserve(r.gpa, nameBound(&deck.names, n));
    var c: Cursor = .init(r.src, tokens);
    var file: File = .{ .r = r, .c = &c, .once = once, .top = top };
    try file.run();
    assert(c.tags[c.pos] == .eof);
}

// ---- private ----

/// 1 when a token of tag `t` can be an instance's name.
fn isName(t: lexer.Tag) u1 {
    assert(@sizeOf(lexer.Tag) == 1);
    return @intFromBool(t == .word) | @intFromBool(t == .string);
}
