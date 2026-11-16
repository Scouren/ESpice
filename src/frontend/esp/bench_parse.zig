//! The reader's speed number: `parse` over generated decks, in MB/s. In:
//! an optional stage count (default 100,000). Out: one line per deck on
//! stdout: its bytes, its statements, the lexer alone and the whole
//! `parse`, each the best of five runs. Run it with `q bench`; it is no
//! test and asserts only that the decks read with no problem.
//!
//! Contents:
//! - `pub fn main(init: std.process.Init) !void`

const std = @import("std");
const core = @import("core");
const lex = @import("lexer.zig").lex;
const root = @import("root.zig");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;

/// Generates the decks, reads each five times and prints its line.
pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    var args = init.minimal.args.iterate();
    _ = args.skip();
    const stages = if (args.next()) |text| try std.fmt.parseInt(u32, text, 10) else 100_000;
    assert(stages >= 1);
    const ladder_text = try ladder(gpa, stages);
    defer gpa.free(ladder_text);
    try measure(init, "ladder", ladder_text);
    const models_text = try models(gpa, @max(stages / 500, 1), 1600);
    defer gpa.free(models_text);
    try measure(init, "models", models_text);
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

fn measure(init: std.process.Init, name: []const u8, text: []const u8) !void {
    const io = init.io;
    var best_lex: i96 = std.math.maxInt(i96);
    var best_parse: i96 = std.math.maxInt(i96);
    var statements: usize = 0;
    for (0..5) |_| {
        var arena: std.heap.ArenaAllocator = .init(init.gpa);
        defer arena.deinit();
        var t0 = std.Io.Clock.awake.now(io);
        const lexed = try lex(arena.allocator(), text);
        best_lex = @min(best_lex, t0.durationTo(std.Io.Clock.awake.now(io)).toNanoseconds());
        assert(lexed.issues.items.len == 0);
        _ = arena.reset(.retain_capacity);
        t0 = std.Io.Clock.awake.now(io);
        const deck = try root.parse(arena.allocator(), io, .{ .path = "bench.esp", .bytes = text });
        best_parse = @min(best_parse, t0.durationTo(std.Io.Clock.awake.now(io)).toNanoseconds());
        assert(deck.diags.items.len == 0);
        statements = deck.stmts.len;
    }
    const mb = @as(f64, @floatFromInt(text.len)) / 1e6;
    var buf: [256]u8 = undefined;
    var w = std.Io.File.stdout().writer(io, &buf);
    try w.interface.print("{s}: {d:.2} MB, {d} statements, lex {d:.0} MB/s, parse {d:.0} MB/s\n", .{
        name, mb, statements, mb / (@as(f64, @floatFromInt(best_lex)) / 1e9), mb / (@as(f64, @floatFromInt(best_parse)) / 1e9),
    });
    try w.interface.flush();
}
