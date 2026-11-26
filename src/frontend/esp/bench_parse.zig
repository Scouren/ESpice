//! The reader's speed numbers: `parse` over two generated decks, and how
//! its time splits into stages. In: an optional stage count (default
//! 100,000). Out: one table on stdout, a row per deck: its size, its
//! statements, then the milliseconds and the percent of `parse` of the
//! lexer, of interning, of number reading and of the rest (statement
//! structure, the filler, the rows), and `parse` itself in ms and MB/s.
//! Each time is the best of five runs in one arena, emptied before each
//! (so the best run pays no first-use page faults). A stage is timed by
//! doing its work again, alone, through the entry the reader names it by
//! (`statements.lex`, `expr.intern`, `expr.readNumber`): every token is
//! lexed, every name the deck's rows hold is interned into a fresh pool,
//! every number that follows `=` is read. The rest is `parse` minus the
//! three. Run it with `q bench`; it is no test and asserts only that the
//! decks read with no problem.
//!
//! Contents:
//! - `pub fn main(init: std.process.Init) !void`

const std = @import("std");
const core = @import("core");
const lexer = @import("lexer.zig");
const expr = @import("expr.zig");
const rows = @import("rows.zig");
const statements = @import("statements.zig");
const root = @import("root.zig");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const Clock = std.Io.Clock;

/// One deck's best times, in nanoseconds.
const Split = struct {
    lex: i96 = std.math.maxInt(i96),
    intern: i96 = std.math.maxInt(i96),
    numbers: i96 = std.math.maxInt(i96),
    parse: i96 = std.math.maxInt(i96),
    statements: usize = 0,
};

/// Generates the decks, measures each and prints the table.
pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    var args = init.minimal.args.iterate();
    _ = args.skip();
    const stages = if (args.next()) |text| try std.fmt.parseInt(u32, text, 10) else 100_000;
    assert(stages >= 1);
    var buf: [1024]u8 = undefined;
    var out = std.Io.File.stdout().writer(init.io, &buf);
    const w = &out.interface;
    try w.writeAll("deck      MB  statements |  lex ms    % | intern ms    % | numbers ms    % | rest ms    % | parse ms  MB/s\n");
    const ladder_text = try ladder(gpa, stages);
    defer gpa.free(ladder_text);
    try row(w, "ladder", ladder_text, try measure(init, ladder_text));
    const models_text = try models(gpa, @max(stages / 500, 1), 1600);
    defer gpa.free(models_text);
    try row(w, "models", models_text, try measure(init, models_text));
    try w.flush();
}

// ---- private ----

/// An RC ladder of `stages` stages: a source, then a resistor and a
/// capacitor per stage, then `.op`.
fn ladder(gpa: Allocator, stages: u32) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, "V1 (n0 0) vsource dc=1\n");
    for (0..stages) |i| {
        try out.print(gpa, "R{d} (n{d} n{d}) resistor r=1\n", .{ i, i, i + 1 });
        try out.print(gpa, "C{d} (n{d} 0) capacitor c=1p\n", .{ i, i + 1 });
    }
    try out.appendSlice(gpa, ".op\n");
    assert(out.items.len > stages);
    return out.toOwnedSlice(gpa);
}

/// `count` model cards of `params` parameters each, in a settings block.
fn models(gpa: Allocator, count: u32, params: u32) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    for (0..count) |m| {
        try out.print(gpa, ".model nch{d} bsim4 {{\n", .{m});
        for (0..params) |p| try out.print(gpa, "    p{d} = {d}.5e-3\n", .{ p, p });
        try out.appendSlice(gpa, "}\n");
    }
    assert(out.items.len > count);
    return out.toOwnedSlice(gpa);
}

/// The best of five runs of `parse` over `text` and of each stage alone.
fn measure(init: std.process.Init, text: []const u8) !Split {
    const io = init.io;
    var best: Split = .{};
    // One arena for the five runs, emptied before each: after the first,
    // its memory is mapped, so the best run measures the reader and not
    // the page faults of a first use.
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    for (0..5) |_| {
        _ = arena.reset(.retain_capacity);
        var t0 = Clock.awake.now(io);
        const deck = try root.parse(a, io, .{ .path = "bench.esp", .bytes = text });
        best.parse = @min(best.parse, t0.durationTo(Clock.awake.now(io)).toNanoseconds());
        assert(deck.diags.items.len == 0);
        best.statements = deck.stmts.len;

        t0 = Clock.awake.now(io);
        const lexed = try statements.lex(a, text);
        best.lex = @min(best.lex, t0.durationTo(Clock.awake.now(io)).toNanoseconds());
        assert(lexed.issues.items.len == 0);

        t0 = Clock.awake.now(io);
        const names = try internAgain(a, &deck, lexed.tokens.items(.tag));
        best.intern = @min(best.intern, t0.durationTo(Clock.awake.now(io)).toNanoseconds());
        assert(names > 0);

        t0 = Clock.awake.now(io);
        const sum = numbersAgain(text, lexed.tokens.slice());
        best.numbers = @min(best.numbers, t0.durationTo(Clock.awake.now(io)).toNanoseconds());
        assert(sum > 0);
    }
    assert(best.statements > 0);
    return best;
}

/// Interns, into a fresh pool reserved as the reader reserves its own
/// (`statements.nameBound` of the file's token counts), every name the
/// deck's rows hold: each instance's name, its master when it has one,
/// every node, and each model card's name, family and parameter keys.
/// Returns how many.
fn internAgain(a: Allocator, deck: *const root.Deck, tags: []const lexer.Tag) !usize {
    var pool: core.InternPool = .{};
    try pool.reserve(a, statements.nameBound(&pool, statements.count(tags)));
    var tape: core.expr.Tape = .{};
    var nums: std.MultiArrayList(expr.Num) = .empty;
    var exprs: std.ArrayList(core.expr.Span) = .empty;
    var problems: std.ArrayList(expr.Problem) = .empty;
    const out: expr.Out = .{ .gpa = a, .names = &pool, .tape = &tape, .nums = &nums, .exprs = &exprs, .problems = &problems };
    var n: usize = 0;
    for (deck.instances.items(.name), deck.instances.items(.master)) |name, master| {
        _ = try expr.intern(out, deck.names.str(name));
        if (master != core.no_name) _ = try expr.intern(out, deck.names.str(master));
        n += 1 + @intFromBool(master != core.no_name);
    }
    for (deck.nodes.items) |node| _ = try expr.intern(out, deck.names.str(node));
    n += deck.nodes.items.len;
    for (deck.stmts.items(.kind), 0..) |kind, i| {
        if (kind != rows.Kind.of(.model)) continue;
        const card = deck.row(.model, @intCast(i));
        _ = try expr.intern(out, deck.names.str(card.name.n));
        _ = try expr.intern(out, deck.names.str(card.family.n));
        for (0..card.params.len) |k| _ = try expr.intern(out, deck.names.str(deck.item(@TypeOf(card.params), card.params, @intCast(k)).key.n));
        n += 2 + card.params.len;
    }
    assert(tape.ops.items.len == 0);
    return n;
}

/// Reads every number token that follows `=`; returns their sum.
fn numbersAgain(text: []const u8, tokens: lexer.Tokens.Slice) f64 {
    const tags = tokens.items(.tag);
    const starts = tokens.items(.start);
    assert(tags.len >= 1);
    var sum: f64 = 0;
    for (tags[0 .. tags.len - 1], tags[1..], starts[1..]) |before, tag, start| {
        if (before != .equal or tag != .number) continue;
        const got = expr.readNumber(lexer.text(text, tag, start));
        sum += if (got.number) |number| number.value else 0;
    }
    assert(std.math.isFinite(sum));
    return sum;
}

/// One row of the table.
fn row(w: *std.Io.Writer, name: []const u8, text: []const u8, s: Split) !void {
    const rest = s.parse - s.lex - s.intern - s.numbers;
    const parse_ms = ms(s.parse);
    assert(parse_ms > 0);
    const mb = @as(f64, @floatFromInt(text.len)) / 1e6;
    try w.print("{s:<7} {d:>5.2} {d:>10} | {d:>7.1} {d:>4.0} | {d:>9.1} {d:>4.0} | {d:>10.1} {d:>4.0} | {d:>7.1} {d:>4.0} | {d:>8.1} {d:>5.0}\n", .{
        name,                          mb,                         s.statements,
        ms(s.lex),                     100 * ms(s.lex) / parse_ms, ms(s.intern),
        100 * ms(s.intern) / parse_ms, ms(s.numbers),              100 * ms(s.numbers) / parse_ms,
        ms(rest),                      100 * ms(rest) / parse_ms,  parse_ms,
        mb / (parse_ms / 1e3),
    });
}

fn ms(ns: i96) f64 {
    return @as(f64, @floatFromInt(ns)) / 1e6;
}
