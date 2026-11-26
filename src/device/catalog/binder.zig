//! The one binder: a descriptor, its vtable and one card's writes in, a
//! bound `Model` blob and `Instance` blob out, with the provenance of every
//! parameter and, on a refusal, which write failed and why. Built-in and
//! runtime-loaded devices bind through the same code, because a descriptor's
//! parameter table is data. The order for one instance: the model row's
//! blob (or the defaults), the instance card's writes, the list writes (its
//! model row's, then its own), the host fields, the
//! descriptor's `prepare` step, then the vtable's `derive`. Nothing here
//! stages an instance or allocates a node: the caller does, with the blobs.
//! Cites LRM §6.3.4 and §3.4.5 (`derive` after the last write), §9.19
//! (`$param_given`, `$port_connected`), and the confirmed defects each
//! refusal closes (see the tests).
//!
//! Contents:
//! - `pub const Code = enum(u8)`, `pub const Fail = struct`
//! - `pub const Error = error{Refused}`
//! - `pub const Host = struct`
//! - `pub const Card = struct`
//! - `pub fn resolve(d: *const Descriptor, keys: []const []const u8, out: []ParamId, fail: *Fail) Error!void`
//! - `pub fn polarityWrite(d: *const Descriptor, word: []const u8) ?Write`
//! - `pub fn Binder(comptime Vt: type) type` (`bindModel`, `bindInstance`)

const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const params = @import("params.zig");
const descriptor = @import("descriptor.zig");
const provenance = @import("provenance.zig");
const ParamId = params.ParamId;
const Descriptor = descriptor.Descriptor;
const Write = descriptor.Write;
const File = descriptor.File;
const List = descriptor.List;
const Provenance = provenance.Provenance;

/// Why the binder refused a card.
pub const Code = enum(u8) {
    /// Nothing was refused.
    none,
    /// A key, or an ordinal, that names no parameter of this device type
    /// (on a model card: no `Model` parameter).
    unknown_parameter,
    /// A card write to a field VerA or the host owns.
    reserved_parameter,
    /// A value that is NaN or infinite.
    non_finite,
    /// A value that does not fit the parameter's type.
    out_of_range,
    /// The card connects more nodes than the model shows pins.
    too_many_pins,
    /// The card connects fewer nodes than the model requires.
    too_few_pins,
    /// The descriptor's `prepare` step refused the settings or a file.
    prepare_refused,
};

/// A refusal: the reason, and where. `index` is the key's index for
/// `resolve`, the write's index in the list being applied for a write, the
/// host field's slot for a host value, and the card's pin count for a pin
/// refusal. For a list write it is the list's index among the card's lists,
/// the model row's counted first. u32: a list is far below 4 billion entries.
pub const Fail = struct { code: Code = .none, index: u32 = 0 };

/// The binder's one operating error; `Fail` says what and where.
pub const Error = error{Refused};

/// The simulator options a model reads through `$simparam`, written into
/// the host fields it declares.
pub const Host = struct {
    /// `.options tnom`, degrees Celsius.
    nom_temp_c: f64 = 27.0,
    reltol: f64 = 1.0e-3,
    /// Amperes.
    abstol: f64 = 1.0e-12,
    /// Volts.
    vntol: f64 = 1.0e-6,
    /// Siemens.
    gmin: f64 = 1.0e-12,
};

/// One instance card, as the binder reads it.
pub const Card = struct {
    /// The card's writes as two parallel columns, in card order (this
    /// instance's rows of `Design.param` and `Design.value`): write k is
    /// `param[k] = value[k]`, and the last write of a parameter wins.
    param: []const ParamId = &.{},
    /// Parallel to `param`.
    value: []const f64 = &.{},
    /// The data files its host settings name.
    files: []const File = &.{},
    /// The data files of the card's model row: a row a model owns applies to
    /// every instance on that model row. The `prepare` step reads them
    /// before `files`.
    model_files: []const File = &.{},
    /// The card's list writes, in the order written: the leading elements
    /// of an array parameter, or a host setting's list for the `prepare`
    /// step.
    lists: []const List = &.{},
    /// The list writes of the card's model row, applied before `lists`.
    model_lists: []const List = &.{},
    /// How many nodes the card connects. u8: no model has 256 ports.
    pins: u8,
    host: Host = .{},
};

/// How far a linked object's blob may be from this compilation's `@sizeOf`:
/// one alignment step of the widest field a Model holds.
const tail_step = 16;

/// Writes the ordinal of each of `keys` (lowercase card keys) into `out`.
/// Fails with `Refused` at the first key that names no parameter and no
/// host key of `d`, `fail` holding `unknown_parameter` and the key's index;
/// the ordinals before it are written. Asserts that `out` is parallel to
/// `keys`.
pub fn resolve(d: *const Descriptor, keys: []const []const u8, out: []ParamId, fail: *Fail) Error!void {
    assert(keys.len == out.len);
    assert(keys.len <= std.math.maxInt(u32));
    for (keys, out, 0..) |key, *o, i| {
        o.* = d.resolve(key) orelse {
            fail.* = .{ .code = .unknown_parameter, .index = @intCast(i) };
            return error.Refused;
        };
    }
}

/// Returns the write a `type=` word makes on `d`: +1 into the polarity
/// parameter for `n` or `npn`, -1 for `p` or `pnp`. Null when `d` has no
/// polarity or `word` is not one of its two words.
pub fn polarityWrite(d: *const Descriptor, word: []const u8) ?Write {
    assert((d.polarity == .none) == (d.polarity_param == .none));
    const words: [2][]const u8 = switch (d.polarity) {
        .none => return null,
        .np => .{ "n", "p" },
        .bjt => .{ "npn", "pnp" },
    };
    assert(@backingInt(d.polarity_param) < d.table.params.len);
    if (std.mem.eql(u8, word, words[0])) return .{ .param = d.polarity_param, .value = 1 };
    if (std.mem.eql(u8, word, words[1])) return .{ .param = d.polarity_param, .value = -1 };
    return null;
}

/// Returns the binder over vtable type `Vt`, which must have the entries
/// `model_size`, `instance_size`, `init_model`, `init_instance`, `derive`
/// and `mark_given` with the types `abi.DeviceVtable` gives them.
pub fn Binder(comptime Vt: type) type {
    comptime {
        for ([_][]const u8{ "model_size", "instance_size", "init_model", "init_instance", "derive", "mark_given" }) |entry| {
            if (!@hasField(Vt, entry)) @compileError("binder: the vtable type has no entry '" ++ entry ++ "'");
        }
    }
    return struct {
        /// Binds one `.model` card: the model's defaults into `model`, then
        /// the writes `param[k] = value[k]` in order, each marked given. `derive` does not run: an
        /// instance's writes come first. `prov`, when given, is reset and
        /// records each write as `model`. Fails with `Refused` at the first
        /// write that names no `Model` parameter (`unknown_parameter`), a
        /// reserved one (`reserved_parameter`), or carries a value that is
        /// not finite or does not fit; the writes before it stay applied.
        /// Asserts that `model` is `vt.model_size` bytes (the linked object's
        /// size: `sameBlob`) and that `param` and `value` are parallel.
        pub fn bindModel(d: *const Descriptor, vt: *const Vt, param: []const ParamId, value: []const f64, model: []u8, prov: ?Provenance, fail: *Fail) Error!void {
            assert(model.len == vt.model_size);
            assert(sameBlob(model.len, d.table.model_size));
            vt.init_model(model.ptr);
            if (prov) |p| p.reset();
            try apply(d, vt, param, value, .model, model, null, prov, fail);
        }

        /// Binds one instance. `model` starts as a copy of `base`, the
        /// blob `bindModel` made for the card's model row, or as the
        /// model's defaults when `base` is null; `instance` starts as the
        /// defaults. Then, in order: the card's writes (a `Model` parameter
        /// lands on this instance's `model`, a host setting is kept for the
        /// `prepare` step), the card's list writes (`model_lists`, then
        /// `lists`: the leading elements of an array parameter; a host
        /// setting's list is kept for the `prepare` step), the host fields
        /// the model declares
        /// (`card.host`, and `port_connected__` with one bit per connected
        /// pin), the descriptor's `prepare` step and the writes it
        /// returns, and the vtable's `derive`. `prov`, when given, is not
        /// reset: it keeps what `bindModel` recorded for `base`.
        /// Fails with `Refused` and a `Fail` for a pin count the model does
        /// not take, a write as `bindModel` refuses it (an `Instance`
        /// parameter is accepted here), a host value that is not finite, or
        /// a `prepare` refusal; with `OutOfMemory` when `scratch` is
        /// exhausted. Everything taken from `scratch` is freed on return.
        /// Asserts the blob sizes.
        pub fn bindInstance(
            d: *const Descriptor,
            vt: *const Vt,
            base: ?[]const u8,
            card: Card,
            scratch: Allocator,
            model: []u8,
            instance: []u8,
            prov: ?Provenance,
            fail: *Fail,
        ) (Error || Allocator.Error)!void {
            assert(model.len == vt.model_size and sameBlob(model.len, d.table.model_size));
            assert(instance.len == vt.instance_size and sameBlob(instance.len, d.table.instance_size));
            if (card.pins > d.pins_shown or card.pins < d.pins_required) {
                fail.* = .{ .code = if (card.pins > d.pins_shown) .too_many_pins else .too_few_pins, .index = card.pins };
                return error.Refused;
            }
            if (base) |b| {
                assert(b.len == model.len);
                @memcpy(model, b);
            } else vt.init_model(model.ptr);
            vt.init_instance(instance.ptr);

            // The host settings, in card order, for the `prepare` step.
            const n_fields = d.table.params.len;
            var n_settings: usize = 0;
            assert(card.param.len == card.value.len);
            for (card.param) |id| n_settings += @intFromBool(isSetting(d, id));
            const settings = try scratch.alloc(Write, n_settings);
            defer scratch.free(settings);
            n_settings = 0;
            for (card.param, card.value) |id, value| if (isSetting(d, id)) {
                settings[n_settings] = .{ .param = id, .value = value };
                n_settings += 1;
            };
            assert(n_settings == settings.len);
            assert(n_fields + d.host_keys.len < @backingInt(ParamId.none));

            try apply(d, vt, card.param, card.value, .instance, model, instance, prov, fail);
            // Lists after numbers: the model row's, then the card's own.
            try applyLists(d, vt, card.model_lists, 0, model, instance, prov, fail);
            try applyLists(d, vt, card.lists, @intCast(card.model_lists.len), model, instance, prov, fail);
            try writeHost(d, card, model, prov, fail);

            if (d.prepare) |prepare| {
                var out: std.ArrayList(Write) = .empty;
                defer out.deinit(scratch);
                // The model row's files and host-setting lists, then the card's.
                const files = try std.mem.concat(scratch, File, &.{ card.model_files, card.files });
                defer scratch.free(files);
                const lists = try settingLists(d, card, scratch);
                defer scratch.free(lists);
                const ctx: descriptor.Prepare = .{ .scratch = scratch, .settings = settings, .files = files, .lists = lists, .pins = card.pins, .out = &out };
                prepare(&ctx) catch |err| switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    error.PrepareRefused => {
                        fail.* = .{ .code = .prepare_refused, .index = 0 };
                        return error.Refused;
                    },
                };
                assert(out.items.len <= std.math.maxInt(u32));
                for (out.items, 0..) |w, k| {
                    if (one(d, vt, w.param, w.value, @intCast(k), .prepare, model, instance, prov)) |code| {
                        fail.* = .{ .code = code, .index = @intCast(k) };
                        return error.Refused;
                    }
                }
            } else if (card.files.len != 0 or card.model_files.len != 0) {
                // A file with no step to read it: the card named a host
                // setting this model does not have.
                fail.* = .{ .code = .unknown_parameter, .index = 0 };
                return error.Refused;
            }
            if (vt.derive) |derive| derive(model.ptr);
        }

        // ---- private ----

        /// Applies the writes `param[k] = value[k]` as `source`, in order,
        /// and stops at the first one refused.
        fn apply(d: *const Descriptor, vt: *const Vt, param: []const ParamId, value: []const f64, source: provenance.Source, model: []u8, instance: ?[]u8, prov: ?Provenance, fail: *Fail) Error!void {
            assert(param.len == value.len);
            assert(param.len <= std.math.maxInt(u32));
            for (param, value, 0..) |id, v, k| {
                if (one(d, vt, id, v, @intCast(k), source, model, instance, prov)) |code| {
                    fail.* = .{ .code = code, .index = @intCast(k) };
                    return error.Refused;
                }
            }
        }

        /// Applies each of `lists` that names an array parameter (or a
        /// scalar, an array of one) and stops at the first one refused;
        /// `base` is the index of `lists[0]` among the card's lists. A list
        /// for a host setting is the `prepare` step's and is left alone.
        fn applyLists(d: *const Descriptor, vt: *const Vt, lists: []const List, base: u32, model: []u8, instance: []u8, prov: ?Provenance, fail: *Fail) Error!void {
            assert(lists.len <= std.math.maxInt(u32) - base);
            assert(sameBlob(model.len, d.table.model_size));
            const table = d.table;
            for (lists, 0..) |list, k| {
                const index: u32 = base + @as(u32, @intCast(k));
                const id = list.param;
                if (isSetting(d, id)) continue;
                const refusal: ?Code = blk: {
                    if (id == .none or @backingInt(id) >= table.params.len) break :blk .unknown_parameter;
                    const first = table.at(id);
                    if (first.flags.reserved) break :blk .reserved_parameter;
                    if (list.values.len > first.span) break :blk .out_of_range;
                    params.writeList(if (first.on == .model) model else instance, table, id, list.values) catch |err| break :blk switch (err) {
                        error.NonFiniteParameter => .non_finite,
                        error.ParameterOutOfRange => .out_of_range,
                    };
                    for (table.params[@backingInt(id)..][0..list.values.len], 0..) |*p, e| {
                        if (p.on == .model and p.given != params.no_given) {
                            if (vt.mark_given) |mark| mark(model.ptr, p.given);
                        }
                        if (prov) |pv| pv.record(@fromBackingInt(@backingInt(id) + @as(u16, @intCast(e))), .list, index);
                    }
                    break :blk null;
                };
                if (refusal) |code| {
                    fail.* = .{ .code = code, .index = index };
                    return error.Refused;
                }
            }
        }

        /// Applies write `k` of a list, `id = value`, as `source`; returns
        /// why it is refused, or null. A host setting on an instance card
        /// is the `prepare` step's and is left alone. `instance` is null
        /// for a model card, where an `Instance` parameter is unknown.
        fn one(d: *const Descriptor, vt: *const Vt, id: ParamId, value: f64, k: u32, source: provenance.Source, model: []u8, instance: ?[]u8, prov: ?Provenance) ?Code {
            assert(source != .default and source != .host);
            assert(sameBlob(model.len, d.table.model_size));
            const table = d.table;
            if (id == .none or @backingInt(id) >= table.params.len) {
                if (source == .instance and isSetting(d, id)) return null;
                return .unknown_parameter;
            }
            const p = table.at(id);
            // The `prepare` step is the device's own code and may write any
            // field; a card may not.
            if (p.flags.reserved and source != .prepare) return .reserved_parameter;
            const blob: []u8 = switch (p.on) {
                .model => model,
                .instance => instance orelse return .unknown_parameter,
            };
            params.write(blob, p, value) catch |err| return switch (err) {
                error.NonFiniteParameter => .non_finite,
                error.ParameterOutOfRange => .out_of_range,
            };
            if (p.on == .model and p.given != params.no_given) {
                if (vt.mark_given) |mark| mark(model.ptr, p.given);
            }
            if (prov) |pv| pv.record(id, source, k);
            return null;
        }
    };
}

// ---- private ----

/// Whether a blob of `len` bytes is the struct this compilation reflected
/// as `reflected` bytes. A linked object owns the blob's true size
/// (`vt.model_size`); it can differ from this compilation's `@sizeOf` by one
/// alignment step, because VerA adds a Debug-only tail field (`su_ok`) to a
/// Model where `contract.validating` is on, and the program root and a
/// device object may disagree on that (bsimsoi_va: 18,168 and 18,176 bytes
/// in a Debug test root). Every field a table row names sits below both
/// sizes; `params.write` asserts each write inside the blob.
/// Known gap, VerA's owner: `su_ok` (VerA src/codegen/device/codegen/model.zig:156)
/// exists where `contract.validating` holds, read from the program root's
/// `vera_validate_contract` (lib/contract/build_config.zig:22-24); main.zig
/// and c_api.zig declare it, the test roots do not. Fixes: declare it in
/// every test root, or make the field unconditional (recommended: one
/// layout in every build, nothing to keep in step).
fn sameBlob(len: usize, reflected: u32) bool {
    const apart = if (len > reflected) len - reflected else reflected - len;
    assert(apart <= @max(len, reflected));
    assert(tail_step >= @alignOf(f64));
    return apart <= tail_step;
}

/// Whether `id` is one of `d`'s host settings: an ordinal past the last
/// field and inside `host_keys`.
fn isSetting(d: *const Descriptor, id: ParamId) bool {
    const n = d.table.params.len;
    assert(n + d.host_keys.len < @backingInt(ParamId.none));
    assert(d.host_keys.len == 0 or d.prepare != null);
    if (id == .none) return false;
    return @backingInt(id) >= n and @backingInt(id) < n + d.host_keys.len;
}

/// The card's host-setting lists for the `prepare` step: the model row's,
/// then the card's own. Caller frees the slice.
fn settingLists(d: *const Descriptor, card: Card, scratch: Allocator) Allocator.Error![]List {
    assert(d.host_keys.len == 0 or d.prepare != null);
    var n: usize = 0;
    for (card.model_lists) |list| n += @intFromBool(isSetting(d, list.param));
    for (card.lists) |list| n += @intFromBool(isSetting(d, list.param));
    const out = try scratch.alloc(List, n);
    n = 0;
    for ([_][]const List{ card.model_lists, card.lists }) |lists| {
        for (lists) |list| if (isSetting(d, list.param)) {
            out[n] = list;
            n += 1;
        };
    }
    assert(n == out.len);
    return out;
}

/// Writes the host fields `d` declares from `card`: the five simulator
/// options, slots 0 to 4, then the pin mask, slot 5.
fn writeHost(d: *const Descriptor, card: Card, model: []u8, prov: ?Provenance, fail: *Fail) Error!void {
    assert(sameBlob(model.len, d.table.model_size));
    assert(card.pins <= d.pins_shown);
    const ids = [_]ParamId{ d.host.nom_temp, d.host.reltol, d.host.abstol, d.host.vntol, d.host.gmin };
    const values = [_]f64{ card.host.nom_temp_c, card.host.reltol, card.host.abstol, card.host.vntol, card.host.gmin };
    for (ids, values, 0..) |id, value, slot| {
        if (id == .none) continue;
        params.write(model, d.table.at(id), value) catch {
            fail.* = .{ .code = .non_finite, .index = @intCast(slot) };
            return error.Refused;
        };
        if (prov) |p| p.record(id, .host, @intCast(slot));
    }
    if (d.host.port_connected != .none) {
        const p = d.table.at(d.host.port_connected);
        assert(p.kind == .u64);
        const cell = model[p.offset..][0..@sizeOf(u64)];
        // Bit k set for each of the card's `pins` leading ports.
        const mask: u64 = if (card.pins >= 64) std.math.maxInt(u64) else (@as(u64, 1) << @intCast(card.pins)) - 1;
        std.mem.bytesAsValue(u64, cell).* = std.mem.bytesToValue(u64, cell) & mask;
        if (prov) |pv| pv.record(d.host.port_connected, .host, ids.len);
    }
}
