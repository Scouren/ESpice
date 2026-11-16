//! Benchmark of the finite check: scalar oracle against the vector form, on
//! one column of finite values. Run by `q bench`; prints nanoseconds per
//! value for each form. Not product code and not a test.
//!
//! Contents:
//! - `pub fn main(init: std.process.Init) !void`

const std = @import("std");
const finite = @import("finite.zig");

/// Times both forms over `n` finite values, `reps` passes each, and prints
/// the best pass of each. Arguments: `n` (default 1,000,000), `reps`
/// (default 200).
pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = init.gpa;
    var args = try init.minimal.args.iterateAllocator(gpa);
    defer args.deinit();
    _ = args.skip();
    const n = if (args.next()) |a| try std.fmt.parseInt(usize, a, 10) else 1_000_000;
    const reps = if (args.next()) |a| try std.fmt.parseInt(usize, a, 10) else 200;
    const values = try gpa.alloc(f64, n);
    defer gpa.free(values);
    var prng = std.Random.DefaultPrng.init(1);
    for (values) |*v| v.* = prng.random().float(f64);

    var best = [2]u64{ std.math.maxInt(u64), std.math.maxInt(u64) };
    var verdicts: usize = 0;
    for (0..reps) |_| {
        inline for (.{ finite.allFiniteScalar, finite.allFinite }, 0..) |form, k| {
            const start = std.Io.Timestamp.now(io, .awake);
            const ok = form(values);
            const ns: u64 = @intCast(start.durationTo(std.Io.Timestamp.now(io, .awake)).nanoseconds);
            verdicts += @intFromBool(ok);
            best[k] = @min(best[k], ns);
        }
    }
    std.debug.assert(verdicts == 2 * reps);
    const per = [2]f64{ @as(f64, @floatFromInt(best[0])) / @as(f64, @floatFromInt(n)), @as(f64, @floatFromInt(best[1])) / @as(f64, @floatFromInt(n)) };
    std.debug.print("allFinite n={d} reps={d} lanes={d}: scalar {d:.3} ns/value, vector {d:.3} ns/value, ratio {d:.2}\n", .{ n, reps, finite.lanes, per[0], per[1], per[0] / per[1] });
}
