//! Benchmark of a list write to a dense array parameter: one `write` per
//! element (the oracle, `writeListScalar`) against the checked copy
//! (`writeList`), on hand-built tables of 48 and 1,024 `f64` elements. Run
//! by `q bench`; prints nanoseconds per element for each form. Not product
//! code and not a test.
//!
//! Contents:
//! - `pub fn main(init: std.process.Init) !void`

const std = @import("std");
const params = @import("params.zig");

/// The largest array measured.
const top = 1024;

/// Times both forms on arrays of 48 and `top` elements, `reps` passes each
/// (default 200,000 as the first argument), and prints the best pass.
pub fn main(init: std.process.Init) !void {
    const io = init.io;
    var args = init.minimal.args.iterate();
    _ = args.skip();
    const reps = if (args.next()) |a| try std.fmt.parseInt(usize, a, 10) else 200_000;
    var rows: [top]params.Param = undefined;
    var values: [top]f64 = undefined;
    var blob: [top * 8]u8 align(16) = undefined;
    var prng = std.Random.DefaultPrng.init(2);
    for (&rows, &values, 0..) |*row, *v, k| {
        row.* = .{ .field = "e", .default = 0, .offset = @intCast(8 * k), .given = params.no_given, .kind = .f64, .on = .model, .flags = .{} };
        v.* = prng.random().float(f64);
    }
    for ([_]u16{ 48, top }) |len| {
        rows[0].span = len;
        rows[0].flags.dense = true;
        const table: params.Table = .{ .params = &rows, .keys = &.{}, .model_size = top * 8, .instance_size = 0 };
        var best = [2]u64{ std.math.maxInt(u64), std.math.maxInt(u64) };
        for (0..reps) |_| {
            inline for (.{ params.writeListScalar, params.writeList }, 0..) |form, k| {
                const start = std.Io.Timestamp.now(io, .awake);
                try form(&blob, &table, @fromBackingInt(0), values[0..len]);
                const ns: u64 = @intCast(start.durationTo(std.Io.Timestamp.now(io, .awake)).nanoseconds);
                best[k] = @min(best[k], ns);
            }
        }
        std.debug.assert(std.mem.eql(u8, blob[0 .. @as(usize, len) * 8], std.mem.sliceAsBytes(values[0..len])));
        const n: f64 = @floatFromInt(len);
        const scalar = @as(f64, @floatFromInt(best[0])) / n;
        const vector = @as(f64, @floatFromInt(best[1])) / n;
        std.debug.print("writeList elements={d} reps={d}: scalar {d:.3} ns/element, checked copy {d:.3} ns/element, ratio {d:.2}\n", .{ len, reps, scalar, vector, scalar / vector });
    }
}
