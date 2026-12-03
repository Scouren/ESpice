//! The speed of the expansion (`elab/expand.zig`) at each lane width: one
//! deck of many instances of one subcircuit whose values are tapes over
//! its parameters, expanded with every value pass `W` instances to a
//! lane. In: an instance count and a run count (arguments 1 and 2;
//! 20,000 and 9 by default). Out, on stderr: nanoseconds per expanded
//! device, best and median of the runs, per width, and the speed-up
//! against one lane. Every width's values are checked bit for bit against
//! one lane's. Run it with `q bench src/frontend/elab_bench.zig` at each
//! `Q_CPU`; `q asm` on this file shows the lane loops.
//! Cites: none (a measurement).
//!
//! Contents:
//! - `pub fn main(init: std.process.Init) !void`
//! - `Device`'s `pub fn resolve(_: *const Device, key: []const u8) ?core.design.ParamId`:
//!   public only because `template.compile` and `expand.expand` call it

const std = @import("std");
const assert = std.debug.assert;
const esp = @import("esp/root.zig");
const declare = @import("elab/declare.zig");
const template = @import("elab/template.zig");
const expand = @import("elab/expand.zig");
const core = @import("core");

/// The lane widths measured.
const widths = .{ 1, 2, 4, 8, 16, 32 };

/// The one-row device table: a resistor with the settings the cell sets.
const Device = struct {
    primitive: []const u8 = "resistor",
    pins_shown: u8 = 2,
    pins_required: u8 = 2,
    family: []const u8 = "",
    polarity: enum { none, np, bjt } = .none,
    polarity_param: core.design.ParamId = .none,
    card_m: core.design.ParamId = .none,
    card_letter: u8 = 0,

    pub fn resolve(_: *const Device, key: []const u8) ?core.design.ParamId {
        const keys = [_][]const u8{ "r", "tc1", "tc2", "mfactor" };
        for (keys, 0..) |k, i| {
            if (std.mem.eql(u8, k, key)) return @fromBackingInt(@as(u16, @intCast(i)));
        }
        return null;
    }
};

/// Eight resistors, each value a tape of arithmetic over the cell's five
/// parameters and `temper`, one with a library call (`exp`).
const cell =
    \\.subckt cell (p q) r0=1k w=1u l=2u tc=1m k=2 {
    \\    .param sq = l/w  dt = temper - 27
    \\    R1 (p q) resistor r=r0*sq*(1 + tc*dt) tc1=tc
    \\    R2 (p 0) resistor r=r0*(1 + tc*dt + tc*tc*dt*dt) tc1=tc*2
    \\    R3 (q 0) resistor r=r0/sq + k*w/l tc2=tc*tc
    \\    R4 (p q) resistor r=(r0 + k)*(l + w)/(l*w*1e12)
    \\    R5 (p 0) resistor r=r0*k/(1 + k*sq) tc1=-tc
    \\    R6 (q 0) resistor r=r0*exp(tc*dt) tc2=tc/2
    \\    R7 (p q) resistor r=max(r0*sq, r0/sq) + min(k, 3)
    \\    R8 (p 0) resistor r=r0*(k - 1)*(k + 1)/(k*k + 1)
    \\}
    \\
;

/// Builds the deck, expands it at every width and prints one line each.
/// Fails only with `OutOfMemory`, an argument that does not read as a
/// number, or a width whose values differ from one lane's.
pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    var args = init.minimal.args.iterate();
    _ = args.skip();
    const n: usize = if (args.next()) |text| try std.fmt.parseInt(usize, text, 10) else 20_000;
    const runs: usize = if (args.next()) |text| try std.fmt.parseInt(usize, text, 10) else 9;
    assert(n >= 1 and runs >= 1);
    var src: std.ArrayList(u8) = .empty;
    try src.appendSlice(arena, cell);
    // Varied, exactly representable settings: no instance is special.
    for (0..n) |i| try src.print(arena, "X{d} (a{d} b{d}) cell r0={d}.5 k={d}.25 tc={d}m\n", .{ i, i, i, 100 + i % 997, 1 + i % 7, i % 5 });
    var deck = try esp.parse(arena, io, .{ .path = "bench.esp", .bytes = src.items });
    if (deck.diags.items.len != 0) return error.DeckHasProblems;
    var declared = try declare.declare(arena, &deck);
    const devices = [_]Device{.{}};
    const tm = try template.compile(arena, &deck, &declared, &devices);
    if (tm.diags.items.len != 0) return error.DeckHasProblems;
    // Every name the expansion makes is interned once, before any run is timed.
    const want = (try expand.expand(1, arena, &deck, &declared, &tm, &devices)).design.value;
    const times = try arena.alloc(u64, runs);
    std.debug.print("instances={d} devices={d} runs={d}\n", .{ n, 8 * n, runs });
    var one: f64 = 0;
    inline for (widths) |W| {
        for (times) |*t| {
            // A run's rows die with its own arena: the pool gains no name.
            var scratch: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
            defer scratch.deinit();
            const start = std.Io.Timestamp.now(io, .awake);
            const x = try expand.expand(W, scratch.allocator(), &deck, &declared, &tm, &devices);
            t.* = @intCast(start.durationTo(std.Io.Timestamp.now(io, .awake)).nanoseconds);
            if (!std.mem.eql(u8, std.mem.sliceAsBytes(want), std.mem.sliceAsBytes(x.design.value))) return error.LaneDiffers;
        }
        std.mem.sort(u64, times, {}, std.sort.asc(u64));
        const per: f64 = @floatFromInt(8 * n);
        const best = @as(f64, @floatFromInt(times[0])) / per;
        const median = @as(f64, @floatFromInt(times[times.len / 2])) / per;
        if (W == 1) one = median;
        std.debug.print("expand W={d:<3} best {d:7.2} median {d:7.2} ns/device  x{d:.2}\n", .{ W, best, median, one / median });
    }
}
