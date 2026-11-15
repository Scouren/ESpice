//! Step 3 tests: the provenance table.
//! Oracle: an expected table written by hand for a hand-written sequence
//! of records. No expected value comes from the code under test.

const std = @import("std");
const testing = std.testing;
const params = @import("params.zig");
const provenance = @import("provenance.zig");
const Source = provenance.Source;
const ParamId = params.ParamId;

// ---- private ----

fn id(n: u16) ParamId {
    return @fromBackingInt(n);
}

test "a fresh provenance holds every parameter at its default" {
    // Oracle: five rows, all `default` with `no_write`, by definition.
    var source: [5]Source = undefined;
    var write: [5]u32 = undefined;
    const p = provenance.Provenance.init(&source, &write);
    for (0..5) |k| {
        try testing.expectEqual(Source.default, p.sourceOf(id(@intCast(k))));
        try testing.expectEqual(provenance.no_write, p.writeOf(id(@intCast(k))));
    }
    try testing.expectEqual(@as(usize, 5), p.count(.default));
    try testing.expectEqual(@as(usize, 0), p.count(.model));
}

test "the last record of a parameter wins, and the others keep theirs" {
    // Oracle: this table, written by hand for the five records below.
    //   parameter 0: host, entry 2
    //   parameter 1: instance, entry 4   (the model card's entry 0 is overwritten)
    //   parameter 2: default
    //   parameter 3: model, entry 1
    //   parameter 4: prepare, entry 0
    var source: [5]Source = undefined;
    var write: [5]u32 = undefined;
    const p = provenance.Provenance.init(&source, &write);
    p.record(id(1), .model, 0);
    p.record(id(3), .model, 1);
    p.record(id(1), .instance, 4);
    p.record(id(0), .host, 2);
    p.record(id(4), .prepare, 0);
    const want_source = [_]Source{ .host, .instance, .default, .model, .prepare };
    const want_write = [_]u32{ 2, 4, provenance.no_write, 1, 0 };
    for (want_source, want_write, 0..) |s, w, k| {
        try testing.expectEqual(s, p.sourceOf(id(@intCast(k))));
        try testing.expectEqual(w, p.writeOf(id(@intCast(k))));
    }
    try testing.expectEqual(@as(usize, 1), p.count(.default));
    try testing.expectEqual(@as(usize, 1), p.count(.model));
    try testing.expectEqual(@as(usize, 1), p.count(.instance));
    try testing.expectEqual(@as(usize, 1), p.count(.host));
    try testing.expectEqual(@as(usize, 1), p.count(.prepare));
    // The caller's columns are the storage.
    try testing.expectEqual(Source.host, source[0]);
    try testing.expectEqual(@as(u32, 4), write[1]);
}

test "reset returns every parameter to its default, for the next instance" {
    // Oracle: the definition of `reset`.
    var source: [3]Source = undefined;
    var write: [3]u32 = undefined;
    const p = provenance.Provenance.init(&source, &write);
    p.record(id(0), .model, 7);
    p.record(id(2), .instance, 9);
    try testing.expectEqual(@as(usize, 1), p.count(.default));
    p.reset();
    try testing.expectEqual(@as(usize, 3), p.count(.default));
    try testing.expectEqual(provenance.no_write, p.writeOf(id(0)));
    try testing.expectEqual(provenance.no_write, p.writeOf(id(2)));
}

test "a provenance over no parameters is legal" {
    // Oracle: zero rows, zero counts.
    const p = provenance.Provenance.init(&.{}, &.{});
    try testing.expectEqual(@as(usize, 0), p.count(.default));
    try testing.expectEqual(@as(usize, 0), p.source.len);
}
