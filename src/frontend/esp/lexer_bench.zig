//! Speed of the reader's first stage, scalar against vector. In: the
//! number of runs (first argument, 21 when absent). Out, on stderr: for
//! two decks built in memory (a 100,000-stage RC ladder, and 150,000
//! seeded lines of the kinds a real deck holds), megabytes a second and
//! nanoseconds a token of `lexer.lex` and `lexer_simd.lex`, the best and
//! the median run, into fresh pages (the allocator of the process: every
//! run pays its page faults) and into warm ones (a touched buffer); then
//! nanoseconds a number of `number.read` over each deck's number tokens.
//! The two lexers are checked to give the same rows first; a difference
//! ends the run with an error.
//! Cites: none (a measurement).
//!
//! Contents:
//! - `pub fn main(init: std.process.Init) !void`

const std = @import("std");
const lexer = @import("lexer.zig");
const lexer_simd = @import("lexer_simd.zig");
const number = @import("number.zig");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;

/// One timed thing: its best and its median run, in nanoseconds.
const Timing = struct { best: u64, median: u64 };

const runs_max = 201;

/// Runs the benchmark. Fails when the vector lexer disagrees with the
/// scalar one on a deck, when the run count is not 1 to 201, or when
/// memory runs out.
pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    var args = init.minimal.args.iterate();
    _ = args.next();
    const runs = if (args.next()) |text| try std.fmt.parseInt(usize, text, 10) else 21;
    if (runs < 1 or runs > runs_max) return error.RunsOutOfRange;
    const decks = [_]struct { []const u8, []u8 }{
        .{ "ladder", try ladder(gpa, 100_000) },
        .{ "mixed", try mixed(gpa, 150_000) },
    };
    defer for (decks) |deck| gpa.free(deck[1]);
    for (decks) |deck| {
        const name, const src = deck;
        var want = try lexer.lex(gpa, src);
        defer want.deinit(gpa);
        {
            var got = try lexer_simd.lex(gpa, src);
            defer got.deinit(gpa);
            if (!std.mem.eql(lexer.Tag, want.tokens.items(.tag), got.tokens.items(.tag))) return error.TagsDiffer;
            if (!std.mem.eql(u32, want.tokens.items(.start), got.tokens.items(.start))) return error.StartsDiffer;
            if (!std.mem.eql(u32, want.tokens.items(.end), got.tokens.items(.end))) return error.EndsDiffer;
            if (want.issues.items.len != got.issues.items.len) return error.IssuesDiffer;
        }
        const tokens = want.tokens.len;
        std.debug.print("{s}: {d} bytes, {d} tokens, {d} issues, rows identical\n", .{ name, src.len, tokens, want.issues.items.len });

        // Warm memory: room for either lexer's tables, touched once.
        const warm = try gpa.alloc(u8, src.len * 12 + 4096);
        defer gpa.free(warm);
        @memset(warm, 0);
        inline for (.{ "fresh", "warm" }) |pages| {
            var both: [2]Timing = undefined;
            inline for (.{ lexer.lex, lexer_simd.lex }, 0..) |lex, which| {
                var samples: [runs_max]u64 = undefined;
                for (samples[0..runs]) |*sample| {
                    var fixed: std.heap.FixedBufferAllocator = .init(warm);
                    const a = if (comptime std.mem.eql(u8, pages, "warm")) fixed.allocator() else gpa;
                    const t0: std.Io.Timestamp = .now(init.io, .awake);
                    var got = try @call(.never_inline, lex, .{ a, src });
                    const t1: std.Io.Timestamp = .now(init.io, .awake);
                    assert(got.tokens.len == tokens);
                    got.deinit(a);
                    sample.* = @intCast(t0.durationTo(t1).nanoseconds);
                }
                both[which] = timing(samples[0..runs]);
                std.debug.print("  {s} lex, {s} pages: best {d:7.1} MB/s {d:5.2} ns/token   median {d:7.1} MB/s {d:5.2} ns/token\n", .{
                    if (which == 0) "scalar" else "vector", pages,
                    rate(src.len, both[which].best),        per(both[which].best, tokens),
                    rate(src.len, both[which].median),      per(both[which].median, tokens),
                });
            }
            std.debug.print("  vector over scalar, {s} pages: {d:.2} times (best), {d:.2} times (median)\n", .{ pages, ratio(both[0].best, both[1].best), ratio(both[0].median, both[1].median) });
        }

        // The number scan alone: every number token's text through `number.read`.
        var texts: std.ArrayList([]const u8) = .empty;
        defer texts.deinit(gpa);
        for (want.tokens.items(.tag), want.tokens.items(.start)) |tag, start| {
            if (tag == .number) try texts.append(gpa, lexer.text(src, tag, start));
        }
        var samples: [runs_max]u64 = undefined;
        var sum: f64 = 0;
        for (samples[0..runs]) |*sample| {
            const t0: std.Io.Timestamp = .now(init.io, .awake);
            sum = readAll(texts.items);
            const t1: std.Io.Timestamp = .now(init.io, .awake);
            sample.* = @intCast(t0.durationTo(t1).nanoseconds);
        }
        const read = timing(samples[0..runs]);
        std.debug.print("  number.read over {d} numbers (sum {e}): best {d:5.2} ns/number   median {d:5.2} ns/number\n", .{ texts.items.len, sum, per(read.best, texts.items.len), per(read.median, texts.items.len) });
    }
}

// ---- private ----

/// A 100,000-stage RC ladder in the ESPice language: one resistor and one
/// capacitor a stage. The caller frees it.
fn ladder(gpa: Allocator, stages: u32) Allocator.Error![]u8 {
    assert(stages > 0);
    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    const w = &out.writer;
    w.writeAll("// RC ladder\nv1 (n0 0) vsource dc=1V\n") catch return error.OutOfMemory;
    for (0..stages) |k| {
        w.print("r{d} (n{d} n{d}) resistor r=1k\n", .{ k + 1, k, k + 1 }) catch return error.OutOfMemory;
        w.print("c{d} (n{d} 0) capacitor c=1p\n", .{ k + 1, k + 1 }) catch return error.OutOfMemory;
    }
    w.writeAll(".tran stop=1us step=1ns\n") catch return error.OutOfMemory;
    assert(out.written().len > stages);
    return out.toOwnedSlice();
}

/// `lines` lines of the kinds a deck holds, in seeded order: devices with
/// fractions and exponents, subcircuit calls with settings, comments,
/// parameters with arithmetic, measurements, and one line in a hundred
/// each with a string, a `**`, a comparison. The caller frees it.
fn mixed(gpa: Allocator, lines: u32) Allocator.Error![]u8 {
    assert(lines > 0);
    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    const w = &out.writer;
    var prng: std.Random.DefaultPrng = .init(0x5eed);
    const r = prng.random();
    w.writeAll(".title \"mixed deck\"\n.include \"models/nch.esp\"\n") catch return error.OutOfMemory;
    for (0..lines) |k| {
        const a = r.uintLessThan(u32, 5000);
        const b = r.uintLessThan(u32, 5000);
        (switch (r.uintLessThan(u32, 100)) {
            0...29 => w.print("M{d} (n{d} n{d} vss vss) nch w={d}.{d}um l=180nm m={d}\n", .{ k, a, b, a % 9 + 1, b % 10, b % 4 + 1 }),
            30...49 => w.print("R{d} (n{d} n{d}) resistor r={d}.{d}k\n", .{ k, a, b, a % 90 + 1, b % 10 }),
            50...64 => w.print("C{d} (n{d} 0) capacitor c={d}e-15\n", .{ k, a, b % 900 + 1 }),
            65...74 => w.print("X{d} (n{d} n{d} vdd vss) inv_x{d} {{ wn = {d}um  wp = {d}um }}\n", .{ k, a, b, a % 8 + 1, a % 4 + 1, b % 4 + 2 }),
            75...84 => w.print("// stage {d}: net n{d} drives n{d}, 50% duty\n", .{ k, a, b }),
            85...89 => w.print(".param p{d} = (w{d} / l{d}) * 1.5e-6 + {d}mV\n", .{ k, a % 50, b % 50, a % 900 }),
            90...92 => w.print("V{d} (n{d} 0) vsource dc=1.8V  // supply\n", .{ k, a }),
            93...94 => w.print(".meas tran t{d} = delay(cross(v(n{d}), vdd/2, fall=1), cross(v(n{d}), vdd/2, rise=1))\n", .{ k, a, b }),
            95 => w.print(".param q{d} = k{d}**2 * 1e-6\n", .{ k, a % 50 }),
            96 => w.print(".lib \"corners/tt_{d}.lib\" tt\n", .{a % 7}),
            97 => w.print(".param s{d} = a{d} > b{d} ? a{d} : b{d}\n", .{ k, a % 50, b % 50, a % 50, b % 50 }),
            else => w.writeAll("\n"),
        }) catch return error.OutOfMemory;
    }
    w.writeAll(".tran stop=10ns step=1ps\n") catch return error.OutOfMemory;
    assert(out.written().len > lines);
    return out.toOwnedSlice();
}

/// The sum of the values `number.read` gives for `texts`; a refused text
/// adds its code.
noinline fn readAll(texts: []const []const u8) f64 {
    var sum: f64 = 0;
    for (texts) |text| {
        const got = number.read(text);
        sum += if (got.number) |n| n.value else @floatFromInt(@backingInt(got.code.?));
    }
    assert(std.math.isFinite(sum));
    return sum;
}

/// Sorts `samples` and takes the first and the middle one. Asserts at
/// least one sample.
fn timing(samples: []u64) Timing {
    assert(samples.len >= 1);
    std.mem.sort(u64, samples, {}, std.sort.asc(u64));
    assert(samples[0] <= samples[samples.len / 2]);
    return .{ .best = samples[0], .median = samples[samples.len / 2] };
}

fn rate(bytes: usize, ns: u64) f64 {
    return @as(f64, @floatFromInt(bytes)) * 1e3 / @as(f64, @floatFromInt(ns));
}

fn per(ns: u64, count: usize) f64 {
    return @as(f64, @floatFromInt(ns)) / @as(f64, @floatFromInt(count));
}

fn ratio(scalar_ns: u64, vector_ns: u64) f64 {
    return @as(f64, @floatFromInt(scalar_ns)) / @as(f64, @floatFromInt(vector_ns));
}
