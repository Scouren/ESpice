//! The value printer of tools/prepdump.zig. In: any value reachable from
//! `core.Deck`, and the class of the field it sits in. Out: its canonical
//! text, twice: the full text, and the semantic text, which leaves out
//! what depends on how the input was spelled and writes every name in its
//! path form (`flat_name`), lower case.
//! Cites: none (house tool; tools/nldump.zig has the same value rules).
//!
//! Contents:
//! - `pub const Class = enum { value, device, node, vector, text }`
//! - `pub const field_classes`
//! - `pub const Pair = struct`, `Pair.all`, `Pair.print`, `Pair.fullOnly`
//! - `pub const Ctx = struct`, `Ctx.typeName`
//! - `pub const DumpError`
//! - `pub const Bytes = enum { raw, escaped }`
//! - `pub fn classOf(comptime T: type, comptime field: []const u8) Class`
//! - `pub fn dumpValue(p: Pair, ctx: Ctx, comptime T: type, v: T, comptime class: Class) DumpError!void`
//! - `pub fn writeName(p: Pair, ctx: Ctx, class: Class, s: []const u8) DumpError!void`
//! - `pub fn writeText(w: *Io.Writer, cwd: []const u8, s: []const u8, how: Bytes) Io.Writer.Error!void`
//! - `pub fn tf(b: bool) u8`

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const core = @import("core");
const flat = @import("flat_name.zig");

/// What a field's strings are, which decides how the semantic text holds
/// them: a `value` as it is; a `device` (card) name, a `node` name or a
/// `vector` naming them through `flat_name.flatName` and in lower case;
/// `text` (source text as written, or a label echoing it) not at all.
pub const Class = enum { value, device, node, vector, text };

/// Every field whose class is not `value`: the type, the field (for a
/// union, the tag), the class. A field not listed is a `value`.
pub const field_classes = .{
    .{ core.Deck, "title", Class.text },
    .{ core.Deck, "probe_labels", Class.vector },
    .{ core.Deck, "opvar_labels", Class.vector },
    .{ core.Stim, "nodes", Class.node },
    .{ core.Topology, "dc_loop", Class.device },
    .{ core.Topology, "cutset", Class.node },
    .{ core.Topology, "no_dc_path", Class.node },
    .{ core.Variants, "labels", Class.vector },
    .{ core.Mosra, "names", Class.device },
    .{ core.SoaLimit, "name", Class.device },
    .{ core.SoaLimit, "pos", Class.vector },
    .{ core.SoaLimit, "neg", Class.vector },
    .{ core.QueryBindings, "v_names", Class.device },
    .{ core.QueryBindings, "i_names", Class.device },
    .{ core.OpVar, "label", Class.vector },
    .{ core.NoiseGap, "card", Class.device },
    .{ core.MeasureClause, "vec", Class.vector },
    .{ core.MeasureClause, "vec2", Class.vector },
    .{ core.MeasureOp, "vector", Class.vector },
    .{ core.query.CardRef, "name", Class.device },
    .{ core.query.CardNames, "names", Class.device },
    .{ core.query.Four, "label", Class.text },
    .{ core.query.Fft, "label", Class.text },
    .{ core.query.XfSource, "name", Class.device },
    .{ core.query.Sens.AcSource, "name", Class.device },
    .{ core.query.Variations, "labels", Class.vector },
};

comptime {
    // A renamed field must not fall back to `value` unseen.
    for (field_classes) |row| assert(@hasField(row[0], row[1]));
}

/// One dump's two texts. Either may be absent.
pub const Pair = struct {
    /// Everything.
    full: ?*Io.Writer,
    /// What does not depend on the input's spelling.
    sem: ?*Io.Writer,

    /// Writes `bytes` to both texts.
    pub fn all(p: Pair, bytes: []const u8) Io.Writer.Error!void {
        if (p.full) |w| try w.writeAll(bytes);
        if (p.sem) |w| try w.writeAll(bytes);
    }

    /// Prints to both texts.
    pub fn print(p: Pair, comptime fmt: []const u8, args: anytype) Io.Writer.Error!void {
        if (p.full) |w| try w.print(fmt, args);
        if (p.sem) |w| try w.print(fmt, args);
    }

    /// The pair that writes the full text alone.
    pub fn fullOnly(p: Pair) Pair {
        return .{ .full = p.full, .sem = null };
    }
};

/// What every dumped value is read against.
pub const Ctx = struct {
    /// The work directory and a `/`, which no dump holds (`writeText`).
    cwd: []const u8,
    /// The deck's library: its type names by id. Borrowed.
    types: []const []const u8,
    /// Holds a mapped name longer than the stack buffer until the deck is done.
    scratch: Allocator,

    /// The library's name of `t`. Asserts that `t` is `.unset` or registered.
    pub fn typeName(ctx: Ctx, t: core.DeviceType) []const u8 {
        if (t == .unset) return "unset";
        assert(@backingInt(t) < ctx.types.len);
        return ctx.types[@backingInt(t)];
    }
};

/// What a dump fails with, spelled out because the dumps recurse: the
/// writer's errors, a long name's allocation, a batch's `param_layout`'s
/// and `Temper.eval`'s.
pub const DumpError = Io.Writer.Error || error{ OutOfMemory, TooManyInstances };

/// How `writeText` writes bytes: as they are, or hex-escaped.
pub const Bytes = enum { raw, escaped };

/// The class of field (or union tag) `field` of `T`.
pub fn classOf(comptime T: type, comptime field: []const u8) Class {
    @setEvalBranchQuota(100_000);
    inline for (field_classes) |row| {
        if (row[0] == T and comptime std.mem.eql(u8, row[1], field)) return row[2];
    }
    return .value;
}

/// Writes `v` as canonical text: every number exact (a float by its bits),
/// a string by its bytes and `class` (`writeName`), an enum by its tag
/// name, a device type by its library name, a slice in order with its
/// length, and never an address: a pointer to a function prints `fn`, one
/// to `anyopaque` prints `opaque`, any other the value it points at. A
/// struct field or union tag takes its own class (`classOf`); a `text`
/// one goes to the full text alone, name and all.
pub fn dumpValue(p: Pair, ctx: Ctx, comptime T: type, v: T, comptime class: Class) DumpError!void {
    // By name: the id is the type's place in the catalog.
    if (T == core.DeviceType) return p.all(ctx.typeName(v));
    switch (@typeInfo(T)) {
        .void => {},
        .bool => try p.all(&.{tf(v)}),
        .int => try p.print("{d}", .{v}),
        .float => try p.print("{x}", .{@as(u64, @bitCast(@as(f64, v)))}),
        // By name: a deleted variant must not renumber every later one.
        .@"enum" => if (std.enums.tagName(T, v)) |n| try p.all(n) else try p.print("{d}", .{@backingInt(v)}),
        .optional => |o| if (v) |x| try dumpValue(p, ctx, o.child, x, class) else try p.all("null"),
        .array => |arr| {
            try p.all("[");
            for (v) |x| {
                try dumpValue(p, ctx, arr.child, x, class);
                try p.all(",");
            }
            try p.all("]");
        },
        .pointer => |ptr| switch (ptr.size) {
            .slice => if (ptr.child == u8) {
                try writeName(p, ctx, class, v);
            } else {
                try p.print("[{d}:", .{v.len});
                for (v) |x| {
                    try dumpValue(p, ctx, ptr.child, x, class);
                    try p.all(",");
                }
                try p.all("]");
            },
            .one => switch (@typeInfo(ptr.child)) {
                .@"fn" => try p.all("fn"),
                .@"opaque" => try p.all("opaque"),
                else => try dumpValue(p, ctx, ptr.child, v.*, class),
            },
            else => @compileError("prepdump: no dump for " ++ @typeName(T)),
        },
        .@"union" => |u| {
            if (u.tag_type == null) @compileError("prepdump: untagged union " ++ @typeName(T));
            switch (v) {
                inline else => |payload, tag| {
                    const own = comptime classOf(T, @tagName(tag));
                    const q = if (own == .text) p.fullOnly() else p;
                    try q.print("{s}(", .{@tagName(tag)});
                    try dumpValue(q, ctx, @TypeOf(payload), payload, own);
                    try q.all(")");
                },
            }
        },
        .@"struct" => |s| {
            try p.all("{");
            inline for (s.field_names, s.field_types) |name, F| {
                const own = comptime classOf(T, name);
                const q = if (own == .text) p.fullOnly() else p;
                try q.all(name ++ "=");
                try dumpValue(q, ctx, F, @field(v, name), own);
                try q.all(";");
            }
            try p.all("}");
        },
        else => @compileError("prepdump: no dump for " ++ @typeName(T)),
    }
}

/// Writes the string `s` in quotes: to the full text as it is, to the
/// semantic text as its class says: a `device`, `node` or `vector` through
/// `flat_name.flatName` and in ASCII lower case, a `value` as it is.
/// Asserts that a `text` string has no semantic text to go to.
pub fn writeName(p: Pair, ctx: Ctx, class: Class, s: []const u8) DumpError!void {
    if (p.full) |w| {
        try w.writeByte('"');
        try writeText(w, ctx.cwd, s, .escaped);
        try w.writeByte('"');
    }
    const w = p.sem orelse return;
    assert(class != .text);
    assert(s.len <= std.math.maxInt(u32));
    var buf: [256]u8 = undefined;
    const mapped = switch (class) {
        .value, .text => s,
        .device, .node, .vector => blk: {
            const out = if (s.len <= buf.len) buf[0..] else try ctx.scratch.alloc(u8, s.len);
            const kind: flat.Kind = switch (class) {
                .device => .device,
                .node => .node,
                else => .vector,
            };
            const got = out[0..flat.flatName(out, s, kind).len];
            for (got) |*c| c.* = std.ascii.toLower(c.*);
            break :blk got;
        },
    };
    try w.writeByte('"');
    try writeText(w, ctx.cwd, mapped, .escaped);
    try w.writeByte('"');
}

/// Writes `s` without the work directory wherever it appears: an include
/// found from the work directory is named absolutely
/// (source_search.locate), and a dump is the same bytes from any checkout.
pub fn writeText(w: *Io.Writer, cwd: []const u8, s: []const u8, how: Bytes) Io.Writer.Error!void {
    assert(cwd.len > 1);
    assert(cwd[cwd.len - 1] == '/');
    var rest = s;
    while (true) {
        const at = std.mem.find(u8, rest, cwd) orelse rest.len;
        switch (how) {
            .raw => try w.writeAll(rest[0..at]),
            .escaped => try w.print("{f}", .{std.ascii.hexEscape(rest[0..at], .lower)}),
        }
        if (at == rest.len) return;
        rest = rest[at + cwd.len ..];
    }
}

/// A bool as every dump prints it.
pub fn tf(b: bool) u8 {
    return if (b) 't' else 'f';
}

test "dumpValue: plain values are the same text twice" {
    // Oracle: each text written by hand from the rules of `dumpValue`.
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const ctx: Ctx = .{ .cwd = "/w/", .types = &.{ "capacitor", "resistor" }, .scratch = arena.allocator() };
    const Plain = struct { on: bool, n: u32, x: f64, list: []const f64, pair: [2]u16, none: ?u8, kind: core.query.Method, t: core.DeviceType, u: core.DeviceType };
    var full_buf: [512]u8 = undefined;
    var sem_buf: [512]u8 = undefined;
    var full: Io.Writer = .fixed(&full_buf);
    var sem: Io.Writer = .fixed(&sem_buf);
    try dumpValue(.{ .full = &full, .sem = &sem }, ctx, Plain, .{
        .on = true,
        .n = 7,
        .x = -0.0,
        .list = &.{ 0, 1, 1000 },
        .pair = .{ 3, 4 },
        .none = null,
        .kind = .gear_2,
        .t = @fromBackingInt(1),
        .u = .unset,
    }, .value);
    const want = "{on=t;n=7;x=8000000000000000;list=[3:0,3ff0000000000000,408f400000000000,];pair=[3,4,];none=null;kind=gear_2;t=resistor;u=unset;}";
    try t.expectEqualStrings(want, full.buffered());
    try t.expectEqualStrings(want, sem.buffered());
}

test "dumpValue: the semantic text maps names, drops source text and prints no address" {
    // Oracle: by hand. A card name loses its legacy letter and its case
    // (flat_name.zig); a `.four` plot label is source text; a function
    // pointer and an untyped context print their kind.
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const ctx: Ctx = .{ .cwd = "/w/", .types = &.{ "capacitor", "resistor" }, .scratch = arena.allocator() };
    var full_buf: [2048]u8 = undefined;
    var sem_buf: [2048]u8 = undefined;
    var full: Io.Writer = .fixed(&full_buf);
    var sem: Io.Writer = .fixed(&sem_buf);
    const p: Pair = .{ .full = &full, .sem = &sem };

    try dumpValue(p, ctx, core.query.CardRef, .{ .type = @fromBackingInt(1), .index = 3, .name = "R.X1.R1" }, .value);
    try t.expectEqualStrings("{type=resistor;index=3;name=\"R.X1.R1\";}", full.buffered());
    try t.expectEqualStrings("{type=resistor;index=3;name=\"x1.r1\";}", sem.buffered());

    full.end = 0;
    sem.end = 0;
    try dumpValue(p, ctx, core.Topology, .{ .dc_loop = "L.X1.L1", .cutset = "a.b.c" }, .value);
    try t.expectEqualStrings("{dc_loop=\"L.X1.L1\";cutset=\"a.b.c\";no_dc_path=null;}", full.buffered());
    try t.expectEqualStrings("{dc_loop=\"x1.l1\";cutset=\"a.b.c\";no_dc_path=null;}", sem.buffered());

    full.end = 0;
    sem.end = 0;
    try dumpValue(p, ctx, []const core.MeasureOp, &.{ .{ .vector = "i(V.X1.Vs)" }, .neg, .{ .num = 1 } }, .value);
    try t.expectEqualStrings("[3:vector(\"i(V.X1.Vs)\"),neg(),num(3ff0000000000000),]", full.buffered());
    try t.expectEqualStrings("[3:vector(\"i(x1.vs)\"),neg(),num(3ff0000000000000),]", sem.buffered());

    // The work directory leaves both texts; a plain string keeps its case.
    full.end = 0;
    sem.end = 0;
    try dumpValue(p, ctx, core.NoiseGap, .{ .card = "R1", .key = "/w/Kf" }, .value);
    try t.expectEqualStrings("{card=\"R1\";key=\"Kf\";}", full.buffered());
    try t.expectEqualStrings("{card=\"r1\";key=\"Kf\";}", sem.buffered());

    full.end = 0;
    sem.end = 0;
    const eval = struct {
        fn f(_: *const anyopaque, _: u32, _: f64) error{OutOfMemory}!f64 {
            return 0;
        }
    }.f;
    try dumpValue(p, ctx, core.Temper, .{ .starts = &.{ 0, 1 }, .refs = &.{2}, .eval = eval, .ctx = &ctx }, .value);
    try t.expectEqualStrings("{starts=[2:0,1,];refs=[1:2,];eval=fn;ctx=opaque;}", full.buffered());
    try t.expectEqualStrings(full.buffered(), sem.buffered());

    // Source text: the semantic text is the full text less that one field.
    full.end = 0;
    sem.end = 0;
    try dumpValue(p, ctx, core.query.Four, .{ .f_fundamental = 1, .label = "V(b)" }, .value);
    const label = "label=\"V(b)\";";
    const at = std.mem.find(u8, full.buffered(), label).?;
    try t.expectEqualStrings(full.buffered()[0..at], sem.buffered()[0..at]);
    try t.expectEqualStrings(full.buffered()[at + label.len ..], sem.buffered()[at..]);
}

test "two spellings of one name: equal semantic hash, different full hash" {
    // Oracle: metamorphic. A legacy deck names a nested MOSFET `M.X1.M1`,
    // its translation `x1.m1`; only the semantic text may be equal.
    const t = std.testing;
    const Sha256 = std.crypto.hash.sha2.Sha256;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const ctx: Ctx = .{ .cwd = "/w/", .types = &.{"mos1"}, .scratch = arena.allocator() };
    var digests: [2][2][32]u8 = undefined;
    for ([_][]const u8{ "M.X1.M1", "x1.m1" }, &digests) |name, *d| {
        var bufs: [2][64]u8 = undefined;
        var full: Io.Writer.Hashing(Sha256) = .init(&bufs[0]);
        var sem: Io.Writer.Hashing(Sha256) = .init(&bufs[1]);
        try dumpValue(.{ .full = &full.writer, .sem = &sem.writer }, ctx, core.query.CardRef, .{ .type = @fromBackingInt(0), .index = 0, .name = name }, .value);
        try full.writer.flush();
        try sem.writer.flush();
        d.* = .{ full.hasher.finalResult(), sem.hasher.finalResult() };
    }
    try t.expect(!std.mem.eql(u8, &digests[0][0], &digests[1][0]));
    try t.expectEqualSlices(u8, &digests[0][1], &digests[1][1]);
    // A name longer than the stack buffer takes the scratch path, mapped all the same.
    var long: [600]u8 = @splat('a');
    @memcpy(long[0..5], "R.X1.");
    var out_buf: [700]u8 = undefined;
    var out: Io.Writer = .fixed(&out_buf);
    try writeName(.{ .full = null, .sem = &out }, ctx, .device, &long);
    try t.expectEqual(@as(usize, 600), out.buffered().len);
    try t.expectEqualStrings("\"x1.aaa", out.buffered()[0..7]);
}
