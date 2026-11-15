//! The one map from a name as the legacy reader flattens it to the name the
//! one-pass reader of the ESPice language gives the same thing. In: a device
//! name, a node name or a vector that names them. Out: the same text with
//! each legacy device name `<letter>.<path>.<leaf>` written `<path>.<leaf>`.
//! The legacy reader prefixes a device inside a subcircuit with its element
//! letter (`m.x1.m1`, ngspice's flattening); the language's names are the
//! instance path alone (`x1.m1`). Nodes never carried the letter (`x1.n1`).
//! Used by the dump comparison (tools/prepdump.zig) and wherever a recorded
//! expectation names a vector; it goes when the legacy reader does.
//! Cites: ngspice subckt.c (translate: `<letter>.<path>.<name>`);
//! docs/using/language.md "Names".
//!
//! Contents:
//! - `pub const Kind = enum { device, node, vector }`
//! - `pub fn flatName(out: []u8, legacy: []const u8, kind: Kind) []const u8`

const std = @import("std");
const assert = std.debug.assert;

/// What the text is: one device (card) name, one node name, or a vector or
/// label that may name several (`i(v.x1.vs)`, `@m.x1.m1[gm]`, `r.x1.r1@r`).
pub const Kind = enum { device, node, vector };

/// Writes `legacy` into `out` with every legacy device name in its path
/// form and returns the written part; `out` may be `legacy`'s own bytes.
/// Bytes are otherwise unchanged (case included). The rule, per name:
/// - `.device`: a name whose first segment is one ASCII letter and which has
///   three or more dot-separated segments loses that letter and its dot
///   (`r.x1.r1` is `x1.r1`); any other name is a top-level card's.
/// - `.node`: unchanged, unless it holds a `#`: a device's own node is
///   named after the device (`v.x1.vp#res`), and the part before the `#`
///   follows the device rule.
/// - `.vector`: split at every byte that is not a letter, a digit or one of
///   `_ . $ #`. A piece inside `v(...)` follows the node rule; any other
///   piece the device rule, after a leading `onoise_` or `inoise_`.
/// A top-level card or a node whose own name starts `<letter>.` and has
/// three segments is indistinguishable from a flattened device and is
/// mapped too. Asserts that `out` holds `legacy.len` bytes.
pub fn flatName(out: []u8, legacy: []const u8, kind: Kind) []const u8 {
    assert(out.len >= legacy.len);
    var n: usize = 0;
    var i: usize = 0;
    var in_v = false;
    while (i < legacy.len) {
        if (kind == .vector and !isNameByte(legacy[i])) {
            if (legacy[i] == ')') in_v = false;
            out[n] = legacy[i];
            n += 1;
            i += 1;
            continue;
        }
        const end = if (kind == .vector) pieceEnd(legacy, i) else legacy.len;
        const piece = legacy[i..end];
        // `v(`: the pieces up to the `)` are nodes.
        if (kind == .vector and end < legacy.len and legacy[end] == '(' and std.ascii.eqlIgnoreCase(piece, "v")) in_v = true;
        const skip = dropLen(piece, if (kind == .node or in_v) .node else .device);
        const lead = skip.lead;
        std.mem.copyForwards(u8, out[n..], piece[0..lead]);
        std.mem.copyForwards(u8, out[n + lead ..], piece[lead + skip.drop ..]);
        n += piece.len - skip.drop;
        i = end;
    }
    assert(n <= legacy.len);
    return out[0..n];
}

// ---- private ----

/// Whether `c` can be part of a name inside a vector.
fn isNameByte(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c == '.' or c == '$' or c == '#';
}

/// The end of the run of name bytes that starts at `start`.
fn pieceEnd(text: []const u8, start: usize) usize {
    var i = start;
    while (i < text.len and isNameByte(text[i])) i += 1;
    return i;
}

/// How much of `piece` goes: `drop` bytes after its first `lead` bytes.
fn dropLen(piece: []const u8, kind: Kind) struct { lead: usize, drop: usize } {
    var lead: usize = 0;
    if (kind == .device) for ([_][]const u8{ "onoise_", "inoise_" }) |prefix| {
        if (std.ascii.startsWithIgnoreCase(piece, prefix)) lead = prefix.len;
    };
    const name = piece[lead..];
    const head = name[0 .. std.mem.findScalar(u8, name, '#') orelse name.len];
    if (kind == .node and head.len == name.len) return .{ .lead = 0, .drop = 0 };
    const flattened = head.len > 2 and std.ascii.isAlphabetic(head[0]) and head[1] == '.' and
        std.mem.findScalar(u8, head[2..], '.') != null;
    return .{ .lead = lead, .drop = if (flattened) 2 else 0 };
}

test "flatName: the names of a hierarchical deck" {
    // Oracle: the names today's reader gives docs/examples/opamp_subckt.sp
    // (`X1 0 inv out opamp`, whose body holds E1, R1, C1, E2, Ro and the
    // nets int, p1, drv), read off `nldump --text`, against the instance
    // path the language defines for each.
    const t = std.testing;
    var buf: [64]u8 = undefined;
    for ([_][2][]const u8{
        .{ "e.x1.e1", "x1.e1" }, .{ "r.x1.r1", "x1.r1" }, .{ "c.x1.c1", "x1.c1" }, .{ "e.x1.e2", "x1.e2" },           .{ "r.x1.ro", "x1.ro" },
        // Top-level cards and a free-named device two levels down.
        .{ "vin", "vin" },       .{ "r1", "r1" },         .{ "rl", "rl" },         .{ "r.x1.xc.load", "x1.xc.load" }, .{ "M.X1.M1", "X1.M1" },
        // Two segments are a top-level name with a dot, not a flattened one.
        .{ "r.a", "r.a" },       .{ "x1.r1", "x1.r1" },
    }) |row| try t.expectEqualStrings(row[1], flatName(&buf, row[0], .device));
    for ([_][2][]const u8{
        .{ "x1.int", "x1.int" }, .{ "x1.p1", "x1.p1" },           .{ "0", "0" },             .{ "inv", "inv" },
        // A node of a doubly nested instance named by one letter keeps its name.
        .{ "a.b.n1", "a.b.n1" },
        // A device's own node carries the device's name.
        .{ "v.x1.vp#res", "x1.vp#res" }, .{ "vp1#res", "vp1#res" },
    }) |row| try t.expectEqualStrings(row[1], flatName(&buf, row[0], .node));
    for ([_][2][]const u8{
        .{ "i(v.x1.vs)", "i(x1.vs)" },                                           .{ "v(x1.int)", "v(x1.int)" },
        .{ "v(x1.int,x1.p1)", "v(x1.int,x1.p1)" },                               .{ "v(a.b.n1)", "v(a.b.n1)" },
        .{ "v(v.x1.vp#res)", "v(x1.vp#res)" },                                   .{ "@m.xp.msky130_fd_pr__pfet_01v8[gm]", "@xp.msky130_fd_pr__pfet_01v8[gm]" },
        .{ "@m1[gm]", "@m1[gm]" },                                               .{ "onoise_r.x1.r1", "onoise_x1.r1" },
        .{ "r.x1.r1@r", "x1.r1@r" },                                             .{ "nch@vth0", "nch@vth0" },
        .{ "v(out)*i(v.x1.vs) + V(e.x1.e1#p)", "v(out)*i(x1.vs) + V(x1.e1#p)" }, .{ "time", "time" },
        .{ "p=1.5, r.x1.r1=2", "p=1.5, x1.r1=2" },                               .{ "", "" },
    }) |row| try t.expectEqualStrings(row[1], flatName(&buf, row[0], .vector));
}

test "flatName: in place, and never longer" {
    var text = "i(v.x1.vs) @m.x1.m1[id]".*;
    try std.testing.expectEqualStrings("i(x1.vs) @x1.m1[id]", flatName(&text, &text, .vector));
    // Seeded bytes: the output is the input less whole `<letter>.` pairs.
    var prng = std.Random.DefaultPrng.init(1);
    const rand = prng.random();
    for (0..2000) |_| {
        var in: [24]u8 = undefined;
        for (&in) |*c| c.* = "abx1.#(),@_ v"[rand.uintLessThan(usize, 13)];
        var out: [24]u8 = undefined;
        inline for (.{ Kind.device, Kind.node, Kind.vector }) |kind| {
            const got = flatName(&out, &in, kind);
            try std.testing.expect(got.len <= in.len and (in.len - got.len) % 2 == 0);
            // A second pass may strip again only where the first exposed a new `<letter>.` head.
            if (kind == .node and std.mem.findScalar(u8, &in, '#') == null) try std.testing.expectEqualStrings(&in, got);
        }
    }
}
