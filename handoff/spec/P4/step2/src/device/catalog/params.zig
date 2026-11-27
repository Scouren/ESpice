//! The parameter table of one device type: its generated `Model` and
//! `Instance` structs in, one `Param` row per scalar field and one sorted
//! `Key` row per card spelling out. The row's index is the parameter's
//! ordinal (`ParamId`), which the device module owns. A table is data: the
//! same rows serve a built-in (built here by reflection) and a runtime-loaded
//! module (built by hand from what its vtable will export).
//! Cites VerA 0.23.0's name escaping (`src/device/bind.zig` `escaped`),
//! ngspice's inpgval.c:31 for integer rounding, and LRM §9.19 for the
//! `$param_given` bit.
//!
//! Contents:
//! - `pub const ParamId` (`core.design.ParamId`)
//! - `pub const Kind = enum(u8)`, `pub const Owner = enum(u8)`
//! - `pub const no_given: u16`
//! - `pub const Flags = packed struct(u8)`
//! - `pub const Param = struct`, `pub const Key = struct`
//! - `pub const Table = struct` (`find`, `at`, `byField`)
//! - `pub fn kindOf(comptime T: type) ?Kind`
//! - `pub fn isReserved(on: Owner, field: []const u8) bool`
//! - `pub fn tableOf(comptime Model: type, comptime Instance: type) *const Table`
//! - `pub fn paramId(comptime Model: type, comptime Instance: type, comptime key: []const u8) ParamId`
//! - `pub const WriteError = error{ NonFiniteParameter, ParameterOutOfRange }`
//! - `pub fn write(blob: []u8, p: *const Param, value: f64) WriteError!void`
//! - `pub fn read(blob: []const u8, p: *const Param) f64`
//! - `pub fn writeList(blob: []u8, table: *const Table, id: ParamId, values: []const f64) WriteError!void`
//! - `pub fn writeListScalar(blob: []u8, table: *const Table, id: ParamId, values: []const f64) WriteError!void`

const std = @import("std");
const assert = std.debug.assert;
const core = @import("core");
const finite = @import("finite.zig");

/// A parameter's ordinal in its device type's `Table.params`, or past the
/// last field for a host setting (`Descriptor.resolve`): the contract's own
/// type (spec A2), so a `Design.param` row is a binder write with no copy.
/// u16, `none` at 65535: BSIMSOI's Model, the largest, has about 1,600
/// scalar fields.
pub const ParamId = core.design.ParamId;

/// The scalar type of a parameter's field: every type VerA emits for a
/// parameter or a host-written field, and `f32`, `i32`, `u32`, which
/// hand-written test devices use.
pub const Kind = enum(u8) { f64, f32, i64, i32, i16, i8, u64, u32, u16, u8, bool };

/// Which struct a parameter's field belongs to.
pub const Owner = enum(u8) { model, instance };

/// `Param.given` of a parameter with no `$param_given` bit.
pub const no_given: u16 = std.math.maxInt(u16);

/// What a parameter is, beyond its type.
pub const Flags = packed struct(u8) {
    /// A field VerA or the host owns (`isReserved`): it has a row, so the
    /// host can write it by ordinal, and no `Key`, so no card names it.
    reserved: bool = false,
    /// The row starts an array whose elements are all `f64` fields at
    /// consecutive 8-byte offsets: a list write to it is one copy.
    dense: bool = false,
    _: u6 = 0,
};

/// One scalar field of a `Model` or an `Instance`.
pub const Param = struct {
    /// The field's own spelling in the generated struct (`typeZ`, `VTH0`).
    field: []const u8,
    /// The declared default as an f64 (a bool is 0 or 1).
    default: f64,
    /// Byte offset of the field in its struct. u32: a delay line's
    /// Instance is about 2 MB, far below 4 GiB.
    offset: u32,
    /// The parameter's bit in `Model.given__` (its index in
    /// `Model.given_params`), or `no_given`. u16: bit numbers are below
    /// the field count.
    given: u16,
    /// How many consecutive rows, this one first, are the elements of one
    /// array parameter: VerA emits `d[0]`, `d[1]` as the fields `dZ5b0Z5d`,
    /// `dZ5b1Z5d`, in index order. 1 for a scalar and for every element but
    /// the first. u16: an array is shorter than the table.
    span: u16 = 1,
    kind: Kind,
    on: Owner,
    flags: Flags,
};

/// One card spelling of a parameter: the field's lowercased name, or the
/// lowercased Verilog-A name behind VerA's escape.
pub const Key = struct { name: []const u8, param: ParamId };

comptime {
    // Cold rows, read at bind time only; the asserts pin the packing.
    if (@sizeOf(usize) == 8) {
        assert(@sizeOf(Param) == 40);
        assert(@sizeOf(Key) == 24);
    }
    assert(@sizeOf(Flags) == 1);
}

/// A device type's parameters. `params` is in declaration order, the
/// `Model`'s fields first; `keys` is sorted by name, each name once.
pub const Table = struct {
    params: []const Param,
    keys: []const Key,
    /// `@sizeOf(Model)` and `@sizeOf(Instance)` as this compilation sees
    /// them. A linked object's blob is its vtable's size, which can be one
    /// alignment step away: VerA's Debug-only tail field (`su_ok`).
    model_size: u32,
    instance_size: u32,

    /// Returns the ordinal of the parameter a card names `key` (lowercase),
    /// or null: no field answers it, or the field is reserved. Binary
    /// search, O(log keys).
    pub fn find(t: *const Table, key: []const u8) ?ParamId {
        assert(t.params.len < @backingInt(ParamId.none));
        var lo: usize = 0;
        var hi: usize = t.keys.len;
        // Halves the range each turn: at most 17 turns for 65,535 keys.
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            switch (std.mem.order(u8, t.keys[mid].name, key)) {
                .lt => lo = mid + 1,
                .gt => hi = mid,
                .eq => {
                    assert(@backingInt(t.keys[mid].param) < t.params.len);
                    return t.keys[mid].param;
                },
            }
        }
        return null;
    }

    /// Returns the row of parameter `id`. Asserts that `id` is a field's
    /// ordinal (not `none`, not a host setting's).
    pub fn at(t: *const Table, id: ParamId) *const Param {
        assert(id != .none);
        assert(@backingInt(id) < t.params.len);
        return &t.params[@backingInt(id)];
    }

    /// Returns the ordinal of field `field` of struct `on`, reserved fields
    /// included, or `none`. Linear: for building a descriptor, not for
    /// binding a card.
    pub fn byField(t: *const Table, on: Owner, field: []const u8) ParamId {
        assert(field.len > 0);
        assert(t.params.len < @backingInt(ParamId.none));
        for (t.params, 0..) |p, i| {
            if (p.on == on and std.mem.eql(u8, p.field, field)) return @fromBackingInt(@intCast(i));
        }
        return .none;
    }
};

/// Every way `write` refuses a value.
pub const WriteError = error{
    /// The value is NaN or infinite.
    NonFiniteParameter,
    /// The value does not fit the field's type.
    ParameterOutOfRange,
};

/// A key with its first eight bytes as a big-endian integer.
const Ranked = struct { head: u64, key: Key };

/// One element of an array parameter, read off its field name.
const Element = struct { base: []const u8, index: usize };

/// Returns the `Kind` of scalar type `T`, or null for any other type (a
/// bitset, a nested struct, `void`, a slice): such a field is no parameter.
pub fn kindOf(comptime T: type) ?Kind {
    return switch (T) {
        f64 => .f64,
        f32 => .f32,
        i64 => .i64,
        i32 => .i32,
        i16 => .i16,
        i8 => .i8,
        u64 => .u64,
        u32 => .u32,
        u16 => .u16,
        u8 => .u8,
        bool => .bool,
        else => null, // else: not a scalar VerA emits for a parameter
    };
}

/// Returns whether field `field` of struct `on` is VerA's or the host's and
/// not a card parameter. On a `Model`: a name ending `__` (VerA's
/// namespace: `temperature__`, `nom_temp__`, `port_connected__`), a name
/// ending `__retained` (the retention flag `derive` writes), or `su_ok`
/// (the setup latch). On an `Instance`: every field but `mfactor`, the one
/// field the host owns there; the model writes the rest (`bound_step`,
/// `discontinuity_order`, the `pb__0` latches).
pub fn isReserved(on: Owner, field: []const u8) bool {
    assert(field.len > 0);
    const reserved = switch (on) {
        .model => std.mem.endsWith(u8, field, "__") or
            std.mem.endsWith(u8, field, "__retained") or
            std.mem.eql(u8, field, "su_ok"),
        .instance => !std.mem.eql(u8, field, "mfactor"),
    };
    if (std.mem.eql(u8, field, "su_ok")) assert(reserved);
    return reserved;
}

/// Returns the parameter table of a device type whose structs are `Model`
/// and `Instance`, built at comptime and valid for the life of the program.
/// A compile error when two fields answer one card key.
pub fn tableOf(comptime Model: type, comptime Instance: type) *const Table {
    comptime {
        assert(@typeInfo(Model) == .@"struct");
        assert(@typeInfo(Instance) == .@"struct");
    }
    const Built = struct {
        const table: Table = build(Model, Instance);
    };
    return &Built.table;
}

/// Returns the ordinal a card key `key` names on the device type whose
/// structs are `Model` and `Instance`; a compile error when no parameter
/// answers it.
pub fn paramId(comptime Model: type, comptime Instance: type, comptime key: []const u8) ParamId {
    comptime {
        assert(key.len > 0);
        const id = tableOf(Model, Instance).find(key) orelse
            @compileError("catalog: " ++ @typeName(Model) ++ " has no parameter '" ++ key ++ "'");
        assert(id != .none);
        return id;
    }
}

/// Writes `value` into the field `p` describes inside `blob`, which holds
/// one `Model` or `Instance`. A float narrows and must stay finite; an
/// integer rounds half up (ngspice inpgval.c:31, `floor(0.5 + x)`) and must
/// land in range; a bool is `value != 0`. On error `blob` is unchanged.
/// Asserts that the field lies inside `blob`.
pub fn write(blob: []u8, p: *const Param, value: f64) WriteError!void {
    assert(p.offset < blob.len);
    if (!std.math.isFinite(value)) return error.NonFiniteParameter;
    switch (p.kind) {
        inline else => |k| {
            const T = TypeOf(k);
            assert(@as(usize, p.offset) + @sizeOf(T) <= blob.len);
            const v: T = try cast(T, value);
            std.mem.bytesAsValue(T, blob[p.offset..][0..@sizeOf(T)]).* = v;
        },
    }
}

/// Returns the field `p` describes inside `blob` as an f64 (a bool as 0 or
/// 1). Asserts that the field lies inside `blob`.
pub fn read(blob: []const u8, p: *const Param) f64 {
    assert(p.offset < blob.len);
    switch (p.kind) {
        inline else => |k| {
            const T = TypeOf(k);
            assert(@as(usize, p.offset) + @sizeOf(T) <= blob.len);
            const v: T = std.mem.bytesToValue(T, blob[p.offset..][0..@sizeOf(T)]);
            return switch (@typeInfo(T)) {
                .float => @floatCast(v),
                .int => @floatFromInt(v),
                .bool => @floatFromInt(@intFromBool(v)),
                else => unreachable, // else: `Kind` holds scalars only
            };
        },
    }
}

/// Writes `values` onto the leading elements of the array whose first
/// element is row `id` of `table`, inside `blob`. A dense array (`f64`
/// fields at consecutive offsets) is checked whole (`finite.allFinite`) and
/// copied in one move; any other array goes one element a turn through
/// `write`. On an error a dense array is unchanged, and another array
/// keeps the elements before the refused one. Asserts that the list is no
/// longer than the array.
pub fn writeList(blob: []u8, table: *const Table, id: ParamId, values: []const f64) WriteError!void {
    const first = table.at(id);
    assert(values.len <= first.span);
    assert(@as(usize, @backingInt(id)) + values.len <= table.params.len);
    if (!first.flags.dense) return writeListScalar(blob, table, id, values);
    if (!finite.allFinite(values)) return error.NonFiniteParameter;
    const bytes = std.mem.sliceAsBytes(values);
    assert(@as(usize, first.offset) + bytes.len <= blob.len);
    @memcpy(blob[first.offset..][0..bytes.len], bytes);
}

/// `writeList` one element a turn: the oracle of the dense path, and the
/// path of every array that is not dense.
pub fn writeListScalar(blob: []u8, table: *const Table, id: ParamId, values: []const f64) WriteError!void {
    assert(values.len <= table.at(id).span);
    assert(@as(usize, @backingInt(id)) + values.len <= table.params.len);
    for (values, table.params[@backingInt(id)..][0..values.len]) |v, *p| try write(blob, p, v);
}

// ---- private ----

/// Builds the table of `Model` and `Instance` by reflection.
fn build(comptime Model: type, comptime Instance: type) Table {
    comptime {
        // BSIMSOI's Model has about 1,600 fields, each lowered, unescaped
        // and sorted.
        @setEvalBranchQuota(20_000_000);
        const structs = [_]type{ Model, Instance };
        const owners = [_]Owner{ .model, .instance };
        var n_params: usize = 0;
        var n_keys: usize = 0;
        for (structs, owners) |T, on| {
            const info = @typeInfo(T).@"struct";
            for (info.field_names, info.field_types, 0..) |name, FT, at| {
                if (kindOf(FT) == null) continue;
                n_params += 1;
                if (isReserved(on, name)) continue;
                n_keys += if (vaSpelling(name) == null) 1 else 2;
                // One more key for the array this field starts.
                n_keys += @intFromBool(arrayLen(info.field_names, at) != 0);
            }
        }
        assert(n_params < @backingInt(ParamId.none));
        var params: [n_params]Param = undefined;
        var keys: [n_keys]Key = undefined;
        var pi: usize = 0;
        var ki: usize = 0;
        const given_at = givenAt(Model);
        for (structs, owners) |T, on| {
            const info = @typeInfo(T).@"struct";
            const defaults: T = .{};
            for (info.field_names, info.field_types, 0..) |name, FT, at| {
                const kind = kindOf(FT) orelse continue;
                const reserved = isReserved(on, name);
                const len = arrayLen(info.field_names, at);
                params[pi] = .{
                    .field = name,
                    .default = asF64(@field(defaults, name)),
                    .offset = @offsetOf(T, name),
                    .given = if (on == .model) given_at[@offsetOf(T, name)] else no_given,
                    .span = @max(1, len),
                    .kind = kind,
                    .on = on,
                    .flags = .{ .reserved = reserved, .dense = len != 0 and isDense(T, info.field_names[at..][0..len]) },
                };
                if (!reserved) {
                    keys[ki] = .{ .name = lowered(name), .param = @fromBackingInt(pi) };
                    ki += 1;
                    if (vaSpelling(name)) |va| {
                        keys[ki] = .{ .name = lowered(va), .param = @fromBackingInt(pi) };
                        ki += 1;
                    }
                    if (len != 0) {
                        // The array's own name is the key of its first element.
                        keys[ki] = .{ .name = lowered(element(name).?.base), .param = @fromBackingInt(pi) };
                        ki += 1;
                    }
                }
                pi += 1;
            }
        }
        assert(pi == n_params);
        assert(ki == n_keys);
        // Sorted through each key's first eight bytes as one integer: the
        // same order as the bytes, at one comparison a pair instead of a
        // loop (the comptime interpreter pays for every step).
        var ranked: [n_keys]Ranked = undefined;
        for (&ranked, keys) |*r, key| r.* = .{ .head = head(key.name), .key = key };
        std.mem.sortUnstable(Ranked, &ranked, {}, rankedLess);
        for (&keys, ranked) |*key, r| key.* = r.key;
        for (keys[0..n_keys -| 1], keys[@min(1, n_keys)..]) |a, b| {
            if (std.mem.eql(u8, a.name, b.name))
                @compileError("catalog: two fields of " ++ @typeName(Model) ++ " answer the card key '" ++ a.name ++ "'");
        }
        const frozen_params = params;
        const frozen_keys = keys;
        return .{
            .params = &frozen_params,
            .keys = &frozen_keys,
            .model_size = @sizeOf(Model),
            .instance_size = @sizeOf(Instance),
        };
    }
}

/// The array and index a field is an element of, or null: VerA emits
/// element `d[2]` of an array parameter as the field `dZ5b2Z5d`.
fn element(comptime field: []const u8) ?Element {
    assert(field.len > 0);
    // `]` is `Z5d`: every other field is out in one comparison.
    if (!std.mem.endsWith(u8, field, "Z5d")) return null;
    const va = vaSpelling(field) orelse return null;
    if (va.len < 4 or va[va.len - 1] != ']') return null;
    const open = std.mem.lastIndexOfScalar(u8, va, '[') orelse return null;
    if (open == 0) return null;
    const index = std.fmt.parseInt(usize, va[open + 1 .. va.len - 1], 10) catch return null;
    assert(open + 2 < va.len);
    return .{ .base = va[0..open], .index = index };
}

/// How many consecutive fields, `names[at]` first, are the elements of one
/// array in index order; 0 when `names[at]` is no element, or continues the
/// array the field before it belongs to.
fn arrayLen(comptime names: []const []const u8, comptime at: usize) u16 {
    assert(at < names.len);
    const first = element(names[at]) orelse return 0;
    if (at > 0) if (element(names[at - 1])) |before| {
        if (std.mem.eql(u8, before.base, first.base) and before.index + 1 == first.index) return 0;
    };
    var n: usize = 1;
    // One field a turn: at most `names.len` turns.
    while (at + n < names.len) : (n += 1) {
        const next = element(names[at + n]) orelse break;
        if (!std.mem.eql(u8, next.base, first.base) or next.index != first.index + n) break;
    }
    assert(n >= 1 and at + n <= names.len);
    return @intCast(n);
}

/// Whether the fields `names` of `T` are `f64`s at consecutive 8-byte
/// offsets, so a slice of values copies onto them.
fn isDense(comptime T: type, comptime names: []const []const u8) bool {
    assert(names.len > 0);
    assert(@typeInfo(T) == .@"struct");
    for (names, 0..) |name, i| {
        if (@FieldType(T, name) != f64) return false;
        if (@offsetOf(T, name) != @offsetOf(T, names[0]) + 8 * i) return false;
    }
    return true;
}

/// The first eight bytes of `name` as one big-endian integer, zero-padded:
/// integers compare as the byte strings do.
fn head(comptime name: []const u8) u64 {
    assert(name.len > 0);
    var out: u64 = 0;
    for (0..8) |i| out = (out << 8) | (if (i < name.len) name[i] else 0);
    assert(out != 0);
    return out;
}

fn rankedLess(_: void, a: Ranked, b: Ranked) bool {
    if (a.head != b.head) return a.head < b.head;
    return std.mem.lessThan(u8, a.key.name, b.key.name);
}

/// A scalar default as an f64.
fn asF64(comptime v: anytype) f64 {
    return switch (@typeInfo(@TypeOf(v))) {
        .float => @floatCast(v),
        .int => @floatFromInt(v),
        .bool => @floatFromInt(@intFromBool(v)),
        else => @compileError("catalog: not a scalar default"), // else: `kindOf` admitted it, so this is unreachable
    };
}

/// The `$param_given` bit of each `Model` field, indexed by the field's
/// byte offset, `no_given` elsewhere: one native offset lookup a given name
/// instead of a search through `given_params` for every field (bsimcmg has
/// 514 given names and 1,927 fields).
fn givenAt(comptime Model: type) [@sizeOf(Model) + 1]u16 {
    var at: [@sizeOf(Model) + 1]u16 = @splat(no_given);
    if (!@hasDecl(Model, "given_params")) return at;
    assert(Model.given_params.len < no_given);
    for (Model.given_params, 0..) |name, k| {
        // VerA lists fields only; a name with no field has no bit to mark.
        if (!@hasField(Model, name)) continue;
        const offset = @offsetOf(Model, name);
        assert(offset < at.len);
        // The first of two equal names wins, as a search from the front does.
        if (at[offset] == no_given) at[offset] = k;
    }
    return at;
}

/// `s` lowercased: card keys are lowercase, generated fields keep their
/// Verilog-A spelling (`VTH0`).
fn lowered(comptime s: []const u8) []const u8 {
    comptime {
        assert(s.len > 0);
        var buf: [s.len]u8 = undefined;
        for (s, &buf) |c, *o| o.* = std.ascii.toLower(c);
        const frozen = buf;
        assert(frozen.len == s.len);
        return &frozen;
    }
}

/// The Verilog-A name behind a VerA-sanitized field, or null when VerA left
/// the name alone. VerA appends `Z` to a Zig primitive or keyword (`type`,
/// `pub`) and writes a literal `Z` and a leading, trailing or doubled `_`
/// as `Z<hex><hex>` (`ab__cd` is `abZ5f_cd`, `Zin` is `Z5ain`). The same
/// rule as `escaped` in src/device/bind.zig.
fn vaSpelling(comptime field: []const u8) ?[]const u8 {
    assert(field.len > 0);
    if (field.len >= 2 and field[field.len - 1] == 'Z') {
        const stem = field[0 .. field.len - 1];
        if (std.zig.primitives.isPrimitive(stem) or std.zig.Token.getKeyword(stem) != null) return stem;
    }
    // An escape needs a `Z`: every other name is its own spelling.
    if (std.mem.indexOfScalar(u8, field, 'Z') == null) return null;
    var out: [field.len]u8 = undefined;
    var n: usize = 0;
    var i: usize = 0;
    // One or three bytes of `field` a turn: at most `field.len` turns.
    while (i < field.len) : (n += 1) {
        const hex: ?u8 = if (field[i] == 'Z' and i + 2 < field.len)
            std.fmt.parseInt(u8, field[i + 1 .. i + 3], 16) catch null
        else
            null;
        out[n] = hex orelse field[i];
        i += if (hex == null) 1 else 3;
    }
    assert(n > 0 and n <= field.len);
    if (n == field.len) return null;
    const frozen = out;
    return frozen[0..n];
}

/// The Zig type of a `Kind`.
fn TypeOf(comptime k: Kind) type {
    return switch (k) {
        .f64 => f64,
        .f32 => f32,
        .i64 => i64,
        .i32 => i32,
        .i16 => i16,
        .i8 => i8,
        .u64 => u64,
        .u32 => u32,
        .u16 => u16,
        .u8 => u8,
        .bool => bool,
    };
}

/// Converts a finite card value to field type `T` (`write`'s rules).
fn cast(comptime T: type, value: f64) error{ParameterOutOfRange}!T {
    assert(std.math.isFinite(value));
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
            const rounded = @floor(0.5 + value);
            if (rounded < lower or rounded >= upper) return error.ParameterOutOfRange;
            assert(rounded == @trunc(rounded));
            break :blk @intFromFloat(rounded);
        },
        .bool => value != 0,
        else => unreachable, // else: `Kind` holds scalars only
    };
}
