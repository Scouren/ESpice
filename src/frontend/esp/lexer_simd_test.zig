//! Tests of the vector lexer. Oracle, for every test: the scalar lexer
//! `lexer.lex`, row for row (tags, starts, ends, issue rows), on the same
//! bytes.
//! The inputs: the cases of lexer_test.zig at every place in a block;
//! every length up to three blocks and a byte; a string, a comment, an
//! operator pair, an exponent and an open string at every place across a
//! block's edge; 150,000 seeded random decks weighted toward the bytes
//! that are hard (quotes, backslashes, slashes, line feeds, dots, digits,
//! `e`, signs); a megabyte of statements; every allocation failing once.
//! One test has another oracle, a count of allocations: a deck of plain
//! lines must be lexed by the vector path alone, whatever byte a block's
//! edge falls on. The last test checks the wiring: the reader's one
//! `lex` entry is the vector lexer.

const std = @import("std");
const testing = std.testing;
const lexer = @import("lexer.zig");
const simd = @import("lexer_simd.zig");
const statements = @import("statements.zig");

/// The vector lexer's block, in bytes.
const block = 64;

/// A line the vector path lexes whole.
const filler = "r1 (n1 n2) resistor r=1k\nc1 (n2 0) capacitor c=1.5e-12 m=2\n";

/// A line with a string, a comment, stray bytes and an open string.
const stray = ".title \"t\" // c\nR1 (a b) resistor r=1.5k ^ 2**3\nC1 (b 0) capacitor c=1e-12 \"open\n.tran stop=1us\n";

/// Every input of lexer_test.zig.
const cases = [_][]const u8{
    "M1 (d g s b) nch w=1um l=180nm\n",
    ".tran stop=10us step=1ns uic // run\r\n\n",
    "+ - * / ** == != < <= > >= && || ! ? : = , ( ) [ ] { }",
    "a!=b",
    "x**-2",
    "a<=b&&!c",
    "p?1:0",
    "_n1.q$x#y!",
    "x1.m1",
    "v(x1.q)",
    ".param a = 1\n",
    ".5",
    ".dc_x1",
    "1.8V",
    "10ns",
    "2.2kOhm",
    "1e-9",
    "1E+3Hz",
    "5%",
    "7%4",
    "1e+x",
    "12 ",
    "1-2",
    ".include \"my dir/a b.esp\"\n",
    "\"a\\\"b\" x",
    "\"c\\\\\" x",
    "\"http://x\" y",
    "a \"open\nb \"x\\ny\" c",
    "a ^ b <> c \\ d 'e' x % y @ z",
    "a & b | c",
    ".title \"Inverter delay\"  // deck\n.param vdd = 1.8V  wn = agauss(420nm, 5nm, 3)\nMn (out in vss vss) nch w=wn l=150nm\n" ++
        ".meas tran tphl = delay(cross(v(out), vdd/2, fall=1), cross(v(in), vdd/2, rise=1))\nX1 (a b) inv { wn = 2um ^ 3 }\n",
    "R1 (a b) resistor r=1k ^ \"open\n",
    "f(a,\n b) g (c)\n",
};

/// Pieces longer than a block: a comment, a name, a number, a string, blanks.
const long_comment = "// a comment \"with\" a quote, a / slash, 50% and a \\ that runs on past one block and then past a second one, to the end of its line\n";
const long_name = "a_name.that$is.longer_than_one_block_of_sixty_four_bytes.and_then_some_more_bytes_x1.m1";
const long_number = "1234567890123456789012345678901234567890123456789012345678901234567890.5e3k";
const long_string = "\"a string / with // slashes that is longer than one block of sixty-four bytes\"";
const long_blank = "                                                                        ";

/// What must lex alike wherever a block's edge cuts it.
const probes = [_][]const u8{
    long_comment, long_name,    long_number, long_string, long_blank, long_number ++ ".5", long_name ++ "\n" ++ long_comment,
    "\"a/b\"",    "// x \"y\n", "**",        "==",        "//",       "\"open\n",          "\"a\\\"b\"",
    "1e-9",       "1.5",        "1.5e+3k",   ".tran",     "x1.m1",    "1e9",               "2.2kOhm",
    "a/b",        "a*b",        "=",         "1e-x",      "1.x",      ".5",                "1a2",
    "1_a",        "1e5e3",      "1.5.2",     ".tran.op",  "a=-1",     "e-9",               "x1e-9",
    "1e-9e-5",    "5%",         "a!=b",      "a<=b",      "\\",       "/ /",               "///",
    "1e+",        "1.",         "1e-9.5",    ".a_b",      ".s2p",     "..",                "-",
    "+1",         "1e",         "/ \"q\"",   "1e- \"q\"", "1. \"q\"", ". \"q\"",           "a/ /b",
};

/// A deck's plain pieces: the vector path lexes any row of them that
/// blanks separate.
const plain = [_][]const u8{
    "r1",   "n12", "resistor", "x1.m1", "a_b",  "e",     "E",       "vdd",      "_n",                     "e1",   "ae", "be", "1",  "0",    "42", "1k",
    "10ns", "1.5", "2.2kOhm",  "1e9",   "1e-9", "1E+5V", "1.5e3Hz", "3.3e-12F", ".tran",                  ".end", "(",  ")",  "[",  "]",    "{",  "}",
    ",",    "=",   "+",        "-",     "*",    "/",     "// c\n",  "//\n",     "// \"q\" 50% $ \\ **\n", " ",    "  ", "\t", "\n", "\r\n", "\n", "\n",
    "\n",   "\n",
};

/// Pieces the oracle lexes, and pieces that are no token.
const odd = [_][]const u8{
    ".",   "_",  "e-9", "1e",  "1e-", "1.", "\"open", "\"a\\\"b\"", "==",     "!=",      "$",  "<",       "%",    "\\",           "^",  "1e5e3",
    "1a2", ".5", "..",  "***", "//",  "/",  "e+1",    "9e",         "1.5.2",  "1e-9e-5", "\"", "1_",      "1.e",  "1e.5",         "E-", "e+",
    "-9",  "+1", ".e",  "1%%", "%1",  "a%", "5%",     "1e5%",       ".dc_x1", ".s2p",    "**", "\"a b\"", "\"\"", "\"http://x\"", "?",  ":",
};

/// Lines the vector path lexes whole, wherever a block's edge cuts
/// them: device lines, a model card's exponents, settings, a comment with
/// bytes of every kind, arithmetic, directives, lists.
const plain_lines = [_][]const u8{
    "r1 (n1 n2) resistor r=1k\n",
    "c1 (n2 0) capacitor c=1p\n",
    "    p12 = 123.5e-3\n",
    "vth0 = 0.4628731 k1 = 5.612345e-01 ua = -1.2345678e+09\n",
    "M1 (d g s b) nch w=1.5um l=180nm m=2\n",
    "X1 (a b vdd vss) inv_x4 { wn = 2um  wp = 4um }\n",
    "// stage 12: 50% duty, \"quoted\", a\\b, x**2 == y\n",
    ".param p1 = (w1 / l1) * 1.5e-6 + 900mV - x1.m1\n",
    ".tran stop=10ns step=1ps\n",
    "V1 (n1 0) vsource dc=1.8V  // supply\n",
    "a = [1, 2.5, 3e3] , b = {c = 1E-9}\r\n",
    "\tfz = 2.4GHz  Zl = 50 * (w0 + 9) - 7\n",
};

/// Bytes for the random decks: mostly from `tame`, `hard_pct` in a
/// hundred from `hard`. Each list is weighted by repetition.
const Mix = struct { tame: []const u8, hard: []const u8, hard_pct: u32 };
const mixes = [_]Mix{
    // Only bytes the vector path lexes: every run shape, most of them legal.
    .{ .tame = "aaabbcde    \n\n 1 2 9 0 = ( ) ,", .hard = "..__eE+-*//", .hard_pct = 4 },
    .{ .tame = "aaabbcde    \n\n 1 2 9 0 = ( ) ,", .hard = "..__eE+-*//", .hard_pct = 20 },
    .{ .tame = "ae19  \n", .hard = "..eE+-_", .hard_pct = 50 },
    // The hard bytes: quotes, backslashes, slashes, line feeds, dots, digits.
    .{ .tame = "aaabbcde    \n\n 1 2 9 0 = ( ) ,", .hard = "\"\"\\//\n..19%<!", .hard_pct = 3 },
    .{ .tame = "ab e 1 9 . \n", .hard = "\"\"\\//\n\n..019", .hard_pct = 40 },
    .{ .tame = "abenE_x109.5..\"\"\\//\n\n   \t+-*=(),{}[]", .hard = "?:%!<>&|$#^';@\x00\xff", .hard_pct = 10 },
};

// ---- private ----

/// Lexes `src` with both lexers and compares every row.
fn same(gpa: std.mem.Allocator, src: []const u8) !void {
    var want = try lexer.lex(gpa, src);
    defer want.deinit(gpa);
    var got = try simd.lex(gpa, src);
    defer got.deinit(gpa);
    errdefer std.debug.print("input ({d} bytes), its first 400: {f}\n", .{ src.len, std.zig.fmtString(src[0..@min(src.len, 400)]) });
    try testing.expectEqualSlices(lexer.Tag, want.tokens.items(.tag), got.tokens.items(.tag));
    try testing.expectEqualSlices(u32, want.tokens.items(.start), got.tokens.items(.start));
    try testing.expectEqualSlices(u32, want.tokens.items(.end), got.tokens.items(.end));
    try testing.expectEqual(want.issues.items.len, got.issues.items.len);
    for (want.issues.items, got.issues.items) |w, g| try testing.expectEqual(w, g);
}

/// `filler` repeated to `at` bytes, then `piece`, then `filler` to at
/// least three blocks more.
fn placed(buf: []u8, at: usize, piece: []const u8) []const u8 {
    for (buf[0..at], 0..) |*c, k| c.* = filler[k % filler.len];
    @memcpy(buf[at..][0..piece.len], piece);
    const end = at + piece.len + 3 * block + 1;
    for (buf[at + piece.len .. end], 0..) |*c, k| c.* = filler[k % filler.len];
    return buf[0..end];
}

/// A deck of up to `len_max` bytes: pieces of `plain`, `odd_pct` in a
/// hundred from `odd`, a blank after `blank_pct` in a hundred.
fn soup(rand: std.Random, buf: []u8, len_max: usize, blank_pct: u32, odd_pct: u32) []const u8 {
    var n: usize = 0;
    const want = rand.uintLessThan(usize, len_max);
    while (n < want) {
        const p = if (rand.uintLessThan(u32, 100) < odd_pct) odd[rand.uintLessThan(usize, odd.len)] else plain[rand.uintLessThan(usize, plain.len)];
        @memcpy(buf[n..][0..p.len], p);
        n += p.len;
        if (rand.uintLessThan(u32, 100) < blank_pct) {
            buf[n] = ' ';
            n += 1;
        }
    }
    return buf[0..n];
}

test "the cases of lexer_test.zig lex alike, alone and at every place in a block" {
    // Oracle: the scalar lexer, on each input of lexer_test.zig: alone,
    // then on its own line after 0 to 64 bytes of a deck, then glued to
    // those bytes.
    var buf: [1024]u8 = undefined;
    var line: [512]u8 = undefined;
    for (cases) |case| {
        try same(testing.allocator, case);
        const own = try std.fmt.bufPrint(&line, "\n{s}\n", .{case});
        for (0..block + 1) |at| {
            try same(testing.allocator, placed(&buf, at, own));
            try same(testing.allocator, placed(&buf, at, case));
        }
    }
}

test "every length from nothing to three blocks and a byte" {
    // Oracle: the scalar lexer, on every prefix of a plain deck and of
    // one with a string, a comment and stray bytes, from four offsets.
    const decks = [_][]const u8{
        filler ++ filler ++ filler ++ filler ++ filler,
        stray ++ stray ++ stray,
    };
    for (decks) |deck| for (0..4) |offset| for (0..3 * block + 2) |len| try same(testing.allocator, deck[offset..][0..len]);
}

test "a string, a comment, a pair and an open string at every place across a block's edge" {
    // Oracle: the scalar lexer. Each probe starts at each byte of the
    // first three blocks, so every one of its bytes meets every edge.
    var buf: [1024]u8 = undefined;
    for (probes) |probe| for (0..3 * block + 1) |at| try same(testing.allocator, placed(&buf, at, probe));
}

test "random decks: 150,000 seeded inputs" {
    // Oracle: the scalar lexer. 90,000 decks of pieces (a blank after
    // every piece, most, some, none; odd pieces never, rarely, often) and
    // 60,000 of weighted random bytes.
    var scratch: [1 << 16]u8 = undefined;
    var prng: std.Random.DefaultPrng = .init(0xbeef);
    const rand = prng.random();
    var buf: [512]u8 = undefined;
    for ([_]u32{ 100, 95, 80, 40, 0 }) |blank_pct| for ([_]u32{ 0, 1, 5 }) |odd_pct| for (0..6_000) |_| {
        var fba: std.heap.FixedBufferAllocator = .init(&scratch);
        try same(fba.allocator(), soup(rand, &buf, 400, blank_pct, odd_pct));
    };
    for (mixes) |mix| for (0..10_000) |_| {
        var fba: std.heap.FixedBufferAllocator = .init(&scratch);
        const n = rand.uintLessThan(usize, 300);
        for (buf[0..n]) |*c| {
            const from = if (rand.uintLessThan(u32, 100) < mix.hard_pct) mix.hard else mix.tame;
            c.* = from[rand.uintLessThan(usize, from.len)];
        }
        try same(fba.allocator(), buf[0..n]);
    };
}

test "a megabyte of statements" {
    // Oracle: the scalar lexer, on 1 MiB of seeded pieces: 16,000 blocks
    // in one input, with a refused block every few lines.
    const gpa = testing.allocator;
    const deck = try gpa.alloc(u8, 1 << 20);
    defer gpa.free(deck);
    var prng: std.Random.DefaultPrng = .init(0xdec0);
    const rand = prng.random();
    var n: usize = 0;
    while (n + 600 < deck.len) n += soup(rand, deck[n..], 512, 90, 1).len;
    try same(gpa, deck[0..n]);
}

test "plain decks never leave the vector path" {
    // Oracle: a count of allocations. `lex` allocates its token table
    // once, and the scalar lexer it calls for the file's tail allocates
    // once more; every refused block is one more call. So a deck of plain
    // lines costs exactly 2 allocations. Each line is repeated to eight
    // blocks and more behind 0 to 63 line feeds, so each of its bytes
    // falls on a block's edge. The rows are compared too.
    var buf: [1024]u8 = undefined;
    for (plain_lines) |line| for (0..block) |shift| {
        @memset(buf[0..shift], '\n');
        var n: usize = shift;
        while (n < 8 * block) : (n += line.len) @memcpy(buf[n..][0..line.len], line);
        var counting: testing.FailingAllocator = .init(testing.allocator, .{});
        var got = try simd.lex(counting.allocator(), buf[0..n]);
        got.deinit(counting.allocator());
        errdefer std.debug.print("line {f} behind {d} line feeds\n", .{ std.zig.fmtString(line), shift });
        try testing.expectEqual(2, counting.allocations);
        try same(testing.allocator, buf[0..n]);
    };
}

test "an allocation failure anywhere is OutOfMemory, with nothing leaked" {
    // Oracle: std.testing.checkAllAllocationFailures, on a deck that goes
    // through the vector path, the oracle and an issue row.
    const S = struct {
        fn run(gpa: std.mem.Allocator, src: []const u8) !void {
            var got = try simd.lex(gpa, src);
            got.deinit(gpa);
        }
    };
    try testing.checkAllAllocationFailures(testing.allocator, S.run, .{filler ++ filler ++ filler ++ "R1 (a b) resistor r=1k ^ \"open\n" ++ filler ++ filler ++ filler});
}

test "the reader's lexer is the vector lexer" {
    // Oracle: the one line of statements.zig that names the reader's
    // lexer, compared by address with `lexer_simd.lex`.
    try testing.expect(&statements.lex == &simd.lex);
    try testing.expect(&statements.lex != &lexer.lex);
}
