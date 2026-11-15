//! W scalar Newton systems as one lane system for `converger.newtonLanes`:
//! lane-major right-hand side and Jacobian values over one shared pattern,
//! evaluated by deinterleaving each active lane's x, running that lane's
//! own scalar system and hook, and interleaving what they stamped. Every
//! device call is the scalar one on the lane's own state, so device code
//! changes for no lane and a lane's planes are bitwise its scalar run's.
//!
//! In: W systems with the `newton` interface on one pattern, and their
//! hook. Out: the lane system (`sys.active` selects the lanes evaluated)
//! and `LaneHook`, its `newtonLanes` hook. Each lane's own planes end every
//! iterate as its scalar solve leaves them (`loadCheck`).
//! dev/research/lane-batched-simulation.md §3.2 and §4 (the CPU decision).
//!
//! Contents:
//! - `pub fn LaneSystem(comptime W: usize, comptime Sys: type, comptime Hook: type) type`
//!     - `pub const V = L.V`
//!     - `pub const Mask = L.Mask`
//!     - `pub fn init(gpa: Allocator, lanes: [W]*Sys, hook: Hook) Allocator.Error!Self`
//!     - `pub fn deinit(self: *Self, gpa: Allocator) void`
//!     - `pub const LaneHook = struct`
//!       - `pub fn assemble(_: LaneHook, sys: *Self, x: []const V, t: V) void`
//!       - `pub fn vals(_: LaneHook, sys: *Self) []V`
//!       - `pub fn diagAt(_: LaneHook, sys: *Self, slot: u32) V`
//!     - `pub fn beginSolve(self: *Self) void`
//!     - `pub fn checkpoint(self: *Self, event: Event) !void`
//!     - `pub fn advanceIteration(self: *Self, x_old: []const V) void`
//!     - `pub fn loadCheck(self: *Self, x: []const V, v: []const V, rhs: []const V, reltol: f64, abstol: f64) Mask`
//!     - `pub fn applyLimits(self: *Self, x: []V, x_old: []const V) Mask`
//!     - `pub fn checkConvergence(self: *Self, x: []const V, m: Mask) Mask`
//!     - `pub fn updateStates(self: *Self, x: []const V, m: Mask) Mask`
//!     - `pub fn clearLimits(self: *Self) void`
//!     - `pub fn getLane(dst: []f64, src: []const V, l: usize) void`
//!     - `pub fn putLane(dst: []V, src: []const f64, l: usize) void`

const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const Lanes = @import("lanes.zig").Lanes;
const Execution = @import("core").numerics.Execution;

/// W systems of type `Sys` (a pointer's child, with fields `n`, `nnz`,
/// `diag_slots`, `rhs`, `current_row`) and their scalar hook `Hook`.
pub fn LaneSystem(comptime W: usize, comptime Sys: type, comptime Hook: type) type {
    comptime assert(W >= 2);
    return struct {
        const Self = @This();

        /// Lane l's own system, borrowed; all on one pattern.
        lanes: [W]*Sys,
        /// Lane l's hook. A transient lane assembles under its own
        /// coefficients and charge history; a static solve's hook is the
        /// same for every lane.
        hooks: [W]Hook,
        n: u32,
        nnz: u32,
        diag_slots: []const u32,
        current_row: []const bool,
        /// Lane-major residual and Jacobian values (pattern order), as long
        /// as each lane's own (trailing trash slots included).
        rhs: []V,
        vals: []V,
        /// The lanes `newtonLanes` is still solving; the others are not
        /// evaluated.
        active: Mask = L.every,
        solver_execution: Execution = .{},
        /// One lane's x and x_old, deinterleaved.
        xs: []f64,
        xo: []f64,

        /// Lane l's value in element l (`Lanes(W).V`).
        pub const V = L.V;

        /// Bit l for lane l (`Lanes(W).Mask`).
        pub const Mask = L.Mask;

        /// Borrows `lanes`. Asserts that they share n, nnz and diagonal
        /// slots. Fails only on allocation.
        pub fn init(gpa: Allocator, lanes: [W]*Sys, hook: Hook) Allocator.Error!Self {
            const s0 = lanes[0];
            for (lanes) |s| {
                assert(s.n == s0.n and s.nnz == s0.nnz);
                assert(std.mem.eql(u32, s.diag_slots[0..s.n], s0.diag_slots[0..s0.n]));
            }
            const n: usize = s0.n;
            const rhs = try gpa.alloc(V, s0.rhs.len);
            errdefer gpa.free(rhs);
            const vals = try gpa.alloc(V, hook.vals(s0).len);
            errdefer gpa.free(vals);
            const xs = try gpa.alloc(f64, 2 * n);
            return .{
                .lanes = lanes,
                .hooks = @splat(hook),
                .n = s0.n,
                .nnz = s0.nnz,
                .diag_slots = s0.diag_slots,
                .current_row = s0.current_row,
                .rhs = rhs,
                .vals = vals,
                .solver_execution = if (@hasField(Sys, "solver_execution")) s0.solver_execution else .{},
                .xs = xs[0..n],
                .xo = xs[n..],
            };
        }

        /// Frees the lane planes; the lanes' systems stay the caller's.
        pub fn deinit(self: *Self, gpa: Allocator) void {
            gpa.free(self.rhs);
            gpa.free(self.vals);
            gpa.free(self.xs.ptr[0 .. 2 * self.xs.len]);
            self.* = undefined;
        }

        /// The `newtonLanes` hook: each active lane's scalar `assemble` at
        /// its own x and t, interleaved.
        pub const LaneHook = struct {
            pub fn assemble(_: LaneHook, sys: *Self, x: []const V, t: V) void {
                var it = L.each(sys.active);
                while (it.next()) |l| {
                    const s = sys.lanes[l];
                    getLane(sys.xs, x, l);
                    sys.hooks[l].assemble(s, sys.xs, L.lane(t, l));
                    putLane(sys.vals, sys.hooks[l].vals(s), l);
                    putLane(sys.rhs, s.rhs, l);
                }
            }
            pub fn vals(_: LaneHook, sys: *Self) []V {
                return sys.vals;
            }
            pub fn diagAt(_: LaneHook, sys: *Self, slot: u32) V {
                return sys.vals[slot];
            }
        };

        /// Starts each active lane's solve; a lane outside `active` (a
        /// finished transient lane, a padding copy) is not touched.
        pub fn beginSolve(self: *Self) void {
            if (comptime !@hasDecl(Sys, "beginSolve")) return;
            var it = L.each(self.active);
            while (it.next()) |l| self.lanes[l].beginSolve();
        }

        /// The first active lane's refusal fails the batch.
        pub fn checkpoint(self: *Self, event: Event) !void {
            if (comptime @hasDecl(Sys, "checkpoint")) {
                var it = L.each(self.active);
                while (it.next()) |l| try self.lanes[l].checkpoint(event);
            }
        }

        /// Each active lane's `advanceIteration` on its own x_old.
        pub fn advanceIteration(self: *Self, x_old: []const V) void {
            if (comptime !@hasDecl(Sys, "advanceIteration")) return;
            var it = L.each(self.active);
            while (it.next()) |l| {
                getLane(self.xo, x_old, l);
                self.lanes[l].advanceIteration(self.xo);
            }
        }

        /// Each active lane's load test on its own x, values and residual.
        /// Called once per iterate after `loadExtras`, it first writes the
        /// loaded values and residual back into each active lane, so every
        /// later device call (and the lane after the solve) sees the planes
        /// a scalar `newton` leaves in its own system.
        pub fn loadCheck(self: *Self, x: []const V, v: []const V, rhs: []const V, reltol: f64, abstol: f64) Mask {
            var ok: Mask = L.every;
            var it = L.each(self.active);
            while (it.next()) |l| {
                const s = self.lanes[l];
                const lv = self.hooks[l].vals(s)[0..self.nnz];
                getLane(lv, v, l);
                getLane(s.rhs[0..self.n], rhs, l);
                if (comptime !@hasDecl(Sys, "loadCheck")) continue;
                getLane(self.xs, x, l);
                if (!s.loadCheck(self.xs, lv, s.rhs[0..self.n], reltol, abstol)) ok &= ~bit(l);
            }
            return ok;
        }

        /// Each active lane's limiter on its own x and x_old; the limited
        /// x goes back into its lane.
        pub fn applyLimits(self: *Self, x: []V, x_old: []const V) Mask {
            if (comptime !@hasDecl(Sys, "applyLimits")) return L.none;
            var limited: Mask = L.none;
            var it = L.each(self.active);
            while (it.next()) |l| {
                getLane(self.xs, x, l);
                getLane(self.xo, x_old, l);
                if (self.lanes[l].applyLimits(self.xs, self.xo)) limited |= bit(l);
                putLane(x, self.xs, l);
            }
            return limited;
        }

        /// The lanes of `m` whose devices report convergence at x.
        pub fn checkConvergence(self: *Self, x: []const V, m: Mask) Mask {
            if (comptime !@hasDecl(Sys, "checkConvergence")) return m;
            var ok = m;
            var it = L.each(m);
            while (it.next()) |l| {
                getLane(self.xs, x, l);
                if (!self.lanes[l].checkConvergence(self.xs)) ok &= ~bit(l);
            }
            return ok;
        }

        /// Stages each lane of `m` at x; returns the lanes a device flipped.
        pub fn updateStates(self: *Self, x: []const V, m: Mask) Mask {
            if (comptime !@hasDecl(Sys, "updateStates")) return L.none;
            var flipped: Mask = L.none;
            var it = L.each(m);
            while (it.next()) |l| {
                getLane(self.xs, x, l);
                if (self.lanes[l].updateStates(self.xs) != null) flipped |= bit(l);
            }
            return flipped;
        }

        /// Every lane's `clearLimits`, active or not.
        pub fn clearLimits(self: *Self) void {
            if (comptime @hasDecl(Sys, "clearLimits")) for (self.lanes) |s| s.clearLimits();
        }

        /// dst = lane l of src.
        pub fn getLane(dst: []f64, src: []const V, l: usize) void {
            for (dst, src[0..dst.len]) |*d, v| d.* = L.lane(v, l);
        }

        /// Lane l of dst = src.
        pub fn putLane(dst: []V, src: []const f64, l: usize) void {
            for (dst[0..src.len], src) |*d, v| {
                var a: [W]f64 = d.*;
                a[l] = v;
                d.* = a;
            }
        }

        // ---- private ----

        const L = Lanes(W);

        /// The scalar checkpoint's event, or the shape `newtonLanes` passes.
        const Event = if (@hasDecl(Sys, "checkpoint"))
            @typeInfo(@TypeOf(Sys.checkpoint)).@"fn".param_types[1].?
        else
            struct { phase: enum { nonlinear }, completed: u16, total: u16 };

        inline fn bit(l: usize) Mask {
            return @as(Mask, 1) << @intCast(l);
        }
    };
}
