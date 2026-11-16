//! Net and device names, each stored once. Strings in, dense `Name` ids out,
//! in first-seen order. Layout: every name's bytes back to back in one
//! buffer, a u32 start offset per name (plus one closing offset), and an
//! open-addressing table in two columns: one byte of a name's hash per
//! slot, and the id that slot holds. A probe tests the byte of the hash's
//! home slot, then compares the `window_bytes` tag bytes from there in one
//! vector; it reads an id, then a name's bytes, only where a byte matches.
//! Growth hashes the names again in id order, one pass over the buffer from
//! front to back.
//! Cites: none (a plain intern table). The hash is `std.hash.Wyhash`; the
//! word reads that compare a name of up to 16 bytes are its small-key reads.
//!
//! Contents:
//! - `pub const Name = enum(u32) { _ }`, `Name.index(n: Name) u32`
//! - `pub const bytes_max: usize`
//! - `pub const InternPool = struct`
//! - `InternPool.deinit(p: *InternPool, gpa: Allocator) void`
//! - `InternPool.intern(p: *InternPool, gpa: Allocator, s: []const u8) Allocator.Error!Name`
//! - `InternPool.internMany(p: *InternPool, gpa: Allocator, names: []const []const u8, out: []Name) Allocator.Error!void`
//! - `InternPool.reserve(p: *InternPool, gpa: Allocator, names: u32) Allocator.Error!void`
//! - `InternPool.find(p: *const InternPool, s: []const u8) ?Name`
//! - `InternPool.prefetch(p: *const InternPool, s: []const u8) void`
//! - `InternPool.str(p: *const InternPool, n: Name) []const u8`

const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;

/// Dense id of an interned name, in first-seen order.
pub const Name = enum(u32) {
    _,

    /// The id as a row index into tables kept parallel to the pool.
    pub inline fn index(n: Name) u32 {
        return @backingInt(n);
    }
};

/// Most name bytes one pool holds, the reach of a u32 offset with one id to
/// spare: past it `intern` fails instead of wrapping an offset.
pub const bytes_max: usize = std.math.maxInt(u32) - 1;

/// Deduplicating string table. Invariant: `offs` is empty or holds one entry
/// more than the pool has names, ascending, ending at `bytes.items.len`;
/// `tags` and `ids` have one length, at least two slots per name, and the
/// slots whose tag is not 0 hold exactly the pool's ids, each once, each at
/// or after its name's home slot with no empty slot between. Change it
/// only through its methods.
pub const InternPool = struct {
    bytes: std.ArrayList(u8) = .empty,
    /// `offs[i]` starts name i; one trailing entry ends the last name.
    offs: std.ArrayList(u32) = .empty,
    /// The table's probe column: 0 for an empty slot, else `tagOf` the hash
    /// of the name in the slot. One byte a slot keeps it in the cache.
    tags: []u8 = &.{},
    /// The table's ids: `ids[i]` is set where `tags[i]` is not 0.
    ids: []Name = &.{},

    /// Frees the pool's storage; every `str` slice dies with it.
    pub fn deinit(p: *InternPool, gpa: Allocator) void {
        assert(p.tags.len == p.ids.len);
        p.bytes.deinit(gpa);
        p.offs.deinit(gpa);
        gpa.free(p.tags);
        gpa.free(p.ids);
        p.* = undefined;
    }

    /// Returns the id of `s`, adding it on first sight. Invalidates slices
    /// returned by `str` when it adds. Fails with `error.OutOfMemory` when
    /// memory runs out or the pool would pass `bytes_max`; the pool is then
    /// unchanged but for capacity and, on the first call, the opening offset.
    /// Inline: the lookup of a name the pool holds runs in the caller.
    pub inline fn intern(p: *InternPool, gpa: Allocator, s: []const u8) Allocator.Error!Name {
        const k = keyOf(s);
        var at: usize = undefined;
        if (p.seek(s, k, &at)) |n| return n;
        return p.add(gpa, s, k.hash, at);
    }

    /// Interns `names` in order: `out[i]` becomes what `intern` returns for
    /// `names[i]`, so the ids are those of one `intern` call per name. It
    /// hashes a round of names and starts loading their slots before it
    /// probes the first, so the table's cache misses overlap: faster than
    /// `intern` once the table has outgrown the cache, no faster before.
    /// Asserts `names.len == out.len`. On `error.OutOfMemory` the names
    /// before the failing one stay interned with their ids in `out`, and
    /// the rest of `out` is undefined.
    pub fn internMany(p: *InternPool, gpa: Allocator, names: []const []const u8, out: []Name) Allocator.Error!void {
        assert(names.len == out.len);
        // One array per field of `Key`: a round's keys are written by one
        // loop and read by the next.
        var hashes: [round_names]u32 = undefined;
        var words0: [round_names]u64 = undefined;
        var words1: [round_names]u64 = undefined;
        for (0..@divCeil(names.len, round_names)) |r| {
            const done = r * round_names;
            assert(done < names.len);
            const round = names[done..@min(done + round_names, names.len)];
            assert(round.len >= 1);
            for (round, hashes[0..round.len], words0[0..round.len], words1[0..round.len]) |s, *hash, *w0, *w1| {
                const k = keyOf(s);
                hash.* = k.hash;
                w0.* = k.words[0];
                w1.* = k.words[1];
                p.prefetchSlot(k.hash);
            }
            for (round, hashes[0..round.len], words0[0..round.len], words1[0..round.len], out[done..][0..round.len]) |s, hash, w0, w1, *o| {
                var at: usize = undefined;
                o.* = p.seek(s, .{ .hash = hash, .words = .{ w0, w1 } }, &at) orelse try p.add(gpa, s, hash, at);
            }
        }
    }

    /// Pre-sizes the table and the offsets for `names` distinct names in
    /// all, so interning that many grows neither. A count above the real
    /// one costs 10 bytes a name and no time. Only capacity changes, also
    /// on error. Fails with `error.OutOfMemory` also when `names` needs
    /// more than `slots_max` slots.
    pub fn reserve(p: *InternPool, gpa: Allocator, names: u32) Allocator.Error!void {
        const want = std.math.mul(usize, names, 2) catch return error.OutOfMemory;
        if (want > slots_max) return error.OutOfMemory;
        try p.offs.ensureTotalCapacity(gpa, @as(usize, names) + 1);
        if (want > p.tags.len) try p.rebuild(gpa, @max(slots_min, want));
        assert(p.offs.capacity > names);
        assert(p.tags.len >= want);
    }

    /// Returns the id of `s` if it was interned, without adding it.
    pub fn find(p: *const InternPool, s: []const u8) ?Name {
        var at: usize = undefined;
        const n = p.seek(s, keyOf(s), &at) orelse return null;
        assert(n.index() + 1 < p.offs.items.len);
        assert(p.str(n).len == s.len);
        return n;
    }

    /// Starts loading the table slot `intern(s)` probes first, so a caller
    /// that knows its next names overlaps their cache misses with other
    /// work. A hint: it changes nothing, and does nothing on an empty pool.
    /// It hashes `s`, as the `intern` that follows does again.
    pub fn prefetch(p: *const InternPool, s: []const u8) void {
        assert(p.tags.len == p.ids.len);
        p.prefetchSlot(keyOf(s).hash);
    }

    /// Returns the bytes of `n`. Valid until the next `intern` that adds a
    /// name. Asserts that `n` is an id this pool handed out.
    pub fn str(p: *const InternPool, n: Name) []const u8 {
        assert(n.index() + 1 < p.offs.items.len);
        const start = p.offs.items[n.index()];
        const end = p.offs.items[n.index() + 1];
        assert(start <= end);
        return p.bytes.items[start..end];
    }

    // ---- private ----

    /// The id of `s` when the table holds it; `k` is `keyOf(s)`. Otherwise
    /// null, and `at` is the empty slot `s` belongs in (0 when the table has
    /// no slots). The vector form of `seekScalar`, which is its oracle and
    /// its tail: one byte for the home slot, where three finds in four
    /// end, then one compare of a window of tag bytes for the rest, so a
    /// new name finds its empty slot without a branch per slot walked.
    inline fn seek(p: *const InternPool, s: []const u8, k: Key, at: *usize) ?Name {
        const tags = p.tags;
        assert(tags.len == p.ids.len);
        if (tags.len < window_bytes) return p.seekScalar(s, k, at);
        const tag = tagOf(k.hash);
        const first = home(k.hash, tags.len);
        if (tags[first] == tag and p.holds(p.ids[first], s, k)) return p.ids[first];
        if (first <= tags.len - window_bytes) {
            const Window = @Vector(window_bytes, u8);
            const Mask = @Int(.unsigned, window_bytes);
            const window: Window = tags[first..][0..window_bytes].*;
            // Bit i is slot `first + i`.
            const empties: Mask = @bitCast(window == @as(Window, @splat(0)));
            if (empties != 0) {
                // Only a slot before the first empty one can hold the name.
                var matches = @as(Mask, @bitCast(window == @as(Window, @splat(tag)))) & ((empties & (0 -% empties)) -% 1);
                while (matches != 0) : (matches &= matches - 1) {
                    const i = first + @ctz(matches);
                    if (p.holds(p.ids[i], s, k)) return p.ids[i];
                }
                at.* = first + @ctz(empties);
                assert(tags[at.*] == 0);
                return null;
            }
        }
        // A window that would run off the table's end, or one with no
        // empty slot in it.
        return p.seekScalar(s, k, at);
    }

    /// `seek` one slot at a time: the reference form, the one that wraps
    /// at the table's end, and the whole probe of a table shorter than a
    /// window.
    fn seekScalar(p: *const InternPool, s: []const u8, k: Key, at: *usize) ?Name {
        const tags = p.tags;
        assert(tags.len == p.ids.len);
        const tag = tagOf(k.hash);
        var i: usize = if (tags.len == 0) 0 else home(k.hash, tags.len);
        // Bounded by the table; it ends far sooner, half the slots are empty.
        for (0..tags.len) |_| {
            if (tags[i] == 0) break;
            if (tags[i] == tag and p.holds(p.ids[i], s, k)) return p.ids[i];
            i += 1;
            if (i == tags.len) i = 0;
        }
        assert(tags.len == 0 or tags[i] == 0);
        at.* = i;
        return null;
    }

    /// Whether name `n` is `s`; `k` is `keyOf(s)`. Names of up to
    /// `image_bytes_max` bytes compare as their two words.
    inline fn holds(p: *const InternPool, n: Name, s: []const u8, k: Key) bool {
        assert(n.index() + 1 < p.offs.items.len);
        assert(s.len <= image_bytes_max or k.words[0] | k.words[1] == 0);
        const stored = p.str(n);
        if (stored.len != s.len) return false;
        if (s.len > image_bytes_max) return std.mem.eql(u8, stored, s);
        const words = image(stored);
        return (words[0] ^ k.words[0]) | (words[1] ^ k.words[1]) == 0;
    }

    /// Starts loading both columns of the slot a name of hash `hash`
    /// probes first. Nothing on a pool with no table.
    inline fn prefetchSlot(p: *const InternPool, hash: u32) void {
        assert(p.tags.len == p.ids.len);
        if (p.tags.len == 0) return;
        const at = home(hash, p.tags.len);
        assert(at < p.tags.len);
        @prefetch(&p.tags[at], .{});
        @prefetch(&p.ids[at], .{});
    }

    /// Appends `s`, which the table does not hold, as the next name, into
    /// the empty slot `at` that `seek` found for it. Grows what is full
    /// first: every step that can fail comes before the first write.
    noinline fn add(p: *InternPool, gpa: Allocator, s: []const u8, hash: u32, at: usize) Allocator.Error!Name {
        assert(at < p.tags.len or p.tags.len == 0);
        if (p.offs.items.len == 0) try p.offs.append(gpa, 0);
        const count = p.offs.items.len - 1;
        assert(count <= p.tags.len / 2);
        if (s.len > bytes_max - p.bytes.items.len) return error.OutOfMemory;
        try p.bytes.ensureUnusedCapacity(gpa, s.len);
        try p.offs.ensureUnusedCapacity(gpa, 1);
        var slot = at;
        if ((count + 1) * 2 > p.tags.len) {
            try p.rebuild(gpa, @max(slots_min, @min(p.tags.len *| 2, slots_max)));
            slot = firstFree(p.tags, hash);
        }
        assert(p.tags[slot] == 0);

        const n: Name = @fromBackingInt(@intCast(count));
        p.bytes.appendSliceAssumeCapacity(s);
        p.offs.appendAssumeCapacity(@intCast(p.bytes.items.len));
        p.tags[slot] = tagOf(hash);
        p.ids[slot] = n;
        assert(p.offs.items.len == count + 2);
        assert(p.str(n).len == s.len);
        return n;
    }

    /// Replaces the table by one of `len` slots that holds the same names.
    /// Every name is hashed again, in id order: one pass over `bytes` from
    /// front to back, which costs no more than replaying a stored hash per
    /// name would. On failure the pool is unchanged.
    fn rebuild(p: *InternPool, gpa: Allocator, len: usize) Allocator.Error!void {
        const count = p.offs.items.len -| 1;
        assert(len >= slots_min);
        assert(len <= slots_max);
        assert(len >= 2 * count);
        const tags = try gpa.alloc(u8, len);
        errdefer gpa.free(tags);
        const ids = try gpa.alloc(Name, len);
        @memset(tags, 0);
        for (0..count) |id| {
            const n: Name = @fromBackingInt(@intCast(id));
            const hash = keyOf(p.str(n)).hash;
            const at = firstFree(tags, hash);
            tags[at] = tagOf(hash);
            ids[at] = n;
        }
        gpa.free(p.tags);
        gpa.free(p.ids);
        p.tags = tags;
        p.ids = ids;
        assert(p.tags.len == len);
    }
};

/// What a probe needs of a name: its hash and, when the name has at most
/// `image_bytes_max` bytes, its `image` (else zeros).
const Key = struct { hash: u32, words: [2]u64 };

/// Longest name that compares as two words.
const image_bytes_max = 16;
/// Names `internMany` hashes before it probes the first of them: enough
/// probes between a slot's prefetch and its use for the slot to arrive. A
/// count of names, not of lanes: 8, 16, 32 and 64 measure alike on every
/// target level.
const round_names = 16;
/// Tag bytes `seek` compares in one vector: the 16-byte vector every target
/// has. A wider one finds nothing more, since at half load the first empty
/// slot lies within a few bytes of home, so the target's own width is not
/// used: 16 and 32 measure alike where both exist.
const window_bytes = 16;
/// Fewest slots of a table that has any.
const slots_min = 8;
/// Most slots of a table, so a hash times a length fits 64 bits. Two slots
/// per name need 2 * (bytes_max + 1) at the very most, and names that many
/// cannot be distinct within `bytes_max` bytes.
const slots_max: usize = std.math.maxInt(u32);

comptime {
    // A slot is a tag byte in one column and an id in the other.
    assert(@sizeOf(Name) == 4);
    // Distinct names are at most bytes + 1 (one empty name), so every id fits.
    assert(bytes_max + 1 <= std.math.maxInt(u32));
    assert(round_names >= 1);
    // A table holds a name at half load from its first size on.
    assert(slots_min >= 2);
    // A window's bits are counted in a `Mask`; one byte load must stay cheap.
    assert(std.math.isPowerOfTwo(window_bytes));
    assert(window_bytes <= 64);
}

// ---- private ----

/// The hash of `s` and, for a short name, its two words.
inline fn keyOf(s: []const u8) Key {
    return .{
        .hash = @truncate(std.hash.Wyhash.hash(0, s) >> 32),
        .words = if (s.len <= image_bytes_max) image(s) else .{ 0, 0 },
    };
}

/// Two words that between them hold every byte of `s`, each read inside
/// `s`: two names of one length with the same words are the same name.
/// Asserts `s.len <= image_bytes_max`.
inline fn image(s: []const u8) [2]u64 {
    const n = s.len;
    assert(n <= image_bytes_max);
    if (n >= 4) {
        // Four 4-byte reads: both ends, and for 8 bytes and up a quarter
        // further in from each end. They overlap wherever n is not 16.
        const quarter = (n >> 3) << 2;
        assert(n - 4 >= quarter);
        return .{
            (@as(u64, read4(s[0..])) << 32) | read4(s[quarter..]),
            (@as(u64, read4(s[n - 4 ..])) << 32) | read4(s[n - 4 - quarter ..]),
        };
    }
    if (n == 0) return .{ 0, 0 };
    return .{ (@as(u64, s[0]) << 16) | (@as(u64, s[n >> 1]) << 8) | s[n - 1], 0 };
}

/// The first four bytes of `s` as one word. Asserts `s.len >= 4`.
inline fn read4(s: []const u8) u32 {
    assert(s.len >= 4);
    return @bitCast(s[0..4].*);
}

/// The slot a name of hash `hash` probes first in a table of `len` slots:
/// the hash scaled to the table, so it is the hash's top bits that place a
/// name. Asserts `len` is in `1..slots_max`.
inline fn home(hash: u32, len: usize) usize {
    assert(len != 0);
    assert(len <= slots_max);
    const at: usize = @intCast((@as(u64, hash) * len) >> 32);
    assert(at < len);
    return at;
}

/// The byte a slot keeps of the name hashed to `hash`: its low seven bits
/// under a set top bit, so it is never the 0 of an empty slot. Below 2^25
/// slots those bits take no part in `home`, and a wrong name passes the
/// byte once in 128 tries.
inline fn tagOf(hash: u32) u8 {
    const tag = @as(u8, @truncate(hash)) | 0x80;
    assert(tag != 0);
    return tag;
}

/// The first empty slot at or after the home of `hash`, wrapping. Asserts
/// that `tags` has one.
fn firstFree(tags: []const u8, hash: u32) usize {
    assert(tags.len >= slots_min);
    var i = home(hash, tags.len);
    for (0..tags.len) |_| {
        if (tags[i] == 0) return i;
        i += 1;
        if (i == tags.len) i = 0;
    }
    unreachable; // a table is never more than half full
}

/// Test support: name `j` of the differential test's alphabet, written into
/// `buf`. A pure function of `j`, so a repeated `j` is a repeated name.
/// Eight families, each aimed at one way two different names can be taken
/// for one.
fn testName(buf: *[320]u8, j: u32) []const u8 {
    const k = j / 8;
    switch (j % 8) {
        // Node and instance names: the common case, 2 to 7 bytes.
        0 => return std.fmt.bufPrint(buf, "n{d}", .{k % 20_000}) catch unreachable,
        1 => return std.fmt.bufPrint(buf, "r{d}", .{k}) catch unreachable,
        // Any bytes at all, 0 to 300 of them, zeros included.
        2 => {
            var prng: std.Random.DefaultPrng = .init(k % 4000);
            const len = prng.random().uintAtMost(usize, 300);
            prng.random().bytes(buf[0..len]);
            return buf[0..len];
        },
        // Only the last byte differs, at lengths on both sides of 4 and 16.
        3 => {
            const len = ([_]usize{ 1, 3, 4, 5, 16, 17, 41 })[k % 7];
            @memset(buf[0..len], 'q');
            buf[len - 1] = @truncate(k / 7);
            return buf[0..len];
        },
        // A long shared prefix.
        4 => {
            @memset(buf[0..200], 'p');
            return buf[0 .. 200 + (std.fmt.bufPrint(buf[200..], "{d}", .{k % 3000}) catch unreachable).len];
        },
        // The empty name.
        5 => return buf[0..0],
        // One length, one byte apart: every position of every length up to
        // 24 differs from the unchanged name (`at == len`) in that byte only.
        6 => {
            const len = k % 25;
            const at = (k / 25) % (len + 1);
            @memset(buf[0..len], 'a');
            if (at < len) buf[at] = 'b';
            return buf[0..len];
        },
        // Hierarchical names, mostly past 16 bytes.
        else => return std.fmt.bufPrint(buf, "x{d}.x{d}.net{d}", .{ k % 13, k % 977, k }) catch unreachable,
    }
}

test "names intern once, in first-seen order" {
    const gpa = std.testing.allocator;
    var p: InternPool = .{};
    defer p.deinit(gpa);
    const a = try p.intern(gpa, "x1.out");
    const b = try p.intern(gpa, "r1");
    for (0..100) |i| {
        var buf: [8]u8 = undefined;
        _ = try p.intern(gpa, try std.fmt.bufPrint(&buf, "n{d}", .{i}));
    }
    try std.testing.expectEqual(a, try p.intern(gpa, "x1.out"));
    try std.testing.expectEqual(@as(u32, 1), b.index());
    try std.testing.expectEqualStrings("r1", p.str(b));
    try std.testing.expectEqualStrings("n99", p.str(p.find("n99").?));
    try std.testing.expectEqual(a, p.find("x1.out").?);
    try std.testing.expectEqual(null, p.find("x1"));
}

test "the empty name interns like any other" {
    const gpa = std.testing.allocator;
    var p: InternPool = .{};
    defer p.deinit(gpa);
    try std.testing.expectEqual(null, p.find(""));
    try p.reserve(gpa, 4);
    const e = try p.intern(gpa, "");
    const a = try p.intern(gpa, "a");
    try std.testing.expectEqualStrings("", p.str(e));
    try std.testing.expectEqualStrings("a", p.str(a));
    try std.testing.expectEqual(e, try p.intern(gpa, ""));
    try std.testing.expectEqual(e, p.find("").?);
}

test "a failed intern leaves the pool as it was" {
    // Oracle: construction. The i-th distinct name has id i, so after a
    // failure every earlier name is still found under its own number.
    try std.testing.checkAllAllocationFailures(@import("testing.zig").fixed_growth, struct {
        fn run(gpa: Allocator) !void {
            var p: InternPool = .{};
            defer p.deinit(gpa);
            for (0..40) |i| {
                var buf: [8]u8 = undefined;
                const s = try std.fmt.bufPrint(&buf, "n{d}", .{i});
                const bytes = p.bytes.items.len;
                const id = p.intern(gpa, s) catch |err| {
                    try std.testing.expectEqual(bytes, p.bytes.items.len);
                    // The first intern may have laid down offs' sentinel.
                    try std.testing.expect(p.offs.items.len == i + 1 or p.offs.items.len == 0);
                    try std.testing.expectEqual(null, p.find(s));
                    for (0..i) |j| {
                        var old: [8]u8 = undefined;
                        const found = p.find(try std.fmt.bufPrint(&old, "n{d}", .{j})).?;
                        try std.testing.expectEqual(j, found.index());
                    }
                    return err;
                };
                try std.testing.expectEqual(i, id.index());
                try std.testing.expectEqualStrings(s, p.str(id));
                try std.testing.expectEqual(id, p.find(s).?);
            }
        }
    }.run, .{});
}

test "reserve sizes every column, so interning that much never reallocates" {
    const gpa = std.testing.allocator;
    var p: InternPool = .{};
    defer p.deinit(gpa);
    try p.reserve(gpa, 50);
    try p.bytes.ensureTotalCapacity(gpa, 50 * 3);
    const bytes = p.bytes.items.ptr;
    const offs = p.offs.items.ptr;
    const tags = p.tags.ptr;
    const ids = p.ids.ptr;
    for (0..50) |i| {
        var buf: [8]u8 = undefined;
        _ = try p.intern(gpa, try std.fmt.bufPrint(&buf, "n{d:0>2}", .{i}));
    }
    try std.testing.expectEqual(bytes, p.bytes.items.ptr);
    try std.testing.expectEqual(offs, p.offs.items.ptr);
    try std.testing.expectEqual(tags, p.tags.ptr);
    try std.testing.expectEqual(ids, p.ids.ptr);
    // Two slots per reserved name, and a smaller reserve never shrinks.
    try std.testing.expectEqual(@as(usize, 100), p.tags.len);
    try std.testing.expectEqual(@as(usize, 100), p.ids.len);
    try p.reserve(gpa, 10);
    try std.testing.expectEqual(tags, p.tags.ptr);
    try std.testing.expectEqualStrings("n07", p.str(p.find("n07").?));
    // Past the table's reach `reserve` fails instead of wrapping a size.
    try std.testing.expectError(error.OutOfMemory, p.reserve(gpa, std.math.maxInt(u32)));
}

test "prefetch changes nothing and names the slot a new name lands in" {
    // Oracle: the table's own placement. A name interned into an empty
    // table takes the slot it probes first, the one `prefetch` loads.
    const gpa = std.testing.allocator;
    for (0..200) |i| {
        var p: InternPool = .{};
        defer p.deinit(gpa);
        p.prefetch("x"); // no slots yet: nothing to load
        try p.reserve(gpa, 64);
        var buf: [24]u8 = undefined;
        const s = try std.fmt.bufPrint(&buf, "x{d}.n{d}", .{ i, i * 7 });
        p.prefetch(s);
        try std.testing.expectEqual(@as(usize, 0), p.offs.items.len);
        try std.testing.expect(std.mem.allEqual(u8, p.tags, 0));
        const first = try p.intern(gpa, s);
        const at = home(keyOf(s).hash, p.tags.len);
        try std.testing.expectEqual(tagOf(keyOf(s).hash), p.tags[at]);
        try std.testing.expectEqual(first, p.ids[at]);
    }
}

test "a probe that runs off the end of the table goes on from slot 0" {
    // Oracle: construction. Names are tried until three have the last slot
    // of a 16-slot table as their home, which is also the last slot of an
    // 8-slot one. Interned first, the second and third can only sit in
    // slots 0 and 1, both when `intern` places them (8 slots) and when
    // growth places them again (16 slots).
    const gpa = std.testing.allocator;
    var p: InternPool = .{};
    defer p.deinit(gpa);
    try p.reserve(gpa, 4);
    try std.testing.expectEqual(@as(usize, 8), p.tags.len);
    var last: [4][]const u8 = undefined;
    var texts: [4][12]u8 = undefined;
    var found: usize = 0;
    for (0..10_000) |i| {
        if (found == last.len) break;
        const s = try std.fmt.bufPrint(&texts[found], "w{d}", .{i});
        if (home(keyOf(s).hash, 16) != 15) continue;
        try std.testing.expectEqual(@as(usize, 7), home(keyOf(s).hash, 8));
        last[found] = s;
        found += 1;
    }
    try std.testing.expectEqual(last.len, found);
    for (last[0..3], 0..) |s, id| try std.testing.expectEqual(id, (try p.intern(gpa, s)).index());
    for ([_]usize{ 7, 0, 1 }, 0..) |slot, id| try std.testing.expectEqual(id, p.ids[slot].index());
    for (last[0..3], 0..) |s, id| try std.testing.expectEqual(id, p.find(s).?.index());
    // The fourth walks slots 7, 0, 1 and stops at the empty slot 2.
    try std.testing.expectEqual(null, p.find(last[3]));

    _ = try p.intern(gpa, "fourth");
    _ = try p.intern(gpa, "fifth: the table doubles");
    try std.testing.expectEqual(@as(usize, 16), p.tags.len);
    for ([_]usize{ 15, 0, 1 }, 0..) |slot, id| try std.testing.expectEqual(id, p.ids[slot].index());
    for (last[0..3], 0..) |s, id| try std.testing.expectEqual(id, p.find(s).?.index());
    try std.testing.expectEqual(null, p.find(last[3]));
}

test "the window probe gives what the scalar probe gives, slot for slot" {
    // Oracle: `seekScalar`, the one-slot-at-a-time form. For tables of
    // 8 to 2,000 slots, each filled to half, every name in the table and
    // as many that are not are sought both ways: the same id, or the same
    // empty slot. The sizes put home slots on both sides of the last
    // window before the table's end and inside tables shorter than one.
    const gpa = std.testing.allocator;
    for ([_]u32{ 4, 7, 8, 9, 12, 16, 17, 24, 31, 33, 100, 1000 }) |count| {
        var p: InternPool = .{};
        defer p.deinit(gpa);
        try p.reserve(gpa, count);
        for (0..count) |i| {
            var buf: [16]u8 = undefined;
            _ = try p.intern(gpa, try std.fmt.bufPrint(&buf, "in{d}", .{i}));
        }
        try std.testing.expectEqual(@as(usize, 2 * count), p.tags.len);
        for (0..2 * count) |i| {
            var buf: [16]u8 = undefined;
            const s = try std.fmt.bufPrint(&buf, "{s}{d}", .{ if (i < count) "in" else "out", i });
            var at: usize = std.math.maxInt(usize);
            var at_scalar: usize = std.math.maxInt(usize);
            const found = p.seek(s, keyOf(s), &at);
            try std.testing.expectEqual(p.seekScalar(s, keyOf(s), &at_scalar), found);
            try std.testing.expectEqual(at_scalar, at);
            try std.testing.expectEqual(i < count, found != null);
        }
    }
}

test "internMany hands out the ids of one intern per name" {
    // Oracle: `intern`, one name at a time, on a second pool. Lengths on
    // both sides of a round, repeats inside a round and across rounds, and
    // growth in the middle of a round (nothing is reserved).
    const gpa = std.testing.allocator;
    for ([_]usize{ 0, 1, 2, round_names - 1, round_names, round_names + 1, 3 * round_names, 1000 }) |count| {
        const names = try gpa.alloc([]const u8, count);
        defer gpa.free(names);
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(gpa);
        try text.ensureTotalCapacity(gpa, count * 12);
        for (names, 0..) |*name, i| {
            const start = text.items.len;
            text.printAssumeCapacity("n{d}", .{(i * 7) % (count / 2 + 1)});
            name.* = text.items[start..];
        }
        var many: InternPool = .{};
        defer many.deinit(gpa);
        var single: InternPool = .{};
        defer single.deinit(gpa);
        const out = try gpa.alloc(Name, count);
        defer gpa.free(out);
        try many.internMany(gpa, names, out);
        for (names, out) |s, n| try std.testing.expectEqual(try single.intern(gpa, s), n);
        try std.testing.expectEqualSlices(u8, single.bytes.items, many.bytes.items);
        try std.testing.expectEqualSlices(u32, single.offs.items, many.offs.items);
    }
}

test "a failed internMany keeps the names before the failure" {
    // Oracle: construction. Forty distinct names get the ids 0..39.
    try std.testing.checkAllAllocationFailures(@import("testing.zig").fixed_growth, struct {
        fn run(gpa: Allocator) !void {
            var p: InternPool = .{};
            defer p.deinit(gpa);
            var texts: [40][8]u8 = undefined;
            var names: [40][]const u8 = undefined;
            for (&texts, &names, 0..) |*text, *name, i| name.* = try std.fmt.bufPrint(text, "n{d}", .{i});
            var out: [40]Name = undefined;
            p.internMany(gpa, &names, &out) catch |err| {
                const kept = p.offs.items.len -| 1;
                try std.testing.expect(kept < names.len);
                for (names[0..kept], out[0..kept], 0..) |s, n, i| {
                    try std.testing.expectEqual(i, n.index());
                    try std.testing.expectEqual(n, p.find(s).?);
                }
                try std.testing.expectEqual(null, p.find(names[kept]));
                return err;
            };
            for (out, 0..) |n, i| try std.testing.expectEqual(i, n.index());
        }
    }.run, .{});
}

test "the compare is exact whatever the hashes say" {
    // Oracle: the strings themselves. A wrong candidate reaches `holds`
    // only when a hash byte collides, and two names that differ in one byte
    // hardly ever do, so a compare that skipped a byte or the length would
    // pass most runs of any test that goes through the hash.
    // Here `holds` is asked directly: one byte apart at every position of
    // every length up to 40, and two pairs of different lengths that share
    // both words (hand derivation: each of the four reads of "abcdabcd"
    // returns "abcd", and the three reads of "xxx" return 'x').
    const gpa = std.testing.allocator;
    var p: InternPool = .{};
    defer p.deinit(gpa);
    var base: [40]u8 = @splat('a');
    for (1..base.len + 1) |len| {
        const id = try p.intern(gpa, base[0..len]);
        try std.testing.expect(p.holds(id, base[0..len], keyOf(base[0..len])));
        for (0..len) |at| {
            var other = base;
            other[at] = 'b';
            try std.testing.expect(!p.holds(id, other[0..len], keyOf(other[0..len])));
        }
    }
    try std.testing.expectEqual(image("abcd"), image("abcdabcd"));
    try std.testing.expectEqual(image("x"), image("xxx"));
    const long = try p.intern(gpa, "abcdabcd");
    const triple = try p.intern(gpa, "xxx");
    try std.testing.expect(p.holds(long, "abcdabcd", keyOf("abcdabcd")));
    try std.testing.expect(!p.holds(long, "abcd", keyOf("abcd")));
    try std.testing.expect(!p.holds(triple, "x", keyOf("x")));
    try std.testing.expectEqual(null, p.find("abcd"));
    try std.testing.expectEqual(null, p.find("x"));
}

test "names in a row probe as random ones do" {
    // Oracle: Knuth, TAOCP 3, 6.4, linear probing: in a table at load a a
    // found key costs (1 + 1 / (1 - a)) / 2 probes on average, so at a = 1/2
    // a name sits half a slot past its home and 4096 names walk 2048 slots
    // in all. Names that differ only in a number are the hash's hard case:
    // one that kept them together would show here as a long walk, long
    // before it showed anywhere as a wrong id.
    const gpa = std.testing.allocator;
    const count = 4096;
    const families = [_][2][]const u8{
        .{ "n", "" },        .{ "", "" },             .{ "r", "c" },
        .{ "net", "" },      .{ "x", ".out" },        .{ "x1.xcore.net", "" },
        .{ "", "abcdefgh" }, .{ "abcdefghijkl", "" }, .{ "very_long_shared_prefix_", "" },
    };
    for (families) |family| {
        var p: InternPool = .{};
        defer p.deinit(gpa);
        try p.reserve(gpa, count);
        for (0..count) |i| {
            var buf: [48]u8 = undefined;
            _ = try p.intern(gpa, try std.fmt.bufPrint(&buf, "{s}{d}{s}", .{ family[0], i, family[1] }));
        }
        var walked: usize = 0;
        for (p.tags, p.ids, 0..) |tag, id, at| {
            if (tag == 0) continue;
            const from = home(keyOf(p.str(id)).hash, p.tags.len);
            walked += if (at >= from) at - from else at + p.tags.len - from;
        }
        // Wyhash walks 1960 to 2210 on these nine; half as much again is
        // far outside chance and well below what a clustering hash gives.
        try std.testing.expect(walked < 3072);
    }
}

test "a million operations agree with the reference pool" {
    // Oracle: `ReferencePool`, the std hash set this table replaced, fed the
    // same seeded sequence: 500,000 interns, as many finds, and after every
    // growth of the table a sweep of every name so far. Nothing is
    // reserved, so the table grows at every size from 8 slots up.
    const ReferencePool = @import("intern_reference.zig").ReferencePool;
    const gpa = std.testing.allocator;
    var p: InternPool = .{};
    defer p.deinit(gpa);
    var ref: ReferencePool = .{};
    defer ref.deinit(gpa);
    var prng: std.Random.DefaultPrng = .init(0x1e55_c0de);
    const random = prng.random();
    var buf: [320]u8 = undefined;
    var growths: u32 = 0;
    for (0..500_000) |_| {
        const s = testName(&buf, random.uintLessThan(u32, 8 * 60_000));
        const slots = p.tags.len;
        const want = try ref.intern(gpa, s);
        const got = try p.intern(gpa, s);
        try std.testing.expectEqual(want, got);
        try std.testing.expectEqualStrings(s, p.str(got));
        const other = testName(&buf, random.uintLessThan(u32, 8 * 60_000));
        try std.testing.expectEqual(ref.find(other), p.find(other));
        if (p.tags.len == slots) continue;
        growths += 1;
        for (0..p.offs.items.len - 1) |id| {
            const n: Name = @fromBackingInt(@intCast(id));
            try std.testing.expectEqualStrings(ref.str(n), p.str(n));
            try std.testing.expectEqual(n, p.find(p.str(n)).?);
        }
    }
    try std.testing.expectEqualSlices(u8, ref.bytes.items, p.bytes.items);
    try std.testing.expectEqualSlices(u32, ref.offs.items, p.offs.items);
    // 8 slots, then doubled until two per name: every size was crossed.
    try std.testing.expect(growths >= 15);
    try std.testing.expect(p.tags.len >= 2 * (p.offs.items.len - 1));
}
