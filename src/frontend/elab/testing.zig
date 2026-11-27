//! Test support of the elaborator: no product code. In: a scope and a
//! span of the rows it keeps; one instance's parameter values. Out: the
//! rows as words a test compares, and the environment `core.expr.eval`
//! reads those values through.
//! Cites: none.
//!
//! Contents:
//! - `pub const Frame`: `leaf`, `draw`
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
