//! Step 4 tests: the scalar writer, key resolution, and the binder on the
//! fake catalog.
//! Oracles: the typed `Model` and `Instance` structs read back the blobs
//! the binder wrote through offsets (a round trip through a different
//! mechanism); a card's writes are the two parallel columns `Design` has
//! (`param`, `value`); the fake models' `derive` rules applied by hand; rounding
//! tables and provenance tables written by hand; ordinals counted by hand
//! from the fake models' field order (listed in each test). No expected
//! value comes from the code under test.

const std = @import("std");
const testing = std.testing;
const fakes = @import("fakes.zig");
const params = @import("params.zig");
const descriptor = @import("descriptor.zig");
const provenance = @import("provenance.zig");
const binder = @import("binder.zig");
const ParamId = params.ParamId;
const Source = provenance.Source;
const Write = descriptor.Write;

const none = provenance.no_write;

const Cat = descriptor.Catalog(fakes.models, &fakes.rows, fakes.getter);
const B = binder.Binder(fakes.Vt);

// ---- private ----

fn id(n: u16) ParamId {
    return @fromBackingInt(n);
}

fn vtOf(comptime d: Cat.Device) *const fakes.Vt {
    return @ptrCast(@alignCast(Cat.get(d).vtable()));
}

/// Checks a whole provenance against a hand-written table.
fn expectProvenance(want_source: []const Source, want_write: []const u32, got: provenance.Provenance) !void {
    try testing.expectEqual(want_source.len, got.source.len);
    for (want_source, want_write, 0..) |s, w, k| {
        errdefer std.debug.print("parameter {d}\n", .{k});
        try testing.expectEqual(s, got.sourceOf(id(@intCast(k))));
        try testing.expectEqual(w, got.writeOf(id(@intCast(k))));
    }
}

test "write lands in the typed field for every kind, and read returns it" {
    // Oracle: the typed struct. odd's ordinals: abZ5f_cd 0, Z5ain 1,
    // pubZ 2, VTH0 3, level 4 (u16), mode 5 (i16), on 6 (bool), half 7 (f32).
    const M = fakes.odd.Model;
    var blob: [@sizeOf(M)]u8 align(16) = undefined;
    const m: *M = @ptrCast(&blob);
    m.* = .{};
    const t = params.tableOf(M, fakes.odd.Instance);
    try params.write(&blob, t.at(id(0)), 2.5);
    try params.write(&blob, t.at(id(4)), 65535);
    try params.write(&blob, t.at(id(5)), -32768);
    try params.write(&blob, t.at(id(6)), 3);
    try params.write(&blob, t.at(id(7)), 0.5);
    try testing.expectEqual(@as(f64, 2.5), m.abZ5f_cd);
    try testing.expectEqual(@as(u16, 65535), m.level);
    try testing.expectEqual(@as(i16, -32768), m.mode);
    try testing.expectEqual(true, m.on);
    try testing.expectEqual(@as(f32, 0.5), m.half);
    // The neighbours keep their defaults.
    try testing.expectEqual(@as(f64, 2.0), m.Z5ain);
    try testing.expectEqual(@as(f64, 0.5), m.VTH0);
    try testing.expectEqual(@as(f64, 65535), params.read(&blob, t.at(id(4))));
    try testing.expectEqual(@as(f64, -32768), params.read(&blob, t.at(id(5))));
    try testing.expectEqual(@as(f64, 1), params.read(&blob, t.at(id(6))));
    try testing.expectEqual(@as(f64, 0.5), params.read(&blob, t.at(id(7))));
    try testing.expectEqual(@as(f64, 0.5), params.read(&blob, t.at(id(3))));
    try params.write(&blob, t.at(id(6)), 0);
    try testing.expectEqual(false, m.on);
}

test "write rounds an integer half up, and refuses what does not fit or is not finite" {
    // Oracle: ngspice's rule floor(0.5 + x), worked by hand per row.
    const M = fakes.odd.Model;
    var blob: [@sizeOf(M)]u8 align(16) = undefined;
    const m: *M = @ptrCast(&blob);
    m.* = .{};
    const t = params.tableOf(M, fakes.odd.Instance);
    const level = t.at(id(4));
    const mode = t.at(id(5));
    inline for (.{ .{ 6.5, 7 }, .{ 6.49, 6 }, .{ -0.4, 0 }, .{ 65535.4, 65535 } }) |c| {
        try params.write(&blob, level, c[0]);
        try testing.expectEqual(@as(u16, c[1]), m.level);
    }
    inline for (.{ .{ -2.5, -2 }, .{ 2.5, 3 }, .{ -32768.5, -32768 }, .{ 32767.4, 32767 } }) |c| {
        try params.write(&blob, mode, c[0]);
        try testing.expectEqual(@as(i16, c[1]), m.mode);
    }
    // A refused value leaves the blob as it was.
    m.* = .{};
    const before = blob;
    for ([_]f64{ -0.6, 65535.5, 1e30 }) |v| try testing.expectError(error.ParameterOutOfRange, params.write(&blob, level, v));
    for ([_]f64{ -32768.6, 32767.5 }) |v| try testing.expectError(error.ParameterOutOfRange, params.write(&blob, mode, v));
    try testing.expectError(error.ParameterOutOfRange, params.write(&blob, t.at(id(7)), 1e300));
    for ([_]f64{ std.math.nan(f64), std.math.inf(f64), -std.math.inf(f64) }) |v| {
        try testing.expectError(error.NonFiniteParameter, params.write(&blob, t.at(id(0)), v));
        try testing.expectError(error.NonFiniteParameter, params.write(&blob, level, v));
        try testing.expectError(error.NonFiniteParameter, params.write(&blob, t.at(id(6)), v));
    }
    try testing.expectEqualSlices(u8, &before, &blob);
}

test "resolve turns card keys into ordinals and stops at the first unknown one" {
    // Oracle: bjt's ordinals by hand: typeZ 0, subs 1, is 2, bf 3, area 4,
    // nom_temp__ 5, reltol__ 6, abstol__ 7, vntol__ 8, gmin__ 9,
    // temperature__ 10, then the Instance's mfactor 11.
    const d = Cat.get(.bjt);
    var out: [4]ParamId = undefined;
    var fail: binder.Fail = .{};
    try binder.resolve(d, &.{ "is", "type", "area", "mfactor" }, &out, &fail);
    try testing.expectEqualSlices(ParamId, &.{ id(2), id(0), id(4), id(11) }, &out);
    try testing.expectEqual(binder.Code.none, fail.code);

    var three: [3]ParamId = undefined;
    try testing.expectError(error.Refused, binder.resolve(d, &.{ "is", "aera", "bf" }, &three, &fail));
    try testing.expectEqual(binder.Code.unknown_parameter, fail.code);
    try testing.expectEqual(@as(u32, 1), fail.index);
    try testing.expectEqual(id(2), three[0]);
}

test "resolve refuses the three keys the old binders dropped or bound in silence" {
    // Regressions, each confirmed on the binary against ngspice 44.2:
    // an unknown R key (`tc11=`), a reserved host field (`temperature__=`),
    // and `area` on a model that declares none (HICUM L2).
    var one: [1]ParamId = undefined;
    var fail: binder.Fail = .{};
    try testing.expectError(error.Refused, binder.resolve(Cat.get(.resistor), &.{"tc11"}, &one, &fail));
    try testing.expectEqual(binder.Fail{ .code = .unknown_parameter, .index = 0 }, fail);
    fail = .{};
    try testing.expectError(error.Refused, binder.resolve(Cat.get(.resistor), &.{"temperature__"}, &one, &fail));
    try testing.expectEqual(binder.Fail{ .code = .unknown_parameter, .index = 0 }, fail);
    var two: [2]ParamId = undefined;
    fail = .{};
    try testing.expectError(error.Refused, binder.resolve(Cat.get(.hicum), &.{ "c10", "area" }, &two, &fail));
    try testing.expectEqual(binder.Fail{ .code = .unknown_parameter, .index = 1 }, fail);
    // The same key on the model that declares it resolves.
    try binder.resolve(Cat.get(.bjt), &.{"area"}, &one, &fail);
    try testing.expectEqual(id(4), one[0]);
}

test "polarityWrite: each family's two words, and nothing else" {
    // Oracle: fakes.rows by hand: bjt writes `type` (typeZ, ordinal 0),
    // odd writes `mode` (ordinal 5), the resistor has no polarity.
    try testing.expectEqual(@as(?Write, .{ .param = id(0), .value = 1 }), binder.polarityWrite(Cat.get(.bjt), "npn"));
    try testing.expectEqual(@as(?Write, .{ .param = id(0), .value = -1 }), binder.polarityWrite(Cat.get(.bjt), "pnp"));
    try testing.expectEqual(@as(?Write, null), binder.polarityWrite(Cat.get(.bjt), "n"));
    try testing.expectEqual(@as(?Write, .{ .param = id(5), .value = 1 }), binder.polarityWrite(Cat.get(.odd), "n"));
    try testing.expectEqual(@as(?Write, .{ .param = id(5), .value = -1 }), binder.polarityWrite(Cat.get(.odd), "p"));
    try testing.expectEqual(@as(?Write, null), binder.polarityWrite(Cat.get(.odd), "pnp"));
    try testing.expectEqual(@as(?Write, null), binder.polarityWrite(Cat.get(.resistor), "n"));
    try testing.expectEqual(@as(?Write, null), binder.polarityWrite(Cat.get(.bjt), ""));
}

test "bindModel: the defaults, then the card's writes, each marked given" {
    // Oracle: the typed Model. resistor's ordinals: r 0, tnom 1, temp 2,
    // dtemp 3, tc1 4, tc2 5, tce 6, noisy 7, tc1r 8, tc2r 9, noise 10,
    // nom_temp__ 11, temperature__ 12, su_ok 13, mfactor 14,
    // bound_step 15, discontinuity_order 16. Given bits: tnom 0, temp 1,
    // tce 2, tc1r 3, tc2r 4, noise 5.
    const M = fakes.resistor.Model;
    var model: [@sizeOf(M)]u8 align(16) = undefined;
    var source: [17]Source = undefined;
    var write: [17]u32 = undefined;
    const prov = provenance.Provenance.init(&source, &write);
    var fail: binder.Fail = .{};
    try B.bindModel(Cat.get(.resistor), vtOf(.resistor), &.{ id(0), id(8), id(10) }, &.{ 2000, 0.5, 0 }, &model, prov, &fail);
    const m: *const M = @ptrCast(&model);
    try testing.expectEqual(@as(f64, 2000), m.r);
    try testing.expectEqual(@as(f64, 0.5), m.tc1r);
    try testing.expectEqual(@as(u8, 0), m.noise);
    // `derive` has not run: the aliases are not folded yet.
    try testing.expectEqual(@as(f64, 0), m.tc1);
    try testing.expectEqual(@as(u8, 1), m.noisy);
    try testing.expectEqual(@as(f64, 27), m.tnom);
    try testing.expect(m.given__.isSet(3));
    try testing.expect(m.given__.isSet(5));
    try testing.expect(!m.given__.isSet(0));
    try testing.expect(!m.given__.isSet(4));
    try testing.expectEqual(binder.Code.none, fail.code);
    try expectProvenance(
        &.{ .model, .default, .default, .default, .default, .default, .default, .default, .model, .default, .model, .default, .default, .default, .default, .default, .default },
        &.{ 0, none, none, none, none, none, none, none, 1, none, 2, none, none, none, none, none, none },
        prov,
    );
}

test "bindModel takes the blob size from the linked object's vtable" {
    // Oracle: the typed Model at the front of a blob 8 bytes longer than
    // this compilation's @sizeOf, as a Debug device object with VerA's
    // tail field `su_ok` has it (bsimsoi_va: 18,176 bytes against 18,168).
    const M = fakes.resistor.Model;
    var vt = vtOf(.resistor).*;
    vt.model_size = @sizeOf(M) + 8;
    var model: [@sizeOf(M) + 8]u8 align(16) = undefined;
    var fail: binder.Fail = .{};
    try B.bindModel(Cat.get(.resistor), &vt, &.{id(0)}, &.{2000}, &model, null, &fail);
    const m: *const M = @ptrCast(&model);
    try testing.expectEqual(@as(f64, 2000), m.r);
    try testing.expectEqual(@as(f64, 27), m.tnom);
}

test "bindInstance: the model row's copy, the card, the host fields, then derive" {
    // Oracle: the typed structs, and fakes.resistor.derive applied by hand
    // to the bound card: tc1r given so tc1 = tc1r = 0.5; tc2r given so
    // tc2 = 0.25; noise given so noisy = 0; tnom not given so
    // tnom = nom_temp__ = 30, the host's.
    const M = fakes.resistor.Model;
    const I = fakes.resistor.Instance;
    const d = Cat.get(.resistor);
    var base: [@sizeOf(M)]u8 align(16) = undefined;
    var model: [@sizeOf(M)]u8 align(16) = undefined;
    var instance: [@sizeOf(I)]u8 align(16) = undefined;
    var source: [17]Source = undefined;
    var write: [17]u32 = undefined;
    const prov = provenance.Provenance.init(&source, &write);
    var fail: binder.Fail = .{};
    try B.bindModel(d, vtOf(.resistor), &.{ id(0), id(8), id(10) }, &.{ 2000, 0.5, 0 }, &base, prov, &fail);
    const card: binder.Card = .{
        .param = &.{ id(9), id(14), id(0) },
        .value = &.{ 0.25, 3, 500 },
        .pins = 2,
        .host = .{ .nom_temp_c = 30 },
    };
    try B.bindInstance(d, vtOf(.resistor), &base, card, testing.allocator, &model, &instance, prov, &fail);
    const m: *const M = @ptrCast(&model);
    const i: *const I = @ptrCast(&instance);
    try testing.expectEqual(@as(f64, 500), m.r);
    try testing.expectEqual(@as(f64, 0.5), m.tc1);
    try testing.expectEqual(@as(f64, 0.25), m.tc2);
    try testing.expectEqual(@as(u8, 0), m.noisy);
    try testing.expectEqual(@as(f64, 30), m.tnom);
    try testing.expectEqual(@as(f64, 30), m.nom_temp__);
    try testing.expectEqual(@as(f64, 300.15), m.temperature__);
    try testing.expectEqual(@as(f64, 3), i.mfactor);
    try testing.expectEqual(@as(i32, -1), i.discontinuity_order);
    // The model row itself is untouched: the next instance copies it too.
    const b: *const M = @ptrCast(&base);
    try testing.expectEqual(@as(f64, 2000), b.r);
    try testing.expectEqual(@as(f64, 0), b.tc1);
    try testing.expect(!b.given__.isSet(4));
    try expectProvenance(
        &.{ .instance, .default, .default, .default, .default, .default, .default, .default, .model, .instance, .model, .host, .default, .default, .instance, .default, .default },
        &.{ 2, none, none, none, none, none, none, none, 1, 0, 2, 0, none, none, 1, none, none },
        prov,
    );
}

test "bindInstance with no model row starts from the defaults; a polarity is an ordinary write" {
    // Oracle: the typed Model. bjt's ordinals: typeZ 0, subs 1, is 2,
    // bf 3, area 4, nom_temp__ 5, reltol__ 6, abstol__ 7, vntol__ 8,
    // gmin__ 9, temperature__ 10, mfactor 11. Host slots: nom_temp 0,
    // reltol 1, abstol 2, vntol 3, gmin 4.
    const M = fakes.bjt.Model;
    const I = fakes.bjt.Instance;
    const d = Cat.get(.bjt);
    var model: [@sizeOf(M)]u8 align(16) = undefined;
    var instance: [@sizeOf(I)]u8 align(16) = undefined;
    var source: [12]Source = undefined;
    var write: [12]u32 = undefined;
    const prov = provenance.Provenance.init(&source, &write);
    var fail: binder.Fail = .{};
    const pnp = binder.polarityWrite(d, "pnp").?;
    const card: binder.Card = .{
        .param = &.{ pnp.param, id(4) },
        .value = &.{ pnp.value, 2 },
        .pins = 4,
        .host = .{ .reltol = 1.0e-4, .gmin = 1.0e-9 },
    };
    try B.bindInstance(d, vtOf(.bjt), null, card, testing.allocator, &model, &instance, prov, &fail);
    const m: *const M = @ptrCast(&model);
    try testing.expectEqual(@as(i8, -1), m.typeZ);
    try testing.expect(m.given__.isSet(0));
    try testing.expect(!m.given__.isSet(1));
    try testing.expectEqual(@as(f64, 2), m.area);
    try testing.expectEqual(@as(f64, 100), m.bf);
    try testing.expectEqual(@as(f64, 27), m.nom_temp__);
    try testing.expectEqual(@as(f64, 1.0e-4), m.reltol__);
    try testing.expectEqual(@as(f64, 1.0e-12), m.abstol__);
    try testing.expectEqual(@as(f64, 1.0e-6), m.vntol__);
    try testing.expectEqual(@as(f64, 1.0e-9), m.gmin__);
    try expectProvenance(
        &.{ .instance, .default, .default, .default, .instance, .host, .host, .host, .host, .host, .default, .default },
        &.{ 0, none, none, none, 1, 0, 1, 2, 3, 4, none, none },
        prov,
    );
}

test "the pin mask has one bit per connected pin, and a pin count the model does not take is refused" {
    // Regression, confirmed on the binary: a three-port loaded module on a
    // two-node card read `$port_connected` of the omitted port as 1.
    // Oracle: bits by hand. hicum's ordinals: c10 0, TYPE 1, rth 2,
    // temperature__ 3, port_connected__ 4, mfactor 5; five ports, three
    // required. The mask is host slot 5.
    const M = fakes.hicum.Model;
    const I = fakes.hicum.Instance;
    const d = Cat.get(.hicum);
    var model: [@sizeOf(M)]u8 align(16) = undefined;
    var instance: [@sizeOf(I)]u8 align(16) = undefined;
    var source: [6]Source = undefined;
    var write: [6]u32 = undefined;
    const prov = provenance.Provenance.init(&source, &write);
    var fail: binder.Fail = .{};
    const m: *const M = @ptrCast(&model);
    try B.bindInstance(d, vtOf(.hicum), null, .{ .pins = 3 }, testing.allocator, &model, &instance, prov, &fail);
    try testing.expectEqual(@as(u64, 0b00111), m.port_connected__);
    try testing.expectEqual(Source.host, prov.sourceOf(id(4)));
    try testing.expectEqual(@as(u32, 5), prov.writeOf(id(4)));
    try B.bindInstance(d, vtOf(.hicum), null, .{ .pins = 4 }, testing.allocator, &model, &instance, null, &fail);
    try testing.expectEqual(@as(u64, 0b01111), m.port_connected__);
    try B.bindInstance(d, vtOf(.hicum), null, .{ .pins = 5 }, testing.allocator, &model, &instance, null, &fail);
    try testing.expectEqual(@as(u64, 0b11111), m.port_connected__);

    try testing.expectError(error.Refused, B.bindInstance(d, vtOf(.hicum), null, .{ .pins = 2 }, testing.allocator, &model, &instance, null, &fail));
    try testing.expectEqual(binder.Fail{ .code = .too_few_pins, .index = 2 }, fail);
    try testing.expectError(error.Refused, B.bindInstance(d, vtOf(.hicum), null, .{ .pins = 6 }, testing.allocator, &model, &instance, null, &fail));
    try testing.expectEqual(binder.Fail{ .code = .too_many_pins, .index = 6 }, fail);
}

test "a card write to a reserved field is refused, on a model card and on an instance card" {
    // Regression, confirmed on the binary: `temperature__=400.15` on a
    // card ran the device at 127 degC. Ordinal 12 is the resistor's
    // temperature__, 13 its su_ok.
    const M = fakes.resistor.Model;
    const I = fakes.resistor.Instance;
    const d = Cat.get(.resistor);
    var model: [@sizeOf(M)]u8 align(16) = undefined;
    var instance: [@sizeOf(I)]u8 align(16) = undefined;
    var fail: binder.Fail = .{};
    const m: *const M = @ptrCast(&model);
    try testing.expectError(error.Refused, B.bindModel(d, vtOf(.resistor), &.{ id(0), id(12) }, &.{ 2000, 400.15 }, &model, null, &fail));
    try testing.expectEqual(binder.Fail{ .code = .reserved_parameter, .index = 1 }, fail);
    try testing.expectEqual(@as(f64, 300.15), m.temperature__);
    // The write before the refused one stays applied.
    try testing.expectEqual(@as(f64, 2000), m.r);
    fail = .{};
    try testing.expectError(error.Refused, B.bindInstance(d, vtOf(.resistor), null, .{ .param = &.{id(13)}, .value = &.{1}, .pins = 2 }, testing.allocator, &model, &instance, null, &fail));
    try testing.expectEqual(binder.Fail{ .code = .reserved_parameter, .index = 0 }, fail);
    try testing.expectEqual(false, m.su_ok);
    // Regression, confirmed on the binary: `bound_step=1e-12` on a card ran
    // with no word. Ordinal 14 is mfactor, 15 the bound_step the model
    // writes.
    fail = .{};
    try testing.expectError(error.Refused, B.bindInstance(d, vtOf(.resistor), null, .{ .param = &.{ id(14), id(15) }, .value = &.{ 2, 1.0e-12 }, .pins = 2 }, testing.allocator, &model, &instance, null, &fail));
    try testing.expectEqual(binder.Fail{ .code = .reserved_parameter, .index = 1 }, fail);
}

test "a write that names no parameter of the card's kind is refused" {
    // Oracle: by hand. bjt has 12 rows and no host keys, so ordinal 12 and
    // `none` name nothing; ordinal 11 (mfactor) is the Instance's, which a
    // model card does not have. sparam's ordinal 7 is its host key `n`,
    // which only an instance card carries.
    const M = fakes.bjt.Model;
    const I = fakes.bjt.Instance;
    const d = Cat.get(.bjt);
    var model: [@sizeOf(M)]u8 align(16) = undefined;
    var instance: [@sizeOf(I)]u8 align(16) = undefined;
    var fail: binder.Fail = .{};
    try testing.expectError(error.Refused, B.bindInstance(d, vtOf(.bjt), null, .{ .param = &.{ id(4), id(12) }, .value = &.{ 2, 1 }, .pins = 4 }, testing.allocator, &model, &instance, null, &fail));
    try testing.expectEqual(binder.Fail{ .code = .unknown_parameter, .index = 1 }, fail);
    try testing.expectError(error.Refused, B.bindModel(d, vtOf(.bjt), &.{.none}, &.{1}, &model, null, &fail));
    try testing.expectEqual(binder.Fail{ .code = .unknown_parameter, .index = 0 }, fail);
    try testing.expectError(error.Refused, B.bindModel(d, vtOf(.bjt), &.{id(11)}, &.{2}, &model, null, &fail));
    try testing.expectEqual(binder.Fail{ .code = .unknown_parameter, .index = 0 }, fail);
    // The same ordinal on an instance card is the instance's mfactor.
    try B.bindInstance(d, vtOf(.bjt), null, .{ .param = &.{id(11)}, .value = &.{2}, .pins = 4 }, testing.allocator, &model, &instance, null, &fail);
    const i: *const I = @ptrCast(&instance);
    try testing.expectEqual(@as(f64, 2), i.mfactor);

    var smodel: [@sizeOf(fakes.sparam.Model)]u8 align(16) = undefined;
    try testing.expectError(error.Refused, B.bindModel(Cat.get(.sparam), vtOf(.sparam), &.{id(7)}, &.{1}, &smodel, null, &fail));
    try testing.expectEqual(binder.Fail{ .code = .unknown_parameter, .index = 0 }, fail);
}

test "a value that is not finite or does not fit is refused with its write's index" {
    // Oracle: by hand. The resistor's noisy (ordinal 7) is a u8.
    const M = fakes.resistor.Model;
    const d = Cat.get(.resistor);
    var model: [@sizeOf(M)]u8 align(16) = undefined;
    var fail: binder.Fail = .{};
    const m: *const M = @ptrCast(&model);
    try testing.expectError(error.Refused, B.bindModel(d, vtOf(.resistor), &.{ id(0), id(7) }, &.{ 1, 300 }, &model, null, &fail));
    try testing.expectEqual(binder.Fail{ .code = .out_of_range, .index = 1 }, fail);
    try testing.expectEqual(@as(f64, 1), m.r);
    try testing.expectEqual(@as(u8, 1), m.noisy);
    try testing.expectError(error.Refused, B.bindModel(d, vtOf(.resistor), &.{id(0)}, &.{std.math.nan(f64)}, &model, null, &fail));
    try testing.expectEqual(binder.Fail{ .code = .non_finite, .index = 0 }, fail);
    try testing.expectEqual(@as(f64, 1000), m.r);

    var instance: [@sizeOf(fakes.resistor.Instance)]u8 align(16) = undefined;
    try testing.expectError(error.Refused, B.bindInstance(d, vtOf(.resistor), null, .{ .pins = 2, .host = .{ .nom_temp_c = std.math.inf(f64) } }, testing.allocator, &model, &instance, null, &fail));
    try testing.expectEqual(binder.Fail{ .code = .non_finite, .index = 0 }, fail);
}

test "prepare runs after the card's writes and before derive, and its writes are recorded" {
    // Oracle: the typed Model, and fakes.sparam.derive by hand. The file
    // "0.5 2 3 4" gives d[0] = 0.5, den[0] = 2, den[1] = 3 and the alias
    // scale = 4; scale is then given, so derive sets gain = 4. Had derive
    // run first, gain would still be 1. sparam's ordinals: dZ5b0Z5d 0,
    // denZ5b0Z5d 1, denZ5b1Z5d 2, gain 3, scale 4, temperature__ 5,
    // mfactor 6; host keys n 7, tstonefile 8.
    const M = fakes.sparam.Model;
    const I = fakes.sparam.Instance;
    const d = Cat.get(.sparam);
    var model: [@sizeOf(M)]u8 align(16) = undefined;
    var instance: [@sizeOf(I)]u8 align(16) = undefined;
    var source: [7]Source = undefined;
    var write: [7]u32 = undefined;
    const prov = provenance.Provenance.init(&source, &write);
    var fail: binder.Fail = .{};
    const card: binder.Card = .{
        .param = &.{ id(7), id(6) },
        .value = &.{ 1, 2 },
        .files = &.{.{ .param = id(8), .path = "x.s1p", .bytes = "0.5 2 3 4" }},
        .pins = 2,
    };
    try B.bindInstance(d, vtOf(.sparam), null, card, testing.allocator, &model, &instance, prov, &fail);
    const m: *const M = @ptrCast(&model);
    const i: *const I = @ptrCast(&instance);
    try testing.expectEqual(@as(f64, 0.5), m.dZ5b0Z5d);
    try testing.expectEqual(@as(f64, 2), m.denZ5b0Z5d);
    try testing.expectEqual(@as(f64, 3), m.denZ5b1Z5d);
    try testing.expectEqual(@as(f64, 4), m.scale);
    try testing.expectEqual(@as(f64, 4), m.gain);
    try testing.expectEqual(@as(f64, 2), i.mfactor);
    try expectProvenance(
        &.{ .prepare, .prepare, .prepare, .default, .prepare, .default, .instance },
        &.{ 0, 1, 2, none, 3, none, 1 },
        prov,
    );
    // Three numbers: no alias, so gain keeps its default.
    const three: binder.Card = .{ .files = &.{.{ .param = id(8), .path = "y.s1p", .bytes = "7 8 9" }}, .pins = 1 };
    try B.bindInstance(d, vtOf(.sparam), null, three, testing.allocator, &model, &instance, null, &fail);
    try testing.expectEqual(@as(f64, 7), m.dZ5b0Z5d);
    try testing.expectEqual(@as(f64, 1), m.gain);
}

test "a prepare refusal, and a file on a model with no prepare step, reach the caller as a Fail" {
    // Oracle: fakes.prepareSparam's three refusals, by hand; the testing
    // allocator proves the binder frees what it took on every path.
    const d = Cat.get(.sparam);
    var model: [@sizeOf(fakes.sparam.Model)]u8 align(16) = undefined;
    var instance: [@sizeOf(fakes.sparam.Instance)]u8 align(16) = undefined;
    var fail: binder.Fail = .{};
    const file = [_]descriptor.File{.{ .param = id(8), .path = "x.s1p", .bytes = "0.5 2 3" }};
    const bad = [_]descriptor.File{.{ .param = id(8), .path = "bad.s1p", .bytes = "0.5 two 3" }};
    const cards = [_]binder.Card{
        .{ .pins = 2 },
        .{ .param = &.{id(7)}, .value = &.{2}, .files = &file, .pins = 2 },
        .{ .files = &bad, .pins = 2 },
    };
    for (cards) |card| {
        fail = .{};
        try testing.expectError(error.Refused, B.bindInstance(d, vtOf(.sparam), null, card, testing.allocator, &model, &instance, null, &fail));
        try testing.expectEqual(binder.Fail{ .code = .prepare_refused, .index = 0 }, fail);
    }
    var rmodel: [@sizeOf(fakes.resistor.Model)]u8 align(16) = undefined;
    var rinstance: [@sizeOf(fakes.resistor.Instance)]u8 align(16) = undefined;
    fail = .{};
    try testing.expectError(error.Refused, B.bindInstance(Cat.get(.resistor), vtOf(.resistor), null, .{ .files = &file, .pins = 2 }, testing.allocator, &rmodel, &rinstance, null, &fail));
    try testing.expectEqual(binder.Fail{ .code = .unknown_parameter, .index = 0 }, fail);
}

test "bindInstance frees its scratch when the allocator fails at any point" {
    // Oracle: std.testing.checkAllAllocationFailures; no leak, no other error.
    const Case = struct {
        fn run(gpa: std.mem.Allocator) !void {
            const d = Cat.get(.sparam);
            var model: [@sizeOf(fakes.sparam.Model)]u8 align(16) = undefined;
            var instance: [@sizeOf(fakes.sparam.Instance)]u8 align(16) = undefined;
            var fail: binder.Fail = .{};
            const card: binder.Card = .{
                .param = &.{id(7)},
                .value = &.{1},
                .files = &.{.{ .param = id(8), .path = "x.s1p", .bytes = "0.5 2 3 4" }},
                .pins = 2,
            };
            try B.bindInstance(d, vtOf(.sparam), null, card, gpa, &model, &instance, null, &fail);
        }
    };
    try testing.checkAllAllocationFailures(testing.allocator, Case.run, .{});
}
