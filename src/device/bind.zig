//! The parameter binder: card `name=value` pairs in, a device's Model or
//! Instance fields written out. eval.zig compiles it into every device
//! object behind `DeviceVtable.bind_model`/`bind_instance`, so built-in and
//! runtime-loaded devices bind a card identically. VerA's reserved fields
//! (a name ending `__`, such as `temperature__`) are no card keys. A
//! model's alternate spellings (ngspice's IOPR keys) are its own .va's
//! §3.4.7 `aliasparam` fields, so each binds on that model only. Cites
//! ngspice's inpgval.c (integer rounding) and LRM §9.19 `$param_given`.
//!
//! Contents:
//! - `pub const Param = struct`
//! - `pub const Error = error{ UnresolvedParameter, NonFiniteParameter, ParameterOutOfRange }`
//! - `pub const BindStatus = enum(u8)` (`fromLocal`, `unwrap`)
//! - `pub fn apply(target: anytype, params: []const Param) BindStatus`
//! - `pub fn markKnown(comptime T: type, params: []const Param, known: []bool) void`
//! - `pub fn markGiven(target: anytype, comptime field: []const u8) void`
//! - `pub fn castField(comptime T: type, value: f64) error{ NonFiniteParameter, ParameterOutOfRange }!T`

const std = @import("std");
const assert = std.debug.assert;

/// One card pair, key lowercased. `value` is null when the netlist value is
/// not a number (an unresolved name or expression): binding that to a known
/// field is an error, naming an unknown field is not.
pub const Param = struct { key: []const u8, value: ?f64 };

/// Every way a pair fails to bind. Fields bound before the failing one keep
/// their new values.
pub const Error = error{
    /// The pair names a field but carries no number (`Param.value` null).
    UnresolvedParameter,
    /// The value is NaN or infinite.
    NonFiniteParameter,
    /// The value does not fit the field's type (`castField`).
    ParameterOutOfRange,
};

/// Binding outcome, as a plain enum so it can cross the object boundary.
pub const BindStatus = enum(u8) {
    ok,
    unresolved_parameter,
    non_finite_parameter,
    parameter_out_of_range,

    /// Encodes this compilation's error for the trip across the object
    /// boundary.
    pub fn fromLocal(result: Error!void) BindStatus {
        result catch |err| return switch (err) {
            error.UnresolvedParameter => .unresolved_parameter,
            error.NonFiniteParameter => .non_finite_parameter,
            error.ParameterOutOfRange => .parameter_out_of_range,
        };
        return .ok;
    }

    /// Converts back to the caller's own error values.
    pub fn unwrap(self: BindStatus) Error!void {
        return switch (self) {
            .ok => {},
            .unresolved_parameter => error.UnresolvedParameter,
            .non_finite_parameter => error.NonFiniteParameter,
            .parameter_out_of_range => error.ParameterOutOfRange,
        };
    }
};

/// `firstPairs` slot of a key no pair names.
const absent = std.math.maxInt(u32);

/// The five §9.15 `$simparam` fields. The host writes them by key on a
/// runtime-loaded module (frontend `net_dyn.zig`), after the card, so they
/// stay keys and a card's value for one never survives.
const host_keys = [_][]const u8{ "nom_temp__", "reltol__", "abstol__", "vntol__", "gmin__" };

comptime {
    // Each exception sits in the namespace it is an exception to.
    for (host_keys) |key| assert(std.mem.endsWith(u8, key, "__"));
}

/// The binder before `Keys`: every field scans every pair. Kept as the
/// oracle the differential test checks `apply` and `markKnown` against.
const linear = struct {
    fn apply(target: anytype, params: []const Param) BindStatus {
        return .fromLocal(bindAll(target, params));
    }

    fn bindAll(target: anytype, params: []const Param) Error!void {
        const info = @typeInfo(@TypeOf(target.*)).@"struct";
        inline for (info.field_names, info.field_types) |field_name, field_type| {
            if (comptime bindable(field_name, field_type)) {
                if (try firstNumber(params, comptime lowered(field_name))) |num| {
                    @field(target.*, field_name) = try castField(field_type, num);
                    markGiven(target, field_name);
                } else {
                    inline for (comptime aliasesOf(field_name)) |alias| {
                        if (try firstNumber(params, alias)) |num| {
                            @field(target.*, field_name) = try castField(field_type, num);
                            markGiven(target, field_name);
                        }
                    }
                }
            }
        }
    }

    fn markKnown(comptime T: type, params: []const Param, known: []bool) void {
        const info = @typeInfo(T).@"struct";
        inline for (info.field_names, info.field_types) |field_name, field_type| {
            if (comptime bindable(field_name, field_type)) {
                markKey(params, comptime lowered(field_name), known);
                inline for (comptime aliasesOf(field_name)) |alias| markKey(params, alias, known);
            }
        }
    }

    fn markKey(params: []const Param, key: []const u8, known: []bool) void {
        for (params, known) |p, *hit| if (std.mem.eql(u8, p.key, key)) {
            hit.* = true;
        };
    }

    fn firstNumber(params: []const Param, key: []const u8) Error!?f64 {
        for (params) |p| if (std.mem.eql(u8, p.key, key)) {
            const value = p.value orelse return error.UnresolvedParameter;
            if (!std.math.isFinite(value)) return error.NonFiniteParameter;
            return value;
        };
        return null;
    }
};

/// Binds `params` onto every scalar field of `target.*` a card may name
/// (VerA's reserved fields, such as `temperature__`, are not keys: a pair
/// naming one is ignored like any unknown key). A field takes the
/// first pair whose key is its lowercased name; only when there is none
/// does its VA spelling apply (`aliasesOf`, a VerA escape). Keys matching
/// no field are ignored. On error, fields
/// bound before the failing one keep their new values. Cost: one binary
/// search per pair, then one probe per field.
pub fn apply(target: anytype, params: []const Param) BindStatus {
    return .fromLocal(applyKv(target, params));
}

/// Sets `known[i]` for every `params[i]` whose key `apply` would bind on a
/// `T`: a scalar field's lowercased name or one of its `aliasesOf`, never a
/// reserved field's. Entries already set stay set. Asserts that `known` is parallel to `params`.
pub fn markKnown(comptime T: type, params: []const Param, known: []bool) void {
    assert(known.len == params.len);
    const keys = Keys(T).table;
    for (params, known) |p, *hit| {
        if (slotOf(keys, p.key) != null) hit.* = true;
    }
}

/// Marks `field` given for LRM §9.19 `$param_given`: VerA's `setGiven` (one
/// `given__` bitset; a name without a bit is a no-op), or a hand-written
/// type's `<field>__given` flag. Without it a bound value still takes the
/// model's defaulted branch (bsim3's derived k1/k2/vth0 defaults, mos1's
/// NSUB rules).
pub fn markGiven(target: anytype, comptime field: []const u8) void {
    const T = @TypeOf(target.*);
    if (comptime @hasDecl(T, "setGiven")) {
        target.setGiven(field);
    } else if (comptime @hasField(T, field ++ "__given")) {
        @field(target.*, field ++ "__given") = true;
    }
}

/// Converts a card value to field type `T`. Integers round half up and must
/// land in range, floats must stay finite after narrowing, and bools are
/// `value != 0`. Fails with `NonFiniteParameter` on NaN or infinity and
/// `ParameterOutOfRange` when the value does not fit `T`.
pub fn castField(comptime T: type, value: f64) error{ NonFiniteParameter, ParameterOutOfRange }!T {
    if (!std.math.isFinite(value)) return error.NonFiniteParameter;
    return switch (@typeInfo(T)) {
        .float => blk: {
            const converted: T = @floatCast(value);
            if (!std.math.isFinite(converted)) return error.ParameterOutOfRange;
            break :blk converted;
        },
        .int => |info| blk: {
            // A power-of-two bound is exact in f64; maxInt(i64) is not.
            const upper: f64 = comptime std.math.pow(f64, 2, info.bits - @intFromBool(info.signedness == .signed));
            const lower: f64 = if (info.signedness == .signed) -upper else 0;
            // Rounds half up like ngspice inpgval.c:31 (`floor(0.5 + x)`): PDK
            // cards write integer parameters as reals (IHP's `level = 103.60`).
            const rounded = @floor(0.5 + value);
            if (rounded < lower or rounded >= upper) return error.ParameterOutOfRange;
            break :blk @intFromFloat(rounded);
        },
        .bool => value != 0,
        else => @compileError("unsupported numeric field type"), // else: binding a non-numeric field is a compile error by design
    };
}

// ---- private ----

fn applyKv(target: anytype, params: []const Param) Error!void {
    const T = @TypeOf(target.*);
    // BSIMSOI's Model has ~1600 fields, each lowered and alias-resolved at
    // comptime.
    @setEvalBranchQuota(1_000_000);
    const keys = Keys(T).table;
    const first = firstPairs(keys, params);
    const info = @typeInfo(T).@"struct";
    inline for (info.field_names, info.field_types) |field_name, field_type| {
        if (comptime bindable(field_name, field_type)) {
            if (try number(params, first[comptime slot(keys, lowered(field_name))])) |num| {
                @field(target.*, field_name) = try castField(field_type, num);
                markGiven(target, field_name);
            } else {
                inline for (comptime aliasesOf(field_name)) |alias| {
                    if (try number(params, first[comptime slot(keys, alias)])) |num| {
                        @field(target.*, field_name) = try castField(field_type, num);
                        markGiven(target, field_name);
                    }
                }
            }
        }
    }
}

/// The keys `apply` binds on a `T`, sorted and unique: every `bindable`
/// field's lowercased name and its `aliasesOf`. A key's index is its `firstPairs`
/// slot.
fn Keys(comptime T: type) type {
    return struct {
        const table: []const []const u8 = blk: {
            @setEvalBranchQuota(10_000_000);
            const info = @typeInfo(T).@"struct";
            var n: usize = 0;
            for (info.field_names, info.field_types) |name, ty| {
                if (bindable(name, ty)) n += 1 + aliasesOf(name).len;
            }
            var all: [n][]const u8 = undefined;
            var i: usize = 0;
            for (info.field_names, info.field_types) |name, ty| {
                if (!bindable(name, ty)) continue;
                all[i] = lowered(name);
                i += 1;
                for (aliasesOf(name)) |alias| {
                    all[i] = alias;
                    i += 1;
                }
            }
            std.mem.sortUnstable([]const u8, &all, {}, keyLess);
            var unique: usize = 0;
            for (all) |key| {
                // Keys are never empty: "" would bind nothing anyway.
                assert(key.len > 0);
                if (unique > 0 and std.mem.eql(u8, all[unique - 1], key)) continue;
                all[unique] = key;
                unique += 1;
            }
            const frozen = all;
            break :blk frozen[0..unique];
        };
    };
}

/// For each of `keys`, the index of the first pair keyed so, or `absent`.
/// One binary search per pair, so a card costs O(pairs), not O(fields).
fn firstPairs(comptime keys: []const []const u8, params: []const Param) [keys.len]u32 {
    assert(params.len < absent);
    var first: [keys.len]u32 = @splat(absent);
    if (keys.len == 0) return first;
    for (params, 0..) |p, i| if (slotOf(keys, p.key)) |k| {
        if (first[k] == absent) first[k] = @intCast(i);
    };
    return first;
}

/// The value of `params[index]`, or null when `index` is `absent`. Errors
/// rather than letting a recognized field fall back to its default.
fn number(params: []const Param, index: u32) Error!?f64 {
    if (index == absent) return null;
    assert(index < params.len);
    const value = params[index].value orelse return error.UnresolvedParameter;
    if (!std.math.isFinite(value)) return error.NonFiniteParameter;
    return value;
}

fn keyLess(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

fn keyOrder(key: []const u8, item: []const u8) std.math.Order {
    return std.mem.order(u8, key, item);
}

/// The index of `key` in the sorted `keys`, or null.
fn slotOf(keys: []const []const u8, key: []const u8) ?usize {
    return std.sort.binarySearch([]const u8, keys, key, keyOrder);
}

/// `slotOf` for a key `Keys` is known to hold.
fn slot(comptime keys: []const []const u8, comptime key: []const u8) usize {
    return comptime slotOf(keys, key).?;
}

/// `s` lowercased: card keys are lowercased at parse, VA fields keep their
/// spec spelling (BSIMSOI `VTH0`).
fn lowered(comptime s: []const u8) []const u8 {
    comptime {
        var buf: [s.len]u8 = undefined;
        for (s, &buf) |c, *o| o.* = std.ascii.toLower(c);
        const frozen = buf;
        return &frozen;
    }
}

fn isScalar(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .float, .int, .bool => true,
        else => false, // else: every other type is a non-scalar field
    };
}

/// Whether a card may name field `field` of type `T`: a scalar outside
/// VerA's own namespace. A name ending `__` (`temperature__`,
/// `port_connected__`), a retention flag ending `__retained` and the setup
/// latch `su_ok` are VerA's and the host's; `host_keys` are the exception.
fn bindable(comptime field: []const u8, comptime T: type) bool {
    assert(field.len > 0);
    if (!isScalar(T)) return false;
    for (host_keys) |key| {
        if (std.mem.eql(u8, field, key)) return true;
    }
    return !(std.mem.endsWith(u8, field, "__") or std.mem.endsWith(u8, field, "__retained") or
        std.mem.eql(u8, field, "su_ok"));
}

/// The keys `field` accepts besides its own name: the VA name behind a
/// VerA escape, or none.
fn aliasesOf(comptime field: []const u8) []const []const u8 {
    comptime {
        const va = escaped(field) orelse return &.{};
        const one = [_][]const u8{va};
        return &one;
    }
}

/// The lowercased VA name behind a VerA-sanitized field, or null when VerA
/// left the name alone. VerA appends `Z` to a Zig primitive or keyword
/// (`u0`, `type`, `pub`) and writes a literal `Z` and a leading, trailing or
/// doubled `_` as `Z<hex><hex>` (`ab__cd` is `abZ5f_cd`, `Zin` is `Z5ain`).
fn escaped(comptime field: []const u8) ?[]const u8 {
    if (field.len >= 2 and field[field.len - 1] == 'Z') {
        const stem = field[0 .. field.len - 1];
        if (std.zig.primitives.isPrimitive(stem) or std.zig.Token.getKeyword(stem) != null) return stem;
    }
    var out: [field.len]u8 = undefined;
    var n: usize = 0;
    var i: usize = 0;
    while (i < field.len) : (n += 1) {
        const hex: ?u8 = if (field[i] == 'Z' and i + 2 < field.len)
            std.fmt.parseInt(u8, field[i + 1 .. i + 3], 16) catch null
        else
            null;
        out[n] = std.ascii.toLower(hex orelse field[i]);
        i += if (hex == null) 1 else 3;
    }
    if (n == field.len) return null;
    const frozen = out;
    return frozen[0..n];
}

test "markGiven sets VerA's given__ bit through setGiven" {
    // VerA's emitted shape (codegen `emitGiven`).
    const M = struct {
        cjo: f64 = 0,
        vt0: f64 = 0,
        given__: std.StaticBitSet(1) = .empty,
        pub const given_params = [_][]const u8{"cjo"};
        pub fn setGiven(model: *@This(), name: []const u8) void {
            for (given_params, 0..) |n, k| if (std.mem.eql(u8, n, name)) model.given__.set(k);
        }
    };
    var m: M = .{};
    try apply(&m, &.{ .{ .key = "cjo", .value = 4 }, .{ .key = "vt0", .value = 1 } }).unwrap();
    try std.testing.expect(m.given__.isSet(0));
    try std.testing.expectEqual(@as(usize, 1), m.given__.count());
}

test "VerA escapes bind under the VA name; ordinary trailing Z does not" {
    const M = struct { u0Z: f64 = 0, typeZ: i64 = 1, pubZ: f64 = 0, RZ: f64 = 0, abZ5f_cd: f64 = 0, Z5ain: f64 = 0 };
    var m: M = .{};
    try apply(&m, &.{
        .{ .key = "u0", .value = 400 },   .{ .key = "type", .value = -1 },
        .{ .key = "pub", .value = 2 },    .{ .key = "r", .value = 5 },
        .{ .key = "ab__cd", .value = 3 }, .{ .key = "zin", .value = 50 },
    }).unwrap();
    try std.testing.expectEqual(M{ .u0Z = 400, .typeZ = -1, .pubZ = 2, .RZ = 0, .abZ5f_cd = 3, .Z5ain = 50 }, m);
}

test "first pair wins; another model's spelling binds nothing" {
    // vt0, cj and cj0 are aliasparams of mos1.va and diode.va, not of this
    // type: before they moved there, a shared table bound them on every
    // model with a vto or cjo field (VDMOS's cj0 and pb, which ngspice's
    // vdmos.c calls unrecognized).
    const M = struct { vto: f64 = 0, cjo: f64 = 0, cjo__given: bool = false };
    var m: M = .{};
    try apply(&m, &.{
        .{ .key = "vt0", .value = 9 }, .{ .key = "vto", .value = 1 }, .{ .key = "vto", .value = 2 },
        .{ .key = "cj", .value = 4 },  .{ .key = "cj0", .value = 3 },
    }).unwrap();
    try std.testing.expectEqual(M{ .vto = 1 }, m);
    try std.testing.expectEqual(BindStatus.unresolved_parameter, apply(&m, &.{.{ .key = "vto", .value = null }}));
    try std.testing.expectEqual(BindStatus.ok, apply(&m, &.{ .{ .key = "unknown", .value = null }, .{ .key = "", .value = null } }));
}

test castField {
    const cast = castField;
    try std.testing.expectEqual(@as(i32, 3), try cast(i32, 2.5));
    try std.testing.expectEqual(@as(i32, -2), try cast(i32, -2.5));
    try std.testing.expectEqual(@as(i32, 104), try cast(i32, 103.6));
    try std.testing.expectEqual(@as(u8, 255), try cast(u8, 255.4));
    try std.testing.expectError(error.ParameterOutOfRange, cast(u8, 255.5));
    try std.testing.expectEqual(@as(u8, 0), try cast(u8, -0.5));
    try std.testing.expectError(error.ParameterOutOfRange, cast(u8, -0.6));
    try std.testing.expectEqual(@as(i8, -128), try cast(i8, -128.5));
    try std.testing.expectError(error.ParameterOutOfRange, cast(i8, 127.5));
    // The i64/u64 bounds are powers of two, exact in f64.
    try std.testing.expectEqual(@as(i64, std.math.minInt(i64)), try cast(i64, -0x1p63));
    try std.testing.expectError(error.ParameterOutOfRange, cast(i64, 0x1p63));
    try std.testing.expectError(error.ParameterOutOfRange, cast(u64, 0x1p64));
    try std.testing.expectEqual(@as(u64, 0xffff_ffff_ffff_f800), try cast(u64, 0x1.fffffffffffffp63));
    try std.testing.expectError(error.ParameterOutOfRange, cast(f32, 1e39));
    try std.testing.expectEqual(@as(f32, 0), try cast(f32, 1e-50));
    try std.testing.expectEqual(true, try cast(bool, 0.5));
    try std.testing.expectEqual(false, try cast(bool, -0.0));
    inline for (.{ f64, f32, i32, u8, bool }) |T| {
        try std.testing.expectError(error.NonFiniteParameter, cast(T, std.math.nan(f64)));
        try std.testing.expectError(error.NonFiniteParameter, cast(T, -std.math.inf(f64)));
    }
}

test "apply: errors by status, earlier fields keep their new values" {
    const M = struct { a: f64 = 0, b: u8 = 0, c: f64 = 0, noisy: bool = true, noisy__given: bool = false };
    var m: M = .{};
    // Fields bind in declaration order: `a` lands before `b` fails.
    try std.testing.expectEqual(BindStatus.parameter_out_of_range, apply(&m, &.{ .{ .key = "b", .value = 300 }, .{ .key = "a", .value = 1 } }));
    try std.testing.expectEqual(@as(f64, 1), m.a);
    try std.testing.expectEqual(BindStatus.non_finite_parameter, apply(&m, &.{.{ .key = "c", .value = std.math.inf(f64) }}));
    // An unresolved value is as fatal on a bool field.
    try std.testing.expectEqual(BindStatus.unresolved_parameter, apply(&m, &.{.{ .key = "noisy", .value = null }}));
    try std.testing.expectEqual(BindStatus.ok, apply(&m, &.{.{ .key = "noisy", .value = 0 }}));
    try std.testing.expectEqual(M{ .a = 1, .noisy = false, .noisy__given = true }, m);
    try std.testing.expectEqual(BindStatus.ok, apply(&m, &.{}));
}

test markKnown {
    // `vt0` is mos1.va's aliasparam, not this type's; `u0` is the VA name
    // behind the escaped `u0Z`.
    const T = struct { vto: f64 = 0, u0Z: f64 = 0, w: f64 = 0, list: [2]f64 = .{ 0, 0 } };
    const params = [_]Param{ .{ .key = "vt0", .value = 1 }, .{ .key = "u0", .value = 1 }, .{ .key = "ww", .value = 1 }, .{ .key = "w", .value = 1 }, .{ .key = "list", .value = 1 } };
    var known: [params.len]bool = @splat(false);
    markKnown(T, &params, &known);
    try std.testing.expectEqual([_]bool{ false, true, false, true, false }, known);
}

test BindStatus {
    inline for (@typeInfo(BindStatus).@"enum".field_names) |name| {
        const status = @field(BindStatus, name);
        try std.testing.expectEqual(status, BindStatus.fromLocal(status.unwrap()));
        if (status.unwrap()) |_| {
            try std.testing.expectEqual(BindStatus.ok, status);
        } else |err| {
            try std.testing.expect(status != .ok);
            try std.testing.expectEqual(status, switch (err) {
                error.UnresolvedParameter => BindStatus.unresolved_parameter,
                error.NonFiniteParameter => BindStatus.non_finite_parameter,
                error.ParameterOutOfRange => BindStatus.parameter_out_of_range,
            });
        }
    }
}

test "apply and markKnown match the linear-scan oracle on random cards" {
    // Other models' aliasparam spellings (`vt0`, `cj0`, `noise`) beside the
    // fields they alias there, VerA escapes, a mixed-case field, a narrow
    // int, a non-scalar field.
    const M = struct {
        vt0: f64 = 0,
        vto: f64 = 0,
        vto__given: bool = false,
        cjo: f64 = 0,
        cjo__given: bool = false,
        noisy: bool = true,
        u0Z: f64 = 0,
        typeZ: i64 = 1,
        abZ5f_cd: f64 = 0,
        VTH0: f64 = 0,
        b: u8 = 0,
        list: [2]f64 = .{ 0, 0 },
    };
    const key_pool = [_][]const u8{
        "vt0",  "vto",        "cjo",  "cj0",  "cj", "noisy",  "noise",    "u0",      "u0z",
        "type", "typez",      "vth0", "VTH0", "b",  "ab__cd", "abz5f_cd", "unknown", "",
        "list", "vto__given",
    };
    const inf = std.math.inf(f64);
    const value_pool = [_]?f64{ 1, -2.5, 0, 300, 0.5, 1e300, null, std.math.nan(f64), inf, -inf };
    var prng: std.Random.DefaultPrng = .init(0x5eed);
    const random = prng.random();
    var params: [12]Param = undefined;
    for (0..20_000) |_| {
        const card = params[0..random.uintLessThan(usize, params.len + 1)];
        for (card) |*p| p.* = .{
            .key = key_pool[random.uintLessThan(usize, key_pool.len)],
            .value = value_pool[random.uintLessThan(usize, value_pool.len)],
        };
        var got: M = .{};
        var want: M = .{};
        try std.testing.expectEqual(linear.apply(&want, card), apply(&got, card));
        try std.testing.expectEqual(want, got);
        var known_got: [params.len]bool = @splat(false);
        var known_want: [params.len]bool = @splat(false);
        markKnown(M, card, known_got[0..card.len]);
        linear.markKnown(M, card, known_want[0..card.len]);
        try std.testing.expectEqual(known_want, known_got);
    }
}

test "the first pair for a key decides, even when it is null or non-finite" {
    const M = struct { b: u8 = 0, b__given: bool = false };
    var m: M = .{};
    try std.testing.expectEqual(BindStatus.ok, apply(&m, &.{ .{ .key = "b", .value = 1 }, .{ .key = "b", .value = null } }));
    try std.testing.expectEqual(M{ .b = 1, .b__given = true }, m);
    try std.testing.expectEqual(BindStatus.unresolved_parameter, apply(&m, &.{ .{ .key = "b", .value = null }, .{ .key = "b", .value = 2 } }));
    try std.testing.expectEqual(BindStatus.non_finite_parameter, apply(&m, &.{ .{ .key = "b", .value = std.math.nan(f64) }, .{ .key = "b", .value = 2 } }));
    try std.testing.expectEqual(M{ .b = 1, .b__given = true }, m);
}

test "a VA spelling is probed only when the field's own key is absent" {
    const M = struct { u0Z: f64 = 0 };
    var m: M = .{};
    // `u0z` binds first, so the escape's `u0` is never probed: its null is
    // harmless. Alone, the null fails.
    try std.testing.expectEqual(BindStatus.ok, apply(&m, &.{ .{ .key = "u0", .value = null }, .{ .key = "u0z", .value = 7 } }));
    try std.testing.expectEqual(M{ .u0Z = 7 }, m);
    try std.testing.expectEqual(BindStatus.unresolved_parameter, apply(&m, &.{.{ .key = "u0", .value = null }}));
}

test "absent keys leave defaults; card keys match lowercased names exactly" {
    const M = struct { VTH0: f64 = 0.5, VTH0__given: bool = false, w: f64 = 1 };
    var m: M = .{};
    // Callers lowercase card keys; an uppercase key names nothing.
    const params = [_]Param{ .{ .key = "VTH0", .value = 9 }, .{ .key = "x", .value = 1 } };
    try std.testing.expectEqual(BindStatus.ok, apply(&m, &params));
    try std.testing.expectEqual(M{}, m);
    var known: [params.len]bool = @splat(false);
    markKnown(M, &params, &known);
    try std.testing.expectEqual([_]bool{ false, false }, known);
    try std.testing.expectEqual(BindStatus.ok, apply(&m, &.{.{ .key = "vth0", .value = 0.7 }}));
    try std.testing.expectEqual(M{ .VTH0 = 0.7, .VTH0__given = true }, m);
}

test "a type without scalar fields binds nothing" {
    const M = struct { list: [2]f64 = .{ 1, 2 } };
    var m: M = .{};
    const params = [_]Param{.{ .key = "list", .value = null }};
    try std.testing.expectEqual(BindStatus.ok, apply(&m, &params));
    try std.testing.expectEqual(BindStatus.ok, apply(&m, &.{}));
    var known: [1]bool = .{false};
    markKnown(M, &params, &known);
    try std.testing.expect(!known[0]);
}

test "VerA's reserved fields are no card keys: apply binds none and markKnown knows none" {
    // Regression (D1), confirmed on the binary: `r1 a 0 1k tc1=1e-3
    // temperature__=400.15` ran the resistor at 127 degC (-0.909 mA for
    // -1 mA); ngspice 44.2 stops with "unknown parameter (temperature__)".
    // Oracle: VerA's naming rule applied by hand to this struct: five
    // reserved fields, and two a card may name (`a__b` only holds `__`).
    const M = struct {
        r: f64 = 1000,
        temperature__: f64 = 300.15,
        port_connected__: u64 = std.math.maxInt(u64),
        source_scale__: f64 = 1,
        flowZ28aZ2ckZ29__retained: f64 = 0,
        su_ok: bool = false,
        a__b: f64 = 0,
    };
    var m: M = .{};
    const card = [_]Param{
        .{ .key = "temperature__", .value = 400.15 }, .{ .key = "port_connected__", .value = 3 },
        .{ .key = "source_scale__", .value = 0.5 },   .{ .key = "flowz28az2ckz29__retained", .value = 1 },
        .{ .key = "su_ok", .value = 1 },              .{ .key = "r", .value = 2000 },
        .{ .key = "a__b", .value = 7 },
    };
    try apply(&m, &card).unwrap();
    try std.testing.expectEqual(M{ .r = 2000, .a__b = 7 }, m);
    var known: [card.len]bool = @splat(false);
    markKnown(M, &card, &known);
    try std.testing.expectEqualSlices(bool, &.{ false, false, false, false, false, true, true }, &known);
    // A reserved key that carries no number is ignored like any unknown key.
    try apply(&m, &.{.{ .key = "temperature__", .value = null }}).unwrap();
}

test "KNOWN GAP D1-simparam: a card can still name the five $simparam host fields" {
    // The host writes these five by key on a runtime-loaded module
    // (src/frontend/Circuit/net_dyn.zig:77-81), after the card, so a card's
    // value for one never survives; but the card is not refused. The gap
    // closes when the host writes them by offset (the catalog binder): then
    // expect five `false` here and drop KNOWN GAP from the name.
    const M = struct { nom_temp__: f64 = 27, reltol__: f64 = 1e-3, abstol__: f64 = 1e-12, vntol__: f64 = 1e-6, gmin__: f64 = 1e-12 };
    const card = [_]Param{
        .{ .key = "nom_temp__", .value = null }, .{ .key = "reltol__", .value = null },
        .{ .key = "abstol__", .value = null },   .{ .key = "vntol__", .value = null },
        .{ .key = "gmin__", .value = null },
    };
    var known: [card.len]bool = @splat(false);
    markKnown(M, &card, &known);
    try std.testing.expectEqualSlices(bool, &.{ true, true, true, true, true }, &known);
}
