//! D2 step 1 tests: an array parameter's own key and its length.
//! Oracles: ordinals and lengths counted by hand from the fake models'
//! field order (listed in each test). No expected value comes from the code
//! under test.

const std = @import("std");
const testing = std.testing;
const fakes = @import("fakes.zig");
const fakes2 = @import("fakes2.zig");
const params = @import("params.zig");
const descriptor = @import("descriptor.zig");
const ParamId = params.ParamId;

const Cat2 = descriptor.Catalog(fakes2.models, &fakes2.rows, fakes2.getter);

// ---- private ----

fn id(n: u16) ?ParamId {
    return @as(ParamId, @fromBackingInt(n));
}

test "an array parameter's name is a key: its first element's ordinal" {
    // Oracle: fakes2.cpl's scalar fields counted from 0: gain 0, r[0] 1,
    // r[1] 2, r[2] 3, r[3] 4, n[0] 5, n[1] 6, k[0] 7, tail 8, sum 9,
    // temperature__ 10, then the Instance's mfactor 11.
    const t = params.tableOf(fakes2.cpl.Model, fakes2.cpl.Instance);
    try testing.expectEqual(id(1), t.find("r"));
    try testing.expectEqual(id(5), t.find("n"));
    try testing.expectEqual(id(7), t.find("k"));
    // Each element keeps its own two keys.
    try testing.expectEqual(id(1), t.find("r[0]"));
    try testing.expectEqual(id(3), t.find("r[2]"));
    try testing.expectEqual(id(4), t.find("rz5b3z5d"));
    try testing.expectEqual(id(6), t.find("n[1]"));
    // A scalar is no array, and an index alone is no key.
    try testing.expectEqual(id(0), t.find("gain"));
    try testing.expectEqual(@as(?ParamId, null), t.find("r[4]"));
    try testing.expectEqual(@as(?ParamId, null), t.find("r["));
    try testing.expectEqual(@as(?ParamId, null), t.find("[0]"));
}

test "span is the array's length on its first element and 1 everywhere else" {
    // Oracle: by hand: r has 4 elements, n has 2, k has 1.
    const t = params.tableOf(fakes2.cpl.Model, fakes2.cpl.Instance);
    const want = [_]u16{ 1, 4, 1, 1, 1, 2, 1, 1, 1, 1, 1, 1 };
    try testing.expectEqual(want.len, t.params.len);
    for (want, t.params) |w, p| {
        errdefer std.debug.print("row {s}\n", .{p.field});
        try testing.expectEqual(w, p.span);
    }
}

test "dense marks an array of f64 fields at consecutive offsets, and nothing else" {
    // Oracle: by hand: r (f64 x 4) and k (f64 x 1) are dense; n is i32; a
    // scalar and a later element are no array start.
    const t = params.tableOf(fakes2.cpl.Model, fakes2.cpl.Instance);
    const want = [_]bool{ false, true, false, false, false, false, false, true, false, false, false, false };
    for (want, t.params) |w, p| {
        errdefer std.debug.print("row {s}\n", .{p.field});
        try testing.expectEqual(w, p.flags.dense);
    }
    // The four elements really are 8 bytes apart, by address arithmetic.
    const m: fakes2.cpl.Model = .{};
    try testing.expectEqual(@intFromPtr(&m.rZ5b0Z5d) + 24, @intFromPtr(&m.rZ5b3Z5d));
}

test "the arrays of the first fake catalog get their keys too, and no ordinal moves" {
    // Oracle: fakes.sparam by hand: d[0] 0 (an array of one), den[0] 1,
    // den[1] 2, gain 3, scale 4.
    const t = params.tableOf(fakes.sparam.Model, fakes.sparam.Instance);
    try testing.expectEqual(id(0), t.find("d"));
    try testing.expectEqual(id(1), t.find("den"));
    try testing.expectEqual(@as(u16, 1), t.at(id(0).?).span);
    try testing.expectEqual(@as(u16, 2), t.at(id(1).?).span);
    try testing.expectEqual(id(2), t.find("den[1]"));
    try testing.expectEqual(id(3), t.find("gain"));
    // A model with no array has no span above 1.
    for (params.tableOf(fakes.resistor.Model, fakes.resistor.Instance).params) |p| try testing.expectEqual(@as(u16, 1), p.span);
}

test "spanOf: how many values a list write to an ordinal may carry" {
    // Oracle: by hand. cpl has 12 rows; its host keys are data 12, wave 13.
    const d = Cat2.get(.cpl);
    try testing.expectEqual(@as(?u16, 4), d.spanOf(d.resolve("r").?));
    try testing.expectEqual(@as(?u16, 2), d.spanOf(d.resolve("n").?));
    try testing.expectEqual(@as(?u16, 1), d.spanOf(d.resolve("k").?));
    try testing.expectEqual(@as(?u16, 1), d.spanOf(d.resolve("gain").?));
    try testing.expectEqual(@as(?u16, 1), d.spanOf(d.resolve("r[1]").?));
    try testing.expectEqual(id(13), d.resolve("wave"));
    try testing.expectEqual(@as(?u16, null), d.spanOf(d.resolve("wave").?));
    try testing.expectEqual(@as(?u16, null), d.spanOf(d.resolve("data").?));
}
