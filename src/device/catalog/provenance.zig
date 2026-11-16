//! Provenance of one bound instance: the binder's writes in, one row per
//! parameter out saying which source wrote the value the blob now holds
//! and which entry of that source's list it was. The caller owns the two
//! columns and reuses them from one instance to the next.
//! Cites nothing: ESPice's own bookkeeping.
//!
//! Contents:
//! - `pub const Source = enum(u8)`
//! - `pub const no_write: u32`
//! - `pub const Provenance = struct` (`init`, `reset`, `record`, `sourceOf`, `writeOf`, `count`)

const std = @import("std");
const assert = std.debug.assert;
const ParamId = @import("params.zig").ParamId;

/// Where a parameter's value came from, in the order the binder applies
/// them: a later source overwrites an earlier one.
pub const Source = enum(u8) {
    /// The model's declared default: nothing wrote the parameter.
    default,
    /// The `.model` card's write list.
    model,
    /// The instance card's write list.
    instance,
    /// A list write to an array parameter, the model row's or the
    /// instance's: `write` is the list's index among the card's lists, the
    /// model row's counted first.
    list,
    /// A host field: the simulator options or the pin mask.
    host,
    /// The descriptor's `prepare` step.
    prepare,
};

/// `Provenance.write` of a parameter nothing wrote.
pub const no_write: u32 = std.math.maxInt(u32);

/// One instance's provenance, a column per fact, indexed by parameter
/// ordinal. u32 write index: a card's write list is far below 4 billion.
pub const Provenance = struct {
    source: []Source,
    write: []u32,

    /// Returns the provenance over the caller's columns, every parameter
    /// at `default`. Asserts that the columns have one length.
    pub fn init(source: []Source, write: []u32) Provenance {
        assert(source.len == write.len);
        const p: Provenance = .{ .source = source, .write = write };
        p.reset();
        assert(p.count(.default) == source.len);
        return p;
    }

    /// Returns every parameter to `default` with `no_write`.
    pub fn reset(p: Provenance) void {
        assert(p.source.len == p.write.len);
        @memset(p.source, .default);
        @memset(p.write, no_write);
        assert(p.source.len == 0 or p.write[0] == no_write);
    }

    /// Records that entry `write` of `source`'s list wrote parameter `id`;
    /// the last record of a parameter wins. Asserts that `id` is in range
    /// and that `source` is not `default`.
    pub fn record(p: Provenance, id: ParamId, source: Source, write: u32) void {
        assert(@backingInt(id) < p.source.len);
        assert(source != .default);
        assert(write != no_write);
        p.source[@backingInt(id)] = source;
        p.write[@backingInt(id)] = write;
    }

    /// Returns the source of parameter `id`'s value.
    pub fn sourceOf(p: Provenance, id: ParamId) Source {
        assert(@backingInt(id) < p.source.len);
        assert(p.source.len == p.write.len);
        return p.source[@backingInt(id)];
    }

    /// Returns which entry of its source's list wrote parameter `id`, or
    /// `no_write` for a default.
    pub fn writeOf(p: Provenance, id: ParamId) u32 {
        assert(@backingInt(id) < p.write.len);
        const w = p.write[@backingInt(id)];
        assert((w == no_write) == (p.source[@backingInt(id)] == .default));
        return w;
    }

    /// Returns how many parameters `source` wrote last.
    pub fn count(p: Provenance, source: Source) usize {
        assert(p.source.len == p.write.len);
        var n: usize = 0;
        for (p.source) |s| n += @intFromBool(s == source);
        assert(n <= p.source.len);
        return n;
    }
};
