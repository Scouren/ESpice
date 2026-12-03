//! TICER node elimination on a flat RC network (B. N. Sheehan, "TICER:
//! Realizable reduction of extracted RC circuits", ICCAD 1999). In: nodes
//! (row 0 is ground), each pinned or free, and two-terminal conductances and
//! capacitances between them. Out: the same tables with free nodes
//! eliminated; a surviving element keeps its caller index only while its ends
//! and value are untouched.
//!
//! The formulas, derived here (the paper could not be opened while this was
//! written; `src/frontend/tests/rcreduce.zig` R2 and R3 prove them). Node N
//! has neighbours k, ground included, joined to it by conductance g_k and
//! capacitance c_k; G = sum g_k, C = sum c_k, tau_N = C / G.
//! - Conductances, the star-mesh transform: g_jk += g_j g_k / G. It is
//!   Gaussian elimination of N's row from G v = i, so DC is exact for any N.
//! - Capacitances, TICER's share: N follows its neighbours quasi-statically,
//!   v_N = sum g_k v_k / G, so a capacitor c_m from N to m carries
//!   c_m (v_N - v_m) = sum_k (c_m g_k / G)(v_k - v_m): c_jk += (g_j c_k + c_j g_k) / G,
//!   the j = k share (a capacitor on one node) dropping out. The exact first
//!   order of the Schur complement also has -g_j g_k C / G^2, a negative
//!   capacitor TICER drops to stay realizable; it is O(omega tau_N) relative,
//!   and it vanishes from every node's first moment when the DC solution is
//!   uniform (one driver, no other path to ground): then C 1 is the ground
//!   capacitance vector, and the share above moves N's ground capacitance onto
//!   its neighbours in exactly the proportion Gaussian elimination moves N's
//!   right-hand side, so the Elmore delay to every kept node is unchanged.
//! - A node with C = 0 is eliminated exactly at every frequency (series and
//!   star merges, a dangling resistor); `reduce` takes those first.
//!
//! Six questions. In: n nodes, m elements; out: the tables, reduced in place.
//! How many: up to the u32 row space; one star at a time, at most
//! `max_neighbours` wide. Widths: node and element handles u32 (`none` the
//! sentinel), half-edge handles 2e + end, values f64 (siemens, farads).
//! Access: a star walk reads one node's incidence list and its neighbours';
//! the quick-node rounds scan every node once per round. Lifetime: one
//! arena, every table sized once in `init` (the element count never grows:
//! `eliminate` refuses a star that would add elements). Parallel: no; the
//! elimination order is a fixed rule, so the result is the same on any
//! thread count.
//!
//! Contents:
//! - `pub const Kind = enum(u8) { g, c }`
//! - `pub const State = enum(u8) { pinned, free, gone }`
//! - `pub const none: u32`
//! - `pub const max_neighbours: u32`
//! - `pub const Network = struct`
//! - `pub const Stats = struct`
//! - `pub fn init(arena: Allocator, state: []State, a: []const u32, b: []const u32, kind: []const Kind, val: []const f64) !Network`
//! - `pub fn reduce(net: *Network, tau_max: f64) Stats`
//! - `pub fn isAlive(net: *const Network, e: u32) bool`

const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;

/// An element is a conductance (siemens) or a capacitance (farads).
pub const Kind = enum(u8) { g, c };

/// A node's role: `pinned` stays, `free` may go, `gone` went.
pub const State = enum(u8) { pinned, free, gone };

/// Missing handle in every u32 index space here.
pub const none: u32 = std.math.maxInt(u32);

/// The most neighbours, ground included, a node may have and still be
/// eliminated: its star-mesh can add up to n(n-1)/2 conductances and as
/// many capacitances. Also the size of `eliminate`'s stack scratch.
pub const max_neighbours: u32 = 8;

/// The network under reduction: node, element and half-edge tables, each
/// sized once by `init`. Element e's end `a` is never ground; `a[e] == none`
/// marks a free row. Half-edge 2e is e at `a`, 2e + 1 e at `b`; a node's
/// incidence list threads its half-edges (ground has none).
pub const Network = struct {
    /// Per node: its role, which `reduce` moves from free to gone only.
    state: []State,
    /// Per node: first half-edge of its incidence list, or `none`.
    head: []u32,
    /// Per node: its index in the star being walked; `none` between walks.
    slot: []u32,
    /// Per node: the quick-node round in which a neighbour last went.
    touched: []u32,
    /// Per node: scratch for the quick-node rounds (candidate ids, taus).
    order: []u32,
    tau: []f64,
    /// Per element: ends, kind, value and caller index (`none` once merged,
    /// changed or made here).
    a: []u32,
    b: []u32,
    kind: []Kind,
    val: []f64,
    origin: []u32,
    /// Per half-edge: incidence list links.
    next: []u32,
    prev: []u32,
    /// Free element rows, a stack.
    free: []u32,
    free_len: u32,
    /// Live element rows.
    alive: u32,
};

/// Nodes `reduce` eliminated: with no capacitance (exact at every
/// frequency) and as TICER quick nodes; and the quick-node rounds run.
pub const Stats = struct { exact: u32 = 0, quick: u32 = 0, rounds: u32 = 0 };

/// One node's star: its distinct neighbours with the conductance and
/// capacitance joining each, and the totals.
const Star = struct {
    len: u32 = 0,
    node: [max_neighbours]u32 = undefined,
    g: [max_neighbours]f64 = undefined,
    c: [max_neighbours]f64 = undefined,
    /// Elements incident to the centre.
    elements: u32 = 0,
    sum_g: f64 = 0,
    sum_c: f64 = 0,
};

/// Loads `state.len` nodes and the elements (a[i], b[i], kind[i], val[i]),
/// caller index i, into tables in `arena`, merging parallel elements of one
/// kind (their sum, in caller order, with origin `none`). `state` is kept
/// and updated by `reduce`. Asserts that ground (row 0) is pinned, that the
/// columns are one length, that each element joins two distinct nodes in
/// range and that every value is positive and finite.
pub fn init(arena: Allocator, state: []State, a: []const u32, b: []const u32, kind: []const Kind, val: []const f64) !Network {
    const n: u32 = @intCast(state.len);
    assert(n >= 1 and state[0] == .pinned);
    assert(a.len == b.len and a.len == kind.len and a.len == val.len);
    assert(a.len < none / 2);
    for (a, b, val) |x, y, v| assert(x != y and x < n and y < n and v > 0 and std.math.isFinite(v));

    // Parallel elements sort next to each other: by (upper end, lower end,
    // kind, caller index), a total order, so the merge is deterministic.
    const idx = try arena.alloc(u32, a.len);
    for (idx, 0..) |*i, k| i.* = @intCast(k);
    const Order = struct {
        a: []const u32,
        b: []const u32,
        kind: []const Kind,
        fn key(o: @This(), i: u32) [4]u64 {
            return .{ @max(o.a[i], o.b[i]), @min(o.a[i], o.b[i]), @backingInt(o.kind[i]), i };
        }
        fn less(o: @This(), x: u32, y: u32) bool {
            const kx = o.key(x);
            const ky = o.key(y);
            return std.mem.order(u64, &kx, &ky) == .lt;
        }
    };
    const order: Order = .{ .a = a, .b = b, .kind = kind };
    std.mem.sortUnstable(u32, idx, order, Order.less);
    var runs: u32 = 0;
    for (idx, 0..) |i, k| {
        if (k == 0 or !sameSlot(order.key(idx[k - 1]), order.key(i))) runs += 1;
    }

    var net: Network = .{
        .state = state,
        .head = try arena.alloc(u32, n),
        .slot = try arena.alloc(u32, n),
        .touched = try arena.alloc(u32, n),
        .order = try arena.alloc(u32, n),
        .tau = try arena.alloc(f64, n),
        .a = try arena.alloc(u32, runs),
        .b = try arena.alloc(u32, runs),
        .kind = try arena.alloc(Kind, runs),
        .val = try arena.alloc(f64, runs),
        .origin = try arena.alloc(u32, runs),
        .next = try arena.alloc(u32, 2 * @as(usize, runs)),
        .prev = try arena.alloc(u32, 2 * @as(usize, runs)),
        .free = try arena.alloc(u32, runs),
        .free_len = 0,
        .alive = 0,
    };
    @memset(net.head, none);
    @memset(net.slot, none);
    @memset(net.touched, 0);
    for (idx, 0..) |i, k| {
        const key = order.key(i);
        if (k != 0 and sameSlot(order.key(idx[k - 1]), key)) {
            const e = net.alive - 1;
            net.val[e] += val[i];
            net.origin[e] = none;
            continue;
        }
        const e = net.alive;
        net.a[e] = @intCast(key[0]);
        net.b[e] = @intCast(key[1]);
        net.kind[e] = kind[i];
        net.val[e] = val[i];
        net.origin[e] = i;
        link(&net, e);
        net.alive += 1;
    }
    assert(net.alive == runs);
    return net;
}

/// Eliminates free nodes, the capacitance-free ones first (id order, swept
/// until a sweep removes none), then TICER quick nodes, tau_N < `tau_max`:
/// each round sorts the candidates by (tau, id) and skips a node a neighbour
/// of which went earlier in the round, its tau being stale. A node goes only
/// when it has at most `max_neighbours` neighbours, its star adds no more
/// elements than it removes and no more new node pairs (matrix entries) than
/// it has non-ground neighbours, and it leaves no node without an element.
/// Asserts that `tau_max` is not negative (NaN included).
pub fn reduce(net: *Network, tau_max: f64) Stats {
    assert(tau_max >= 0);
    const n: u32 = @intCast(net.state.len);
    const alive_before = net.alive;
    var stats: Stats = .{};

    var sweep: u32 = 0;
    while (sweep < n) : (sweep += 1) {
        var removed: u32 = 0;
        for (1..n) |x| {
            if (net.state[x] == .free and eliminate(net, @intCast(x), 0, 0)) removed += 1;
        }
        stats.exact += removed;
        if (removed == 0) break;
    }

    var round: u32 = 1;
    while (round <= n) : (round += 1) {
        var count: u32 = 0;
        for (1..n) |x| {
            if (net.state[x] != .free) continue;
            const s = gather(net, @intCast(x)) orelse continue;
            if (!(s.sum_g > 0)) continue;
            const tau = s.sum_c / s.sum_g;
            if (!(tau < tau_max)) continue;
            net.tau[x] = tau;
            net.order[count] = @intCast(x);
            count += 1;
        }
        const ByTau = struct {
            fn less(tau: []const f64, x: u32, y: u32) bool {
                return tau[x] < tau[y] or (tau[x] == tau[y] and x < y);
            }
        };
        std.mem.sortUnstable(u32, net.order[0..count], @as([]const f64, net.tau), ByTau.less);
        var removed: u32 = 0;
        for (net.order[0..count]) |x| {
            if (net.touched[x] == round) continue;
            if (eliminate(net, x, tau_max, round)) removed += 1;
        }
        stats.quick += removed;
        stats.rounds = round;
        if (removed == 0) break;
    }
    assert(net.alive <= alive_before);
    assert(net.alive + net.free_len == net.a.len);
    return stats;
}

/// Whether element row `e` holds an element. Asserts that `e` is a row.
pub fn isAlive(net: *const Network, e: u32) bool {
    assert(e < net.a.len);
    return net.a[e] != none;
}

// ---- private ----

/// Two sort keys name the same (upper end, lower end, kind) slot.
fn sameSlot(x: [4]u64, y: [4]u64) bool {
    return x[0] == y[0] and x[1] == y[1] and x[2] == y[2];
}

/// The star of node `x`, or null past `max_neighbours` neighbours. Leaves
/// every `slot` at `none`.
fn gather(net: *Network, x: u32) ?Star {
    assert(x != 0 and x < net.state.len);
    var s: Star = .{};
    defer for (s.node[0..s.len]) |o| {
        net.slot[o] = none;
    };
    var h = net.head[x];
    var steps: usize = 0;
    while (h != none) : (h = net.next[h]) {
        steps += 1;
        assert(steps <= net.next.len);
        const e = h >> 1;
        const o = if (h & 1 == 0) net.b[e] else net.a[e];
        assert(o != x);
        if (net.slot[o] == none) {
            if (s.len == max_neighbours) return null;
            net.slot[o] = s.len;
            s.node[s.len] = o;
            s.g[s.len] = 0;
            s.c[s.len] = 0;
            s.len += 1;
        }
        switch (net.kind[e]) {
            .g => s.g[net.slot[o]] += net.val[e],
            .c => s.c[net.slot[o]] += net.val[e],
        }
        s.elements += 1;
    }
    for (s.g[0..s.len], s.c[0..s.len]) |g, c| {
        s.sum_g += g;
        s.sum_c += c;
    }
    return s;
}

/// Eliminates free node `x` when C <= `tau_max` G and the bounds `reduce`
/// names hold; marks its neighbours touched in `round`. True when it went.
fn eliminate(net: *Network, x: u32, tau_max: f64, round: u32) bool {
    assert(net.state[x] == .free);
    const s = gather(net, x) orelse return false;
    if (!(s.sum_g > 0) or !(s.sum_c <= tau_max * s.sum_g)) return false;
    const len = s.len;

    // The elements already joining two neighbours, by (j, k, kind), and per
    // neighbour how many of its elements avoid x.
    var exist: [max_neighbours * max_neighbours * 2]u32 = @splat(none);
    var others: [max_neighbours]u32 = @splat(0);
    for (s.node[0..len], 0..) |o, k| net.slot[o] = @intCast(k);
    defer for (s.node[0..len]) |o| {
        net.slot[o] = none;
    };
    for (s.node[0..len], 0..) |o, j| {
        if (o == 0) continue; // ground lists nothing; its elements sit on their other end
        var h = net.head[o];
        var steps: usize = 0;
        while (h != none) : (h = net.next[h]) {
            steps += 1;
            assert(steps <= net.next.len);
            const e = h >> 1;
            const p = if (h & 1 == 0) net.b[e] else net.a[e];
            if (p == x) continue;
            others[j] += 1;
            const k = net.slot[p];
            if (k == none) continue;
            exist[pairSlot(@intCast(j), k, net.kind[e])] = e;
            exist[pairSlot(k, @intCast(j), net.kind[e])] = e;
        }
    }
    // A dangling star leaves its one neighbour; refuse when that empties it.
    if (len == 1 and s.node[0] != 0 and others[0] == 0) return false;

    // The bounds: no more elements, no more node pairs than non-ground neighbours.
    var new_elements: u32 = 0;
    var new_pairs: u32 = 0;
    var nodes: u32 = 0;
    for (s.node[0..len]) |o| nodes += @intFromBool(o != 0);
    for (0..len) |j| for (j + 1..len) |k| {
        const d = shares(&s, @intCast(j), @intCast(k));
        const eg = exist[pairSlot(@intCast(j), @intCast(k), .g)];
        const ec = exist[pairSlot(@intCast(j), @intCast(k), .c)];
        new_elements += @as(u32, @intFromBool(d[0] > 0 and eg == none)) + @intFromBool(d[1] > 0 and ec == none);
        if (s.node[j] != 0 and s.node[k] != 0 and eg == none and ec == none and (d[0] > 0 or d[1] > 0)) new_pairs += 1;
    };
    if (new_elements > s.elements or new_pairs > nodes) return false;

    // Commit: drop the star's elements, then add each share to the element
    // joining its pair, or to a row the drop freed.
    const alive_before = net.alive;
    var drops: u32 = 0;
    while (net.head[x] != none) : (drops += 1) {
        assert(drops < s.elements);
        drop(net, net.head[x] >> 1);
    }
    for (0..len) |j| for (j + 1..len) |k| {
        const d = shares(&s, @intCast(j), @intCast(k));
        for ([2]Kind{ .g, .c }, d) |kind, v| {
            if (!(v > 0)) continue;
            const e = exist[pairSlot(@intCast(j), @intCast(k), kind)];
            if (e != none) {
                net.val[e] += v;
                net.origin[e] = none;
                continue;
            }
            assert(net.free_len > 0);
            net.free_len -= 1;
            const f = net.free[net.free_len];
            net.a[f] = @max(s.node[j], s.node[k]);
            net.b[f] = @min(s.node[j], s.node[k]);
            net.kind[f] = kind;
            net.val[f] = v;
            net.origin[f] = none;
            link(net, f);
            net.alive += 1;
        }
    };
    net.state[x] = .gone;
    for (s.node[0..len]) |o| net.touched[o] = round;
    assert(net.head[x] == none);
    assert(net.alive <= alive_before);
    return true;
}

/// The conductance and capacitance star `s` adds between its neighbours j
/// and k: g_j g_k / G and (g_j c_k + c_j g_k) / G.
fn shares(s: *const Star, j: u32, k: u32) [2]f64 {
    assert(j < s.len and k < s.len and j != k);
    return .{ s.g[j] * s.g[k] / s.sum_g, (s.g[j] * s.c[k] + s.c[j] * s.g[k]) / s.sum_g };
}

/// Index of (j, k, kind) in `eliminate`'s scratch.
fn pairSlot(j: u32, k: u32, kind: Kind) usize {
    assert(j < max_neighbours and k < max_neighbours);
    return (@as(usize, j) * max_neighbours + k) * 2 + @backingInt(kind);
}

/// Threads element `e`'s half-edges onto its ends' lists (ground's none).
fn link(net: *Network, e: u32) void {
    assert(net.a[e] != 0 and net.a[e] != net.b[e]);
    for ([2]u32{ net.a[e], net.b[e] }, 0..) |node, end| {
        if (node == 0) continue;
        const h = 2 * e + @as(u32, @intCast(end));
        net.next[h] = net.head[node];
        net.prev[h] = none;
        if (net.head[node] != none) net.prev[net.head[node]] = h;
        net.head[node] = h;
    }
}

/// Unthreads element `e` and frees its row.
fn drop(net: *Network, e: u32) void {
    assert(net.a[e] != none);
    for ([2]u32{ net.a[e], net.b[e] }, 0..) |node, end| {
        if (node == 0) continue;
        const h = 2 * e + @as(u32, @intCast(end));
        if (net.prev[h] != none) net.next[net.prev[h]] = net.next[h] else net.head[node] = net.next[h];
        if (net.next[h] != none) net.prev[net.next[h]] = net.prev[h];
    }
    net.a[e] = none;
    net.free[net.free_len] = e;
    net.free_len += 1;
    net.alive -= 1;
}
