//! D2 step 4 tests: owner ranges over a table sorted as spec A2 sorts
//! `Design.text_writes` and `Design.list_writes`.
//! Oracles: ranges read by hand off a table written in the test, and a
//! linear scan (a reference implementation: one pass, one comparison per
//! row) on seeded random tables.

const std = @import("std");
const testing = std.testing;
const rows = @import("rows.zig");
const Range = rows.Range;

/// Shaped like `design.TextWrite` (spec A2 section 2.3): the three owner
/// fields, and a tag standing for the payload.
const ModelId = enum(u32) { none = std.math.maxInt(u32), _ };
const Row = struct { model: ModelId = .none, batch: u32 = 0, instance: u32 = 0, tag: u8 = 0 };

// ---- private ----

fn m(n: u32) ModelId {
    return @fromBackingInt(n);
}

/// The reference: the first row and the count of rows `keep` selects.
fn scan(table: []const Row, model: ModelId, batch: u32, instance: u32) Range {
    var out: Range = .{ .start = @intCast(table.len) };
    for (table, 0..) |row, i| {
        const hit = if (model != .none) row.model == model else row.model == .none and row.batch == batch and row.instance == instance;
        if (!hit) continue;
        if (out.len == 0) out.start = @intCast(i);
        out.len += 1;
    }
    return out;
}

test "a model's rows are one range; a model with none gets an empty one" {
    // Oracle: by hand. Rows 0-1 are model 0's, row 2 is model 2's, rows
    // 3-6 are instances'.
    const table = [_]Row{
        .{ .model = m(0), .tag = 'a' },             .{ .model = m(0), .tag = 'b' },
        .{ .model = m(2), .tag = 'c' },             .{ .batch = 0, .instance = 1, .tag = 'd' },
        .{ .batch = 0, .instance = 3, .tag = 'e' }, .{ .batch = 0, .instance = 3, .tag = 'f' },
        .{ .batch = 1, .instance = 0, .tag = 'g' },
    };
    try testing.expectEqual(@as(u32, 3), rows.modelCount(Row, &table));
    try testing.expectEqual(Range{ .start = 0, .len = 2 }, rows.modelRange(Row, &table, m(0)));
    try testing.expectEqual(Range{ .start = 2, .len = 0 }, rows.modelRange(Row, &table, m(1)));
    try testing.expectEqual(Range{ .start = 2, .len = 1 }, rows.modelRange(Row, &table, m(2)));
    try testing.expectEqual(Range{ .start = 3, .len = 0 }, rows.modelRange(Row, &table, m(7)));

    // The walk, every instance of batch 0 (four) and batch 1 (one) in order.
    var walk = rows.Walk(Row).init(&table);
    try testing.expectEqual(Range{ .start = 3, .len = 0 }, walk.next(0, 0));
    try testing.expectEqual(Range{ .start = 3, .len = 1 }, walk.next(0, 1));
    try testing.expectEqual(Range{ .start = 4, .len = 0 }, walk.next(0, 2));
    try testing.expect(!walk.done());
    try testing.expectEqual(Range{ .start = 4, .len = 2 }, walk.next(0, 3));
    try testing.expectEqual(Range{ .start = 6, .len = 1 }, walk.next(1, 0));
    try testing.expect(walk.done());
}

test "an empty table, a table of model rows only and one of instance rows only" {
    // Oracle: by hand.
    const none = [_]Row{};
    try testing.expectEqual(@as(u32, 0), rows.modelCount(Row, &none));
    try testing.expectEqual(Range{}, rows.modelRange(Row, &none, m(0)));
    var empty = rows.Walk(Row).init(&none);
    try testing.expectEqual(Range{}, empty.next(0, 0));
    try testing.expect(empty.done());

    const models = [_]Row{ .{ .model = m(1) }, .{ .model = m(1) }, .{ .model = m(4) } };
    try testing.expectEqual(@as(u32, 3), rows.modelCount(Row, &models));
    try testing.expectEqual(Range{ .start = 0, .len = 0 }, rows.modelRange(Row, &models, m(0)));
    try testing.expectEqual(Range{ .start = 0, .len = 2 }, rows.modelRange(Row, &models, m(1)));
    try testing.expectEqual(Range{ .start = 2, .len = 1 }, rows.modelRange(Row, &models, m(4)));
    var past = rows.Walk(Row).init(&models);
    try testing.expectEqual(Range{ .start = 3, .len = 0 }, past.next(0, 0));
    try testing.expect(past.done());

    const instances = [_]Row{ .{ .batch = 2, .instance = 0 }, .{ .batch = 2, .instance = 5 } };
    try testing.expectEqual(@as(u32, 0), rows.modelCount(Row, &instances));
    try testing.expectEqual(Range{}, rows.modelRange(Row, &instances, m(3)));
}

test "modelRange and the walk agree with a linear scan on random sorted tables" {
    // Oracle: `scan`, the reference. 200 seeded tables: up to 6 models with
    // 0 to 3 rows each, 3 batches of up to 5 instances with 0 to 3 rows.
    var prng = std.Random.DefaultPrng.init(0xd2_0004);
    const random = prng.random();
    var buf: [6 * 3 + 3 * 5 * 3]Row = undefined;
    for (0..200) |_| {
        var n: usize = 0;
        for (0..6) |model| {
            for (0..random.uintLessThan(u8, 4)) |_| {
                buf[n] = .{ .model = m(@intCast(model)) };
                n += 1;
            }
        }
        var counts: [3]u32 = undefined;
        for (&counts, 0..) |*count, batch| {
            count.* = random.uintLessThan(u32, 6);
            for (0..count.*) |instance| {
                for (0..random.uintLessThan(u8, 4)) |_| {
                    buf[n] = .{ .batch = @intCast(batch), .instance = @intCast(instance) };
                    n += 1;
                }
            }
        }
        const table = buf[0..n];
        for (0..7) |model| {
            const want = scan(table, m(@intCast(model)), 0, 0);
            const got = rows.modelRange(Row, table, m(@intCast(model)));
            try testing.expectEqual(want.len, got.len);
            if (want.len != 0) try testing.expectEqual(want.start, got.start);
        }
        var walk = rows.Walk(Row).init(table);
        for (counts, 0..) |count, batch| {
            for (0..count) |instance| {
                const want = scan(table, .none, @intCast(batch), @intCast(instance));
                const got = walk.next(@intCast(batch), @intCast(instance));
                try testing.expectEqual(want.len, got.len);
                if (want.len != 0) try testing.expectEqual(want.start, got.start);
            }
        }
        try testing.expect(walk.done());
    }
}
