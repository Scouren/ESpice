//! Tests of the ESPice reader's number literals. Oracles: the prefix and
//! unit tables and the three safety rules of docs/using/language.md
//! "Numbers and units", typed here by hand; values computed outside the
//! code under test, as ngspice's INPevaluate arithmetic (integer mantissa
//! times a power of ten) evaluated in Python on IEEE doubles; codes
//! pinned, never message text.

const std = @import("std");
const testing = std.testing;
const core = @import("core");
const number = @import("number.zig");
const Code = core.diag.Code;
const Prefix = number.Prefix;
const Unit = number.Unit;

// ---- private ----

fn expectNumber(text: []const u8, value: f64, prefix: ?Prefix, unit: ?Unit) !void {
    const got = number.read(text);
    errdefer std.debug.print("number {s}: {any}\n", .{ text, got });
    try testing.expectEqual(@as(?Code, null), got.code);
    try testing.expectEqual(value, got.number.?.value);
    try testing.expectEqual(prefix, got.number.?.prefix);
    try testing.expectEqual(unit, got.number.?.unit);
}

fn expectRefused(text: []const u8, code: Code) !void {
    const got = number.read(text);
    errdefer std.debug.print("number {s}: {any}\n", .{ text, got });
    try testing.expectEqual(@as(?Code, code), got.code);
    try testing.expect(got.number == null);
    // The stage reports the codes it lists and no other.
    try testing.expect(std.mem.findScalar(Code, &number.codes, code) != null);
}

test "each prefix is its power of ten" {
    // Oracle: the Prefix table of language.md "Numbers and units": a 1e-18,
    // f 1e-15, p 1e-12, n 1e-9, u 1e-6, m 1e-3, k 1e3, M 1e6, G 1e9, T 1e12.
    try expectNumber("1a", 1e-18, .a, null);
    try expectNumber("1f", 1e-15, .f, null);
    try expectNumber("1p", 1e-12, .p, null);
    try expectNumber("1n", 1e-9, .n, null);
    try expectNumber("1u", 1e-6, .u, null);
    try expectNumber("1m", 1e-3, .m, null);
    try expectNumber("1k", 1e3, .k, null);
    try expectNumber("1MHz", 1e6, .M, .Hz);
    try expectNumber("1G", 1e9, .G, null);
    try expectNumber("1T", 1e12, .T, null);
}

test "each unit is its quantity, and changes no value" {
    // Oracle: the Unit table of language.md "Numbers and units", by hand.
    const rows = [_]struct { []const u8, Unit, number.Quantity }{
        .{ "3V", .V, .voltage },     .{ "3A", .A, .current },        .{ "3s", .s, .time },
        .{ "3Hz", .Hz, .frequency }, .{ "3Ohm", .Ohm, .resistance }, .{ "3S", .S, .conductance },
        .{ "3H", .H, .inductance },  .{ "3m", .m, .length },         .{ "3C", .C, .temperature },
        .{ "3deg", .deg, .angle },
    };
    for (rows) |row| {
        const text, const unit, const quantity = row;
        // `3m` alone is milli (the next test); every other row is a bare unit.
        if (unit == .m) continue;
        try expectNumber(text, 3, null, unit);
        try testing.expectEqual(quantity, number.quantityOf(unit));
    }
    try testing.expectEqual(number.Quantity.length, number.quantityOf(.m));
    try testing.expectEqual(number.Quantity.capacitance, number.quantityOf(.F));
    try testing.expectEqual(number.Quantity.ratio, number.quantityOf(.pct));
    // The unit names are exactly the table's twelve.
    const names = [_][]const u8{ "V", "A", "s", "Hz", "Ohm", "S", "F", "H", "m", "C", "deg", "pct" };
    try testing.expectEqual(names.len, @typeInfo(Unit).@"enum".field_names.len);
    for (names, @typeInfo(Unit).@"enum".field_names) |want, got| try testing.expectEqualStrings(want, got);
}

test "a lone prefix letter is the prefix; case tells prefix and unit apart" {
    // Oracle: language.md "Numbers and units": "A lone letter that is a
    // prefix is the prefix: `1m` is 1e-3, `1mm` is a millimetre"; prefixes
    // and units are case-sensitive.
    try expectNumber("1m", 1e-3, .m, null);
    try expectNumber("1mm", 1e-3, .m, .m);
    try expectNumber("1ms", 1e-3, .m, .s);
    try expectNumber("1mS", 1e-3, .m, .S);
    try expectNumber("1s", 1, null, .s);
    try expectNumber("1S", 1, null, .S);
    try expectNumber("1a", 1e-18, .a, null);
    try expectNumber("1A", 1, null, .A);
    try expectNumber("1H", 1, null, .H);
    try expectNumber("27C", 27, null, .C);
    try expectNumber("90deg", 90, null, .deg);
    try expectNumber("1fF", 1e-15, .f, .F);
    try expectNumber("1f", 1e-15, .f, null);
}

test "the value is ngspice's: integer mantissa times a power of ten" {
    // Oracle: INPevaluate's arithmetic, evaluated in Python on doubles
    // (m * float("1e<k>")): 0.1n is 1 * 1e-10; 150nm is 150 * 1e-9, which is
    // not the double nearest 1.5e-7; 3e45 is 3 * 1e45; glibc's pow(10, 23)
    // is one ulp above the nearest double.
    try expectNumber("0.1n", 1e-10, .n, null);
    try testing.expect(number.read("0.1n").number.?.value != @as(f64, 0.1) * @as(f64, 1e-9));
    try expectNumber("150nm", 1.5000000000000002e-07, .n, .m);
    try expectNumber("1.8V", 1.8, null, .V);
    try expectNumber("2.2kOhm", 2200, .k, .Ohm);
    try expectNumber("4.7uF", 4.7e-06, .u, .F);
    try expectNumber("12.5MHz", 12500000, .M, .Hz);
    try expectNumber("1.5e3Hz", 1500, null, .Hz);
    try expectNumber("20ps", 2e-11, .p, .s);
    try expectNumber("0.45", 0.45, null, null);
    try expectNumber("1e23", 1.0000000000000001e+23, null, null);
    try expectNumber("3e45", 2.9999999999999995e+45, null, null);
    try expectNumber("1E-3", 1e-3, null, null);
    try expectNumber("0", 0, null, null);
    try expectNumber("0e400", 0, null, null);
}

test "% is a ratio: two more negative powers of ten" {
    // Oracle: language.md "Numbers and units": `%` is ratio, x0.01; Python:
    // 5 * 1e-2 and 25 * 1e-3.
    try expectNumber("5%", 0.05, null, .pct);
    try expectNumber("2.5%", 0.025, null, .pct);
    try expectNumber("100%", 1, null, .pct);
}

test "the three safety rules, and the other refusals" {
    // Oracle: language.md "Numbers and units": a bare `M` is refused; `meg`,
    // `mil`, `x` and upper-case K, U, N, P are refused; so is a prefix
    // before `%`; `1F` reads, with a warning.
    try expectRefused("1M", .bare_mega);
    try expectRefused("10meg", .spice_suffix);
    try expectRefused("10MEG", .spice_suffix);
    try expectRefused("10Meg", .spice_suffix);
    try expectRefused("1mil", .spice_suffix);
    try expectRefused("2x", .spice_suffix);
    try expectRefused("1K", .spice_suffix);
    try expectRefused("1U", .spice_suffix);
    try expectRefused("1N", .spice_suffix);
    try expectRefused("1P", .spice_suffix);
    try expectRefused("1KOhm", .spice_suffix);
    try expectRefused("5k%", .percent_prefix);
    try expectRefused("1q", .unknown_unit);
    try expectRefused("1kq", .unknown_unit);
    try expectRefused("1e", .unknown_unit);
    try expectRefused("1h", .unknown_unit);
    try expectRefused("1hz", .unknown_unit);
    try expectRefused("1ohm", .unknown_unit);
    try expectRefused("1e400", .bad_number);
    const farad = number.read("1F");
    try testing.expectEqual(@as(?Code, .farad_warning), farad.code);
    try testing.expectEqual(@as(f64, 1), farad.number.?.value);
    try testing.expectEqual(@as(?Unit, .F), farad.number.?.unit);
    try testing.expectEqual(@as(?Code, null), number.read("1fF").code);
    try testing.expectEqual(@as(?Code, null), number.read("1pF").code);
}
