//! One `.meas` card evaluated: a card and the `Wave` it reads in, its
//! listing line (ngspice's `name = value` text) and its value out, plus the
//! batch forms over every card of a deck that only want the values.
//! Cites: ngspice 45 com_measure2.c (measure functions and their printed
//! lines), measure.c (PARAM cards read every other card); HSPICE [CR
//! .MEASURE] for DERIV, ERR*, EM_AVG, JITTER, the FFT figures, `_CONT`
//! and `.stim`; [SA Ch.15] for the FFT figures.
//!
//! Contents:
//! - `pub const Error = Writer.Error || error{ NoSuchVector, OutOfInterval }`
//! - `pub fn evaluate(out: ?*Writer, m: core.Measure, w: Wave) Error!f64`
//! - `pub fn evaluateAll(measures: []const core.Measure, analysis: Kind, result: core.Result, out: []f64) void`
//! - `pub fn evaluateOutcomes(measures: []const core.Measure, analysis: Kind, result: core.Result, out: []f64, missing: ?[]bool) void`
//! - `pub fn sample(c: Clause, result: core.Result, at: []const f64, out: []f64) error{NoSuchVector}!void`
//! - `pub fn targets(m: core.Measure, analysis: Kind, result: core.Result) bool`
//! - `pub fn cardWave(result: core.Result, analysis: Kind, values: []const f64, i: usize, done: *Wave.Done) Wave`
//! - `pub fn resolve(c: Clause, values: []const f64) error{OutOfInterval}!Clause`
//! - `pub fn lastEvent(c: Clause) bool`
//! - `pub fn paramValue(ops: []const core.MeasureOp, values: []const f64, soa: f64) f64`
//! - `Results.leaf`, public for `column.fold`

const std = @import("std");
const assert = std.debug.assert;
const Writer = std.Io.Writer;
const core = @import("core");
const scan = @import("passes.zig");
const columns = @import("column.zig");
const checks = @import("checks.zig");
const Wave = @import("Wave.zig");
const sci = @import("sci.zig").sci;
const Extra = @import("json.zig").Extra;
const Clause = core.MeasureClause;
const Kind = core.query.Kind;

/// Why a card has no value. `NoSuchVector`: a clause names a vector the
/// result lacks. `OutOfInterval`: its event never happens, or a value it
/// reads is NaN. A `WriteFailed` leaves part of the card's line written.
pub const Error = Writer.Error || error{ NoSuchVector, OutOfInterval };

const nan = std.math.nan(f64);

/// `paramValue`'s leaves: earlier cards' results by index, and the
/// result's SOA excursions for `soa_count()`.
const Results = struct {
    values: []const f64,
    soa: f64,

    pub fn leaf(s: Results, op: core.MeasureOp, _: usize) f64 {
        return switch (op) {
            .num => |x| x,
            .measure => |k| if (k < s.values.len) s.values[k] else nan,
            .soa_count => s.soa,
            .vector => nan,
            .neg, .not, .add, .sub, .mul, .div, .pow, .lt, .gt, .le, .ge, .eq, .ne, .@"and", .@"or", .ternary => unreachable,
        };
    }
};

/// v(a) = t and v(b) = 4 - t on t = 0..4, sampled every 1 (test fixture).
const ramp: core.Result = .{ .plotname = "t", .varnames = &.{ "time", "v(a)", "v(b)" }, .is_complex = false, .npoints = 5, .data = &.{ 0, 0, 4, 1, 1, 3, 2, 2, 2, 3, 3, 1, 4, 4, 0 } };

/// Returns card `m`'s value, the one a PARAM card reads, and writes its
/// listing line to `out` when there is one; without one nothing is
/// formatted. A failed card writes nothing but a check's violation lines.
pub fn evaluate(out: ?*Writer, m: core.Measure, w: Wave) Error!f64 {
    if (m.cont) return evaluateCont(out, m, w);
    const a = try resolve(m.first, w.values);
    var b = try resolve(m.second, w.values);
    switch (m.func) {
        .trig_targ => {
            const trig = try defined(if (a.at == core.measure_no_at) try w.when(a) else a.at);
            if (b.td_trig) b.td = trig;
            const targ = try defined(if (b.at == core.measure_no_at) try w.when(b) else b.at);
            return line(out, w, m.name, targ - trig, .{}, "  {f} targ=  {f} trig=  {f}", .{ sci(targ - trig, 6), sci(targ, 6), sci(trig, 6) });
        },
        .find, .deriv => {
            // A bare FIND: the value of a one-row plot.
            const v = if (a.at == core.measure_no_at and b.vec.len == 0) blk: {
                if (w.len() != 1) return error.OutOfInterval;
                break :blk try defined((try w.waveform(a.vec, a.ops, a.vectype)).get(0));
            } else blk: {
                const at = if (a.at == core.measure_no_at) try defined(try w.when(b)) else a.at;
                break :blk try defined(if (m.func == .find) try w.valueAt(a, at) else try w.slopeAt(a, at));
            };
            return line(out, w, m.name, v, .{}, "  {f}", .{sci(v, 6)});
        },
        .when => {
            const v = try defined(try w.when(a));
            return line(out, w, m.name, v, .{}, "   {f}", .{sci(v, 5)});
        },
        .rms, .integ => {
            const r = try w.rmsInteg(a, m.func == .rms);
            const v = try defined(r.value);
            return line(out, w, m.name, v, .{ .from = r.from, .to = r.to }, "   {f} from=  {f} to=  {f}", .{ sci(v, 5), sci(r.from, 5), sci(r.to, 5) });
        },
        .jitter => {
            const j = try w.jitter(a);
            // Fewer than three events recover no period.
            if (j.edges < 3) return error.OutOfInterval;
            return line(out, w, m.name, j.rms, .{}, "  {f} pp=  {f} period=  {f} edges=  {d}", .{ sci(j.rms, 6), sci(j.pp, 6), sci(j.period, 6), j.edges });
        },
        .em_avg => {
            const r = try w.emAvg(a);
            const v = try defined(r.value);
            return line(out, w, m.name, v, .{ .from = r.from, .to = r.to }, "  {f} from=  {f} to=  {f}", .{ sci(v, 6), sci(r.from, 6), sci(r.to, 6) });
        },
        .avg => {
            const r = try w.extremum(a, .avg);
            const v = try defined(r.value);
            const from = if (a.at == core.measure_no_at) a.from else a.at;
            return line(out, w, m.name, v, .{ .from = from, .to = r.at }, "  {f} from=  {f} to=  {f}", .{ sci(v, 6), sci(from, 6), sci(r.at, 6) });
        },
        .min, .max => {
            const r = try w.extremum(a, if (m.func == .min) .min else .max);
            const v = try defined(r.value);
            return line(out, w, m.name, v, .{ .at = r.at }, "  {f} at=  {f}", .{ sci(v, 6), sci(r.at, 6) });
        },
        .min_at, .max_at => {
            const r = try w.extremum(a, if (m.func == .min_at) .min else .max);
            const at = try defined(r.at);
            return line(out, w, m.name, at, .{}, "  {f} with=  {f}", .{ sci(at, 6), sci(r.value, 6) });
        },
        .pp => {
            const lo = try defined((try w.extremum(a, .min)).value);
            const hi = try defined((try w.extremum(a, .max)).value);
            return line(out, w, m.name, hi - lo, .{ .from = a.from, .to = a.to }, "  {f} from=  {f} to=  {f}", .{ sci(hi - lo, 6), sci(a.from, 6), sci(a.to, 6) });
        },
        .param => {
            const v = try defined(paramValue(m.expr, w.values, w.result.soa_count));
            return line(out, w, m.name, v, .{}, "  {f}", .{sci(v, 5)});
        },
        .err, .err1, .err2, .err3 => {
            const v = try defined(try w.relError(a, m.func));
            return line(out, w, m.name, v, .{}, "  {f}", .{sci(v, 6)});
        },
        .thd, .snr, .sndr, .enob, .sfdr => {
            const v = try defined(try w.fftFigure(a, m.func));
            return line(out, w, m.name, v, .{}, "  {f}", .{sci(v, 6)});
        },
        .check_slew, .check_forbid, .check_require, .check_level, .dout => {
            const n = try checks.violations(w, out, m.name, a, b, m.func, m.check);
            return line(out, w, m.name, @floatFromInt(n), .{}, "  {d}", .{n});
        },
    }
}

/// Writes every card in `measures` that targets `analysis`, evaluated over
/// `result`, into `out` (parallel to `measures`): each card once, in deck
/// order, reading the cards before it, as `print` does. A card that does
/// not target the result, or whose event never happens, reads NaN. Asserts
/// that `out.len == measures.len`.
pub fn evaluateAll(measures: []const core.Measure, analysis: Kind, result: core.Result, out: []f64) void {
    evaluateOutcomes(measures, analysis, result, out, null);
}

/// `evaluateAll`, also setting `missing[i]` (when given, parallel to
/// `measures`) for a card that names a vector `result` lacks, ngspice's
/// "no such vector", and clearing it for every other card. Asserts both
/// lengths.
pub fn evaluateOutcomes(measures: []const core.Measure, analysis: Kind, result: core.Result, out: []f64, missing: ?[]bool) void {
    assert(out.len == measures.len);
    if (missing) |ms| assert(ms.len == measures.len);
    @memset(out, nan);
    if (missing) |ms| @memset(ms, false);
    var done: Wave.Done = undefined;
    for (measures, out, 0..) |m, *v, i| {
        if (!targets(m, analysis, result)) continue;
        v.* = evaluate(null, m, cardWave(result, analysis, out, i, &done)) catch |e| blk: {
            if (e == error.NoSuchVector) if (missing) |ms| {
                ms[i] = true;
            };
            break :blk nan;
        };
    }
}

/// Writes clause `c`'s waveform over transient `result` at each time in
/// `at` into `out`, interpolated linearly and held flat past either end. A
/// result with no samples (none computed, or streamed to a file) reads NaN
/// everywhere. O(len(at) · log samples). Asserts that `at.len == out.len`.
pub fn sample(c: Clause, result: core.Result, at: []const f64, out: []f64) error{NoSuchVector}!void {
    assert(at.len == out.len);
    const w: Wave = .{ .result = result, .analysis = .tran };
    const x = w.scale();
    const y = try w.waveform(c.vec, c.ops, c.vectype);
    const n = w.len();
    if (n == 0) return @memset(out, nan);
    for (at, out) |t, *v| {
        // The first sample at or after t.
        var lo: usize = 0;
        var hi: usize = n;
        while (lo < hi) {
            const mid = (lo + hi) / 2;
            if (x.get(mid) < t) lo = mid + 1 else hi = mid;
        }
        assert(lo <= n);
        // ngspice measure_interpolate, 'y' mode, between the samples around t.
        v.* = if (lo == 0) y.get(0) else if (lo == n) y.get(n - 1) else scan.line(x.get(lo - 1), y.get(lo - 1), x.get(lo), y.get(lo), t);
    }
}

/// Whether card `m` reads `result`. Each `.fft` card has its own plot, and
/// `.lstb` and `.ptdnoise` publish two kinds under one analysis, so those
/// cards read the plot holding their vector.
pub fn targets(m: core.Measure, analysis: Kind, result: core.Result) bool {
    if (m.analysis != analysis) return false;
    if ((analysis != .fft and analysis != .lstb and analysis != .pnoise) or m.func == .param) return true;
    return columns.columnIndex(result.varnames, m.first.vec) != null;
}

/// Returns the wave card `i` reads over `result`: its columns, or what its
/// run found (`core.Result.measured`) through `done`, which must outlive
/// the wave.
pub fn cardWave(result: core.Result, analysis: Kind, values: []const f64, i: usize, done: *Wave.Done) Wave {
    var w: Wave = .{ .result = result, .analysis = analysis, .values = values };
    if (i < result.measured.len and result.measured[i].scans > 0) {
        const m = &result.measured[i];
        assert(m.scans <= m.found.len);
        done.* = .{ .found = m.found[0..m.scans] };
        w.done = done;
    }
    return w;
}

/// Returns `c` with its refs to earlier results applied; `OutOfInterval`
/// when one has no value.
pub fn resolve(c: Clause, values: []const f64) error{OutOfInterval}!Clause {
    var r = c;
    for (c.refs) |ref| {
        const v = try defined(paramValue(ref.expr, values, nan));
        switch (ref.field) {
            .val => r.val = v,
            .td => r.td = v,
            .from => r.from = v,
            .to => r.to = v,
            .at => r.at = v,
        }
    }
    return r;
}

/// Whether `c` counts its LAST rise, fall or crossing.
pub fn lastEvent(c: Clause) bool {
    return c.rise == core.measure_last or c.fall == core.measure_last or c.cross == core.measure_last;
}

/// Returns a PARAM expression folded over the results in `values`,
/// `soa_count()` reading `soa`; NaN when a result it reads is missing or
/// it reads a vector.
pub fn paramValue(ops: []const core.MeasureOp, values: []const f64, soa: f64) f64 {
    return columns.fold(ops, Results{ .values = values, .soa = soa });
}

// ---- private ----

/// One card's listing line: `name`, padded, `=`, then `fmt` over `args`,
/// written to `out` when there is one and recorded as a JSON result when
/// `w.json` is set. Returns `value`.
fn line(out: ?*Writer, w: Wave, name: []const u8, value: f64, extra: Extra, comptime fmt: []const u8, args: anytype) Error!f64 {
    if (out) |o| try o.print("{s:<20}=" ++ fmt ++ "\n", .{name} ++ args);
    try w.record(name, value, extra);
    return value;
}

fn defined(x: f64) error{OutOfInterval}!f64 {
    return if (std.math.isNan(x)) error.OutOfInterval else x;
}

/// A `_CONT` card: the event it names and every later one, printed as
/// `name[k]`. Returns the first; `OutOfInterval` when there is none.
fn evaluateCont(out: ?*Writer, card: core.Measure, w: Wave) Error!f64 {
    assert(card.cont);
    var m = card;
    m.first = try resolve(card.first, w.values);
    m.second = try resolve(card.second, w.values);
    var first: f64 = nan;
    var buf: [96]u8 = undefined;
    var k: i32 = 0;
    // Ends when the events run out: `nth` is null past an AT clause, and
    // event k + 1 needs k + 1 crossings, so once k passes the sample count
    // `when` finds none and `evaluate` fails OutOfInterval.
    while (true) : (k += 1) {
        assert(@as(usize, @intCast(k)) <= w.len() + 1);
        var one = m;
        one.cont = false;
        one.name = std.fmt.bufPrint(&buf, "{s}[{d}]", .{ m.name, k + 1 }) catch m.name;
        switch (m.func) {
            .trig_targ => {
                one.first = nth(m.first, k) orelse break;
                one.second = nth(m.second, k) orelse break;
            },
            // FIND or DERIV at a fixed AT= has the one event (#68).
            .find, .deriv => if (m.first.at != core.measure_no_at) {
                one.first = nth(m.first, k) orelse break;
            } else {
                one.second = nth(m.second, k) orelse break;
            },
            .when => one.first = nth(m.first, k) orelse break,
            // A function without event vectors runs once.
            .avg, .min, .max, .min_at, .max_at, .pp, .rms, .integ, .param, .err, .err1, .err2, .err3, .thd, .snr, .sndr, .enob, .sfdr, .em_avg, .jitter, .check_slew, .check_forbid, .check_require, .check_level, .dout => return evaluate(out, one, w),
        }
        const v = evaluate(out, one, w) catch |e| switch (e) {
            error.OutOfInterval => break,
            else => return e, // else: every other failure is the caller's
        };
        if (k == 0) first = v;
        if (lastEvent(m.first) or lastEvent(m.second)) break;
    }
    return defined(first);
}

/// `c` counting `k` events past the one it names (CROSS=1 when it names
/// none); null for an `AT=` clause past its one value.
fn nth(c: Clause, k: i32) ?Clause {
    assert(k >= 0);
    if (c.at != core.measure_no_at) return if (k == 0) c else null;
    var r = c;
    if (c.rise > 0) r.rise = c.rise + k else if (c.fall > 0) r.fall = c.fall + k else if (c.cross > 0) r.cross = c.cross + k else if (!lastEvent(c)) r.cross = 1 + k;
    return r;
}

test "AT= naming an earlier result reads that result, _CONT too" {
    const t50: []const core.MeasureOp = &.{.{ .measure = 0 }};
    const at_t50: []const core.MeasureRef = &.{.{ .field = .at, .expr = t50 }};
    const cards = [_]core.Measure{
        .{ .analysis = .tran, .name = "t", .func = .when, .first = .{ .vec = "v(a)", .val = 2.5 } },
        .{ .analysis = .tran, .name = "v", .func = .find, .first = .{ .vec = "v(b)", .refs = at_t50 } },
        .{ .analysis = .tran, .name = "c", .func = .find, .cont = true, .first = .{ .vec = "v(b)", .refs = at_t50 } },
    };
    var values: [cards.len]f64 = undefined;
    evaluateAll(&cards, .tran, ramp, &values);
    try std.testing.expectEqualSlices(f64, &.{ 2.5, 1.5, 1.5 }, &values);
}

test sample {
    var out: [5]f64 = undefined;
    try sample(.{ .vec = "v(a)" }, ramp, &.{ -1, 0, 2.5, 3, 9 }, &out);
    try std.testing.expectEqualSlices(f64, &.{ 0, 0, 2.5, 3, 4 }, &out);
    try std.testing.expectError(error.NoSuchVector, sample(.{ .vec = "v(z)" }, ramp, &.{0}, out[0..1]));
}

test "FFT figures of merit over a synthetic spectrum" {
    // DC 5 (ignored), fundamental 1 at bin 2, harmonics 0.1 at bins 4 and
    // 6, noise 0.01 in every odd bin.
    const spectrum: core.Result = .{ .plotname = "fft", .varnames = &.{ "frequency", "v(o)" }, .is_complex = false, .npoints = 8, .data = &.{ 0, 5, 1, 0.01, 2, 1, 3, 0.01, 4, 0.1, 5, 0.01, 6, 0.1, 7, 0.01 } };
    const clause: Clause = .{ .vec = "v(o)", .to = 100 };
    const cards = [_]core.Measure{
        .{ .analysis = .fft, .name = "thd", .func = .thd, .first = clause },
        .{ .analysis = .fft, .name = "snr", .func = .snr, .first = clause },
        .{ .analysis = .fft, .name = "sfdr", .func = .sfdr, .first = clause },
    };
    var values: [cards.len]f64 = undefined;
    evaluateAll(&cards, .fft, spectrum, &values);
    try std.testing.expectApproxEqRel(@sqrt(0.02), values[0], 1e-12);
    try std.testing.expectApproxEqRel(10 * std.math.log10(2500.0), values[1], 1e-12);
    try std.testing.expectApproxEqRel(20, values[2], 1e-12);
}

test "par() waveforms resolve their vectors, past the cached eight too" {
    const v: core.MeasureOp = .{ .vector = "v(a)" };
    const nine = [_]core.MeasureOp{ v, v, .add, v, .add, v, .add, v, .add, v, .add, v, .add, v, .add, v, .add };
    const cards = [_]core.Measure{
        .{ .analysis = .tran, .name = "sum", .func = .max, .first = .{ .ops = &.{ .{ .vector = "a" }, .{ .vector = "v(b)" }, .add } } },
        .{ .analysis = .tran, .name = "nine", .func = .max, .first = .{ .ops = &nine } },
        .{ .analysis = .tran, .name = "missing", .func = .max, .first = .{ .ops = &.{.{ .vector = "v(z)" }} } },
    };
    var values: [cards.len]f64 = undefined;
    evaluateAll(&cards, .tran, ramp, &values);
    try std.testing.expectEqual(4, values[0]);
    try std.testing.expectEqual(36, values[1]);
    try std.testing.expect(std.math.isNan(values[2]));
}

test "malformed PARAM postfix reads NaN" {
    try std.testing.expect(std.math.isNan(paramValue(&.{.add}, &.{}, nan)));
    try std.testing.expect(std.math.isNan(paramValue(&.{.neg}, &.{}, nan)));
    try std.testing.expect(std.math.isNan(paramValue(&.{ .{ .num = 1 }, .{ .num = 2 } }, &.{}, nan)));
    try std.testing.expect(std.math.isNan(paramValue(&.{.{ .measure = 7 }}, &.{1}, nan)));
    const deep: [33]core.MeasureOp = @splat(.{ .num = 1 });
    try std.testing.expect(std.math.isNan(paramValue(&deep, &.{}, nan)));
    try std.testing.expectEqual(-6, paramValue(&.{ .{ .num = 2 }, .{ .measure = 0 }, .pow, .neg, .{ .num = 2 }, .sub }, &.{2}, nan));
}

test "PARAM comparisons, logic and ?: give 1 or 0 as numparam does; a failed result fails the card" {
    // Oracle: numparam's operators worked by hand (xpressn.c); a NaN
    // result is a card ngspice never defined, so a PARAM card reading it
    // fails (measure.c:459-466), even in ?:'s unpicked branch.
    const m: core.MeasureOp = .{ .measure = 0 };
    const pick: []const core.MeasureOp = &.{ m, .{ .num = 1 }, .lt, .{ .num = 10 }, .{ .num = 20 }, .ternary };
    try std.testing.expectEqual(10, paramValue(pick, &.{0.5}, nan));
    try std.testing.expectEqual(20, paramValue(pick, &.{1.5}, nan));
    try std.testing.expect(std.math.isNan(paramValue(pick, &.{nan}, nan)));
    try std.testing.expect(std.math.isNan(paramValue(&.{ .{ .num = 1 }, .{ .num = 3 }, m, .ternary }, &.{nan}, nan)));
    // m > 0 && !(m >= 1): 1 inside (0, 1), 0 at 1 and at 0.
    const inside: []const core.MeasureOp = &.{ m, .{ .num = 0 }, .gt, m, .{ .num = 1 }, .ge, .not, .@"and" };
    for ([_]f64{ 0.5, 1, 0 }, [_]f64{ 1, 0, 0 }) |x, want| try std.testing.expectEqual(want, paramValue(inside, &.{x}, nan));
    // m <= 2 || m == 5 || m != m: 1 at 2 and 5, 0 at 3.
    const either: []const core.MeasureOp = &.{ m, .{ .num = 2 }, .le, m, .{ .num = 5 }, .eq, .@"or", m, m, .ne, .@"or" };
    for ([_]f64{ 2, 5, 3 }, [_]f64{ 1, 1, 0 }) |x, want| try std.testing.expectEqual(want, paramValue(either, &.{x}, nan));
    try std.testing.expect(std.math.isNan(paramValue(inside, &.{nan}, nan)));
    // Before NaN failed every operator, pow(NaN, 0) read 1.
    try std.testing.expect(std.math.isNan(paramValue(&.{ m, .{ .num = 0 }, .pow }, &.{nan}, nan)));
}

test "a par() waveform reads time as the scale, and compares sample by sample" {
    // Oracle: on `ramp`, time * v(b) = t (4 - t) peaks at 4 (t = 2), and
    // v(a) > 2 holds only at t = 3 and 4: 1 there, 0 elsewhere.
    const cards = [_]core.Measure{
        .{ .analysis = .tran, .name = "area", .func = .max, .first = .{ .ops = &.{ .{ .vector = "time" }, .{ .vector = "v(b)" }, .mul } } },
        .{ .analysis = .tran, .name = "high", .func = .max, .first = .{ .ops = &.{ .{ .vector = "v(a)" }, .{ .num = 2 }, .gt } } },
        .{ .analysis = .tran, .name = "low", .func = .min, .first = .{ .ops = &.{ .{ .vector = "v(a)" }, .{ .num = 2 }, .gt } } },
    };
    var values: [cards.len]f64 = undefined;
    evaluateAll(&cards, .tran, ramp, &values);
    try std.testing.expectEqualSlices(f64, &.{ 4, 1, 0 }, &values);
}

test "a card's value is the same with and without a writer, and without one nothing is written" {
    // Oracle: metamorphic. Writing the listing line must not change the
    // value a PARAM card reads; every function is measured both ways over
    // the ramp, and where one fails both fail alike.
    const funcs = comptime std.enums.values(core.MeasureFunc);
    for (funcs) |f| {
        const m: core.Measure = .{ .analysis = .tran, .name = "m", .func = f, .first = .{ .vec = "v(a)", .vec2 = "v(b)", .val = 2.5, .at = 2.5, .to = 3 }, .second = .{ .vec = "v(b)", .val = 1.5 }, .expr = &.{.{ .num = 7 }} };
        const w: Wave = .{ .result = ramp, .analysis = .tran };
        var buf: [256]u8 = undefined;
        var out: Writer = .fixed(&buf);
        const written = evaluate(&out, m, w);
        const silent = evaluate(null, m, w);
        if (written) |v| {
            try std.testing.expectEqual(@as(u64, @bitCast(v)), @as(u64, @bitCast(try silent)));
            try std.testing.expect(out.buffered().len != 0);
        } else |e| try std.testing.expectError(e, silent);
    }
}
