//! Owner ranges over a table sorted as `Design.text_writes` and
//! `Design.list_writes` are (spec A2, `src/core/design.zig`): the rows a
//! model owns first, by model; then the rows instances own, by batch, then
//! by instance; one owner's rows in the order written. In: any row type
//! with the fields `model` (an enum with `none`), `batch` and `instance`.
//! Out: a model's rows as one `Range`, found by binary search, and the
//! instances' rows as a `Walk` that moves once through the table beside
//! the batches. The binder hands a model's range to every instance on that
//! model row. Cites: spec A2's sort order; no outside source.
//!
//! Contents:
//! - `pub const Range = struct`
//! - `pub fn modelCount(comptime Row: type, rows: []const Row) u32`
//! - `pub fn modelRange(comptime Row: type, rows: []const Row, model: @FieldType(Row, "model")) Range`
//! - `pub fn Walk(comptime Row: type) type` (`init`, `next`, `done`)

const std = @import("std");
const assert = std.debug.assert;

/// Rows `start .. start + len` of a table. u32: a table is below 2^32 rows,
/// as `core.expr.Span` has it.
pub const Range = struct { start: u32 = 0, len: u32 = 0 };

/// Returns how many leading rows of `rows` a model owns; the rows after
/// them are the instances'. O(log rows).
pub fn modelCount(comptime Row: type, rows: []const Row) u32 {
    assert(rows.len <= std.math.maxInt(u32));
    var lo: usize = 0;
    var hi: usize = rows.len;
    // Halves the range a turn: at most 33 turns.
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        if (rows[mid].model != .none) lo = mid + 1 else hi = mid;
    }
    assert(lo == rows.len or rows[lo].model == .none);
    return @intCast(lo);
}

/// Returns the rows model `model` owns, an empty range where they would
/// sit when it owns none. O(log rows). Asserts that `model` is not `none`.
pub fn modelRange(comptime Row: type, rows: []const Row, model: @FieldType(Row, "model")) Range {
    assert(model != .none);
    const owned = rows[0..modelCount(Row, rows)];
    const start = bound(Row, owned, @backingInt(model));
    const end = if (@backingInt(model) == std.math.maxInt(u32) - 1) @as(u32, @intCast(owned.len)) else bound(Row, owned, @backingInt(model) + 1);
    assert(start <= end);
    return .{ .start = start, .len = end - start };
}

/// The walk through the instances' rows, in step with the batches: one pass
/// over the table for a whole design.
pub fn Walk(comptime Row: type) type {
    return struct {
        rows: []const Row,
        /// The next row no instance has taken yet.
        at: u32,

        const Self = @This();

        /// Returns the walk at the first row an instance owns.
        pub fn init(rows: []const Row) Self {
            const first = modelCount(Row, rows);
            assert(first <= rows.len);
            assert(first == rows.len or rows[first].model == .none);
            return .{ .rows = rows, .at = first };
        }

        /// Returns the rows instance `instance` of batch `batch` owns, an
        /// empty range when it owns none, and moves past them. Call it for
        /// every instance of every batch in ascending (batch, instance)
        /// order. Asserts that no row of an earlier instance was left
        /// behind.
        pub fn next(w: *Self, batch: u32, instance: u32) Range {
            const start = w.at;
            assert(start <= w.rows.len);
            if (start < w.rows.len) {
                const row = w.rows[start];
                assert(row.batch > batch or (row.batch == batch and row.instance >= instance));
            }
            // One row a turn; a run is this instance's rows, a handful.
            while (w.at < w.rows.len and w.rows[w.at].batch == batch and w.rows[w.at].instance == instance) w.at += 1;
            return .{ .start = start, .len = w.at - start };
        }

        /// Returns whether every row has been taken.
        pub fn done(w: *const Self) bool {
            assert(w.at <= w.rows.len);
            assert(w.at >= modelCount(Row, w.rows));
            return w.at == w.rows.len;
        }
    };
}

// ---- private ----

/// The index of the first of `owned` (model rows, sorted by model) whose
/// model id is `key` or more; `owned.len` when there is none.
fn bound(comptime Row: type, owned: []const Row, key: u32) u32 {
    assert(owned.len <= std.math.maxInt(u32));
    var lo: usize = 0;
    var hi: usize = owned.len;
    // Halves the range a turn: at most 33 turns.
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        if (@backingInt(owned[mid].model) < key) lo = mid + 1 else hi = mid;
    }
    assert(lo == owned.len or @backingInt(owned[lo].model) >= key);
    return @intCast(lo);
}
