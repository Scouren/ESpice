//! Tests of the ESPice reader's lexer. Oracles: token lists written by
//! hand from docs/using/language.md ("Files and statements", "Names",
//! "Numbers and units", "Expressions") and the decisions on it (`%` is only
//! the percent unit; a string escapes `\"` and `\\`); a round trip (every
//! byte is in exactly one token, blank, comment or issue); codes pinned,
//! never message text.

const std = @import("std");
const testing = std.testing;
const core = @import("core");
const lexer = @import("lexer.zig");
const Tag = lexer.Tag;
const Code = core.diag.Code;

// ---- private ----

/// Lexes `src` and compares the token tags (the closing `eof` included)
/// and the issue codes.
fn expectLex(src: []const u8, tags: []const Tag, codes: []const Code) !void {
    var got = try lexer.lex(testing.allocator, src);
    defer got.deinit(testing.allocator);
    try testing.expectEqualSlices(Tag, tags, got.tokens.items(.tag));
    try testing.expectEqual(codes.len, got.issues.items.len);
    for (codes, got.issues.items) |want, issue| {
        try testing.expectEqual(want, issue.code);
        // The stage reports the codes it lists and no other.
        try testing.expect(std.mem.findScalar(Code, &lexer.codes, issue.code) != null);
    }
}

/// The texts of the tokens of `src`, joined by `|` (the `eof` is empty).
fn texts(a: std.mem.Allocator, src: []const u8) ![]const u8 {
    var got = try lexer.lex(a, src);
    var out: std.ArrayList(u8) = .empty;
    for (got.tokens.items(.tag), got.tokens.items(.start), 0..) |tag, start, i| {
        if (i > 0) try out.append(a, '|');
        try out.appendSlice(a, lexer.text(src, tag, start));
    }
    got.deinit(a);
    return out.items;
}

test "an instance line: name, port list, master, keyed settings" {
    // Oracle: language.md "Instances", `name (ports) master setting...`, by hand.
    try expectLex(
        "M1 (d g s b) nch w=1um l=180nm\n",
        &.{ .word, .l_paren, .word, .word, .word, .word, .r_paren, .word, .word, .equal, .number, .word, .equal, .number, .newline, .eof },
        &.{},
    );
}

test "a directive line, a comment and a blank line" {
    // Oracle: language.md "Files and statements": `//` to the end of the
    // line makes no token; a newline is a token; `\r` is a blank.
    try expectLex(
        ".tran stop=10us step=1ns uic // run\r\n\n",
        &.{ .directive, .word, .equal, .number, .word, .equal, .number, .word, .newline, .newline, .eof },
        &.{},
    );
}

test "every operator and bracket has its tag" {
    // Oracle: language.md "Expressions", the operator table, minus `%`
    // (decision G5: `%` is only the percent unit); brackets from "Types".
    try expectLex(
        "+ - * / ** == != < <= > >= && || ! ? : = , ( ) [ ] { }",
        &.{ .plus, .minus, .star, .slash, .star_star, .eq_eq, .bang_eq, .lt, .lt_eq, .gt, .gt_eq, .amp_amp, .pipe_pipe, .bang, .question, .colon, .equal, .comma, .l_paren, .r_paren, .l_bracket, .r_bracket, .l_brace, .r_brace, .eof },
        &.{},
    );
}

test "operators need no blank between them and their operands" {
    // Oracle: by hand; `a!=b` is `a != b` (language.md "Names": `!` is a
    // name character, but not before `=`).
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualStrings("a|!=|b|", try texts(a, "a!=b"));
    try testing.expectEqualStrings("x|**|-|2|", try texts(a, "x**-2"));
    try testing.expectEqualStrings("a|<=|b|&&|!|c|", try texts(a, "a<=b&&!c"));
    try testing.expectEqualStrings("p|?|1|:|0|", try texts(a, "p?1:0"));
}

test "names: letters, digits and _ . $ # !" {
    // Oracle: language.md "Names": a letter or `_`, then letters, digits,
    // `_`, `.`, `$`, `#` and `!`.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualStrings("_n1.q$x#y!|", try texts(a, "_n1.q$x#y!"));
    try testing.expectEqualStrings("x1.m1|", try texts(a, "x1.m1"));
    try testing.expectEqualStrings("v|(|x1.q|)|", try texts(a, "v(x1.q)"));
    try testing.expect(lexer.isNameStart('_'));
    try testing.expect(!lexer.isNameStart('1'));
    try testing.expect(!lexer.isNameStart('.'));
}

test "a directive is a dot and a word; a dot before a digit is no token" {
    // Oracle: language.md "Files and statements" (`directive = "." word`)
    // and "Numbers and units" (a number starts with a digit: `.5` is none).
    try expectLex(".param a = 1\n", &.{ .directive, .word, .equal, .number, .newline, .eof }, &.{});
    try expectLex(".5", &.{ .number, .eof }, &.{.unknown_char});
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    try testing.expectEqualStrings(".dc_x1|", try texts(arena.allocator(), ".dc_x1"));
}

test "a number token takes its fraction, exponent, suffix letters and %" {
    // Oracle: language.md "Numbers and units": number = digits [ "." digits ]
    // [ ("e"|"E") ["+"|"-"] digits ] [ prefix ] [ unit ]; decision G5: a `%`
    // right after a number is its unit, so `7%4` is `7%` and `4`.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualStrings("1.8V|", try texts(a, "1.8V"));
    try testing.expectEqualStrings("10ns|", try texts(a, "10ns"));
    try testing.expectEqualStrings("2.2kOhm|", try texts(a, "2.2kOhm"));
    try testing.expectEqualStrings("1e-9|", try texts(a, "1e-9"));
    try testing.expectEqualStrings("1E+3Hz|", try texts(a, "1E+3Hz"));
    try testing.expectEqualStrings("5%|", try texts(a, "5%"));
    try testing.expectEqualStrings("7%|4|", try texts(a, "7%4"));
    // An `e` that no digit follows is a suffix letter, and the sign is an operator.
    try testing.expectEqualStrings("1e|+|x|", try texts(a, "1e+x"));
    // A dot that no digit follows ends the number.
    try testing.expectEqualStrings("12|", try texts(a, "12 "));
    try testing.expectEqualStrings("1|-|2|", try texts(a, "1-2"));
}

test "a string is one token; \\\" and \\\\ are its escapes" {
    // Oracle: language.md "Types" (`string`: "text") and decision G11.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try expectLex(".include \"my dir/a b.esp\"\n", &.{ .directive, .string, .newline, .eof }, &.{});
    try testing.expectEqualStrings("\"a\\\"b\"|x|", try texts(a, "\"a\\\"b\" x"));
    try testing.expectEqualStrings("\"c\\\\\"|x|", try texts(a, "\"c\\\\\" x"));
    try testing.expectEqualStrings("a\"b", try lexer.unescape(a, "a\\\"b"));
    try testing.expectEqualStrings("c\\", try lexer.unescape(a, "c\\\\"));
    try testing.expectEqualStrings("plain", try lexer.unescape(a, "plain"));
    // `//` inside a string is text, not a comment.
    try expectLex("\"http://x\" y", &.{ .string, .word, .eof }, &.{});
}

test "a string left open, and an escape that is none, are issues" {
    // Oracle: decision G11 (only `\"` and `\\`); language.md "Types": a
    // string is on one line.
    var got = try lexer.lex(testing.allocator, "a \"open\nb \"x\\ny\" c");
    defer got.deinit(testing.allocator);
    // The open string makes no token; the bad escape keeps its string.
    try testing.expectEqualSlices(Tag, &.{ .word, .newline, .word, .string, .word, .eof }, got.tokens.items(.tag));
    try testing.expectEqual(2, got.issues.items.len);
    try testing.expectEqual(Code.unterminated_string, got.issues.items[0].code);
    try testing.expectEqual(2, got.issues.items[0].start);
    try testing.expectEqual(5, got.issues.items[0].len);
    try testing.expectEqual(Code.bad_escape, got.issues.items[1].code);
    // `a "open` is bytes 0..6, the newline 7, `b "x` 8..11, the `\` 12.
    try testing.expectEqual(12, got.issues.items[1].start);
    try testing.expectEqual(2, got.issues.items[1].len);
}

test "SPICE operators and stray bytes are issues, and lexing goes on" {
    // Oracle: language.md "Expressions": `^`, `<>`, `\`, `'...'` are not in
    // the language; decision G5: a `%` that follows no number is none either.
    var got = try lexer.lex(testing.allocator, "a ^ b <> c \\ d 'e' x % y @ z");
    defer got.deinit(testing.allocator);
    try testing.expectEqualSlices(Tag, &.{ .word, .word, .word, .word, .word, .word, .word, .word, .eof }, got.tokens.items(.tag));
    const want = [_]struct { Code, u32, u16 }{
        .{ .spice_operator, 2, 1 },  .{ .spice_operator, 6, 2 },  .{ .spice_operator, 11, 1 },
        .{ .spice_operator, 15, 1 }, .{ .spice_operator, 17, 1 }, .{ .spice_operator, 21, 1 },
        .{ .unknown_char, 25, 1 },
    };
    try testing.expectEqual(want.len, got.issues.items.len);
    for (want, got.issues.items) |w, issue| {
        try testing.expectEqual(w[0], issue.code);
        try testing.expectEqual(w[1], issue.start);
        try testing.expectEqual(w[2], issue.len);
    }
    // A lone `&` or `|` is no operator of the language.
    try expectLex("a & b | c", &.{ .word, .word, .word, .eof }, &.{ .unknown_char, .unknown_char });
}

test "round trip: every byte is in one token, one blank, one comment or one issue" {
    // Oracle: a round trip. Token texts, issue runs, blanks and comments
    // partition the file.
    const src =
        \\.title "Inverter delay"  // deck
        \\.param vdd = 1.8V  wn = agauss(420nm, 5nm, 3)
        \\Mn (out in vss vss) nch w=wn l=150nm
        \\.meas tran tphl = delay(cross(v(out), vdd/2, fall=1), cross(v(in), vdd/2, rise=1))
        \\X1 (a b) inv { wn = 2um ^ 3 }
        \\
    ;
    var got = try lexer.lex(testing.allocator, src);
    defer got.deinit(testing.allocator);
    var covered: [512]bool = @splat(false);
    try testing.expect(src.len <= covered.len);
    var prev_end: u32 = 0;
    for (got.tokens.items(.tag), got.tokens.items(.start)) |tag, start| {
        // Tokens come in source order and never overlap.
        try testing.expect(start >= prev_end);
        prev_end = lexer.tokenEnd(src, tag, start);
        @memset(covered[start..prev_end], true);
    }
    for (got.issues.items) |issue| {
        for (covered[issue.start..][0..issue.len]) |c| try testing.expect(!c);
        @memset(covered[issue.start..][0..issue.len], true);
    }
    // Every byte left over is a blank or lies in a `//` comment.
    var i: usize = 0;
    while (i < src.len) : (i += 1) {
        if (covered[i]) continue;
        if (src[i] == '/' and src[i + 1] == '/') {
            while (src[i + 1] != '\n') i += 1;
            continue;
        }
        try testing.expect(src[i] == ' ' or src[i] == '\t' or src[i] == '\r');
    }
    // The one issue is the `^` of the last line.
    try testing.expectEqual(1, got.issues.items.len);
    try testing.expectEqual(Tag.eof, got.tokens.items(.tag)[got.tokens.len - 1]);
    try testing.expectEqual(src.len, got.tokens.items(.start)[got.tokens.len - 1]);
}

test "any bytes lex: no panic, ordered tokens, issues inside the file" {
    // Oracle: the lexer's own contract, on 2,000 seeded inputs drawn from
    // the bytes the language uses plus bytes it does not.
    const alphabet = "ab_1.9eE+-*/%=!<>&|?:,()[]{}\"\\'^ \t\r\n$#@~;\x00\xff";
    var prng: std.Random.DefaultPrng = .init(0x5eed);
    const rand = prng.random();
    var buf: [96]u8 = undefined;
    for (0..2000) |_| {
        const n = rand.uintLessThan(usize, buf.len + 1);
        for (buf[0..n]) |*c| c.* = alphabet[rand.uintLessThan(usize, alphabet.len)];
        const src = buf[0..n];
        var got = try lexer.lex(testing.allocator, src);
        defer got.deinit(testing.allocator);
        var prev_end: u32 = 0;
        for (got.tokens.items(.tag), got.tokens.items(.start)) |tag, start| {
            try testing.expect(start >= prev_end);
            prev_end = lexer.tokenEnd(src, tag, start);
            try testing.expect(prev_end <= src.len);
        }
        try testing.expectEqual(Tag.eof, got.tokens.items(.tag)[got.tokens.len - 1]);
        for (got.issues.items) |issue| try testing.expect(issue.start + issue.len <= src.len);
    }
}

test "an allocation failure anywhere is OutOfMemory, with nothing leaked" {
    // Oracle: std.testing.checkAllAllocationFailures.
    const S = struct {
        fn run(gpa: std.mem.Allocator, src: []const u8) !void {
            var got = try lexer.lex(gpa, src);
            got.deinit(gpa);
        }
    };
    try testing.checkAllAllocationFailures(testing.allocator, S.run, .{"R1 (a b) resistor r=1k ^ \"open\n"});
}

test "the cursor: peek, text, glued, and newlines inside brackets" {
    // Oracle: language.md "Files and statements": a statement continues
    // over lines inside `( )` and `[ ]`; "Expressions": `name(` is a call.
    const src = "f(a,\n b) g (c)\n";
    var got = try lexer.lex(testing.allocator, src);
    defer got.deinit(testing.allocator);
    var c: lexer.Cursor = .init(src, got.tokens.slice());
    try testing.expectEqual(Tag.word, c.peek());
    try testing.expectEqualStrings("f", c.text());
    try testing.expectEqual(0, c.at());
    try testing.expect(c.glued());
    try testing.expectEqual(Tag.l_paren, c.peekNext());
    c.advance();
    try testing.expect(c.eat(.l_paren));
    c.nest += 1;
    try testing.expect(!c.eat(.comma));
    c.advance(); // a
    try testing.expect(c.eat(.comma));
    // The newline inside the bracket is stepped over.
    try testing.expectEqual(Tag.word, c.peek());
    try testing.expectEqualStrings("b", c.text());
    c.advance();
    try testing.expect(c.eat(.r_paren));
    c.nest -= 1;
    // `g (` is a name and a group: not glued.
    try testing.expectEqualStrings("g", c.text());
    try testing.expect(!c.glued());
    c.advance();
    c.advance(); // (
    c.advance(); // c
    c.advance(); // )
    // Outside brackets the newline is a token.
    try testing.expectEqual(Tag.newline, c.peek());
    c.advance();
    try testing.expectEqual(Tag.eof, c.peek());
    try testing.expectEqual(Tag.eof, c.peekNext());
}

test "a token's end is the byte after its text, for every token" {
    // Oracle: by hand, the columns of one line: each token's first byte
    // and the byte after its last (a blank, a comment and the line end
    // are in no token; `eof` starts and ends at the length). Then the
    // re-lex (`tokenEnd`, which reads the token again from its start) on
    // a deck that uses every kind of token: the stored end equals it, and
    // `Cursor.text` is the same bytes as `lexer.text`.
    const line = "M1 (d g) nch w=1um  // c\n";
    var got = try lexer.lex(testing.allocator, line);
    defer got.deinit(testing.allocator);
    //                                     M1 (  d  g  )  nch w   =   1um \n  eof
    try testing.expectEqualSlices(u32, &.{ 0, 3, 4, 6, 7, 9, 13, 14, 15, 24, 25 }, got.tokens.items(.start));
    try testing.expectEqualSlices(u32, &.{ 2, 4, 5, 7, 8, 12, 14, 15, 18, 25, 25 }, got.tokens.items(.end));

    const deck =
        \\.model nch bsim4 type=n { vth0 = 0.45 }
        \\B1 (o 0) bsource v=v(a) > 0.5 ? 1mA : -2 ** x && !y || a <= b != c >= d
        \\X1 ("net<3>" n1) inv file="a \"b\".s2p" list=[1, 2e-3] // end
        \\.tran stop=1us step=10ns
        \\
    ;
    var all = try lexer.lex(testing.allocator, deck);
    defer all.deinit(testing.allocator);
    try testing.expectEqual(0, all.issues.items.len);
    var c: lexer.Cursor = .init(deck, all.tokens.slice());
    for (all.tokens.items(.tag), all.tokens.items(.start), all.tokens.items(.end), 0..) |tag, start, end, i| {
        try testing.expectEqual(lexer.tokenEnd(deck, tag, start), end);
        c.pos = @intCast(i);
        try testing.expectEqualStrings(lexer.text(deck, tag, start), c.text());
    }
}
