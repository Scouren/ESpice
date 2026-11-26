//! Tests of the parameter listing of `.acmatch` and `.sens ... ac`, on one
//! circuit that holds a device they cannot differentiate: a 1 V AC source
//! through Rs into a lossless line, loaded by RL in parallel with CL.
//! Oracles: central differences of the `.ac` response in each parameter
//! (`Rig.difference`: forward solves only, no adjoint and no plane
//! derivative), and the rule that a parameter whose AC derivative is not
//! modelled is left out of a default listing and refuses a query that
//! names it.
//! In: nothing. Out: tests.
//! Cites deck d1_tline_sens.sp (2026-11-15), whose `.sens v(b) ac`
//! published v(t1:td) = 0 where the `.ac` central difference in TD is
//! -2.462109107e8 - 3.388802461e8j at 100 MHz.
//!
//! Contents:
//! - `Rig` (private): the circuit, built in place
//! - the tests

const std = @import("std");
const t = std.testing;
const core = @import("core");
const Complex = core.numerics.Complex;
const Builder = @import("builder").Builder;
const Library = @import("device").Library;
const Prepared = @import("device").Circuit;
const models = @import("models");
const root = @import("../types.zig");
const at = @import("../dc/xf.zig").at;
const acmatch = @import("acmatch.zig");
const sens_ac = @import("sens_ac.zig");

/// The three frequencies of every test: 100, 200 and 300 MHz.
const omegas = [_]f64{ 2 * std.math.pi * 1e8, 2 * std.math.pi * 2e8, 2 * std.math.pi * 3e8 };
/// The same grid as a query's sweep (`.ac lin 3 100meg 300meg`).
const sweep: core.numerics.FreqSweep = .{ .f_start = 1e8, .f_stop = 3e8, .points = 3, .kind = .lin };

/// One device parameter: its ref and its ordinal in `collectParams` order.
const Param = struct { ref: root.ParamRef, ord: u32 };

/// The circuit of every test, built in place because `ckt` borrows
/// `prepared`, which borrows `library`:
///   vin in 0 ac 1 / rs in a 50 / t1 a 0 b 0 z0=50 td=1n / rl b 0 100 / cl b 0 1p
/// in the DC analysis state the executor publishes for `.acmatch` and
/// `.sens`, with every device named as that deck names it.
const Rig = struct {
    library: Library,
    prepared: Prepared,
    ckt: root.Circuit,
    /// x_op (n zeros), then the 2n-long AC drive.
    x: []f64,
    arena: std.heap.ArenaAllocator,
    names: root.CardNames,
    /// Row of node b, the output.
    out: u32,
    /// Branch row of the source.
    branch: u32,

    fn init(self: *Rig) !void {
        self.library = try Library.init(t.allocator);
        errdefer self.library.deinit();
        var builder = try Builder.init(t.allocator, &self.library);
        const in = try builder.addNode();
        const a = try builder.addNode();
        const b = try builder.addNode();
        const branch = builder.n;
        try builder.addDevice(models.vsource, "", &.{ .dc = 0 }, &.{}, .{ in, root.GROUND });
        try builder.addDevice(models.resistor, "", &.{ .r = 50 }, &.{}, .{ in, a });
        try builder.addDevice(models.tline, "", &.{ .z0 = 50, .td = 1e-9 }, &.{}, .{ a, root.GROUND, b, root.GROUND });
        try builder.addDevice(models.resistor, "", &.{ .r = 100 }, &.{}, .{ b, root.GROUND });
        try builder.addDevice(models.capacitor, "", &.{ .c = 1e-12 }, &.{}, .{ b, root.GROUND });
        var permutation: ?[]const u32 = null;
        self.prepared = try builder.compilePerm(&permutation);
        errdefer self.prepared.deinit();
        defer if (permutation) |map| t.allocator.free(map);
        self.ckt = try root.Circuit.instantiate(&self.prepared, t.allocator);
        errdefer self.ckt.deinit();
        self.ckt.setSimState(.{ .kind = .dc });
        const n: usize = self.ckt.n;
        self.x = try t.allocator.alloc(f64, 3 * n);
        errdefer t.allocator.free(self.x);
        @memset(self.x, 0);
        self.out = if (permutation) |map| map[b] else b;
        self.branch = if (permutation) |map| map[branch] else branch;
        // A 1 V AC source drives its branch row (`RunCtx.ac_drive`).
        self.x[n + self.branch] = 1;
        self.arena = std.heap.ArenaAllocator.init(t.allocator);
        errdefer self.arena.deinit();
        const cards = [_]core.query.CardRef{
            .{ .type = self.typeOf("vsource"), .index = 0, .name = "vin" },
            .{ .type = self.typeOf("resistor"), .index = 0, .name = "rs" },
            .{ .type = self.typeOf("resistor"), .index = 1, .name = "rl" },
            .{ .type = self.typeOf("tline"), .index = 0, .name = "t1" },
            .{ .type = self.typeOf("capacitor"), .index = 0, .name = "cl" },
        };
        self.names = try root.CardNames.init(self.arena.allocator(), &cards);
    }

    fn deinit(self: *Rig) void {
        self.arena.deinit();
        t.allocator.free(self.x);
        self.ckt.deinit();
        self.prepared.deinit();
        self.library.deinit();
    }

    /// A run context over the rig; results go to the rig's arena.
    fn ctx(self: *Rig) root.RunCtx {
        const n: usize = self.ckt.n;
        return .{ .circuit = &self.ckt, .x_op = self.x[0..n], .probes = &.{}, .source_node = root.GROUND, .source_branch = root.GROUND, .ac_drive = self.x[n..], .allocator = self.arena.allocator(), .scratch_allocator = t.allocator };
    }

    /// The device type whose batch is named `type_name`.
    fn typeOf(self: *const Rig, type_name: []const u8) core.DeviceType {
        for (self.ckt.batches, self.ckt.batch_types) |b, ty| {
            if (std.mem.eql(u8, b.type_name, type_name)) return ty;
        }
        unreachable; // The rig adds one device of every type it asks for.
    }

    /// Parameter `name` of instance `index` of the `type_name` devices.
    fn param(self: *Rig, type_name: []const u8, index: u32, name: []const u8) !Param {
        const ty = self.typeOf(type_name);
        for (try self.ckt.collectParams(), 0..) |ref, ord| {
            if (ref.type == ty and ref.index == index and std.mem.eql(u8, ref.param_name, name)) return .{ .ref = ref, .ord = @intCast(ord) };
        }
        return error.TestParamMissing;
    }

    /// v(b) at every one of `omegas`: the `.ac` forward solve.
    fn response(self: *Rig, v: *[omegas.len]Complex) !void {
        const c = self.ctx();
        const sol = try acmatch.solveSweep(&c, self.out, root.GROUND, &omegas);
        defer t.allocator.free(sol.all);
        for (v, 0..) |*y, k| y.* = at(sol.x(k), self.ckt.n, self.out);
    }

    /// dv(b)/dp by a central difference of `response` in `p`, at a relative
    /// step of 1e-4, which leaves a truncation error near 1e-8 relative.
    fn difference(self: *Rig, p: root.ParamRef, dy: *[omegas.len]Complex) !void {
        const p0 = p.get();
        const h = 1e-4 * @abs(p0);
        var hi: [omegas.len]Complex = undefined;
        var lo: [omegas.len]Complex = undefined;
        defer {
            p.set(p0);
            // Restores the value the circuit was built at, so it cannot re-wire it.
            self.ckt.recomputeType(p.type) catch unreachable;
        }
        p.set(p0 + h);
        try self.ckt.recomputeType(p.type);
        try self.response(&hi);
        p.set(p0 - h);
        try self.ckt.recomputeType(p.type);
        try self.response(&lo);
        for (dy, hi, lo) |*d, a, b| d.* = a.sub(b).scale(1 / (2 * h));
    }
};

// ---- private ----

/// Whether `res` has a column named `name`.
fn hasColumn(res: root.Result, name: []const u8) bool {
    for (res.varnames) |v| {
        if (std.mem.eql(u8, v, name)) return true;
    }
    return false;
}

/// Expects complex column `name` of `res` to be `scale * want` at every
/// point, to 1e-5 of the column's largest value: the analysis' own
/// forward-difference step is 1e-6 relative.
fn expectColumn(res: root.Result, name: []const u8, want: *const [omegas.len]Complex, scale: f64) !void {
    const c = for (res.varnames, 0..) |v, i| {
        if (std.mem.eql(u8, v, name)) break i;
    } else return error.TestColumnMissing;
    const row_len = 2 * res.varnames.len;
    try t.expectEqual(omegas.len * row_len, res.data.len);
    var top: f64 = 0;
    for (want) |w| top = @max(top, @abs(scale) * w.mag());
    for (want, 0..) |w, k| {
        try t.expectApproxEqAbs(scale * w.re, res.data[k * row_len + 2 * c], 1e-5 * top);
        try t.expectApproxEqAbs(scale * w.im, res.data[k * row_len + 2 * c + 1], 1e-5 * top);
    }
}

test ".sens ac lists what it can differentiate and leaves the line's own parameters out" {
    // Oracle: the `.ac` central difference for each device parameter; for
    // the source, linearity: v(b) is its magnitude times the unit response,
    // and one degree of phase turns it by j pi / 180.
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    const c = rig.ctx();
    const sources = [_]core.query.Sens.AcSource{.{ .name = "vin", .pos = root.GROUND, .neg = rig.branch, .re = 1, .im = 0, .unit = .{ 1, 0 } }};
    const res = try sens_ac.run(&c, .{ .output_node = rig.out, .card_names = rig.names, .ac = sweep, .ac_sources = &sources });
    try t.expectEqual(@as(usize, omegas.len), res.npoints);
    // No column of the line: before, v(t1:td) was published as 0.
    for (res.varnames) |name| try t.expect(!std.mem.startsWith(u8, name, "v(t1"));
    var want: [omegas.len]Complex = undefined;
    try rig.difference((try rig.param("resistor", 0, "r")).ref, &want);
    try expectColumn(res, "v(rs)", &want, 1);
    try rig.difference((try rig.param("resistor", 1, "r")).ref, &want);
    try expectColumn(res, "v(rl)", &want, 1);
    try rig.difference((try rig.param("capacitor", 0, "c")).ref, &want);
    try expectColumn(res, "v(cl)", &want, 1);
    try rig.response(&want);
    try expectColumn(res, "v(vin_acmag)", &want, 1);
    for (&want) |*v| v.* = v.mul(.{ .re = 0, .im = std.math.pi / 180.0 });
    try expectColumn(res, "v(vin_acphase)", &want, 1);
}

test ".acmatch without a variation block leaves the line's own parameters out" {
    // Oracle: the `.ac` central difference; without a variation block each
    // column is dy/dp of one parameter, labelled <type>#<index>.<param>.
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    const c = rig.ctx();
    const res = try acmatch.run(&c, .{ .sweep = sweep, .output_node = rig.out, .card_names = rig.names });
    for (res.varnames) |name| try t.expect(!std.mem.startsWith(u8, name, "tline#"));
    var want: [omegas.len]Complex = undefined;
    try rig.difference((try rig.param("resistor", 0, "r")).ref, &want);
    try expectColumn(res, "resistor#0.r", &want, 1);
    try rig.difference((try rig.param("resistor", 1, "r")).ref, &want);
    try expectColumn(res, "resistor#1.r", &want, 1);
    try rig.difference((try rig.param("capacitor", 0, "c")).ref, &want);
    try expectColumn(res, "capacitor#0.c", &want, 1);
}

test ".acmatch refuses a variation block that names the line's delay" {
    // Oracle for the control: a group's column is dy/dsigma, the `.ac`
    // central difference in RL times the group's one-sigma step. For the
    // trigger: the rule, unsupported fails. Before, the query published 0
    // for the delay's group.
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    const c = rig.ctx();
    const rl = try rig.param("resistor", 1, "r");
    const td = try rig.param("tline", 0, "td");
    const sigma = 0.5;
    const served = try acmatch.run(&c, .{ .sweep = sweep, .output_node = rig.out, .card_names = rig.names, .variations = .{ .labels = &.{"rl@r"}, .starts = &.{ 0, 1 }, .params = &.{rl.ord}, .sigmas = &.{sigma} } });
    var want: [omegas.len]Complex = undefined;
    try rig.difference(rl.ref, &want);
    try expectColumn(served, "rl@r", &want, sigma);
    try t.expectError(error.UnmodelledAcSensitivity, acmatch.run(&c, .{ .sweep = sweep, .output_node = rig.out, .card_names = rig.names, .variations = .{ .labels = &.{"t1@td"}, .starts = &.{ 0, 1 }, .params = &.{td.ord}, .sigmas = &.{1e-11} } }));
}

test "a parameter with an ac= value is left out of a default listing and refuses a variation block" {
    // The override list is set by hand, as `Executor.bindAcOverrides` sets it
    // from a deck's `ac=` cards. Its value equals RL's DC value, so the AC
    // response, and every other column's oracle, is the circuit's own.
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    const c = rig.ctx();
    const rl = try rig.param("resistor", 1, "r");
    var overrides = [_]root.AcParam{.{ .at = .{ .ref = rl.ref }, .ac_value = 100 }};
    rig.ckt.ac_params = &overrides;
    defer rig.ckt.ac_params = &.{};
    const res = try acmatch.run(&c, .{ .sweep = sweep, .output_node = rig.out, .card_names = rig.names });
    try t.expect(!hasColumn(res, "resistor#1.r"));
    var want: [omegas.len]Complex = undefined;
    try rig.difference((try rig.param("resistor", 0, "r")).ref, &want);
    try expectColumn(res, "resistor#0.r", &want, 1);
    try t.expectError(error.UnmodelledAcSensitivity, acmatch.run(&c, .{ .sweep = sweep, .output_node = rig.out, .card_names = rig.names, .variations = .{ .labels = &.{"rl@r"}, .starts = &.{ 0, 1 }, .params = &.{rl.ord}, .sigmas = &.{0.5} } }));
}

test "the warning names every left-out parameter under its code" {
    // Pinned by its code and its parameter list, not its wording.
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    const listing = try acmatch.Listing.init(t.allocator, &rig.ckt, try rig.ckt.collectParams());
    defer listing.deinit(t.allocator);
    // Left out: every parameter of the line, and no other device's.
    const line = rig.typeOf("tline");
    try t.expect(listing.dropped.len >= 2);
    for (listing.dropped) |p| try t.expectEqual(line, p.type);
    for (listing.kept) |p| try t.expect(p.type != line);
    const text = (try listing.message(t.allocator, &rig.ckt, rig.names, ".sens ac")).?;
    defer t.allocator.free(text);
    try t.expect(std.mem.indexOf(u8, text, "[" ++ acmatch.warning_code ++ "]") != null);
    for (listing.dropped) |p| {
        const item = try t.allocator.print("t1:{s}", .{p.param_name});
        defer t.allocator.free(item);
        try t.expect(std.mem.indexOf(u8, text, item) != null);
    }
    try t.expect(std.mem.indexOf(u8, text, "t1:td") != null);
    try t.expect(std.mem.indexOf(u8, text, "t1:z0") != null);
    // A device no card names is named <type>#<index>.
    const unnamed = (try listing.message(t.allocator, &rig.ckt, .empty, ".sens ac")).?;
    defer t.allocator.free(unnamed);
    try t.expect(std.mem.indexOf(u8, unnamed, "tline#0:td") != null);
    // Nothing left out: no warning.
    const clean = try acmatch.Listing.init(t.allocator, &rig.ckt, listing.kept);
    defer clean.deinit(t.allocator);
    try t.expectEqual(@as(usize, 0), clean.dropped.len);
    try t.expectEqual(@as(?[]u8, null), try clean.message(t.allocator, &rig.ckt, rig.names, ".sens ac"));
}
