//! A deck in the ESPice language run from disk through the real
//! `Jobs.prepare` path (`Problem.init` with a file source): its header
//! detected and lowered before `.alter` runs split, an `.include` of a
//! legacy file, a `.hdl` Verilog-A module instance, and a legacy deck that
//! includes a file in the language (source.zig's hook). And a deck in the
//! language with no header run through the reader and the elaborator
//! (`Options.language`, `Jobs.prepareLanguage`).
//! Oracle: the legacy reader as reference implementation. Each deck has a
//! legacy twin written by hand from the spec's Legacy entries; both run,
//! and every query's columns and points, and the printed `.meas` text,
//! are the same (values by `==`; the two read to the same cards; through
//! the elaborator, to the same circuit and deck).

const std = @import("std");
const api = @import("espice");
const t = std.testing;

/// A Verilog-A resistor whose ports are declared `(p, n)`.
const va_r =
    \\`include "disciplines.vams"
    \\module va_r(p, n);
    \\    inout p, n;
    \\    electrical p, n;
    \\    parameter real r = 1.0 from (0:inf);
    \\    analog I(p, n) <+ V(p, n) / r;
    \\endmodule
    \\
;

/// Two equal resistors, in each dialect.
const cells_legacy = "* legacy cells\n.subckt div2 a b g\nR1 a b 1k\nR2 b g 1k\n.ends\n";
const cells_new =
    \\.espice 1
    \\.subckt div2 (a b g) {
    \\    R1 (a b) resistor 1kOhm
    \\    R2 (n=g p=b) resistor 1kOhm
    \\}
    \\
;

const top_new =
    \\.espice 1
    \\.title "lang deck"
    \\.include "cells.sp"
    \\.hdl "va_r.va"
    \\.param rl = 1kOhm
    \\V1    (in 0)              vsource 1V
    \\X1    (a=in b=mid g=0)    div2
    \\N1    (mid 0)             va_r r=2k
    \\Rload (mid 0)             resistor rl
    \\.op
    \\.dc V1=lin(0, 1V, step=0.5V)
    \\.meas dc vm = find(v(mid), at=1)
    \\.alter {
    \\    .param rl = 2kOhm
    \\}
    \\
;

const top_legacy =
    \\lang deck
    \\.include "cells.sp"
    \\.hdl "va_r.va"
    \\.param rl=1k
    \\V1 in 0 DC 1
    \\X1 in mid 0 div2
    \\N1 mid 0 va_r r=2k
    \\Rload mid 0 {rl}
    \\.op
    \\.dc V1 0 1 0.5
    \\.meas dc vm find v(mid) at=1
    \\.alter
    \\.param rl=2k
    \\.end
    \\
;

/// A legacy deck reading its cells from a file; `{s}` names the file.
const reverse = "legacy includes {s}\n.include \"{s}\"\nV1 in 0 1\nX1 in mid 0 div2\n.op\n.end\n";

/// tests/lang/examples/divider.esp, the twin of docs/examples/divider.sp.
const divider_esp = ".title \"Voltage divider\"\n// A 10 V source across 1k over 3k.\nV1 (in 0)  vsource  dc=10V\nR1 (in out) resistor r=1k\nR2 (out 0)  resistor r=3k\n.op\n";

/// tests/lang/examples/sources.esp, the twin of docs/examples/sources.sp.
const sources_esp = ".title \"Independent source waveforms\"\n// Each source drives its own 1k load, so every node shows its waveform.\nVP (p 0) vsource wave=pulse(0, 1V, td=1ms, tr=0.1ms, tf=0.1ms, pw=2ms, per=5ms)\nVS (s 0) vsource wave=sin(0.5V, 0.5V, freq=1kHz)\nVW (w 0) vsource wave=pwl(points=[(0, 0), (1ms, 1V), (3ms, 1V), (4ms, 0)])\nVE (e 0) vsource wave=exp(0, 1V, td1=1ms, tau1=0.5ms, td2=3ms, tau2=0.5ms)\nIC (0 c) isource dc=1mA\nRP (p 0) resistor r=1k\nRS (s 0) resistor r=1k\nRW (w 0) resistor r=1k\nRE (e 0) resistor r=1k\nRC (c 0) resistor r=1k\n.tran stop=5ms step=10us\n";

/// Every source and controlled source the elaborator reads, a current
/// source with `m=`, an inductor and a capacitor, in each language
/// (src/frontend/tests/elab_agree.zig, which compares what they prepare).
const flat_sp = "flat\nV1 a 0 DC 2\nI1 0 b 1m m=2\nR1 a b 1k\nR2 b 0 2k\nL1 b c 1u\nR3 c 0 1k\nC1 c 0 1n\nE1 e 0 b 0 3\nRE e 0 1k\nG1 0 g b 0 1m\nRG g 0 1k\n.op\n.end\n";
const flat_esp = ".title \"flat\"\nV1 (a 0) vsource dc=2V\nI1 (0 b) isource dc=1mA m=2\nR1 (a b) resistor r=1k\nR2 (b 0) resistor r=2k\nL1 (b c) inductor l=1uH\nR3 (c 0) resistor r=1k\nC1 (c 0) capacitor c=1nF\nE1 (e 0 b 0) vcvs gain=3\nRE (e 0) resistor r=1k\nG1 (0 g b 0) vccs gm=1mS\nRG (g 0) resistor r=1k\n.op\n";

/// The tolerances every model operating point below runs at: Newton's
/// last step is below `vntol + reltol·|V|`, and the error left after a
/// quadratic step is of the order of its square.
const tight = ".option reltol=1e-9 abstol=1e-15 vntol=1e-12\n";

// ---- private ----

fn run(source: api.Source, language: bool) !*api.Problem {
    const p = try api.Problem.init(t.allocator, t.io, .{ .source = source, .language = language });
    errdefer p.deinit();
    try p.run_all();
    return p;
}

/// Runs the decks `new`, through the elaborator when `language`, and
/// `legacy`, `queries` queries each (the `.alter` runs' included); every
/// query and measure agrees.
fn expectTwins(new: api.Source, language: bool, legacy: api.Source, queries: u32) !void {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const want = try run(legacy, false);
    defer want.deinit();
    const got = try run(new, language);
    defer got.deinit();
    try t.expectEqual(queries, want.query_count());
    try t.expectEqual(want.query_count(), got.query_count());
    for (0..want.query_count()) |i| {
        const id: api.QueryId = @fromBackingInt(@intCast(i));
        try t.expectEqual((try want.query_info(id)).kind, (try got.query_info(id)).kind);
        const w = try want.result(id);
        const g = try got.result(id);
        try t.expectEqual(w.npoints, g.npoints);
        try t.expectEqual(w.varnames.len, g.varnames.len);
        for (w.varnames, g.varnames) |wn, gn| try t.expectEqualStrings(wn, gn);
        try t.expectEqualSlices(f64, w.data, g.data);
    }
    try t.expectEqualStrings(try measures(arena.allocator(), want), try measures(arena.allocator(), got));
}

fn measures(a: std.mem.Allocator, p: *api.Problem) ![]const u8 {
    var text: std.Io.Writer.Allocating = .init(a);
    var errors: std.Io.Writer.Allocating = .init(a);
    try p.print_measures(&text.writer, &errors.writer);
    try t.expectEqualStrings("", errors.written());
    return text.written();
}

/// Runs `deck` through the elaborator at its operating point, and
/// compares each named column with its value, relative `rel`.
fn expectOp(deck: []const u8, origin: []const u8, want: []const struct { []const u8, f64 }, rel: f64) !void {
    const p = try run(.{ .bytes = .{ .data = deck, .origin = origin } }, true);
    defer p.deinit();
    const r = try p.result(@fromBackingInt(0));
    try t.expectEqual(1, r.npoints);
    for (want) |w| try t.expectApproxEqRel(w[1], try column(r, w[0]), rel);
}

/// The operating point's value of column `name` of `r`.
fn column(r: anytype, name: []const u8) !f64 {
    for (r.varnames, 0..) |n, k| {
        if (std.mem.eql(u8, n, name)) return r.data[k];
    }
    return error.NoColumn;
}

/// The operating point's value of column `name` of `deck`, run through
/// the elaborator.
fn opValue(deck: []const u8, name: []const u8) !f64 {
    const p = try run(.{ .bytes = .{ .data = deck, .origin = "m.esp" } }, true);
    defer p.deinit();
    return column(try p.result(@fromBackingInt(0)), name);
}

test "a deck in the language runs from disk as its legacy twin: an include, a module, .alter, and the reverse include" {
    const io = t.io;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const dir = try a.print(".zig-cache/tmp/{s}/", .{tmp.sub_path});
    for ([_][2][]const u8{
        .{ "va_r.va", va_r },                                                  .{ "cells.sp", cells_legacy },
        .{ "cells_new.sp", cells_new },                                        .{ "top.sp", top_new },
        .{ "twin.sp", top_legacy },                                            .{ "rev.sp", try a.print(reverse, .{ "cells_new.sp", "cells_new.sp" }) },
        .{ "rev_twin.sp", try a.print(reverse, .{ "cells.sp", "cells.sp" }) },
    }) |file| try tmp.dir.writeFile(io, .{ .sub_path = file[0], .data = file[1] });
    try expectTwins(.{ .file = try std.mem.concat(a, u8, &.{ dir, "top.sp" }) }, false, .{ .file = try std.mem.concat(a, u8, &.{ dir, "twin.sp" }) }, 4);
    try expectTwins(.{ .file = try std.mem.concat(a, u8, &.{ dir, "rev.sp" }) }, false, .{ .file = try std.mem.concat(a, u8, &.{ dir, "rev_twin.sp" }) }, 1);
}

test "a deck in the language that does not lower fails Problem.init with ParseError" {
    const io = t.io;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    try tmp.dir.writeFile(io, .{ .sub_path = "bad.sp", .data = ".espice 1\nR1 (a 0) resistor 1M\n.tran stop=1V step=1ns\n" });
    const path = try arena.allocator().print(".zig-cache/tmp/{s}/bad.sp", .{tmp.sub_path});
    try t.expectError(error.ParseError, api.Problem.init(t.allocator, t.io, .{ .source = .{ .file = path } }));
}

test "the docs twin divider and a deck of every source the elaborator reads run through it as their legacy twins" {
    // Oracle: the legacy path: the operating point's columns and names,
    // and its values equal by `==` (so -0 and +0 count as one). The
    // divider's legacy twin is read from docs/examples/divider.sp.
    try expectTwins(.{ .bytes = .{ .data = divider_esp, .origin = "divider.esp" } }, true, .{ .file = "docs/examples/divider.sp" }, 1);
    try expectTwins(.{ .bytes = .{ .data = flat_esp, .origin = "flat.esp" } }, true, .{ .bytes = .{ .data = flat_sp, .origin = "flat.sp" } }, 1);
}

test "the docs twin sources runs through the elaborator as its legacy twin: a transient of four waves" {
    // Oracle: the legacy path: the transient's columns, names and every
    // point, values equal by `==`; the legacy twin is read from
    // docs/examples/sources.sp. Two queries: the transient and the
    // operating point it starts from (`Problem.query_count` counts the
    // prerequisites, src/espice/Problem.zig:557).
    try expectTwins(.{ .bytes = .{ .data = sources_esp, .origin = "sources.esp" } }, true, .{ .file = "docs/examples/sources.sp" }, 2);
}

test "a sin before its td holds its value there, vo + va sin(phase), from the operating point on" {
    // Oracle: language.md "Waveforms" (sin: until `td` its value there,
    // `vo` + `va`·sin(`phase`)) by hand: 0.5 + 1·sin(90 deg) = 1.5 at every
    // point before td = 1ms, the operating point at t = 0 among them.
    const deck = "V1 (a 0) vsource wave=sin(0.5V, 1V, freq=1kHz, td=1ms, phase=90deg)\nR1 (a 0) resistor r=1k\n.tran stop=2ms step=10us\n";
    const p = try run(.{ .bytes = .{ .data = deck, .origin = "sin.esp" } }, true);
    defer p.deinit();
    var before: usize = 0;
    for (0..p.query_count()) |q| {
        const r = try p.result(@fromBackingInt(@intCast(q)));
        if (r.varnames.len == 0 or !std.mem.eql(u8, r.varnames[0], "time")) continue;
        const col = for (r.varnames, 0..) |n, k| {
            if (std.mem.eql(u8, n, "v(a)")) break k;
        } else return error.NoColumn;
        for (0..r.npoints) |i| if (r.data[i * r.varnames.len] < 1e-3) {
            before += 1;
            try t.expectApproxEqRel(1.5, r.data[i * r.varnames.len + col], 1e-12);
        };
    }
    try t.expect(before >= 2);
}

test "a cccs, a ccvs, a laplace, a pole and a delay filter at the operating point: the values the guide and the models give" {
    // Oracle: by hand, from language.md "Primitives" and "Behavioural
    // sources" and the model equations (cccs.va `I(p,n) <+ gain*I(ctrl)`,
    // ccvs.va `V(out) <+ gain*I(sense)`, vcvs_laplace.va H(0) = num0/den0,
    // vccs_delay.va's static `I(p,n) <+ gain*V(cp,cn)`), with ngspice's
    // sign: a source's current is the one into its p through it. V1 drives
    // 2k, so I(V1) = -0.5 mA and v(b) = 0.5 V; F1 pushes 2 I(V1) from c
    // to 0, so v(c) = 1 V over R3; v(d) = 500 I(V1) = -0.25 V; v(g) =
    // (3/2) v(b) = 0.75 V; P1's pole 2/(s + 1000) has the DC gain 2/1000
    // (language.md `pole`), v(q) = 0.001 V; G1 draws v(b) = 0.5 A from h,
    // v(h) = -0.5 V over 1 Ohm. A pole runs on the laplace device: no
    // legacy twin binds the same device, so this hand value is its
    // oracle. A linear circuit: the tolerance is the solve's rounding.
    const deck =
        \\V1 (a 0) vsource dc=1V
        \\R1 (a b) resistor r=1k
        \\R2 (b 0) resistor r=1k
        \\F1 (c 0) cccs gain=2 probe=V1
        \\R3 (c 0) resistor r=1k
        \\H1 (d 0) ccvs r=500Ohm probe=V1
        \\R4 (d 0) resistor r=1k
        \\E1 (g 0) bsource v=laplace(v(b), num=[3], den=[2, 1ms])
        \\R7 (g 0) resistor r=1k
        \\P1 (q 0) bsource v=pole(v(b), 2, poles=[(1k, 0)])
        \\R9 (q 0) resistor r=1k
        \\G1 (h 0) bsource i=delay(v(b), td=1ns)
        \\R8 (h 0) resistor r=1Ohm
        \\.op
        \\
    ;
    const p = try run(.{ .bytes = .{ .data = deck, .origin = "refs.esp" } }, true);
    defer p.deinit();
    const r = try p.result(@fromBackingInt(0));
    try t.expectEqual(1, r.npoints);
    const want = [_]struct { []const u8, f64 }{ .{ "v(b)", 0.5 }, .{ "v(c)", 1 }, .{ "v(d)", -0.25 }, .{ "v(g)", 0.75 }, .{ "v(q)", 0.001 }, .{ "v(h)", -0.5 } };
    for (want) |w| {
        const col = for (r.varnames, 0..) |n, k| {
            if (std.mem.eql(u8, n, w[0])) break k;
        } else return error.NoColumn;
        try t.expectApproxEqRel(w[1], r.data[col], 1e-9);
    }
}

test "a port source into a matched load at the operating point: its z0 in series, the node behind it at the source's value" {
    // Oracle: by hand, from language.md "Sources" (`z0` in series with the
    // source in every analysis; the node `<source>#res` behind it). V1,
    // 1 V behind 50 Ohm into R1 = 50 Ohm, is a divider: v(a) = 0.5 V and
    // i(v1) = -10 mA (ngspice's sign: the current into p through the
    // source); v(v1#res) is the source's 1 V. V1 and R1 alone are also
    // in tests/conformance/tests/netlist/op/source_portnum_z0.sp, whose
    // ngspice 44.2 run gives the same v(a) and i(v1) (provenance in its
    // expected.json). VP has no reference run; by hand only: 1 V behind
    // 1 kOhm into R2 = 3 kOhm, v(b) = 3k/(1k + 3k) = 0.75 V, i(vp) =
    // -1 V/4 kOhm = -0.25 mA, v(vp#res) = 1 V. A linear circuit: the
    // tolerance is the solve's rounding.
    const deck =
        \\V1 (a 0) vsource dc=1V port=1 z0=50Ohm
        \\R1 (a 0) resistor r=50Ohm
        \\VP (b 0) vsource dc=1V port=2 z0=1kOhm
        \\R2 (b 0) resistor r=3kOhm
        \\.op
        \\
    ;
    const p = try run(.{ .bytes = .{ .data = deck, .origin = "ports.esp" } }, true);
    defer p.deinit();
    const r = try p.result(@fromBackingInt(0));
    try t.expectEqual(1, r.npoints);
    const want = [_]struct { []const u8, f64 }{ .{ "v(a)", 0.5 }, .{ "v(v1#res)", 1 }, .{ "i(v1)", -0.01 }, .{ "v(b)", 0.75 }, .{ "v(vp#res)", 1 }, .{ "i(vp)", -0.00025 } };
    for (want) |w| {
        const col = for (r.varnames, 0..) |n, k| {
            if (std.mem.eql(u8, n, w[0])) break k;
        } else return error.NoColumn;
        try t.expectApproxEqRel(w[1], r.data[col], 1e-9);
    }
}

test "the docs twin controlled at the operating point: the four controlled sources and a B source give the guide's values" {
    // Oracle: by hand (language.md "Primitives", "Behavioural sources";
    // spec E6b2-tapes.md section 6, step 4). V1 sets v(in) = 2. E1: v(e) =
    // 3·2 = 6. G1 (0 g in 0) 1 mS pushes 2 mA into g: v(g) = 2. Vsense is
    // 0 V: v(sense) = 2, its current 2/2k = 1 mA into its + terminal
    // (ngspice's sign). F1, gain 2: 2 mA into f, v(f) = 2. H1: v(h) =
    // 500·1 mA = 0.5. B1: v(b) = 2·2/4 = 1 (div's 1e-32 leaves 4.0 in
    // f64). The one nonlinear unknown is v(b), v(in) fixed: the second
    // Newton iterate is exact, so 1e-9 relative is the solve's rounding.
    // tests/lang/examples/controlled.esp, byte for byte.
    const deck =
        \\.title "The four controlled sources and a B source"
        \\V1 (in 0) vsource  dc=2V
        \\R1 (in 0) resistor r=1k
        \\// vcvs: v(e) = 3 * v(in)
        \\E1 (e 0 in 0) vcvs gain=3
        \\RE (e 0)      resistor r=1k
        \\// vccs: 1 mA/V from in, pushed into node g
        \\G1 (0 g in 0) vccs gm=1mS
        \\RG (g 0)      resistor r=1k
        \\// The current through Vsense sets F1 (cccs) and H1 (ccvs)
        \\Vsense (in sense) vsource dc=0
        \\RS (sense 0) resistor r=2k
        \\F1 (0 f)     cccs gain=2 probe=Vsense
        \\RF (f 0)     resistor r=1k
        \\H1 (h 0)     ccvs r=500Ohm probe=Vsense
        \\RH (h 0)     resistor r=1k
        \\// Behavioural source: any expression of node voltages
        \\B1 (b 0) bsource v=v(in)*v(in)/4
        \\RB (b 0) resistor r=1k
        \\.op
        \\
    ;
    const p = try run(.{ .bytes = .{ .data = deck, .origin = "controlled.esp" } }, true);
    defer p.deinit();
    const r = try p.result(@fromBackingInt(0));
    try t.expectEqual(1, r.npoints);
    const want = [_]struct { []const u8, f64 }{ .{ "v(in)", 2 }, .{ "v(e)", 6 }, .{ "v(g)", 2 }, .{ "v(sense)", 2 }, .{ "i(vsense)", 0.001 }, .{ "v(f)", 2 }, .{ "v(h)", 0.5 }, .{ "v(b)", 1 } };
    for (want) |w| {
        const col = for (r.varnames, 0..) |n, k| {
            if (std.mem.eql(u8, n, w[0])) break k;
        } else return error.NoColumn;
        try t.expectApproxEqRel(w[1], r.data[col], 1e-9);
    }
}

test "the language path refuses what it does not read yet: a live parameter, a statement" {
    // Oracle: Options.language's doc and Elaborated.unread, by hand.
    try t.expectError(error.NotElaborated, api.Problem.init(t.allocator, t.io, .{ .source = .{ .bytes = .{ .data = divider_esp, .origin = "d.esp" } }, .language = true, .live_params = &.{"r"} }));
    try t.expectError(error.NotElaborated, api.Problem.init(t.allocator, t.io, .{ .source = .{ .bytes = .{ .data = "R1 (a 0) resistor r=1k\n.tran stop=1ms step=1us uic\n", .origin = "t.esp" } }, .language = true }));
}

test "one diode at 1 mA" {
    // Oracle: by hand (spec E7-models.md section 6, its constants: vt =
    // 0.0258649170071575 V at 300.15 K, gmin 1e-12 S). diode.va with rs =
    // 0 and cjo = 0: 1e-3 = 1e-14·(e^(V/vt) − 1) + gmin·V gives V =
    // 0.6551178956376. Relative 1e-7, the solve's floor at these
    // tolerances.
    const one = tight ++ "I1 (0 a) isource dc=1mA\nD1 (a 0) d\n.model d diode is=1e-14 n=1\n.op\n";
    try expectOp(one, "d1.esp", &.{.{ "v(a)", 0.6551178956376 }}, 1e-7);
}

test "m=2 is two parallel copies of a diode" {
    // Oracle: by hand, as the test above: the host scales every row by
    // m, gmin's too: 2·(1e-14·(e^(V/vt) − 1) + gmin·V) = 1e-3, V =
    // 0.6371897013229, vt·ln 2 lower to 3e-11. Relative 1e-7.
    const two = tight ++ "I1 (0 a) isource dc=1mA\nD1 (a 0) d m=2\n.model d diode is=1e-14 n=1\n.op\n";
    try expectOp(two, "d2.esp", &.{.{ "v(a)", 0.6371897013229 }}, 1e-7);
}

test "the docs twin include_lib at its slow corner" {
    // Oracle: by hand: the section `slow` gives is = 5e-15, n = 1.1; the
    // divider is 20k to ground: 1e-3 = 5e-15·(e^(V/(1.1·vt)) − 1) + gmin·V
    // + V/20000, V = 0.7392790926, v(mid) half of it. The deck is
    // tests/lang/examples/include_lib.esp with the tolerances above, read
    // beside its files.
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const twin = try std.Io.Dir.cwd().readFileAlloc(t.io, "tests/lang/examples/include_lib.esp", arena.allocator(), .limited(1 << 16));
    const deck = try std.mem.concat(arena.allocator(), u8, &.{ twin, tight });
    try expectOp(deck, "tests/lang/examples/include_lib_tight.esp", &.{ .{ "v(a)", 0.7392790926 }, .{ "v(mid)", 0.3696395463 } }, 1e-7);
}

test "the docs twin bjt_bias at its operating point, by Gummel-Poon" {
    // Oracle: by hand from gummel_poon.va:395-456 (spec section 6, test
    // 4): VBE 0.7, RC 1k, VCC 5; IS 1e-15, BF 150, VAF 80, BR 1, IKF 0;
    // cbe = IS·(e^(VBE/vt) − 1), q1 = 1/(1 − VBC/VAF), Ic = (cbe − cbc)/qb
    // − cbc/BR − gmin·VBC plus the substrate's gmin·v(c): v(c) =
    // 4.406692525, i(vb) = −3.780228173e-6. The `.dc` is cut.
    const deck = tight ++
        \\VCC (vcc 0)   vsource  dc=5V
        \\VB  (b 0)     vsource  dc=0.7V
        \\Q1  (c b 0)   qnpn
        \\RC  (vcc c)   resistor r=1k
        \\.model qnpn gummel_poon type=npn is=1e-15 bf=150 vaf=80
        \\.op
        \\
    ;
    try expectOp(deck, "bjt.esp", &.{ .{ "v(c)", 4.406692525 }, .{ "i(vb)", -3.780228173e-6 } }, 1e-7);
}

test "the docs twin cmos_inverter at mid-swing and at 0 V, both polarities by the square law" {
    // Oracle: by hand from mos1.va:237-346 (spec section 6, test 5): ld =
    // 0, von = vto at vbs = 0; β1 = 200e-6·1e-6/180e-9, β2 =
    // 80e-6·2e-6/180e-9; M1 linear, M2 saturated, each bulk junction's
    // gmin: v(out) = 0.275307707688 at VIN 0.9. At VIN 0, M1 is off and
    // M2 linear: v(out) = 1.8 less the leakage gmin·1.8 + is through
    // 1/(β2·1.35), 1.7999999985, absolute 1e-10. `.dc`, `.tran`, `.meas`
    // and the pulse are cut.
    const head = tight ++
        \\.param vdd = 1.8V  wn = 1u  wp = 2*wn
        \\VDD (vdd 0)         vsource   dc=vdd
        \\M1  (out in 0 0)    nch       w=wn l=180n
        \\M2  (out in vdd vdd) pch      w=wp l=180n
        \\CL  (out 0)         capacitor c=10fF
        \\.model nch mos1 type=n vto=0.45 kp=200u lambda=0.05 gamma=0.4 phi=0.8
        \\.model pch mos1 type=p vto=-0.45 kp=80u lambda=0.05 gamma=0.4 phi=0.8
        \\.op
        \\
    ;
    try expectOp(head ++ "VIN (in 0) vsource dc=0.9V\n", "mid.esp", &.{.{ "v(out)", 0.275307707688 }}, 1e-7);
    const low = try opValue(head ++ "VIN (in 0) vsource dc=0\n", "v(out)");
    try t.expectApproxEqAbs(1.7999999985, low, 1e-10);
}

test "m=3 is three parallel copies of a MOSFET and of a BJT" {
    // Oracle: the guide ("`m=` is m parallel copies"), a metamorphic
    // relation. mos1 puts an unscaled gmin on each bulk junction, so
    // −i(vd)(3) − gmin·VD = 3·(−i(vd)(1) − gmin·VD); the `m=1` deck writes
    // no `m`. gummel_poon scales every gmin by m: i(vc)(3) = 3·i(vc)(1).
    // Relative 1e-7, the solve's floor.
    const mos = tight ++ "VD (d 0) vsource dc=1V\nVG (g 0) vsource dc=1V\n.model n mos1 type=n kp=1e-4 vto=0.5\n";
    const m1 = try opValue(mos ++ "M1 (d g 0 0) n w=1u l=1u\n.op\n", "i(vd)");
    const m3 = try opValue(mos ++ "M1 (d g 0 0) n w=1u l=1u m=3\n.op\n", "i(vd)");
    const gmin = 1e-12;
    try t.expectApproxEqRel(3 * (-m1 - gmin), -m3 - gmin, 1e-7);
    const bjt = tight ++ "VC (c 0) vsource dc=5V\nVB (b 0) vsource dc=0.7V\n.model qnpn gummel_poon type=npn is=1e-15 bf=150 vaf=80\n";
    const q1 = try opValue(bjt ++ "Q1 (c b 0) qnpn\n.op\n", "i(vc)");
    const q3 = try opValue(bjt ++ "Q1 (c b 0) qnpn m=3\n.op\n", "i(vc)");
    try t.expectApproxEqRel(3 * q1, q3, 1e-7);
}

test "scale scales the channel: a hand drain current" {
    // Oracle: by hand from mos1.va:237 (spec section 6, test 7): l =
    // 1e-6, w = 2e-6; leff = l - 2·ld = 0.8e-6 (the model's ld is not
    // scaled); β = 1e-4·2e-6/0.8e-6 = 2.5e-4; saturated (vgst = 0.5 ≤
    // vds = 1, λ = 0): Id = ½·2.5e-4·0.5² = 3.125e-5. The drain junction
    // adds is + gmin = 1.01e-12, 3.2e-8 relative: relative 1e-6.
    const deck = tight ++ ".option scale=1e-6\nVD (d 0) vsource dc=1\nVG (g 0) vsource dc=1\nM1 (d g 0 0) n w=2 l=1\n.model n mos1 type=n kp=1e-4 vto=0.5 ld=0.1u\n.op\n";
    try expectOp(deck, "scale.esp", &.{.{ "i(vd)", -3.125e-5 }}, 1e-6);
}
