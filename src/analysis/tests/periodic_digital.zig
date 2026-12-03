//! Digital devices (`Batch.digital`) under the analyses that rewind time:
//! host predicates and the shooting solve's restore-and-check. A real `.v`
//! engine needs the runtime HDL build, so the deck oracles (the settled
//! transient, the static twin) live in src/tests/periodic_digital.zig; here
//! the digital device is a hand-written history device flagged digital.
//! Oracles: the step count a counter device commits, written out by hand
//! for its periodic, 2T-periodic and never-periodic forms; each analysis's
//! refusal reason by name; the GPU shooting predicate on the same circuit
//! with and without the flag; the periodic small-signal warning sentence.
//!
//! Contents (test helpers):
//! - `fn Counter(comptime wrap: u32) type`, a device contract (`U`,
//!   `num_ports`, `Model`, `Instance`, `State`, `initState`, `eval`,
//!   `updateState`, `stateCtl`)
//! - `fn oneDevice(comptime D: type, gpa: std.mem.Allocator) !device.Circuit`
//! - `fn shoot(comptime D: type, steps: u32, wave: []f64) !pss.SolveResult`

const std = @import("std");
const t = std.testing;
const contract = @import("contract");
const root = @import("../types.zig");
const circuit_life = @import("../circuit_life.zig");
const pss = @import("../pss/pss.zig");

// ---- private ----

/// A level source of `k` mV through 1 S, from its first pin to its second,
/// where `k` counts the accepted steps modulo `wrap` (0: never wraps).
/// `stateCtl` commits and reverts `k` as a digital engine commits its time.
fn Counter(comptime wrap: u32) type {
    return struct {
        pub const U = enum(u8) { p, n };
        pub const num_ports: usize = 2;
        pub const Model = struct {};
        pub const Instance = struct { k: f64 = 0 };
        pub const State = struct { k: f64 = 0 };

        pub fn initState(_: *const Model, inst: *const Instance) State {
            return .{ .k = inst.k };
        }

        pub fn eval(comptime S: type, xv: *const [2]S.V, _: *const Model, inst: *const Instance, _: contract.SimState) contract.Rows(@This(), S) {
            const v = contract.probes(@This(), S, xv);
            const current = v[0].sub(v[1]).addC(-1e-3 * inst.k);
            return contract.rows(@This(), S, .{ current, current.neg() });
        }

        pub fn updateState(comptime _: type, _: *const Model, inst: *Instance, _: [2]f64, st: *State, sim: contract.SimState) contract.UpdateResult {
            if (sim.kind != .tran) return .ok;
            const next = st.k + 1;
            inst.k = if (wrap == 0) next else @mod(next, @as(f64, @floatFromInt(wrap)));
            return .ok;
        }

        pub fn stateCtl(_: *const Model, inst: *Instance, st: *State, op: contract.StateCtlOp) bool {
            switch (op) {
                .query => {},
                .commit => st.k = inst.k,
                .revert => inst.k = st.k,
            }
            return false;
        }
    };
}

/// One instance of two-terminal device D from node 1 to ground. Caller
/// deinits it.
fn oneDevice(comptime D: type, gpa: std.mem.Allocator) !@import("device").Circuit {
    const evaluator = @import("device_eval");
    const Store = evaluator.ProtoStore(D);
    const store = try gpa.create(Store);
    store.* = .{};
    try store.append(&.{}, &.{}, .{ 1, 0 });
    const protos = [_]evaluator.Proto{.{
        .ctx = store,
        .type_name = "counter",
        .pattern = Store.addPattern,
        .finalize = Store.finalize,
        .destroy = Store.destroy,
        .apply_perm = Store.applyPerm,
    }};
    const intern_bytes = try gpa.dupe(u8, "0c");
    const intern_offs = try gpa.dupe(u32, &.{ 0, 1, 2 });
    return @import("device").Circuit.freeze(gpa, 2, intern_bytes, intern_offs, &protos, &@as([protos.len]@import("device").DeviceType, @splat(.unset)), null, .{});
}

/// Shoots `D` at `steps` samples per period with the batch flagged digital,
/// and returns the solve's result with v(c) per row in `wave`.
fn shoot(comptime D: type, steps: u32, wave: []f64) !pss.SolveResult {
    var prepared = try oneDevice(D, t.allocator);
    defer prepared.deinit();
    var ckt = try root.Circuit.instantiateMove(&prepared, t.allocator);
    defer ckt.deinit();
    ckt.batches[0].digital = true;
    const x_dc = [_]f64{ 0, 0 };
    return pss.solve(&ckt, &x_dc, &.{1}, wave, .{ .period = 1e-6, .n_samples = steps }, t.allocator);
}

// ---- tests ----

test "periodic-digital: every period starts from the saved state, and a period-T state passes the check" {
    // Oracle: step j of a period evaluates the count its first j - 1
    // accepted steps committed from the saved 0, so v(c) at row j >= 1 is
    // (j - 1) mod 8 mV; without the restore the second period would start
    // at 8 and never converge.
    const steps = 8;
    var wave: [2 * (steps + 1)]f64 = undefined;
    const res = try shoot(Counter(steps), steps, &wave);
    try t.expect(res.converged);
    for (1..steps + 1) |j| try t.expectApproxEqAbs(1e-3 * @as(f64, @floatFromInt(j - 1)), wave[2 * j + 1], 1e-12);
}

test "periodic-digital: a state with period 2T fails the check at T and passes at 2T" {
    const steps = 8;
    var wave: [2 * (steps + 1)]f64 = undefined;
    try t.expectError(error.DigitalStateNotPeriodic, shoot(Counter(2 * steps), steps, &wave));
    // At 2T (twice the samples, same dt): v(c) at row j is (j - 1) mV.
    var wave2: [2 * (2 * steps + 1)]f64 = undefined;
    var prepared = try oneDevice(Counter(2 * steps), t.allocator);
    defer prepared.deinit();
    var ckt = try root.Circuit.instantiateMove(&prepared, t.allocator);
    defer ckt.deinit();
    ckt.batches[0].digital = true;
    const x_dc = [_]f64{ 0, 0 };
    const res = try pss.solve(&ckt, &x_dc, &.{1}, &wave2, .{ .period = 2e-6, .n_samples = 2 * steps }, t.allocator);
    try t.expect(res.converged);
    for (1..2 * steps + 1) |j| try t.expectApproxEqAbs(1e-3 * @as(f64, @floatFromInt(j - 1)), wave2[2 * j + 1], 1e-12);
}

test "periodic-digital: a state that never repeats fails the check" {
    const steps = 8;
    var wave: [2 * (steps + 1)]f64 = undefined;
    try t.expectError(error.DigitalStateNotPeriodic, shoot(Counter(0), steps, &wave));
}

test "periodic-digital: an autonomous pss refuses a digital device" {
    var prepared = try oneDevice(Counter(8), t.allocator);
    defer prepared.deinit();
    var ckt = try root.Circuit.instantiateMove(&prepared, t.allocator);
    defer ckt.deinit();
    ckt.batches[0].digital = true;
    const x_dc = [_]f64{ 0, 0 };
    try t.expectError(error.DigitalDeviceUnsupported, pss.solve(&ckt, &x_dc, &.{}, &.{}, .{ .period = 1e-6, .n_samples = 8, .osc_node = 1 }, t.allocator));
}

test "periodic-digital: the GPU shooting predicate refuses a digital batch first" {
    // Oracle: the same circuit unflagged is refused for another reason (no
    // GPU images here) or accepted, never as a digital engine.
    var prepared = try oneDevice(Counter(8), t.allocator);
    defer prepared.deinit();
    var ckt = try root.Circuit.instantiateMove(&prepared, t.allocator);
    defer ckt.deinit();
    const analog = pss.test_access.gpuRefusal(&ckt);
    try t.expect(analog == null or !std.mem.eql(u8, analog.?, "digital engine"));
    ckt.batches[0].digital = true;
    try t.expectEqualStrings("digital engine", pss.test_access.gpuRefusal(&ckt).?);
}

test "periodic-digital: hb, multi-tone hb, qpss and an autonomous pss refuse with their own reason" {
    // The HB lanes (mhb_gpu.zig) and the HB small-signal analyses refuse
    // through the same predicate as "hb".
    var prepared = try oneDevice(Counter(8), t.allocator);
    defer prepared.deinit();
    var ckt = try root.Circuit.instantiateMove(&prepared, t.allocator);
    defer ckt.deinit();
    const names = [_][]const u8{ "hb", "multi-tone hb", "qpss", "pss oscillator" };
    const keys = [_][]const u8{ "every time sample", "two time axes", "two time axes", "start-up" };
    for (names) |name| try ckt.refuseDigital(name);
    ckt.batches[0].digital = true;
    for (names, keys) |name, key| {
        try t.expectError(error.DigitalDeviceUnsupported, ckt.refuseDigital(name));
        try t.expect(std.mem.indexOf(u8, circuit_life.digitalReason(name), key) != null);
    }
    try t.expect(std.mem.indexOf(u8, circuit_life.digitalReason("anything else"), "rewinds time") != null);
}

test "periodic-digital: pac, pxf and pnoise accept a digital device and warn that its logic passes no small signal" {
    // Oracle: the sentence written out here, and a warning only with the flag.
    var prepared = try oneDevice(Counter(8), t.allocator);
    defer prepared.deinit();
    var ckt = try root.Circuit.instantiateMove(&prepared, t.allocator);
    defer ckt.deinit();
    const names = [_][]const u8{ "pac", "pxf", "pnoise" };
    for (names) |name| try t.expect(!ckt.warnDigitalLinearized(name));
    ckt.batches[0].digital = true;
    for (names) |name| try t.expect(ckt.warnDigitalLinearized(name));
    try t.expectEqualStrings("its outputs are linearized as their output conductance, so no small signal passes through its logic", circuit_life.digital_linearized);
}

test {
    _ = @import("../pss/periodicity.zig");
}
