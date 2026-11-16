//! D2 step 3 tests: list writes through the binder, and the list writer.
//! Oracles: the typed `Model` read back (a different mechanism than the
//! offsets the writer copies through); `writeListScalar`, one `write` per
//! element, for the dense copy; fakes2.cpl's `derive` and `prepareCpl`
//! applied by hand; provenance tables written by hand. cpl's ordinals:
//! gain 0, r[0] 1, r[1] 2, r[2] 3, r[3] 4, n[0] 5, n[1] 6, k[0] 7, tail 8,
//! sum 9, temperature__ 10, mfactor 11; host keys data 12, wave 13. Given
//! bits: r[1] 0, tail 1.

const std = @import("std");
const testing = std.testing;
const fakes = @import("fakes.zig");
const fakes2 = @import("fakes2.zig");
const params = @import("params.zig");
const descriptor = @import("descriptor.zig");
const provenance = @import("provenance.zig");
const binder = @import("binder.zig");
const ParamId = params.ParamId;
const List = descriptor.List;
const M = fakes2.cpl.Model;
const I = fakes2.cpl.Instance;

const Cat2 = descriptor.Catalog(fakes2.models, &fakes2.rows, fakes2.getter);
const B = binder.Binder(fakes.Vt);

// ---- private ----

fn id(n: u16) ParamId {
    return @fromBackingInt(n);
}

fn vt() *const fakes.Vt {
    return @ptrCast(@alignCast(Cat2.get(.cpl).vtable()));
}

test "writeList: the dense copy equals one write per element, bit for bit" {
    // Oracle: writeListScalar. Every length the array takes, seeded random
    // finite values; then each of NaN, +inf, -inf at every index: both
    // forms refuse with the same error.
    const t = params.tableOf(M, I);
    try testing.expect(t.at(id(1)).flags.dense);
    var prng = std.Random.DefaultPrng.init(0xd2_0003);
    const random = prng.random();
    var values: [4]f64 = undefined;
    for (0..values.len + 1) |len| {
        for (values[0..len]) |*v| v.* = (random.float(f64) - 0.5) * 1.0e12;
        var fast: M = .{};
        var slow: M = .{};
        try params.writeList(std.mem.asBytes(&fast), t, id(1), values[0..len]);
        try params.writeListScalar(std.mem.asBytes(&slow), t, id(1), values[0..len]);
        try testing.expectEqualSlices(u8, std.mem.asBytes(&slow), std.mem.asBytes(&fast));
        for (0..len) |at| {
            for ([_]f64{ std.math.nan(f64), std.math.inf(f64), -std.math.inf(f64) }) |bad| {
                const keep = values[at];
                values[at] = bad;
                try testing.expectError(error.NonFiniteParameter, params.writeList(std.mem.asBytes(&fast), t, id(1), values[0..len]));
                try testing.expectError(error.NonFiniteParameter, params.writeListScalar(std.mem.asBytes(&slow), t, id(1), values[0..len]));
                values[at] = keep;
            }
        }
    }
}

test "writeList on an array that is not dense rounds each element as a scalar write does" {
    // Oracle: ngspice's rule floor(0.5 + x) by hand: 3.5 -> 4, -1.4 -> -1.
    const t = params.tableOf(M, I);
    try testing.expect(!t.at(id(5)).flags.dense);
    var m: M = .{};
    try params.writeList(std.mem.asBytes(&m), t, id(5), &.{ 3.5, -1.4 });
    try testing.expectEqual(@as(i32, 4), m.nZ5b0Z5d);
    try testing.expectEqual(@as(i32, -1), m.nZ5b1Z5d);
    try testing.expectError(error.ParameterOutOfRange, params.writeList(std.mem.asBytes(&m), t, id(5), &.{ 1, 3.0e9 }));
}

test "a list write lands on the array's leading elements, marks them given and is recorded" {
    // Oracle: the typed Model; derive by hand: sum = 10 + 20 + 30 + 0.
    var model: [@sizeOf(M)]u8 align(16) = undefined;
    var instance: [@sizeOf(I)]u8 align(16) = undefined;
    var source: [12]provenance.Source = undefined;
    var write: [12]u32 = undefined;
    const prov = provenance.Provenance.init(&source, &write);
    var fail: binder.Fail = .{};
    const card: binder.Card = .{
        .param = &.{id(0)},
        .value = &.{2},
        .lists = &.{ .{ .param = id(7), .values = &.{0.25} }, .{ .param = id(1), .values = &.{ 10, 20, 30 } } },
        .pins = 2,
    };
    try B.bindInstance(Cat2.get(.cpl), vt(), null, card, testing.allocator, &model, &instance, prov, &fail);
    const m: *const M = @ptrCast(&model);
    try testing.expectEqual(@as(f64, 2), m.gain);
    try testing.expectEqual(@as(f64, 10), m.rZ5b0Z5d);
    try testing.expectEqual(@as(f64, 20), m.rZ5b1Z5d);
    try testing.expectEqual(@as(f64, 30), m.rZ5b2Z5d);
    try testing.expectEqual(@as(f64, 0), m.rZ5b3Z5d);
    try testing.expectEqual(@as(f64, 0.25), m.kZ5b0Z5d);
    try testing.expectEqual(@as(f64, 60), m.sum);
    try testing.expect(m.given__.isSet(0));
    try testing.expect(!m.given__.isSet(1));
    const none = provenance.no_write;
    const want_source = [_]provenance.Source{ .instance, .list, .list, .list, .default, .default, .default, .list, .default, .default, .default, .default };
    const want_write = [_]u32{ 0, 1, 1, 1, none, none, none, 0, none, none, none, none };
    for (want_source, want_write, 0..) |s, w, k| {
        errdefer std.debug.print("parameter {d}\n", .{k});
        try testing.expectEqual(s, prov.sourceOf(id(@intCast(k))));
        try testing.expectEqual(w, prov.writeOf(id(@intCast(k))));
    }
}

test "a list longer than its array is out of range; a scalar takes a list of one" {
    // Oracle: by hand: r holds 4, gain is a scalar (an array of one).
    var model: [@sizeOf(M)]u8 align(16) = undefined;
    var instance: [@sizeOf(I)]u8 align(16) = undefined;
    var fail: binder.Fail = .{};
    const d = Cat2.get(.cpl);
    const m: *const M = @ptrCast(&model);
    try B.bindInstance(d, vt(), null, .{ .lists = &.{.{ .param = id(0), .values = &.{7} }}, .pins = 2 }, testing.allocator, &model, &instance, null, &fail);
    try testing.expectEqual(@as(f64, 7), m.gain);
    try B.bindInstance(d, vt(), null, .{ .lists = &.{.{ .param = id(1), .values = &.{ 1, 2, 3, 4 } }}, .pins = 2 }, testing.allocator, &model, &instance, null, &fail);
    try testing.expectEqual(@as(f64, 10), m.sum);
    const long = [_]List{ .{ .param = id(7), .values = &.{} }, .{ .param = id(1), .values = &.{ 1, 2, 3, 4, 5 } } };
    try testing.expectError(error.Refused, B.bindInstance(d, vt(), null, .{ .lists = &long, .pins = 2 }, testing.allocator, &model, &instance, null, &fail));
    try testing.expectEqual(binder.Fail{ .code = .out_of_range, .index = 1 }, fail);
    try testing.expectError(error.Refused, B.bindInstance(d, vt(), null, .{ .lists = &.{.{ .param = id(0), .values = &.{ 1, 2 } }}, .pins = 2 }, testing.allocator, &model, &instance, null, &fail));
    try testing.expectEqual(binder.Fail{ .code = .out_of_range, .index = 0 }, fail);
    // An element past the first holds a list of one, never its neighbours.
    try testing.expectError(error.Refused, B.bindInstance(d, vt(), null, .{ .lists = &.{.{ .param = id(3), .values = &.{ 1, 2 } }}, .pins = 2 }, testing.allocator, &model, &instance, null, &fail));
    try testing.expectEqual(binder.Fail{ .code = .out_of_range, .index = 0 }, fail);
}

test "the model row's lists reach every instance on it, and an instance's own list wins" {
    // Oracle: by hand. Both instances carry the model row's r = 1 2 3 4;
    // the second also writes r = 9, a list of one.
    var model: [@sizeOf(M)]u8 align(16) = undefined;
    var instance: [@sizeOf(I)]u8 align(16) = undefined;
    var fail: binder.Fail = .{};
    const d = Cat2.get(.cpl);
    const m: *const M = @ptrCast(&model);
    const of_model = [_]List{.{ .param = id(1), .values = &.{ 1, 2, 3, 4 } }};
    try B.bindInstance(d, vt(), null, .{ .model_lists = &of_model, .pins = 2 }, testing.allocator, &model, &instance, null, &fail);
    try testing.expectEqual(@as(f64, 10), m.sum);
    try B.bindInstance(d, vt(), null, .{ .model_lists = &of_model, .lists = &.{.{ .param = id(1), .values = &.{9} }}, .pins = 2 }, testing.allocator, &model, &instance, null, &fail);
    try testing.expectEqual(@as(f64, 9), m.rZ5b0Z5d);
    try testing.expectEqual(@as(f64, 2), m.rZ5b1Z5d);
    try testing.expectEqual(@as(f64, 18), m.sum);
}

test "a host setting's lists and files go to the prepare step, the model row's first" {
    // Oracle: fakes2.prepareCpl by hand. gain = the sum of every `wave`
    // value in order: 0 + 1 + 1 + 2 from the model row, 2 + 4 from the
    // card = 10. tail = the last file's number: the card's 8 after the
    // model row's 3.5. An array list beside them is the binder's own.
    var model: [@sizeOf(M)]u8 align(16) = undefined;
    var instance: [@sizeOf(I)]u8 align(16) = undefined;
    var fail: binder.Fail = .{};
    const d = Cat2.get(.cpl);
    const m: *const M = @ptrCast(&model);
    const card: binder.Card = .{
        .model_lists = &.{.{ .param = id(13), .values = &.{ 0, 1, 1, 2 } }},
        .lists = &.{ .{ .param = id(1), .values = &.{ 5, 5 } }, .{ .param = id(13), .values = &.{ 2, 4 } } },
        .model_files = &.{.{ .param = id(12), .path = "m.dat", .bytes = "3.5" }},
        .files = &.{.{ .param = id(12), .path = "i.dat", .bytes = "8" }},
        .pins = 2,
    };
    try B.bindInstance(d, vt(), null, card, testing.allocator, &model, &instance, null, &fail);
    try testing.expectEqual(@as(f64, 10), m.gain);
    try testing.expectEqual(@as(f64, 8), m.tail);
    try testing.expectEqual(@as(f64, 10), m.sum);
    // The model row's file alone.
    try B.bindInstance(d, vt(), null, .{ .model_files = card.model_files, .pins = 2 }, testing.allocator, &model, &instance, null, &fail);
    try testing.expectEqual(@as(f64, 3.5), m.tail);
    try testing.expectEqual(@as(f64, 1), m.gain);
    // A wave of odd length is the step's to refuse.
    try testing.expectError(error.Refused, B.bindInstance(d, vt(), null, .{ .lists = &.{.{ .param = id(13), .values = &.{ 1, 2, 3 } }}, .pins = 2 }, testing.allocator, &model, &instance, null, &fail));
    try testing.expectEqual(binder.Fail{ .code = .prepare_refused, .index = 0 }, fail);
}

test "a list that names nothing, a reserved field or a bad value is refused with its index" {
    // Oracle: by hand. The index counts the model row's lists first.
    var model: [@sizeOf(M)]u8 align(16) = undefined;
    var instance: [@sizeOf(I)]u8 align(16) = undefined;
    var fail: binder.Fail = .{};
    const d = Cat2.get(.cpl);
    const of_model = [_]List{.{ .param = id(1), .values = &.{1} }};
    const cases = [_]struct { list: List, code: binder.Code }{
        .{ .list = .{ .param = .none, .values = &.{1} }, .code = .unknown_parameter },
        .{ .list = .{ .param = id(14), .values = &.{1} }, .code = .unknown_parameter },
        .{ .list = .{ .param = id(10), .values = &.{300} }, .code = .reserved_parameter },
        .{ .list = .{ .param = id(1), .values = &.{ 1, std.math.nan(f64) } }, .code = .non_finite },
        .{ .list = .{ .param = id(5), .values = &.{ 1, 3.0e9 } }, .code = .out_of_range },
    };
    for (cases) |c| {
        fail = .{};
        try testing.expectError(error.Refused, B.bindInstance(d, vt(), null, .{ .model_lists = &of_model, .lists = &.{c.list}, .pins = 2 }, testing.allocator, &model, &instance, null, &fail));
        try testing.expectEqual(binder.Fail{ .code = c.code, .index = 1 }, fail);
    }
}

test "bindInstance with lists and files frees its scratch when the allocator fails at any point" {
    // Oracle: std.testing.checkAllAllocationFailures; no leak, no other error.
    const Case = struct {
        fn run(gpa: std.mem.Allocator) !void {
            var model: [@sizeOf(M)]u8 align(16) = undefined;
            var instance: [@sizeOf(I)]u8 align(16) = undefined;
            var fail: binder.Fail = .{};
            const card: binder.Card = .{
                .model_lists = &.{.{ .param = id(13), .values = &.{ 0, 1 } }},
                .lists = &.{.{ .param = id(13), .values = &.{ 2, 4 } }},
                .model_files = &.{.{ .param = id(12), .path = "m.dat", .bytes = "3.5" }},
                .pins = 2,
            };
            try B.bindInstance(Cat2.get(.cpl), vt(), null, card, gpa, &model, &instance, null, &fail);
        }
    };
    try testing.checkAllAllocationFailures(testing.allocator, Case.run, .{});
}
