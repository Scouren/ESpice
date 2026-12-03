//! Nested dissection on the symmetrized pattern of one block: a CSC pattern
//! in, the elimination order q (q[k] = column eliminated at step k) out, all
//! scratch from the caller's `Ws` slab, so it also runs at comptime.
//!
//! Recursive bisection by vertex separators: a breadth-first level structure
//! from a pseudo-peripheral vertex, its median level as the separator,
//! thinned, then improved by bounded Fiduccia-Mattheyses passes that move
//! one separator vertex into a part and pull its neighbours on the other
//! side into the separator. Each part is ordered first, the separator last
//! (Karypis and Kumar §7); parts at or below `leaf` vertices, and parts no
//! level structure splits, go to AMD; disconnected parts split into their
//! components; rows as dense as AMD's dense rows go last.
//! Cites: Karypis and Kumar, "A fast and high quality multilevel scheme for
//! partitioning irregular graphs", SIAM J. Sci. Comput. 20(1), 1998: §4.2
//! (FM gains, locked vertices, a pass that stops after x moves without
//! improvement and rolls back to the best), §4.3 (growing a part by BFS),
//! §7 (A, then B, then the separator; ND trees are bushier than MMD's).
//! From memory, unverified: the pseudo-peripheral search (George and Liu,
//! "An implementation of a pseudoperipheral node finder", ACM TOMS 5(3),
//! 1979) and the separator move itself (METIS's node refinement).
//!
//! Contents:
//! - `pub const default_leaf: u32 = 128`
//! - `pub fn wsSize(n: usize, nnz: usize) usize`
//! - `pub fn nd(n: u32, col_ptr: []const u32, row_idx: []const u32, q: []u32, ws: *Ws, leaf: u32) Error!void`

const std = @import("std");
const assert = std.debug.assert;
const order_ws = @import("order_ws.zig");
const amd = @import("amd.zig").amd;
const Ws = order_ws.Ws;
const Error = order_ws.Error;

/// Parts of at most this many vertices are ordered by AMD.
pub const default_leaf: u32 = 128;

const NONE: u32 = std.math.maxInt(u32);

// `side` values: the two parts, the separator, and outside the current part.
const A: u32 = 0;
const B: u32 = 1;
const S: u32 = 2;
const OUT: u32 = 3;

// Pseudo-peripheral search: BFS restarts before the first root is kept.
const ppn_iters = 8;
// FM: passes per bisection, and moves without a new best before a pass stops.
const fm_passes = 4;
const fm_stall = 64;
// A move may grow a part to max(its start size, 11/20 of the vertices).
const balance_num = 11;
const balance_den = 20;

// The bisection's tables, one word per vertex unless noted, and its steps.
const State = struct {
    col_ptr: []const u32,
    row_idx: []const u32,
    xadj: []u32,
    adj: []u32, // symmetric adjacency, no self loops, no repeats
    side: []u32, // A, B, S, or OUT for vertices outside the current part
    level: []u32, // BFS level; local index while a leaf is built
    queue: []u32,
    sep: []u32, // separator members, swap-removed through `spos`
    spos: []u32,
    lock: []u32, // = epoch: moved in the current FM pass
    log: []u32, // FM pass: vertex | old side << 30, undone to the best
    ws: *Ws,
    epoch: u32 = 0,

    fn deg(st: *const State, v: u32) u32 {
        return st.xadj[v + 1] - st.xadj[v];
    }

    fn nbrs(st: *const State, v: u32) []const u32 {
        return st.adj[st.xadj[v]..st.xadj[v + 1]];
    }

    // A + A^T without the diagonal and with each edge once, in `xadj`/`adj`.
    fn symmetrize(st: *State, n: u32) void {
        const cp = st.col_ptr;
        @memset(st.xadj, 0);
        for (0..n) |j| for (st.row_idx[cp[j]..cp[j + 1]]) |r| if (r != j) {
            st.xadj[j + 1] += 1;
            st.xadj[r + 1] += 1;
        };
        for (1..n + 1) |k| st.xadj[k] += st.xadj[k - 1];
        const fill = st.queue; // per-vertex write cursor
        @memcpy(fill, st.xadj[0..n]);
        for (0..n) |j| for (st.row_idx[cp[j]..cp[j + 1]]) |r| if (r != j) {
            st.adj[fill[j]] = r;
            fill[j] += 1;
            st.adj[fill[r]] = @intCast(j);
            fill[r] += 1;
        };
        // Drop repeats in place: writes never pass reads.
        const seen = st.level; // = v: already kept for v
        var w: u32 = 0;
        var start: u32 = 0;
        for (0..n) |v| {
            const end = st.xadj[v + 1];
            st.xadj[v] = w;
            for (start..end) |p| {
                const u = st.adj[p];
                if (seen[u] == v) continue;
                seen[u] = @intCast(v);
                st.adj[w] = u;
                w += 1;
            }
            start = end;
        }
        st.xadj[n] = w;
        st.ws.ops += 2 * @as(u64, cp[n]) + w;
        @memset(seen, NONE);
    }

    // Orders `part` (side != OUT) by AMD on its sub-pattern of A.
    fn leafAmd(st: *State, part: []u32) Error!void {
        const m: u32 = @intCast(part.len);
        if (m == 1) return;
        const mark = st.ws.mark();
        defer st.ws.release(mark);
        for (part, 0..) |v, j| st.level[v] = @intCast(j);
        var sub_nnz: u32 = 0;
        for (part) |v| for (st.row_idx[st.col_ptr[v]..st.col_ptr[v + 1]]) |r| {
            sub_nnz += @intFromBool(st.side[r] != OUT);
        };
        const scp = try st.ws.alloc(m + 1);
        const sri = try st.ws.alloc(sub_nnz);
        const sq = try st.ws.alloc(m);
        var w: u32 = 0;
        scp[0] = 0;
        for (part, 0..) |v, j| {
            for (st.row_idx[st.col_ptr[v]..st.col_ptr[v + 1]]) |r| if (st.side[r] != OUT) {
                sri[w] = st.level[r];
                w += 1;
            };
            scp[j + 1] = w;
        }
        st.ws.ops += w;
        try amd(m, scp, sri, sq, st.ws);
        for (sq, 0..) |lj, k| st.queue[k] = part[lj];
        @memcpy(part, st.queue[0..m]);
        for (part) |v| st.level[v] = NONE;
    }

    // Splits `part` (= q[lo..]) and pushes the pieces; returns the new
    // stack top. Components when it is disconnected; otherwise A, B and
    // the separator, or AMD when no level structure separates it.
    fn split(st: *State, part: []u32, lo: u32, stack: []u32, sp_in: usize) Error!usize {
        var sp = sp_in;
        const m: u32 = @intCast(part.len);
        var reached = st.bfs(part, part[0]);
        if (reached < m) {
            // Every component, in discovery order, as its own part.
            stack[sp] = lo;
            stack[sp + 1] = lo + reached;
            sp += 2;
            var start = reached;
            for (part) |v| if (st.level[v] == NONE) {
                const end = st.bfsFrom(v, start);
                stack[sp] = lo + start;
                stack[sp + 1] = lo + end;
                sp += 2;
                start = end;
            };
            assert(start == m);
            @memcpy(part, st.queue[0..m]);
            for (part) |v| st.level[v] = NONE;
            return sp;
        }

        // Pseudo-peripheral root: restart from the thinnest vertex of the
        // deepest level while the depth grows.
        var root = part[0];
        var deep = st.depth(m);
        for (0..ppn_iters) |_| {
            var cand = NONE;
            var cdeg: u32 = NONE;
            var k = m;
            while (k > 0 and st.level[st.queue[k - 1]] == deep - 1) : (k -= 1) {
                const v = st.queue[k - 1];
                const d = st.partDeg(v);
                if (d <= cdeg) {
                    cdeg = d;
                    cand = v;
                }
            }
            reached = st.bfs(part, cand);
            assert(reached == m);
            const d2 = st.depth(m);
            if (d2 <= deep) break;
            root = cand;
            deep = d2;
        }
        reached = st.bfs(part, root);
        assert(reached == m and st.depth(m) == deep);
        if (deep < 3) return st.giveUp(part, sp);

        // The median level separates the levels above it from those below.
        var l = st.level[st.queue[m / 2]];
        l = std.math.clamp(l, 1, deep - 2);
        for (part) |v| st.side[v] = if (st.level[v] < l) A else if (st.level[v] > l) B else S;
        st.thin(part);
        st.refine(part);
        for (part) |v| st.level[v] = NONE;

        var na: u32 = 0;
        var nb: u32 = 0;
        for (part) |v| {
            na += @intFromBool(st.side[v] == A);
            nb += @intFromBool(st.side[v] == B);
        }
        const ns = m - na - nb;
        if (na == 0 or nb == 0 or 2 * ns > m) return st.giveUp(part, sp);
        var w: u32 = 0;
        inline for (.{ A, B, S }) |want| for (part) |v| if (st.side[v] == want) {
            st.queue[w] = v;
            w += 1;
        };
        assert(w == m);
        @memcpy(part, st.queue[0..m]);
        stack[sp] = lo;
        stack[sp + 1] = lo + na;
        stack[sp + 2] = lo + na;
        stack[sp + 3] = lo + na + nb;
        return sp + 4;
    }

    // No useful separator: AMD orders the whole part.
    fn giveUp(st: *State, part: []u32, sp: usize) Error!usize {
        for (part) |v| {
            st.side[v] = A;
            st.level[v] = NONE;
        }
        try st.leafAmd(part);
        return sp;
    }

    // BFS over `part` from `root`; returns the vertices reached, in
    // `queue[0..]` with their levels.
    fn bfs(st: *State, part: []const u32, root: u32) u32 {
        for (part) |v| st.level[v] = NONE;
        return st.bfsFrom(root, 0);
    }

    // BFS from `root` appended at queue[start..]; returns the new end.
    fn bfsFrom(st: *State, root: u32, start: u32) u32 {
        st.level[root] = 0;
        st.queue[start] = root;
        var head = start;
        var tail = start + 1;
        while (head < tail) : (head += 1) {
            const v = st.queue[head];
            const nv = st.nbrs(v);
            st.ws.ops += nv.len;
            for (nv) |u| if (st.side[u] != OUT and st.level[u] == NONE) {
                st.level[u] = st.level[v] + 1;
                st.queue[tail] = u;
                tail += 1;
            };
        }
        return tail;
    }

    // Levels of the last BFS over all m vertices of a part.
    fn depth(st: *const State, m: u32) u32 {
        return st.level[st.queue[m - 1]] + 1;
    }

    fn partDeg(st: *State, v: u32) u32 {
        var d: u32 = 0;
        const nv = st.nbrs(v);
        st.ws.ops += nv.len;
        for (nv) |u| d += @intFromBool(st.side[u] != OUT);
        return d;
    }

    // Separator vertices with no neighbour in B join A; then those with no
    // neighbour in A join B. Either move keeps S a separator.
    fn thin(st: *State, part: []const u32) void {
        inline for (.{ .{ B, A }, .{ A, B } }) |pair| for (part) |v| if (st.side[v] == S) {
            const nv = st.nbrs(v);
            st.ws.ops += nv.len;
            for (nv) |u| {
                if (st.side[u] == pair[0]) break;
            } else st.side[v] = pair[1];
        };
    }

    // Bounded FM passes on the separator (see the header); keeps the best
    // separator seen: fewest vertices, then the smaller larger part.
    fn refine(st: *State, part: []const u32) void {
        const m: u32 = @intCast(part.len);
        var cnt = st.recount(part);
        const share: u32 = @intCast(@as(u64, m) * balance_num / balance_den);
        const max_part = @max(@max(cnt[A], cnt[B]), share);
        for (0..fm_passes) |_| {
            st.epoch += 1;
            assert(st.epoch != 0);
            const start_ns = cnt[S];
            const start_big = @max(cnt[A], cnt[B]);
            var best_ns = start_ns;
            var best_big = start_big;
            var best_log: usize = 0;
            var log_len: usize = 0;
            var stall: u32 = 0;
            var moves: u32 = 0;
            while (moves < m and stall < fm_stall) : (moves += 1) {
                // The unlocked separator vertex whose move pulls the fewest.
                var pick = NONE;
                var pick_to: u32 = A;
                var pick_pull: u32 = NONE;
                var pick_big: u32 = NONE;
                for (st.sep[0..cnt[S]]) |v| {
                    if (st.lock[v] == st.epoch) continue;
                    inline for (.{ A, B }) |to| {
                        const other = 1 - to;
                        var pull: u32 = 0;
                        const nv = st.nbrs(v);
                        st.ws.ops += nv.len;
                        for (nv) |u| pull += @intFromBool(st.side[u] == other);
                        const grown = cnt[to] + 1;
                        const big = @max(grown, cnt[other] - @min(pull, cnt[other]));
                        if (grown <= max_part and pull < cnt[other] and
                            (pull < pick_pull or (pull == pick_pull and big < pick_big)))
                        {
                            pick = v;
                            pick_to = to;
                            pick_pull = pull;
                            pick_big = big;
                        }
                    }
                }
                if (pick == NONE) break;
                if (log_len + 1 + st.deg(pick) > st.log.len) break;
                const other = 1 - pick_to;
                st.log[log_len] = pick | S << 30;
                log_len += 1;
                st.lock[pick] = st.epoch;
                st.sepRemove(pick, &cnt);
                st.side[pick] = pick_to;
                cnt[pick_to] += 1;
                for (st.nbrs(pick)) |u| if (st.side[u] == other) {
                    st.log[log_len] = u | other << 30;
                    log_len += 1;
                    cnt[other] -= 1;
                    st.side[u] = S;
                    st.sep[cnt[S]] = u;
                    st.spos[u] = cnt[S];
                    cnt[S] += 1;
                };
                const big = @max(cnt[A], cnt[B]);
                if (cnt[S] < best_ns or (cnt[S] == best_ns and big < best_big)) {
                    best_ns = cnt[S];
                    best_big = big;
                    best_log = log_len;
                    stall = 0;
                } else stall += 1;
            }
            // Undo every move after the best.
            while (log_len > best_log) {
                log_len -= 1;
                const e = st.log[log_len];
                st.side[e & (1 << 30) - 1] = e >> 30;
            }
            cnt = st.recount(part);
            assert(cnt[S] == best_ns);
            if (best_ns == start_ns and best_big == start_big) break;
        }
    }

    fn sepRemove(st: *State, v: u32, cnt: *[3]u32) void {
        const at = st.spos[v];
        assert(st.sep[at] == v);
        cnt[S] -= 1;
        const last = st.sep[cnt[S]];
        st.sep[at] = last;
        st.spos[last] = at;
    }

    // Part sizes, and the separator list rebuilt in `part` order.
    fn recount(st: *State, part: []const u32) [3]u32 {
        var cnt: [3]u32 = .{ 0, 0, 0 };
        for (part) |v| {
            const s = st.side[v];
            assert(s <= S);
            if (s == S) {
                st.sep[cnt[S]] = v;
                st.spos[v] = cnt[S];
            }
            cnt[s] += 1;
        }
        return cnt;
    }
};

/// Slab words `nd` takes on an n x n pattern with nnz entries, AMD on its
/// largest part included.
pub fn wsSize(n: usize, nnz: usize) usize {
    return 48 * n + 8 * nnz + 32;
}

/// Writes q[k] = the column eliminated at step k of nested dissection on the
/// pattern's A + A^T. Parts of at most `leaf` vertices are ordered by AMD.
/// Deterministic. Restores `ws` on return; `OutOfWorkspace` when the slab
/// is shorter than `wsSize`. Asserts that `q` has n entries, `col_ptr`
/// n + 1, `leaf` is positive and n is below 2^30.
pub fn nd(n: u32, col_ptr: []const u32, row_idx: []const u32, q: []u32, ws: *Ws, leaf: u32) Error!void {
    if (n == 0) return;
    assert(q.len == n);
    assert(col_ptr.len == @as(usize, n) + 1);
    assert(leaf >= 1);
    assert(n < 1 << 30); // the move log packs a side into the top two bits
    const base = ws.mark();
    defer ws.release(base);

    var st: State = .{
        .col_ptr = col_ptr,
        .row_idx = row_idx,
        .xadj = try ws.alloc(n + 1),
        .adj = try ws.alloc(2 * @as(usize, col_ptr[n])),
        .side = try ws.allocSet(n, OUT),
        .level = try ws.allocSet(n, NONE),
        .queue = try ws.alloc(n),
        .sep = try ws.alloc(n),
        .spos = try ws.alloc(n),
        .lock = try ws.allocSet(n, 0),
        .log = try ws.alloc(n),
        .ws = ws,
    };
    st.symmetrize(n);

    // Dense rows leave the graph and go last, as in AMD.
    const isq: u32 = std.math.sqrt(n);
    const dense: u32 = @max(@as(u32, 16), 10 * isq);
    var nn: u32 = 0;
    for (0..n) |v| if (st.deg(@intCast(v)) < dense) {
        q[nn] = @intCast(v);
        nn += 1;
    };
    var tail = nn;
    for (0..n) |v| if (st.deg(@intCast(v)) >= dense) {
        q[tail] = @intCast(v);
        tail += 1;
    };
    assert(tail == n);

    // Pending parts as (lo, hi) ranges of q; they are disjoint and
    // nonempty, so at most n are pending.
    const stack = try ws.alloc(2 * @as(usize, n));
    var sp: usize = 0;
    if (nn > 0) {
        stack[0] = 0;
        stack[1] = nn;
        sp = 2;
    }
    // Each part either becomes final or splits into smaller nonempty parts
    // plus a nonempty separator or into components: at most 2n parts.
    var parts: u32 = 0;
    while (sp > 0) : (parts += 1) {
        assert(parts < 2 * n);
        sp -= 2;
        const lo = stack[sp];
        const hi = stack[sp + 1];
        assert(lo < hi and hi <= nn);
        const part = q[lo..hi];
        for (part) |v| st.side[v] = A;
        defer for (part) |v| {
            st.side[v] = OUT;
        };
        if (hi - lo <= leaf) {
            try st.leafAmd(part);
            continue;
        }
        sp = try st.split(part, lo, stack, sp);
    }
    for (st.side) |s| assert(s == OUT);
}

// ---- tests ----

const testing = std.testing;
const order_mod = @import("order.zig");
const SparseLu = @import("sparse_lu.zig").SparseLu;
const direct = @import("direct.zig");
const Prediction = order_mod.Prediction;

/// A CSC pattern with a full diagonal, owned by the test.
const Pat = struct {
    n: u32,
    col_ptr: []u32,
    row_idx: []u32,

    fn deinit(p: Pat, gpa: std.mem.Allocator) void {
        gpa.free(p.col_ptr);
        gpa.free(p.row_idx);
    }

    fn nnz(p: Pat) u32 {
        return p.col_ptr[p.n];
    }
};

/// The pattern with A(i, j) for each edge (i, j), A(j, i) too when `sym`,
/// and the full diagonal; repeats merge.
fn build(gpa: std.mem.Allocator, n: u32, edges: []const [2]u32, sym: bool) !Pat {
    var keys: std.ArrayList(u64) = .empty;
    defer keys.deinit(gpa);
    for (0..n) |v| try keys.append(gpa, @as(u64, v) << 32 | v);
    for (edges) |e| {
        try keys.append(gpa, @as(u64, e[1]) << 32 | e[0]);
        if (sym) try keys.append(gpa, @as(u64, e[0]) << 32 | e[1]);
    }
    std.mem.sort(u64, keys.items, {}, std.sort.asc(u64));
    const col_ptr = try gpa.alloc(u32, n + 1);
    errdefer gpa.free(col_ptr);
    var rows: std.ArrayList(u32) = .empty;
    errdefer rows.deinit(gpa);
    @memset(col_ptr, 0);
    var prev: u64 = std.math.maxInt(u64);
    for (keys.items) |k| {
        if (k == prev) continue;
        prev = k;
        try rows.append(gpa, @truncate(k));
        col_ptr[(k >> 32) + 1] += 1;
    }
    for (1..n + 1) |j| col_ptr[j] += col_ptr[j - 1];
    return .{ .n = n, .col_ptr = col_ptr, .row_idx = try rows.toOwnedSlice(gpa) };
}

/// Graph shapes the tests draw from.
const Shape = enum { grid2, grid3, random, tree, chain, ring, rails };

/// Edges of a `shape` graph sized by `a`, `b`, `c`; `r` draws the random ones.
fn edgesOf(gpa: std.mem.Allocator, shape: Shape, a: u32, b: u32, c: u32, r: std.Random) !struct { n: u32, e: std.ArrayList([2]u32) } {
    var e: std.ArrayList([2]u32) = .empty;
    errdefer e.deinit(gpa);
    const n: u32 = switch (shape) {
        .grid2 => a * b,
        .grid3 => a * b * c,
        else => a,
    };
    switch (shape) {
        .grid2, .grid3 => for (0..c) |z| for (0..b) |y| for (0..a) |x| {
            const v: u32 = @intCast(x + a * (y + b * z));
            if (x + 1 < a) try e.append(gpa, .{ v, v + 1 });
            if (y + 1 < b) try e.append(gpa, .{ v, v + a });
            if (z + 1 < c) try e.append(gpa, .{ v, v + a * b });
        },
        .random => for (0..n * b / 2) |_| try e.append(gpa, .{ r.uintLessThan(u32, n), r.uintLessThan(u32, n) }),
        .tree => for (1..n) |v| try e.append(gpa, .{ @intCast(v), r.uintLessThan(u32, @intCast(v)) }),
        .chain, .ring, .rails => {
            // A chain with skip couplings; a ring closes it; rails (the last
            // b vertices) couple to most chain vertices, as supply nodes do.
            const m = if (shape == .rails) n - b else n;
            for (1..m) |v| {
                try e.append(gpa, .{ @intCast(v - 1), @intCast(v) });
                if (v >= 2 and r.float(f64) < 0.3) try e.append(gpa, .{ @intCast(v - 2), @intCast(v) });
            }
            if (shape == .ring) try e.append(gpa, .{ 0, n - 1 });
            for (m..n) |rl| for (0..m) |v| if (r.float(f64) < 0.7) try e.append(gpa, .{ @intCast(rl), @intCast(v) });
        },
    }
    if (shape == .grid2) assert(c == 1);
    return .{ .n = n, .e = e };
}

/// The t-th seeded graph: every shape in turn, at most 400 vertices, some
/// random ones unsymmetric.
fn seeded(gpa: std.mem.Allocator, t: usize, r: std.Random) !Pat {
    const shape: Shape = @fromBackingInt(@intCast(t % 7));
    const g = switch (shape) {
        .grid2 => try edgesOf(gpa, shape, r.intRangeAtMost(u32, 1, 20), r.intRangeAtMost(u32, 1, 20), 1, r),
        .grid3 => try edgesOf(gpa, shape, r.intRangeAtMost(u32, 1, 7), r.intRangeAtMost(u32, 1, 7), r.intRangeAtMost(u32, 1, 7), r),
        .random => try edgesOf(gpa, shape, r.intRangeAtMost(u32, 1, 300), r.intRangeAtMost(u32, 1, 6), 0, r),
        .tree, .chain, .ring => try edgesOf(gpa, shape, r.intRangeAtMost(u32, 3, 300), 0, 0, r),
        .rails => try edgesOf(gpa, shape, r.intRangeAtMost(u32, 40, 300), r.intRangeAtMost(u32, 1, 3), 0, r),
    };
    var e = g.e;
    defer e.deinit(gpa);
    return build(gpa, g.n, e.items, !(shape == .random and t % 2 == 0));
}

/// Eliminates the graph of A + A^T vertex by vertex in order `q`, joining
/// each vertex's remaining neighbours into a clique (the elimination game):
/// L's entries, the flops, and the tree from each vertex's first remaining
/// neighbour. Independent of `predict`'s elimination tree and row walks.
fn game(gpa: std.mem.Allocator, p: Pat, q: []const u32) !Prediction {
    const n = p.n;
    const adj = try gpa.alloc(bool, @as(usize, n) * n);
    defer gpa.free(adj);
    @memset(adj, false);
    for (0..n) |j| for (p.row_idx[p.col_ptr[j]..p.col_ptr[j + 1]]) |i| {
        adj[i * n + j] = true;
        adj[j * n + i] = true;
    };
    const buf = try gpa.alloc(u32, 4 * @as(usize, n));
    defer gpa.free(buf);
    const pos = buf[0..n];
    const nb = buf[n..][0..n];
    const hgt = buf[2 * n ..][0..n];
    const done = buf[3 * n ..][0..n];
    @memset(hgt, 0);
    @memset(done, 0);
    const span = try gpa.alloc(u64, n);
    defer gpa.free(span);
    @memset(span, 0);
    for (q, 0..) |v, k| pos[v] = @intCast(k);
    var g: Prediction = .{};
    for (q, 0..) |v, k| {
        var r: u32 = 0;
        var par: u32 = NONE;
        for (0..n) |u| if (u != v and done[u] == 0 and adj[v * n + u]) {
            nb[r] = @intCast(u);
            r += 1;
            par = @min(par, pos[u]);
        };
        for (nb[0..r]) |a| for (nb[0..r]) |b| {
            adj[a * n + b] = true;
        };
        done[v] = 1;
        const f = @as(u64, r) + 2 * @as(u64, r) * r;
        g.l_entries += r + 1;
        g.flops += f;
        g.span = @max(g.span, span[k] + f);
        g.height = @max(g.height, hgt[k] + 1);
        if (par == NONE) continue;
        span[par] = @max(span[par], span[k] + f);
        hgt[par] = @max(hgt[par], hgt[k] + 1);
    }
    return g;
}

fn expectPermutation(gpa: std.mem.Allocator, q: []const u32) !void {
    const seen = try gpa.alloc(bool, q.len);
    defer gpa.free(seen);
    @memset(seen, false);
    for (q) |c| {
        try testing.expect(c < q.len and !seen[c]);
        seen[c] = true;
    }
}

/// `orderWith(opts)` into `q`, on a fresh slab of `order.wsSize` words;
/// checks the slab is restored.
fn orderInto(gpa: std.mem.Allocator, p: Pat, q: []u32, opts: order_mod.Options) !u64 {
    const buf = try gpa.alloc(u32, order_mod.wsSize(p.n, p.nnz()));
    defer gpa.free(buf);
    var ws = Ws.init(buf);
    try order_mod.orderWith(p.n, p.col_ptr, p.row_idx, q, &ws, opts);
    try testing.expectEqual(@as(usize, 0), ws.used);
    return ws.ops;
}

fn predictOf(gpa: std.mem.Allocator, p: Pat, q: []const u32) !Prediction {
    const buf = try gpa.alloc(u32, order_mod.wsSize(p.n, p.nnz()));
    defer gpa.free(buf);
    var ws = Ws.init(buf);
    const got = try order_mod.predict(p.col_ptr, p.row_idx, q, &ws);
    try testing.expectEqual(@as(usize, 0), ws.used);
    return got;
}

test "nd-order: N1 nd and orderWith give the same permutation twice and restore the slab on 245 seeded graphs" {
    const gpa = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x4e44);
    const r = prng.random();
    for (0..245) |t| {
        const p = try seeded(gpa, t, r);
        defer p.deinit(gpa);
        const q = try gpa.alloc(u32, 2 * @as(usize, p.n));
        defer gpa.free(q);
        const leaves = [_]u32{ 1, 4, 16, default_leaf };
        const leaf = leaves[t % 4];
        const buf = try gpa.alloc(u32, wsSize(p.n, p.nnz()));
        defer gpa.free(buf);
        for (0..2) |rep| {
            var ws = Ws.init(buf);
            try nd(p.n, p.col_ptr, p.row_idx, q[rep * p.n ..][0..p.n], &ws, leaf);
            try testing.expectEqual(@as(usize, 0), ws.used);
        }
        try expectPermutation(gpa, q[0..p.n]);
        try testing.expectEqualSlices(u32, q[0..p.n], q[p.n..]);
        const opts: order_mod.Options = .{ .nd = .force, .nd_min_block = 2, .nd_leaf = leaf };
        for (0..2) |rep| _ = try orderInto(gpa, p, q[rep * p.n ..][0..p.n], opts);
        try expectPermutation(gpa, q[0..p.n]);
        try testing.expectEqualSlices(u32, q[0..p.n], q[p.n..]);
    }
}

test "nd-order: N2 predict equals the elimination game's fill, flops, tree height and critical path" {
    const gpa = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x4e45);
    const r = prng.random();
    var checked: u32 = 0;
    for (0..245) |t| {
        const p = try seeded(gpa, t, r);
        defer p.deinit(gpa);
        if (p.n > 160) continue;
        const q = try gpa.alloc(u32, p.n);
        defer gpa.free(q);
        inline for (.{ order_mod.Options{}, order_mod.Options{ .nd = .force, .nd_min_block = 2, .nd_leaf = 4 } }) |opts| {
            _ = try orderInto(gpa, p, q, opts);
            const want = try game(gpa, p, q);
            const got = try predictOf(gpa, p, q);
            try testing.expectEqual(want, got);
            checked += 1;
        }
        for (q, 0..) |*v, i| v.* = @intCast(i);
        try testing.expectEqual(try game(gpa, p, q), try predictOf(gpa, p, q));
    }
    try testing.expect(checked >= 200);
}

test "nd-order: N3 the selected order never predicts more fill or flops than order's, on 245 seeded graphs" {
    const gpa = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x4e46);
    const r = prng.random();
    for (0..245) |t| {
        const p = try seeded(gpa, t, r);
        defer p.deinit(gpa);
        const q = try gpa.alloc(u32, 2 * @as(usize, p.n));
        defer gpa.free(q);
        _ = try orderInto(gpa, p, q[0..p.n], .{});
        _ = try orderInto(gpa, p, q[p.n..], .{ .nd = .select, .nd_min_block = 2, .nd_leaf = 4 });
        const cur = try predictOf(gpa, p, q[0..p.n]);
        const sel = try predictOf(gpa, p, q[p.n..]);
        try testing.expect(sel.l_entries <= cur.l_entries and sel.flops <= cur.flops);
    }
}

// N3's red step: `.force` here, in place of `.select`, must fail the test.
const n3_mode: @FieldType(order_mod.Options, "nd") = .select;

test "nd-order: N3 dissection is rejected on chains and rings, where it fills more than AMD" {
    // The recorded failure: level-structure dissection filled 116x against
    // AMD's 2.6x on chain and ring circuits (`subtree.zig`). Every block
    // here is past `nd_min_block`, so the candidate is built and weighed.
    const gpa = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x4e47);
    const r = prng.random();
    for ([_]Shape{ .chain, .ring, .rails }) |shape| for ([_]u32{ 600, 1000, 2000 }) |n| {
        var g = try edgesOf(gpa, shape, n, 3, 0, r);
        defer g.e.deinit(gpa);
        const p = try build(gpa, g.n, g.e.items, true);
        defer p.deinit(gpa);
        const q = try gpa.alloc(u32, 3 * @as(usize, n));
        defer gpa.free(q);
        _ = try orderInto(gpa, p, q[0..n], .{});
        _ = try orderInto(gpa, p, q[n..][0..n], .{ .nd = n3_mode });
        _ = try orderInto(gpa, p, q[2 * n ..], .{ .nd = .force });
        const cur = try predictOf(gpa, p, q[0..n]);
        const sel = try predictOf(gpa, p, q[n..][0..n]);
        const forced = try predictOf(gpa, p, q[2 * n ..]);
        // Dissection loses here, so selection must keep today's order.
        try testing.expect(forced.l_entries > cur.l_entries or forced.flops * 8 > cur.flops * 7);
        try testing.expect(sel.l_entries <= cur.l_entries and sel.flops <= cur.flops);
        try testing.expectEqualSlices(u32, q[0..n], q[n..][0..n]);
    };
}

test "nd-order: N4 N6 grids: dissection against AMD on fill, flops, tree height, critical path and ordering work" {
    const gpa = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0);
    const r = prng.random();
    const dims = [_][3]u32{ .{ 200, 200, 1 }, .{ 30, 30, 30 } };
    // Measured (seed 0, `default_leaf`): dissection alone and its ordering
    // work, upper bounds that only tighten.
    const ratchet = [_]struct { nd: Prediction, ops: u64 }{
        .{ .nd = .{ .l_entries = 1_080_955, .flops = 186_627_769, .height = 633, .span = 42_275_773 }, .ops = 9_200_584 },
        .{ .nd = .{ .l_entries = 4_085_947, .flops = 4_347_030_589, .height = 1680, .span = 1_367_677_980 }, .ops = 16_850_595 },
    };
    for (dims, ratchet) |d, want| {
        var g = try edgesOf(gpa, if (d[2] == 1) .grid2 else .grid3, d[0], d[1], d[2], r);
        defer g.e.deinit(gpa);
        const p = try build(gpa, g.n, g.e.items, true);
        defer p.deinit(gpa);
        const q = try gpa.alloc(u32, 3 * @as(usize, p.n));
        defer gpa.free(q);
        const qa = q[0..p.n];
        const qd = q[p.n..][0..p.n];
        const qs = q[2 * p.n ..];
        // Ordering work: AMD alone, and dissection alone (its leaves' AMD
        // included), in adjacency words read.
        const buf = try gpa.alloc(u32, order_mod.wsSize(p.n, p.nnz()));
        defer gpa.free(buf);
        var ws = Ws.init(buf);
        try order_mod.test_access.amd(p.n, p.col_ptr, p.row_idx, qa, &ws);
        const amd_ops = ws.ops;
        ws = Ws.init(buf);
        try nd(p.n, p.col_ptr, p.row_idx, qd, &ws, default_leaf);
        const nd_ops = ws.ops;
        _ = try orderInto(gpa, p, qa, .{});
        _ = try orderInto(gpa, p, qs, .{ .nd = .select });
        const a = try predictOf(gpa, p, qa);
        const b = try predictOf(gpa, p, qd);
        const c = try predictOf(gpa, p, qs);
        const picked = !std.mem.eql(u32, qa, qs);
        std.debug.print("nd-order grid {d}x{d}x{d} n={d} nnz={d}\n", .{ d[0], d[1], d[2], p.n, p.nnz() });
        inline for (.{ "order (AMD)", "dissection", "selected" }, .{ a, b, c }, .{ amd_ops, nd_ops, 0 }) |name, x, ops| {
            std.debug.print("  {s}: L={d} flops={d} height={d} span={d} ordering-ops={d}\n", .{ name, x.l_entries, x.flops, x.height, x.span, ops });
        }
        std.debug.print("  select picks dissection: {}\n", .{picked});
        try testing.expect(picked);
        try testing.expect(b.l_entries <= want.nd.l_entries and b.flops <= want.nd.flops);
        try testing.expect(b.height <= want.nd.height and b.span <= want.nd.span);
        try testing.expect(nd_ops <= want.ops);
        // The selected order keeps the gain: no more fill, fewer flops, a
        // shorter tree and critical path than today's.
        try testing.expect(c.l_entries <= a.l_entries and c.flops < a.flops);
        try testing.expect(c.height < a.height and c.span < a.span);
    }
}

/// Grid Laplacian plus the identity on `p`: symmetric, diagonally dominant.
fn laplace(gpa: std.mem.Allocator, p: Pat) ![]f64 {
    const vals = try gpa.alloc(f64, p.nnz());
    for (0..p.n) |j| for (p.col_ptr[j]..p.col_ptr[j + 1]) |k| {
        vals[k] = if (p.row_idx[k] == j) @floatFromInt(p.col_ptr[j + 1] - p.col_ptr[j]) else -1;
    };
    return vals;
}

test "nd-order: N5 N2 LU on dissection-ordered grids passes the scaled-residual certificate and fills as predicted" {
    const gpa = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x4e48);
    const r = prng.random();
    const dims = [_][3]u32{ .{ 200, 200, 1 }, .{ 20, 20, 20 } };
    for (dims) |d| {
        var g = try edgesOf(gpa, if (d[2] == 1) .grid2 else .grid3, d[0], d[1], d[2], r);
        defer g.e.deinit(gpa);
        const p = try build(gpa, g.n, g.e.items, true);
        defer p.deinit(gpa);
        const n = p.n;
        const q = try gpa.alloc(u32, n);
        defer gpa.free(q);
        _ = try orderInto(gpa, p, q, .{ .nd = .force });
        const vals = try laplace(gpa, p);
        defer gpa.free(vals);
        var lu = try SparseLu.init(gpa, n, p.col_ptr, q);
        defer lu.deinit(gpa);
        try lu.factor(gpa, p.col_ptr, p.row_idx, vals, 1e-3);
        // Diagonal pivots throughout, so the factor's L + U is the
        // predicted Cholesky pattern twice over.
        const want = try predictOf(gpa, p, q);
        try testing.expectEqual(2 * (want.l_entries - n), lu.li.items.len + lu.ui.items.len);
        // LAWN 41: ||b - A x|| / (||A|| ||x|| n eps) <= 30.
        const f = try gpa.alloc(f64, 3 * @as(usize, n));
        defer gpa.free(f);
        const xt = f[0..n];
        const b = f[n..][0..n];
        const x = f[2 * n ..];
        for (xt) |*v| v.* = r.float(f64) - 0.5;
        @memset(b, 0);
        var anorm: f64 = 0;
        for (0..n) |j| {
            var col: f64 = 0;
            for (p.col_ptr[j]..p.col_ptr[j + 1]) |k| {
                b[p.row_idx[k]] += vals[k] * xt[j];
                col += @abs(vals[k]);
            }
            anorm = @max(anorm, col); // A is symmetric: column sums are row sums
        }
        lu.solve(b, x);
        for (0..n) |j| for (p.col_ptr[j]..p.col_ptr[j + 1]) |k| {
            b[p.row_idx[k]] -= vals[k] * x[j];
        };
        var rmax: f64 = 0;
        var xmax: f64 = 0;
        for (b, x) |ri, xi| {
            rmax = @max(rmax, @abs(ri));
            xmax = @max(xmax, @abs(xi));
        }
        const ratio = rmax / (anorm * xmax * @as(f64, @floatFromInt(n)) * std.math.floatEps(f64));
        std.debug.print("nd-order LU {d}x{d}x{d}: L+U={d} flops={d} lawn={e:.3}\n", .{ d[0], d[1], d[2], lu.li.items.len + lu.ui.items.len, want.flops, ratio });
        try testing.expect(ratio <= 30);
    }
}

test "nd-order: Knobs.nd_order makes the direct solver factor in the selected order" {
    // Oracle: the ordering module. With the knob the solver's LU of the
    // 200x200 grid holds exactly the entries `orderWith(.select)` predicts,
    // and fewer than without the knob, where it holds AMD's.
    const gpa = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x4e48);
    var g = try edgesOf(gpa, .grid2, 200, 200, 1, prng.random());
    defer g.e.deinit(gpa);
    const p = try build(gpa, g.n, g.e.items, true);
    defer p.deinit(gpa);
    const vals = try laplace(gpa, p);
    defer gpa.free(vals);
    var entries: [2]usize = undefined;
    for ([2]bool{ false, true }, &entries) |on, *count| {
        var slv = try direct.Solver.init(gpa, p.n, p.col_ptr, p.row_idx, null, .{ .nd_order = on });
        defer slv.deinit();
        try slv.factor(vals, .{});
        const lu = slv.sparse().?;
        count.* = lu.li.items.len + lu.ui.items.len;
    }
    const q = try gpa.alloc(u32, p.n);
    defer gpa.free(q);
    _ = try orderInto(gpa, p, q, .{ .nd = .select });
    const want = try predictOf(gpa, p, q);
    try testing.expectEqual(2 * (want.l_entries - p.n), entries[1]);
    try testing.expect(entries[1] < entries[0]);
}

test "nd-order: nd and orderWith on every slab too short fail with OutOfWorkspace, restore it and never write past it" {
    const gpa = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x4e49);
    const r = prng.random();
    var g = try edgesOf(gpa, .grid2, 7, 6, 1, r);
    defer g.e.deinit(gpa);
    const p = try build(gpa, g.n, g.e.items, true);
    defer p.deinit(gpa);
    const canary: u32 = 0xdead_beef;
    const opts: order_mod.Options = .{ .nd = .force, .nd_min_block = 2, .nd_leaf = 2 };
    inline for (.{ wsSize(p.n, p.nnz()), order_mod.wsSize(p.n, p.nnz()) }, 0..) |full, which| {
        const buf = try gpa.alloc(u32, full + 1);
        defer gpa.free(buf);
        const want = try gpa.alloc(u32, 2 * @as(usize, p.n));
        defer gpa.free(want);
        var ws = Ws.init(buf[0..full]);
        try sweepRun(which, p, want[0..p.n], &ws, opts);
        var passed = false;
        for (0..full + 1) |len| {
            buf[len] = canary;
            ws = Ws.init(buf[0..len]);
            if (sweepRun(which, p, want[p.n..], &ws, opts)) |_| {
                try testing.expectEqualSlices(u32, want[0..p.n], want[p.n..]);
                passed = true;
            } else |err| try testing.expectEqual(error.OutOfWorkspace, err);
            try testing.expectEqual(@as(usize, 0), ws.used);
            try testing.expectEqual(canary, buf[len]);
        }
        try testing.expect(passed);
    }
}

/// `nd` (which = 0) or `orderWith` (which = 1) on `p`.
fn sweepRun(comptime which: u32, p: Pat, q: []u32, ws: *Ws, opts: order_mod.Options) Error!void {
    if (which == 0) return nd(p.n, p.col_ptr, p.row_idx, q, ws, opts.nd_leaf);
    return order_mod.orderWith(p.n, p.col_ptr, p.row_idx, q, ws, opts);
}

test "nd-order: nd at comptime and at run time give the same order" {
    // A 4 x 4 grid's pattern, with leaves of one vertex: every step runs.
    @setEvalBranchQuota(2_000_000);
    const n = 16;
    const pat = comptime blk: {
        var cp: [n + 1]u32 = undefined;
        var ri: [5 * n]u32 = undefined;
        var w: u32 = 0;
        for (0..n) |j| {
            cp[j] = w;
            for (0..n) |i| {
                const dx = @as(i32, i % 4) - @as(i32, j % 4);
                const dy = @as(i32, i / 4) - @as(i32, j / 4);
                if (@abs(dx) + @abs(dy) > 1) continue;
                ri[w] = i;
                w += 1;
            }
        }
        cp[n] = w;
        const cp_fin = cp;
        const ri_fin = ri;
        const w_fin = w;
        break :blk .{ cp_fin, ri_fin, w_fin };
    };
    const ct = comptime blk: {
        var buf: [wsSize(n, pat[2])]u32 = undefined;
        var ws = Ws.init(&buf);
        var q: [n]u32 = undefined;
        nd(n, &pat[0], pat[1][0..pat[2]], &q, &ws, 1) catch unreachable;
        break :blk q;
    };
    // Runtime copies, so this call is a runtime one.
    var cp_rt: [n + 1]u32 = pat[0];
    var ri_rt: [5 * n]u32 = pat[1];
    _ = .{ &cp_rt, &ri_rt };
    var buf: [wsSize(n, pat[2])]u32 = undefined;
    var ws = Ws.init(&buf);
    var q: [n]u32 = undefined;
    try nd(n, &cp_rt, ri_rt[0..pat[2]], &q, &ws, 1);
    try testing.expectEqualSlices(u32, &ct, &q);
}
