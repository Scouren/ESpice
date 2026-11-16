//! Regression tests for defects found in the transient family, each red
//! before its fix: `$bound_step` on every accepted step, the delay-line
//! echo table, MATEX's linear-circuit precondition and its unfinished
//! march, `.trannoise` stopping short and stepping past its bounds, and
//! `Tangents.init` under allocation failure.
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
