//! Number literals of the ESPice language. In: one number token's text.
//! Out: `Number` (its value, prefix and unit) or the code of the rule it
//! breaks. The value is computed as ngspice's INPevaluate computes a
//! number with a scale suffix: every digit accumulates into one f64
//! mantissa, then `mantissa * pow10(exponent)`. That is not the correctly
//! rounded decimal (`0.1n` is 1e-10, where the nearest double to 0.1 times
//! 1e-9 is 1.0000000000000002e-10), and it is what every reference result
//! was measured with.
//! Cites: docs/using/language.md "Numbers and units" (the prefix and unit
//! tables, the three safety rules); ngspice inpeval.c INPevaluate; glibc's
//! pow(10, e) for the scale.
//!
//! Contents:
//! - `pub const Prefix`
//! - `pub const Unit`
//! - `pub const Quantity`
//! - `pub const Number`
//! - `pub const codes`
//! - `pub const Read`
//! - `pub fn read(text: []const u8) Read`
//! - `pub fn quantityOf(u: Unit) Quantity`

const std = @import("std");
const core = @import("core");
const assert = std.debug.assert;
const Code = core.diag.Code;

/// A scale prefix; the value is the power of ten. Case matters: `m` is
/// milli and `M` mega.
pub const Prefix = enum(i8) { a = -18, f = -15, p = -12, n = -9, u = -6, m = -3, k = 3, M = 6, G = 9, T = 12 };

/// A unit, by its spelling (`pct` is `%`). Case matters: `s` is a second
/// and `S` a siemens.
pub const Unit = enum(u8) { V, A, s, Hz, Ohm, S, F, H, m, C, deg, pct };

/// What a unit measures; a slot's type is one of these (or `none`).
pub const Quantity = enum(u8) { none, voltage, current, time, frequency, resistance, conductance, capacitance, inductance, length, temperature, angle, ratio };

/// A number that reads. `value` is the mantissa times ten to the prefix's
/// power (times 0.01 for `%`); the unit does not change it.
pub const Number = struct { value: f64, prefix: ?Prefix, unit: ?Unit };

/// The codes this stage reports, and no other, each the rule a number
/// breaks: `bad_number`, the value is not finite; `bare_mega`, a bare
/// `M` (mega needs a unit); `spice_suffix`, `meg`, `mil` (any case) or a
/// suffix starting `x`, `K`, `U`, `N` or `P`; `unknown_unit`, a suffix
/// that is no prefix, no unit and no prefix and unit; `percent_prefix`,
/// letters before `%`; `farad_warning`, `F` with no prefix is one farad
/// (femto is `f`): a warning, the number still reads.
pub const codes = [_]Code{ .bad_number, .bare_mega, .spice_suffix, .unknown_unit, .percent_prefix, .farad_warning };

/// `read`'s result: the number, and a code when a rule refuses it (then
/// `number` is null) or warns about it (`farad_warning`, `number` set).
pub const Read = struct { number: ?Number, code: ?Code };

comptime {
    assert(@sizeOf(Prefix) == 1);
    assert(@sizeOf(Unit) == 1);
    assert(@sizeOf(Quantity) == 1);
}

/// One row per unit: a unit with no row does not compile.
const quantities = std.EnumArray(Unit, Quantity).init(.{
    .V = .voltage,
    .A = .current,
    .s = .time,
    .Hz = .frequency,
    .Ohm = .resistance,
    .S = .conductance,
    .F = .capacitance,
    .H = .inductance,
    .m = .length,
    .C = .temperature,
    .deg = .angle,
    .pct = .ratio,
});

/// Reads one number token's text (as `lexer.tokenEnd` delimits it).
/// Asserts the text starts with a digit.
pub fn read(text: []const u8) Read {
    assert(text.len > 0);
    assert(std.ascii.isDigit(text[0]));
    // The mantissa: digits, a fraction, and an exponent that digits follow.
    var i: usize = 0;
    while (i < text.len and std.ascii.isDigit(text[i])) i += 1;
    if (i + 1 < text.len and text[i] == '.' and std.ascii.isDigit(text[i + 1])) {
        i += 1;
        while (i < text.len and std.ascii.isDigit(text[i])) i += 1;
    }
    if (i < text.len and (text[i] == 'e' or text[i] == 'E')) {
        var j = i + 1;
        if (j < text.len and (text[j] == '+' or text[j] == '-')) j += 1;
        if (j < text.len and std.ascii.isDigit(text[j])) {
            i = j;
            while (i < text.len and std.ascii.isDigit(text[i])) i += 1;
        }
    }
    const mantissa = text[0..i];
    const pct = text[text.len - 1] == '%';
    const run = text[i .. text.len - @intFromBool(pct)];
    if (pct) {
        if (run.len != 0) return .{ .number = null, .code = .percent_prefix };
        return finish(mantissa, null, .pct, -2);
    }
    if (run.len == 0) return finish(mantissa, null, null, 0);
    if (startsWithIgnoreCase(run, "meg") or startsWithIgnoreCase(run, "mil") or std.mem.indexOfScalar(u8, "xKUNP", run[0]) != null)
        return .{ .number = null, .code = .spice_suffix };
    if (run.len == 1) if (prefixOf(run[0])) |p| {
        if (p == .M) return .{ .number = null, .code = .bare_mega };
        return finish(mantissa, p, null, @backingInt(p));
    };
    if (unitOf(run)) |u| return finish(mantissa, null, u, 0);
    const p = prefixOf(run[0]) orelse return .{ .number = null, .code = .unknown_unit };
    const u = unitOf(run[1..]) orelse return .{ .number = null, .code = .unknown_unit };
    return finish(mantissa, p, u, @backingInt(p));
}

/// The quantity unit `u` measures.
pub fn quantityOf(u: Unit) Quantity {
    const q = quantities.get(u);
    assert(q != .none);
    assert(@backingInt(q) <= @backingInt(Quantity.ratio));
    return q;
}

// ---- private ----

fn finish(mantissa: []const u8, prefix: ?Prefix, unit: ?Unit, scale_exp: i32) Read {
    assert(mantissa.len > 0);
    const v = value(mantissa, scale_exp);
    if (!std.math.isFinite(v)) return .{ .number = null, .code = .bad_number };
    const n: Number = .{ .value = v, .prefix = prefix, .unit = unit };
    return .{ .number = n, .code = if (prefix == null and unit == .F) .farad_warning else null };
}

/// `lit` (digits, an optional fraction, an optional exponent) times ten to
/// `scale_exp`, as ngspice's INPevaluate: the digits accumulate into one
/// f64, the fraction lowers the exponent by one per digit, and one multiply
/// by `pow10` scales it.
fn value(lit: []const u8, scale_exp: i32) f64 {
    assert(lit.len > 0);
    var i: usize = 0;
    var mantis: f64 = 0;
    var e: i32 = scale_exp;
    while (i < lit.len and std.ascii.isDigit(lit[i])) : (i += 1)
        mantis = 10 * mantis + @as(f64, @floatFromInt(lit[i] - '0'));
    if (i < lit.len and lit[i] == '.') {
        i += 1;
        while (i < lit.len and std.ascii.isDigit(lit[i])) : (i += 1) {
            mantis = 10 * mantis + @as(f64, @floatFromInt(lit[i] - '0'));
            e -= 1;
        }
    }
    if (i < lit.len) {
        assert(lit[i] == 'e' or lit[i] == 'E');
        i += 1;
        var esign: i32 = 1;
        if (lit[i] == '+' or lit[i] == '-') {
            if (lit[i] == '-') esign = -1;
            i += 1;
        }
        var x: i32 = 0;
        while (i < lit.len) : (i += 1) x = @min(10 * x + (lit[i] - '0'), 100_000);
        e += esign * x;
    }
    // Zero is zero at any scale (ngspice gives 0 * inf = NaN for `0e400`).
    if (mantis == 0) return 0;
    return mantis * pow10(e);
}

/// 10^e as glibc's pow(10.0, e) returns it: the correctly rounded power for
/// every e but 23 and 210, which glibc rounds up; 0 below 1e-330 and
/// infinity past 1e308.
fn pow10(e: i32) f64 {
    const lo = -330;
    const hi = 308;
    const table = comptime blk: {
        @setEvalBranchQuota(10_000_000);
        var t: [hi - lo + 1]f64 = undefined;
        for (&t, 0..) |*p, k| p.* = std.fmt.parseFloat(f64, std.fmt.comptimePrint("1e{d}", .{@as(i32, k) + lo})) catch unreachable;
        t[23 - lo] = 1.0000000000000001e23;
        t[210 - lo] = 1.0000000000000001e210;
        break :blk t;
    };
    assert(table.len == hi - lo + 1);
    if (e < lo) return 0;
    if (e > hi) return std.math.inf(f64);
    return table[@intCast(e - lo)];
}

fn prefixOf(c: u8) ?Prefix {
    return std.meta.stringToEnum(Prefix, &.{c});
}

/// The unit `s` spells, `%` excluded (it is never in a suffix run).
fn unitOf(s: []const u8) ?Unit {
    const u = std.meta.stringToEnum(Unit, s) orelse return null;
    return if (u == .pct) null else u;
}

fn startsWithIgnoreCase(s: []const u8, prefix: []const u8) bool {
    return s.len >= prefix.len and std.ascii.eqlIgnoreCase(s[0..prefix.len], prefix);
}
