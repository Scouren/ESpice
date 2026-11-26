//! Regression tests of the periodic kinds' `run` entries on built circuits.
//! In: small RC and resistor circuits from `Builder`, a `RunCtx` over each.
//! Out: pass or fail against the sibling kind (`.pss` refuses a digital
//! device type; `.pnoise` flags an unconverged orbit), the one-tone path
//! (a ground output has no transfer), and a metamorphic relation (harmonic
//! balance capped at one Newton iteration converges only from a seed that
//! is already the solution).
//! Cites: none.
//!
//! Contents: tests only.

test "every kind that shoots or balances refuses a digital device type" {
    // Oracle: the sibling kind. `.pss` refuses this circuit (the control
    // line below), and `Circuit.refuseDigital` states the reason for every
    // analysis that rewinds time. Confirmed red in the build lane on
    // 2026-11-15 (request pss-analysis): six kinds published rows.
    const std = @import("std");
    const analysis = @import("../types.zig");
    const Builder = @import("builder").Builder;
    const Library = @import("device").Library;
    const models = @import("models");
    const pac = @import("../pss/pac.zig");
    const pnoise = @import("../pss/pnoise.zig");
    const hb_lptv = @import("../pss/hb_lptv.zig");
    const T = struct {
        fn refused(r: anytype, name: []const u8) bool {
            if (r) |_| {
                @import("std").debug.print("D3 {s}: accepted, rows published\n", .{name});
                return false;
            } else |err| {
                const any: anyerror = err;
                @import("std").debug.print("D3 {s}: {s}\n", .{ name, @errorName(any) });
                return any == error.DigitalDeviceUnsupported;
            }
        }
    };
    const a = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    var lib = try Library.init(a);
    defer lib.deinit();
    var b = try Builder.init(a, &lib);
    const vin = try b.addNode();
    const out = try b.addNode();
    try b.addDevice(models.vsource, "", &.{ .dc = 0, .waveform = 2, .sin_vo = 0, .sin_va = 1, .sin_freq = 1e3 }, &.{}, .{ vin, analysis.GROUND });
    try b.addDevice(models.resistor, "", &.{ .r = 1e3 }, &.{}, .{ vin, out });
    try b.addDevice(models.capacitor, "", &.{ .c = 1e-7 }, &.{}, .{ out, analysis.GROUND });
    var prepared = try b.compile();
    defer prepared.deinit();
    var ckt = try analysis.Circuit.instantiate(&prepared, a);
    defer ckt.deinit();
    try ckt.computeBaseline();
    const x_op = try a.alloc(f64, ckt.n);
    defer a.free(x_op);
    @memset(x_op, 0);
    ckt.batches[0].digital = true;
    const ctx: analysis.RunCtx = .{ .circuit = &ckt, .x_op = x_op, .probes = &.{out}, .source_node = vin, .source_branch = 0, .allocator = arena.allocator(), .scratch_allocator = a };
    // Control: .pss refuses.
    try std.testing.expect(T.refused(@import("../pss/pss.zig").run(&ctx, .{ .period = 1e-3 }), "pss (control)"));
    const pac_opts: pac.Options = .{ .f_lo = 1e3, .out_node = out, .sweep = .{ .f_start = 10, .f_stop = 100, .points = 1 } };
    const pn_opts: pnoise.Options = .{ .out_node = out, .sweep = .{ .f_start = 10, .f_stop = 100, .points = 1 }, .f_fundamental = 1e3 };
    const hb_opts: hb_lptv.Ac.Options = .{ .f0 = 1e3, .n_harmonics = 3, .n_sidebands = 3, .out_node = out, .sweep = .{ .f_start = 10, .f_stop = 100, .points = 1 } };
    var n_refused: usize = 0;
    n_refused += @intFromBool(T.refused(pac.run(&ctx, pac_opts), "pac"));
    n_refused += @intFromBool(T.refused(@import("../pss/pxf.zig").run(&ctx, pac_opts), "pxf"));
    n_refused += @intFromBool(T.refused(pnoise.run(&ctx, pn_opts), "pnoise"));
    n_refused += @intFromBool(T.refused(hb_lptv.Ac.run(&ctx, hb_opts), "hbac"));
    n_refused += @intFromBool(T.refused(hb_lptv.Xf.run(&ctx, hb_opts), "hbxf"));
    n_refused += @intFromBool(T.refused(hb_lptv.Noise.run(&ctx, hb_opts), "hbnoise"));
    try std.testing.expectEqual(@as(usize, 6), n_refused);
}

test ".hblin and .phasenoise refuse a digital device type" {
    // Oracle: as the test above (`.pss` is the control).
    const std = @import("std");
    const analysis = @import("../types.zig");
    const Builder = @import("builder").Builder;
    const Library = @import("device").Library;
    const models = @import("models");
    const hb_lptv = @import("../pss/hb_lptv.zig");
    const phasenoise = @import("../pss/phasenoise.zig");
    const a = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    var lib = try Library.init(a);
    defer lib.deinit();
    var b = try Builder.init(a, &lib);
    const vin = try b.addNode();
    const out = try b.addNode();
    try b.addDevice(models.vsource, "", &.{ .dc = 0, .waveform = 2, .sin_vo = 0, .sin_va = 1, .sin_freq = 1e3 }, &.{}, .{ vin, analysis.GROUND });
    try b.addDevice(models.resistor, "", &.{ .r = 1e3 }, &.{}, .{ vin, out });
    try b.addDevice(models.capacitor, "", &.{ .c = 1e-7 }, &.{}, .{ out, analysis.GROUND });
    var prepared = try b.compile();
    defer prepared.deinit();
    var ckt = try analysis.Circuit.instantiate(&prepared, a);
    defer ckt.deinit();
    try ckt.computeBaseline();
    const x_op = try a.alloc(f64, ckt.n);
    defer a.free(x_op);
    @memset(x_op, 0);
    ckt.batches[0].digital = true;
    const ctx: analysis.RunCtx = .{ .circuit = &ckt, .x_op = x_op, .probes = &.{out}, .source_node = vin, .source_branch = 0, .allocator = arena.allocator(), .scratch_allocator = a };
    try std.testing.expectError(error.DigitalDeviceUnsupported, @import("../pss/pss.zig").run(&ctx, .{ .period = 1e-3 }));
    const lin_opts: hb_lptv.Lin.Options = .{ .f0 = 1e3, .n_harmonics = 3, .n_sidebands = 3, .sweep = .{ .f_start = 10, .f_stop = 100, .points = 1 }, .ports = &.{} };
    const pn_opts: phasenoise.Options = .{ .f0 = 1e3, .osc_node = out, .sweep = .{ .f_start = 10, .f_stop = 100, .points = 1 } };
    var n_refused: usize = 0;
    if (hb_lptv.Lin.run(&ctx, lin_opts)) |_| {
        std.debug.print("D3 hblin: accepted, rows published\n", .{});
    } else |err| {
        const any: anyerror = err;
        std.debug.print("D3 hblin: {s}\n", .{@errorName(any)});
        n_refused += @intFromBool(any == error.DigitalDeviceUnsupported);
    }
    if (phasenoise.run(&ctx, pn_opts)) |_| {
        std.debug.print("D3 phasenoise: accepted, rows published\n", .{});
    } else |err| {
        const any: anyerror = err;
        std.debug.print("D3 phasenoise: {s}\n", .{@errorName(any)});
        n_refused += @intFromBool(any == error.DigitalDeviceUnsupported);
    }
    try std.testing.expectEqual(@as(usize, 2), n_refused);
}

test "a ground output gives zero transfers on the multi-tone .hbxf path too" {
    // Oracle: the one-tone path of the same query (the control below),
    // whose `outputDrive` never drives the ground row. Confirmed red in the
    // build lane on 2026-11-15 (request pss-analysis): 34 nonzero values.
    const std = @import("std");
    const analysis = @import("../types.zig");
    const Builder = @import("builder").Builder;
    const Library = @import("device").Library;
    const models = @import("models");
    const Xf = @import("../pss/hb_lptv.zig").Xf;
    const a = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    var lib = try Library.init(a);
    defer lib.deinit();
    var b = try Builder.init(a, &lib);
    const vin = try b.addNode();
    const out = try b.addNode();
    try b.addDevice(models.vsource, "", &.{ .dc = 0, .waveform = 2, .sin_vo = 0, .sin_va = 1, .sin_freq = 1e3 }, &.{}, .{ vin, analysis.GROUND });
    try b.addDevice(models.resistor, "", &.{ .r = 1e3 }, &.{}, .{ vin, out });
    try b.addDevice(models.capacitor, "", &.{ .c = 1e-7 }, &.{}, .{ out, analysis.GROUND });
    var prepared = try b.compile();
    defer prepared.deinit();
    var ckt = try analysis.Circuit.instantiate(&prepared, a);
    defer ckt.deinit();
    try ckt.computeBaseline();
    const x_op = try a.alloc(f64, ckt.n);
    defer a.free(x_op);
    @memset(x_op, 0);
    const ctx: analysis.RunCtx = .{ .circuit = &ckt, .x_op = x_op, .probes = &.{out}, .source_node = vin, .source_branch = 0, .allocator = arena.allocator(), .scratch_allocator = a };
    // Control: one tone, output at ground: every transfer is zero.
    const one = try Xf.run(&ctx, .{ .f0 = 1e3, .n_harmonics = 1, .n_sidebands = 1, .out_node = analysis.GROUND, .sweep = .{ .f_start = 10, .f_stop = 100, .points = 1 } });
    var one_nonzero: usize = 0;
    for (one.data, 0..) |v, i| {
        if (i % (2 * one.varnames.len) >= 2 and v != 0) one_nonzero += 1;
    }
    try std.testing.expectEqual(@as(usize, 0), one_nonzero);
    // Under test: the same query with a second tone goes to mhb_lptv.transfer.
    const two = try Xf.run(&ctx, .{ .f0 = 1e3, .n_harmonics = 1, .n_sidebands = 1, .out_node = analysis.GROUND, .sweep = .{ .f_start = 10, .f_stop = 100, .points = 1 }, .extra_tones = &.{1.3e3}, .extra_harmonics = &.{1} });
    var two_nonzero: usize = 0;
    for (two.data, 0..) |v, i| {
        const j = i % (2 * two.varnames.len);
        if (j >= 2 and v != 0) {
            if (two_nonzero < 4) std.debug.print("D7 nonzero {s} [{s}] = {e}\n", .{ two.varnames[j / 2], if (j % 2 == 0) "re" else "im", v });
            two_nonzero += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 0), two_nonzero);
}

test ".pac and .pxf name an unconverged orbit in the plot name, as .pnoise does" {
    // Oracle: the sibling kind. On the same failed shooting `.pnoise` names
    // its plot "Periodic Noise Analysis (PSS not converged)" and `.pss`
    // prints a warning (deck-confirmed 2026-11-15: `.options dv=1u` caps
    // every Newton update at 1 uV, so no period step converges).
    const std = @import("std");
    const analysis = @import("../types.zig");
    const Builder = @import("builder").Builder;
    const Library = @import("device").Library;
    const models = @import("models");
    const pac = @import("../pss/pac.zig");
    const pxf = @import("../pss/pxf.zig");
    const pnoise = @import("../pss/pnoise.zig");
    const a = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    var lib = try Library.init(a);
    defer lib.deinit();
    var b = try Builder.init(a, &lib);
    const vin = try b.addNode();
    const out = try b.addNode();
    try b.addDevice(models.vsource, "", &.{ .dc = 0, .waveform = 2, .sin_vo = 0, .sin_va = 1, .sin_freq = 1e3 }, &.{}, .{ vin, analysis.GROUND });
    try b.addDevice(models.resistor, "", &.{ .r = 1e3 }, &.{}, .{ vin, out });
    try b.addDevice(models.capacitor, "", &.{ .c = 1e-7 }, &.{}, .{ out, analysis.GROUND });
    var prepared = try b.compile();
    defer prepared.deinit();
    var ckt = try analysis.Circuit.instantiate(&prepared, a);
    defer ckt.deinit();
    try ckt.computeBaseline();
    const x_op = try a.alloc(f64, ckt.n);
    defer a.free(x_op);
    @memset(x_op, 0);
    const ctx: analysis.RunCtx = .{ .circuit = &ckt, .x_op = x_op, .probes = &.{out}, .source_node = vin, .source_branch = 0, .allocator = arena.allocator(), .scratch_allocator = a };
    var good: pac.Options = .{ .f_lo = 1e3, .out_node = out, .sweep = .{ .f_start = 10, .f_stop = 100, .points = 1 } };
    // Control: a shooting that converges keeps the plain names.
    try std.testing.expectEqualStrings("Periodic AC Analysis", (try pac.run(&ctx, good)).plotname);
    try std.testing.expectEqualStrings("Periodic Transfer Function Analysis", (try pxf.run(&ctx, good)).plotname);
    // Under test: the same queries with every Newton update capped at 1 uV.
    good.tol.dv = 1e-6;
    const pn = try pnoise.run(&ctx, .{ .tol = good.tol, .out_node = out, .sweep = good.sweep, .f_fundamental = 1e3 });
    try std.testing.expectEqualStrings("Periodic Noise Analysis (PSS not converged)", pn.plotname);
    const ac = try pac.run(&ctx, good);
    const xf = try pxf.run(&ctx, good);
    std.debug.print("D2 pac plot: {s}\nD2 pxf plot: {s}\n", .{ ac.plotname, xf.plotname });
    try std.testing.expect(std.mem.endsWith(u8, ac.plotname, "(PSS not converged)"));
    try std.testing.expect(std.mem.endsWith(u8, xf.plotname, "(PSS not converged)"));
}

test "driven harmonic balance starts from the operating point the session solved" {
    // Oracle: a metamorphic relation. On a circuit with DC sources only the
    // DC point is the harmonic-balance solution, so with `max_iter = 1` the
    // solve converges from that seed and from no other. A context whose
    // `x_op` is moved off the DC point must therefore fail, on the dense
    // path (4 unknowns) and on the GMRES path (16 unknowns). Before the fix
    // the solve ignored `x_op` and both moved contexts converged.
    const std = @import("std");
    const analysis = @import("../types.zig");
    const converger = @import("solver").converger;
    const Builder = @import("builder").Builder;
    const Library = @import("device").Library;
    const models = @import("models");
    const hb = @import("../pss/hb.zig");
    const a = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    for ([_]usize{ 1, 13 }) |stages| {
        var lib = try Library.init(a);
        defer lib.deinit();
        var b = try Builder.init(a, &lib);
        const vin = try b.addNode();
        try b.addDevice(models.vsource, "", &.{ .dc = 1 }, &.{}, .{ vin, analysis.GROUND });
        var prev = vin;
        for (0..stages) |_| {
            const node = try b.addNode();
            try b.addDevice(models.resistor, "", &.{ .r = 1e3 }, &.{}, .{ prev, node });
            try b.addDevice(models.resistor, "", &.{ .r = 1e3 }, &.{}, .{ node, analysis.GROUND });
            prev = node;
        }
        var prepared = try b.compile();
        defer prepared.deinit();
        var ckt = try analysis.Circuit.instantiate(&prepared, a);
        defer ckt.deinit();
        try ckt.computeBaseline();
        const x_op = try a.alloc(f64, ckt.n);
        defer a.free(x_op);
        @memset(x_op, 0);
        const ws = try ckt.workspace();
        ckt.setSimState(.{ .kind = .dc });
        _ = try converger.run(&ckt, ws, x_op, 0, .{}, analysis.EvalHook{});
        const ctx: analysis.RunCtx = .{ .circuit = &ckt, .x_op = x_op, .probes = &.{prev}, .source_node = vin, .source_branch = 0, .allocator = arena.allocator(), .scratch_allocator = a };
        const opts: hb.Options = .{ .f0 = 1e3, .n_harmonics = 1, .max_iter = 1 };
        // Control: from the DC point the capped solve converges.
        _ = try hb.run(&ctx, opts);
        // Under test: the same context with the last node moved by 0.1 V.
        x_op[prev] += 0.1;
        if (hb.run(&ctx, opts)) |_| {
            std.debug.print("D4 {d} stages: converged from a moved operating point\n", .{stages});
            return error.TestUnexpectedResult;
        } else |err| try std.testing.expectEqual(@as(anyerror, error.HbDidNotConverge), @as(anyerror, err));
    }
}
