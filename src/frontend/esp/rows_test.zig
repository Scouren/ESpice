//! Tests of the word form of the reader's rows. Oracles: widths counted
//! by hand from the rule in `rows.width`'s doc comment (1 per flag, enum
//! or id; 1 + payload for an optional; the sum for a struct; 1 + the
//! widest member for a union); a word image written by hand; the round
//! trip `get(put(v)) == v`; and determinism (equal values give equal
//! words whatever the buffer held).

const std = @import("std");
const testing = std.testing;
const core = @import("core");
const schema = @import("schema.zig");
const calls = @import("schema_calls.zig");
const structure = @import("schema_structure.zig");
const time = @import("schema_time.zig");
const devices = @import("schema_devices.zig");
const rows = @import("rows.zig");

// ---- private ----

fn roundTrip(comptime T: type, v: T) !void {
    var words: [rows.width(T)]u32 = undefined;
    @memset(&words, 0xAAAA_AAAA);
    rows.put(T, v, &words);
    try testing.expectEqualDeep(v, rows.get(T, &words));
    // Determinism: a buffer that held other words gives the same image.
    var again: [rows.width(T)]u32 = undefined;
    @memset(&again, 0x5555_5555);
    rows.put(T, v, &again);
    try testing.expectEqualSlices(u32, &words, &again);
}

test "widths, counted by hand" {
    // Oracle: the rule of rows.width's doc comment, applied by hand.
    try testing.expectEqual(1, rows.width(bool));
    try testing.expectEqual(1, rows.width(schema.Edge));
    try testing.expectEqual(1, rows.width(core.Name));
    try testing.expectEqual(1, rows.width(schema.Real)); // one id
    try testing.expectEqual(2, rows.width(?schema.Real)); // presence + id
    try testing.expectEqual(3, rows.width(schema.Vout)); // f, a, b
    try testing.expectEqual(2, rows.width(schema.String)); // at, len
    try testing.expectEqual(2, rows.width(schema.List(schema.Expr, 0, 9))); // start, len
    try testing.expectEqual(2, rows.width(schema.Pair(schema.Time, schema.SourceValue)));
    try testing.expectEqual(4, rows.width(schema.NodeOrProbe)); // tag + a probe's 3
    try testing.expectEqual(0, rows.width(structure.Else)); // no key
    // .tran: stop 1, step 1, start 2, maxstep 2, uic 1, sweep 1 + the Sweep
    // union; the union is 1 + its widest member, `monte`: n 2, first 2,
    // runs 3, sigma_scale 3, fail 2 = 12.
    try testing.expectEqual(12, rows.width(@import("schema_runs.zig").Monte));
    try testing.expectEqual(7 + 1 + 1 + 12, rows.width(time.Tran));
    // A resistor: r 1, its open settings 2. A setting of it: key 1, value 1.
    try testing.expectEqual(3, rows.width(devices.Resistor));
    try testing.expectEqual(2, rows.width(rows.Item(devices.Rest)));
}

test "a word image, written by hand" {
    // Oracle: by hand. A probe is its function's number, then its two
    // names; an absent optional is all zeros; a union is its member's
    // index, the member, then zeros up to the widest member.
    const P = schema.Vout;
    var p: [3]u32 = undefined;
    rows.put(P, .{ .f = .v, .a = 7, .b = schema.none }, &p);
    try testing.expectEqualSlices(u32, &.{ 0, 7, 0xFFFF_FFFF }, &p);

    const O = ?schema.Pair(schema.Time, schema.SourceValue);
    var o: [3]u32 = undefined;
    rows.put(O, null, &o);
    try testing.expectEqualSlices(u32, &.{ 0, 0, 0 }, &o);
    rows.put(O, .{ .a = .{ .v = 11 }, .b = .{ .v = 12 } }, &o);
    try testing.expectEqualSlices(u32, &.{ 1, 11, 12 }, &o);

    const E = schema.NodeOrProbe; // a: a probe (3 words), b: a node (1 word)
    var e: [4]u32 = undefined;
    rows.put(E, .{ .b = .{ .n = @fromBackingInt(5) } }, &e);
    try testing.expectEqualSlices(u32, &.{ 1, 5, 0, 0 }, &e);
    rows.put(E, .{ .a = .{ .f = .i, .a = 9, .b = schema.none } }, &e);
    try testing.expectEqualSlices(u32, &.{ 0, 1, 9, 0xFFFF_FFFF }, &e);
}

test "round trip: what is put is what is got" {
    // Oracle: the round trip, over one value of each shape the schema uses.
    try roundTrip(bool, true);
    try roundTrip(schema.Edge, .fall);
    try roundTrip(schema.Vout, .{ .f = .vdb, .a = 3, .b = 4 });
    try roundTrip(schema.Signal, .{ .b = .{ .v = 77 } });
    try roundTrip(schema.Signal, .{ .a = .{ .f = .lstb, .a = 2, .b = schema.none } });
    try roundTrip(structure.Else, .{});
    try roundTrip(time.Tran, .{ .stop = .{ .v = 1 }, .step = .{ .v = 2 }, .start = null, .maxstep = .{ .v = 3 }, .uic = true, .sweep = null });
    try roundTrip(time.Tran, .{
        .stop = .{ .v = 1 },
        .step = .{ .v = 2 },
        .start = .{ .v = 9 },
        .maxstep = null,
        .uic = false,
        .sweep = .{ .data = .{ .name = .{ .n = @fromBackingInt(6) } } },
    });
    try roundTrip(calls.Wave, .{ .pwl = .{ .points = .{ .start = 40, .len = 3 }, .r = null, .td = .{ .v = 8 } } });
    try roundTrip(rows.Range, .{ .list = .{ .start = 4, .len = 2 } });
    try roundTrip(rows.Range, .{ .call = .{ .dec = .{ .start = .{ .v = 1 }, .stop = .{ .v = 2 }, .n = .{ .v = 3 } } } });
    try roundTrip(devices.Vsource, .{
        .dc = .{ .v = 1 },
        .wave = null,
        .ac = null,
        .acphase = null,
        .port = .{ .v = 2 },
        .z0 = .{ .v = 3 },
        .distof1 = .{ .a = .{ .a = .{ .v = 4 }, .b = .{ .v = 5 } } },
        .distof2 = null,
        .hblin_h = null,
        .hblin_s = null,
        .rest = .{ .start = 10, .len = 0 },
    });
}

test "a statement's kind is its directive, or an instance" {
    // Oracle: the round trip over every directive, by name.
    for (std.enums.values(schema.Directive)) |d| {
        try testing.expectEqual(d, rows.Kind.of(d).directive().?);
    }
    try testing.expectEqual(null, rows.Kind.directive(.instance));
    try testing.expectEqual(4, @sizeOf(@import("expr.zig").Val));
}
