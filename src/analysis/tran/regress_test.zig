//! Regression tests for defects found in the transient family, each red
//! before its fix: `$bound_step` on every accepted step, the delay-line
//! echo table, MATEX's linear-circuit precondition and its unfinished
//! march, `.trannoise` stopping short and stepping past its bounds, and
//! `Tangents.init` under allocation failure. One control, not a fix: the
//! MATEX precondition still admits I, L, E and G.
//! Oracle: named in each test.
//!
//! Contents: none (tests only).

const std = @import("std");
const converger = @import("solver").converger;
const root = @import("../types.zig");
const integrator = @import("integrator.zig");
const Sim = @import("Sim.zig");
const tran_types = @import("types.zig");

const Attempt = Sim.Attempt;
const HostOps = @import("host_ops.zig").HostOps;
const Method = tran_types.Method;
const Verdict = Sim.Verdict;
const Waveform = tran_types.Waveform;

test "regress: $bound_step caps the step after every accepted point" {
    // Oracle: Verilog-AMS LRM 9.17.2, by hand: with a bound equal to the
    // first step and an LTE bound that never binds, no next step may exceed
    // the bound. Deck check (T line with a 1 pF load, TD = 1 ns, bound
    // 0.25 ns): 62 of 906 steps exceeded it; without the capacitor, none.
    const testing = std.testing;
    const gpa = testing.allocator;
    const Ops = struct {
        bs: f64,
        pub fn revert(_: *@This(), s: *Sim) void {
            (HostOps{}).revert(s);
        }
        pub fn rejectAt(_: *@This(), s: *Sim) ?f64 {
            return (HostOps{}).rejectAt(s);
        }
        pub fn flipped(_: *@This(), s: *Sim, a: *const Attempt, ask: bool) bool {
            return (HostOps{}).flipped(s, a, ask);
        }
        pub fn boundStep(o: *@This(), _: *Sim) ?f64 {
            return o.bs;
        }
        pub fn charges(_: *@This(), s: *Sim, a: *const Attempt) void {
            (HostOps{}).charges(s, a);
        }
        pub fn bound(_: *@This(), _: *Sim, _: *const Attempt, _: Method, _: integrator.LteIn) f64 {
            return 1.0;
        }
        pub fn boundGear(_: *@This(), _: *Sim, _: *const Attempt, _: Method, _: integrator.LteIn) f64 {
            return 1.0;
        }
        pub fn advance(_: *@This(), s: *Sim, a: *const Attempt) void {
            (HostOps{}).advance(s, a);
        }
        pub fn commit(_: *@This(), s: *Sim) void {
            (HostOps{}).commit(s);
        }
        pub fn rebase(_: *@This(), s: *Sim, a: *const Attempt) void {
            (HostOps{}).rebase(s, a);
        }
        pub fn accepted(_: *@This(), s: *Sim) []const f64 {
            return (HostOps{}).accepted(s);
        }
    };
    var lib = try @import("device").Library.init(gpa);
    defer lib.deinit();
    var b = try @import("builder").Builder.init(gpa, &lib);
    const node = try b.addNode();
    try b.addDevice(@import("models").vsource, "", &.{ .dc = 1 }, &.{}, .{ node, root.GROUND });
    try b.addDevice(@import("models").capacitor, "", &.{ .c = 1e-12 }, &.{}, .{ node, root.GROUND });
    var prepared = try b.compile();
    defer prepared.deinit();
    var ckt = try root.Circuit.instantiate(&prepared, gpa);
    defer ckt.deinit();
    const x = try gpa.alloc(f64, ckt.n);
    defer gpa.free(x);
    @memset(x, 0);
    var wf = try Waveform.init(gpa, 1, 32);
    defer wf.deinit();
    var s: Sim = undefined;
    try s.init(&ckt, x, &.{node}, &wf, .{ .t_stop = 2e-12, .dt_init = 2e-14, .dt_max = 2e-14, .dt_min = 1e-18, .uic = true }, gpa, null, null);
    defer s.deinit();
    var ops: Ops = .{ .bs = s.dt };
    var n_accepted: u32 = 0;
    while (n_accepted < 6) {
        const a = (try s.begin(HostOps{})).?;
        const nr = try converger.run(&ckt, s.ws, s.trial, a.t_dev, a.nr_opts, a.hook);
        try testing.expect(nr.converged);
        const before = s.steps;
        try testing.expectEqual(Verdict.go, try s.end(&a, nr, &ops));
        try testing.expectEqual(before + 1, s.steps);
        n_accepted += 1;
        if (s.dt > ops.bs) {
            std.debug.print("regress: after accepted step {d} (order {d}) the next dt = {e} exceeds $bound_step = {e}\n", .{ n_accepted, s.order, s.dt, ops.bs });
            return error.BoundStepIgnored;
        }
    }
}

test "regress: every source corner's echo is a time point, late periods included" {
    // Oracle: counted by hand. A corner launched at k * per reaches the far
    // end of a line of delay td at k * per + td, and the echo breakpoints
    // make that a time point (they stand in for ngspice traload's t + TD
    // breakpoint). Deck check with the real T line: a 2-period run lands
    // 4 of 4 arrivals in each period.
    const testing = std.testing;
    const gpa = testing.allocator;
    const per = 10e-9;
    const td = 1.3e-9;
    const periods = 8;
    var lib = try @import("device").Library.init(gpa);
    defer lib.deinit();
    var b = try @import("builder").Builder.init(gpa, &lib);
    const in = try b.addNode();
    const out = try b.addNode();
    try b.addDevice(@import("models").vsource, "", &.{ .waveform = 1, .pulse_v2 = 1, .pulse_td = 0, .pulse_tr = 50e-12, .pulse_tf = 50e-12, .pulse_pw = 5e-9, .pulse_per = per }, &.{}, .{ in, root.GROUND });
    try b.addDevice(@import("models").resistor, "", &.{ .r = 50 }, &.{}, .{ in, out });
    try b.addDevice(@import("models").capacitor, "", &.{ .c = 1e-15 }, &.{}, .{ out, root.GROUND });
    var prepared = try b.compile();
    defer prepared.deinit();
    var ckt = try root.Circuit.instantiate(&prepared, gpa);
    defer ckt.deinit();
    const x = try gpa.alloc(f64, ckt.n);
    defer gpa.free(x);
    @memset(x, 0);
    var wf = try Waveform.init(gpa, 1, 4096);
    defer wf.deinit();
    var s: Sim = undefined;
    try s.init(&ckt, x, &.{out}, &wf, .{ .t_stop = periods * per, .dt_init = 50e-12, .dt_max = 50e-12 }, gpa, null, null);
    defer s.deinit();
    // A delay line's echo state, as `sim_init` sets it for a real one.
    s.echo_td = td;
    s.echo_bps[0] = td;
    s.n_echo = 1;
    var bound: usize = 0;
    while (try s.begin(HostOps{})) |a| : (bound += 1) {
        try testing.expect(bound < 200_000);
        const nr = try converger.run(&ckt, s.ws, s.trial, a.t_dev, a.nr_opts, a.hook);
        try testing.expect(nr.converged);
        try testing.expectEqual(Verdict.go, try s.end(&a, nr, HostOps{}));
    }
    try testing.expect(try s.finish());
    const times = wf.column(0);
    var k: usize = 0;
    while (k < periods) : (k += 1) {
        const arrival = @as(f64, @floatFromInt(k)) * per + td;
        const i = times.lowerBound(arrival - 1e-15);
        const hit = i < times.len and @abs(times.at(i) - arrival) <= 1e-15;
        if (!hit) {
            std.debug.print("regress: the echo of the corner at period {d} ({e} s) is not a time point; n_echo = {d}\n", .{ k, arrival, s.n_echo });
            return error.EchoNotLanded;
        }
    }
}

test "regress: MATEX takes a nonlinear circuit off the linear march and still runs the linear one" {
    // Oracle: MATEX's stated precondition, a linear circuit, and ngspice
    // 44.2 on the deck form of this clamp (`ngspice -b`, `.tran 1u 200u`):
    // v(out) settles at 0.6929 V where the linear march reached 5.000 V.
    // The linear march must never see the diode: it goes to the exponential
    // Rosenbrock path (`exprb.zig`), whose factorizations per step the
    // linear march's two cannot match. (Its numbers are checked against
    // `.tran` in the I, L, E, G test below and in src/tests/matex_nl.zig.)
    // The control is the same V, R, C without the diode at its operating
    // point v = 1, which a march must accept and leave at 1.
    const testing = std.testing;
    const gpa = testing.allocator;
    const matex = @import("matex.zig");
    for ([_]bool{ false, true }) |diode| {
        var lib = try @import("device").Library.init(gpa);
        defer lib.deinit();
        var b = try @import("builder").Builder.init(gpa, &lib);
        const in = try b.addNode();
        const out = try b.addNode();
        try b.addDevice(@import("models").vsource, "", &.{ .dc = 1 }, &.{}, .{ in, root.GROUND });
        try b.addDevice(@import("models").resistor, "", &.{ .r = 1e3 }, &.{}, .{ in, out });
        try b.addDevice(@import("models").capacitor, "", &.{ .c = 1e-9 }, &.{}, .{ out, root.GROUND });
        if (diode) try b.addDevice(@import("models").diode, "", &.{ .is = 1e-14 }, &.{}, .{ out, root.GROUND });
        var prepared = try b.compile();
        defer prepared.deinit();
        var ckt = try root.Circuit.instantiate(&prepared, gpa);
        defer ckt.deinit();
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const x_op = try gpa.alloc(f64, ckt.n);
        defer gpa.free(x_op);
        @memset(x_op, 0);
        x_op[in] = 1;
        x_op[out] = 1;
        const ctx: root.RunCtx = .{
            .circuit = &ckt,
            .x_op = x_op,
            .probes = &.{out},
            .source_node = 0,
            .source_branch = 0,
            .allocator = arena.allocator(),
            .scratch_allocator = gpa,
        };
        if (diode) {
            // Started off its operating point, the clamp may fail to
            // converge; any answer it gives comes from the nonlinear path.
            var counts: matex.test_access.Counts = .{};
            if (matex.test_access.runCounted(&ctx, .{ .t_stop = 2e-6, .max_points = 64 }, &counts)) |_| {
                try testing.expect(counts.factorizations > 2);
            } else |err| try testing.expect(err == error.MatexDidNotConverge or err == error.Singular);
        } else {
            const res = try matex.run(&ctx, .{ .t_stop = 2e-6, .max_points = 64 });
            const last = res.data[(res.npoints - 1) * res.varnames.len + 1];
            try testing.expectApproxEqAbs(@as(f64, 1), last, 1e-9);
        }
    }
}

test "regress: a MATEX march that cannot reach t_stop fails" {
    // Oracle: the contract `.tran` and `.envelope` keep: a run short of
    // t_stop is an error, never a shorter waveform. An output cap under
    // the march's smallest step (1e-30 s) admits no step at all, so the
    // march cannot leave t = 0.
    const testing = std.testing;
    const gpa = testing.allocator;
    const matex = @import("matex.zig");
    var lib = try @import("device").Library.init(gpa);
    defer lib.deinit();
    var b = try @import("builder").Builder.init(gpa, &lib);
    const in = try b.addNode();
    const out = try b.addNode();
    try b.addDevice(@import("models").vsource, "", &.{ .dc = 1 }, &.{}, .{ in, root.GROUND });
    try b.addDevice(@import("models").resistor, "", &.{ .r = 1e3 }, &.{}, .{ in, out });
    try b.addDevice(@import("models").capacitor, "", &.{ .c = 1e-9 }, &.{}, .{ out, root.GROUND });
    var prepared = try b.compile();
    defer prepared.deinit();
    var ckt = try root.Circuit.instantiate(&prepared, gpa);
    defer ckt.deinit();
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const x_op = try gpa.alloc(f64, ckt.n);
    defer gpa.free(x_op);
    @memset(x_op, 0);
    x_op[in] = 1;
    x_op[out] = 1;
    const ctx: root.RunCtx = .{
        .circuit = &ckt,
        .x_op = x_op,
        .probes = &.{out},
        .source_node = 0,
        .source_branch = 0,
        .allocator = arena.allocator(),
        .scratch_allocator = gpa,
    };
    try testing.expectError(error.MatexDidNotConverge, matex.run(&ctx, .{ .t_stop = 2e-6, .h_output_cap = 1e-40, .max_points = 64 }));
}

test "regress: a transient noise run that stops short of t_stop is an error" {
    // Oracle: `.tran`'s contract for the same stop (`Run.take` returns
    // error.TimestepTooSmall, as ngspice reports it). Deck check: where
    // `.tran` printed TimestepTooSmall, `.trannoise` published 4 of 11
    // points with exit status 0.
    const testing = std.testing;
    const gpa = testing.allocator;
    const noise = @import("tran_noise.zig");
    var lib = try @import("device").Library.init(gpa);
    defer lib.deinit();
    var b = try @import("builder").Builder.init(gpa, &lib);
    const in = try b.addNode();
    const out = try b.addNode();
    try b.addDevice(@import("models").vsource, "", &.{ .dc = 0 }, &.{}, .{ in, root.GROUND });
    try b.addDevice(@import("models").resistor, "", &.{ .r = 1e3 }, &.{}, .{ in, out });
    try b.addDevice(@import("models").capacitor, "", &.{ .c = 1e-9 }, &.{}, .{ out, root.GROUND });
    var prepared = try b.compile();
    defer prepared.deinit();
    var ckt = try root.Circuit.instantiate(&prepared, gpa);
    defer ckt.deinit();
    try ckt.computeBaseline();
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const x_op = try gpa.alloc(f64, ckt.n);
    defer gpa.free(x_op);
    @memset(x_op, 0);
    const ctx: root.RunCtx = .{
        .circuit = &ckt,
        .x_op = x_op,
        .probes = &.{out},
        .source_node = 0,
        .source_branch = 0,
        .allocator = arena.allocator(),
        .scratch_allocator = gpa,
    };
    // Three steps of 10 ns cannot reach 1 us.
    try testing.expectError(error.TimestepTooSmall, noise.run(&ctx, .{ .t_stop = 1e-6, .dt_init = 1e-8, .dt_max = 1e-8, .max_steps = 3 }));
}

test "regress: transient noise never steps past t_stop or dt_max" {
    // Oracle: the options' own bounds, by hand. With t_stop under dt_init
    // the one step is t_stop itself; with dt_max under dt_init the first
    // step is dt_max.
    const testing = std.testing;
    const gpa = testing.allocator;
    const noise = @import("tran_noise.zig");
    var lib = try @import("device").Library.init(gpa);
    defer lib.deinit();
    var b = try @import("builder").Builder.init(gpa, &lib);
    const node = try b.addNode();
    try b.addDevice(@import("models").vsource, "", &.{ .dc = 0 }, &.{}, .{ node, root.GROUND });
    try b.addDevice(@import("models").capacitor, "", &.{ .c = 1e-12 }, &.{}, .{ node, root.GROUND });
    var prepared = try b.compile();
    defer prepared.deinit();
    var ckt = try root.Circuit.instantiate(&prepared, gpa);
    defer ckt.deinit();
    try ckt.computeBaseline();
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const x_op = try gpa.alloc(f64, ckt.n);
    defer gpa.free(x_op);
    @memset(x_op, 0);
    const ctx: root.RunCtx = .{
        .circuit = &ckt,
        .x_op = x_op,
        .probes = &.{node},
        .source_node = 0,
        .source_branch = 0,
        .allocator = arena.allocator(),
        .scratch_allocator = gpa,
    };
    const short = try noise.run(&ctx, .{ .t_stop = 1e-10 });
    const short_last = short.data[(short.npoints - 1) * short.varnames.len];
    std.debug.print("regress: trannoise t_stop = 1e-10: {d} rows, last time = {e}\n", .{ short.npoints, short_last });
    try testing.expect(short_last <= 1e-10);
    const capped = try noise.run(&ctx, .{ .t_stop = 1e-6, .dt_init = 1e-7, .dt_max = 1e-8 });
    const first_step = capped.data[capped.varnames.len];
    std.debug.print("regress: trannoise dt_max = 1e-8: first step = {e}\n", .{first_step});
    try testing.expect(first_step <= 1e-8);
}

test "regress: Tangents.init unwinds every allocation failure" {
    // Oracle: std.testing.checkAllAllocationFailures: every induced
    // failure returns error.OutOfMemory with nothing leaked and no free of
    // a slice other than the one allocated.
    const testing = std.testing;
    const S = struct {
        fn run(gpa: std.mem.Allocator, ckt: *root.Circuit) !void {
            var arena = std.heap.ArenaAllocator.init(gpa);
            defer arena.deinit();
            var x_op: [16]f64 = @splat(0);
            const ctx: root.RunCtx = .{
                .circuit = ckt,
                .x_op = x_op[0..ckt.n],
                .probes = &.{1},
                .source_node = 0,
                .source_branch = 0,
                .allocator = arena.allocator(),
                .scratch_allocator = gpa,
            };
            var tg = try @import("Tangents.zig").init(&ctx, .{ .t_stop = 1e-9, .dt_init = 1e-10, .tangents = &.{ 0, 0, 0 } }, 1, gpa);
            tg.deinit(gpa);
        }
    };
    var lib = try @import("device").Library.init(testing.allocator);
    defer lib.deinit();
    var b = try @import("builder").Builder.init(testing.allocator, &lib);
    const node = try b.addNode();
    try b.addDevice(@import("models").vsource, "", &.{ .dc = 1 }, &.{}, .{ node, root.GROUND });
    try b.addDevice(@import("models").capacitor, "", &.{ .c = 1e-12 }, &.{}, .{ node, root.GROUND });
    var prepared = try b.compile();
    defer prepared.deinit();
    var ckt = try root.Circuit.instantiate(&prepared, testing.allocator);
    defer ckt.deinit();
    try testing.checkAllAllocationFailures(testing.allocator, S.run, .{&ckt});
}

test "regress: MATEX runs a linear circuit with I, L, E and G as .tran does" {
    // Oracle: `.tran` (tran.simulate, trapezoidal under LTE control, an
    // integrator independent of the matrix exponential) on the same
    // circuit, to its own accuracy: reltol 1e-3 of each probe's peak. The
    // predicate must accept an I source, an inductor and constant-gain E
    // and G sources; the same circuit with a diode added goes to the
    // exponential Rosenbrock path (`exprb.zig`), held to the same oracle.
    const testing = std.testing;
    const gpa = testing.allocator;
    const models = @import("models");
    const t_stop = 3e-6;
    for ([_]bool{ false, true }) |diode| {
        var lib = try @import("device").Library.init(gpa);
        defer lib.deinit();
        var b = try @import("builder").Builder.init(gpa, &lib);
        const a = try b.addNode();
        const l = try b.addNode();
        const e = try b.addNode();
        // 1 mA step at 100 ns into R || C (tau 1 us); G = 1 mS of v(a)
        // into R || L (tau 1 us); E = 2 v(l) into a 1 k load.
        try b.addDevice(models.isource, "", &.{ .waveform = 1, .pulse_v2 = 1e-3, .pulse_td = 100e-9, .pulse_tr = 10e-9, .pulse_tf = 10e-9, .pulse_pw = 1, .pulse_per = 2 }, &.{}, .{ root.GROUND, a });
        try b.addDevice(models.resistor, "", &.{ .r = 1e3 }, &.{}, .{ a, root.GROUND });
        try b.addDevice(models.capacitor, "", &.{ .c = 1e-9 }, &.{}, .{ a, root.GROUND });
        try b.addDevice(models.vccs, "", &.{ .gain = 1e-3 }, &.{}, .{ root.GROUND, l, a, root.GROUND });
        try b.addDevice(models.resistor, "", &.{ .r = 1e3 }, &.{}, .{ l, root.GROUND });
        try b.addDevice(models.inductor, "", &.{ .l = 1e-3 }, &.{}, .{ l, root.GROUND });
        try b.addDevice(models.vcvs, "", &.{ .gain = 2 }, &.{}, .{ e, root.GROUND, l, root.GROUND });
        try b.addDevice(models.resistor, "", &.{ .r = 1e3 }, &.{}, .{ e, root.GROUND });
        if (diode) try b.addDevice(models.diode, "", &.{ .is = 1e-14 }, &.{}, .{ a, root.GROUND });
        var prepared = try b.compile();
        defer prepared.deinit();
        const probes = [_]u32{ a, l, e };
        var ckt = try root.Circuit.instantiate(&prepared, gpa);
        defer ckt.deinit();
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        // All zero is the operating point: the step starts at 100 ns.
        const x_op = try gpa.alloc(f64, ckt.n);
        defer gpa.free(x_op);
        @memset(x_op, 0);
        const ctx: root.RunCtx = .{
            .circuit = &ckt,
            .x_op = x_op,
            .probes = &probes,
            .source_node = 0,
            .source_branch = 0,
            .allocator = arena.allocator(),
            .scratch_allocator = gpa,
        };
        const opts: @import("matex.zig").Options = .{ .t_stop = t_stop, .max_points = 4096 };
        const res = try @import("matex.zig").run(&ctx, opts);
        var ref_ckt = try root.Circuit.instantiate(&prepared, gpa);
        defer ref_ckt.deinit();
        const x = try gpa.alloc(f64, ref_ckt.n);
        defer gpa.free(x);
        @memset(x, 0);
        var wf = try Waveform.init(gpa, probes.len, 4096);
        defer wf.deinit();
        try testing.expect(try @import("tran.zig").simulate(&ref_ckt, x, &probes, &wf, .{ .t_stop = t_stop, .dt_init = 1e-9, .dt_max = 5e-9 }, gpa));
        const stride = res.varnames.len;
        try testing.expectEqual(@as(usize, probes.len + 1), stride);
        try testing.expectApproxEqAbs(t_stop, res.data[(res.npoints - 1) * stride], 1e-15);
        const times = wf.column(0);
        for (0..probes.len) |k| {
            const ref = wf.column(k + 1);
            var peak: f64 = 0;
            for (0..ref.len) |i| peak = @max(peak, @abs(ref.at(i)));
            try testing.expect(peak > 0.1);
            for (0..res.npoints) |i| {
                const t = res.data[i * stride];
                const j = @min(@max(times.lowerBound(t), 1), times.len - 1);
                const w = (t - times.at(j - 1)) / (times.at(j) - times.at(j - 1));
                const want = ref.at(j - 1) + w * (ref.at(j) - ref.at(j - 1));
                try testing.expectApproxEqAbs(want, res.data[i * stride + k + 1], 1e-3 * peak);
            }
        }
    }
}
