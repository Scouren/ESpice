//! The language path against the legacy path, one circuit through both:
//! a deck in the ESPice language through `prepareLanguage` (the reader,
//! the elaborator, `device.build`, `publish`) and its legacy twin through
//! `prepare` and `build` (the front end that ships) give the same
//! `Prepared`: the frozen circuit in every field the bound golden prints
//! and more (build_agree.zig `expectSameCircuit`), and the deck in every
//! field, part by part, numbers by their bits. A name compares as the
//! legacy reader flattens it (`<letter>.<path>`, ngspice's) against the
//! language's `<path>` (tools/flat_name.zig's rule). The docs twin divider
//! is copied byte for byte from docs/examples/divider.sp and
//! tests/lang/examples/divider.esp; the other decks are written here,
//! each from statements the elaborator reads, every number one both
//! readers read exactly (a small whole mantissa times a power of ten).
//! Oracle: the legacy path (a differential test); a refusal's row and
//! place, and a statement nothing reads yet, by hand.

const std = @import("std");
const testing = std.testing;
const core = @import("core");
const device = @import("device");
const input = @import("../Jobs.zig");
const same = @import("build_agree.zig");

/// docs/examples/divider.sp and tests/lang/examples/divider.esp.
const divider_sp = "Voltage divider\n* A 10 V source across 1k over 3k.\nV1 in 0 DC 10\nR1 in out 1k\nR2 out 0 3k\n.op\n.end\n";
const divider_esp = ".title \"Voltage divider\"\n// A 10 V source across 1k over 3k.\nV1 (in 0)  vsource  dc=10V\nR1 (in out) resistor r=1k\nR2 (out 0)  resistor r=3k\n.op\n";

/// A hierarchy: docs/examples/opamp_subckt without its AC drive and its
/// `.tf` and `.ac`, with R1 a number.
const amp_sp =
    \\hierarchy
    \\.subckt amp inp inn out a0=100k rout=10
    \\E1 int 0 inp inn {a0}
    \\R1 int p1 15.9k
    \\C1 p1 0 1u
    \\E2 drv 0 p1 0 1
    \\Ro drv out {rout}
    \\.ends amp
    \\VIN in 0 DC 0.1
    \\R1 in inv 1k
    \\R2 inv out 10k
    \\X1 0 inv out amp a0=200k
    \\RL out 0 10k
    \\.op
    \\.end
    \\
;
const amp_esp =
    \\.title "hierarchy"
    \\.subckt amp (inp inn out) a0=100k rout=10 {
    \\    E1 (int 0 inp inn) vcvs gain=a0
    \\    R1 (int p1) resistor r=15.9k
    \\    C1 (p1 0) capacitor c=1uF
    \\    E2 (drv 0 p1 0) vcvs gain=1
    \\    Ro (drv out) resistor r=rout
    \\}
    \\VIN (in 0) vsource dc=0.1V
    \\R1 (in inv) resistor r=1k
    \\R2 (inv out) resistor r=10k
    \\X1 (0 inv out) amp a0=200k
    \\RL (out 0) resistor r=10k
    \\.op
    \\
;

/// Every source and controlled source the elaborator reads, a current
/// source with `m=`, an inductor and a capacitor, each node with a DC path.
const flat_sp =
    \\flat
    \\V1 a 0 DC 2
    \\I1 0 b 1m m=2
    \\R1 a b 1k
    \\R2 b 0 2k
    \\L1 b c 1u
    \\R3 c 0 1k
    \\C1 c 0 1n
    \\E1 e 0 b 0 3
    \\RE e 0 1k
    \\G1 0 g b 0 1m
    \\RG g 0 1k
    \\.op
    \\.end
    \\
;
const flat_esp =
    \\.title "flat"
    \\V1 (a 0) vsource dc=2V
    \\I1 (0 b) isource dc=1mA m=2
    \\R1 (a b) resistor r=1k
    \\R2 (b 0) resistor r=2k
    \\L1 (b c) inductor l=1uH
    \\R3 (c 0) resistor r=1k
    \\C1 (c 0) capacitor c=1nF
    \\E1 (e 0 b 0) vcvs gain=3
    \\RE (e 0) resistor r=1k
    \\G1 (0 g b 0) vccs gm=1mS
    \\RG (g 0) resistor r=1k
    \\.op
    \\
;

// ---- private ----

/// Fails unless `new` is `old` or `old` is the legacy reader's flattened
/// form of it: the first byte where they differ starts a name piece
/// (the text's start or after `(`) that `old` spells `<letter>.` and
/// `new` does not, and the rest agrees.
fn expectName(old: []const u8, new: []const u8) !void {
    const at = std.mem.findDiff(u8, old, new) orelse return;
    const flat = at + 2 < old.len and old[at + 1] == '.' and std.ascii.isAlphabetic(old[at]) and (at == 0 or old[at - 1] == '(');
    if (!flat) return testing.expectEqualStrings(old, new);
    try testing.expectEqualStrings(old[at + 2 ..], new[at..]);
}

/// Fails at the first part of `old` that `new` does not have: a number
/// by its bits; a slice, an array, a struct, an optional and a union part
/// by part; a string as a name (`expectName`); anything else by
/// `expectEqual`.
fn expectSame(comptime T: type, old: T, new: T) !void {
    switch (@typeInfo(T)) {
        .pointer => |p| if (p.size != .slice) {
            try testing.expectEqual(old, new);
        } else if (p.child == u8) {
            try expectName(old, new);
        } else {
            try testing.expectEqual(old.len, new.len);
            for (old, new) |o, n| try expectSame(p.child, o, n);
        },
        .array => |r| for (old, new) |o, n| try expectSame(r.child, o, n),
        .@"struct" => |s| inline for (s.field_names, s.field_types) |name, F| try expectSame(F, @field(old, name), @field(new, name)),
        .optional => |o| {
            try testing.expectEqual(old == null, new == null);
            if (old) |x| try expectSame(o.child, x, new.?);
        },
        .@"union" => {
            try testing.expectEqual(std.meta.activeTag(old), std.meta.activeTag(new));
            switch (old) {
                inline else => |x, tag| try expectSame(@TypeOf(x), x, @field(new, @tagName(tag))),
            }
        },
        .float => try testing.expectEqualSlices(u8, std.mem.asBytes(&old), std.mem.asBytes(&new)),
        else => try testing.expectEqual(old, new),
    }
}

/// Prepares `legacy` through the shipped front end and `lang` through
/// `prepareLanguage`, and compares the two.
fn agree(legacy: []const u8, lang: []const u8) !void {
    var lib = try device.Library.init(testing.allocator);
    defer lib.deinit();
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const nl = try input.prepare(testing.io, a, .{ .bytes = .{ .data = legacy, .origin = "legacy.sp" } }, &.{});
    var old = try input.build(&lib, a, a, nl);
    defer old.deinit();
    var diags: []const core.Diag = &.{};
    var new = try input.prepareLanguage(testing.io, &lib, a, a, .{ .bytes = .{ .data = lang, .origin = "lang.esp" } }, &diags);
    defer new.deinit();
    try testing.expectEqual(0, diags.len);
    try same.expectSameCircuit(&old.circuit, &new.circuit);
    try expectSame(core.Deck, old.deck, new.deck);
    try testing.expectEqual(0, old.runs.len + new.runs.len + old.sss.len + new.sss.len);
    try testing.expect(old.tuner == null and new.tuner == null and old.tuning == null and new.tuning == null);
}

test "the docs twin divider prepares through the reader and the elaborator as through the legacy path" {
    try agree(divider_sp, divider_esp);
}

test "a hierarchy prepares as its legacy twin: subcircuit rows, two vcvs branches, names by path" {
    try agree(amp_sp, amp_esp);
}

test "every source the elaborator reads, an inductor and both voltage-controlled sources prepare as their legacy twin" {
    try agree(flat_sp, flat_esp);
}

test "a value a device refuses is a row at its statement; a statement no stage reads yet is NotElaborated" {
    // Oracle: by hand. R1's r = 1e308*10 overflows to infinity, which no
    // stage before binding refuses (the elaborator refuses NaN alone) and
    // the binder refuses as not finite: one row `not_a_number` (5005) at
    // R1's statement, after the reader's and the elaborator's none. A
    // `.tran` is read by no stage yet.
    var lib = try device.Library.init(testing.allocator);
    defer lib.deinit();
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const src = "V1 (a 0) vsource dc=1V\nR1 (a 0) resistor r=1e308*10\n.op\n";
    var diags: []const core.Diag = &.{};
    try testing.expectError(error.ParseError, input.prepareLanguage(testing.io, &lib, a, a, .{ .bytes = .{ .data = src, .origin = "bad.esp" } }, &diags));
    try testing.expectEqual(1, diags.len);
    try testing.expectEqual(core.diag.Code.not_a_number, diags[0].code);
    try testing.expectEqual(std.mem.find(u8, src, "R1").?, diags[0].at);
    const tran = "R1 (a 0) resistor r=1k\n.tran stop=1ms step=1us\n";
    try testing.expectError(error.NotElaborated, input.prepareLanguage(testing.io, &lib, a, a, .{ .bytes = .{ .data = tran, .origin = "tran.esp" } }, &diags));
}
