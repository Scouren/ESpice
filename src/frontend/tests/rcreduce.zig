//! `.option rcreduce` in the frontend. Oracles: R2, the DC certificate: on
//! 200 seeded random RC networks (trees, ladders, meshes, with random ports
//! and DC sources) the kept nodes' voltages after reduction equal the
//! unreduced network's, each solved densely by Gaussian elimination with
//! partial pivoting (a reference implementation that shares nothing with
//! the star-mesh code), to 1e-9 of the largest; star-mesh is exact at DC.
//! R3, the first-moment certificate: on the same networks, each driven at
//! one port with no other path to ground, the first moment of every kept
//! node (minus its Elmore delay) is preserved to 1e-9. Both also check that
//! neither the element count nor the node pairs grow. R6 and R7: a node
//! named by any output request, or touching a MOSFET, diode, source,
//! inductor or controlled source, stays. R8: an analysis the reduction is
//! not proven for runs unreduced, with its reason. And determinism: one
//! plan whatever the parse's thread count.
const std = @import("std");
const t = std.testing;
const netlist = @import("netlist");
const builder = @import("builder");
const analyses = @import("../analyses.zig");
const rc = builder.rc_reduce;
const ticer = rc.ticer;

/// The columns ticer.init reads, plus each element's kind.
const Elements = struct { a: []const u32, b: []const u32, kind: []const ticer.Kind, val: []const f64 };

/// A random network: `n` nodes (0 is ground), its elements, which nodes are
/// ports, and the current injected at each node.
const Network = struct {
    n: u32,
    elements: Elements,
    ports: []const u32,
    inject: []f64,
    /// R3's unreduced first moment, stashed between its two passes.
    moment: *[]f64,
};

// ---- private ----

/// Seed `seed`'s network: a tree, a ladder or a mesh of resistors with
/// extra loops on the last two, ground and coupling capacitors, and one to
/// four ports. `sources`: every port is a Norton source (R to ground and a
/// current) and some nodes have a resistor to ground (R2); otherwise only
/// the first port is driven, by a unit step through its resistor (R3).
fn generate(a: std.mem.Allocator, seed: usize, sources: bool) !Network {
    var prng = std.Random.DefaultPrng.init(seed);
    const r = prng.random();
    const shape = seed % 3;
    var xs: std.ArrayList(u32) = .empty;
    var ys: std.ArrayList(u32) = .empty;
    var kinds: std.ArrayList(ticer.Kind) = .empty;
    var vals: std.ArrayList(f64) = .empty;
    const Add = struct {
        fn el(al: std.mem.Allocator, x: *std.ArrayList(u32), y: *std.ArrayList(u32), k: *std.ArrayList(ticer.Kind), v: *std.ArrayList(f64), p: u32, q: u32, kind: ticer.Kind, val: f64) !void {
            try x.append(al, p);
            try y.append(al, q);
            try k.append(al, kind);
            try v.append(al, val);
        }
    };
    const logUniform = struct {
        fn f(rr: std.Random, lo: f64, hi: f64) f64 {
            return lo * std.math.pow(f64, hi / lo, rr.float(f64));
        }
    }.f;
    var count: u32 = 5 + r.uintLessThan(u32, 36);
    switch (shape) {
        0 => for (2..count + 1) |i| try Add.el(a, &xs, &ys, &kinds, &vals, @intCast(i), 1 + r.uintLessThan(u32, @intCast(i - 1)), .g, 1 / logUniform(r, 10, 1e4)),
        1 => for (1..count) |i| try Add.el(a, &xs, &ys, &kinds, &vals, @intCast(i), @intCast(i + 1), .g, 1 / logUniform(r, 10, 1e4)),
        else => {
            const w = 3 + r.uintLessThan(u32, 4);
            const h = 3 + r.uintLessThan(u32, 4);
            count = w * h;
            for (0..h) |y| for (0..w) |x| {
                const id: u32 = @intCast(1 + y * w + x);
                if (x + 1 < w) try Add.el(a, &xs, &ys, &kinds, &vals, id, id + 1, .g, 1 / logUniform(r, 10, 1e4));
                if (y + 1 < h) try Add.el(a, &xs, &ys, &kinds, &vals, id, id + w, .g, 1 / logUniform(r, 10, 1e4));
            };
        },
    }
    if (shape != 0) for (0..count / 5) |_| {
        const p = 1 + r.uintLessThan(u32, count);
        const q = 1 + r.uintLessThan(u32, count);
        if (p != q) try Add.el(a, &xs, &ys, &kinds, &vals, p, q, .g, 1 / logUniform(r, 10, 1e4));
    };
    for (1..count + 1) |i| if (r.float(f64) < 0.8) try Add.el(a, &xs, &ys, &kinds, &vals, @intCast(i), 0, .c, logUniform(r, 1e-15, 1e-12));
    for (0..count / 4) |_| {
        const p = 1 + r.uintLessThan(u32, count);
        const q = 1 + r.uintLessThan(u32, count);
        if (p != q) try Add.el(a, &xs, &ys, &kinds, &vals, p, q, .c, logUniform(r, 1e-15, 1e-12));
    }
    const n = count + 1;
    const ports = try a.alloc(u32, 1 + r.uintLessThan(u32, 4));
    for (ports) |*p| p.* = 1 + r.uintLessThan(u32, count);
    const inject = try a.alloc(f64, n);
    @memset(inject, 0);
    for (ports, 0..) |p, k| {
        if (!sources and k > 0) break;
        const gs = 1 / logUniform(r, 10, 1e3);
        try Add.el(a, &xs, &ys, &kinds, &vals, p, 0, .g, gs);
        inject[p] += if (sources) gs * (2 * r.float(f64) - 1) else gs;
    }
    if (sources) for (1..n) |i| if (r.float(f64) < 0.1) try Add.el(a, &xs, &ys, &kinds, &vals, @intCast(i), 0, .g, 1 / logUniform(r, 10, 1e4));
    const moment = try a.create([]f64);
    return .{ .n = n, .elements = .{ .a = xs.items, .b = ys.items, .kind = kinds.items, .val = vals.items }, .ports = ports, .inject = inject, .moment = moment };
}

/// Reduces `g` (ports pinned; every node quick on odd seeds, tau below
/// 10 ps on even ones) and checks the bounds: positive values, no more
/// elements, no more node pairs. Returns the surviving elements and states.
fn reduceAndCheck(a: std.mem.Allocator, g: Network, seed: usize) !struct { struct { elements: Elements, state: []const ticer.State }, ticer.Stats } {
    const state = try a.alloc(ticer.State, g.n);
    @memset(state, .free);
    state[0] = .pinned;
    for (g.ports) |p| state[p] = .pinned;
    var net = try ticer.init(a, state, g.elements.a, g.elements.b, g.elements.kind, g.elements.val);
    const before = net.alive;
    const pairs_before = try pairCount(a, g.n, g.elements, null);
    const stats = ticer.reduce(&net, if (seed % 2 == 1) std.math.inf(f64) else 1e-11);
    var xs: std.ArrayList(u32) = .empty;
    var ys: std.ArrayList(u32) = .empty;
    var kinds: std.ArrayList(ticer.Kind) = .empty;
    var vals: std.ArrayList(f64) = .empty;
    for (0..net.a.len) |e| if (ticer.isAlive(&net, @intCast(e))) {
        try t.expect(net.val[e] > 0 and std.math.isFinite(net.val[e]));
        try t.expect(state[net.a[e]] != .gone and state[net.b[e]] != .gone);
        try xs.append(a, net.a[e]);
        try ys.append(a, net.b[e]);
        try kinds.append(a, net.kind[e]);
        try vals.append(a, net.val[e]);
    };
    const kept: Elements = .{ .a = xs.items, .b = ys.items, .kind = kinds.items, .val = vals.items };
    try t.expect(net.alive <= before);
    try t.expect(try pairCount(a, g.n, kept, state) <= pairs_before);
    return .{ .{ .elements = kept, .state = state }, stats };
}

/// Matrix entries the elements make over the live nodes: one per live node
/// and two per distinct pair of non-ground nodes.
fn pairCount(a: std.mem.Allocator, n: u32, els: Elements, state: ?[]const ticer.State) !usize {
    const seen = try a.alloc(bool, @as(usize, n) * n);
    @memset(seen, false);
    var count: usize = 0;
    for (1..n) |i| count += @intFromBool(state == null or state.?[i] != .gone);
    for (els.a, els.b) |x, y| if (x != 0 and y != 0 and !seen[@as(usize, x) * n + y]) {
        seen[@as(usize, x) * n + y] = true;
        seen[@as(usize, y) * n + x] = true;
        count += 2;
    };
    return count;
}

/// Solves the nodal equations of `els`' elements of `kind` over the live
/// nodes (all when `state` is null) for right-hand side `rhs`, by dense
/// Gaussian elimination with partial pivoting; gone nodes read 0.
fn solve(a: std.mem.Allocator, n: u32, els: Elements, state: ?[]const ticer.State, kind: ticer.Kind, rhs: []const f64) ![]f64 {
    const index = try a.alloc(u32, n);
    var m: u32 = 0;
    for (index[1..], 1..) |*ix, i| {
        ix.* = if (state == null or state.?[i] != .gone) m else std.math.maxInt(u32);
        if (ix.* != std.math.maxInt(u32)) m += 1;
    }
    const mat = try a.alloc(f64, @as(usize, m) * m);
    @memset(mat, 0);
    const x = try a.alloc(f64, m);
    for (1..n) |i| if (index[i] != std.math.maxInt(u32)) {
        x[index[i]] = rhs[i];
    };
    for (els.a, els.b, els.kind, els.val) |p, q, k, v| if (k == kind) {
        for ([2][2]u32{ .{ p, q }, .{ q, p } }) |pq| if (pq[0] != 0) {
            const r = index[pq[0]];
            mat[r * m + r] += v;
            if (pq[1] != 0) mat[r * m + index[pq[1]]] -= v;
        };
    };
    for (0..m) |col| {
        var piv = col;
        for (col + 1..m) |row| if (@abs(mat[row * m + col]) > @abs(mat[piv * m + col])) {
            piv = row;
        };
        try t.expect(mat[piv * m + col] != 0);
        if (piv != col) {
            for (0..m) |k| std.mem.swap(f64, &mat[col * m + k], &mat[piv * m + k]);
            std.mem.swap(f64, &x[col], &x[piv]);
        }
        for (col + 1..m) |row| {
            const f = mat[row * m + col] / mat[col * m + col];
            if (f == 0) continue;
            for (col..m) |k| mat[row * m + k] -= f * mat[col * m + k];
            x[row] -= f * x[col];
        }
    }
    var col = m;
    while (col > 0) {
        col -= 1;
        var s = x[col];
        for (col + 1..m) |k| s -= mat[col * m + k] * x[k];
        x[col] = s / mat[col * m + col];
    }
    const out = try a.alloc(f64, n);
    @memset(out, 0);
    for (1..n) |i| if (index[i] != std.math.maxInt(u32)) {
        out[i] = x[index[i]];
    };
    return out;
}

/// Every kept node of `got` within `rel` of the largest |want|.
fn expectClose(n: u32, want: []const f64, got: []const f64, state: []const ticer.State, rel: f64) !void {
    var scale: f64 = 0;
    for (want[1..n]) |v| scale = @max(scale, @abs(v));
    for (1..n) |i| if (state[i] != .gone) try t.expectApproxEqAbs(want[i], got[i], rel * scale);
}

/// Whether net `name` of `base` ++ `extra` (an ngspice deck) goes at a
/// 1 Hz fmax, where every eligible node is quick.
fn goneIn(base: []const u8, extra: []const u8, name: []const u8) !bool {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const nl = try netlist.parse(a, try std.mem.concat(a, u8, &.{ base, extra, ".end\n" }), .ngspice);
    const d = try rc.decide(a, &nl, 1);
    try t.expect(d == .on);
    for (0..nl.graph.vertexCount()) |v| {
        if (std.mem.eql(u8, nl.netName(.from(v)), name)) return d.on.gone[v];
    }
    return error.NoSuchNet;
}

// ---- tests ----

test "rcreduce: R2 DC certificate on 200 seeded random RC networks" {
    var eliminated: u32 = 0;
    for (0..200) |seed| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const g = try generate(a, seed, true);
        const kept, const stats = try reduceAndCheck(a, g, seed);
        eliminated += stats.exact + stats.quick;
        // G v = i, before and after.
        const full = try solve(a, g.n, g.elements, null, .g, g.inject);
        const red = try solve(a, g.n, kept.elements, kept.state, .g, g.inject);
        try expectClose(g.n, full, red, kept.state, 1e-9);
    }
    // Not vacuous: most networks lose nodes.
    try t.expect(eliminated >= 1000);
}

test "rcreduce: R3 first-moment (Elmore) certificate on the same networks" {
    var quick: u32 = 0;
    for (0..200) |seed| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const g = try generate(a, seed, false);
        const kept, const stats = try reduceAndCheck(a, g, seed);
        quick += stats.quick;
        // G v0 = i (a unit step through the driver), G v1 = -C v0.
        for ([2]?[]const ticer.State{ null, kept.state }, [2]Elements{ g.elements, kept.elements }, 0..) |state, els, pass| {
            const v0 = try solve(a, g.n, els, state, .g, g.inject);
            for (v0[1..], 1..) |v, i| if (state == null or state.?[i] != .gone) try t.expectApproxEqAbs(@as(f64, 1), v, 1e-9);
            const rhs = try a.alloc(f64, g.n);
            @memset(rhs, 0);
            for (els.a, els.b, els.kind, els.val) |x, y, kind, val| if (kind == .c) {
                rhs[x] -= val * (v0[x] - v0[y]);
                rhs[y] -= val * (v0[y] - v0[x]);
            };
            const v1 = try solve(a, g.n, els, state, .g, rhs);
            if (pass == 0) g.moment.* = v1 else try expectClose(g.n, g.moment.*, v1, kept.state, 1e-9);
        }
    }
    try t.expect(quick >= 500);
}

test "rcreduce: R6 a node named by .print, .plot, .probe, .save, .meas, .ic or .nodeset stays" {
    const base = "r6\nV1 in 0 1\nR1 in m 1k\nR2 m b 1k\nC2 m 0 1f\nR3 b 0 1k\n.tran 1n 10n\n";
    try t.expect(try goneIn(base, "", "m"));
    for ([_][]const u8{
        ".print tran v(m)\n",  ".plot tran v(m)\n",               ".probe tran v(m)\n",
        ".save v(m)\n",        ".meas tran vm find v(m) at=5n\n", ".ic v(m)=0.5\n",
        ".nodeset v(m)=0.5\n", ".graph tran v(m)\n",
    }) |request| try t.expect(!try goneIn(base, request, "m"));
    // A card a request names is kept, and so are its nets.
    try t.expect(!try goneIn(base, ".save i(r2)\n", "m"));
    try t.expect(!try goneIn(base, ".save i(r2)\n", "b"));
}

test "rcreduce: R7 a node touching a MOSFET, diode, source, inductor or controlled source stays" {
    const base = "r7\nV1 in 0 1\nR1 in m 1k\nC2 m 0 1f\nR3 m 0 1k\n.tran 1n 10n\n";
    try t.expect(try goneIn(base, "", "m"));
    for ([_][]const u8{
        "Vg g 0 1\nM1 m g 0 0 nm\n.model nm nmos level=1\n", "D1 m 0 dd\n.model dd d\n",
        "V2 m 0 1\n",                                        "I1 m 0 1m\n",
        "L1 m 0 1u\n",                                       "E1 m 0 in 0 1\n",
        "G1 m 0 in 0 1m\n",                                  "F1 m 0 V1 1\n",
        "H1 m 0 V1 1\n",                                     "B1 m 0 v=v(in)\n",
    }) |dev| try t.expect(!try goneIn(base, dev, "m"));
}

test "rcreduce: a net an expression of another card reads stays" {
    // Oracle: the deck itself. A behavioural source, resistor or capacitor
    // reads v(m) through its expression, not through a pin, so `m` must keep
    // its row whatever cards sit on it.
    const base = "rx\nV1 in 0 1\nR1 in m 1k\nC2 m 0 1f\nR3 m 0 1k\nRl out 0 1k\n.tran 1n 10n\n";
    try t.expect(try goneIn(base, "", "m"));
    for ([_][]const u8{
        "B1 out 0 v=v(m)*2\n",        "B1 out 0 i=v(m,in)*1m\n",
        "E1 out 0 vol='v(m)*2'\n",    "G1 out 0 cur='v(m)*1m'\n",
        "R9 out 0 r='1k*(1+v(m))'\n",
    }) |dev| try t.expect(!try goneIn(base, dev, "m"));
}

test "rcreduce: R8 .noise, other analyses and swept values run unreduced, with the reason" {
    const base = "r8\nV1 in 0 1 ac 1\nR1 in m 1k\nC2 m 0 1f\nR3 m 0 1k\n";
    for ([_][2][]const u8{
        .{ ".noise v(m) V1 dec 10 1 1k\n", "noise" },
        .{ ".pz m 0 in 0 vol pz\n", "proven" },
        .{ ".tf v(m) V1\n", "proven" },
        .{ ".dc R1 1k 2k 100\n", "R or C" },
        .{ ".param rv=1k\n.step param rv list 1k 2k\n.op\n", ".step" },
    }) |case| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const nl = try netlist.parse(arena.allocator(), try std.mem.concat(arena.allocator(), u8, &.{ base, case[0], ".end\n" }), .ngspice);
        const d = try rc.decide(arena.allocator(), &nl, 1);
        try t.expect(d == .off);
        try t.expect(std.mem.indexOf(u8, d.off, case[1]) != null);
    }
    // .op, .dc of a source, .ac and .tran see the reduced circuit.
    try t.expect(try goneIn(base, ".op\n.dc V1 0 1 0.5\n.ac dec 2 1 1k\n.tran 1n 10n\n", "m"));
}

test "rcreduce: one plan whatever the parse's thread count, and the note line" {
    var text: std.Io.Writer.Allocating = .init(t.allocator);
    defer text.deinit();
    try text.writer.writeAll("det\nV1 in 0 1\n");
    for (0..12) |y| for (0..12) |x| {
        try text.writer.print("C{d}_{d} m{d}_{d} 0 {d}f\n", .{ x, y, x, y, 1 + (x * 7 + y * 3) % 5 });
        if (x + 1 < 12) try text.writer.print("Rh{d}_{d} m{d}_{d} m{d}_{d} {d}\n", .{ x, y, x, y, x + 1, y, 10 + (x * y) % 13 });
        if (y + 1 < 12) try text.writer.print("Rv{d}_{d} m{d}_{d} m{d}_{d} {d}\n", .{ x, y, x, y, x, y + 1, 10 + (x + y) % 7 });
    };
    try text.writer.writeAll("Rd in m0_0 50\n.save v(m11_11)\n.tran 1p 1n\n.end\n");
    var notes: [2][256]u8 = undefined;
    var lens: [2]usize = undefined;
    var digests: [2]u64 = undefined;
    for ([2]?u32{ 0, 4 }, 0..) |threads, k| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const nl = try netlist.parseWith(arena.allocator(), text.written(), .ngspice, .{ .threads = threads, .scan_min = 1 });
        const d = try rc.decide(arena.allocator(), &nl, 1e11);
        try t.expect(d == .on);
        var h: std.hash.Wyhash = .init(0);
        h.update(std.mem.sliceAsBytes(d.on.absorbed));
        h.update(std.mem.sliceAsBytes(d.on.pins));
        h.update(d.on.letters);
        for (d.on.values) |v| h.update(std.mem.asBytes(&v.num));
        digests[k] = h.final();
        var w: std.Io.Writer = .fixed(&notes[k]);
        try rc.writeNote(&w, d, 1e11);
        lens[k] = w.buffered().len;
        try t.expect(d.on.report.nodes_after < d.on.report.nodes_before);
        try t.expect(d.on.report.elements_after <= d.on.report.elements_before);
    }
    try t.expectEqual(digests[0], digests[1]);
    try t.expectEqualStrings(notes[0][0..lens[0]], notes[1][0..lens[1]]);
    try t.expect(std.mem.startsWith(u8, notes[0][0..lens[0]], "note: rcreduce: fmax "));
    try t.expect(std.mem.indexOf(u8, notes[0][0..lens[0]], " Hz: nodes 145 -> ") != null);
}

test "rcreduce: the option reads hertz, defaults to off and refuses a negative or non-finite value" {
    for ([_][]const u8{ "rcreduce=1g", "reltol=1e-3", "rcreduce=-1", "rcreduce=xyz" }, [_]?f64{ 1e9, 0, null, null }) |opt, want| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const nl = try netlist.parse(arena.allocator(), try std.mem.concat(arena.allocator(), u8, &.{ "opt\nR1 a 0 1k\n.option ", opt, "\n.op\n.end\n" }), .ngspice);
        const got = analyses.deckOptions(nl.deck.config, nl.deck.dialect);
        if (want) |w| try t.expectEqual(w, (try got).rcreduce) else try t.expectError(error.InvalidAnalysisArguments, got);
    }
}

test "rcreduce: R5 the 1000-section ladder's report: 1002 nets to 126, 2002 cards to 252" {
    var text: std.Io.Writer.Allocating = .init(t.allocator);
    defer text.deinit();
    try text.writer.writeAll("ladder\nV1 drv 0 pulse(0 1 0 100p 100p 1u 2u)\nRd drv n0 50\n");
    for (1..1001) |k| try text.writer.print("R{d} n{d} n{d} 10\nC{d} n{d} 0 1f\n", .{ k, k - 1, k, k, k });
    try text.writer.writeAll(".save v(n1000)\n.tran 0.1n 30n\n.end\n");
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const nl = try netlist.parse(arena.allocator(), text.written(), .ngspice);
    const d = try rc.decide(arena.allocator(), &nl, 8e10);
    try t.expect(d == .on);
    var line: [256]u8 = undefined;
    var w: std.Io.Writer = .fixed(&line);
    try rc.writeNote(&w, d, 8e10);
    // n0 has no capacitor and goes exactly; every kept net keeps its ground
    // capacitor and a resistor to the next: 1 + 125 + 126 cards.
    try t.expectEqualStrings("note: rcreduce: fmax 8e10 Hz: nodes 1002 -> 126, elements 2002 -> 252 (1 merged exactly, 875 quick)\n", w.buffered());
}
