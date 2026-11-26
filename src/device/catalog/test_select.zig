//! D3 step 2 tests: the legacy selection columns and the lookups over them,
//! on the fake models with rows written here.
//! Oracles: the rows of this file, read by hand; the messages of the
//! spec's rule table, typed by hand.

const std = @import("std");
const testing = std.testing;
const fakes = @import("fakes.zig");
const params = @import("params.zig");
const descriptor = @import("descriptor.zig");
const S = descriptor.Select;

/// The five fake models with legacy facts: a direct letter, two LEVEL
/// tables, module names, a card `m` target and a type that drops the model.
const rows = [_]S{
    .{ .model = "resistor", .primitive = "resistor", .family = "resistor", .letter = 'r' },
    .{ .model = "bjt", .family = "gummel_poon", .polarity = .bjt, .polarity_key = "type", .level_letter = 'q', .levels = &.{ 1, 2 }, .type_drops_model = true },
    .{ .model = "hicum", .family = "hicuml2", .polarity = .bjt, .polarity_key = "type", .pins_required = 3, .level_letter = 'q', .levels = &.{8}, .modules = &.{ "hicuml2va", "hicum" } },
    .{ .model = "odd", .polarity = .np, .polarity_key = "mode", .letter = 'd', .level_letter = 'd', .levels = &.{ 1, 1040 }, .card_m = "half" },
    .{ .model = "sparam", .pins_required = 1, .host_keys = &.{ "n", "tstonefile" }, .prepare = fakes.prepareSparam, .modules = &.{"sparam_va"} },
};

const Cat = descriptor.Catalog(fakes.models, &rows, fakes.getter);

test "byLetter: a direct letter builds its model; a letter with a LEVEL table only builds none" {
    // Oracle: the rows above. `q` has two LEVEL rows and no direct one.
    try testing.expectEqual(@as(?Cat.Device, .resistor), Cat.byLetter('r'));
    try testing.expectEqual(@as(?Cat.Device, .odd), Cat.byLetter('d'));
    try testing.expectEqual(@as(?Cat.Device, null), Cat.byLetter('q'));
    try testing.expectEqual(@as(?Cat.Device, null), Cat.byLetter('R'));
    try testing.expectEqual(@as(?Cat.Device, null), Cat.byLetter(0));
    try testing.expectEqual(@as(?Cat.Device, null), Cat.byLetter(255));
}

test "byLevel: a letter and a LEVEL to the one row that holds the pair" {
    // Oracle: the rows above.
    try testing.expectEqual(@as(?Cat.Device, .bjt), Cat.byLevel('q', 1));
    try testing.expectEqual(@as(?Cat.Device, .bjt), Cat.byLevel('q', 2));
    try testing.expectEqual(@as(?Cat.Device, .hicum), Cat.byLevel('q', 8));
    try testing.expectEqual(@as(?Cat.Device, .odd), Cat.byLevel('d', 1));
    try testing.expectEqual(@as(?Cat.Device, .odd), Cat.byLevel('d', 1040));
    try testing.expectEqual(@as(?Cat.Device, null), Cat.byLevel('q', 3));
    try testing.expectEqual(@as(?Cat.Device, null), Cat.byLevel('d', 8));
    try testing.expectEqual(@as(?Cat.Device, null), Cat.byLevel('m', 1));
    try testing.expectEqual(@as(?Cat.Device, null), Cat.byLevel('q', 0));
    try testing.expectEqual(@as(?Cat.Device, null), Cat.byLevel(0, 65535));
}

test "byModule, byFamily and byPrimitive: a name to its model, exactly" {
    // Oracle: the rows above. Names are exact bytes: no case folding here.
    try testing.expectEqual(@as(?Cat.Device, .hicum), Cat.byModule("hicuml2va"));
    try testing.expectEqual(@as(?Cat.Device, .hicum), Cat.byModule("hicum"));
    try testing.expectEqual(@as(?Cat.Device, .sparam), Cat.byModule("sparam_va"));
    try testing.expectEqual(@as(?Cat.Device, null), Cat.byModule("HICUM"));
    try testing.expectEqual(@as(?Cat.Device, null), Cat.byModule(""));
    try testing.expectEqual(@as(?Cat.Device, null), Cat.byModule("gummel_poon"));
    try testing.expectEqual(@as(?Cat.Device, .bjt), Cat.byFamily("gummel_poon"));
    try testing.expectEqual(@as(?Cat.Device, null), Cat.byFamily("hicum"));
    try testing.expectEqual(@as(?Cat.Device, .resistor), Cat.byPrimitive("resistor"));
    try testing.expectEqual(@as(?Cat.Device, null), Cat.byPrimitive(""));
}

test "a descriptor carries its row's legacy facts, and card_m as an ordinal" {
    // Oracle: the rows above; odd's `half` is its field 7 (abZ5f_cd 0,
    // Z5ain 1, pubZ 2, VTH0 3, level 4, mode 5, on 6, half 7).
    const o = Cat.get(.odd);
    try testing.expectEqual(@as(u8, 'd'), o.letter);
    try testing.expectEqual(@as(u8, 'd'), o.level_letter);
    try testing.expectEqualSlices(u16, &.{ 1, 1040 }, o.levels);
    try testing.expectEqual(@as(params.ParamId, @fromBackingInt(7)), o.card_m);
    try testing.expect(!o.type_drops_model);
    const b = Cat.get(.bjt);
    try testing.expectEqual(@as(u8, 0), b.letter);
    try testing.expectEqual(params.ParamId.none, b.card_m);
    try testing.expect(b.type_drops_model);
    try testing.expectEqual(@as(usize, 2), Cat.get(.hicum).modules.len);
    try testing.expectEqual(@as(usize, 0), Cat.get(.resistor).levels.len);
}

test "selectError names a legacy fact that two rows share or that names nothing" {
    // Oracle: the messages in the spec's rule table, typed by hand.
    const models = struct {
        pub const resistor = fakes.resistor;
        pub const bjt = fakes.bjt;
    };
    const cases = [_]struct { rows: []const S, message: []const u8 }{
        .{ .rows = &.{ .{ .model = "resistor", .levels = &.{1} }, .{ .model = "bjt" } }, .message = "select: model 'resistor' needs a level_letter and levels together" },
        .{ .rows = &.{ .{ .model = "resistor", .level_letter = 'm' }, .{ .model = "bjt" } }, .message = "select: model 'resistor' needs a level_letter and levels together" },
        .{ .rows = &.{ .{ .model = "resistor", .card_m = "mj" }, .{ .model = "bjt" } }, .message = "select: model 'resistor' has no parameter 'mj'" },
        .{ .rows = &.{ .{ .model = "resistor", .letter = 'r' }, .{ .model = "bjt", .letter = 'r' } }, .message = "select: letter 'r' selects two models" },
        .{ .rows = &.{ .{ .model = "resistor", .modules = &.{ "a", "b" } }, .{ .model = "bjt", .modules = &.{"b"} } }, .message = "select: module 'b' selects two models" },
        .{ .rows = &.{ .{ .model = "resistor", .level_letter = 'q', .levels = &.{ 1, 4 } }, .{ .model = "bjt", .level_letter = 'q', .levels = &.{ 9, 4 } } }, .message = "select: letter 'q' LEVEL 4 selects two models" },
    };
    inline for (cases) |c| try testing.expectEqualStrings(c.message, comptime descriptor.selectError(models, c.rows).?);
    // The same level under two letters is two pairs; a card_m the model has.
    const good = [_]S{ .{ .model = "resistor", .level_letter = 'm', .levels = &.{1}, .card_m = "tc1" }, .{ .model = "bjt", .level_letter = 'q', .levels = &.{1} } };
    try testing.expectEqual(@as(?[]const u8, null), comptime descriptor.selectError(models, &good));
}
