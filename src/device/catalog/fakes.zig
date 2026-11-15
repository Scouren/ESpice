//! Fake device models for the catalog tests: test support, no product code.
//! Each has the declarations of a VerA 0.23.0 generated model that the
//! catalog reads (`U`, `num_ports`, `Model` with `given__`, `given_params`
//! and `setGiven`, `Instance`, `derive`, `op_vars`), copied in shape from
//! `resistor.zig` and `gummel_poon.zig` as VerA emits them
//! (ESPice-verify/.zig-cache/o/faecb591bec34f3cdaef1e6ef5a02460/resistor.zig
//! lines 657-779, .../77c0cb0f14fc635ff0b0108e56582f74/gummel_poon.zig lines
//! 843-908 and 2652). `Vt` has the entries of `abi.DeviceVtable`
//! (src/device/abi.zig:881-929) that the binder calls, plus `mark_given`.
//! Cites: VerA's generated models; no outside source.
//!
//! Contents:
//! - `pub const resistor`, `pub const bjt`, `pub const hicum`, `pub const odd`, `pub const sparam`
//!   (each with the generated declarations it needs: `U`, `num_ports`, `vera_version`,
//!   `Model`, `Setup`, `Instance`, `derive`, `op_vars`)
//! - `pub const models`
//! - `pub const rows: [5]descriptor.Select`
//! - `pub fn prepareSparam(p: *const descriptor.Prepare) descriptor.PrepareError!void`
//! - `pub const Vt = struct`
//! - `pub fn vtableOf(comptime D: type, comptime name: []const u8) *const Vt`
//! - `pub fn getter(comptime name: []const u8) *const fn () callconv(.c) *const anyopaque`

const std = @import("std");
const assert = std.debug.assert;
const params = @import("params.zig");
const descriptor = @import("descriptor.zig");
const fakes = @import("fakes.zig");

/// The generated resistor: three aliases, six given bits, two host fields
/// and VerA's two non-parameter fields (`su`, `su_ok`).
pub const resistor = struct {
    pub const U = enum(u8) { p, n };
    pub const num_ports: usize = 2;
    pub const vera_version = "0.23.0";

    pub const Model = struct {
        r: f64 = 1000.0,
        tnom: f64 = 27.0,
        temp: f64 = 27.0,
        dtemp: f64 = 0.0,
        tc1: f64 = 0.0,
        tc2: f64 = 0.0,
        tce: f64 = 0.0,
        noisy: u8 = 1,
        tc1r: f64 = 0.0, // §3.4.7 alias of `tc1`
        tc2r: f64 = 0.0, // §3.4.7 alias of `tc2`
        noise: u8 = 1, // §3.4.7 alias of `noisy`
        given__: std.StaticBitSet(6) = .empty,
        nom_temp__: f64 = 27.0,
        temperature__: f64 = 300.15,
        su: Setup = .{},
        su_ok: bool = false,

        pub const given_params = [_][]const u8{ "tnom", "temp", "tce", "tc1r", "tc2r", "noise" };

        pub fn setGiven(model: *Model, name: []const u8) void {
            for (given_params, 0..) |n, k| {
                if (std.mem.eql(u8, n, name)) {
                    model.given__.set(k);
                    return;
                }
            }
        }
    };

    pub const Setup = struct { r: [2]f64 = @splat(0) };

    pub const Instance = struct {
        mfactor: f64 = 1.0,
        bound_step: f64 = std.math.inf(f64),
        discontinuity_order: i32 = -1,
    };

    pub fn derive(comptime _: type, model: *Model) void {
        if (model.given__.isSet(3)) model.tc1 = model.tc1r;
        if (model.given__.isSet(4)) model.tc2 = model.tc2r;
        if (model.given__.isSet(5)) model.noisy = model.noise;
        if (!model.given__.isSet(0)) model.tnom = model.nom_temp__;
    }
};

/// Shaped like the generated Gummel-Poon: a keyword-escaped polarity
/// field, an `area`, internal unknowns, branch flows, operating-point
/// variables and every simulator-parameter host field.
pub const bjt = struct {
    pub const U = enum(u8) { c, b, e, s, ci, bi, flowZ28bZ2cbiZ29 };
    pub const num_ports: usize = 4;
    pub const vera_version = "0.23.0";

    pub const Model = struct {
        typeZ: i8 = 1,
        subs: i8 = 1,
        is: f64 = 1.0e-16,
        bf: f64 = 100.0,
        area: f64 = 1.0,
        given__: std.StaticBitSet(2) = .empty,
        nom_temp__: f64 = 27.0,
        reltol__: f64 = 1.0e-3,
        abstol__: f64 = 1.0e-12,
        vntol__: f64 = 1.0e-6,
        gmin__: f64 = 1.0e-12,
        temperature__: f64 = 300.15,

        pub const given_params = [_][]const u8{ "typeZ", "subs" };

        pub fn setGiven(model: *Model, name: []const u8) void {
            for (given_params, 0..) |n, k| {
                if (std.mem.eql(u8, n, name)) {
                    model.given__.set(k);
                    return;
                }
            }
        }
    };

    pub const Instance = struct { mfactor: f64 = 1.0 };

    pub const op_vars = [_][]const u8{ "ic", "ib", "gm" };
};

/// Shaped like HICUM L2 as the catalog sees it: no `area` parameter, an
/// upper-case polarity parameter, a fifth (thermal) port and the
/// `$port_connected` mask.
pub const hicum = struct {
    pub const U = enum(u8) { c, b, e, s, tnode, ci };
    pub const num_ports: usize = 5;
    pub const vera_version = "0.23.0";

    pub const Model = struct {
        c10: f64 = 2.0e-30,
        TYPE: i64 = 1,
        rth: f64 = 0.0,
        temperature__: f64 = 300.15,
        port_connected__: u64 = std.math.maxInt(u64),
    };

    pub const Instance = struct { mfactor: f64 = 1.0 };
};

/// Every name shape VerA's escaping produces: a doubled underscore
/// (`ab__cd`), a leading capital Z (`Zin`), a Zig keyword (`pub`), an
/// upper-case name, and the narrow integer and float widths.
pub const odd = struct {
    pub const U = enum(u8) { a, k };
    pub const num_ports: usize = 2;
    pub const vera_version = "0.23.0";

    pub const Model = struct {
        abZ5f_cd: f64 = 1.0,
        Z5ain: f64 = 2.0,
        pubZ: f64 = 3.0,
        VTH0: f64 = 0.5,
        level: u16 = 7,
        mode: i16 = -3,
        on: bool = false,
        half: f32 = 0.25,
        flowZ28aZ2ckZ29__retained: f64 = 0.0,
        temperature__: f64 = 300.15,
    };

    /// `pb__0` is a state latch as VerA emits them (gummel_poon.zig:1398):
    /// the model writes it, so no card names it.
    pub const Instance = struct {
        mfactor: f64 = 1.0,
        pb__0: f64 = 0.0, // path_prev latch
    };
};

/// Shaped like `sparam_1` (models/sparam_1.va): array parameters VerA
/// flattens into one field per slot (`d[0]` is `dZ5b0Z5d`), filled from a
/// data file by the descriptor's `prepare` step.
pub const sparam = struct {
    pub const U = enum(u8) { pZ5b0Z5d, r };
    pub const num_ports: usize = 2;
    pub const vera_version = "0.23.0";

    pub const Model = struct {
        dZ5b0Z5d: f64 = 0.0,
        denZ5b0Z5d: f64 = 1.0,
        denZ5b1Z5d: f64 = 0.0,
        gain: f64 = 1.0,
        scale: f64 = 1.0, // §3.4.7 alias of `gain`
        given__: std.StaticBitSet(1) = .empty,
        temperature__: f64 = 300.15,

        pub const given_params = [_][]const u8{"scale"};

        pub fn setGiven(model: *Model, name: []const u8) void {
            for (given_params, 0..) |n, k| {
                if (std.mem.eql(u8, n, name)) {
                    model.given__.set(k);
                    return;
                }
            }
        }
    };

    pub const Instance = struct { mfactor: f64 = 1.0 };

    pub fn derive(comptime _: type, model: *Model) void {
        if (model.given__.isSet(0)) model.gain = model.scale;
    }
};

/// The fake `models` module: one declaration per model, in catalog order,
/// as build.zig writes `models.zig`.
pub const models = struct {
    pub const resistor = fakes.resistor;
    pub const bjt = fakes.bjt;
    pub const hicum = fakes.hicum;
    pub const odd = fakes.odd;
    pub const sparam = fakes.sparam;
};

/// The hand-written select rows of the fake catalog, one per model.
pub const rows = [_]descriptor.Select{
    .{ .model = "resistor", .primitive = "resistor", .family = "resistor" },
    .{ .model = "bjt", .family = "gummel_poon", .polarity = .bjt, .polarity_key = "type" },
    .{ .model = "hicum", .family = "hicuml2", .polarity = .bjt, .polarity_key = "type", .pins_required = 3 },
    .{ .model = "odd", .polarity = .np, .polarity_key = "mode" },
    .{ .model = "sparam", .primitive = "sparam", .pins_required = 1, .host_keys = &.{ "n", "tstonefile" }, .prepare = prepareSparam },
};

/// The entries of `abi.DeviceVtable` the binder calls, with their types
/// (src/device/abi.zig:881-903), and `mark_given`, which the integration
/// step adds to the real vtable.
pub const Vt = struct {
    name: []const u8,
    n_u: u32,
    num_ports: u32,
    model_size: usize,
    instance_size: usize,
    init_model: *const fn ([*]u8) void,
    init_instance: *const fn ([*]u8) void,
    derive: ?*const fn (model: [*]u8) void,
    mark_given: ?*const fn (model: [*]u8, bit: u16) void,
};

/// The fake S element's data-file step. The file is three or four decimal
/// numbers separated by blanks: `d[0]`, `den[0]`, `den[1]`, and optionally
/// `scale` (the alias `derive` folds into `gain`). Refuses a card with no
/// file, a setting `n` other than 1, or a file that is anything else.
pub fn prepareSparam(p: *const descriptor.Prepare) descriptor.PrepareError!void {
    const table = comptime params.tableOf(sparam.Model, sparam.Instance);
    const targets = [_]params.ParamId{ comptime keyOf(table, "d[0]"), comptime keyOf(table, "den[0]"), comptime keyOf(table, "den[1]"), comptime keyOf(table, "scale") };
    if (p.files.len != 1) return error.PrepareRefused;
    for (p.settings) |s| {
        // Host key 0 of the sparam row is `n`.
        if (@backingInt(s.param) == table.params.len and s.value != 1) return error.PrepareRefused;
    }
    var it = std.mem.tokenizeAny(u8, p.files[0].bytes, " \n");
    var k: usize = 0;
    // At most one turn per target, then one more to see a fifth number.
    while (it.next()) |text| : (k += 1) {
        if (k == targets.len) return error.PrepareRefused;
        const value = std.fmt.parseFloat(f64, text) catch return error.PrepareRefused;
        try p.out.append(p.scratch, .{ .param = targets[k], .value = value });
    }
    if (k < 3) return error.PrepareRefused;
    assert(p.out.items.len >= 3);
}

/// `D`'s vtable, built as src/device/vtable.zig:91-110 builds the real one.
pub fn vtableOf(comptime D: type, comptime name: []const u8) *const Vt {
    const Impl = struct {
        fn initModel(dest: [*]u8) void {
            const p: *D.Model = @ptrCast(@alignCast(dest));
            p.* = .{};
        }
        fn initInstance(dest: [*]u8) void {
            const p: *D.Instance = @ptrCast(@alignCast(dest));
            p.* = .{};
        }
        fn derive(model: [*]u8) void {
            const m: *D.Model = @ptrCast(@alignCast(model));
            D.derive(f64, m);
        }
        fn markGiven(model: [*]u8, bit: u16) void {
            const m: *D.Model = @ptrCast(@alignCast(model));
            assert(bit < D.Model.given_params.len);
            m.given__.set(bit);
        }
        const vtable: Vt = .{
            .name = name,
            .n_u = @typeInfo(D.U).@"enum".field_names.len,
            .num_ports = D.num_ports,
            .model_size = @sizeOf(D.Model),
            .instance_size = @sizeOf(D.Instance),
            .init_model = initModel,
            .init_instance = initInstance,
            .derive = if (@hasDecl(D, "derive")) derive else null,
            .mark_given = if (@hasDecl(D.Model, "given_params")) markGiven else null,
        };
    };
    return &Impl.vtable;
}

/// The catalog's vtable getter for fake model `name`, type-erased as the
/// real `arp_device_<name>` getter is.
pub fn getter(comptime name: []const u8) *const fn () callconv(.c) *const anyopaque {
    const G = struct {
        fn get() callconv(.c) *const anyopaque {
            return vtableOf(@field(models, name), name);
        }
    };
    return &G.get;
}

// ---- private ----

/// The ordinal card key `key` names in `table`; a compile error for none.
fn keyOf(comptime table: *const params.Table, comptime key: []const u8) params.ParamId {
    for (table.keys) |entry| {
        if (std.mem.eql(u8, entry.name, key)) return entry.param;
    }
    @compileError("fakes: no key '" ++ key ++ "'");
}
