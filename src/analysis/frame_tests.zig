//! Regression tests of the analysis frame (session rows, lane batches, the
//! executor's circuit setup), each for a defect confirmed on b788538d.
//! Oracles: the run alone for a lane batch, a count the rows fix for
//! `release` and `refuse`, the leader's own error for a peer, and a card
//! built with the AC value for an `ac=` override.
//! Cites #13, #213, #214, #260; ngspice resdefs.h:48-49 (`ac=`).

const std = @import("std");
const t = std.testing;
const core = @import("core");
const requests = core.query;
const Library = @import("device").Library;
const builtin = Library.builtin;
const Builder = @import("builder").Builder;
const models = @import("models");
const session_mod = @import("session.zig");
const Session = session_mod.Session;
const Status = session_mod.Status;
const GROUND = @import("types.zig").GROUND;
const session_tests = @import("tests/session.zig");
const bareDeck = session_tests.bareDeck;
const laneConfig = session_tests.laneConfig;

/// What one `.ac` over two parallel resistors and two identical diodes
/// left: its rows, and whether the diodes still share one Model row.
const AcRun = struct { data: []f64, diodes_share: bool };

// ---- private ----

/// Two root `.op` queries under a final plan with the session marked the
/// template's last reader; with `refuse` the first is refused before
/// anything runs. Returns `root_readers` after the run and whether the
/// second query moved the template's device state.
fn frameRefuse(refuse: bool) !struct { u32, bool } {
    var lib = try Library.init(t.allocator);
    defer lib.deinit();
    var b = try Builder.init(t.allocator, &lib);
    const vin = try b.addNode();
    const out = try b.addNode();
    try b.addDevice(models.vsource, "", &.{ .dc = 10 }, &.{}, .{ vin, GROUND });
    try b.addDevice(models.resistor, "", &.{ .r = 1000 }, &.{}, .{ vin, out });
    try b.addDevice(models.resistor, "", &.{ .r = 3000 }, &.{}, .{ out, GROUND });
    var prepared = try b.compile();
    defer prepared.deinit();
    const deck = bareDeck(&.{out}, &.{"v(out)"});
    var config = laneConfig(false);
    config.final_plan = true;
    var s = Session.init(t.allocator, t.io, &prepared, &deck, config);
    defer s.deinit();
    s.markLastTemplateReader();
    var ids: [2]requests.QueryId = undefined;
    _ = try s.append(&.{ .{ .op = .{} }, .{ .op = .{ .tol = .{ .reltol = 1e-4 } } } }, &ids);
    if (refuse) try s.refuse(ids[0], error.PointRefused);
    try s.runAll(.{ .quantum = .completion });
    try t.expectEqual(Status.complete, (try s.info(ids[1])).status);
    const moved = !s.rows.items(.executor)[@backingInt(ids[1])].?.circuit.owns_batches;
    return .{ s.root_readers, moved };
}

/// One `.mc` of `n_trials` (split into lane rows from 2 trials on), run and
/// released. Returns how many rows still hold an executor.
fn frameRelease(n_trials: u16) !usize {
    var lib = try Library.init(t.allocator);
    defer lib.deinit();
    var b = try Builder.init(t.allocator, &lib);
    const vin = try b.addNode();
    const mid = try b.addNode();
    const low = try b.addNode();
    try b.addDevice(models.vsource, "", &.{ .dc = 3 }, &.{}, .{ vin, GROUND });
    try b.addDevice(models.resistor, "", &.{ .r = 1e3 }, &.{}, .{ vin, mid });
    try b.addDevice(models.diode, "", &.{ .is = 1e-14 }, &.{}, .{ mid, low });
    try b.addDevice(models.resistor, "", &.{ .r = 1e3 }, &.{}, .{ low, GROUND });
    var prepared = try b.compile();
    defer prepared.deinit();
    const deck = bareDeck(&.{ vin, mid, low }, &.{ "v(in)", "v(mid)", "v(low)" });
    var s = Session.init(t.allocator, t.io, &prepared, &deck, laneConfig(false));
    defer s.deinit();
    var ids: [1]requests.QueryId = undefined;
    _ = try s.append(&.{.{ .mc = .{ .n_trials = n_trials, .variation = 0.2, .seed = 5 } }}, &ids);
    try s.runAll(.{ .quantum = .completion });
    try t.expectEqual(null, s.failure());
    try s.release(ids[0]);
    try t.expect(s.released(ids[0]));
    var live: usize = 0;
    for (s.rows.items(.executor)) |e| live += @intFromBool(e != null);
    return live;
}

/// Two `.op` rows that ask for a warm start, at `temps`, run alone and as
/// lanes. Fails when a row's operating point differs bitwise between the
/// two; returns how many peers the lane run grouped. With `warm` the deck
/// carries the nominal operating point (`Deck.warm_op`), so a row at null
/// starts warm and a row at a temperature starts cold.
fn frameOpLanes(temps: [2]?f64, warm: bool) !usize {
    var lib = try Library.init(t.allocator);
    defer lib.deinit();
    var b = try Builder.init(t.allocator, &lib);
    const vin = try b.addNode();
    try b.addDevice(models.vsource, "", &.{ .dc = 3 }, &.{}, .{ vin, GROUND });
    var prev = vin;
    for (0..4) |_| {
        const mid = try b.addNode();
        try b.addDevice(models.resistor, "", &.{ .r = 1e3 }, &.{}, .{ prev, mid });
        try b.addDevice(models.diode, "", &.{ .is = 1e-14 }, &.{}, .{ mid, GROUND });
        prev = mid;
    }
    var prepared = try b.compile();
    defer prepared.deinit();
    var deck = bareDeck(&.{ vin, prev }, &.{ "v(in)", "v(out)" });
    const nominal = try t.allocator.alloc(f64, prepared.n);
    defer t.allocator.free(nominal);
    {
        var s = Session.init(t.allocator, t.io, &prepared, &deck, laneConfig(false));
        defer s.deinit();
        var id: [1]requests.QueryId = undefined;
        _ = try s.append(&.{.{ .op = .{} }}, &id);
        try s.runAll(.{ .quantum = .completion });
        @memcpy(nominal, (try s.operatingPoint(id[0])).?);
    }
    if (warm) deck.warm_op = nominal;
    const jobs = [_]requests.Query{
        .{ .op = .{ .warm_start = true, .tol = .{ .temp_c = temps[0] } } },
        .{ .op = .{ .warm_start = true, .tol = .{ .temp_c = temps[1] } } },
    };
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var out: [2][jobs.len][]const f64 = undefined;
    var batched: usize = 0;
    for ([_]bool{ false, true }, &out) |lanes, *o| {
        var s = Session.init(t.allocator, t.io, &prepared, &deck, laneConfig(lanes));
        defer s.deinit();
        var ids: [jobs.len]requests.QueryId = undefined;
        _ = try s.append(&jobs, &ids);
        try s.runAll(.{ .max_parallel = 1, .quantum = .completion });
        try t.expectEqual(null, s.failure());
        for (s.rows.items(.executor)) |e| if (e) |x| {
            batched += x.peers.len;
        };
        for (ids, o) |id, *d| d.* = try arena.allocator().dupe(f64, (try s.operatingPoint(id)).?);
    }
    for (out[0], out[1]) |alone, laned| try t.expectEqualSlices(u64, @ptrCast(alone), @ptrCast(laned));
    return batched;
}

/// Ten `.ac` rows on variant rows, run with lanes on at `workers` quanta at
/// once. Fails when a row differs bitwise from its run alone; returns how
/// many peers the `.ac` rows grouped.
fn frameAcLanes(workers: u16) !usize {
    var lib = try Library.init(t.allocator);
    defer lib.deinit();
    var b = try Builder.init(t.allocator, &lib);
    const vin = try b.addNode();
    try b.addDevice(models.vsource, "", &.{ .dc = 2 }, &.{}, .{ vin, GROUND });
    var prev = vin;
    for (0..4) |_| {
        const mid = try b.addNode();
        try b.addDevice(models.resistor, "", &.{ .r = 1e3 }, &.{}, .{ prev, mid });
        try b.addDevice(models.capacitor, "", &.{ .c = 1e-9 }, &.{}, .{ mid, GROUND });
        try b.addDevice(models.diode, "", &.{ .is = 1e-14, .cjo = 1e-12 }, &.{}, .{ mid, GROUND });
        prev = mid;
    }
    var prepared = try b.compile();
    defer prepared.deinit();
    const drive = try t.allocator.alloc(f64, 2 * @as(usize, prepared.n));
    defer t.allocator.free(drive);
    @memset(drive, 0);
    drive[prev] = 1e-3;
    var deck = bareDeck(&.{ vin, prev }, &.{ "v(in)", "v(out)" });
    deck.ac_drive = drive;
    // Each row at its own temperature: ten operating points, ten sweeps.
    const temps = [_]f64{ -40, -20, 0, 20, 40, 60, 80, 100, 120, 140 };
    var jobs: [temps.len]requests.Query = undefined;
    for (&jobs, temps) |*j, temp| j.* = .{ .ac = .{ .sweep = .{ .f_start = 1e3, .f_stop = 1e9 }, .tol = .{ .temp_c = temp } } };
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var out: [2][jobs.len][]const f64 = undefined;
    var ac_batched: usize = 0;
    for ([_]bool{ false, true }, &out) |lanes, *o| {
        var s = Session.init(t.allocator, t.io, &prepared, &deck, laneConfig(lanes));
        defer s.deinit();
        var ids: [jobs.len]requests.QueryId = undefined;
        _ = try s.append(&jobs, &ids);
        try s.runAll(.{ .max_parallel = workers, .quantum = .completion });
        try t.expectEqual(null, s.failure());
        for (s.rows.items(.executor), s.rows.items(.job)) |e, j| if (e) |x| {
            if (s.jobs.items[j] == .ac) ac_batched += x.peers.len;
        };
        for (ids, o) |id, *d| d.* = try arena.allocator().dupe(f64, (try s.result(id)).data);
    }
    for (out[0], out[1]) |alone, laned| try t.expectEqualSlices(u64, @ptrCast(alone), @ptrCast(laned));
    return ac_batched;
}

/// Runs `.ac` on: 1 mA AC into a node with a 1 kOhm resistor, a second
/// resistor of `r2`, and two identical diodes, all to ground. With
/// `ac_value` the second resistor's card carries `ac=` that value. Caller
/// frees `data` with `t.allocator`.
fn frameAcRun(r2: f64, ac_value: ?f64) !AcRun {
    var lib = try Library.init(t.allocator);
    defer lib.deinit();
    var b = try Builder.init(t.allocator, &lib);
    const out = try b.addNode();
    try b.addDevice(models.resistor, "", &.{ .r = 1e3 }, &.{}, .{ out, GROUND });
    try b.addDevice(models.resistor, "", &.{ .r = r2 }, &.{}, .{ out, GROUND });
    try b.addDevice(models.diode, "", &.{ .is = 1e-14 }, &.{}, .{ GROUND, out });
    try b.addDevice(models.diode, "", &.{ .is = 1e-14 }, &.{}, .{ GROUND, out });
    var prepared = try b.compile();
    defer prepared.deinit();
    const drive = try t.allocator.alloc(f64, 2 * @as(usize, prepared.n));
    defer t.allocator.free(drive);
    @memset(drive, 0);
    drive[out] = 1e-3;
    var deck = bareDeck(&.{out}, &.{"v(out)"});
    deck.ac_drive = drive;
    const overrides = [_]core.AcOverride{.{ .type = builtin("resistor"), .index = 1, .param_name = "r", .value = ac_value orelse 0 }};
    if (ac_value != null) deck.ac_overrides = &overrides;
    var s = Session.init(t.allocator, t.io, &prepared, &deck, laneConfig(false));
    defer s.deinit();
    var ids: [1]requests.QueryId = undefined;
    _ = try s.append(&.{.{ .ac = .{ .sweep = .{ .f_start = 1e3, .f_stop = 1e6 } } }}, &ids);
    try s.runAll(.{ .quantum = .completion });
    try t.expectEqual(null, s.failure());
    const exec = s.rows.items(.executor)[@backingInt(ids[0])].?;
    var diodes_share: ?bool = null;
    for (exec.circuit.batches, exec.circuit.batch_types) |batch, ty| if (ty == builtin("diode")) {
        const l = try batch.hooks.param_layout.?(batch.ctx).unwrap();
        try t.expectEqual(@as(u32, 2), l.count);
        diodes_share = l.model_of[0] == l.model_of[1];
    };
    return .{ .data = try t.allocator.dupe(f64, (try s.result(ids[0])).data), .diodes_share = diodes_share orelse return error.TestUnexpectedResult };
}

// Oracle: the row counts. Two root rows were appended; the refused one
// never runs, so after the run no root row reads the template, and the
// only root query that ran was its last reader (7c198450: it then moves the
// template's device state instead of copying it).
test "frame D5: a refused root query leaves no reader counted, so the last root query moves the template" {
    const readers, const moved = try frameRefuse(true);
    try t.expectEqual(@as(u32, 0), readers);
    try t.expect(moved);
}

test "frame D5 control: without a refusal the last root query moves the template" {
    const readers, const moved = try frameRefuse(false);
    try t.expectEqual(@as(u32, 0), readers);
    try t.expect(moved);
}

// Oracle: `release`'s contract. A released query holds no executor, and
// its lane rows and unrequested OP have no id a caller could release.
test "frame D3: release of a split .mc frees its lane rows and its OP" {
    try t.expectEqual(@as(usize, 0), try frameRelease(4));
}

test "frame D3 control: release of an unsplit .mc frees it and its OP" {
    try t.expectEqual(@as(usize, 0), try frameRelease(1));
}

// Oracle: the leader's own error. Nobody cancelled the batch, so a lane it
// never ran cannot end as a cancel.
test "frame D4: a peer its batch never ran takes its leader's error, not a cancel" {
    var lib = try Library.init(t.allocator);
    defer lib.deinit();
    var b = try Builder.init(t.allocator, &lib);
    const vin = try b.addNode();
    try b.addDevice(models.vsource, "", &.{ .dc = 1 }, &.{}, .{ vin, GROUND });
    var prepared = try b.compile();
    defer prepared.deinit();
    const deck = bareDeck(&.{vin}, &.{"v(vin)"});
    var s = Session.init(t.allocator, t.io, &prepared, &deck, laneConfig(true));
    defer s.deinit();
    var ids: [2]requests.QueryId = undefined;
    _ = try s.append(&.{ .{ .op = .{} }, .{ .op = .{ .tol = .{ .temp_c = 85 } } } }, &ids);
    const leader_row: usize = @backingInt(ids[0]);
    const peer_row: usize = @backingInt(ids[1]);
    // The session's own grouping step: builds both executors, marks the peer running.
    const leader = s.lead(leader_row, &.{peer_row}) orelse return error.TestUnexpectedResult;
    // What `executeBatch` leaves when its leader returns early
    // (executor_lanes.zig, `outcomes` and the `try` before any lane runs):
    // the peer's outcome is still the initial `error.QueryCancelled`,
    // which `publishPeers` stores here.
    leader.peers[0].peer_failure = error.QueryCancelled;
    // The leader's quantum ended with the allocation failure, as `settle` records it.
    s.rows.items(.status)[leader_row] = .failed;
    s.rows.items(.failure)[leader_row] = error.OutOfMemory;
    s.settlePeers(leader_row);
    const peer = try s.info(ids[1]);
    try t.expectEqual(Status.failed, peer.status);
    try t.expectEqual(@as(?session_mod.Failure, error.OutOfMemory), peer.failure);
}

// Oracle: each row's run alone, bitwise (the lane contract). A row that
// starts warm and a row that starts cold cannot share a batch, which
// solves every lane from one start.
test "frame D1a: OP rows, warm then cold, equal their runs alone bitwise and do not share a batch" {
    try t.expectEqual(@as(usize, 0), try frameOpLanes(.{ null, 85 }, true));
}

test "frame D1b: OP rows, cold then warm, equal their runs alone bitwise and do not share a batch" {
    try t.expectEqual(@as(usize, 0), try frameOpLanes(.{ 85, null }, true));
}

test "frame D1 control: the same two rows with no warm point both start cold and share a batch" {
    try t.expectEqual(@as(usize, 1), try frameOpLanes(.{ null, 85 }, false));
}

// Oracle: each row's run alone, bitwise, and the grouping rule. An
// AC-family batch on the CPU runs its members one after another on one
// worker (measured: four `.step` points at `--jobs=4` took 10.8-15.3 s with
// `--lanes` against 5.1-6.3 s without, user/wall 0.96 against 2.5-2.9), so
// it may form only when there is one worker.
test "frame D6: with several workers AC-family rows do not group on the CPU" {
    try t.expectEqual(@as(usize, 0), try frameAcLanes(4));
}

test "frame D6 control: with one worker AC-family rows still group" {
    try t.expect(try frameAcLanes(1) > 0);
}

// Oracle: a metamorphic relation. At an operating point that does not
// depend on it (no source: every node at 0 V), a card with `ac=3k` gives
// the `.ac` rows of the same card built with r=3k. Then the sharing: an
// `ac=` on one resistor must leave the two identical diodes on one Model
// row, as a deck without `ac=` does.
test "frame D7: an ac= override reaches its instance alone and leaves other Model rows shared" {
    const reference = try frameAcRun(3e3, null);
    defer t.allocator.free(reference.data);
    const overridden = try frameAcRun(1e3, 3e3);
    defer t.allocator.free(overridden.data);
    const plain = try frameAcRun(1e3, null);
    defer t.allocator.free(plain.data);
    try t.expect(reference.diodes_share);
    try t.expect(plain.diodes_share);
    try t.expectEqual(reference.data.len, overridden.data.len);
    for (reference.data, overridden.data) |want, got| try t.expectApproxEqRel(want, got, 1e-12);
    // The override does something: the plain card's rows differ.
    try t.expect(!std.mem.eql(u8, std.mem.sliceAsBytes(plain.data), std.mem.sliceAsBytes(overridden.data)));
    try t.expect(overridden.diodes_share);
}
