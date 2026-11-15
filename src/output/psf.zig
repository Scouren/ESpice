//! Cadence PSF ASCII: a validated plot in, the HEADER, TYPE, SWEEP, TRACE
//! and VALUE sections out. A plot with more than one point writes its first
//! variable as the SWEEP and the rest as TRACEs, every point under one
//! VALUE. A single point writes neither SWEEP nor TRACE and names each
//! value's type beside it, as an operating-point file does; no point at all
//! writes the HEADER alone. Numbers carry a signed exponent.
//! Cites: none published (Cadence's PSF ASCII is unpublished). The layout
//! is the one psf_utils 1.11 parses: one VALUE section, a PROP after each
//! sweep's type, `"name" "type" value` without a sweep, a real with a
//! decimal point or a signed exponent.
//!
//! Contents:
//! - `pub const concatenates = false`
//! - `pub fn encode(w: *Io.Writer, plot: Plot) Io.Writer.Error!void`

const std = @import("std");
const Io = std.Io;
const assert = std.debug.assert;
const Plot = @import("plot.zig").Plot;

/// One dataset per file.
pub const concatenates = false;

/// Writes `plot`, which must have passed `plot.validatePlot(.psf, ...)`.
/// Asserts that it has variables and one sample row per point.
pub fn encode(w: *Io.Writer, plot: Plot) Io.Writer.Error!void {
    assert(plot.result.varnames.len > 0);
    assert(plot.result.data.len == plot.result.npoints * plot.stride());
    const names = plot.result.varnames;
    const complex = plot.result.is_complex;
    const kind: []const u8 = if (complex) "complex" else "real";
    try w.writeAll("HEADER\n");
    try w.writeAll("\"PSFversion\" \"1.00\"\n");
    try w.writeAll("\"simulator\" \"espice\"\n");
    try w.writeAll("\"title\" ");
    try string(w, plot.title);
    try w.writeAll("\n\"plotname\" ");
    try string(w, plot.result.plotname);
    try w.writeByte('\n');
    // A VALUE section holds at least one value.
    if (plot.result.npoints == 0) return w.writeAll("END\n");
    try w.writeAll("TYPE\n");
    try w.writeAll("\"real\" FLOAT DOUBLE\n");
    if (complex) try w.writeAll("\"complex\" COMPLEX DOUBLE\n");

    const has_sweep = plot.result.npoints > 1;
    const first_trace: usize = @intFromBool(has_sweep);
    if (has_sweep) {
        try w.writeAll("SWEEP\n");
        try string(w, names[0]);
        try w.writeAll(" \"real\" PROP(\"key\" \"sweep\")\nTRACE\n");
        for (names[first_trace..]) |name| {
            try string(w, name);
            try w.print(" \"{s}\"\n", .{kind});
        }
    }

    // One VALUE section holds every point.
    try w.writeAll("VALUE\n");
    for (0..plot.result.npoints) |pt| {
        const row = plot.point(pt);
        // The sweep is written as real: its real part in either layout.
        if (has_sweep) {
            try string(w, names[0]);
            try w.writeByte(' ');
            try number(w, row[0]);
            try w.writeByte('\n');
        }
        for (first_trace..names.len) |v| {
            try string(w, names[v]);
            // Without a TRACE section each value names its own type.
            if (!has_sweep) try w.print(" \"{s}\"", .{kind});
            if (complex) {
                try w.writeAll(" (");
                try number(w, row[2 * v]);
                try w.writeByte(' ');
                try number(w, row[2 * v + 1]);
                try w.writeAll(")\n");
            } else {
                try w.writeByte(' ');
                try number(w, row[v]);
                try w.writeByte('\n');
            }
        }
    }
    try w.writeAll("END\n");
}

// ---- private ----

/// `x` as a PSF number: the shortest digits that read back as the same
/// f64, in scientific form with the exponent's sign always written
/// (`1.5e+0`), since a reader of C's `%e` takes no bare `e0`. NaN and
/// infinity print as `nan` and `inf`.
fn number(w: *Io.Writer, x: f64) Io.Writer.Error!void {
    var buf: [std.fmt.float.min_buffer_size]u8 = undefined;
    // The buffer holds every f64 in scientific form.
    const text = std.fmt.float.render(&buf, x, .{ .mode = .scientific }) catch unreachable;
    assert(text.len > 0);
    const e = std.mem.indexOfScalar(u8, text, 'e') orelse return w.writeAll(text);
    assert(e + 1 < text.len);
    try w.writeAll(text[0 .. e + 1]);
    if (text[e + 1] != '-') try w.writeByte('+');
    try w.writeAll(text[e + 1 ..]);
}

/// `s` as a PSF string: quoted, its quotes and backslashes escaped (#61).
fn string(w: *Io.Writer, s: []const u8) Io.Writer.Error!void {
    try w.writeByte('"');
    for (s) |c| {
        if (c == '"' or c == '\\') try w.writeByte('\\');
        try w.writeByte(c);
    }
    try w.writeByte('"');
}

// Oracle of every golden below: psf_utils 1.11 (Ken Kundert's PSF ASCII
// reader) parses these exact bytes and returns the sweep and every value.
// Its grammar has one `VALUE` keyword per file, a kind after each sweep's
// type name, no TRACE section without a SWEEP, and numbers with a decimal
// point or a signed exponent. Reader command, in the directory of `f.psf`:
// python -c "from psf_utils import PSF; p = PSF('f.psf', use_cache=False); print(p.get_sweep(), [(s.name, s.ordinate) for s in p.all_signals()])"

test "PSF: quotes and backslashes in strings are escaped" {
    var buf: [512]u8 = undefined;
    var w: Io.Writer = .fixed(&buf);
    try encode(&w, .{ .title = "a \"q\" b\\s", .result = .{ .plotname = "Operating Point", .varnames = &.{"v(\"x\")"}, .is_complex = false, .npoints = 1, .data = &.{1} } });
    try std.testing.expect(std.mem.indexOf(u8, w.buffered(), "\"title\" \"a \\\"q\\\" b\\\\s\"\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, w.buffered(), "VALUE\n\"v(\\\"x\\\")\" \"real\" 1e+0\n") != null);
}

test "PSF: a single point has no SWEEP and no TRACE, and each value names its type" {
    var buf: [512]u8 = undefined;
    var w: Io.Writer = .fixed(&buf);
    try encode(&w, .{ .title = "op test", .result = .{ .plotname = "Operating Point", .varnames = &.{ "v(out)", "v(in)" }, .is_complex = false, .npoints = 1, .data = &.{ 1.5, 3.3 } } });
    try std.testing.expectEqualStrings("HEADER\n\"PSFversion\" \"1.00\"\n\"simulator\" \"espice\"\n\"title\" \"op test\"\n" ++
        "\"plotname\" \"Operating Point\"\nTYPE\n\"real\" FLOAT DOUBLE\n" ++
        "VALUE\n\"v(out)\" \"real\" 1.5e+0\n\"v(in)\" \"real\" 3.3e+0\nEND\n", w.buffered());
}

test "PSF: a complex sweep writes its first variable as a real SWEEP and every point under one VALUE" {
    var buf: [512]u8 = undefined;
    var w: Io.Writer = .fixed(&buf);
    try encode(&w, .{ .title = "ac psf", .result = .{ .plotname = "AC Analysis", .varnames = &.{ "frequency", "v(out)" }, .is_complex = true, .npoints = 2, .data = &.{ 1.0, 0.0, 0.5, -0.5, 10.0, 0.0, 0.1, -0.9 } } });
    try std.testing.expectEqualStrings("HEADER\n\"PSFversion\" \"1.00\"\n\"simulator\" \"espice\"\n\"title\" \"ac psf\"\n" ++
        "\"plotname\" \"AC Analysis\"\nTYPE\n\"real\" FLOAT DOUBLE\n\"complex\" COMPLEX DOUBLE\n" ++
        "SWEEP\n\"frequency\" \"real\" PROP(\"key\" \"sweep\")\nTRACE\n\"v(out)\" \"complex\"\n" ++
        "VALUE\n\"frequency\" 1e+0\n\"v(out)\" (5e-1 -5e-1)\n\"frequency\" 1e+1\n\"v(out)\" (1e-1 -9e-1)\nEND\n", w.buffered());
}

test "PSF: a real sweep's numbers carry a signed exponent and read back bit for bit" {
    // Oracle: a round trip through std.fmt.parseFloat, and the reader's own
    // token rule, a real has a decimal point or an exponent with its sign
    // (psf_utils 1.11 parse.py `real_w_exp`).
    const a = std.testing.allocator;
    const specials = [_]f64{ 0, -0.0, 1, 1.5, 5e-324, -2.2250738585072014e-308, std.math.floatMax(f64), 0.1, 1.0 / 3.0, 1e9, -3.25e10, 7.0000005e-12 };
    var data: [2 * specials.len]f64 = undefined;
    for (specials, 0..) |x, i| {
        data[2 * i] = @floatFromInt(i);
        data[2 * i + 1] = x;
    }
    var out: Io.Writer.Allocating = .init(a);
    defer out.deinit();
    try encode(&out.writer, .{ .title = "t", .result = .{ .plotname = "Transient Analysis", .varnames = &.{ "time", "v(a)" }, .is_complex = false, .npoints = specials.len, .data = &data } });
    try std.testing.expectEqual(1, std.mem.count(u8, out.written(), "VALUE\n"));
    const marker = "VALUE\n";
    var lines = std.mem.splitScalar(u8, out.written()[std.mem.indexOf(u8, out.written(), marker).? + marker.len ..], '\n');
    for (data, 0..) |want, i| {
        const line = lines.next().?;
        const name = if (i % 2 == 0) "\"time\" " else "\"v(a)\" ";
        try std.testing.expect(std.mem.startsWith(u8, line, name));
        const text = line[name.len..];
        const e = std.mem.indexOfScalar(u8, text, 'e').?;
        try std.testing.expect(text[e + 1] == '+' or text[e + 1] == '-');
        try std.testing.expectEqual(@as(u64, @bitCast(want)), @as(u64, @bitCast(try std.fmt.parseFloat(f64, text))));
    }
    try std.testing.expectEqualStrings("END", lines.next().?);
}

test "PSF with no points is its header alone" {
    // Oracle: psf_utils 1.11's grammar takes `HEADER ... END` alone
    // (`contents : header_section end`) and no VALUE section without a value.
    var buf: [512]u8 = undefined;
    var w: Io.Writer = .fixed(&buf);
    try encode(&w, .{ .title = "t", .result = .{ .plotname = "Transient Analysis", .varnames = &.{ "time", "v(a)" }, .is_complex = false, .npoints = 0, .data = &.{} } });
    try std.testing.expectEqualStrings("HEADER\n\"PSFversion\" \"1.00\"\n\"simulator\" \"espice\"\n\"title\" \"t\"\n\"plotname\" \"Transient Analysis\"\nEND\n", w.buffered());
}
