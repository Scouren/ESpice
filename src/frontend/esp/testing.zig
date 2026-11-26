//! What the reader's statement tests share: a deck read from bytes, its
//! problems compared row by row with their places found by searching the
//! deck's text, and a value slot's number through `core.expr.eval`. In:
//! a deck's text. Out: `Got`. Test code only: nothing here is the
//! reader's.
//!
//! Contents:
//! - `pub const Want`
//! - `pub const Got`: `deinit`, `expectRows`, `kinds`, `first`, `name`, `value`
//! - `pub const Env`: `leaf`, `draw`
//! - `pub fn read(src: []const u8) !Got`
//! - `pub fn repeated(a: std.mem.Allocator, piece: []const u8, n: usize, tail: []const u8) ![]const u8`

const std = @import("std");
const testing = std.testing;
const core = @import("core");
const schema = @import("schema.zig");
const rows = @import("rows.zig");
const expr = @import("expr.zig");
const root = @import("root.zig");
const assert = std.debug.assert;

/// One expected problem: its code, the text its place starts with (the
/// first place in the deck unless `last`), and the name its `arg` holds.
pub const Want = struct {
    code: core.diag.Code,
    at: []const u8,
    arg: []const u8 = "",
    last: bool = false,
};

/// A deck read from bytes.
pub const Got = struct {
    arena: std.heap.ArenaAllocator,
    src: []const u8,
    deck: root.Deck,

    pub fn deinit(g: *Got) void {
        g.arena.deinit();
    }

    /// Compares the deck's problems with `want`, row by row.
    pub fn expectRows(g: *Got, want: []const Want) !void {
        const a = g.arena.allocator();
        var have: std.ArrayList(u8) = .empty;
        var need: std.ArrayList(u8) = .empty;
        for (g.deck.diags.items) |d| {
            const arg = if (d.arg == 0) "" else g.deck.names.str(@fromBackingInt(d.arg));
            try have.print(a, "{t}@{d}:{s}\n", .{ d.code, d.at, arg });
        }
        for (want) |w| {
            const at = (if (w.last) std.mem.findLast(u8, g.src, w.at) else std.mem.find(u8, g.src, w.at)) orelse return error.PlaceNotInDeck;
            try need.print(a, "{t}@{d}:{s}\n", .{ w.code, at, w.arg });
        }
        try testing.expectEqualStrings(need.items, have.items);
    }

    /// The statements' kinds in file order, separated by blanks.
    pub fn kinds(g: *Got) ![]const u8 {
        const a = g.arena.allocator();
        var out: std.ArrayList(u8) = .empty;
        for (g.deck.stmts.items(.kind), 0..) |k, i| {
            if (i > 0) try out.append(a, ' ');
            if (k.directive()) |d| try out.print(a, "{t}", .{d}) else try out.appendSlice(a, "instance");
        }
        return out.items;
    }

    /// The row of the first statement of directive `d`.
    pub fn first(g: *Got, comptime d: schema.Directive) !schema.SpecOf(d) {
        for (g.deck.stmts.items(.kind), 0..) |k, i| {
            if (k == rows.Kind.of(d)) return g.deck.row(d, @intCast(i));
        }
        return error.NoSuchStatement;
    }

    pub fn name(g: *Got, n: core.Name) []const u8 {
        return g.deck.names.str(n);
    }

    /// The value of a value slot's bits: a literal's number, or the
    /// tape's value with every name and probe read as `leaf`.
    pub fn value(g: *Got, v: u32, leaf: f64) !f64 {
        const val: expr.Val = @bitCast(v);
        switch (val.tag) {
            .num => return g.deck.nums.get(val.ix).value,
            .expr => {
                const ops = g.deck.tape.slice(g.deck.exprs.items[val.ix]);
                const depth = core.expr.depth(ops) orelse return error.MalformedTape;
                const stack = try g.arena.allocator().alloc(f64, depth);
                return core.expr.eval(.ieee, ops, g.deck.tape.consts.items, Env{ .leaf_value = leaf }, stack);
            },
            .name, .none, .call => return error.NotANumber,
        }
    }
};

/// An environment whose every leaf has one value.
pub const Env = struct {
    leaf_value: f64,

    pub fn leaf(e: Env, op: core.expr.Op, index: usize) f64 {
        _ = .{ op, index };
        return e.leaf_value;
    }

    pub fn draw(e: Env, index: usize, code: core.expr.Code, args: []const f64) f64 {
        _ = .{ e, index, code };
        return args[0];
    }
};

/// Reads `src` as the deck `deck.esp`. Free with `Got.deinit`.
pub fn read(src: []const u8) !Got {
    assert(src.len < std.math.maxInt(u32));
    var g: Got = .{ .arena = .init(testing.allocator), .src = src, .deck = undefined };
    errdefer g.deinit();
    g.deck = try root.parse(g.arena.allocator(), testing.io, .{ .path = "deck.esp", .bytes = src });
    return g;
}

/// `n` copies of `piece`, then `tail`; the caller frees it with `a`.
pub fn repeated(a: std.mem.Allocator, piece: []const u8, n: usize, tail: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.ensureTotalCapacity(a, piece.len * n + tail.len);
    for (0..n) |_| out.appendSliceAssumeCapacity(piece);
    out.appendSliceAssumeCapacity(tail);
    return out.toOwnedSlice(a);
}
