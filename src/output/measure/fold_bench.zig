//! The speed of a `par()` waveform: `column.fold` once per sample. In: a
//! sample count and a run count (arguments 1 and 2; 1,000,000 and 9 by
//! default). Out, on stderr: nanoseconds per sample, best and median of the
//! runs, and the sum of the samples as its bits, for two tapes: a branch
//! power (arithmetic alone) and one with a comparison, logic, a power and a
//! select. The sum is the same before and after any change that keeps the
//! values. Run it with `q bench src/output/measure/fold_bench.zig`.
//! Cites: none (a measurement).
//!
//! Contents:
//! - `pub fn main(init: std.process.Init) !void`

const std = @import("std");
const assert = std.debug.assert;
const core = @import("core");
const columns = @import("column.zig");

/// (v(a) - v(b)) * i(vx): the power of a branch, `par()`'s documented use.
const power = [_]core.MeasureOp{ .{ .vector = "v(a)" }, .{ .vector = "v(b)" }, .sub, .{ .vector = "i(vx)" }, .mul };
/// v(a) > 0.5 && !(v(b) >= 1) ? v(a) ** 2 : -v(b): each operator class once.
const logic = [_]core.MeasureOp{ .{ .vector = "v(a)" }, .{ .num = 0.5 }, .gt, .{ .vector = "v(b)" }, .{ .num = 1 }, .ge, .not, .@"and", .{ .vector = "v(a)" }, .{ .num = 2 }, .pow, .{ .vector = "v(b)" }, .neg, .ternary };

const names: []const []const u8 = &.{ "time", "v(a)", "v(b)", "i(vx)" };

/// Times `fold` over every sample of each tape and prints the figures.
pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    var args = init.minimal.args.iterate();
    _ = args.skip();
    const rows: usize = if (args.next()) |text| try std.fmt.parseInt(usize, text, 10) else 1_000_000;
    const runs: usize = if (args.next()) |text| try std.fmt.parseInt(usize, text, 10) else 9;
    assert(rows >= 1 and runs >= 1);
    const data = try arena.alloc(f64, names.len * rows);
    // Varied, exactly representable samples: no row is special.
    for (0..rows) |i| for (0..names.len) |k| {
        data[names.len * i + k] = 0.25 + @as(f64, @floatFromInt((i * (2 * k + 3)) % 1021)) / 1024.0;
    };
    const times = try arena.alloc(u64, runs);
    std.debug.print("samples={d} runs={d}\n", .{ rows, runs });
    inline for (.{ "power", "logic" }, .{ &power, &logic }) |name, tape| {
        var par: columns.Par = .{ .base = .{ .data = data, .stride = names.len, .offset = 0, .complex = false, .part = .real }, .ops = tape, .names = names };
        // Each vector's column, resolved once, as `Wave.waveform` does.
        for (tape) |op| if (op == .vector) {
            par.columns[par.cached] = @intCast(columns.columnIndex(names, op.vector).?);
            par.cached += 1;
        };
        const wave: columns.Waveform = .{ .par = par };
        var sum: f64 = 0;
        for (times) |*t| {
            const start = std.Io.Timestamp.now(io, .awake);
            sum = 0;
            for (0..rows) |i| sum += wave.get(i);
            t.* = @intCast(start.durationTo(std.Io.Timestamp.now(io, .awake)).nanoseconds);
        }
        std.mem.sort(u64, times, {}, std.sort.asc(u64));
        const per: f64 = @floatFromInt(rows);
        std.debug.print("{s:<6} best {d:.2} ns/sample  median {d:.2} ns/sample  sum 0x{x:0>16}\n", .{
            name,                                                @as(f64, @floatFromInt(times[0])) / per,
            @as(f64, @floatFromInt(times[times.len / 2])) / per, @as(u64, @bitCast(sum)),
        });
    }
}
