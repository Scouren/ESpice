//! The one builder of `Variants` rows. In: one variant at a time (its
//! label, what made it, its temperature, its axis value and its parameter
//! writes). Out: the `Variants` table over the rows so far. Every planner
//! of `.step`, `.data`, Monte Carlo and `.alter` rows appends here, so the
//! table's invariants (parallel columns, one `starts` entry more than
//! rows) have one writer.
//! Cites: deck.zig `Variants` (the table's layout).
//!
//! Contents:
//! - `pub const Row = struct`
//! - `pub const Builder = struct`: `deinit`, `add`, `view`

const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const Variants = @import("deck.zig").Variants;

/// One variant as its planner states it. `refs` and `values` are
/// parallel: parameter `refs[i]` takes `values[i]`.
pub const Row = struct {
    /// Plot-name suffix without parentheses: `p=1.5`, `monte=3`.
    label: []const u8,
    kind: Variants.Kind,
    /// Circuit temperature in °C, or null for the deck's.
    temp_c: ?f64 = null,
    /// The variant's value of the first swept name.
    axis: f64 = 0,
    refs: []const u32 = &.{},
    values: []const f64 = &.{},
};

/// The table under construction. Start from `.{}`; free with `deinit`.
/// Labels are borrowed, not copied: they must outlive every `view`.
pub const Builder = struct {
    labels: std.ArrayList([]const u8) = .empty,
    temp_c: std.ArrayList(?f64) = .empty,
    axis: std.ArrayList(f64) = .empty,
    starts: std.ArrayList(u32) = .empty,
    refs: std.ArrayList(u32) = .empty,
    values: std.ArrayList(f64) = .empty,
    kinds: std.ArrayList(Variants.Kind) = .empty,

    /// Frees the columns; every `view` dies with them.
    pub fn deinit(b: *Builder, gpa: Allocator) void {
        assert(b.refs.items.len == b.values.items.len);
        assert(b.labels.items.len == b.kinds.items.len);
        b.labels.deinit(gpa);
        b.temp_c.deinit(gpa);
        b.axis.deinit(gpa);
        b.starts.deinit(gpa);
        b.refs.deinit(gpa);
        b.values.deinit(gpa);
        b.kinds.deinit(gpa);
        b.* = undefined;
    }

    /// Appends `row` and returns its variant index. Fails with
    /// `OutOfMemory`, leaving the table as it was; fails with
    /// `error.Overflow` when the writes would pass u32 rows. Asserts that
    /// `row.refs` and `row.values` have equal lengths.
    pub fn add(b: *Builder, gpa: Allocator, row: Row) (Allocator.Error || error{Overflow})!u32 {
        assert(row.refs.len == row.values.len);
        assert(b.refs.items.len == b.values.items.len);
        const index = b.labels.items.len;
        if (index >= std.math.maxInt(u32)) return error.Overflow;
        if (row.refs.len > std.math.maxInt(u32) - b.refs.items.len) return error.Overflow;
        // Everything fallible first: the appends below cannot fail.
        try b.labels.ensureUnusedCapacity(gpa, 1);
        try b.temp_c.ensureUnusedCapacity(gpa, 1);
        try b.axis.ensureUnusedCapacity(gpa, 1);
        try b.kinds.ensureUnusedCapacity(gpa, 1);
        try b.starts.ensureUnusedCapacity(gpa, 2);
        try b.refs.ensureUnusedCapacity(gpa, row.refs.len);
        try b.values.ensureUnusedCapacity(gpa, row.values.len);
        if (b.starts.items.len == 0) b.starts.appendAssumeCapacity(0);
        b.labels.appendAssumeCapacity(row.label);
        b.temp_c.appendAssumeCapacity(row.temp_c);
        b.axis.appendAssumeCapacity(row.axis);
        b.kinds.appendAssumeCapacity(row.kind);
        b.refs.appendSliceAssumeCapacity(row.refs);
        b.values.appendSliceAssumeCapacity(row.values);
        b.starts.appendAssumeCapacity(@intCast(b.refs.items.len));
        assert(b.starts.items.len == b.labels.items.len + 1);
        return @intCast(index);
    }

    /// The table over the rows so far. It borrows the builder's columns:
    /// valid until the next `add` or `deinit`.
    pub fn view(b: *const Builder) Variants {
        assert(b.refs.items.len == b.values.items.len);
        assert(b.labels.items.len == 0 or b.starts.items.len == b.labels.items.len + 1);
        return .{
            .labels = b.labels.items,
            .temp_c = b.temp_c.items,
            .axis = b.axis.items,
            .starts = if (b.labels.items.len == 0) &.{} else b.starts.items,
            .refs = b.refs.items,
            .values = b.values.items,
            .kinds = b.kinds.items,
        };
    }
};

test {
    _ = @import("tests/variants.zig");
}
