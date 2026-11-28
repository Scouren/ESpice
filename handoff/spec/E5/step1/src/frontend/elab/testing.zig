//! Test support of the elaborator: no product code. In: a scope and a
//! span of the rows it keeps; one instance's parameter values. Out: the
//! rows as words a test compares, the environment `core.expr.eval` reads
//! those values through, and a small device table in place of the
//! catalog's.
//! Cites: none.
//!
//! Contents:
//! - `pub const Frame`: `leaf`, `draw`
//! - `pub const Fake`: `resolve`; `pub const fakes`
//! - `pub fn words(a: std.mem.Allocator, s: *const globals.Scope, span: core.expr.Span) ![]const u8`

const std = @import("std");
const core = @import("core");
const globals = @import("globals.zig");

/// What a tape reads of one instance of a subcircuit: `slots[k]` is the
/// value of its parameter slot k. Every other leaf is NaN, and a
/// distribution is its nominal.
pub const Frame = struct {
    slots: []const f64,

    /// The value of leaf row `op`: a `slot`'s value, NaN for any other.
    pub fn leaf(f: Frame, op: core.expr.Op, index: usize) f64 {
        _ = index;
        return if (op.code == .slot) f.slots[op.a] else std.math.nan(f64);
    }

    /// The nominal value of a distribution call, `args[0]`.
    pub fn draw(f: Frame, index: usize, code: core.expr.Code, args: []const f64) f64 {
        _ = .{ f, index, code };
        return args[0];
    }
};

/// A device as the catalog's `Descriptor` shows it: the fields and the
/// method the elaborator reads. A key's ordinal is its place in `keys`.
pub const Fake = struct {
    primitive: []const u8,
    pins_shown: u8,
    pins_required: u8,
    keys: []const []const u8,

    /// The ordinal of `key`, its place in `keys`; null for none.
    pub fn resolve(d: *const Fake, key: []const u8) ?core.design.ParamId {
        for (d.keys, 0..) |k, i| {
            const id: core.design.ParamId = @fromBackingInt(@as(u16, @intCast(i)));
            if (std.mem.eql(u8, k, key)) return id;
        }
        return null;
    }
};

/// The tests' device table, rows 0 to 7. Every row that may take a
/// multiplier has one, so which devices take the product above them is
/// decided by the expansion's rule alone: `vcvs` and `vsource` have an
/// `mfactor` and still take none. `vccs` has its own `m`; `inductor`
/// has neither, and shows three pins where it needs two.
pub const fakes = [_]Fake{
    .{ .primitive = "resistor", .pins_shown = 2, .pins_required = 2, .keys = &.{ "r", "tc1", "mfactor" } },
    .{ .primitive = "capacitor", .pins_shown = 2, .pins_required = 2, .keys = &.{ "c", "mfactor" } },
    .{ .primitive = "vcvs", .pins_shown = 4, .pins_required = 4, .keys = &.{ "gain", "mfactor" } },
    .{ .primitive = "vccs", .pins_shown = 4, .pins_required = 4, .keys = &.{ "gain", "m" } },
    .{ .primitive = "vsource", .pins_shown = 2, .pins_required = 2, .keys = &.{ "dc", "mfactor" } },
    .{ .primitive = "isource", .pins_shown = 2, .pins_required = 2, .keys = &.{ "dc", "mfactor" } },
    .{ .primitive = "inductor", .pins_shown = 3, .pins_required = 2, .keys = &.{"l"} },
    .{ .primitive = "tline", .pins_shown = 4, .pins_required = 4, .keys = &.{ "z0", "td", "f", "nl" } },
};

/// The rows `span` of `s.kept` as words separated by blanks: a constant
/// that is a whole number as that number, any other constant as `num`;
/// `slot` and `live` with their row; any other row as its code.
pub fn words(a: std.mem.Allocator, s: *const globals.Scope, span: core.expr.Span) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (s.kept.items[span.start..][0..span.len], 0..) |op, i| {
        if (i > 0) try out.append(a, ' ');
        const whole = op.code == .num and @floor(s.out.consts.items[op.a]) == s.out.consts.items[op.a] and @abs(s.out.consts.items[op.a]) < 1e15;
        switch (op.code) {
            .slot => try out.print(a, "slot{d}", .{op.a}),
            .live => try out.print(a, "live{d}", .{op.a}),
            else => if (whole) try out.print(a, "{d}", .{@as(i64, @intFromFloat(s.out.consts.items[op.a]))}) else try out.print(a, "{t}", .{op.code}),
        }
    }
    return out.items;
}
