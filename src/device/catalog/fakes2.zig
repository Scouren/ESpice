//! A fake model with array parameters, for the list tests: test support, no
//! product code. Shaped like the generated `sparam_1`
//! (ESPice-verify/.zig-cache/o/9e610b28807a3a4ecd9cee6b8a69afac/sparam_1.zig
//! lines 1419-1468: `dZ5b0Z5d`, then `denZ5b0Z5d` and its elements in index
//! order, then `numZ5b0Z5d`), with one array of each layout the binder
//! tells apart. Cites: VerA's generated models; no outside source.
//!
//! Contents:
//! - `pub const cpl` (with the generated declarations it needs: `U`,
//!   `num_ports`, `Model` with `given_params` and `setGiven`, `Instance`,
//!   `derive`)
//! - `pub const models`
//! - `pub const rows: [1]descriptor.Select`
//! - `pub fn prepareCpl(p: *const descriptor.Prepare) descriptor.PrepareError!void`
//! - `pub fn getter(comptime name: []const u8) *const fn () callconv(.c) *const anyopaque`

const std = @import("std");
const assert = std.debug.assert;
const params = @import("params.zig");
const descriptor = @import("descriptor.zig");
const fakes = @import("fakes.zig");
const fakes2 = @import("fakes2.zig");

/// A coupled line as the catalog sees it: `r` is four `f64` elements at
/// consecutive offsets (dense), `n` two `i32` elements (not dense), `k` one
/// element. `derive` folds `r` into `sum`.
pub const cpl = struct {
    pub const U = enum(u8) { a, b };
    pub const num_ports: usize = 2;

    pub const Model = struct {
        gain: f64 = 1.0,
        rZ5b0Z5d: f64 = 0.0,
        rZ5b1Z5d: f64 = 0.0,
        rZ5b2Z5d: f64 = 0.0,
        rZ5b3Z5d: f64 = 0.0,
        nZ5b0Z5d: i32 = 1,
        nZ5b1Z5d: i32 = 2,
        kZ5b0Z5d: f64 = 0.5,
        tail: f64 = 9.0,
        sum: f64 = 0.0,
        given__: std.StaticBitSet(2) = .empty,
        temperature__: f64 = 300.15,

        pub const given_params = [_][]const u8{ "rZ5b1Z5d", "tail" };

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
        model.sum = model.rZ5b0Z5d + model.rZ5b1Z5d + model.rZ5b2Z5d + model.rZ5b3Z5d;
    }
};

/// The fake `models` module of the list tests.
pub const models = struct {
    pub const cpl = fakes2.cpl;
};

/// The select row: two host settings, `data` (a file) and `wave` (a list).
pub const rows = [_]descriptor.Select{
    .{ .model = "cpl", .primitive = "cpl", .host_keys = &.{ "data", "wave" }, .prepare = prepareCpl },
};

/// The fake data step. Every `wave` list is time and value pairs: `gain`
/// becomes the sum of all their values, in order. Every file holds one
/// number, which becomes `tail`. Refuses a `wave` list of odd length and a
/// file that is no number.
pub fn prepareCpl(p: *const descriptor.Prepare) descriptor.PrepareError!void {
    const table = comptime params.tableOf(fakes2.cpl.Model, fakes2.cpl.Instance);
    const gain = comptime table.find("gain").?;
    const tail = comptime table.find("tail").?;
    var total: f64 = 0;
    for (p.lists) |list| {
        // Host key 1 of the cpl row is `wave`.
        assert(@backingInt(list.param) == table.params.len + 1);
        if (list.values.len % 2 != 0) return error.PrepareRefused;
        for (list.values) |v| total += v;
    }
    if (p.lists.len != 0) try p.out.append(p.scratch, .{ .param = gain, .value = total });
    for (p.files) |file| {
        const value = std.fmt.parseFloat(f64, file.bytes) catch return error.PrepareRefused;
        try p.out.append(p.scratch, .{ .param = tail, .value = value });
    }
    assert(p.out.items.len <= 1 + p.files.len);
}

/// The catalog's vtable getter for fake model `name`.
pub fn getter(comptime name: []const u8) *const fn () callconv(.c) *const anyopaque {
    const G = struct {
        fn get() callconv(.c) *const anyopaque {
            return fakes.vtableOf(@field(models, name), name);
        }
    };
    return &G.get;
}
