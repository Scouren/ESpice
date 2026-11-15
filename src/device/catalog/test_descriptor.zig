//! Step 1 tests: the parameter table and the descriptor rows built by
//! reflection over the fake models (fakes.zig), and the select-row rules.
//! Oracles: tables transcribed by hand from the fake models' source text,
//! name lists compared whole, and address arithmetic on a typed value for
//! the offsets. No expected value comes from the code under test.

const std = @import("std");
const testing = std.testing;
const core = @import("core");
const fakes = @import("fakes.zig");
const params = @import("params.zig");
const descriptor = @import("descriptor.zig");

const Cat = descriptor.Catalog(fakes.models, &fakes.rows, fakes.getter);

/// One expected parameter row, written by hand.
const Row = struct { field: []const u8, kind: params.Kind, on: params.Owner, reserved: bool, given: u16, default: f64 };

// ---- private ----

fn expectRows(want: []const Row, table: *const params.Table) !void {
    try testing.expectEqual(want.len, table.params.len);
    for (want, table.params) |w, got| {
        errdefer std.debug.print("row {s}\n", .{w.field});
        try testing.expectEqualStrings(w.field, got.field);
        try testing.expectEqual(w.kind, got.kind);
        try testing.expectEqual(w.on, got.on);
        try testing.expectEqual(w.reserved, got.flags.reserved);
        try testing.expectEqual(w.given, got.given);
        try testing.expectEqual(w.default, got.default);
    }
}

fn expectKeys(want: []const [2][]const u8, table: *const params.Table) !void {
    try testing.expectEqual(want.len, table.keys.len);
    for (want, table.keys) |w, got| {
        errdefer std.debug.print("key {s}\n", .{w[0]});
        try testing.expectEqualStrings(w[0], got.name);
        try testing.expectEqualStrings(w[1], table.params[@backingInt(got.param)].field);
    }
}

test "kindOf admits the scalar types and nothing else" {
    // Oracle: the list in the spec, written out by hand.
    try testing.expectEqual(@as(?params.Kind, .f64), params.kindOf(f64));
    try testing.expectEqual(@as(?params.Kind, .f32), params.kindOf(f32));
    try testing.expectEqual(@as(?params.Kind, .i64), params.kindOf(i64));
    try testing.expectEqual(@as(?params.Kind, .i32), params.kindOf(i32));
    try testing.expectEqual(@as(?params.Kind, .i16), params.kindOf(i16));
    try testing.expectEqual(@as(?params.Kind, .i8), params.kindOf(i8));
    try testing.expectEqual(@as(?params.Kind, .u64), params.kindOf(u64));
    try testing.expectEqual(@as(?params.Kind, .u32), params.kindOf(u32));
    try testing.expectEqual(@as(?params.Kind, .u16), params.kindOf(u16));
    try testing.expectEqual(@as(?params.Kind, .u8), params.kindOf(u8));
    try testing.expectEqual(@as(?params.Kind, .bool), params.kindOf(bool));
    try testing.expectEqual(@as(?params.Kind, null), params.kindOf(void));
    try testing.expectEqual(@as(?params.Kind, null), params.kindOf(std.StaticBitSet(6)));
    try testing.expectEqual(@as(?params.Kind, null), params.kindOf(fakes.resistor.Setup));
    try testing.expectEqual(@as(?params.Kind, null), params.kindOf([]const u8));
    try testing.expectEqual(@as(?params.Kind, null), params.kindOf(u6));
}

test "isReserved: VerA's and the host's fields are not card parameters" {
    // Oracle: the names VerA 0.23.0 emits, classified by hand. On an
    // Instance the host owns `mfactor` alone (the generated struct's own
    // doc comment, resistor.zig:760-765); the model writes the rest.
    for ([_][]const u8{ "temperature__", "nom_temp__", "gmin__", "port_connected__", "cwd_idx__", "su_ok", "flowZ28aZ2ckZ29__retained", "x__" }) |name|
        try testing.expect(params.isReserved(.model, name));
    for ([_][]const u8{ "r", "tnom", "abZ5f_cd", "typeZ", "su", "ok", "mfactor", "retained", "a__b", "_x" }) |name|
        try testing.expect(!params.isReserved(.model, name));
    for ([_][]const u8{ "bound_step", "discontinuity_order", "pb__0", "pq__4", "tp0_t", "vera_status__", "r" }) |name|
        try testing.expect(params.isReserved(.instance, name));
    try testing.expect(!params.isReserved(.instance, "mfactor"));
}

test "the resistor's rows are its scalar fields in declaration order, Model first" {
    // Oracle: fakes.resistor's source, field by field. `given__` and `su`
    // are no scalars and have no row; given bits are `given_params`' order.
    const none = params.no_given;
    const want = [_]Row{
        .{ .field = "r", .kind = .f64, .on = .model, .reserved = false, .given = none, .default = 1000.0 },
        .{ .field = "tnom", .kind = .f64, .on = .model, .reserved = false, .given = 0, .default = 27.0 },
        .{ .field = "temp", .kind = .f64, .on = .model, .reserved = false, .given = 1, .default = 27.0 },
        .{ .field = "dtemp", .kind = .f64, .on = .model, .reserved = false, .given = none, .default = 0.0 },
        .{ .field = "tc1", .kind = .f64, .on = .model, .reserved = false, .given = none, .default = 0.0 },
        .{ .field = "tc2", .kind = .f64, .on = .model, .reserved = false, .given = none, .default = 0.0 },
        .{ .field = "tce", .kind = .f64, .on = .model, .reserved = false, .given = 2, .default = 0.0 },
        .{ .field = "noisy", .kind = .u8, .on = .model, .reserved = false, .given = none, .default = 1.0 },
        .{ .field = "tc1r", .kind = .f64, .on = .model, .reserved = false, .given = 3, .default = 0.0 },
        .{ .field = "tc2r", .kind = .f64, .on = .model, .reserved = false, .given = 4, .default = 0.0 },
        .{ .field = "noise", .kind = .u8, .on = .model, .reserved = false, .given = 5, .default = 1.0 },
        .{ .field = "nom_temp__", .kind = .f64, .on = .model, .reserved = true, .given = none, .default = 27.0 },
        .{ .field = "temperature__", .kind = .f64, .on = .model, .reserved = true, .given = none, .default = 300.15 },
        .{ .field = "su_ok", .kind = .bool, .on = .model, .reserved = true, .given = none, .default = 0.0 },
        .{ .field = "mfactor", .kind = .f64, .on = .instance, .reserved = false, .given = none, .default = 1.0 },
        .{ .field = "bound_step", .kind = .f64, .on = .instance, .reserved = true, .given = none, .default = std.math.inf(f64) },
        .{ .field = "discontinuity_order", .kind = .i32, .on = .instance, .reserved = true, .given = none, .default = -1.0 },
    };
    const table = params.tableOf(fakes.resistor.Model, fakes.resistor.Instance);
    try expectRows(&want, table);
    try testing.expectEqual(@as(u32, @sizeOf(fakes.resistor.Model)), table.model_size);
    try testing.expectEqual(@as(u32, @sizeOf(fakes.resistor.Instance)), table.instance_size);
}

test "the resistor's card keys are its unreserved fields, sorted, each once" {
    // Oracle: the unreserved names of the table above, sorted by hand.
    const want = [_][2][]const u8{
        .{ "dtemp", "dtemp" }, .{ "mfactor", "mfactor" },
        .{ "noise", "noise" }, .{ "noisy", "noisy" },
        .{ "r", "r" },         .{ "tc1", "tc1" },
        .{ "tc1r", "tc1r" },   .{ "tc2", "tc2" },
        .{ "tc2r", "tc2r" },   .{ "tce", "tce" },
        .{ "temp", "temp" },   .{ "tnom", "tnom" },
    };
    try expectKeys(&want, params.tableOf(fakes.resistor.Model, fakes.resistor.Instance));
}

test "a field VerA escaped answers both its own spelling and the Verilog-A name" {
    // Oracle: VerA's escape, applied by hand: `ab__cd` is `abZ5f_cd`, `Zin`
    // is `Z5ain`, `pub` is `pubZ`; keys are lowercase and byte-sorted
    // (`_` 0x5f sorts before `z`, `5` before `i`).
    const want = [_][2][]const u8{
        .{ "ab__cd", "abZ5f_cd" }, .{ "abz5f_cd", "abZ5f_cd" },
        .{ "half", "half" },       .{ "level", "level" },
        .{ "mfactor", "mfactor" }, .{ "mode", "mode" },
        .{ "on", "on" },           .{ "pub", "pubZ" },
        .{ "pubz", "pubZ" },       .{ "vth0", "VTH0" },
        .{ "z5ain", "Z5ain" },     .{ "zin", "Z5ain" },
    };
    const table = params.tableOf(fakes.odd.Model, fakes.odd.Instance);
    try expectKeys(&want, table);
    // The narrow widths, and the three reserved fields, by hand.
    const rows = [_]Row{
        .{ .field = "abZ5f_cd", .kind = .f64, .on = .model, .reserved = false, .given = params.no_given, .default = 1.0 },
        .{ .field = "Z5ain", .kind = .f64, .on = .model, .reserved = false, .given = params.no_given, .default = 2.0 },
        .{ .field = "pubZ", .kind = .f64, .on = .model, .reserved = false, .given = params.no_given, .default = 3.0 },
        .{ .field = "VTH0", .kind = .f64, .on = .model, .reserved = false, .given = params.no_given, .default = 0.5 },
        .{ .field = "level", .kind = .u16, .on = .model, .reserved = false, .given = params.no_given, .default = 7.0 },
        .{ .field = "mode", .kind = .i16, .on = .model, .reserved = false, .given = params.no_given, .default = -3.0 },
        .{ .field = "on", .kind = .bool, .on = .model, .reserved = false, .given = params.no_given, .default = 0.0 },
        .{ .field = "half", .kind = .f32, .on = .model, .reserved = false, .given = params.no_given, .default = 0.25 },
        .{ .field = "flowZ28aZ2ckZ29__retained", .kind = .f64, .on = .model, .reserved = true, .given = params.no_given, .default = 0.0 },
        .{ .field = "temperature__", .kind = .f64, .on = .model, .reserved = true, .given = params.no_given, .default = 300.15 },
        .{ .field = "mfactor", .kind = .f64, .on = .instance, .reserved = false, .given = params.no_given, .default = 1.0 },
        .{ .field = "pb__0", .kind = .f64, .on = .instance, .reserved = true, .given = params.no_given, .default = 0.0 },
    };
    try expectRows(&rows, table);
}

test "each row's offset is where the typed struct keeps the field" {
    // Oracle: address arithmetic on a typed value, not `@offsetOf`.
    const M = fakes.bjt.Model;
    const m: M = .{};
    const table = params.tableOf(M, fakes.bjt.Instance);
    const base = @intFromPtr(&m);
    var checked: usize = 0;
    for (table.params) |p| {
        if (p.on != .model) continue;
        inline for (.{ "typeZ", "subs", "is", "bf", "area", "nom_temp__", "reltol__", "abstol__", "vntol__", "gmin__", "temperature__" }) |name| {
            if (std.mem.eql(u8, p.field, name)) {
                try testing.expectEqual(@intFromPtr(&@field(m, name)) - base, @as(usize, p.offset));
                checked += 1;
            }
        }
    }
    // Eleven scalar Model fields, written out above.
    try testing.expectEqual(@as(usize, 11), checked);
    const inst: fakes.bjt.Instance = .{};
    const last = table.params[table.params.len - 1];
    try testing.expectEqualStrings("mfactor", last.field);
    try testing.expectEqual(@intFromPtr(&inst.mfactor) - @intFromPtr(&inst), @as(usize, last.offset));
}

test "the catalog holds one descriptor per model, in declaration order" {
    // Oracle: the declarations of fakes.models, read off its source.
    const want = [_][]const u8{ "resistor", "bjt", "hicum", "odd", "sparam" };
    try testing.expectEqual(want.len, Cat.count);
    for (want, Cat.descriptors, 0..) |name, d, i| {
        try testing.expectEqualStrings(name, d.name);
        try testing.expectEqualStrings(name, @tagName(@as(Cat.Device, @fromBackingInt(@intCast(i)))));
    }
    try testing.expectEqualStrings("hicum", Cat.get(.hicum).name);
    // Position 2 in the list above.
    try testing.expectEqual(@as(u16, 2), @backingInt(Cat.deviceType(.hicum)));
    try testing.expectEqual(@as(u16, 0), @backingInt(Cat.deviceType(.resistor)));
    try testing.expect(Cat.deviceType(.sparam) != core.DeviceType.unset);
}

test "the bjt descriptor: unknowns, pins, op vars, polarity and host fields" {
    // Oracle: fakes.bjt's source and its select row, transcribed by hand.
    const d = Cat.get(.bjt);
    const unknowns = [_][]const u8{ "c", "b", "e", "s", "ci", "bi", "flowZ28bZ2cbiZ29" };
    try testing.expectEqual(unknowns.len, d.unknowns.len);
    for (unknowns, d.unknowns) |w, got| try testing.expectEqualStrings(w, got);
    try testing.expectEqual(@as(u8, 4), d.num_ports);
    try testing.expectEqual(@as(u8, 4), d.pins_shown);
    try testing.expectEqual(@as(u8, 4), d.pins_required);
    const pins = [_][]const u8{ "c", "b", "e", "s" };
    try testing.expectEqual(pins.len, d.pins().len);
    for (pins, d.pins()) |w, got| try testing.expectEqualStrings(w, got);
    const op_vars = [_][]const u8{ "ic", "ib", "gm" };
    try testing.expectEqual(op_vars.len, d.op_vars.len);
    for (op_vars, d.op_vars) |w, got| try testing.expectEqualStrings(w, got);
    try testing.expectEqualStrings("gummel_poon", d.family);
    try testing.expectEqualStrings("", d.primitive);
    try testing.expectEqual(descriptor.Polarity.bjt, d.polarity);
    try testing.expectEqualStrings("typeZ", d.table.params[@backingInt(d.polarity_param)].field);
    // The five simulator-parameter fields the fake declares, and no mask.
    inline for (.{ .{ d.host.nom_temp, "nom_temp__" }, .{ d.host.reltol, "reltol__" }, .{ d.host.abstol, "abstol__" }, .{ d.host.vntol, "vntol__" }, .{ d.host.gmin, "gmin__" } }) |pair|
        try testing.expectEqualStrings(pair[1], d.table.params[@backingInt(pair[0])].field);
    try testing.expectEqual(params.ParamId.none, d.host.port_connected);
    try testing.expectEqual(@as(?descriptor.PrepareFn, null), d.prepare);
    try testing.expectEqual(@as(usize, 0), d.host_keys.len);
}

test "the other descriptors: selection names, pin counts, mask, prepare" {
    // Oracle: fakes.rows and the fake models' source, by hand.
    const r = Cat.get(.resistor);
    try testing.expectEqualStrings("resistor", r.primitive);
    try testing.expectEqualStrings("resistor", r.family);
    try testing.expectEqual(descriptor.Polarity.none, r.polarity);
    try testing.expectEqual(params.ParamId.none, r.polarity_param);
    try testing.expectEqual(@as(usize, 0), r.op_vars.len);
    try testing.expectEqualStrings("nom_temp__", r.table.params[@backingInt(r.host.nom_temp)].field);
    try testing.expectEqual(params.ParamId.none, r.host.gmin);

    const h = Cat.get(.hicum);
    try testing.expectEqual(@as(u8, 5), h.num_ports);
    try testing.expectEqual(@as(u8, 5), h.pins_shown);
    try testing.expectEqual(@as(u8, 3), h.pins_required);
    try testing.expectEqualStrings("TYPE", h.table.params[@backingInt(h.polarity_param)].field);
    try testing.expectEqualStrings("port_connected__", h.table.params[@backingInt(h.host.port_connected)].field);
    try testing.expectEqual(params.ParamId.none, h.host.nom_temp);

    const o = Cat.get(.odd);
    try testing.expectEqualStrings("", o.family);
    try testing.expectEqualStrings("", o.primitive);
    try testing.expectEqual(descriptor.Polarity.np, o.polarity);
    try testing.expectEqualStrings("mode", o.table.params[@backingInt(o.polarity_param)].field);

    const s = Cat.get(.sparam);
    try testing.expectEqual(@as(u8, 2), s.pins_shown);
    try testing.expectEqual(@as(u8, 1), s.pins_required);
    try testing.expect(s.prepare != null);
    const host_keys = [_][]const u8{ "n", "tstonefile" };
    try testing.expectEqual(host_keys.len, s.host_keys.len);
    for (host_keys, s.host_keys) |w, got| try testing.expectEqualStrings(w, got);
}

test "a descriptor's getter returns that model's vtable" {
    // Oracle: the name and blob sizes fakes.vtableOf was given.
    const vt: *const fakes.Vt = @ptrCast(@alignCast(Cat.get(.bjt).vtable()));
    try testing.expectEqualStrings("bjt", vt.name);
    try testing.expectEqual(@as(usize, @sizeOf(fakes.bjt.Model)), vt.model_size);
    try testing.expectEqual(@as(u32, 7), vt.n_u);
    const rv: *const fakes.Vt = @ptrCast(@alignCast(Cat.get(.resistor).vtable()));
    try testing.expectEqualStrings("resistor", rv.name);
    try testing.expect(rv.derive != null);
    try testing.expect(vt.derive == null);
}

test "selectError names the first broken rule, and null for rows that fit" {
    // Oracle: the messages in the spec's rule table, typed by hand.
    const S = descriptor.Select;
    const two = struct {
        pub const resistor = fakes.resistor;
        pub const bjt = fakes.bjt;
    };
    const good = [_]S{ .{ .model = "resistor", .primitive = "resistor" }, .{ .model = "bjt", .family = "gummel_poon", .polarity = .bjt, .polarity_key = "type" } };
    try testing.expectEqual(@as(?[]const u8, null), comptime descriptor.selectError(two, &good));
    try testing.expectEqual(@as(?[]const u8, null), comptime descriptor.selectError(fakes.models, &fakes.rows));

    const Case = struct { rows: []const S, message: []const u8 };
    const cases = [_]Case{
        .{ .rows = &.{.{ .model = "resistor" }}, .message = "select: model 'bjt' has no row" },
        .{ .rows = &.{ .{ .model = "resistor" }, .{ .model = "bjt" }, .{ .model = "diode" } }, .message = "select: no model named 'diode'" },
        .{ .rows = &.{ .{ .model = "resistor" }, .{ .model = "resistor" }, .{ .model = "bjt" } }, .message = "select: two rows for model 'resistor'" },
        .{ .rows = &.{ .{ .model = "resistor", .family = "x" }, .{ .model = "bjt", .family = "x" } }, .message = "select: family 'x' selects two models" },
        .{ .rows = &.{ .{ .model = "resistor", .primitive = "y" }, .{ .model = "bjt", .primitive = "y" } }, .message = "select: primitive 'y' selects two models" },
        .{ .rows = &.{ .{ .model = "resistor" }, .{ .model = "bjt", .polarity = .bjt } }, .message = "select: model 'bjt' needs a polarity and a polarity_key together" },
        .{ .rows = &.{ .{ .model = "resistor", .polarity_key = "r" }, .{ .model = "bjt" } }, .message = "select: model 'resistor' needs a polarity and a polarity_key together" },
        .{ .rows = &.{ .{ .model = "resistor", .polarity = .np, .polarity_key = "type" }, .{ .model = "bjt" } }, .message = "select: model 'resistor' has no parameter 'type'" },
        .{ .rows = &.{ .{ .model = "resistor", .polarity = .np, .polarity_key = "temperature__" }, .{ .model = "bjt" } }, .message = "select: model 'resistor' has no parameter 'temperature__'" },
        .{ .rows = &.{ .{ .model = "resistor", .pins_hidden = 3 }, .{ .model = "bjt" } }, .message = "select: model 'resistor' hides more pins than it has ports" },
        .{ .rows = &.{ .{ .model = "resistor" }, .{ .model = "bjt", .pins_hidden = 2, .pins_required = 3 } }, .message = "select: model 'bjt' requires more pins than it shows" },
        .{ .rows = &.{ .{ .model = "resistor", .host_keys = &.{ "n", "a" } }, .{ .model = "bjt" } }, .message = "select: model 'resistor' has host_keys out of order at 'a'" },
        .{ .rows = &.{ .{ .model = "resistor", .host_keys = &.{"n"} }, .{ .model = "bjt" } }, .message = "select: model 'resistor' has host_keys and no prepare step" },
    };
    inline for (cases) |c| {
        const got = comptime descriptor.selectError(two, c.rows);
        try testing.expect(got != null);
        try testing.expectEqualStrings(c.message, got.?);
    }
}
