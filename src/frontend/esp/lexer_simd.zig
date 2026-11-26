//! Stage 1 of the ESPice reader, vector form. In: a file's bytes. Out: the
//! `Lexed` rows `lexer.lex` gives for the same bytes, row for row: the
//! scalar lexer stays, as the oracle and as the fallback. A block of 64
//! bytes becomes one bit mask per byte class (bit k is byte k); shifts and
//! carry-propagating adds on the masks find where tokens start and where
//! they end; a `ctz` loop writes the rows, a start and an end a pass. The
//! vector path lexes what a deck is made of: names, numbers, directives,
//! `//` comments, blanks and `( ) [ ] { } , = * / + -`. A block that holds
//! anything else (a string, `**`, `==`, a comparison, `%`, a byte the
//! language does not use, a run that is not one token) is refused, and the
//! scalar lexer lexes the lines it lies on. So every issue row is the
//! scalar lexer's own.
//! Cites: lexer.zig (the rules, L1 to L12 of its spec); the simd-first
//! skill (bit k is byte k, a scalar oracle, one refusal mask per block);
//! Langdale and Lemire, "Parsing Gigabytes of JSON per Second", section 3
//! (class masks, runs found by carry-propagating adds).
//!
//! Contents:
//! - `pub fn lex(gpa: Allocator, src: []const u8) Allocator.Error!Lexed`

const std = @import("std");
const lexer = @import("lexer.zig");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const Tag = lexer.Tag;
const Lexed = lexer.Lexed;

/// One bit per byte of a block; bit k is byte k.
const Mask = u64;

/// Bytes in a block: as many as a `Mask` has bits, so each step of `scan`
/// is one register operation on every 64-bit target. The compiler splits
/// the block into the target's vectors: 4 of 16 bytes (SSE2), 2 of 32
/// (AVX2), 1 of 64 (AVX-512). Measured against blocks of 16 and 32 bytes
/// at x86-64-v1, v2 and v3: 64 is the fastest at each.
const block = @bitSizeOf(Mask);

/// The bit of a block's last byte.
const top: Mask = 1 << (block - 1);

const Chunk = @Vector(block, u8);

/// A block's bytes by class. The classes are disjoint, but `expo`, which
/// is part of `letter`.
const Classes = struct {
    letter: Mask,
    digit: Mask,
    /// `e` and `E`.
    expo: Mask,
    under: Mask,
    dot: Mask,
    /// `+` and `-`.
    sign: Mask,
    /// `=` and `*`.
    op: Mask,
    slash: Mask,
    newline: Mask,
    /// `( ) [ ] { } ,`.
    punct: Mask,
    /// Every byte the vector path lexes only inside a comment: no class
    /// above and no blank.
    other: Mask,
};

/// What a block hands to the next one: facts about its last byte, and the
/// carries of the four adds. All zero at a byte that starts a line.
const Carry = packed struct(u16) {
    /// A comment runs on into the next block.
    comment: u1 = 0,
    /// The last byte is a name byte, a digit, a letter, a `=` or `*`, a
    /// one-byte token.
    name: u1 = 0,
    digit: u1 = 0,
    letter: u1 = 0,
    op: u1 = 0,
    single: u1 = 0,
    /// The last byte is a `/` outside a comment. It has no row yet: the
    /// next byte makes it a comment's start or a token.
    slash: u1 = 0,
    /// The last byte is the `.` after a number's leading digits, an `e`
    /// after a digit, a number's exponent `e`, a sign after such an `e`
    /// (taken for an exponent's sign: the next byte must be a digit), a
    /// `.` that starts a run (taken for a directive's: the next byte must
    /// be a letter).
    point: u1 = 0,
    e: u1 = 0,
    exponent: u1 = 0,
    sign: u1 = 0,
    directive: u1 = 0,
    /// The block ends in a number's leading digits, in its fraction
    /// digits, in a run that a digit or a `.` leads.
    lead: u1 = 0,
    fraction: u1 = 0,
    odd: u1 = 0,
    _: u1 = 0,
};

/// `scan`'s result. When `refused` is not 0 the block is the oracle's and
/// the other fields mean nothing.
const Scan = struct {
    /// The bytes that start a token.
    starts: Mask,
    /// The bytes tokens end on: for each token, the byte after its last.
    /// One bit a token, in the order of the rows; a token that reaches the
    /// block's last byte has its bit in the next block.
    ends: Mask,
    /// The bytes that make the block one the vector path does not lex.
    refused: Mask,
    /// The `/` the block before ended on is a token: no `/` follows it.
    slash_before: u1,
    next: Carry,
};

const Sum = struct { sum: Mask, carry: u1 };

/// The tag of the token that starts with each byte, for the bytes the
/// vector path starts a token at.
const first_tag: [256]Tag = blk: {
    var t: [256]Tag = @splat(.eof);
    for ('a'..'z' + 1, 'A'..'Z' + 1) |lower, upper| {
        t[lower] = .word;
        t[upper] = .word;
    }
    for ('0'..'9' + 1) |c| t[c] = .number;
    t['_'] = .word;
    t['.'] = .directive;
    t['('] = .l_paren;
    t[')'] = .r_paren;
    t['['] = .l_bracket;
    t[']'] = .r_bracket;
    t['{'] = .l_brace;
    t['}'] = .r_brace;
    t[','] = .comma;
    t['='] = .equal;
    t['+'] = .plus;
    t['-'] = .minus;
    t['*'] = .star;
    t['/'] = .slash;
    t['\n'] = .newline;
    break :blk t;
};

/// Splits `src` into tokens and issues: the rows `lexer.lex` gives, in the
/// same order. Fails only with `OutOfMemory`, and then frees what it
/// built. The token table is allocated once, for `src.len + 1` rows (nine
/// bytes each), and keeps that capacity; the caller owns both lists
/// (`Lexed.deinit`). Asserts `src` fits a `u32` offset.
pub fn lex(gpa: Allocator, src: []const u8) Allocator.Error!Lexed {
    assert(src.len < std.math.maxInt(u32));
    var out: Lexed = .{ .tokens = .empty, .issues = .empty };
    errdefer out.deinit(gpa);
    // A token is at least one byte, and `eof` is one more row.
    try out.tokens.setCapacity(gpa, src.len + 1);
    var rows = out.tokens.slice();
    rows.len = rows.capacity;
    const tags = rows.items(.tag);
    const starts = rows.items(.start);
    const ends = rows.items(.end);
    // Rows whose start is written, and rows whose end is: the last row may
    // be a token that has not ended yet.
    var n: usize = 0;
    var closed: usize = 0;
    var i: usize = 0;
    // The oracle settled the rows below `kept` and the bytes below `clean`.
    var kept: usize = 0;
    var clean: usize = 0;
    var carry: Carry = .{};
    // Bound: every pass moves `i` forward, to `src.len` at the latest.
    while (true) {
        // The vector path: block after block, until one is refused or
        // fewer than a block and a byte are left.
        while (i + block < src.len) {
            const got = kernel(src[i..][0..block], carry);
            if (got.refused != 0) break;
            // The row of a `/` that ended the block before, kept only when
            // it is a token: written always, counted when so. Its end is
            // the first end bit of this block.
            starts[n] = @intCast(i -| 1);
            tags[n] = .slash;
            n += got.slash_before;
            // One pass writes a start and an end: the k-th start bit
            // starts row `n + k`, the k-th end bit ends row `closed + k`.
            // The two counts differ by one at most; the mask that runs out
            // first writes a slot that a later pass, the oracle or the
            // `eof` row overwrites (its byte, `src[i + block]`, exists).
            var m = got.starts;
            var e = got.ends;
            var k: usize = 0;
            // Bound: one pass per set bit of the mask with more of them.
            while (m | e != 0) : (k += 1) {
                const at = i + @ctz(m);
                starts[n + k] = @intCast(at);
                tags[n + k] = first_tag[src[at]];
                ends[closed + k] = @intCast(i + @ctz(e));
                m &= m -% 1;
                e &= e -% 1;
            }
            n += @popCount(got.starts);
            closed += @popCount(got.ends);
            carry = got.next;
            i += block;
            assert(n <= i);
            assert(closed <= n);
            assert(n - closed <= 1);
        }
        // The oracle: from the last row of the vector path, the newest
        // byte known to start a token, to the end of the line the refused
        // block ends on, or to the end of the file.
        const end = if (i + block < src.len) std.mem.indexOfScalarPos(u8, src, i + block - 1, '\n') orelse src.len else src.len;
        assert(end > i or end == src.len);
        if (n > kept) {
            n -= 1;
            clean = starts[n];
        }
        // Every row before the dropped one has ended.
        assert(closed >= n);
        assert(clean <= i);
        n = try relex(gpa, src, clean, end, &out, rows, n);
        closed = n;
        kept = n;
        clean = end;
        i = end;
        carry = .{};
        if (end == src.len) break;
    }
    assert(n <= src.len);
    tags[n] = .eof;
    starts[n] = @intCast(src.len);
    ends[n] = @intCast(src.len);
    out.tokens.len = n + 1;
    return out;
}

// ---- private ----

/// Lexes `src[from..to]` with the scalar lexer and appends its rows, moved
/// by `from`: tokens at row `n` of `rows`, issues to `out.issues`. Returns
/// the row after the last token written; the part's `eof` row is dropped.
/// Asserts the part is inside `src` and that at most `from` rows come
/// before it. The caller gives a `from` that starts a token or an issue
/// and a `to` that is a line feed or the file's end: between such bytes
/// the scalar lexer reads what it reads in the file.
fn relex(gpa: Allocator, src: []const u8, from: usize, to: usize, out: *Lexed, rows: lexer.Tokens.Slice, n: usize) Allocator.Error!usize {
    assert(from <= to);
    assert(to <= src.len);
    // A row is at least one byte, so the rows before `from` number at most `from`.
    assert(n <= from);
    var part = try lexer.lex(gpa, src[from..to]);
    defer part.deinit(gpa);
    const count = part.tokens.len - 1;
    assert(count <= to - from);
    const base: u32 = @intCast(from);
    @memcpy(rows.items(.tag)[n..][0..count], part.tokens.items(.tag)[0..count]);
    for (rows.items(.start)[n..][0..count], part.tokens.items(.start)[0..count]) |*moved, start| moved.* = base + start;
    for (rows.items(.end)[n..][0..count], part.tokens.items(.end)[0..count]) |*moved, end| moved.* = base + end;
    for (part.issues.items) |issue| try out.issues.append(gpa, .{ .code = issue.code, .start = base + issue.start, .len = issue.len });
    return n + count;
}

/// One block: its class masks, then its token starts. Not inlined: inlined
/// into `lex`, half of the forms this code went through had their mask
/// shifts compiled to byte-by-byte vector shuffles (120 `vpextrb` and 120
/// `vpinsrb` a block, Zig 0.18.0-dev.349, at over twice the cycles). Out
/// of line it compiles the same way whatever calls it.
noinline fn kernel(chunk: *const [block]u8, carry: Carry) Scan {
    return scan(classify(chunk.*), carry);
}

/// Each byte's class, as one mask per class. Stage 1 of a block: every
/// byte is compared alone, so the lanes are independent.
inline fn classify(v: Chunk) Classes {
    const lower = v | splat(0x20);
    const letter = within(lower, 'a', 26);
    const digit = within(v, '0', 10);
    const expo = bits(lower == splat('e'));
    const under = eq(v, '_');
    const dot = eq(v, '.');
    const sign = eq(v, '+') | eq(v, '-');
    const op = eq(v, '=') | eq(v, '*');
    const slash = eq(v, '/');
    const newline = eq(v, '\n');
    // `(` and `)` differ in bit 0; `[ ]` and `{ }` in bit 5, `[` and `]` in bit 1.
    const round = bits(v & splat(0xfe) == splat('('));
    const square = bits((lower -% splat('{')) & splat(0xfd) == splat(0));
    const punct = round | square | eq(v, ',');
    // A tab and a carriage return differ in bit 2.
    const blank = eq(v, ' ') | bits(v & splat(0xfb) == splat('\t'));
    assert(letter & digit == 0);
    assert(expo & ~letter == 0);
    assert(punct & (sign | op | slash | dot) == 0);
    return .{
        .letter = letter,
        .digit = digit,
        .expo = expo,
        .under = under,
        .dot = dot,
        .sign = sign,
        .op = op,
        .slash = slash,
        .newline = newline,
        .punct = punct,
        .other = ~(letter | digit | under | dot | sign | op | slash | newline | punct | blank),
    };
}

/// A block's token starts, from its class masks and what the block before
/// it handed over. Stage 2 of a block: where a byte's meaning depends on
/// the bytes before it, a shift or a carry-propagating add brings that in.
/// Every rule here is exact or refuses the block.
inline fn scan(c: Classes, carry: Carry) Scan {
    // A comment runs from the first `//` of a line to the line's end.
    // `first` is that `//`: subtracting each line's first bit borrows
    // through to the lowest `//` or line feed above it. A `//` cut by the
    // block's edge opens its comment here.
    const cut: u1 = @truncate(c.slash & carry.slash);
    const comment_in = carry.comment | cut;
    const slashes = c.slash & (c.slash >> 1);
    const line_starts = (c.newline << 1) | (comment_in ^ 1);
    const first = slashes & ~((slashes | c.newline) -% line_starts);
    const text = ~c.newline;
    const commented = add(text, first, comment_in);
    const live = ~((text ^ commented.sum) & text);
    var refused = c.other & live;

    const letter = c.letter & live;
    const digit = c.digit & live;
    const dot = c.dot & live;
    const under = c.under & live;
    const sign = c.sign & live;
    const expo = c.expo & live;
    const op = c.op & live;
    const slash = c.slash & live;

    // A run is a row of name bytes, and starts one token: a word, a
    // number or a directive. An exponent's sign is inside its number, so
    // the sign in digit, `e`, sign, digit counts as a name byte. As the
    // block's last byte it is taken for one; the next block checks.
    const e_after_digit = expo & after(digit, carry.digit);
    const sign_after_e = sign & after(e_after_digit, carry.e);
    const exp_sign = sign_after_e & ((digit >> 1) | top);
    const name = letter | digit | under | dot | exp_sign;
    const run = name & ~after(name, carry.name);
    const number = run & digit;
    const directive = run & dot;

    // A number is leading digits, `.` and fraction digits when a digit
    // follows the dot, `e` and exponent digits, letters. Each add carries
    // from a start bit to the first byte after its digits: at a byte that
    // is no digit, the sum's bit says a number's digits end just before.
    const lead = add(digit, number, carry.lead);
    const point = dot & lead.sum;
    const after_point = after(point, carry.point);
    const fraction = add(digit, digit & after_point, carry.fraction);
    const exponent = expo & (lead.sum | fraction.sum);
    const after_e = after(exponent, carry.exponent);

    // A run that a letter or `_` leads is one word whatever it holds. A
    // run that a digit or a dot leads (`odd`) is one number or one
    // directive only in the shapes above; any other is refused.
    const odd_run = add(name, number | directive, carry.odd);
    const odd = (name ^ odd_run.sum) & name;
    refused |= (exp_sign & ~after_e) | (odd & under) | (odd & dot & ~run & ~point) | (after_point & ~digit) |
        (after(directive, carry.directive) & ~letter) | (odd & digit & after(letter, carry.letter) & ~after_e);
    // The sign the block before ended on was taken for an exponent's.
    refused |= carry.sign & ~digit;
    // `==` and `**`, inside the block or cut by its edge.
    refused |= op & after(op, carry.op);

    // The block's last byte, when a `/`, has its row from the next block.
    const single = (sign & ~exp_sign) | (c.punct & live) | op | (slash & ~top) | c.newline;
    const starts = run | single;
    // A one-byte token ends on the next byte; a run ends on the first
    // byte after it that is no name byte; the slash the block before
    // ended on, when it is a token, ends on this block's first byte.
    const slash_before = carry.slash & ~cut;
    const ends = after(single, carry.single) | (~name & after(name, carry.name)) | slash_before;
    assert(first & ~slashes == 0);
    assert(starts & ~live == 0);
    // The two views of a number agree: its point lies in a digit-led run.
    assert(point & ~odd == 0);
    assert(odd & ~name == 0);
    return .{
        .starts = starts,
        .ends = ends,
        .refused = refused,
        .slash_before = slash_before,
        .next = .{
            .comment = commented.carry,
            .name = last(name),
            .digit = last(digit),
            .letter = last(letter),
            .op = last(op),
            .single = last(single),
            .slash = last(slash),
            .point = last(point),
            .e = last(e_after_digit),
            .exponent = last(exponent),
            .sign = last(sign_after_e),
            .directive = last(directive),
            .lead = lead.carry,
            .fraction = fraction.carry,
            .odd = odd_run.carry,
        },
    };
}

inline fn splat(c: u8) Chunk {
    return @splat(c);
}

inline fn bits(v: @Vector(block, bool)) Mask {
    return @bitCast(v);
}

inline fn eq(v: Chunk, c: u8) Mask {
    return bits(v == splat(c));
}

/// The bytes in `lo .. lo + count - 1`: one add and one signed compare.
inline fn within(v: Chunk, comptime lo: u8, comptime count: u8) Mask {
    comptime assert(count >= 1);
    comptime assert(count <= 128);
    const moved: @Vector(block, i8) = @bitCast(v -% splat(lo -% 0x80));
    return bits(moved < @as(@Vector(block, i8), @splat(@as(i16, count) - 128)));
}

/// `x` moved up one byte: bit k says byte k - 1 was in `x`; `before` is
/// the block before's last byte.
inline fn after(x: Mask, before: u1) Mask {
    return (x << 1) | before;
}

inline fn last(x: Mask) u1 {
    return @truncate(x >> (block - 1));
}

/// `a + b + carry`. With a start bit in `b` at the low end of a row of set
/// bits of `a`, the sum clears the row and sets the bit after it. Asserts
/// every start bit is a bit of `a`, and that no carry reaches one.
inline fn add(a: Mask, b: Mask, carry: u1) Sum {
    assert(b & ~a == 0);
    const low = @addWithOverflow(a, b);
    const all = @addWithOverflow(low[0], carry);
    assert(all[0] & b == 0);
    return .{ .sum = all[0], .carry = low[1] | all[1] };
}
