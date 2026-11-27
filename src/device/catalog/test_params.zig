//! Step 2 tests: a card key to its parameter ordinal, at run time and at
//! comptime, on built-in tables, on a hand-built table (a runtime-loaded
//! module's) and through the catalog's selection names.
//! Oracles: ordinals counted by hand from the fake models' field order, a
//! round trip between `byField` and `at`, and hand-written name lists. No
//! expected value comes from the code under test.

const std = @import("std");
const testing = std.testing;
const core = @import("core");
const fakes = @import("fakes.zig");
const params = @import("params.zig");
const descriptor = @import("descriptor.zig");
const ParamId = params.ParamId;

const Cat = descriptor.Catalog(fakes.models, &fakes.rows, fakes.getter);

// ---- private ----

fn id(n: u16) ?ParamId {
    return @as(ParamId, @fromBackingInt(n));
}

test "find: each resistor key has the ordinal of its field" {
    // Oracle: fakes.resistor's scalar fields counted from 0: r 0, tnom 1,
    // temp 2, dtemp 3, tc1 4, tc2 5, tce 6, noisy 7, tc1r 8, tc2r 9,
    // noise 10, nom_temp__ 11, temperature__ 12, su_ok 13, then the
    // Instance: mfactor 14, bound_step 15, discontinuity_order 16.
    const t = params.tableOf(fakes.resistor.Model, fakes.resistor.Instance);
    try testing.expectEqual(id(0), t.find("r"));
    try testing.expectEqual(id(4), t.find("tc1"));
    try testing.expectEqual(id(8), t.find("tc1r"));
    try testing.expectEqual(id(10), t.find("noise"));
    try testing.expectEqual(id(7), t.find("noisy"));
    try testing.expectEqual(id(14), t.find("mfactor"));
}

test "find: a field the model writes on the Instance is no card key" {
    // Regression, confirmed on the binary: `d1 a 0 dm bound_step=1e-12`
    // and `d1 a 0 dm discontinuity_order=5` each ran with no word, where
    // ngspice 44.2 stops with "unknown parameter (bound_step)". On a
    // generated Instance the host owns `mfactor` alone. The rows stay: the
    // host reads `bound_step` by ordinal after a step.
    const t = params.tableOf(fakes.resistor.Model, fakes.resistor.Instance);
    try testing.expectEqual(@as(?ParamId, null), t.find("bound_step"));
    try testing.expectEqual(@as(?ParamId, null), t.find("discontinuity_order"));
    try testing.expectEqual(id(15).?, t.byField(.instance, "bound_step"));
    try testing.expectEqual(id(16).?, t.byField(.instance, "discontinuity_order"));
    const o = params.tableOf(fakes.odd.Model, fakes.odd.Instance);
    try testing.expectEqual(@as(?ParamId, null), o.find("pb__0"));
    try testing.expectEqual(id(10), o.find("mfactor"));
}

test "find: a key no field answers has no ordinal (an unknown R key is never dropped)" {
    // Regression, confirmed on the binary: `r1 a 0 1k tc11=1e-3` ran with
    // tc1 = 0 and no error, where ngspice 44.2 stops with "unknown
    // parameter (tc11)". The table gives the binder nothing to bind.
    const t = params.tableOf(fakes.resistor.Model, fakes.resistor.Instance);
    try testing.expectEqual(@as(?ParamId, null), t.find("tc11"));
    try testing.expectEqual(@as(?ParamId, null), t.find("tc"));
    try testing.expectEqual(@as(?ParamId, null), t.find(""));
    try testing.expectEqual(@as(?ParamId, null), t.find("R"));
    try testing.expectEqual(@as(?ParamId, null), t.find("given__"));
    try testing.expectEqual(@as(?ParamId, null), t.find("su"));
    try testing.expectEqual(@as(?ParamId, null), t.find("zzz"));
    try testing.expectEqual(@as(?ParamId, null), t.find("a"));
}

test "find: a reserved field is no card key (a card cannot write temperature__)" {
    // Regression, confirmed on the binary: `r1 a 0 1k tc1=1e-3
    // temperature__=400.15` ran the resistor at 127 degC (-0.909 mA for
    // -1 mA); ngspice 44.2 stops with "unknown parameter (temperature__)".
    const t = params.tableOf(fakes.resistor.Model, fakes.resistor.Instance);
    try testing.expectEqual(@as(?ParamId, null), t.find("temperature__"));
    try testing.expectEqual(@as(?ParamId, null), t.find("nom_temp__"));
    try testing.expectEqual(@as(?ParamId, null), t.find("su_ok"));
    const h = params.tableOf(fakes.hicum.Model, fakes.hicum.Instance);
    try testing.expectEqual(@as(?ParamId, null), h.find("port_connected__"));
    const o = params.tableOf(fakes.odd.Model, fakes.odd.Instance);
    try testing.expectEqual(@as(?ParamId, null), o.find("flowz28az2ckz29__retained"));
}

test "find: area on a model that declares none has no ordinal" {
    // Regression, confirmed on the binary: `q1 c b 0 0 qm 2` on HICUM L2
    // (no `area` parameter) ran with the area ignored, -2.71 mA where
    // ngspice 44.2 gives -5.41 mA. Ordinals by hand: bjt has typeZ 0,
    // subs 1, is 2, bf 3, area 4.
    const h = params.tableOf(fakes.hicum.Model, fakes.hicum.Instance);
    try testing.expectEqual(@as(?ParamId, null), h.find("area"));
    const b = params.tableOf(fakes.bjt.Model, fakes.bjt.Instance);
    try testing.expectEqual(id(4), b.find("area"));
}

test "find: both spellings of an escaped field name the same ordinal" {
    // Oracle: fakes.odd's fields counted from 0: abZ5f_cd 0, Z5ain 1,
    // pubZ 2, VTH0 3, level 4, mode 5, on 6, half 7.
    const t = params.tableOf(fakes.odd.Model, fakes.odd.Instance);
    try testing.expectEqual(id(0), t.find("ab__cd"));
    try testing.expectEqual(id(0), t.find("abz5f_cd"));
    try testing.expectEqual(id(1), t.find("zin"));
    try testing.expectEqual(id(1), t.find("z5ain"));
    try testing.expectEqual(id(2), t.find("pub"));
    try testing.expectEqual(id(2), t.find("pubz"));
    try testing.expectEqual(id(3), t.find("vth0"));
    try testing.expectEqual(@as(?ParamId, null), t.find("VTH0"));
    try testing.expectEqual(id(7), t.find("half"));
}

test "at and byField are inverses over every row, reserved ones included" {
    // Oracle: a round trip; and three ordinals counted by hand.
    inline for (.{ fakes.resistor, fakes.bjt, fakes.hicum, fakes.odd, fakes.sparam }) |D| {
        const t = params.tableOf(D.Model, D.Instance);
        for (t.params, 0..) |p, i| {
            const want: ParamId = @fromBackingInt(@intCast(i));
            try testing.expectEqual(want, t.byField(p.on, p.field));
            try testing.expectEqualStrings(p.field, t.at(want).field);
        }
    }
    const t = params.tableOf(fakes.resistor.Model, fakes.resistor.Instance);
    try testing.expectEqual(id(12).?, t.byField(.model, "temperature__"));
    try testing.expectEqual(id(14).?, t.byField(.instance, "mfactor"));
    try testing.expectEqual(ParamId.none, t.byField(.model, "mfactor"));
    try testing.expectEqual(ParamId.none, t.byField(.model, "nosuch"));
    try testing.expectEqual(ParamId.none, t.byField(.instance, "r"));
}

test "paramId resolves a key at comptime" {
    // Oracle: the ordinals counted by hand above.
    const a = comptime params.paramId(fakes.resistor.Model, fakes.resistor.Instance, "tc2r");
    try testing.expectEqual(id(9).?, a);
    const b = comptime Cat.param(.bjt, "area");
    try testing.expectEqual(id(4).?, b);
    // sparam's fields: dZ5b0Z5d 0, denZ5b0Z5d 1, denZ5b1Z5d 2, gain 3,
    // scale 4, temperature__ 5, then the Instance's mfactor 6.
    const c = comptime Cat.param(.sparam, "den[0]");
    try testing.expectEqual(id(1).?, c);
    const d = comptime Cat.param(.sparam, "mfactor");
    try testing.expectEqual(id(6).?, d);
}

test "resolve: parameters first by key, then the host keys past the last field" {
    // Oracle: sparam has 7 rows (counted above), so its host keys `n` and
    // `tstonefile` take ordinals 7 and 8.
    const s = Cat.get(.sparam);
    try testing.expectEqual(id(0), s.resolve("d[0]"));
    try testing.expectEqual(id(2), s.resolve("den[1]"));
    try testing.expectEqual(id(3), s.resolve("gain"));
    try testing.expectEqual(id(7), s.resolve("n"));
    try testing.expectEqual(id(8), s.resolve("tstonefile"));
    try testing.expectEqual(@as(?ParamId, null), s.resolve("mname"));
    try testing.expectEqual(@as(?ParamId, null), s.resolve("temperature__"));
    const b = Cat.get(.bjt);
    try testing.expectEqual(id(0), b.resolve("type"));
    try testing.expectEqual(id(0), b.resolve("typez"));
    try testing.expectEqual(@as(?ParamId, null), b.resolve("n"));
}

test "resolve on a hand-built table: a loaded module's misspelled key has no ordinal" {
    // Regression, confirmed on the binary: `.model rm myres rr=2k` on a
    // runtime-loaded module ran with r = 1k and no word. A loaded module's
    // table is data (its vtable will export the rows); the same lookup
    // serves it. Oracle: the two rows written here.
    const rows = [_]params.Param{
        .{ .field = "r", .default = 1000.0, .offset = 0, .given = params.no_given, .kind = .f64, .on = .model, .flags = .{} },
        .{ .field = "mfactor", .default = 1.0, .offset = 0, .given = params.no_given, .kind = .f64, .on = .instance, .flags = .{} },
    };
    const keys = [_]params.Key{
        .{ .name = "mfactor", .param = @fromBackingInt(1) },
        .{ .name = "r", .param = @fromBackingInt(0) },
    };
    const table: params.Table = .{ .params = &rows, .keys = &keys, .model_size = 8, .instance_size = 8 };
    const unknowns = [_][]const u8{ "p", "n" };
    const d: descriptor.Descriptor = .{
        .name = "myres",
        .primitive = "",
        .family = "",
        .polarity = .none,
        .polarity_param = .none,
        .unknowns = &unknowns,
        .num_ports = 2,
        .pins_shown = 2,
        .pins_required = 2,
        .table = &table,
        .op_vars = &.{},
        .host = .{},
        .host_keys = &.{},
        .prepare = null,
        .vtable = fakes.getter("resistor"),
    };
    try testing.expectEqual(id(0), d.resolve("r"));
    try testing.expectEqual(id(1), d.resolve("mfactor"));
    try testing.expectEqual(@as(?ParamId, null), d.resolve("rr"));
    try testing.expectEqual(@as(?ParamId, null), d.resolve("m"));
    try testing.expectEqual(@as(usize, 2), d.pins().len);
}

test "the catalog selects a model by family or primitive name, and by nothing else" {
    // Oracle: fakes.rows, read by hand. The legacy type words and LEVEL
    // numbers are not names the catalog knows.
    try testing.expectEqual(@as(?Cat.Device, .bjt), Cat.byFamily("gummel_poon"));
    try testing.expectEqual(@as(?Cat.Device, .hicum), Cat.byFamily("hicuml2"));
    try testing.expectEqual(@as(?Cat.Device, .resistor), Cat.byFamily("resistor"));
    try testing.expectEqual(@as(?Cat.Device, null), Cat.byFamily(""));
    try testing.expectEqual(@as(?Cat.Device, null), Cat.byFamily("npn"));
    try testing.expectEqual(@as(?Cat.Device, null), Cat.byFamily("bjt"));
    try testing.expectEqual(@as(?Cat.Device, null), Cat.byFamily("sparam"));
    try testing.expectEqual(@as(?Cat.Device, .resistor), Cat.byPrimitive("resistor"));
    try testing.expectEqual(@as(?Cat.Device, .sparam), Cat.byPrimitive("sparam"));
    try testing.expectEqual(@as(?Cat.Device, null), Cat.byPrimitive("gummel_poon"));
    try testing.expectEqual(@as(?Cat.Device, null), Cat.byPrimitive(""));
    try testing.expectEqual(@as(?Cat.Device, null), Cat.byPrimitive("odd"));
}

test "a Design write is a binder write: the ordinal is the contract's type" {
    // Oracle: spec A2 (`core.design.ParamId`) and spec D 2.2 item 1, which
    // name one type, so `Design.param` rows reach `binder.Card` uncopied.
    try testing.expect(ParamId == core.design.ParamId);
    const rows = [_]core.design.ParamId{ @fromBackingInt(0), .none };
    const card: @import("binder.zig").Card = .{ .param = &rows, .value = &.{ 1, 2 }, .pins = 2 };
    try testing.expectEqual(@as(usize, 2), card.param.len);
}
