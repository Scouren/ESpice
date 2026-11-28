//! `.option rcreduce=<fmax>`: TICER reduction of the deck's linear RC
//! networks before the circuit is built. In: a parsed `Netlist` and fmax in
//! hertz. Out: a `Decision`, either why the deck runs unreduced or a `Plan`:
//! the R and C cards the reduced network replaces and the elements it adds,
//! which `NetBuilder.build` stamps in their place.
//! Cites: B. N. Sheehan, "TICER: Realizable reduction of extracted RC
//! circuits", ICCAD 1999 (ticer.zig derives the formulas); the HSPICE
//! Reference Manual: Commands and Control Options, E-2010.12, pp. 515-520
//! (`.OPTION LA_FREQ`, `LA_MAXR`, `LA_MINC`, `LA_TIME`, `LA_TOL`) and
//! `.OPTION SIM_LA`, for why those are not aliases: SIM_LA selects the PACT,
//! PI or LNE algorithm, LA_FREQ is PACT's upper frequency (default 1 GHz,
//! and 0 drops every capacitor), so neither means this pass.
//!
//! The seam: the netlist, between the reader and `NetBuilder.build`. It is
//! the latest point where an R or C card is still a plain row (two nets, one
//! folded number) and no circuit row exists yet: `NetBuilder.rowOf` gives a
//! net its row on first touch, so a net every card of which is absorbed
//! never gets one, and nothing has derived the matrix pattern. Later, in the
//! Builder, values sit inside device protos behind vtables and rows are
//! allocated. The cards stay untouched in the netlist; only the build skips
//! the absorbed ones.
//!
//! Which nets may go: not ground; every card on the net is a plain R or C
//! (`R1 a b 1k`, `C1 a b 1p`: two distinct nets, one positive finite number,
//! no model, no `key=value`), so its value cannot move with temperature, a
//! model or a sweep; the net is not named by an analysis, `.ic`, `.nodeset`,
//! `.save`, `.print`, `.plot`, `.probe`, `.graph` or `.meas`/`.stim` card
//! (any token of those cards that spells the net, compared case-blind); no
//! card it touches is named by one either (`i(r1)`, `@r1[i]`); and no card's
//! expression reads it (`v(m)` in a behavioural source, resistor or
//! capacitor). Every other card pins its nets.
//!
//! Contents:
//! - `pub const ticer`
//! - `pub const quick_safety: f64`
//! - `pub const Report = struct`
//! - `pub const Plan = struct`, `Plan.count(p: *const Plan) u32`, `Plan.view(p: *const Plan, k: u32) Netlist.View`
//! - `pub const Decision = union(enum)`
//! - `pub fn decide(arena: Allocator, nl: *const Netlist, fmax: f64) !Decision`
//! - `pub fn writeNote(w: *std.Io.Writer, decision: Decision, fmax: f64) !void`

const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const netlist = @import("netlist");
const Netlist = netlist.Netlist;
const Value = netlist.Value;
const VertexId = netlist.VertexId;
const net_cards = @import("net_cards.zig");

/// TICER's node elimination on flat tables (ticer.zig).
pub const ticer = @import("ticer.zig");

/// A node is quick when tau_N = C_N / G_N < quick_safety / (2 pi fmax): its
/// pole sits ten times above fmax.
pub const quick_safety: f64 = 0.1;

/// Nets (ground excluded, only those a card touches) and cards before and
/// after the reduction.
pub const Report = struct {
    nodes_before: u32,
    nodes_after: u32,
    elements_before: u32,
    elements_after: u32,
    /// Nets eliminated exactly (no capacitance) and as TICER quick nodes.
    exact: u32,
    quick: u32,
};

/// The reduced deck as `NetBuilder.build` reads it. Slices live in the
/// arena `decide` was given.
pub const Plan = struct {
    /// Per netlist edge: the reduced network replaces this card.
    absorbed: []const bool,
    /// Per net: eliminated.
    gone: []const bool,
    /// Per added element k: nets `pins[2k..2k+2]`, card letter `letters[k]`
    /// ('r' or 'c') and value `values[k]` (ohms or farads).
    pins: []const VertexId,
    letters: []const u8,
    values: []const Value,
    report: Report,

    /// Elements the reduction adds.
    pub fn count(p: *const Plan) u32 {
        assert(p.pins.len == 2 * p.letters.len);
        return @intCast(p.letters.len);
    }

    /// Added element `k` as an unnamed card. Asserts that `k` is one.
    pub fn view(p: *const Plan, k: u32) Netlist.View {
        assert(k < p.count());
        assert(p.letters[k] == 'r' or p.letters[k] == 'c');
        return .{
            .name = "",
            .kind = p.letters[k],
            .pins = p.pins[2 * k ..][0..2],
            .positional = p.values[k..][0..1],
            .kv = &.{},
            .model = null,
            .subckt_instance = 0,
        };
    }
};

/// Whether the deck is reduced: `off` carries the reason it is not.
pub const Decision = union(enum) { off: []const u8, on: Plan };

/// Plans the reduction of `nl` for accuracy up to `fmax` hertz, or says why
/// the deck runs unreduced. Every table lives in `arena`. The same deck
/// gives the same plan: nodes go in a fixed order (ticer.zig `reduce`).
/// Asserts that `fmax` is positive and finite.
pub fn decide(arena: Allocator, nl: *const Netlist, fmax: f64) !Decision {
    assert(fmax > 0 and std.math.isFinite(fmax));
    if (offReason(nl)) |why| return .{ .off = why };
    const n = nl.graph.vertexCount();
    const edges = nl.deviceCount();
    const tokens = try requestTokens(arena, nl);

    // Every card: a plain R or C becomes an element, anything else pins its nets.
    const state = try arena.alloc(ticer.State, n);
    @memset(state, .free);
    state[0] = .pinned;
    const touched = try arena.alloc(bool, n);
    @memset(touched, false);
    var a: std.ArrayList(u32) = try .initCapacity(arena, edges);
    var b: std.ArrayList(u32) = try .initCapacity(arena, edges);
    var kind: std.ArrayList(ticer.Kind) = try .initCapacity(arena, edges);
    var val: std.ArrayList(f64) = try .initCapacity(arena, edges);
    var edge_of: std.ArrayList(u32) = try .initCapacity(arena, edges);
    for (0..edges) |e| {
        const dev = nl.device(.from(e));
        for (dev.pins) |p| touched[p.index()] = true;
        const v = plainValue(dev);
        if (v == null or named(tokens, dev.name)) {
            for (dev.pins) |p| state[p.index()] = .pinned;
            continue;
        }
        a.appendAssumeCapacity(dev.pins[0].index());
        b.appendAssumeCapacity(dev.pins[1].index());
        kind.appendAssumeCapacity(if (dev.kind == 'r') .g else .c);
        val.appendAssumeCapacity(if (dev.kind == 'r') 1 / net_cards.resistanceFloor(v.?) else v.?);
        edge_of.appendAssumeCapacity(@intCast(e));
    }

    // Observed nets stay.
    for (nl.deck.analyses) |an| for ([6]u32{ an.pos, an.neg, an.ports[0], an.ports[1], an.ports[2], an.ports[3] }) |row| {
        if (row != netlist.none and row < n) state[row] = .pinned;
    };
    for ([_][]const netlist.Ic{ nl.deck.ic, nl.deck.nodeset }) |list| for (list) |ic| {
        state[ic.net.index()] = .pinned;
    };
    for (1..n) |v| {
        if (named(tokens, nl.netName(.from(v)))) state[v] = .pinned;
    }
    // A net an expression reads (`B1 out 0 v=v(m)`, a behavioural E, G, R or
    // C) is no pin of the card reading it, so the card loop above missed it.
    for (nl.ops) |op| if (op.code == .vprobe) for ([2]u32{ op.a, op.b }) |v| {
        if (v != netlist.none and v < n) state[v] = .pinned;
    };

    var net = try ticer.init(arena, state, a.items, b.items, kind.items, val.items);
    const stats = ticer.reduce(&net, quick_safety / (2 * std.math.pi * fmax));

    // Absorbed: every element card but those that survive untouched.
    const absorbed = try arena.alloc(bool, edges);
    @memset(absorbed, false);
    for (edge_of.items) |e| absorbed[e] = true;
    var added: u32 = 0;
    for (0..net.a.len) |e| {
        if (!ticer.isAlive(&net, @intCast(e))) continue;
        if (net.origin[e] == ticer.none) added += 1 else absorbed[edge_of.items[net.origin[e]]] = false;
    }
    const pins = try arena.alloc(VertexId, 2 * @as(usize, added));
    const letters = try arena.alloc(u8, added);
    const values = try arena.alloc(Value, added);
    var k: u32 = 0;
    for (0..net.a.len) |e| {
        if (!ticer.isAlive(&net, @intCast(e)) or net.origin[e] != ticer.none) continue;
        pins[2 * k] = .from(net.a[e]);
        pins[2 * k + 1] = .from(net.b[e]);
        letters[k] = if (net.kind[e] == .g) 'r' else 'c';
        values[k] = .{ .num = if (net.kind[e] == .g) 1 / net.val[e] else net.val[e] };
        k += 1;
    }
    assert(k == added);

    const gone = try arena.alloc(bool, n);
    var nodes: u32 = 0;
    for (gone, state, touched, 0..) |*g, s, t, v| {
        g.* = s == .gone;
        nodes += @intFromBool(t and v != 0);
    }
    var dropped: u32 = 0;
    for (absorbed) |x| dropped += @intFromBool(x);
    const report: Report = .{
        .nodes_before = nodes,
        .nodes_after = nodes - stats.exact - stats.quick,
        .elements_before = edges,
        .elements_after = edges - dropped + added,
        .exact = stats.exact,
        .quick = stats.quick,
    };
    assert(report.elements_after <= report.elements_before);
    return .{ .on = .{ .absorbed = absorbed, .gone = gone, .pins = pins, .letters = letters, .values = values, .report = report } };
}

/// The one `note:` line a decision prints, newline included.
pub fn writeNote(w: *std.Io.Writer, decision: Decision, fmax: f64) !void {
    switch (decision) {
        .off => |why| try w.print("note: rcreduce: the circuit is not reduced: {s}\n", .{why}),
        .on => |p| {
            const r = p.report;
            try w.print("note: rcreduce: fmax {e} Hz: nodes {d} -> {d}, elements {d} -> {d} ({d} merged exactly, {d} quick)\n", .{
                fmax, r.nodes_before, r.nodes_after, r.elements_before, r.elements_after, r.exact, r.quick,
            });
        },
    }
}

// ---- private ----

/// Why element values could change between analysis points, or an analysis
/// is not proven on the reduced circuit; null when neither holds.
fn offReason(nl: *const Netlist) ?[]const u8 {
    const deck = nl.deck;
    if (nl.live.slots.len != 0 or nl.tunable.len != 0)
        return "a .param, .step, .data or Monte Carlo value can change element values between analysis points";
    if (deck.steps.len != 0 or deck.alters.len != 0 or deck.optimize != null or deck.wcd != null or deck.mosra != null)
        return ".step, .alter, optimization, .wcd or .mosra rebuilds or rewrites the circuit between points";
    if (deck.probe_op or deck.save_op != null)
        return "every device's operating point (.probe op, HSPICE .save) is requested";
    for (deck.analyses) |an| {
        if (an.sweep != .none) return "an analysis SWEEP can change element values between points";
        switch (an.kind) {
            .op, .tran, .ac => {},
            // A swept R or C card changes value between points.
            .dc => if (an.args.len > 0 and an.args[0] == .name and (an.args[0].name[0] == 'r' or an.args[0].name[0] == 'c'))
                return ".dc sweeps an R or C card",
            .noise => return ".noise: each resistor's noise contribution changes, so noise runs unreduced",
            else => return "reduction is proven for .op, .dc, .ac and .tran only",
        }
    }
    return null;
}

/// The one positive finite value of a plain two-net R or C card; null for
/// any other card.
fn plainValue(dev: Netlist.View) ?f64 {
    if (dev.kind != 'r' and dev.kind != 'c') return null;
    if (dev.pins.len != 2 or dev.pins[0] == dev.pins[1]) return null;
    if (dev.model != null or dev.kv.len != 0 or dev.positional.len != 1) return null;
    const v = dev.positional[0].number() orelse return null;
    return if (v > 0 and std.math.isFinite(v)) v else null;
}

/// Lowercased words of every output request: the `.save` labels and
/// operating-point names, and the lines of the `.print`-class and
/// `.meas`-class cards. Each line is split twice, on brackets, commas,
/// quotes, `=` and blanks, and again on operators too, so `v(a-b)` names
/// both `a-b` and `a`, `b`.
fn requestTokens(arena: Allocator, nl: *const Netlist) !std.StringHashMapUnmanaged(void) {
    var set: std.StringHashMapUnmanaged(void) = .empty;
    const groups = [_][]const []const u8{ nl.deck.saves, nl.deck.opvar_saves, nl.deck.request_lines };
    var bytes: usize = 0;
    for (groups) |g| for (g) |line| {
        bytes += line.len;
    };
    const lower = try arena.alloc(u8, bytes);
    var at: usize = 0;
    for (groups) |g| for (g) |line| {
        const text = std.ascii.lowerString(lower[at..][0..line.len], line);
        at += line.len;
        for ([_][]const u8{ " \t\r\n(),='\"", " \t\r\n(),='\"+-*/<>|;!:@[]{}&^%~?" }) |seps| {
            var it = std.mem.tokenizeAny(u8, text, seps);
            while (it.next()) |word| try set.put(arena, word, {});
        }
    };
    assert(at == bytes);
    return set;
}

/// Whether `name` is a request token, case-blind. A name too long for the
/// buffer counts as named: when in doubt, keep.
fn named(tokens: std.StringHashMapUnmanaged(void), name: []const u8) bool {
    var buf: [256]u8 = undefined;
    if (name.len > buf.len) return true;
    return tokens.contains(std.ascii.lowerString(buf[0..name.len], name));
}
