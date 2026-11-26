//! Tests: the device module's selection table against the frontend's
//! legacy one, which it will replace. Oracle: `src/frontend/Circuit/spice.zig`
//! itself, compiled into this root as the module `spice`: every card letter,
//! Verilog-A module name, LEVEL and type word it holds, compared by name in
//! both directions, so neither table holds an entry the other lacks. The
//! signs of the type words are the frontend's two lists
//! (src/frontend/Circuit/net_devices.zig:57-58 at b788538d), typed by hand.

const std = @import("std");
const testing = std.testing;
const device = @import("device");
const spice = @import("spice");
const B = device.Builtins;

// ---- private ----

/// The catalog name behind a lookup's answer, for a message.
fn nameOf(d: ?B.Device) []const u8 {
    return if (d) |x| B.get(x).name else "(none)";
}

/// Whether the catalog builds a model named `name`.
fn built(name: []const u8) bool {
    for (&B.descriptors) |*d| {
        if (std.mem.eql(u8, d.name, name)) return true;
    }
    return false;
}

/// The model spice.zig's LEVEL table of `letter` names for `level`, or null.
fn legacyLevel(letter: u8, level: u16) ?[]const u8 {
    for (spice.families) |f| {
        if (f.letter != letter) continue;
        for (f.levels) |e| if (e.level == level) return @tagName(e.model);
    }
    return null;
}

test "every legacy card letter builds the same model, and no row adds a letter" {
    var legacy: usize = 0;
    for (spice.letter_map.keys(), spice.letter_map.values()) |letter, id| {
        try testing.expectEqual(@as(usize, 1), letter.len);
        try testing.expectEqualStrings(@tagName(id), nameOf(B.byLetter(letter[0])));
        legacy += 1;
    }
    var rows: usize = 0;
    for (&B.descriptors) |*d| {
        if (d.letter == 0) continue;
        rows += 1;
        const id = spice.letter_map.get(&.{d.letter}) orelse {
            std.debug.print("row {s}: letter '{c}' is not a legacy letter\n", .{ d.name, d.letter });
            return error.TestUnexpectedResult;
        };
        try testing.expectEqualStrings(@tagName(id), d.name);
    }
    try testing.expect(legacy > 0);
    try testing.expectEqual(legacy, rows);
    // The five letters with a LEVEL table and no direct device build none.
    for ("mqjz") |letter| try testing.expectEqualStrings("(none)", nameOf(B.byLetter(letter)));
}

test "every legacy module name selects the same model, and no row adds a name" {
    var legacy: usize = 0;
    for (spice.module_map.keys(), spice.module_map.values()) |name, id| {
        try testing.expectEqualStrings(@tagName(id), nameOf(B.byModule(name)));
        legacy += 1;
    }
    var rows: usize = 0;
    for (&B.descriptors) |*d| for (d.modules) |name| {
        rows += 1;
        const id = spice.module_map.get(name) orelse {
            std.debug.print("row {s}: module '{s}' is not a legacy module name\n", .{ d.name, name });
            return error.TestUnexpectedResult;
        };
        try testing.expectEqualStrings(@tagName(id), d.name);
    };
    try testing.expect(legacy > 0);
    try testing.expectEqual(legacy, rows);
}

test "every legacy LEVEL selects the same model; a LEVEL with no model is listed as absent" {
    var legacy: usize = 0;
    var missing: usize = 0;
    for (spice.families) |f| for (f.levels) |e| {
        errdefer std.debug.print("letter '{c}' LEVEL {d}\n", .{ f.letter, e.level });
        const name = @tagName(e.model);
        if (built(name)) {
            try testing.expectEqualStrings(name, nameOf(B.byLevel(f.letter, e.level)));
            legacy += 1;
        } else {
            try testing.expectEqualStrings("(none)", nameOf(B.byLevel(f.letter, e.level)));
            const listed = for (device.select.absent) |a| {
                if (a.letter == f.letter and a.level == e.level and std.mem.eql(u8, a.name, name)) break true;
            } else false;
            try testing.expect(listed);
            missing += 1;
        }
    };
    var rows: usize = 0;
    for (&B.descriptors) |*d| for (d.levels) |level| {
        rows += 1;
        const name = legacyLevel(d.level_letter, level) orelse {
            std.debug.print("row {s}: letter '{c}' LEVEL {d} is not a legacy LEVEL\n", .{ d.name, d.level_letter, level });
            return error.TestUnexpectedResult;
        };
        try testing.expectEqualStrings(name, d.name);
    };
    try testing.expect(legacy > 0);
    try testing.expectEqual(legacy, rows);
    try testing.expectEqual(device.select.absent.len, missing);
    for (device.select.absent) |a| try testing.expectEqualStrings(a.name, legacyLevel(a.letter, a.level).?);
}

test "every legacy type word has its letter and its sign, and no word is added" {
    const n_words = [_][]const u8{ "nmos", "npn", "njf", "nmf", "nhfet", "vdmos", "vdmosn" };
    const p_words = [_][]const u8{ "pmos", "pnp", "pjf", "pmf", "phfet", "vdmosp" };
    var legacy: usize = 0;
    for (spice.families) |f| for (f.kinds) |word| {
        errdefer std.debug.print("type word {s}\n", .{word});
        const kind = device.select.kindOf(word) orelse return error.TestUnexpectedResult;
        try testing.expectEqual(f.letter, kind.letter);
        legacy += 1;
    };
    try testing.expectEqual(legacy, device.select.kinds.len);
    for (device.select.kinds) |kind| {
        errdefer std.debug.print("type word {s}\n", .{kind.word});
        try testing.expectEqual(@as(?u8, kind.letter), spice.familyOfKind(kind.word));
        const want: i8 = for (n_words) |w| {
            if (std.mem.eql(u8, w, kind.word)) break 1;
        } else for (p_words) |w| {
            if (std.mem.eql(u8, w, kind.word)) break -1;
        } else 0;
        try testing.expectEqual(want, kind.sign);
        if (kind.model.len != 0) try testing.expect(built(kind.model));
    }
    try testing.expectEqual(@as(?*const device.select.Kind, null), device.select.kindOf("psp103va"));
    try testing.expectEqual(@as(?*const device.select.Kind, null), device.select.kindOf("NMOS"));
}
