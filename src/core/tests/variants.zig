//! Tests of the `Variants` builder. Oracle throughout: a round trip. Rows
//! go in through `Builder.add` and are read back through `Variants`'
//! own accessors (deck.zig), which the builder does not share code with.

const std = @import("std");
const testing = std.testing;
const variants = @import("../variants.zig");
const Variants = @import("../deck.zig").Variants;

test "rows added come back through the table's accessors" {
    const gpa = testing.allocator;
    var b: variants.Builder = .{};
    defer b.deinit(gpa);
    try testing.expectEqual(@as(u32, 0), b.view().count());
    try testing.expectEqual(@as(u32, 0), try b.add(gpa, .{ .label = "p=1", .kind = .step, .axis = 1, .refs = &.{ 4, 9 }, .values = &.{ 1.5, 2.5 } }));
    try testing.expectEqual(@as(u32, 1), try b.add(gpa, .{ .label = "monte=2", .kind = .monte, .temp_c = 85, .axis = 2 }));
    try testing.expectEqual(@as(u32, 2), try b.add(gpa, .{ .label = "alter=1", .kind = .alter, .refs = &.{7}, .values = &.{-3} }));
    const v = b.view();
    try testing.expectEqual(@as(u32, 3), v.count());
    const r0, const x0 = v.writes(0);
    try testing.expectEqualSlices(u32, &.{ 4, 9 }, r0);
    try testing.expectEqualSlices(f64, &.{ 1.5, 2.5 }, x0);
    const r1, const x1 = v.writes(1);
    try testing.expectEqual(@as(usize, 0), r1.len);
    try testing.expectEqual(@as(usize, 0), x1.len);
    const r2, const x2 = v.writes(2);
    try testing.expectEqualSlices(u32, &.{7}, r2);
    try testing.expectEqualSlices(f64, &.{-3}, x2);
    try testing.expectEqualStrings("p=1", v.labelAt(0));
    try testing.expectEqualStrings("monte=2", v.labelAt(1));
    try testing.expectEqualStrings("alter=1", v.labelAt(2));
    try testing.expectEqual(@as(?f64, null), v.tempAt(0));
    try testing.expectEqual(@as(?f64, 85), v.tempAt(1));
    try testing.expectEqual(@as(f64, 1), v.axisAt(0));
    try testing.expectEqual(@as(f64, 2), v.axisAt(1));
    try testing.expectEqual(@as(f64, 0), v.axisAt(2));
    try testing.expectEqual(Variants.Kind.step, v.kindAt(0));
    try testing.expectEqual(Variants.Kind.monte, v.kindAt(1));
    try testing.expectEqual(Variants.Kind.alter, v.kindAt(2));
}

test "a failed add leaves the table as it was" {
    // Oracle: the contract of `add`: on OutOfMemory nothing changed. Fail
    // every allocation in turn; after each failure the table still reads
    // as the one row added before, and a later add still works.
    const first: variants.Row = .{ .label = "a", .kind = .data, .axis = 3, .refs = &.{1}, .values = &.{10} };
    const second: variants.Row = .{ .label = "b", .kind = .step, .refs = &.{ 2, 3, 4, 5, 6, 7, 8, 9 }, .values = &.{ 1, 2, 3, 4, 5, 6, 7, 8 } };
    var fail_at: usize = 0;
    while (fail_at < 64) : (fail_at += 1) {
        var failing = testing.FailingAllocator.init(testing.allocator, .{});
        const gpa = failing.allocator();
        var b: variants.Builder = .{};
        defer b.deinit(gpa);
        _ = try b.add(gpa, first);
        failing.fail_index = failing.alloc_index + fail_at;
        if (b.add(gpa, second)) |index| {
            // No allocation was left to fail: the sweep is complete.
            try testing.expectEqual(@as(u32, 1), index);
            try testing.expectEqual(@as(u32, 2), b.view().count());
            break;
        } else |err| {
            try testing.expectEqual(error.OutOfMemory, err);
            const v = b.view();
            try testing.expectEqual(@as(u32, 1), v.count());
            const r, const x = v.writes(0);
            try testing.expectEqualSlices(u32, &.{1}, r);
            try testing.expectEqualSlices(f64, &.{10}, x);
            try testing.expectEqualStrings("a", v.labelAt(0));
        }
    } else return error.SweepDidNotFinish;
}

test "an empty builder is an empty table" {
    // Oracle: deck.zig: an empty `Variants` has no rows and no `starts`.
    var b: variants.Builder = .{};
    defer b.deinit(testing.allocator);
    const v = b.view();
    try testing.expectEqual(@as(u32, 0), v.count());
    try testing.expectEqual(@as(usize, 0), v.starts.len);
    try testing.expectEqual(@as(usize, 0), v.labels.len);
}
