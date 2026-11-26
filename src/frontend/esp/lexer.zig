//! Stage 1 of the ESPice reader. In: a file's bytes. Out: `Tokens`, one
//! SoA row per token (`tag`, `start`, `end`), and one `Issue` row for
//! every byte run that is no token.
//! Newlines are tokens: a statement ends at one unless a bracket is open
//! (the reader skips them there). Blanks and `//` comments make no token.
//! Cites: docs/using/language.md "Files and statements", "Names",
//! "Numbers and units", "Expressions"; compiler-construction rule 1.
//!
//! Contents:
//! - `pub const Tag`
//! - `pub const Token`
//! - `pub const Tokens`
//! - `pub const Issue`
//! - `pub const codes`
//! - `pub const Lexed`: `deinit`
//! - `pub fn lex(gpa: Allocator, src: []const u8) Allocator.Error!Lexed`
//! - `pub const Cursor`: `init`, `peek`, `peekNext`, `text`, `at`, `glued`, `advance`, `eat`
//! - `pub fn tokenEnd(src: []const u8, tag: Tag, start: u32) u32`
//! - `pub fn text(src: []const u8, tag: Tag, start: u32) []const u8`
//! - `pub fn unescape(arena: Allocator, body: []const u8) Allocator.Error![]const u8`
//! - `pub fn isNameStart(c: u8) bool`
//! - `pub fn isNameChar(src: []const u8, i: usize) bool`

const std = @import("std");
const core = @import("core");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const Code = core.diag.Code;

/// What a token is. Operators are named for their spelling.
pub const Tag = enum(u8) {
    /// A name: a letter or `_`, then letters, digits and `_ . $ # !`.
    word,
    /// `.` and a word: a directive's name, the dot included.
    directive,
    /// Digits, fraction, exponent, suffix letters and `%` in one run
    /// (number.zig reads it).
    number,
    /// `"..."` on one line, quotes included; `\"` and `\\` are escapes.
    string,
    l_paren,
    r_paren,
    l_bracket,
    r_bracket,
    l_brace,
    r_brace,
    comma,
    equal,
    plus,
    minus,
    star,
    star_star,
    slash,
    eq_eq,
    bang_eq,
    lt,
    lt_eq,
    gt,
    gt_eq,
    amp_amp,
    pipe_pipe,
    bang,
    question,
    colon,
    newline,
    eof,
};

/// One token row: its tag, the byte its text starts at and the byte after
/// it. The end is stored, not re-lexed: the reader takes the text of most
/// tokens, and a re-lex per text cost more than the lexing (measured).
pub const Token = struct { tag: Tag, start: u32, end: u32 };

/// A file's tokens, SoA; the last row is always `eof`.
pub const Tokens = std.MultiArrayList(Token);

/// One byte run that is no token: `src[start..][0..len]`, and why (one
/// of `codes`).
pub const Issue = struct { code: Code, start: u32, len: u16 };

/// The codes this stage reports, and no other: `unknown_char`, a byte the
/// language does not use; `unterminated_string`, a `"` with no closing
/// quote on its line (the run goes to the line's end); `spice_operator`,
/// `^`, `<>`, `\`, `'` or a `%` that follows no number; `bad_escape`,
/// inside a string a `\` before a byte that is neither `"` nor `\` (the
/// string is still a token).
pub const codes = [_]Code{ .unknown_char, .unterminated_string, .spice_operator, .bad_escape };

comptime {
    assert(@sizeOf(Tag) == 1);
    // A token is 9 bytes in the SoA store.
    assert(@sizeOf(Tag) + 2 * @sizeOf(u32) == 9);
    assert(@sizeOf(Issue) == 8);
}

/// `lex`'s result. The caller owns both lists (`deinit`).
pub const Lexed = struct {
    tokens: Tokens,
    issues: std.ArrayList(Issue),

    /// Frees both lists.
    pub fn deinit(l: *Lexed, gpa: Allocator) void {
        l.tokens.deinit(gpa);
        l.issues.deinit(gpa);
        l.* = undefined;
    }
};

/// A position in one file's token rows, shared by every stage of the
/// reader. Borrows the rows and the source; `pos` never passes the `eof` row.
pub const Cursor = struct {
    src: []const u8,
    tags: []const Tag,
    starts: []const u32,
    /// The byte after each token's text.
    ends: []const u32,
    /// The row of the current token.
    pos: u32 = 0,
    /// Open `(`, `[` and settings `{`. While it is above 0 a newline is a
    /// blank: `peek` steps over it.
    nest: u32 = 0,

    /// A cursor at the first token of `tokens`, which `lex` made from `src`.
    pub fn init(src: []const u8, tokens: Tokens.Slice) Cursor {
        assert(tokens.len >= 1);
        assert(tokens.items(.tag)[tokens.len - 1] == .eof);
        return .{ .src = src, .tags = tokens.items(.tag), .starts = tokens.items(.start), .ends = tokens.items(.end) };
    }

    /// The current token's tag. While `nest` is above 0, newlines are
    /// stepped over first.
    pub fn peek(c: *Cursor) Tag {
        assert(c.pos < c.tags.len);
        // Bound: the rows end with `eof`, which is no newline.
        if (c.nest > 0) while (c.tags[c.pos] == .newline) {
            c.pos += 1;
        };
        assert(c.pos < c.tags.len);
        return c.tags[c.pos];
    }

    /// The tag of the row after the current one, `eof` at the end. No
    /// newline is stepped over.
    pub fn peekNext(c: *const Cursor) Tag {
        assert(c.pos < c.tags.len);
        assert(c.tags[c.tags.len - 1] == .eof);
        return if (c.pos + 1 < c.tags.len) c.tags[c.pos + 1] else .eof;
    }

    /// The current token's text.
    pub fn text(c: *const Cursor) []const u8 {
        assert(c.pos < c.tags.len);
        assert(c.starts[c.pos] <= c.src.len);
        return c.src[c.starts[c.pos]..c.ends[c.pos]];
    }

    /// The byte offset of the current token.
    pub fn at(c: *const Cursor) u32 {
        assert(c.pos < c.starts.len);
        assert(c.starts[c.pos] <= c.src.len);
        return c.starts[c.pos];
    }

    /// Whether the next token starts on the byte this one ends at:
    /// `name(` is a call, `name (` is a name and a group.
    pub fn glued(c: *const Cursor) bool {
        assert(c.pos < c.tags.len);
        if (c.pos + 1 >= c.tags.len) return false;
        const end = c.ends[c.pos];
        assert(end <= c.starts[c.pos + 1]);
        return end == c.starts[c.pos + 1];
    }

    /// Steps over the current token. Asserts it is not `eof`.
    pub fn advance(c: *Cursor) void {
        assert(c.pos + 1 < c.tags.len);
        assert(c.tags[c.pos] != .eof);
        c.pos += 1;
    }

    /// Steps over the current token when it is `tag` (newlines skipped as
    /// `peek` skips them); says whether it did.
    pub fn eat(c: *Cursor, tag: Tag) bool {
        assert(tag != .eof);
        if (c.peek() != tag) return false;
        c.advance();
        assert(c.pos < c.tags.len);
        return true;
    }
};

/// Splits `src` into tokens, with one `Issue` per byte run that is no
/// token; lexing goes on after each. Fails only with `OutOfMemory`.
/// Asserts `src` fits a `u32` offset.
pub fn lex(gpa: Allocator, src: []const u8) Allocator.Error!Lexed {
    assert(src.len < std.math.maxInt(u32));
    var out: Lexed = .{ .tokens = .empty, .issues = .empty };
    errdefer out.deinit(gpa);
    try out.tokens.ensureTotalCapacity(gpa, src.len / 4 + 1);
    var i: u32 = 0;
    // Bound: every pass moves `i` forward by at least one byte.
    while (i < src.len) {
        const c = src[i];
        const start = i;
        const tag: ?Tag = switch (c) {
            ' ', '\t', '\r' => {
                i += 1;
                continue;
            },
            '\n' => .newline,
            '/' => if (at(src, i + 1) == '/') {
                i = @intCast(std.mem.indexOfScalarPos(u8, src, i, '\n') orelse src.len);
                continue;
            } else .slash,
            '"' => blk: {
                const close = stringClose(src, i) orelse {
                    const end: u32 = @intCast(std.mem.indexOfScalarPos(u8, src, i, '\n') orelse src.len);
                    try out.issues.append(gpa, .{ .code = .unterminated_string, .start = start, .len = clamp(end - start) });
                    i = end;
                    continue;
                };
                var k = i + 1;
                while (k < close) : (k += 1) if (src[k] == '\\') {
                    if (src[k + 1] != '"' and src[k + 1] != '\\') try out.issues.append(gpa, .{ .code = .bad_escape, .start = k, .len = 2 });
                    k += 1;
                };
                break :blk .string;
            },
            '0'...'9' => .number,
            '.' => if (at(src, i + 1) != null and std.ascii.isAlphabetic(src[i + 1])) .directive else null,
            '(' => .l_paren,
            ')' => .r_paren,
            '[' => .l_bracket,
            ']' => .r_bracket,
            '{' => .l_brace,
            '}' => .r_brace,
            ',' => .comma,
            '+' => .plus,
            '-' => .minus,
            '?' => .question,
            ':' => .colon,
            '*' => if (at(src, i + 1) == '*') .star_star else .star,
            '=' => if (at(src, i + 1) == '=') .eq_eq else .equal,
            '!' => if (at(src, i + 1) == '=') .bang_eq else .bang,
            '<' => if (at(src, i + 1) == '>') null else if (at(src, i + 1) == '=') .lt_eq else .lt,
            '>' => if (at(src, i + 1) == '=') .gt_eq else .gt,
            '&' => if (at(src, i + 1) == '&') .amp_amp else null,
            '|' => if (at(src, i + 1) == '|') .pipe_pipe else null,
            else => if (isNameStart(c)) .word else null,
        };
        if (tag) |t| {
            i = tokenEnd(src, t, start);
            try out.tokens.append(gpa, .{ .tag = t, .start = start, .end = @intCast(i) });
            assert(i > start);
            continue;
        }
        const spice = c == '^' or c == '\\' or c == '\'' or c == '%' or c == '<';
        const n: u16 = if (c == '<') 2 else 1;
        try out.issues.append(gpa, .{ .code = if (spice) .spice_operator else .unknown_char, .start = start, .len = n });
        i += n;
    }
    try out.tokens.append(gpa, .{ .tag = .eof, .start = @intCast(src.len), .end = @intCast(src.len) });
    assert(out.tokens.len >= 1);
    return out;
}

/// The byte after the token of `tag` that starts at `start`, found by
/// lexing it again: what `lex` stores as the row's `end`. Asserts `start`
/// is inside `src` (or at its end for `eof`).
pub fn tokenEnd(src: []const u8, tag: Tag, start: u32) u32 {
    assert(start <= src.len);
    var i: usize = start;
    switch (tag) {
        .word => {
            i += 1;
            while (i < src.len and isNameChar(src, i)) i += 1;
        },
        .directive => {
            i += 1;
            while (i < src.len and (std.ascii.isAlphanumeric(src[i]) or src[i] == '_')) i += 1;
        },
        .number => {
            while (i < src.len and std.ascii.isDigit(src[i])) i += 1;
            if (at(src, i) == '.' and at(src, i + 1) != null and std.ascii.isDigit(src[i + 1])) {
                i += 1;
                while (i < src.len and std.ascii.isDigit(src[i])) i += 1;
            }
            if (at(src, i) == 'e' or at(src, i) == 'E') {
                var j = i + 1;
                if (at(src, j) == '+' or at(src, j) == '-') j += 1;
                if (at(src, j) != null and std.ascii.isDigit(src[j])) {
                    i = j;
                    while (i < src.len and std.ascii.isDigit(src[i])) i += 1;
                }
            }
            while (i < src.len and std.ascii.isAlphabetic(src[i])) i += 1;
            if (at(src, i) == '%') i += 1;
        },
        .string => i = stringClose(src, start).? + 1,
        .star_star, .eq_eq, .bang_eq, .lt_eq, .gt_eq, .amp_amp, .pipe_pipe => i += 2,
        .eof => {},
        .l_paren, .r_paren, .l_bracket, .r_bracket, .l_brace, .r_brace, .comma, .equal, .plus, .minus, .star, .slash, .lt, .gt, .bang, .question, .colon, .newline => i += 1,
    }
    assert(i <= src.len);
    return @intCast(i);
}

/// The text of the token of `tag` that starts at `start`.
pub fn text(src: []const u8, tag: Tag, start: u32) []const u8 {
    const end = tokenEnd(src, tag, start);
    assert(end >= start);
    assert(end <= src.len);
    return src[start..end];
}

/// A string token's body (the text between its quotes) with `\"` read as
/// `"` and `\\` as `\`. Returns `body` itself when it holds no `\`, else a
/// copy in `arena`. A `\` before any other byte stays as written (the
/// lexer reported it).
pub fn unescape(arena: Allocator, body: []const u8) Allocator.Error![]const u8 {
    if (std.mem.indexOfScalar(u8, body, '\\') == null) return body;
    const out = try arena.alloc(u8, body.len);
    var n: usize = 0;
    var i: usize = 0;
    // Bound: `i` moves forward every pass.
    while (i < body.len) : (i += 1) {
        if (body[i] == '\\' and i + 1 < body.len and (body[i + 1] == '"' or body[i + 1] == '\\')) i += 1;
        out[n] = body[i];
        n += 1;
    }
    assert(n < body.len);
    assert(n > 0 or body.len == 0);
    return out[0..n];
}

/// Whether `c` can start a name.
pub fn isNameStart(c: u8) bool {
    const yes = std.ascii.isAlphabetic(c) or c == '_';
    assert(!yes or c < 0x80);
    assert(!yes or !std.ascii.isDigit(c));
    return yes;
}

/// Whether `src[i]` continues a name. A `!` before `=` does not: `a!=b`
/// is `a != b`. Asserts `i` is inside `src`.
pub fn isNameChar(src: []const u8, i: usize) bool {
    assert(i < src.len);
    assert(src.len < std.math.maxInt(u32));
    const c = src[i];
    if (c == '!') return at(src, i + 1) != '=';
    return std.ascii.isAlphanumeric(c) or c == '_' or c == '.' or c == '$' or c == '#';
}

// ---- private ----

fn at(src: []const u8, i: usize) ?u8 {
    return if (i < src.len) src[i] else null;
}

fn clamp(n: u32) u16 {
    return @intCast(@min(n, std.math.maxInt(u16)));
}

/// The index of the quote that closes the string opening at `open`, or
/// null when the line ends first. A `\` skips the byte after it.
fn stringClose(src: []const u8, open: usize) ?usize {
    assert(src[open] == '"');
    var i = open + 1;
    // Bound: `i` moves forward every pass.
    while (i < src.len and src[i] != '\n') : (i += 1) {
        if (src[i] == '"') return i;
        if (src[i] == '\\' and i + 1 < src.len and src[i + 1] != '\n') i += 1;
    }
    return null;
}
