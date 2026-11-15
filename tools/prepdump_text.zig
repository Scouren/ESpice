//! The text rules of tools/prepdump.zig that need no reader. In: a legacy
//! deck's text, or one token. Out: the markers of the constructs that
//! leave the ESPice language (a deck that uses one is exempt from the dump
//! comparison with its translation, by name), and whether a token is
//! spelled as a number.
//! Cites: src/frontend/Netlist/card_table.zig `bTransformationWanted` and
//! reader_rcl.zig `lowersToB` (ngspice inpcom.c b_transformation_wanted),
//! mirrored by `readsCircuit`; docs/using/language.md "Not in the language".
//!
//! Contents:
//! - `pub const Markers = struct`, `Markers.write(m: Markers, w: *Io.Writer) Io.Writer.Error!void`
//! - `pub fn scan(text: []const u8, marks: *Markers) void`
//! - `pub fn isNumberText(t: []const u8) bool`

const std = @import("std");
const Io = std.Io;
const assert = std.debug.assert;

/// The constructs a legacy deck may use that the language does not keep,
/// each rewritten by the translator into another structure (`pwl`,
/// `bsource`), so such a deck's dumps need not equal its translation's.
pub const Markers = struct {
    /// A `.vec` card in the deck file itself.
    vec: bool = false,
    /// A V or I card with a `PAT(` source.
    pat: bool = false,
    /// A card with a `POLY(` form.
    poly: bool = false,
    /// An R, C or L card whose value reads `v(`, `i(`, `time`, `temper`
    /// or `hertz`, or a C card with `q=`.
    rcl: bool = false,

    /// Writes the set markers by name, comma-separated in the order above;
    /// `-` when none is set.
    pub fn write(m: Markers, w: *Io.Writer) Io.Writer.Error!void {
        var any = false;
        inline for (.{ "vec", "pat", "poly", "rcl" }) |name| if (@field(m, name)) {
            if (any) try w.writeByte(',');
            try w.writeAll(name);
            any = true;
        };
        if (!any) try w.writeByte('-');
    }
};

/// Sets in `marks` the markers the deck `text` shows, one physical line at
/// a time; its first line is the title and no card, and a `+` line belongs
/// to the card above it. Text only: a card of a subcircuit no instance
/// reaches counts.
pub fn scan(text: []const u8, marks: *Markers) void {
    const before = marks.*;
    defer {
        // A marker is only ever set.
        inline for (.{ "vec", "pat", "poly", "rcl" }) |name| assert(@field(marks, name) or !@field(before, name));
    }
    assert(text.len <= std.math.maxInt(u32));
    var head: u8 = 0;
    var it = std.mem.splitScalar(u8, text, '\n');
    _ = it.next();
    while (it.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '*') continue;
        var body = line;
        if (line[0] == '+') {
            body = line[1..];
        } else {
            head = std.ascii.toLower(line[0]);
            if (std.ascii.startsWithIgnoreCase(line, ".vec") and (line.len == 4 or line[4] == ' ' or line[4] == '\t')) marks.vec = true;
            // An R, C or L card's name and two nodes are no value.
            if (head == 'r' or head == 'c' or head == 'l') {
                var fields = std.mem.tokenizeAny(u8, line, " \t");
                for (0..3) |_| _ = fields.next();
                body = fields.rest();
            }
        }
        if ((head == 'v' or head == 'i') and hasWord(body, "pat", '(')) marks.pat = true;
        if (hasWord(body, "poly", '(')) marks.poly = true;
        if (head == 'r' or head == 'c' or head == 'l') {
            if (readsCircuit(body) or (head == 'c' and hasWord(body, "q", '='))) marks.rcl = true;
        }
    }
}

/// Whether `t` is spelled as a number: a mantissa, an exponent, then
/// letters only (a scale and a unit). `2n3904` is a name.
pub fn isNumberText(t: []const u8) bool {
    assert(t.len <= std.math.maxInt(u32));
    var i: usize = 0;
    if (i < t.len and (t[i] == '+' or t[i] == '-')) i += 1;
    const mantissa = i;
    while (i < t.len and (std.ascii.isDigit(t[i]) or t[i] == '.')) i += 1;
    if (i == mantissa or (i == mantissa + 1 and t[mantissa] == '.')) return false;
    if (i + 1 < t.len and (t[i] == 'e' or t[i] == 'E')) {
        var j = i + 1;
        if (t[j] == '+' or t[j] == '-') j += 1;
        const digits = j;
        while (j < t.len and std.ascii.isDigit(t[j])) j += 1;
        if (j != digits) i = j;
    }
    assert(i <= t.len);
    for (t[i..]) |c| if (!std.ascii.isAlphabetic(c)) return false;
    return true;
}

// ---- private ----

/// Whether `text` holds `word` (any case) as a whole word followed, after
/// optional blanks, by `next`.
fn hasWord(text: []const u8, comptime word: []const u8, next: u8) bool {
    var i: usize = 0;
    while (i + word.len < text.len) : (i += 1) {
        if (!std.ascii.eqlIgnoreCase(text[i..][0..word.len], word)) continue;
        if (i > 0 and isWordByte(text[i - 1])) continue;
        var j = i + word.len;
        while (j < text.len and (text[j] == ' ' or text[j] == '\t')) j += 1;
        if (j < text.len and text[j] == next) return true;
    }
    return false;
}

/// `card_table.bTransformationWanted` on text of any case: `p` reads a
/// node voltage, a branch current, `time`, `temper` or `hertz`.
fn readsCircuit(p: []const u8) bool {
    for (p, 0..) |c, i| {
        if (std.mem.findScalar(u8, "vithVITH", c) == null) continue;
        if (i > 0 and isWordByte(p[i - 1])) continue;
        const tail = p[i..];
        if (std.ascii.startsWithIgnoreCase(tail, "v(") or std.ascii.startsWithIgnoreCase(tail, "i(")) return true;
        for ([_][]const u8{ "temper", "hertz", "time" }) |w| {
            if (!std.ascii.startsWithIgnoreCase(tail, w)) continue;
            if (tail.len == w.len or !isWordByte(tail[w.len])) return true;
        }
    }
    return false;
}

fn isWordByte(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}

test scan {
    // Oracle: each card by hand against the four constructs' definitions.
    const t = std.testing;
    const cases = [_]struct { []const u8, Markers }{
        .{ "t\nR1 a b 1k\nC1 b 0 1p\nV1 a 0 PULSE(0 1 0 1n 1n 5n 10n)\n", .{} },
        .{ "t\n.vec 'stim.vec'\n", .{ .vec = true } },
        .{ "Capacitor island: charge before time stepping, v(a)\n.vector x\nRtime a 0 1k\n", .{} },
        .{ "t\nV1 a 0 PAT (1 0 0 1n 1n 5n b0101)\n", .{ .pat = true } },
        .{ "t\nR1 a pat 1k\nE1 o 0 POLY(2) a 0 b 0 0 1 1\n", .{ .poly = true } },
        .{ "t\nG1 o 0\n+ poly (1) a 0 0 1\n", .{ .poly = true } },
        .{ "t\nR1 a b r='v(a)*2'\n", .{ .rcl = true } },
        .{ "t\nR1 a b\n+ {1k*(1+TEMPER/100)}\n", .{ .rcl = true } },
        .{ "t\nC1 a b q='1p*v(a,b)'\nL1 a b 1n\n", .{ .rcl = true } },
        .{ "t\nC1 a b Q = 1p\n", .{ .rcl = true } },
        .{ "t\nR1 v(a) b 1k\nB1 o 0 v=v(a)*time\nRx a b 'rtime*hertz_x'\n", .{} },
    };
    for (cases) |case| {
        var got: Markers = .{};
        scan(case[0], &got);
        try t.expectEqual(case[1], got);
    }
}

test "a number is told from a name that starts with one" {
    const t = std.testing;
    for ([_][]const u8{ "1k", "1", "0.5", ".5", "-1.5e-3", "1e3", "10pF", "1meg", "2.2kOhm", "+3" }) |s| try t.expect(isNumberText(s));
    for ([_][]const u8{ "2n3904", "r1", "", ".", "1.2.3x4", "a", "-", "1k2", "n1" }) |s| try t.expect(!isNumberText(s));
}
