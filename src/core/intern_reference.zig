//! Test support: the name pool as it was before its purpose-built table.
//! Strings in, the ids `intern.InternPool` must hand out. It is the oracle
//! of `intern.zig`'s differential test and the baseline `intern_bench.zig`
//! times against; nothing in the engine imports it. Layout: the same bytes
//! and offsets, and a std hash set keyed by the id that hashes the stored
//! bytes on demand, so growing the set hashes every name again in slot
//! order, a random walk over the buffer.
//! Cites: none.
//!
//! Contents:
//! - `pub const ReferencePool = struct`
//! - `ReferencePool.deinit(p: *ReferencePool, gpa: Allocator) void`
//! - `ReferencePool.intern(p: *ReferencePool, gpa: Allocator, s: []const u8) Allocator.Error!Name`
//! - `ReferencePool.reserve(p: *ReferencePool, gpa: Allocator, names: u32) Allocator.Error!void`
//! - `ReferencePool.find(p: *const ReferencePool, s: []const u8) ?Name`
//! - `ReferencePool.str(p: *const ReferencePool, n: Name) []const u8`
//! - `Context.hash`, `Context.eql`, `Adapter.hash`, `Adapter.eql`: the set's hooks

const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const pool = @import("intern.zig");
const Name = pool.Name;

/// Deduplicating string table over `std.HashMapUnmanaged`. Invariant: `offs`
/// is empty or holds one entry more than the pool has names, ascending,
/// ending at `bytes.items.len`; the set holds exactly the ids
/// `0..offs.len - 1`.
pub const ReferencePool = struct {
    bytes: std.ArrayList(u8) = .empty,
    /// `offs[i]` starts name i; one trailing entry ends the last name.
    offs: std.ArrayList(u32) = .empty,
    map: std.HashMapUnmanaged(Name, void, Context, std.hash_map.default_max_load_percentage) = .empty,

    /// Frees the pool's storage; every `str` slice dies with it.
    pub fn deinit(p: *ReferencePool, gpa: Allocator) void {
        p.bytes.deinit(gpa);
        p.offs.deinit(gpa);
        p.map.deinit(gpa);
        p.* = undefined;
    }

    /// Returns the id of `s`, adding it on first sight. Invalidates slices
    /// returned by `str` when it adds. Fails with `error.OutOfMemory` when
    /// memory runs out or the pool would pass `intern.bytes_max`.
    pub fn intern(p: *ReferencePool, gpa: Allocator, s: []const u8) Allocator.Error!Name {
        if (p.offs.items.len == 0) try p.offs.append(gpa, 0);
        assert(p.offs.items.len == p.map.count() + 1);

        const gop = try p.map.getOrPutContextAdapted(gpa, s, Adapter{ .pool = p }, .{ .pool = p });
        if (gop.found_existing) return gop.key_ptr.*;
        errdefer p.map.removeByPtr(gop.key_ptr);

        if (s.len > pool.bytes_max - p.bytes.items.len) return error.OutOfMemory;
        const n: Name = @fromBackingInt(@intCast(p.offs.items.len - 1));
        try p.bytes.appendSlice(gpa, s);
        errdefer p.bytes.shrinkRetainingCapacity(p.bytes.items.len - s.len);

        try p.offs.append(gpa, @intCast(p.bytes.items.len));
        gop.key_ptr.* = n;
        assert(p.offs.items.len == n.index() + 2);
        assert(p.str(n).len == s.len);
        return n;
    }

    /// Pre-sizes the set and the offsets for `names` distinct names in all,
    /// so interning that many grows neither.
    pub fn reserve(p: *ReferencePool, gpa: Allocator, names: u32) Allocator.Error!void {
        try p.map.ensureTotalCapacityContext(gpa, names, .{ .pool = p });
        try p.offs.ensureTotalCapacity(gpa, @as(usize, names) + 1);
        assert(p.offs.capacity > names);
    }

    /// Returns the id of `s` if it was interned, without adding it.
    pub fn find(p: *const ReferencePool, s: []const u8) ?Name {
        const n = p.map.getKeyAdapted(s, Adapter{ .pool = p }) orelse return null;
        assert(n.index() + 1 < p.offs.items.len);
        return n;
    }

    /// Returns the bytes of `n`. Valid until the next `intern` that adds a
    /// name. Asserts that `n` is an id this pool handed out.
    pub fn str(p: *const ReferencePool, n: Name) []const u8 {
        assert(n.index() + 1 < p.offs.items.len);
        const start = p.offs.items[n.index()];
        const end = p.offs.items[n.index() + 1];
        assert(start <= end);
        return p.bytes.items[start..end];
    }

    // ---- private ----

    /// Hashes a stored name through the offsets, so a key is just its id.
    const Context = struct {
        pool: *const ReferencePool,

        pub fn hash(ctx: Context, n: Name) u64 {
            return std.hash_map.hashString(ctx.pool.str(n));
        }

        pub fn eql(_: Context, a: Name, b: Name) bool {
            return a == b;
        }
    };

    /// Looks a string up against stored ids without interning it.
    const Adapter = struct {
        pool: *const ReferencePool,

        pub fn hash(_: Adapter, s: []const u8) u64 {
            return std.hash_map.hashString(s);
        }

        pub fn eql(ctx: Adapter, s: []const u8, n: Name) bool {
            return std.mem.eql(u8, s, ctx.pool.str(n));
        }
    };
};
