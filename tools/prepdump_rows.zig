//! The row dump of tools/prepdump.zig. In: a deck path. Out: the cards the
//! reader's first stage hands on (after lowering and includes, before
//! elaboration) for the statements elaboration may never reach, every
//! `.model` card and every card of a `.subckt` block, as tag and tokens;
//! and the markers of the deck's text (prepdump_text.zig).
//! Cites: none (house tool; `nldump --ast` prints the same cards).
//!
//! Contents:
//! - `pub fn dumpRows(io: Io, scratch: Allocator, path: []const u8, full: ?*Io.Writer, sem: ?*Io.Writer) !Markers`

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const netlist = @import("netlist");
const text_rules = @import("prepdump_text.zig");
const Markers = text_rules.Markers;
const scan = text_rules.scan;
const isNumberText = text_rules.isNumberText;

/// Reads the deck at `path` as `frontend.prepare` does, up to the first
/// stage, and writes per run `run <k>:` and one line `<tag>: tok|tok|...`
/// per `.model` card and per card of a `.subckt` block, nested ones
/// included, reached by an instance or not. `full` gets the tokens as
/// read; `sem` gets them without what is only spelling (`semLine`).
/// Returns the markers of the deck's text. Fails with the reader's error,
/// the rows before it written; everything it allocates is in `scratch`.
pub fn dumpRows(io: Io, scratch: Allocator, path: []const u8, full: ?*Io.Writer, sem: ?*Io.Writer) !Markers {
    assert(path.len != 0);
    const raw = try Io.Dir.cwd().readFileAlloc(io, path, scratch, .unlimited);
    const deck = try netlist.lang.lower(scratch, scratch, raw, path, .top);
    var marks: Markers = .{};
    // `.vec` is gone once the includes are expanded.
    scan(deck, &marks);
    const runs = try netlist.source.splitAlters(scratch, deck);
    for (runs, 0..) |run, k| {
        const text = try netlist.source.expand(io, std.heap.page_allocator, scratch, path, run);
        scan(text, &marks);
        const tree = try netlist.Ast.parse(scratch, text, .deck);
        for ([_]?*Io.Writer{ full, sem }) |sink| if (sink) |w| try w.print("run {d}:\n", .{k});
        var depth: u32 = 0;
        for (tree.cards.items(.tag), 0..) |tag, i| {
            if (tag == .subckt) depth += 1;
            if (depth != 0 or tag == .model) {
                if (full) |w| try fullLine(w, tree.cursor(@intCast(i)), @tagName(tag));
                if (sem) |w| try semLine(w, scratch, tree.cursor(@intCast(i)), tag);
            }
            if (tag == .ends and depth != 0) depth -= 1;
        }
        // A block left open is the reader's error, raised above.
        assert(depth <= tree.cards.len);
    }
    return marks;
}

// ---- private ----

/// One card as read: `<tag>: tok|tok|...`.
fn fullLine(w: *Io.Writer, card: netlist.Ast.Cursor, tag: []const u8) Io.Writer.Error!void {
    var c = card;
    var sep: u8 = ' ';
    try w.print("{s}:", .{tag});
    while (c.field()) |tok| : (sep = '|') {
        try w.writeByte(sep);
        try w.writeAll(tok);
    }
    try w.writeByte('\n');
}

/// One card without what is only spelling, as `<tag>: tok|tok|...`:
/// - a token loses one enclosing `{}`, `''` or `""`, and a number is `#`
///   and its f64 bits (`1k`, `1000` and `1e3` are one token);
/// - `.ends` loses the name after it;
/// - a device card's head `<letter>@name` or `?@name` is `name`, and a
///   `?@` card loses the parentheses around its ports;
/// - a `.model` card loses `(` and `)` and a `level=1` pair (a missing
///   level is 1), and when what follows its type is `key = value` triples
///   alone, they are sorted by key.
fn semLine(w: *Io.Writer, scratch: Allocator, card: netlist.Ast.Cursor, tag: netlist.tokenizer.Card) (Io.Writer.Error || Allocator.Error)!void {
    try w.print("{s}:", .{@tagName(tag)});
    if (tag == .ends) return w.writeAll(" .ends\n");
    var toks: std.ArrayList([]const u8) = .empty;
    var c = card;
    var free_x = false;
    while (c.field()) |tok| {
        var t = tok;
        if (toks.items.len == 0 and tag == .device and t.len > 2 and t[1] == '@') {
            free_x = t[0] == '?';
            t = t[2..];
        }
        if ((free_x or tag == .model) and (std.mem.eql(u8, t, "(") or std.mem.eql(u8, t, ")"))) continue;
        if (t.len >= 2) {
            const ends = [2]u8{ t[0], t[t.len - 1] };
            if (std.mem.eql(u8, &ends, "{}") or std.mem.eql(u8, &ends, "''") or std.mem.eql(u8, &ends, "\"\"")) t = t[1 .. t.len - 1];
        }
        if (isNumberText(t)) if (netlist.spice_number.spiceNumber(t)) |x| {
            t = try std.fmt.allocPrint(scratch, "#{x}", .{@as(u64, @bitCast(x))});
        };
        try toks.append(scratch, t);
    }
    // `.model name type`, then the settings.
    const fixed = if (tag == .model) @min(toks.items.len, 3) else toks.items.len;
    for (toks.items[0..fixed], 0..) |t, i| try w.print("{c}{s}", .{ @as(u8, if (i == 0) ' ' else '|'), t });
    const rest = toks.items[fixed..];
    const Setting = struct { key: []const u8, val: []const u8 };
    var settings: std.ArrayList(Setting) = .empty;
    var triples = rest.len % 3 == 0;
    var i: usize = 0;
    while (triples and i < rest.len) : (i += 3) {
        if (!std.mem.eql(u8, rest[i + 1], "=")) triples = false;
        if (std.mem.eql(u8, rest[i], "level") and std.mem.eql(u8, rest[i + 2], "#3ff0000000000000")) continue;
        try settings.append(scratch, .{ .key = rest[i], .val = rest[i + 2] });
    }
    if (!triples) {
        for (rest) |t| try w.print("|{s}", .{t});
    } else {
        std.mem.sort(Setting, settings.items, {}, struct {
            fn lt(_: void, x: Setting, y: Setting) bool {
                return std.mem.lessThan(u8, x.key, y.key);
            }
        }.lt);
        for (settings.items) |kv| try w.print("|{s}|=|{s}", .{ kv.key, kv.val });
    }
    try w.writeByte('\n');
}
