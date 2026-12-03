//! The device catalog: the generated `models` and one hand-written `Select`
//! row per model in, one `Descriptor` row per model out, built at comptime.
//! A descriptor is everything the host knows about a device type without
//! running it: its name, how the netlist language selects it (a primitive's
//! name or a model family's, and the polarity parameter), its pins and
//! unknowns, its parameter table, its operating-point variables, the host
//! fields the binder writes, and its vtable getter. A model without a row,
//! or a row naming a parameter the model lacks, fails to compile.
//! Cites docs/using/language.md ("Primitives", "Models") for the selection
//! names, and VerA 0.23.0's generated declarations (`U`, `num_ports`,
//! `op_vars`).
//!
//! Contents:
//! - `pub const Polarity = enum(u8)`
//! - `pub const pins_all: u8`
//! - `pub const Write = struct`, `pub const File = struct`, `pub const List = struct`
//! - `pub const PrepareError = error{ OutOfMemory, PrepareRefused }`
//! - `pub const Prepare = struct`, `pub const PrepareFn`
//! - `pub const Select = struct`
//! - `pub const Getter`
//! - `pub const HostIds = struct`
//! - `pub const Descriptor = struct` (`pins`, `resolve`, `spanOf`)
//! - `pub fn describe(comptime name: []const u8, comptime D: type, comptime row: Select, comptime getter: Getter) Descriptor`
//! - `pub fn selectError(comptime models: type, comptime rows: []const Select) ?[]const u8`
//! - `pub fn Catalog(comptime models: type, comptime rows: []const Select, comptime getter: fn (comptime []const u8) Getter) type`
//!   (`Device`, `count`, `descriptors`, `get`, `deviceType`, `byFamily`, `byPrimitive`, `byModule`,
//!   `byLetter`, `byLevel`, `param`)

const std = @import("std");
const assert = std.debug.assert;
const core = @import("core");
const params = @import("params.zig");
const ParamId = params.ParamId;
const Table = params.Table;

/// Which `type` words a family takes (docs/using/language.md "Models"):
/// none, `n`/`p`, or `npn`/`pnp`. Either pair writes +1 or -1 into the
/// descriptor's polarity parameter.
pub const Polarity = enum(u8) { none, np, bjt };

/// `Select.pins_required` of a model whose every shown pin is required.
pub const pins_all: u8 = std.math.maxInt(u8);

/// One value for one parameter of one model card or instance.
pub const Write = struct { param: ParamId, value: f64 };

/// One data file a card names: the host setting that named it, the path as
/// the card spells it, and the bytes the driver read.
pub const File = struct { param: ParamId, path: []const u8, bytes: []const u8 };

/// One list value for one parameter: the leading elements of an array
/// parameter, or a host setting's list (the points of a wave, a matrix row
/// by row).
pub const List = struct { param: ParamId, values: []const f64 };

/// Every way a `prepare` step fails.
pub const PrepareError = error{
    OutOfMemory,
    /// The settings or a file cannot be turned into parameters; the step
    /// says why through the binder's `Fail`.
    PrepareRefused,
};

/// What a descriptor's `prepare` step reads and writes: the instance's host
/// settings and files in, parameter writes out.
pub const Prepare = struct {
    /// Allocates `out`'s storage, which the binder frees, and the step's
    /// own scratch, which the step frees.
    scratch: std.mem.Allocator,
    /// The card's host settings (ordinals past the last field), card order.
    settings: []const Write,
    /// The card's data files.
    files: []const File,
    /// The host-setting lists (ordinals past the last field): the model
    /// row's first, then the instance's, each in the order written.
    lists: []const List = &.{},
    /// How many nodes the card connects.
    pins: u8,
    /// The step appends the parameters it computed; the binder applies them
    /// before `derive`.
    out: *std.ArrayList(Write),
};

/// A descriptor's "derive parameters from the card's settings and data
/// files" step, run once per bound instance before the vtable's `derive`.
pub const PrepareFn = *const fn (p: *const Prepare) PrepareError!void;

/// The hand-written half of a descriptor: how the language selects the
/// model, and what reflection cannot tell.
pub const Select = struct {
    /// The model's name: its declaration in `models`.
    model: []const u8,
    /// The primitive master that selects it (`resistor`), or "".
    primitive: []const u8 = "",
    /// The `.model` family that selects it (`bsim4`), or "".
    family: []const u8 = "",
    polarity: Polarity = .none,
    /// The card key of the parameter a polarity writes (`type`, `jtype`);
    /// "" exactly when `polarity` is `.none`.
    polarity_key: []const u8 = "",
    /// Trailing ports the host wires itself and no card names (a current-
    /// controlled source's sense pair). u8: no model has 256 ports.
    pins_hidden: u8 = 0,
    /// How many shown pins a card must connect, or `pins_all`.
    pins_required: u8 = pins_all,
    /// Card keys the `prepare` step owns and the model does not declare
    /// (`tstonefile`, `n`), each lowercase. Sorted ascending.
    host_keys: []const []const u8 = &.{},
    prepare: ?PrepareFn = null,
    /// The legacy card letter that builds this model with no LEVEL (`r`,
    /// `v`, `d`), lowercase, or 0: the frontend's `letter_map`.
    letter: u8 = 0,
    /// The legacy letter whose `.model ... LEVEL=` table holds this model
    /// (`m`, `q`, `d`, `j`, `z`), lowercase, or 0; and its levels there.
    /// u16: the largest level in use is 1040.
    level_letter: u8 = 0,
    levels: []const u16 = &.{},
    /// The `.model X <module>` names that select it: the Verilog-A module
    /// names an OSDI deck uses (`psp103va`), each lowercase.
    modules: []const []const u8 = &.{},
    /// The card key a legacy `.model` card's `m` sets (the diode's grading
    /// coefficient), or "": there `m` is the multiplier.
    card_m: []const u8 = "",
    /// Whether ngspice drops the model when its card gives `type`.
    type_drops_model: bool = false,
    /// The legacy card letter of a model neither `letter` nor
    /// `level_letter` names, a type word's (`vdmos`), or 0.
    card_letter: u8 = 0,
};

/// A device type's vtable getter, type-erased: the linked object's
/// `arp_device_<name>`, whose result is a `*const abi.DeviceVtable`.
pub const Getter = *const fn () callconv(.c) *const anyopaque;

/// The ordinals of the host-written `Model` fields, `none` for each field
/// the model lacks.
pub const HostIds = struct {
    /// `nom_temp__`: `$simparam("tnom")`, degC.
    nom_temp: ParamId = .none,
    /// `reltol__`.
    reltol: ParamId = .none,
    /// `abstol__`, amperes.
    abstol: ParamId = .none,
    /// `vntol__`, volts.
    vntol: ParamId = .none,
    /// `gmin__`, siemens.
    gmin: ParamId = .none,
    /// `port_connected__`: bit p set when the card connects port p.
    port_connected: ParamId = .none,
};

/// One device type, as the host knows it.
pub const Descriptor = struct {
    name: []const u8,
    primitive: []const u8,
    family: []const u8,
    polarity: Polarity,
    /// The parameter a polarity writes, or `none`.
    polarity_param: ParamId,
    /// The model's unknowns in `U` order: ports, internal nets, branch flows.
    unknowns: []const []const u8,
    /// u8: no model has 256 ports.
    num_ports: u8,
    /// How many leading ports a card names: `num_ports` less the hidden ones.
    pins_shown: u8,
    /// How many of the shown pins a card must connect.
    pins_required: u8,
    table: *const Table,
    /// The model's own operating-point variables, VerA's `op_vars`.
    op_vars: []const []const u8,
    host: HostIds,
    host_keys: []const []const u8,
    prepare: ?PrepareFn,
    /// The legacy selection facts, as `Select` has them; a runtime-loaded
    /// module has none.
    letter: u8 = 0,
    level_letter: u8 = 0,
    levels: []const u16 = &.{},
    modules: []const []const u8 = &.{},
    /// The parameter a legacy `.model` card's `m` sets, or `none`: the
    /// multiplier.
    card_m: ParamId = .none,
    type_drops_model: bool = false,
    /// The legacy card letter (spec E7a 2.2): `letter`, else
    /// `level_letter`, else a type word's, 0 for none. A model name of
    /// the form `base.N` is a bin only on a row whose letter is `m`.
    card_letter: u8 = 0,
    vtable: Getter,

    /// Returns the names of the pins a card connects, in port order.
    pub fn pins(d: *const Descriptor) []const []const u8 {
        assert(d.pins_shown <= d.num_ports);
        assert(d.num_ports <= d.unknowns.len);
        return d.unknowns[0..d.pins_shown];
    }

    /// Returns the ordinal a card key names (lowercase): a parameter's, or
    /// `table.params.len + k` for host key k, or null. A host key wins over
    /// a parameter of the same name.
    pub fn resolve(d: *const Descriptor, key: []const u8) ?ParamId {
        assert(d.table.params.len + d.host_keys.len < @backingInt(ParamId.none));
        for (d.host_keys, 0..) |h, k| {
            if (std.mem.eql(u8, h, key)) return @fromBackingInt(@intCast(d.table.params.len + k));
        }
        const id = d.table.find(key) orelse return null;
        assert(@backingInt(id) < d.table.params.len);
        return id;
    }

    /// Returns how many values a list write to ordinal `id` may carry: an
    /// array parameter's length (the key of an array names its first
    /// element), 1 for a scalar, null for a host setting, whose `prepare`
    /// step judges the list. Asserts that `id` is an ordinal `resolve`
    /// returns.
    pub fn spanOf(d: *const Descriptor, id: ParamId) ?u16 {
        assert(id != .none);
        assert(@backingInt(id) < d.table.params.len + d.host_keys.len);
        if (@backingInt(id) >= d.table.params.len) return null;
        return d.table.at(id).span;
    }
};

/// Returns the descriptor of model `D`, declared as `name` in `models`,
/// selected as `row` says. Asserts what `selectError` checks.
pub fn describe(comptime name: []const u8, comptime D: type, comptime row: Select, comptime getter: Getter) Descriptor {
    comptime {
        assert(std.mem.eql(u8, row.model, name));
        const table = params.tableOf(D.Model, D.Instance);
        const names = @typeInfo(D.U).@"enum".field_names;
        assert(D.num_ports <= names.len);
        var unknowns: [names.len][]const u8 = undefined;
        for (&unknowns, names) |*o, n| o.* = n;
        const frozen_unknowns = unknowns;
        const shown: u8 = @intCast(D.num_ports - row.pins_hidden);
        const op_vars: []const []const u8 = if (@hasDecl(D, "op_vars")) &D.op_vars else &.{};
        return .{
            .name = name,
            .primitive = row.primitive,
            .family = row.family,
            .polarity = row.polarity,
            .polarity_param = if (row.polarity == .none) .none else keyId(table, row.polarity_key).?,
            .unknowns = &frozen_unknowns,
            .num_ports = @intCast(D.num_ports),
            .pins_shown = shown,
            .pins_required = if (row.pins_required == pins_all) shown else row.pins_required,
            .table = table,
            .op_vars = op_vars,
            .host = .{
                .nom_temp = fieldId(table, "nom_temp__"),
                .reltol = fieldId(table, "reltol__"),
                .abstol = fieldId(table, "abstol__"),
                .vntol = fieldId(table, "vntol__"),
                .gmin = fieldId(table, "gmin__"),
                .port_connected = fieldId(table, "port_connected__"),
            },
            .host_keys = row.host_keys,
            .prepare = row.prepare,
            .letter = row.letter,
            .level_letter = row.level_letter,
            .levels = row.levels,
            .modules = row.modules,
            .card_m = if (row.card_m.len == 0) .none else keyId(table, row.card_m).?,
            .type_drops_model = row.type_drops_model,
            .card_letter = if (row.letter != 0) row.letter else if (row.level_letter != 0) row.level_letter else row.card_letter,
            .vtable = getter,
        };
    }
}

/// Returns why `rows` do not describe `models`, or null: every declaration
/// of `models` has exactly one row, every row names a declaration, no two
/// rows share a primitive or a family, a polarity comes with a key the
/// model's cards can write, the pin counts fit the model's ports, and host
/// keys are sorted and come with a `prepare` step. The first broken rule in
/// that order, rows before models, is the message.
pub fn selectError(comptime models: type, comptime rows: []const Select) ?[]const u8 {
    comptime {
        assert(@typeInfo(models) == .@"struct");
        // A device type is a u16 (`core.DeviceType`).
        assert(rows.len < std.math.maxInt(u16));
        // Every row against every earlier one, name by name: 88 rows of up to
        // 3 names and 2 levels stay far below this.
        @setEvalBranchQuota(20_000_000);
        const decls = @typeInfo(models).@"struct".decl_names;
        for (rows, 0..) |r, i| {
            if (!@hasDecl(models, r.model)) return "select: no model named '" ++ r.model ++ "'";
            for (rows[0..i]) |earlier| {
                if (std.mem.eql(u8, earlier.model, r.model)) return "select: two rows for model '" ++ r.model ++ "'";
                if (r.primitive.len != 0 and std.mem.eql(u8, earlier.primitive, r.primitive))
                    return "select: primitive '" ++ r.primitive ++ "' selects two models";
                if (r.family.len != 0 and std.mem.eql(u8, earlier.family, r.family))
                    return "select: family '" ++ r.family ++ "' selects two models";
            }
            const D = @field(models, r.model);
            if ((r.polarity == .none) != (r.polarity_key.len == 0))
                return "select: model '" ++ r.model ++ "' needs a polarity and a polarity_key together";
            if (r.polarity != .none and keyId(params.tableOf(D.Model, D.Instance), r.polarity_key) == null)
                return "select: model '" ++ r.model ++ "' has no parameter '" ++ r.polarity_key ++ "'";
            if (r.pins_hidden > D.num_ports) return "select: model '" ++ r.model ++ "' hides more pins than it has ports";
            if (r.pins_required != pins_all and r.pins_required > D.num_ports - r.pins_hidden)
                return "select: model '" ++ r.model ++ "' requires more pins than it shows";
            for (r.host_keys[0..r.host_keys.len -| 1], r.host_keys[@min(1, r.host_keys.len)..]) |a, b| {
                if (!std.mem.lessThan(u8, a, b)) return "select: model '" ++ r.model ++ "' has host_keys out of order at '" ++ b ++ "'";
            }
            if (r.host_keys.len != 0 and r.prepare == null) return "select: model '" ++ r.model ++ "' has host_keys and no prepare step";
            if ((r.level_letter == 0) != (r.levels.len == 0))
                return "select: model '" ++ r.model ++ "' needs a level_letter and levels together";
            if (r.card_m.len != 0 and keyId(params.tableOf(D.Model, D.Instance), r.card_m) == null)
                return "select: model '" ++ r.model ++ "' has no parameter '" ++ r.card_m ++ "'";
            for (rows[0..i]) |earlier| {
                if (r.letter != 0 and earlier.letter == r.letter) return "select: letter '" ++ .{r.letter} ++ "' selects two models";
                for (r.modules) |module| for (earlier.modules) |other| {
                    if (std.mem.eql(u8, module, other)) return "select: module '" ++ module ++ "' selects two models";
                };
                if (r.level_letter != 0 and earlier.level_letter == r.level_letter) for (r.levels) |level| for (earlier.levels) |other| {
                    if (level == other) return std.fmt.comptimePrint("select: letter '{c}' LEVEL {d} selects two models", .{ r.level_letter, level });
                };
            }
        }
        for (decls) |name| {
            const found = for (rows) |r| {
                if (std.mem.eql(u8, r.model, name)) break true;
            } else false;
            if (!found) return "select: model '" ++ name ++ "' has no row";
        }
        return null;
    }
}

/// Returns the catalog of `models`: one descriptor per declaration, in
/// declaration order, each selected as its row of `rows` says and reached
/// through `getter(name)`. A compile error with `selectError`'s message
/// when the rows do not describe the models.
pub fn Catalog(comptime models: type, comptime rows: []const Select, comptime getter: fn (comptime []const u8) Getter) type {
    if (selectError(models, rows)) |message| @compileError(message);
    return struct {
        /// One tag per model, in `models` declaration order.
        pub const Device = std.meta.DeclEnum(models);

        /// How many models the catalog holds.
        pub const count: usize = @typeInfo(models).@"struct".decl_names.len;

        /// The descriptors, indexed by a `Device`'s integer.
        pub const descriptors: [count]Descriptor = blk: {
            @setEvalBranchQuota(1_000_000);
            var out: [count]Descriptor = undefined;
            for (@typeInfo(models).@"struct".decl_names, &out) |name, *d| {
                const row = for (rows) |r| {
                    if (std.mem.eql(u8, r.model, name)) break r;
                } else unreachable; // `selectError` proved every model has a row
                d.* = describe(name, @field(models, name), row, getter(name));
            }
            break :blk out;
        };

        /// Returns the descriptor of `d`.
        pub fn get(d: Device) *const Descriptor {
            assert(@backingInt(d) < count);
            assert(descriptors[@backingInt(d)].name.len > 0);
            return &descriptors[@backingInt(d)];
        }

        /// Returns the dense device-type id of built-in `d`: its position
        /// in `models`, which is the id `Library` gives it.
        pub fn deviceType(d: Device) core.DeviceType {
            assert(@backingInt(d) < count);
            assert(count < @backingInt(core.DeviceType.unset));
            return @fromBackingInt(@backingInt(d));
        }

        /// Returns the model the `.model` family `name` selects, or null.
        pub fn byFamily(name: []const u8) ?Device {
            assert(count > 0);
            assert(family_map.keys().len <= count);
            return family_map.get(name);
        }

        /// Returns the model the primitive master `name` selects, or null.
        pub fn byPrimitive(name: []const u8) ?Device {
            assert(count > 0);
            assert(primitive_map.keys().len <= count);
            return primitive_map.get(name);
        }

        /// Returns the model the legacy `.model X <module>` name selects
        /// (lowercase), or null.
        pub fn byModule(name: []const u8) ?Device {
            assert(count > 0);
            assert(module_map.keys().len >= 0);
            return module_map.get(name);
        }

        /// Returns the model a legacy card letter builds with no LEVEL
        /// (lowercase), or null: a letter with a LEVEL table only, or no
        /// device's letter.
        pub fn byLetter(letter: u8) ?Device {
            const slot = letter_table[letter];
            assert(slot == no_letter or slot < count);
            assert(count < no_letter);
            return if (slot == no_letter) null else @fromBackingInt(@intCast(slot));
        }

        /// Returns the model a legacy card of `letter` (lowercase) runs for
        /// `.model ... LEVEL=level`, or null: no row holds that pair.
        /// O(log levels).
        pub fn byLevel(letter: u8, level: u16) ?Device {
            assert(level_keys.len == level_devices.len);
            const key = levelKey(letter, level);
            const at = std.sort.binarySearch(u32, &level_keys, key, orderLevel) orelse return null;
            assert(level_keys[at] == key);
            return level_devices[at];
        }

        /// The comptime maps and tables behind the lookups: built once from
        /// `descriptors`, so a lookup loops over no row.
        const family_map = nameMap(.family);
        const primitive_map = nameMap(.primitive);
        const module_map = nameMap(.modules);
        /// `letter_table` slot of a letter no model has. u16: a `Device`'s
        /// integer is below it.
        const no_letter: u16 = std.math.maxInt(u16);
        const letter_table: [256]u16 = blk: {
            var table: [256]u16 = @splat(no_letter);
            for (descriptors, 0..) |d, i| {
                if (d.letter != 0) table[d.letter] = i;
            }
            break :blk table;
        };
        const level_count: usize = blk: {
            var n: usize = 0;
            for (descriptors) |d| n += d.levels.len;
            break :blk n;
        };
        const LevelRow = struct { key: u32, device: Device };
        const level_rows: [level_count]LevelRow = blk: {
            var out: [level_count]LevelRow = undefined;
            var n: usize = 0;
            for (descriptors, 0..) |d, i| for (d.levels) |level| {
                out[n] = .{ .key = levelKey(d.level_letter, level), .device = @fromBackingInt(@intCast(i)) };
                n += 1;
            };
            // 39 pairs today; a sort of 1,000 would stay below this.
            @setEvalBranchQuota(200_000);
            std.mem.sortUnstable(LevelRow, &out, {}, levelLess);
            break :blk out;
        };
        const level_keys: [level_count]u32 = blk: {
            var out: [level_count]u32 = undefined;
            for (&out, level_rows) |*o, row| o.* = row.key;
            break :blk out;
        };
        const level_devices: [level_count]Device = blk: {
            var out: [level_count]Device = undefined;
            for (&out, level_rows) |*o, row| o.* = row.device;
            break :blk out;
        };

        fn levelKey(letter: u8, level: u16) u32 {
            return (@as(u32, letter) << 16) | level;
        }

        fn levelLess(_: void, a: LevelRow, b: LevelRow) bool {
            return a.key < b.key;
        }

        fn orderLevel(key: u32, item: u32) std.math.Order {
            return std.math.order(key, item);
        }

        /// The comptime map of every non-empty name in column `column` to
        /// its model.
        fn nameMap(comptime column: enum { family, primitive, modules }) std.StaticStringMap(Device) {
            comptime {
                var n: usize = 0;
                for (descriptors) |d| n += switch (column) {
                    .family => @intFromBool(d.family.len != 0),
                    .primitive => @intFromBool(d.primitive.len != 0),
                    .modules => d.modules.len,
                };
                var pairs: [n]struct { []const u8, Device } = undefined;
                n = 0;
                for (descriptors, 0..) |d, i| {
                    const names: []const []const u8 = switch (column) {
                        .family => if (d.family.len != 0) &.{d.family} else &.{},
                        .primitive => if (d.primitive.len != 0) &.{d.primitive} else &.{},
                        .modules => d.modules,
                    };
                    for (names) |name| {
                        pairs[n] = .{ name, @fromBackingInt(@intCast(i)) };
                        n += 1;
                    }
                }
                assert(n == pairs.len);
                const frozen = pairs;
                return .initComptime(frozen);
            }
        }

        /// Returns the ordinal card key `key` names on model `d`; a compile
        /// error when no parameter answers it.
        pub fn param(comptime d: Device, comptime key: []const u8) ParamId {
            assert(key.len > 0);
            const D = @field(models, @tagName(d));
            const id = params.paramId(D.Model, D.Instance, key);
            assert(id != .none);
            return id;
        }
    };
}

// ---- private ----

/// The ordinal of `Model` field `field`, or `none`.
fn fieldId(comptime table: *const Table, comptime field: []const u8) ParamId {
    assert(field.len > 0);
    assert(table.params.len < @backingInt(ParamId.none));
    for (table.params, 0..) |p, i| {
        if (p.on == .model and std.mem.eql(u8, p.field, field)) return @fromBackingInt(i);
    }
    return .none;
}

/// The ordinal card key `key` names in `table`, or null.
fn keyId(comptime table: *const Table, comptime key: []const u8) ?ParamId {
    assert(key.len > 0);
    for (table.keys) |k| {
        assert(@backingInt(k.param) < table.params.len);
        if (std.mem.eql(u8, k.name, key)) return k.param;
    }
    return null;
}
