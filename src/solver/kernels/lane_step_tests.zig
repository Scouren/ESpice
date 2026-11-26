//! Host oracle for `lane_step.stepEndA`, the device's step decision, which
//! only the kernel root called: one lane's step state, its Newton gate and
//! LTE pair in, the decision out, against ngspice's step-control rules.
//! Test code only. In: nothing. Out: test verdicts.
//! Cites: ngspice dctran.c (a Newton failure cuts the step by 8 and drops
//! to order 1; a step is accepted when its LTE bound exceeds 0.9 of it;
//! the next step is min(2h, bound); order 2 when its bound exceeds 1.05h).
//!
//! Contents: tests only.

const std = @import("std");
const testing = std.testing;
const lk = @import("lane.zig");
const ls = @import("lane_step.zig");

const Out = struct {
    ops: u8 = 0,
    accept: u8 = 0,
    sc: ls.LaneScalars = .{ .t_dev = 0, .dt = 0, .xfact = 0, .ag0 = 0, .ag1 = 0, .ag2 = 0, .method = 0, .flags = 0, .sq = @splat(0xff), .sqt = @splat(0xff) },
    pq: [4]u8 = .{ 0, 1, 2, 3 },
    pqt: [4]u8 = .{ 3, 2, 1, 0 },
};

// ---- private ----

/// A lane mid-run at order `order` about to judge a step of `dt` seconds:
/// trapezoidal top method, charge states on, one step already accepted.
fn midRun(order: u8, dt: f64) ls.LaneStep {
    return .{
        .t_stop = 1,
        .dt_min = 1e-18,
        .xmu = 0.5,
        .dt_max = 1,
        .delmin = 1e-20,
        .min_break = 1e-15,
        .state_eps = 1e-18,
        .reltol = 1e-3,
        .abstol = 1e-12,
        .chgtol = 1e-14,
        .trtol = 7,
        .uic_bp = std.math.inf(f64),
        .t = 1e-6,
        .dt = dt,
        .dt_old = @splat(dt),
        .attempted_dt = dt,
        .bp_next = std.math.inf(f64),
        .bp_save_dt = 0,
        .t_new = 0,
        .dt_next = 0,
        .attempts = 0,
        .nr_iters = 0,
        .rej_newton = 0,
        .rej_state = 0,
        .rej_lte = 0,
        .order_drops = 0,
        .bp_landings = 0,
        .by_order = @splat(0),
        .first_dt = dt,
        .max_dt = dt,
        .steps = 5,
        .order_run = 1,
        .max_steps = 1000,
        .max_iter = 10,
        .iteration = 1,
        .order = order,
        .run_order = order,
        .bp_clamped = 0,
        .status = ls.step_run,
        .top = 1,
        .charge = 1,
        .state_q = 0,
        .event = ls.step_attempt,
        .op_revert = 7,
        .op_commit = 9,
        .kind_tran = 2,
        .sources_at_zero = 0,
    };
}

fn gate(bits: u32, iterations: u32) lk.Gate {
    return .{ .limit = 0, .scaled = 0, .iterations = iterations, .bits = bits };
}

test "stepEndA: a Newton failure reverts, drops to order 1 and cuts the step by 8" {
    // Oracle: ngspice dctran.c, a failed Newton divides delta by 8 and sets order 1.
    // 8e-9 / 8 is 1e-9 exactly: a division by a power of two.
    var s = midRun(2, 8e-9);
    var o: Out = .{};
    // Active only: not converged, not singular; 4 iterations ran.
    ls.stepEndA(&s, gate(lk.gate_active, 4), 0, .{ 1, 1 }, &o.ops, &o.accept, &o.sc, &o.pq, &o.pqt, 4);
    try testing.expectEqual(@as(u64, 1), s.attempts);
    try testing.expectEqual(@as(u64, 4), s.nr_iters);
    try testing.expectEqual(@as(u64, 1), s.rej_newton);
    try testing.expectEqual(@as(u64, 1), s.order_drops);
    try testing.expectEqual(@as(u8, 1), s.order);
    try testing.expectEqual(@as(f64, 1e-9), s.dt);
    try testing.expectEqual(@as(u8, 7), o.ops);
    try testing.expectEqual(@as(u8, 0), o.accept);
    try testing.expect(s.event != ls.step_accept);
    try testing.expectEqual(ls.step_run, s.status);
    try testing.expectEqual(@as(u32, 5), s.steps);
}

test "stepEndA: an LTE bound under 0.9 of the step rejects it and retries at the bound" {
    // Oracle: ngspice dctran.c, the step is accepted only when the bound exceeds 0.9 * delta;
    // otherwise it is retried at the bound.
    const dt = 1e-9;
    var s = midRun(1, dt);
    var o: Out = .{};
    ls.stepEndA(&s, gate(lk.gate_active | lk.gate_converged, 3), 0, .{ 0.8 * dt, 0.8 * dt }, &o.ops, &o.accept, &o.sc, &o.pq, &o.pqt, 4);
    try testing.expectEqual(@as(u64, 1), s.rej_lte);
    try testing.expectEqual(@as(u64, 0), s.rej_newton);
    try testing.expectEqual(0.8 * dt, s.dt);
    try testing.expectEqual(@as(u8, 7), o.ops);
    try testing.expectEqual(@as(u8, 0), o.accept);
    try testing.expect(s.event != ls.step_accept);
    try testing.expectEqual(@as(u32, 5), s.steps);
    try testing.expectEqual([4]u8{ 0, 1, 2, 3 }, o.pq);
}

test "stepEndA: an accepted order-1 step promotes to order 2 when the order-2 bound exceeds 1.05 of it" {
    // Oracle: ngspice dctran.c. The bound 3 dt accepts (over 0.9 dt). The order-2 probe
    // bound 1.5 dt exceeds 1.05 dt, so the order becomes 2 and the next step is
    // min(2 dt, 1.5 dt) = 1.5 dt. The history ring turns one slot: {0,1,2,3} -> {3,0,1,2}.
    const dt = 1e-9;
    var s = midRun(1, dt);
    var o: Out = .{};
    ls.stepEndA(&s, gate(lk.gate_active | lk.gate_converged, 3), 0, .{ 3 * dt, 1.5 * dt }, &o.ops, &o.accept, &o.sc, &o.pq, &o.pqt, 4);
    try testing.expectEqual(ls.step_accept, s.event);
    try testing.expectEqual(@as(u8, 9), o.ops);
    try testing.expectEqual(@as(u8, 1), o.accept);
    try testing.expectEqual(@as(u8, 2), s.order);
    try testing.expectEqual(1.5 * dt, s.dt_next);
    try testing.expectEqual(1e-6 + dt, s.t_new);
    try testing.expectEqual(@as(u32, 6), s.steps);
    try testing.expectEqual(@as(u64, 1), s.by_order[0]);
    try testing.expectEqual(dt, s.dt_old[0]);
    try testing.expectEqual([4]u8{ 3, 0, 1, 2 }, o.pq);
    try testing.expectEqual([4]u8{ 0, 3, 2, 1 }, o.pqt);
    // The slots before the turn, for the accept kernel.
    try testing.expectEqual([3]u8{ 0, 1, 2 }, o.sc.sq[0..3].*);
    try testing.expectEqual([3]u8{ 3, 2, 1 }, o.sc.sqt[0..3].*);
}

test "stepEndA: a NaN bound rejects at order 1 with the step cut by 8; a parked or idle lane is left alone" {
    // Oracle: ngspice dctran.c treats a failed truncation estimate as a failed step
    // (delta / 8, order 1). Parked and idle are by definition no decision.
    var s = midRun(2, 8e-9);
    var o: Out = .{};
    ls.stepEndA(&s, gate(lk.gate_active | lk.gate_converged, 3), 0, .{ std.math.nan(f64), 1 }, &o.ops, &o.accept, &o.sc, &o.pq, &o.pqt, 4);
    try testing.expectEqual(@as(u64, 1), s.rej_lte);
    try testing.expectEqual(@as(u8, 1), s.order);
    try testing.expectEqual(@as(f64, 1e-9), s.dt);
    try testing.expectEqual(@as(u8, 7), o.ops);

    // A device asked for the host: the lane parks with no attempt counted.
    var p = midRun(2, 8e-9);
    var po: Out = .{};
    ls.stepEndA(&p, gate(lk.gate_active | lk.gate_converged | lk.gate_handback, 3), 0, .{ 1, 1 }, &po.ops, &po.accept, &po.sc, &po.pq, &po.pqt, 4);
    try testing.expectEqual(ls.step_parked, p.status);
    try testing.expectEqual(ls.step_idle, p.event);
    try testing.expectEqual(@as(u64, 0), p.attempts);
    try testing.expectEqual(@as(u8, 0), po.ops);

    // A lane that did not attempt this round is not touched.
    var idle = midRun(2, 8e-9);
    idle.event = ls.step_idle;
    const before = idle;
    var io: Out = .{};
    ls.stepEndA(&idle, gate(lk.gate_active, 4), 0, .{ 1, 1 }, &io.ops, &io.accept, &io.sc, &io.pq, &io.pqt, 4);
    try testing.expectEqual(before, idle);
}

test "stepBegin: a lane within 100 doubles of t_stop is done, one double further it still steps" {
    // Oracle: ngspice dctran.c ends the run at AlmostEqualUlps(time, final time, 100), the rule
    // `Sim.atStop` copies. By hand, with t_stop = 1: the doubles in [0.5, 1) are 2^-53 apart, so
    // 1 - 100 * 2^-53 is the 100th double below 1 (done) and 1 - 101 * 2^-53 the 101st (it
    // still steps). Both are exact: 100 and 101 fit in the 53 bits.
    var sc: ls.LaneScalars = undefined;
    var sim: lk.SimState = undefined;
    var lin: ls.LteIn = undefined;
    var at = midRun(1, 1e-9);
    at.t = 1 - 100 * 0x1p-53;
    try testing.expect(!ls.stepBegin(&at, &sc, &sim, &lin));
    try testing.expectEqual(ls.step_done, at.status);
    var before = midRun(1, 1e-9);
    before.t = 1 - 101 * 0x1p-53;
    try testing.expect(ls.stepBegin(&before, &sc, &sim, &lin));
    try testing.expectEqual(ls.step_run, before.status);
    try testing.expectEqual(ls.step_attempt, before.event);
}
