//! The name pool's speed number. In: nothing. Out, on stdout: per workload
//! one line per pool, nanoseconds per name, the best and the median of
//! `rounds` runs over a million names. The pools take turns inside every
//! round, so each sees the same machine load. Workloads: the
//! words of the reader's RC ladder deck in deck order, with nothing
//! reserved, with the distinct count reserved and with the word count
//! reserved (the bound a reader has); as many distinct hierarchical names
//! (every intern adds); those names asked again in a shuffled order (every
//! intern finds); and the reader's own intern stage on that deck, the names
//! it interns, each lower-cased first: byte by byte as its `expr.intern`
//! does today, and in one 16-byte store. Run it with `q bench`. It is no
//! test, but it fails with `error.IdsDiffer` when a pool hands out other
//! ids than the reference pool, and with `error.LowerDiffers` when the
//! one-store lower-casing is not `std.ascii.lowerString`.
//! Cites: the ladder is `bench_parse.zig`'s (`src/frontend/esp`).
//!
//! Contents:
//! - `pub fn main(init: std.process.Init) !void`

const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const InternPool = @import("intern.zig").InternPool;
const Name = @import("intern.zig").Name;
const ReferencePool = @import("intern_reference.zig").ReferencePool;

/// One timed pass: `warm` goes in before the clock starts, `timed` under it.
const Workload = struct {
    title: []const u8,
    warm: []const []const u8,
    timed: []const []const u8,
    /// Distinct names to reserve before `warm`; 0 reserves nothing.
    reserve: u32,
    /// The reader's stage when not `.none`: each name is lower-cased into
    /// a buffer before it is interned, and `internMany`, which the reader
    /// does not call, sits the workload out.
    lower: Lower = .none,
};

/// How a name is lower-cased before it is interned.
const Lower = enum {
    none,
    /// `std.ascii.lowerString`: one byte store per byte, which the word
    /// reads of the hash and the compare cannot be forwarded from.
    bytes,
    /// `lowerOneStore`: one 16-byte store, which they can.
    one_store,
};

/// Names as slices into one text buffer.
const Words = struct {
    text: std.ArrayList(u8) = .empty,
    ends: std.ArrayList(u32) = .empty,
    /// Slices into `text`, set by `finish`.
    names: []const []const u8 = &.{},

    fn deinit(w: *Words, gpa: Allocator) void {
        w.text.deinit(gpa);
        w.ends.deinit(gpa);
        gpa.free(w.names);
    }

    fn add(w: *Words, gpa: Allocator, comptime fmt: []const u8, args: anytype) !void {
        try w.text.print(gpa, fmt, args);
        try w.ends.append(gpa, @intCast(w.text.items.len));
    }

    /// Cuts `names` once `text` no longer moves.
    fn finish(w: *Words, gpa: Allocator) !void {
        assert(w.names.len == 0);
        const names = try gpa.alloc([]const u8, w.ends.items.len);
        var start: u32 = 0;
        for (names, w.ends.items) |*name, end| {
            name.* = w.text.items[start..end];
            start = end;
        }
        w.names = names;
    }
};

/// How a run feeds `timed` to its pool.
const Feed = enum { reference, intern, intern_many };

/// Runs per pool and workload; the median is run `rounds / 2` by time.
const rounds = 9;
/// Stages of the ladder: the reader's reference deck, a million words.
/// Fewer would time the first touch of the memory, not the pool.
const ladder_stages = 100_000;
/// The reader's lower-casing buffer (`expr.intern`).
const lower_bytes_max = 128;

/// Generates the workloads, times every pool on each and prints the lines.
pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    var out_buf: [512]u8 = undefined;
    var out = std.Io.File.stdout().writer(init.io, &out_buf);

    var ladder: Words = .{};
    defer ladder.deinit(gpa);
    const ladder_distinct = try ladderWords(gpa, &ladder, ladder_stages);
    try measure(init, &out.interface, .{ .title = "ladder words, nothing reserved", .warm = &.{}, .timed = ladder.names, .reserve = 0 });
    try measure(init, &out.interface, .{ .title = "ladder words, distinct count reserved", .warm = &.{}, .timed = ladder.names, .reserve = ladder_distinct });
    try measure(init, &out.interface, .{ .title = "ladder words, word count reserved", .warm = &.{}, .timed = ladder.names, .reserve = @intCast(ladder.names.len) });

    var deep: Words = .{};
    defer deep.deinit(gpa);
    const count = 10 * ladder_stages;
    try deepNames(gpa, &deep, count);
    try measure(init, &out.interface, .{ .title = "distinct hierarchical names, every one new, count reserved", .warm = &.{}, .timed = deep.names, .reserve = count });
    const shuffled = try gpa.dupe([]const u8, deep.names);
    defer gpa.free(shuffled);
    var prng: std.Random.DefaultPrng = .init(0x1e55);
    prng.random().shuffle([]const u8, shuffled);
    try measure(init, &out.interface, .{ .title = "the same names asked again, shuffled, every one found", .warm = deep.names, .timed = shuffled, .reserve = count });

    var stage: Words = .{};
    defer stage.deinit(gpa);
    try readerNames(gpa, &stage, ladder_stages);
    for (stage.names) |name| {
        var one: [lower_bytes_max]u8 = undefined;
        var each: [lower_bytes_max]u8 = undefined;
        if (!std.mem.eql(u8, std.ascii.lowerString(&each, name), lowerOneStore(&one, name))) return error.LowerDiffers;
    }
    try measure(init, &out.interface, .{ .title = "the reader's intern stage as it is, nothing reserved", .warm = &.{}, .timed = stage.names, .reserve = 0, .lower = .bytes });
    try measure(init, &out.interface, .{ .title = "the reader's intern stage, two names per instance reserved", .warm = &.{}, .timed = stage.names, .reserve = 4 * ladder_stages, .lower = .bytes });
    try measure(init, &out.interface, .{ .title = "the same, lower-cased in one 16-byte store", .warm = &.{}, .timed = stage.names, .reserve = 4 * ladder_stages, .lower = .one_store });
    try out.interface.flush();
}

// ---- private ----

/// The words the reader meets in an RC ladder of `stages` stages, in deck
/// order and lower case: a source, then per stage `R<i> (n<i> n<i+1>)
/// resistor r=1` and `C<i> (n<i+1> 0) capacitor c=1p`. Returns how many
/// are distinct: two instances and one node per stage, and nine others.
fn ladderWords(gpa: Allocator, w: *Words, stages: u32) !u32 {
    for ([_][]const u8{ "v1", "n0", "0", "vsource", "dc" }) |word| try w.add(gpa, "{s}", .{word});
    for (0..stages) |i| {
        try w.add(gpa, "r{d}", .{i});
        try w.add(gpa, "n{d}", .{i});
        try w.add(gpa, "n{d}", .{i + 1});
        try w.add(gpa, "resistor", .{});
        try w.add(gpa, "r", .{});
        try w.add(gpa, "c{d}", .{i});
        try w.add(gpa, "n{d}", .{i + 1});
        try w.add(gpa, "0", .{});
        try w.add(gpa, "capacitor", .{});
        try w.add(gpa, "c", .{});
    }
    try w.finish(gpa);
    assert(w.names.len == 5 + 10 * @as(usize, stages));
    return 3 * stages + 9;
}

/// The names the reader interns from that ladder, in deck order and in
/// the deck's case: each instance's name and its two nodes, not the masters
/// and keys.
fn readerNames(gpa: Allocator, w: *Words, stages: u32) !void {
    for ([_][]const u8{ "V1", "n0", "0" }) |name| try w.add(gpa, "{s}", .{name});
    for (0..stages) |i| {
        try w.add(gpa, "R{d}", .{i});
        try w.add(gpa, "n{d}", .{i});
        try w.add(gpa, "n{d}", .{i + 1});
        try w.add(gpa, "C{d}", .{i});
        try w.add(gpa, "n{d}", .{i + 1});
        try w.add(gpa, "0", .{});
    }
    try w.finish(gpa);
    assert(w.names.len == 3 + 6 * @as(usize, stages));
}

/// `s` in lower case, in `buf`. A name of up to 16 bytes is read by words
/// inside `s`, lower-cased in a register and written by one 16-byte store,
/// so the 4-byte reads `intern` makes of it are forwarded from that store;
/// a longer one goes byte by byte. The stand-in for the reader's own
/// lower-casing (`storeBlock` in `src/frontend/esp/expr.zig`). Asserts
/// `s.len <= lower_bytes_max`.
fn lowerOneStore(buf: *[lower_bytes_max]u8, s: []const u8) []const u8 {
    const n = s.len;
    assert(n <= lower_bytes_max);
    if (n > 16) return std.ascii.lowerString(buf, s);
    // The name's bytes in order, zero padded: byte i of `words` is s[i].
    var words: [2]u64 = .{ 0, 0 };
    if (n >= 8) {
        words[0] = std.mem.readInt(u64, s[0..8], .little);
        words[1] = std.math.shr(u64, std.mem.readInt(u64, s[n - 8 ..][0..8], .little), 8 * (16 - n));
    } else if (n >= 4) {
        words[0] = std.mem.readInt(u32, s[0..4], .little) | (@as(u64, std.mem.readInt(u32, s[n - 4 ..][0..4], .little)) << @intCast(8 * (n - 4)));
    } else if (n > 0) {
        words[0] = s[0] | (@as(u64, s[n >> 1]) << @intCast(8 * (n >> 1))) | (@as(u64, s[n - 1]) << @intCast(8 * (n - 1)));
    }
    const Bytes = @Vector(16, u8);
    const text: Bytes = @bitCast([2]u64{ std.mem.nativeToLittle(u64, words[0]), std.mem.nativeToLittle(u64, words[1]) });
    const upper = (text -% @as(Bytes, @splat('A'))) < @as(Bytes, @splat(26));
    // Stored through a pointer to a vector. Assigned to the array, the
    // same value may be written in pieces (1, 8, 4, 1, 1, 1 bytes were
    // seen in the reader), and no word read is forwarded from those.
    @as(*align(1) Bytes, @ptrCast(buf[0..16])).* = @select(u8, upper, text | @as(Bytes, @splat(0x20)), text);
    return buf[0..n];
}

/// `count` distinct names of 11 to 22 bytes, as a flattened hierarchy gives.
fn deepNames(gpa: Allocator, w: *Words, count: u32) !void {
    for (0..count) |i| try w.add(gpa, "x{d}.x{d}.net{d}", .{ i % 13, i % 977, i });
    try w.finish(gpa);
    assert(w.names.len == count);
}

/// Times `work` on every pool `rounds` times in turn and prints its lines.
fn measure(init: std.process.Init, out: *std.Io.Writer, work: Workload) !void {
    const gpa = init.gpa;
    const want = try gpa.alloc(Name, work.timed.len);
    defer gpa.free(want);
    const got = try gpa.alloc(Name, work.timed.len);
    defer gpa.free(got);
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer arena.deinit();
    const feeds = comptime std.enums.values(Feed);
    var ns: [feeds.len][rounds]i96 = undefined;
    var table_bytes: [feeds.len]usize = undefined;
    for (0..rounds) |round| {
        inline for (feeds, 0..) |feed, f| {
            if (work.lower == .none or feed != .intern_many) {
                _ = arena.reset(.retain_capacity);
                const ids = if (feed == .reference) want else got;
                const run = try timed(feed, init.io, arena.allocator(), work, ids);
                ns[f][round] = run.ns;
                table_bytes[f] = run.table_bytes;
                // Not an assert: a release build would take it for granted.
                if (!std.mem.eql(Name, want, ids)) return error.IdsDiffer;
            }
        }
    }
    try out.print("{s}: {d} names\n", .{ work.title, work.timed.len });
    const per_name: f64 = @floatFromInt(work.timed.len);
    inline for (feeds, 0..) |feed, f| {
        if (work.lower == .none or feed != .intern_many) {
            std.mem.sort(i96, &ns[f], {}, std.sort.asc(i96));
            try out.print("  {s:<12} best {d:6.1}  median {d:6.1} ns/name  table {d:5.1} MB\n", .{
                @tagName(feed),
                @as(f64, @floatFromInt(ns[f][0])) / per_name,
                @as(f64, @floatFromInt(ns[f][rounds / 2])) / per_name,
                @as(f64, @floatFromInt(table_bytes[f])) / 1e6,
            });
        }
    }
}

/// One run of `work` through `feed` on a fresh pool: the nanoseconds the
/// timed names took and the bytes of the pool's lookup table at the end.
fn timed(comptime feed: Feed, io: std.Io, arena: Allocator, work: Workload, ids: []Name) !struct { ns: i96, table_bytes: usize } {
    assert(ids.len == work.timed.len);
    var pool: if (feed == .reference) ReferencePool else InternPool = .{};
    if (work.reserve != 0) try pool.reserve(arena, work.reserve);
    for (work.warm) |s| _ = try pool.intern(arena, s);
    const start = std.Io.Clock.awake.now(io);
    switch (feed) {
        .reference, .intern => for (work.timed, ids) |s, *id| {
            var buf: [lower_bytes_max]u8 = undefined;
            id.* = try pool.intern(arena, switch (work.lower) {
                .none => s,
                .bytes => std.ascii.lowerString(&buf, s),
                .one_store => lowerOneStore(&buf, s),
            });
        },
        .intern_many => try pool.internMany(arena, work.timed, ids),
    }
    const ns = start.durationTo(std.Io.Clock.awake.now(io)).toNanoseconds();
    // Either table keeps one byte and a 4-byte id per slot.
    const table_bytes = 5 * if (feed == .reference) @as(usize, pool.map.capacity()) else pool.tags.len;
    return .{ .ns = ns, .table_bytes = table_bytes };
}
