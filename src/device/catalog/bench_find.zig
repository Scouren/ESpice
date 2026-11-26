//! Benchmark of `Table.find`, the lookup of one card key: a hand-built
//! table of 4,096 sorted keys (bsimcmg, the largest real model, has about
//! 3,900), every key looked up once a pass in a shuffled order. Run by
//! `q bench`; prints nanoseconds per lookup. Not product code and not a
//! test.
//!
//! Contents:
//! - `pub fn main(init: std.process.Init) !void`

const std = @import("std");
const params = @import("params.zig");

/// The number of keys in the table.
const n = 4096;

/// Times `reps` passes (default 2,000 as the first argument) of `n`
/// lookups and prints the best pass.
pub fn main(init: std.process.Init) !void {
    const io = init.io;
    var args = init.minimal.args.iterate();
    _ = args.skip();
    const reps = if (args.next()) |a| try std.fmt.parseInt(usize, a, 10) else 2_000;
    var names: [n][6]u8 = undefined;
    var keys: [n]params.Key = undefined;
    var rows: [n]params.Param = undefined;
    var order: [n]u16 = undefined;
    for (&names, &keys, &rows, &order, 0..) |*name, *key, *row, *o, i| {
        // Zero-padded, so the keys are in byte order as written.
        _ = std.fmt.bufPrint(name, "p{d:0>5}", .{i}) catch unreachable;
        key.* = .{ .name = name, .param = @fromBackingInt(@intCast(i)) };
        row.* = .{ .field = name, .default = 0, .offset = @intCast(8 * i), .given = params.no_given, .kind = .f64, .on = .model, .flags = .{} };
        o.* = @intCast(i);
    }
    var prng = std.Random.DefaultPrng.init(3);
    prng.random().shuffle(u16, &order);
    const table: params.Table = .{ .params = &rows, .keys = &keys, .model_size = n * 8, .instance_size = 0 };
    var best: u64 = std.math.maxInt(u64);
    var hits: usize = 0;
    for (0..reps) |_| {
        const start = std.Io.Timestamp.now(io, .awake);
        for (order) |i| hits += @intFromBool(table.find(&names[i]) != null);
        const ns: u64 = @intCast(start.durationTo(std.Io.Timestamp.now(io, .awake)).nanoseconds);
        best = @min(best, ns);
    }
    std.debug.assert(hits == n * reps);
    std.debug.print("find keys={d} reps={d}: {d:.1} ns/lookup\n", .{ n, reps, @as(f64, @floatFromInt(best)) / n });
}
