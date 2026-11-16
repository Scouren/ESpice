//! The speed of `core.expr_lanes` against `core.expr`: one tape evaluated
//! for many rows. In: a row count and a run count (arguments 1 and 2;
//! 1,000,000 and 9 by default). Out, on stderr: nanoseconds per row, best
//! and median of the runs, for `expr.eval` called once per row and for
//! `expr_lanes.evalRows` at each lane width, on two tapes: one of
//! arithmetic alone (a resistance with its temperature coefficients and
//! geometry) and one bound by library calls (a diode current: `exp`, `ln`
//! and a power). Every lane result is checked against the scalar one.
//! Run it with `q bench src/core/expr_bench.zig`; `q asm` on this file
//! shows `expr_bench_rows8`, the arithmetic tape eight lanes wide.
//! Cites: none (a measurement).
//!
//! Contents:
//! - `pub fn main(init: std.process.Init) !void`
//! - `pub export fn expr_bench_rows8(r0: [*]const f64, tc1: [*]const f64, tc2: [*]const f64, l: [*]const f64, w: [*]const f64, temper: [*]const f64, out: [*]f64, rows: usize) void`
//! - `RowEnv.leaf(env: RowEnv, op: Op, index: usize) f64`
//! - `RowEnv.draw(env: RowEnv, index: usize, code: expr.Code, args: []const f64) f64`

const std = @import("std");
const assert = std.debug.assert;
const core = @import("core");
const expr = core.expr;
const lanes = core.expr_lanes;
const Op = expr.Op;

/// The lane widths measured.
const widths = .{ 1, 2, 4, 8, 16, 32, 64 };

/// r0 * (1 + tc1*dt + tc2*dt*dt) * l / w with dt = temper - tnom: 20
/// rows, 10 leaves and 10 operators. Slots: r0, tc1, tc2, l, w; global 0
/// is tnom; constant 0 is 1.
const arith = [_]Op{
    .{ .code = .slot, .a = 0 }, .{ .code = .num, .a = 0 }, .{ .code = .slot, .a = 1 }, .{ .code = .temper },
    .{ .code = .global },       .{ .code = .sub },         .{ .code = .mul },          .{ .code = .add },
    .{ .code = .slot, .a = 2 }, .{ .code = .temper },      .{ .code = .global },       .{ .code = .sub },
    .{ .code = .sqr },          .{ .code = .mul },         .{ .code = .add },          .{ .code = .mul },
    .{ .code = .slot, .a = 3 }, .{ .code = .mul },         .{ .code = .slot, .a = 4 }, .{ .code = .div },
};

/// r0 * (exp(tc1 / (l * ln(temper + 273.15))) - 1) + w ** 1.5: 15 rows of
/// which three are library calls (`exp`, `ln`, a power). Constants: 1,
/// 273.15, 1.5.
const library = [_]Op{
    .{ .code = .slot, .a = 0 }, .{ .code = .slot, .a = 1 }, .{ .code = .slot, .a = 3 }, .{ .code = .temper },
    .{ .code = .num, .a = 1 },  .{ .code = .add },          .{ .code = .ln },           .{ .code = .mul },
    .{ .code = .div },          .{ .code = .exp },          .{ .code = .num, .a = 0 },  .{ .code = .sub },
    .{ .code = .mul },          .{ .code = .slot, .a = 4 }, .{ .code = .num, .a = 2 },  .{ .code = .pow_real },
    .{ .code = .add },
};

const consts = [_]f64{ 1, 273.15, 1.5 };
const globals = [_]f64{27};

/// The scalar environment of one row of the columns.
const RowEnv = struct {
    columns: lanes.Columns,
    row: usize,

    pub fn leaf(env: RowEnv, op: Op, index: usize) f64 {
        _ = index;
        return switch (op.code) {
            .slot => env.columns.slots[op.a][env.row],
            .global => env.columns.globals[op.a],
            .temper => env.columns.temper[env.row],
            else => std.math.nan(f64),
        };
    }

    pub fn draw(_: RowEnv, index: usize, code: expr.Code, args: []const f64) f64 {
        _ = index;
        _ = code;
        return args[0];
    }
};

/// Measures both tapes and prints one line per form. Fails only with
/// `OutOfMemory` or a row count that does not read as a number.
pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    var args = init.minimal.args.iterate();
    _ = args.skip();
    const rows: usize = if (args.next()) |text| try std.fmt.parseInt(usize, text, 10) else 1_000_000;
    const runs: usize = if (args.next()) |text| try std.fmt.parseInt(usize, text, 10) else 9;
    assert(rows >= 1 and runs >= 1);
    var cells: [6][]f64 = undefined;
    for (&cells, 0..) |*column, k| {
        column.* = try arena.alloc(f64, rows);
        // Positive, varied, exactly representable steps: no row is special.
        for (column.*, 0..) |*cell, row| cell.* = 0.5 + @as(f64, @floatFromInt((row * (2 * k + 3)) % 1021)) / 1024.0;
    }
    const columns: lanes.Columns = .{ .slots = &.{ cells[0], cells[1], cells[2], cells[3], cells[4] }, .globals = &globals, .temper = cells[5] };
    const want = try arena.alloc(f64, rows);
    const got = try arena.alloc(f64, rows);
    const times = try arena.alloc(u64, runs);
    std.debug.print("rows={d} runs={d}\n", .{ rows, runs });
    inline for (.{ "arith", "library" }, .{ &arith, &library }) |name, tape| {
        const ops: []const Op = tape;
        for (times) |*t| {
            const start = std.Io.Timestamp.now(io, .awake);
            scalarRows(ops, columns, want);
            t.* = @intCast(start.durationTo(std.Io.Timestamp.now(io, .awake)).nanoseconds);
        }
        const scalar = report(name, 0, times, rows, 0);
        inline for (widths) |W| {
            const stack = try arena.alloc(lanes.Lanes(W), expr.depth(ops).?);
            for (times) |*t| {
                const start = std.Io.Timestamp.now(io, .awake);
                lanes.evalRows(W, .ieee, ops, &consts, columns, stack, got);
                t.* = @intCast(start.durationTo(std.Io.Timestamp.now(io, .awake)).nanoseconds);
            }
            for (want, got) |a, b| if (@as(u64, @bitCast(a)) != @as(u64, @bitCast(b))) return error.LaneDiffers;
            _ = report(name, W, times, rows, scalar);
        }
    }
}

/// The arithmetic tape eight lanes wide over caller columns: the function
/// `q asm` shows. Asserts nothing; `rows` entries must be readable in
/// every column and writable in `out`.
pub export fn expr_bench_rows8(r0: [*]const f64, tc1: [*]const f64, tc2: [*]const f64, l: [*]const f64, w: [*]const f64, temper: [*]const f64, out: [*]f64, rows: usize) void {
    var stack: [8]lanes.Lanes(8) = undefined;
    const columns: lanes.Columns = .{ .slots = &.{ r0[0..rows], tc1[0..rows], tc2[0..rows], l[0..rows], w[0..rows] }, .globals = &globals, .temper = temper[0..rows] };
    lanes.evalRows(8, .ieee, &arith, &consts, columns, &stack, out[0..rows]);
}

// ---- private ----

/// `expr.eval` once per row: the form the lanes replace.
fn scalarRows(ops: []const Op, columns: lanes.Columns, out: []f64) void {
    var stack: [16]f64 = undefined;
    assert(expr.depth(ops).? <= stack.len);
    assert(columns.temper.len >= out.len);
    for (out, 0..) |*o, row| o.* = expr.eval(.ieee, ops, &consts, RowEnv{ .columns = columns, .row = row }, &stack);
    std.mem.doNotOptimizeAway(out.ptr);
}

/// Prints the best and median of `times` as nanoseconds per row and
/// returns the best; `W` 0 is the scalar form, and `scalar` its best time.
fn report(name: []const u8, comptime W: comptime_int, times: []u64, rows: usize, scalar: f64) f64 {
    assert(times.len >= 1);
    assert(rows >= 1);
    std.mem.sort(u64, times, {}, std.sort.asc(u64));
    const per: f64 = @floatFromInt(rows);
    const best = @as(f64, @floatFromInt(times[0])) / per;
    const median = @as(f64, @floatFromInt(times[times.len / 2])) / per;
    if (W == 0) {
        std.debug.print("{s:8} eval per row    best {d:7.2} median {d:7.2} ns/row\n", .{ name, best, median });
    } else {
        std.debug.print("{s:8} evalRows W={d:<3}   best {d:7.2} median {d:7.2} ns/row  x{d:.2}\n", .{ name, W, best, median, scalar / best });
    }
    return best;
}
